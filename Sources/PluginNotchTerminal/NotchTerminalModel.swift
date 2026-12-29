import Foundation
import NotchPluginSDK
import Observation

/// Coordinates command validation, execution, history persistence, Live Activity, and Command
/// Palette actions for `PluginNotchTerminal`.
@Observable
@MainActor
final class NotchTerminalModel {
  enum CommandKey {
    static let runCommand = "run-command"
    static let stopCommand = "stop-command"
    static let copyOutput = "copy-output"
    static let clearHistory = "clear-history"
    static let pinnedPrefix = "pinned."
  }

  static let runningActivityKey = "running"

  let settings: TerminalSettings
  private(set) var history: [TerminalHistoryEntry] = []
  private(set) var isRunning = false
  private(set) var activeCommand: String?
  private(set) var activeStartedAt: Date?
  private(set) var outputText = ""
  private(set) var outputWasTruncated = false
  private(set) var lastExitCode: Int32?
  private(set) var lastWasCancelled = false
  private(set) var lastTimedOut = false
  private(set) var lastDurationSeconds: Double?
  private(set) var lastCommand: String?
  private(set) var lastUsedShellMode: Bool?
  private(set) var statusMessage: String?
  private(set) var recoveredFromDamage = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: TerminalServices
  @ObservationIgnored private var activeHandle: (any TerminalProcessHandle)?
  @ObservationIgnored private var activeRunTask: Task<Void, Never>?
  @ObservationIgnored private var activeTimeoutTask: Task<Void, Never>?
  @ObservationIgnored private var activeOutputTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, services: TerminalServices) {
    self.context = context
    self.services = services
    self.settings = TerminalSettings(context: context)

    let loaded = services.historyStore.load()
    self.recoveredFromDamage = loaded.recoveredFromDamage
    self.history =
      settings.values.saveOutputInHistory
      ? loaded.entries
      : loaded.entries.map { entry in
        var stripped = entry
        stripped.outputPreview = nil
        return stripped
      }

    settings.onChange = { [weak self] newValue, oldValue in
      guard let self, !self.isStopped else { return }
      if oldValue.saveOutputInHistory && !newValue.saveOutputInHistory {
        self.stripSavedOutputPreviews()
      }
      self.publishCommands()
    }
    publishCommands()
  }

  /// Resolved working directory path used when displaying or launching commands.
  var effectiveWorkingDirectory: String {
    let configured = settings.values.workingDirectory.trimmingCharacters(
      in: .whitespacesAndNewlines)
    if configured.isEmpty {
      return TerminalEnvironment.defaultWorkingDirectory(from: services.hostEnvironment())
    }
    return configured
  }

  var hasCopyableOutput: Bool {
    !outputText.isEmpty
  }

  /// Opens the non-activating pop-out input panel for entering a command.
  func presentCommandInput() {
    guard !isStopped else { return }
    statusMessage = nil
    let shellModeAtPresent = settings.values.shellModeEnabled
    services.presenter.present(
      shellModeEnabled: shellModeAtPresent,
      hideFromScreenCapture: settings.values.hideInputFromScreenCapture,
      workingDirectory: effectiveWorkingDirectory
    ) { [weak self] rawCommand in
      guard let self else { return L10n.string("Plugin is no longer active.") }
      return self.runCommand(rawCommand, expectedShellMode: shellModeAtPresent)
    }
  }

  /// Validates and launches `rawCommand`. Returns a user-facing error message if refused before
  /// launch, or `nil` when started.
  @discardableResult
  func runCommand(_ rawCommand: String, expectedShellMode: Bool? = nil) -> String? {
    guard !isStopped else { return L10n.string("Plugin is stopped.") }
    guard !isRunning else {
      let message = L10n.string("A command is already running. Stop it before starting another.")
      statusMessage = message
      return message
    }

    let currentShellMode = settings.values.shellModeEnabled
    if let expectedShellMode, expectedShellMode != currentShellMode {
      let message = TerminalParseError.shellModeMismatch(expectedShellMode: expectedShellMode)
        .userMessage
      statusMessage = message
      return message
    }

    let hostEnv = services.hostEnvironment()
    let validatedCwd: String
    do {
      validatedCwd = try TerminalEnvironment.validateWorkingDirectory(
        effectiveWorkingDirectory,
        hostEnvironment: hostEnv,
        validator: services.directoryValidator
      )
    } catch {
      let message =
        switch error {
        case .missingHomeDirectory:
          L10n.string("HOME directory is unavailable.")
        case .invalidWorkingDirectory(let reason):
          reason
        }
      statusMessage = message
      return message
    }

    let sanitizedEnv = TerminalEnvironment.sanitizedEnvironment(from: hostEnv)
    let spec: TerminalProcessSpec
    do {
      spec = try TerminalCommandParser.buildSpec(
        command: rawCommand,
        shellMode: currentShellMode,
        workingDirectory: validatedCwd,
        environment: sanitizedEnv,
        validator: services.directoryValidator
      )
    } catch {
      let message = error.userMessage
      statusMessage = message
      return message
    }

    let handle: any TerminalProcessHandle
    do {
      handle = try services.runner.launch(spec)
    } catch let error as TerminalLaunchError {
      let message = error.userMessage
      statusMessage = message
      return message
    } catch {
      let message = L10n.string("Failed to launch command.")
      statusMessage = message
      return message
    }

    generation &+= 1
    let runGeneration = generation
    let startedAt = services.now()
    let timeoutSeconds = TimeInterval(settings.values.timeoutSeconds)

    activeHandle = handle
    isRunning = true
    activeCommand = rawCommand
    activeStartedAt = startedAt
    lastCommand = rawCommand
    lastUsedShellMode = currentShellMode
    outputText = ""
    outputWasTruncated = false
    lastExitCode = nil
    lastWasCancelled = false
    lastTimedOut = false
    lastDurationSeconds = nil
    statusMessage = nil

    publishRunningActivity(command: rawCommand, startedAt: startedAt)
    publishCommands()

    let snapshots = handle.outputSnapshots
    activeOutputTask = context.run { [weak self] in
      for await snapshot in snapshots {
        guard let self, !self.isStopped, self.generation == runGeneration else { return }
        self.outputText = snapshot.output
        self.outputWasTruncated = snapshot.wasTruncated
      }
    }

    activeTimeoutTask = context.run { [weak self] in
      do {
        try await self?.services.sleep(timeoutSeconds)
      } catch {
        return
      }
      guard let self, !self.isStopped, self.generation == runGeneration, self.isRunning else {
        return
      }
      self.lastTimedOut = true
      self.statusMessage = L10n.format("Command timed out after %lld s.", Int(timeoutSeconds))
      self.activeHandle?.cancel()
    }

    activeRunTask = context.run { [weak self] in
      let result = await handle.waitForCompletion()
      guard let self, !self.isStopped, self.generation == runGeneration else { return }
      self.finishRun(
        command: rawCommand,
        workingDirectory: validatedCwd,
        usedShellMode: currentShellMode,
        startedAt: startedAt,
        result: result
      )
    }

    return nil
  }

  /// Re-runs a pinned command only when the current Shell Mode matches the mode it was saved with.
  @discardableResult
  func runPinned(_ pinned: TerminalPinnedCommand) -> String? {
    runCommand(pinned.command, expectedShellMode: pinned.usedShellMode)
  }

  /// Re-runs a history entry only when the current Shell Mode matches the mode it was saved with.
  @discardableResult
  func runHistoryEntry(_ entry: TerminalHistoryEntry) -> String? {
    runCommand(entry.command, expectedShellMode: entry.usedShellMode)
  }

  /// Gracefully cancels the currently running command (`SIGTERM` -> grace -> `SIGKILL`).
  func stopRunningCommand() {
    guard !isStopped, isRunning, let handle = activeHandle else { return }
    activeTimeoutTask?.cancel()
    activeTimeoutTask = nil
    lastWasCancelled = true
    statusMessage = L10n.string("Stopping command…")
    handle.cancel()
  }

  /// Copies the current output buffer (or a history entry's saved preview) to the clipboard.
  func copyOutput() {
    guard !isStopped, !outputText.isEmpty else { return }
    services.pasteboard.copy(outputText)
    statusMessage = L10n.string("Output copied.")
  }

  func copyHistoryOutput(_ entry: TerminalHistoryEntry) {
    guard !isStopped, let preview = entry.outputPreview, !preview.isEmpty else { return }
    services.pasteboard.copy(preview)
    statusMessage = L10n.string("Saved output copied.")
  }

  /// Pins a command with its explicit execution mode.
  func pinCommand(_ rawCommand: String, usedShellMode: Bool? = nil) {
    guard !isStopped else { return }
    let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      trimmed.utf8.count <= TerminalCommandParser.maximumCommandBytes,
      !trimmed.utf8.contains(0)
    else { return }
    let mode = usedShellMode ?? settings.values.shellModeEnabled
    var pins = settings.values.pinnedCommands
    if pins.contains(where: { $0.command == trimmed && $0.usedShellMode == mode }) {
      return
    }
    pins.insert(
      TerminalPinnedCommand(id: services.makeID(), command: trimmed, usedShellMode: mode), at: 0)
    if pins.count > TerminalSettings.maximumPinnedCommands {
      pins = Array(pins.prefix(TerminalSettings.maximumPinnedCommands))
    }
    settings.values.pinnedCommands = pins
  }

  func unpinCommand(id: UUID) {
    guard !isStopped else { return }
    settings.values.pinnedCommands.removeAll { $0.id == id }
  }

  /// Clears both in-memory output and persisted command history.
  func clearHistory() {
    guard !isStopped else { return }
    history = []
    if !isRunning {
      outputText = ""
      outputWasTruncated = false
      lastCommand = nil
      lastExitCode = nil
      lastDurationSeconds = nil
      lastWasCancelled = false
      lastTimedOut = false
      lastUsedShellMode = nil
    }
    persistHistory()
    statusMessage = L10n.string("History cleared.")
    publishCommands()
  }

  /// Updates the configured working directory after basic validation. Returns an error message if
  /// invalid, or `nil` when saved.
  @discardableResult
  func updateWorkingDirectory(_ rawPath: String) -> String? {
    guard !isStopped else { return L10n.string("Plugin is stopped.") }
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      settings.values.workingDirectory = ""
      return nil
    }
    do {
      let validated = try TerminalEnvironment.validateWorkingDirectory(
        trimmed,
        hostEnvironment: services.hostEnvironment(),
        validator: services.directoryValidator
      )
      settings.values.workingDirectory = validated
      return nil
    } catch {
      return switch error {
      case .missingHomeDirectory:
        L10n.string("HOME directory is unavailable.")
      case .invalidWorkingDirectory(let reason):
        reason
      }
    }
  }

  /// Synchronously releases the pop-out panel, tasks, Live Activity, and kills any running process
  /// group immediately with `SIGKILL`.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    settings.onChange = nil
    services.presenter.dismiss()

    activeTimeoutTask?.cancel()
    activeTimeoutTask = nil
    activeOutputTask?.cancel()
    activeOutputTask = nil
    activeRunTask?.cancel()
    activeRunTask = nil

    if let handle = activeHandle {
      activeHandle = nil
      handle.killImmediately()
    }

    isRunning = false
    activeCommand = nil
    activeStartedAt = nil
    outputText = ""
    outputWasTruncated = false
    context.endActivity(key: Self.runningActivityKey)
    context.setCommands([])
  }

  // MARK: Private

  private func finishRun(
    command: String,
    workingDirectory: String,
    usedShellMode: Bool,
    startedAt: Date,
    result: TerminalProcessResult
  ) {
    activeTimeoutTask?.cancel()
    activeTimeoutTask = nil
    activeOutputTask?.cancel()
    activeOutputTask = nil
    activeRunTask = nil
    activeHandle = nil

    let duration = max(0, services.now().timeIntervalSince(startedAt))
    let sanitizedOutput = TerminalOutputSanitizer.sanitize(result.output)
    let timedOut = lastTimedOut || result.timedOut
    let cancelled = (lastWasCancelled || result.wasCancelled) && !timedOut

    isRunning = false
    activeCommand = nil
    activeStartedAt = nil
    outputText = sanitizedOutput
    outputWasTruncated = result.wasTruncated
    lastExitCode = result.exitCode
    lastWasCancelled = cancelled
    lastTimedOut = timedOut
    lastDurationSeconds = duration

    if timedOut {
      statusMessage = L10n.format("Command timed out after %lld s.", settings.values.timeoutSeconds)
    } else if cancelled {
      statusMessage = L10n.string("Command stopped.")
    } else if result.exitCode == 0 {
      statusMessage = L10n.string("Exited with status 0.")
    } else {
      statusMessage = L10n.format("Exited with status %d.", result.exitCode)
    }

    let preview: String? =
      settings.values.saveOutputInHistory && !sanitizedOutput.isEmpty
      ? TerminalOutputSanitizer.truncateUTF8(
        sanitizedOutput, maxBytes: TerminalHistoryEntry.maximumPreviewBytes)
      : nil
    let entry = TerminalHistoryEntry(
      id: services.makeID(),
      command: command,
      workingDirectory: workingDirectory,
      usedShellMode: usedShellMode,
      startedAt: startedAt,
      durationSeconds: duration,
      exitCode: result.exitCode,
      wasCancelled: cancelled,
      timedOut: timedOut,
      wasTruncated: result.wasTruncated,
      outputPreview: preview
    )
    history.insert(entry, at: 0)
    if history.count > FileTerminalHistoryStore.maximumEntries {
      history = Array(history.prefix(FileTerminalHistoryStore.maximumEntries))
    }
    persistHistory()

    context.endActivity(key: Self.runningActivityKey)
    publishCommands()
  }

  private func stripSavedOutputPreviews() {
    var changed = false
    for index in history.indices where history[index].outputPreview != nil {
      history[index].outputPreview = nil
      changed = true
    }
    if changed {
      persistHistory()
    }
  }

  private func persistHistory() {
    do {
      try services.historyStore.save(history)
    } catch {
      statusMessage = L10n.string("Could not save command history locally.")
    }
  }

  private func publishRunningActivity(command: String, startedAt: Date) {
    let preview = TerminalOutputSanitizer.singleLinePreview(command, maxLength: 32)
    let activity = LiveActivity(
      key: Self.runningActivityKey,
      title: preview.isEmpty ? L10n.string("Command") : preview,
      systemImage: "terminal",
      content: .elapsed(since: startedAt),
      priority: .standard,
      relevantContexts: [.development],
      action: LiveActivity.Action(title: L10n.string("Stop"), commandKey: CommandKey.stopCommand)
    )
    context.publish(activity)
  }

  private func publishCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: CommandKey.runCommand,
        title: L10n.string("Run Command…"),
        keywords: settings.values.shellModeEnabled
          ? ["terminal", "shell", "zsh", "run"]
          : ["terminal", "command", "run", "argv"],
        systemImage: "terminal"
      ) { [weak self] in
        self?.presentCommandInput()
      }
    ]

    if isRunning {
      commands.append(
        PluginCommand(
          key: CommandKey.stopCommand,
          title: L10n.string("Stop Running Command"),
          systemImage: "stop.fill"
        ) { [weak self] in
          self?.stopRunningCommand()
        }
      )
    }

    if hasCopyableOutput {
      commands.append(
        PluginCommand(
          key: CommandKey.copyOutput,
          title: L10n.string("Copy Last Output"),
          systemImage: "doc.on.doc"
        ) { [weak self] in
          self?.copyOutput()
        }
      )
    }

    if !history.isEmpty {
      commands.append(
        PluginCommand(
          key: CommandKey.clearHistory,
          title: L10n.string("Clear Terminal History"),
          systemImage: "trash"
        ) { [weak self] in
          self?.clearHistory()
        }
      )
    }

    for pinned in settings.values.pinnedCommands {
      let label = TerminalOutputSanitizer.singleLinePreview(pinned.command, maxLength: 40)
      commands.append(
        PluginCommand(
          key: CommandKey.pinnedPrefix + pinned.id.uuidString,
          title: L10n.format("Run: %@", label),
          keywords: pinned.usedShellMode
            ? ["terminal", "pinned", "shell"] : ["terminal", "pinned"],
          systemImage: "pin"
        ) { [weak self] in
          _ = self?.runPinned(pinned)
        }
      )
    }

    context.setCommands(commands)
  }
}
