import Foundation
import NotchPluginSDK
import Observation

/// State and orchestration for offline file conversion.
///
/// All heavy I/O and encoding work runs off `@MainActor`. Every async completion checks
/// `!isStopped`, `!Task.isCancelled`, and `generation` so late callbacks after cancel or `stop()`
/// cannot mutate state or republish Live Activities.
@Observable
@MainActor
public final class FileConverterModel {
  static let convertingActivityKey = "converting"
  static let completedActivityKey = "completed"
  static let preferencesKey = "preferences"
  static let completedDisplaySeconds: TimeInterval = 8

  public private(set) var stagedInputs: [ConverterInputItem] = []
  public private(set) var availableTargets: [ConverterOutputFormat] = []
  public private(set) var selectedTarget: ConverterOutputFormat?
  public private(set) var outputs: [ConverterOutputItem] = []
  public private(set) var activeJob: ConversionJobState?
  public private(set) var notice: String?
  public var preferences: ConverterPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      refreshHostChecks()
      refreshCapabilitiesAndNotice()
    }
  }

  /// What this Mac can do right now. Stored, not computed: the views read it on every render, and
  /// computing it costs a `realpath` and a `stat` of the configured `ffmpeg`. It is refreshed
  /// when the path changes, when a conversion starts, and by `refreshHostChecks()`.
  public private(set) var capabilities: ConversionCapabilities

  /// Human-readable validation message for the currently configured `ffmpeg` path (stored for the
  /// same reason as `capabilities`).
  public private(set) var ffmpegStatusDescription: String

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: FileConverterServices
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var dismissGeneration: UInt64 = 0
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var resolvedFFmpegPath: String?
  @ObservationIgnored private var conversionTask: Task<Void, Never>?
  @ObservationIgnored private var dismissTask: Task<Void, Never>?

  init(context: PluginContext, services: FileConverterServices) {
    self.context = context
    self.services = services
    let preferences =
      context.preference(ConverterPreferences.self, forKey: Self.preferencesKey)
      ?? ConverterPreferences()
    self.preferences = preferences
    let checks = Self.hostChecks(services: services, ffmpegPath: preferences.ffmpegPath)
    self.capabilities = checks.capabilities
    self.ffmpegStatusDescription = checks.statusDescription
    self.resolvedFFmpegPath = checks.resolvedFFmpegPath
  }

  /// Re-validates the configured `ffmpeg` once and updates `capabilities` and
  /// `ffmpegStatusDescription`. Called when the path changes, before each conversion and when the
  /// settings view appears (the user may have installed or removed `ffmpeg` in the meantime).
  public func refreshHostChecks() {
    guard !isStopped else { return }
    let checks = Self.hostChecks(services: services, ffmpegPath: preferences.ffmpegPath)
    if capabilities != checks.capabilities { capabilities = checks.capabilities }
    if ffmpegStatusDescription != checks.statusDescription {
      ffmpegStatusDescription = checks.statusDescription
    }
    resolvedFFmpegPath = checks.resolvedFFmpegPath
  }

  private struct HostChecks {
    let capabilities: ConversionCapabilities
    let statusDescription: String
    let resolvedFFmpegPath: String?
  }

  private static func hostChecks(
    services: FileConverterServices,
    ffmpegPath: String?
  ) -> HostChecks {
    let validation = services.media.validateFFmpegPath(ffmpegPath)
    let resolved: String? =
      switch validation {
      case .success(let path): path
      case .failure: nil
      }
    let description: String
    if let raw = ffmpegPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      description =
        switch validation {
        case .success(let path): L10n.format("Ready (%@)", path)
        case .failure(let error): error.localizedDescription
        }
    } else {
      description = L10n.string("Not configured (required only for MP3 output)")
    }
    return HostChecks(
      capabilities: ConversionCapabilities(
        availableImageOutputs: services.image.supportedOutputFormats,
        isFFmpegAvailable: resolved != nil
      ),
      statusDescription: description,
      resolvedFFmpegPath: resolved
    )
  }

  // MARK: Dropping & staging

  /// Validates dropped URLs and stages accepted regular files for conversion.
  public func receiveDroppedFiles(_ urls: [URL]) {
    guard !isStopped else { return }
    guard activeJob == nil else {
      notice = L10n.string("Finish or cancel the current conversion before adding more files.")
      return
    }
    guard !urls.isEmpty else { return }

    // A drop is user-driven and rare: pick up an ffmpeg that was installed or removed meanwhile.
    refreshHostChecks()

    var knownPaths = Set(stagedInputs.map { $0.url.standardizedFileURL.path })
    var added: [ConverterInputItem] = []
    var skippedReasons: [String] = []
    var remainingSlots = max(0, ConverterFormat.maximumFileCount - stagedInputs.count)

    for url in urls {
      if remainingSlots == 0 {
        skippedReasons.append(
          L10n.format("limit of %lld files reached", ConverterFormat.maximumFileCount))
        break
      }
      guard ConverterFormat.isSupportedInput(url) else {
        skippedReasons.append(L10n.format("“%@” is unsupported", url.lastPathComponent))
        continue
      }
      let canonicalPath = url.standardizedFileURL.path
      guard !knownPaths.contains(canonicalPath) else { continue }

      do {
        let size = try services.workspace.validateRegularInput(url)
        knownPaths.insert(canonicalPath)
        added.append(ConverterInputItem(url: url, byteCount: size))
        remainingSlots -= 1
      } catch {
        skippedReasons.append(error.localizedDescription)
      }
    }

    stagedInputs.append(contentsOf: added)
    recomputeTargets()

    if !skippedReasons.isEmpty {
      notice = skippedReasons.joined(separator: " ")
    } else if !added.isEmpty && availableTargets.isEmpty {
      notice = L10n.string(
        "These files do not share a common output format. Remove items to convert.")
    } else {
      notice = nil
    }
    refreshCommands()
  }

  public func selectTarget(_ target: ConverterOutputFormat) {
    guard !isStopped, activeJob == nil else { return }
    guard availableTargets.contains(target) else { return }
    selectedTarget = target
    notice = capabilities.unavailabilityReason(for: target)
    refreshCommands()
  }

  public func removeInput(_ id: UUID) {
    guard !isStopped, activeJob == nil else { return }
    stagedInputs.removeAll { $0.id == id }
    recomputeTargets()
    if stagedInputs.isEmpty {
      notice = nil
    }
    refreshCommands()
  }

  // MARK: Converting

  /// Starts converting all staged inputs to the selected target format.
  public func convert() {
    guard !isStopped, activeJob == nil else { return }
    guard !stagedInputs.isEmpty else { return }
    guard let target = selectedTarget else {
      notice = L10n.string("Choose a target format first.")
      return
    }

    // One fresh validation per conversion: ffmpeg may have been removed since the last check.
    refreshHostChecks()
    if let reason = capabilities.unavailabilityReason(for: target) {
      notice = reason
      return
    }

    let ffmpegPath = resolvedFFmpegPath
    if target.requiresFFmpeg && ffmpegPath == nil {
      notice = ConversionError.ffmpegRequired(target).localizedDescription
      return
    }

    generation &+= 1
    let currentGeneration = generation
    let batch = stagedInputs
    let total = batch.count

    cancelDismissTimer()
    notice = nil
    activeJob = ConversionJobState(
      target: target,
      completedCount: 0,
      totalCount: total,
      currentFileName: batch[0].name
    )
    publishConvertingActivity(activeJob!)
    refreshCommands()

    let services = self.services
    conversionTask = context.run { [weak self] in
      var failures: [String] = []
      var producedCount = 0

      for (index, item) in batch.enumerated() {
        guard let self, !self.isStopped, self.generation == currentGeneration, !Task.isCancelled
        else {
          return
        }

        let job = ConversionJobState(
          target: target,
          completedCount: index,
          totalCount: total,
          currentFileName: item.name
        )
        self.activeJob = job
        self.publishConvertingActivity(job)

        let result = await Self.convertSingleItem(
          item: item,
          target: target,
          ffmpegPath: ffmpegPath,
          services: services
        )

        guard !self.isStopped, self.generation == currentGeneration, !Task.isCancelled else {
          if case .success(let output) = result {
            services.workspace.removeOutput(at: output.url)
          }
          return
        }

        switch result {
        case .success(let output):
          self.outputs.append(output)
          producedCount += 1
          // The input is consumed: if a later file fails or the batch is cancelled, a retry must
          // not convert it again and put a second copy of its result next to this one.
          self.stagedInputs.removeAll { $0.id == item.id }
          self.recomputeTargets()
        case .failure(let error):
          if error is CancellationError { return }
          failures.append("\(item.name): \(error.localizedDescription)")
        }
      }

      guard let self, !self.isStopped, self.generation == currentGeneration, !Task.isCancelled
      else {
        return
      }

      self.activeJob = nil
      self.conversionTask = nil
      self.context.endActivity(key: Self.convertingActivityKey)

      if failures.isEmpty {
        self.stagedInputs.removeAll()
        self.recomputeTargets()
        self.notice = nil
      } else {
        self.notice = failures.joined(separator: " ")
      }

      if producedCount > 0 {
        self.publishCompletedActivity(count: producedCount, target: target)
      }
      self.refreshCommands()
    }
  }

  /// Cancels an active conversion and kills any running `ffmpeg` subprocess immediately.
  public func cancel() {
    guard !isStopped else { return }
    generation &+= 1
    conversionTask?.cancel()
    conversionTask = nil
    services.media.cancelAll()
    activeJob = nil
    context.endActivity(key: Self.convertingActivityKey)
    refreshCommands()
  }

  // MARK: Outputs & drag-out

  /// Re-validates whether outputs still exist inside the private session folder.
  public func refreshOutputs() {
    guard !isStopped else { return }
    outputs = outputs.map { item in
      var copy = item
      copy.isMissing = !services.workspace.isValidOutput(item.url)
      return copy
    }
  }

  /// Returns the output URL only if it currently exists as a regular non-symlink file inside the session dir.
  public func availableOutputURL(for id: UUID) -> URL? {
    guard !isStopped else { return nil }
    guard let index = outputs.firstIndex(where: { $0.id == id }) else { return nil }
    let url = outputs[index].url
    if services.workspace.isValidOutput(url) {
      outputs[index].isMissing = false
      return url
    }
    outputs[index].isMissing = true
    return nil
  }

  public func reveal(_ id: UUID) {
    guard let url = availableOutputURL(for: id) else { return }
    services.reveal(url)
  }

  public func removeOutput(_ id: UUID) {
    guard !isStopped else { return }
    guard let index = outputs.firstIndex(where: { $0.id == id }) else { return }
    let item = outputs.remove(at: index)
    services.workspace.removeOutput(at: item.url)
    if outputs.isEmpty {
      cancelDismissTimer()
      context.endActivity(key: Self.completedActivityKey)
    }
    refreshCommands()
  }

  /// Cancels any active conversion, removes all staged inputs and temp outputs, and ends activities.
  public func clear() {
    guard !isStopped else { return }
    cancel()
    cancelDismissTimer()
    stagedInputs.removeAll()
    outputs.removeAll()
    recomputeTargets()
    notice = nil
    services.workspace.clearContents()
    context.endActivity(key: Self.completedActivityKey)
    refreshCommands()
  }

  // MARK: Settings

  public func chooseFFmpegPath() {
    guard !isStopped else { return }
    context.run { [weak self, choose = services.chooseFFmpegPath] in
      guard let selected = await choose(), !Task.isCancelled else { return }
      guard let self, !self.isStopped else { return }
      self.preferences.ffmpegPath = selected
    }
  }

  public func clearFFmpegPath() {
    guard !isStopped else { return }
    preferences.ffmpegPath = nil
  }

  // MARK: Lifecycle

  /// Synchronously stops work, kills subprocesses, deletes the private temp directory, and ends activities.
  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    conversionTask?.cancel()
    conversionTask = nil
    cancelDismissTimer()
    services.media.cancelAll()
    services.workspace.cleanup()
    stagedInputs.removeAll()
    outputs.removeAll()
    availableTargets.removeAll()
    selectedTarget = nil
    activeJob = nil
    notice = nil
    context.endActivity(key: Self.convertingActivityKey)
    context.endActivity(key: Self.completedActivityKey)
    context.setCommands([])
  }

  // MARK: Private helpers

  @concurrent private static func convertSingleItem(
    item: ConverterInputItem,
    target: ConverterOutputFormat,
    ffmpegPath: String?,
    services: FileConverterServices
  ) async -> Result<ConverterOutputItem, any Error> {
    var allocatedOutput: URL?
    do {
      try Task.checkCancellation()
      guard ConversionPlanner.canConvert(extension: item.fileExtension, to: target) else {
        throw ConversionError.unsupportedConversion(from: item.fileExtension, to: target)
      }

      // Re-validate immediately before reading to block symlink swaps after drop.
      _ = try services.workspace.validateRegularInput(item.url)

      let outputURL = try services.workspace.allocateOutputURL(for: item.name, target: target)
      allocatedOutput = outputURL

      switch target.kind {
      case .image:
        try await services.image.convert(input: item.url, to: target, output: outputURL)
      case .video, .animatedImage, .audio:
        try await services.media.convert(
          input: item.url,
          to: target,
          output: outputURL,
          ffmpegPath: ffmpegPath
        )
      case .document:
        try await services.document.convert(
          input: item.url,
          to: target,
          output: outputURL,
          workspace: services.workspace
        )
      }

      try Task.checkCancellation()
      guard let byteCount = services.workspace.outputByteCount(for: outputURL) else {
        throw ConversionError.conversionFailed(
          L10n.string("The converted output file could not be verified."))
      }

      return .success(
        ConverterOutputItem(
          url: outputURL,
          sourceName: item.name,
          format: target,
          byteCount: byteCount
        )
      )
    } catch {
      if let allocatedOutput {
        services.workspace.removeOutput(at: allocatedOutput)
      }
      return .failure(error)
    }
  }

  private func recomputeTargets() {
    availableTargets = ConversionPlanner.commonTargets(
      forExtensions: stagedInputs.map(\.fileExtension))
    if let current = selectedTarget, availableTargets.contains(current) {
      return
    }
    selectedTarget = ConversionPlanner.preferredTarget(
      from: availableTargets,
      capabilities: capabilities
    )
  }

  private func refreshCapabilitiesAndNotice() {
    if let target = selectedTarget {
      notice = capabilities.unavailabilityReason(for: target)
    }
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // View update arrived after plugin shutdown; ignore.
    } catch {
      assertionFailure("ConverterPreferences must always be encodable: \(error)")
    }
  }

  private func publishConvertingActivity(_ job: ConversionJobState) {
    let content: LiveActivity.Content =
      job.totalCount > 1
      ? .progress(job.progress)
      : .text(L10n.format("To %@", job.target.displayName))
    context.publish(
      LiveActivity(
        key: Self.convertingActivityKey,
        title: job.totalCount > 1
          ? L10n.format("Converting %1$lld/%2$lld", job.completedCount + 1, job.totalCount)
          : L10n.string("Converting"),
        systemImage: "arrow.triangle.2.circlepath",
        content: content,
        priority: .standard,
        action: LiveActivity.Action(title: L10n.string("Cancel"), commandKey: "convert.cancel")
      )
    )
  }

  private func publishCompletedActivity(count: Int, target: ConverterOutputFormat) {
    cancelDismissTimer()
    dismissGeneration &+= 1
    let currentDismissGeneration = dismissGeneration
    let title =
      count == 1 ? L10n.string("Converted") : L10n.format("Converted %lld files", count)

    context.publish(
      LiveActivity(
        key: Self.completedActivityKey,
        title: title,
        systemImage: "checkmark.circle",
        content: .text(target.displayName),
        priority: .ambient
      )
    )

    let sleep = services.clock.sleep
    dismissTask = context.run { [weak self] in
      do {
        try await sleep(Self.completedDisplaySeconds)
      } catch {
        return
      }
      guard let self, !self.isStopped, self.dismissGeneration == currentDismissGeneration,
        !Task.isCancelled
      else {
        return
      }
      self.dismissTask = nil
      self.context.endActivity(key: Self.completedActivityKey)
    }
  }

  private func cancelDismissTimer() {
    dismissGeneration &+= 1
    dismissTask?.cancel()
    dismissTask = nil
  }

  private func refreshCommands() {
    guard !isStopped else {
      context.setCommands([])
      return
    }
    var commands: [PluginCommand] = []
    if activeJob != nil {
      commands.append(
        PluginCommand(
          key: "convert.cancel",
          title: L10n.string("Cancel Conversion"),
          keywords: ["convert", "stop", "abort"],
          systemImage: "xmark.circle"
        ) { [weak self] in
          self?.cancel()
        }
      )
    } else if !stagedInputs.isEmpty, selectedTarget != nil {
      commands.append(
        PluginCommand(
          key: "convert.run",
          title: L10n.string("Convert Staged Files"),
          keywords: ["convert", "export", "offline"],
          systemImage: "arrow.triangle.2.circlepath"
        ) { [weak self] in
          self?.convert()
        }
      )
    }
    if !stagedInputs.isEmpty || !outputs.isEmpty {
      commands.append(
        PluginCommand(
          key: "convert.clear",
          title: L10n.string("Clear Converter"),
          keywords: ["convert", "clear", "delete", "temp"],
          systemImage: "trash"
        ) { [weak self] in
          self?.clear()
        }
      )
    }
    context.setCommands(commands)
  }
}
