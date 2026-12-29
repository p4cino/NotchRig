import Foundation
import NotchPluginSDK
import Observation

/// One "Recognize Text from Screen" run at a time: permission, region, capture, Vision, result.
///
/// Nothing here runs until the user triggers it, and nothing runs at rest. The captured image lives
/// only inside one task and is released right after recognition, on every exit path.
@Observable
@MainActor
final class ScreenOCRModel {
  static let startCommandKey = "clipboard.ocr.screen"
  static let cancelCommandKey = "clipboard.ocr.screen.cancel"
  static let copyCommandKey = "clipboard.ocr.screen.copy"
  static let settingsCommandKey = "clipboard.ocr.screen.settings"
  static let activityKey = "screen-ocr"
  /// How long the result stays in the activity strip, so a run started from the Command Palette is
  /// not silent. It also ends on Copy, Close, a new run and stop.
  static let resultActivityLifetime: TimeInterval = 30
  static let problemActivityLifetime: TimeInterval = 12
  /// Gives the window server a moment to drop the overlay before the screen is captured.
  static let captureSettleDelay: TimeInterval = 0.1

  private(set) var state: ScreenOCRState = .idle
  /// Set after the user copied the current result; cleared by any new result or option change.
  private(set) var isCopied = false
  /// Show the result as one paragraph instead of one row per recognised line.
  var joinsLines = false {
    didSet { if joinsLines != oldValue { isCopied = false } }
  }

  /// Called after every state change so the owner can refresh the Command Palette.
  @ObservationIgnored var onChange: @MainActor () -> Void = {}
  /// Puts `text` on the clipboard. Only ever called from ``copy()``.
  @ObservationIgnored var copyHandler: @MainActor (String) -> Void = { _ in }
  /// The recognition languages, read at the moment of each run so a settings change applies at once.
  @ObservationIgnored var languagesProvider: @MainActor () -> [String] = {
    OCRLanguagePreset.polishAndEnglish.languages
  }

  /// The recognised text as currently shown, or `nil` when there is no result.
  var displayText: String? {
    guard case .result(let result) = state else { return nil }
    return joinsLines ? result.joinedText : result.text
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: ScreenOCRServices
  @ObservationIgnored private let time: ClipboardTimeSource
  @ObservationIgnored private var flowTask: Task<Void, Never>?
  @ObservationIgnored private var activityTask: Task<Void, Never>?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    services: ScreenOCRServices,
    time: ClipboardTimeSource
  ) {
    self.context = context
    self.services = services
    self.time = time
  }

  // MARK: User actions

  /// Starts a run. A run that is already going is replaced, except while the system prompt is open:
  /// a second request would only stack another prompt.
  func recognizeFromScreen() {
    guard !isStopped, state != .requestingPermission else { return }
    invalidateRun()
    endActivity()
    isCopied = false
    generation += 1
    let current = generation
    flowTask = context.run { [weak self] in
      await self?.run(generation: current)
    }
  }

  /// Cancels a run in progress: closes the overlay and drops any image.
  func cancel() {
    guard state.isBusy else { return }
    invalidateRun()
    setState(.idle)
  }

  /// Puts the shown text on the clipboard.
  func copy() {
    guard !isStopped, let text = displayText else { return }
    copyHandler(text)
    isCopied = true
    endActivity()
    onChange()
  }

  /// Forgets the result or the error and returns to the idle state.
  func dismiss() {
    guard !isStopped else { return }
    invalidateRun()
    endActivity()
    isCopied = false
    setState(.idle)
  }

  func openSystemSettings() {
    guard !isStopped else { return }
    services.systemSettings.openScreenRecordingSettings()
    endActivity()
  }

  /// Synchronous teardown: the overlay closes, the task is cancelled, the text is forgotten.
  func stop() {
    isStopped = true
    invalidateRun()
    activityTask?.cancel()
    activityTask = nil
    context.endActivity(key: Self.activityKey)
    isCopied = false
    state = .idle
  }

  // MARK: Commands

  /// The Command Palette entries that depend on the current state.
  func commands() -> [PluginCommand] {
    var commands = [
      PluginCommand(
        key: Self.startCommandKey,
        title: L10n.string("Recognize Text from Screen"),
        keywords: ["ocr", "screen", "capture", "text", "screenshot", "region", "area"],
        systemImage: "viewfinder.rectangular",
        perform: { [weak self] in self?.recognizeFromScreen() }
      )
    ]
    if state.isBusy {
      commands.append(
        PluginCommand(
          key: Self.cancelCommandKey,
          title: L10n.string("Cancel Screen Text Recognition"),
          keywords: ["ocr", "screen", "cancel", "stop"],
          systemImage: "xmark.circle",
          perform: { [weak self] in self?.cancel() }
        ))
    }
    if case .result = state {
      commands.append(
        PluginCommand(
          key: Self.copyCommandKey,
          title: L10n.string("Copy Recognized Screen Text"),
          keywords: ["ocr", "screen", "copy", "text"],
          systemImage: "doc.on.doc",
          perform: { [weak self] in self?.copy() }
        ))
    }
    if case .failed(.permissionDenied) = state {
      commands.append(
        PluginCommand(
          key: Self.settingsCommandKey,
          title: L10n.string("Open Screen Recording Settings"),
          keywords: ["ocr", "screen", "recording", "permission", "privacy"],
          systemImage: "gearshape",
          perform: { [weak self] in self?.openSystemSettings() }
        ))
    }
    return commands
  }

  // MARK: Run

  private func run(generation current: Int) async {
    if !services.permission.isGranted {
      setState(.requestingPermission)
      let permission = services.permission
      let isGranted: Bool
      do {
        isGranted = try await context.requestAccess(to: .screenRecording) {
          await permission.requestAccess()
        }
      } catch {
        return
      }
      guard isCurrent(current) else { return }
      guard isGranted else {
        fail(.permissionDenied)
        return
      }
    }

    setState(.selecting)
    let selection = await services.selector.selectRegion(
      hidesFromScreenCapture: services.hidesFromScreenCapture())
    guard isCurrent(current) else { return }
    guard let selection else {
      setState(.idle)
      return
    }

    setState(.recognizing)
    do {
      try await time.sleep(Self.captureSettleDelay)
      guard isCurrent(current) else { return }
      let image = try await services.capturer.capture(selection)
      defer { image.release() }
      guard isCurrent(current) else { return }
      let recognized = try await services.recognizer.recognizeText(
        in: image, languages: languagesProvider())
      guard isCurrent(current) else { return }
      guard let text = ScreenOCRTextProcessor.process(lines: [recognized.text]) else {
        fail(.noTextFound)
        return
      }
      succeed(text)
    } catch {
      guard isCurrent(current) else { return }
      if let failure = ScreenOCRFailure.map(error) {
        fail(failure)
      } else {
        setState(.idle)
      }
    }
  }

  private func isCurrent(_ current: Int) -> Bool {
    !isStopped && !Task.isCancelled && generation == current
  }

  private func invalidateRun() {
    generation += 1
    flowTask?.cancel()
    flowTask = nil
    services.selector.dismiss()
  }

  private func succeed(_ text: ScreenOCRText) {
    flowTask = nil
    setState(.result(text))
    let message =
      text.lineCount == 1
      ? L10n.string("1 line recognized")
      : L10n.format("%lld lines recognized", text.lineCount)
    announce(
      text: message,
      action: LiveActivity.Action(title: L10n.string("Copy"), commandKey: Self.copyCommandKey),
      lifetime: Self.resultActivityLifetime)
  }

  private func fail(_ failure: ScreenOCRFailure) {
    flowTask = nil
    setState(.failed(failure))
    switch failure {
    case .permissionDenied:
      announce(
        text: L10n.string("Screen Recording is off"),
        action: LiveActivity.Action(
          title: L10n.string("Settings"), commandKey: Self.settingsCommandKey),
        lifetime: Self.problemActivityLifetime)
    case .noTextFound:
      announce(
        text: L10n.string("No text found"), action: nil, lifetime: Self.problemActivityLifetime)
    case .noDisplay, .captureFailed, .recognitionFailed:
      announce(
        text: L10n.string("Recognition failed"), action: nil, lifetime: Self.problemActivityLifetime
      )
    }
  }

  private func setState(_ newState: ScreenOCRState) {
    guard state != newState else { return }
    state = newState
    onChange()
  }

  // MARK: Activity

  /// One short activity so a run started from the Command Palette is not silent. It ends by itself
  /// after `lifetime`: one armed sleep, cancelled by every other exit.
  private func announce(text: String, action: LiveActivity.Action?, lifetime: TimeInterval) {
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Screen text"),
        systemImage: "viewfinder.rectangular",
        content: .text(text),
        priority: .standard,
        action: action
      ))
    activityTask?.cancel()
    activityTask = context.run { [weak self, sleep = time.sleep] in
      do {
        try await sleep(lifetime)
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      self.endActivity()
    }
  }

  private func endActivity() {
    activityTask?.cancel()
    activityTask = nil
    context.endActivity(key: Self.activityKey)
  }
}
