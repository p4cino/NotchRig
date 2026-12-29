import Foundation
import NotchPluginSDK
import Observation

/// Inserts a dictated transcript into the app that was frontmost when dictation started.
///
/// Rules held here (PLG-VOICE-06):
/// - Never at `start()`: nothing is read, prompted or posted until the user presses Insert (or,
///   with the opt-in setting, after a dictation, and then only if Accessibility is already granted).
/// - Never activates Notch Hub or any other app; it only reads who is frontmost.
/// - Never inserts into a secure field, into Notch Hub's own windows, or (without an explicit
///   confirmation) into an app other than the dictation-time one.
/// - Accessibility route first; the clipboard route only when the user enabled it, with the
///   original pasteboard restored (immediately on `stop()`) unless somebody changed it meanwhile.
/// - The transcript is held in memory only and never logged.
@Observable
@MainActor
final class VoiceInsertionModel {
  static let preferencesKey = "insert-preferences"
  static let promptedKey = "insert-accessibility-prompted"
  /// A dictation that is not inserted is dropped from memory after this long.
  static let pendingLifetime: TimeInterval = 120
  static let resultDisplayDuration: TimeInterval = 4
  /// How long a paste waits for Notch Hub's own key window to resign before it gives up.
  static let ownWindowResignInterval: TimeInterval = 0.05
  static let ownWindowResignAttempts = 10
  /// A warning that the clipboard was damaged stays visible longer than a plain success.
  static let noticeDisplayDuration: TimeInterval = 12
  static var restoreFailedNotice: String {
    L10n.string("Your previous clipboard could not be restored.")
  }

  private(set) var state: VoiceInsertState = .idle
  private(set) var pending: VoicePendingDictation?
  /// Set when the original clipboard could not be written back after a paste.
  private(set) var clipboardNotice: String?

  var preferences: VoiceInsertPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
    }
  }

  var hasPending: Bool { pending != nil }

  /// The app the dictation started in, for display ("Insert into Notes").
  var targetName: String? { pending?.target?.name }

  /// At most 120 characters of the transcript, for the card in the expanded notch.
  var previewText: String? {
    guard let text = pending?.text else { return nil }
    return text.count > 120 ? String(text.prefix(120)) + "…" : text
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: VoiceInsertServices
  @ObservationIgnored private let time: VoiceTimeSource
  @ObservationIgnored private var onChange: @MainActor () -> Void = {}

  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var rememberedTarget: VoiceInsertTarget?
  @ObservationIgnored private var confirmedTarget: VoiceInsertTarget?
  @ObservationIgnored private var insertTask: Task<Void, Never>?
  @ObservationIgnored private var expiryTask: Task<Void, Never>?
  @ObservationIgnored private var resultTask: Task<Void, Never>?
  @ObservationIgnored private var restoreTask: Task<Void, Never>?
  @ObservationIgnored private var pendingRestore: PendingRestore?

  private struct PendingRestore {
    let snapshot: VoicePasteboardSnapshot
    let expectedChangeCount: Int
  }

  init(context: PluginContext, services: VoiceInsertServices, time: VoiceTimeSource) {
    self.context = context
    self.services = services
    self.time = time
    preferences =
      context.preference(VoiceInsertPreferences.self, forKey: Self.preferencesKey)
      ?? VoiceInsertPreferences()
  }

  /// Called after every observable change so the owner can refresh commands and the activity.
  func bind(onChange: @escaping @MainActor () -> Void) {
    self.onChange = onChange
  }

  // MARK: Dictation lifecycle

  /// Remembers the frontmost app when dictation starts and drops any older dictation.
  func beginDictation() {
    guard !isStopped, context.isActive else { return }
    discard()
    let frontmost = services.apps.frontmostApplication()
    if let frontmost, services.apps.ownIdentity.matches(frontmost) {
      rememberedTarget = nil
    } else {
      rememberedTarget = frontmost
    }
  }

  /// Holds a finished transcript for insertion. With the opt-in setting it inserts right away.
  func receive(transcript: String) {
    guard !isStopped, context.isActive else { return }
    guard !transcript.isEmpty else { return }
    pending = VoicePendingDictation(text: transcript, target: rememberedTarget)
    confirmedTarget = nil
    state = .idle
    clipboardNotice = nil
    armExpiry()
    changed()
    if preferences.insertAutomaticallyAfterDictation {
      startInsert(userInitiated: false)
    }
  }

  /// Drops the dictation from memory and clears the state.
  func discard() {
    generation += 1
    insertTask?.cancel()
    insertTask = nil
    expiryTask?.cancel()
    expiryTask = nil
    resultTask?.cancel()
    resultTask = nil
    let hadContent = pending != nil || state != .idle
    pending = nil
    confirmedTarget = nil
    state = .idle
    if hadContent { changed() }
  }

  // MARK: User actions

  /// The user pressed Insert.
  func insert() {
    startInsert(userInitiated: true)
  }

  /// The user confirmed inserting into the app that is frontmost now ("Target changed").
  func confirmChangedTarget() {
    guard !isStopped, context.isActive else { return }
    guard case .needsConfirmation(let current) = state else { return }
    confirmedTarget = current
    startInsert(userInitiated: true)
  }

  func openAccessibilitySettings() {
    guard !isStopped, context.isActive else { return }
    services.settings.openAccessibilitySettings()
  }

  /// Synchronously releases every task and puts the user's pasteboard back if it is still ours.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation += 1
    insertTask?.cancel()
    insertTask = nil
    expiryTask?.cancel()
    expiryTask = nil
    resultTask?.cancel()
    resultTask = nil
    completePendingRestore()
    pending = nil
    confirmedTarget = nil
    rememberedTarget = nil
    state = .idle
    onChange = {}
  }

  // MARK: Insert flow

  private func startInsert(userInitiated: Bool) {
    guard !isStopped, context.isActive else { return }
    guard pending != nil else {
      state = .failed(.nothingToInsert)
      changed()
      return
    }
    guard !state.isBusy else { return }

    generation += 1
    let expected = generation
    resultTask?.cancel()
    resultTask = nil
    insertTask?.cancel()
    insertTask = context.run { [weak self] in
      await self?.performInsert(userInitiated: userInitiated, generation: expected)
    }
  }

  private func performInsert(userInitiated: Bool, generation expected: Int) async {
    guard isCurrent(expected), let dictation = pending else { return }

    // 1. Accessibility trust. The prompt is shown once, and only after a button press.
    if !services.accessibility.isTrusted() {
      guard userInitiated else {
        // The automatic path never prompts: the user has not pressed Insert yet.
        fail(.accessibilityNeedsPrompt)
        return
      }
      guard await obtainTrust(generation: expected) else { return }
    }
    guard isCurrent(expected) else { return }

    // 2. Is the frontmost app the one dictation started in?
    let decision = VoiceInsertTargetPolicy.evaluate(
      remembered: dictation.target,
      current: services.apps.frontmostApplication(),
      own: services.apps.ownIdentity,
      confirmed: confirmedTarget
    )
    let target: VoiceInsertTarget
    switch decision {
    case .proceed(let resolved):
      target = resolved
    case .requiresConfirmation(let current):
      confirmedTarget = nil
      state = .needsConfirmation(current: current)
      changed()
      return
    case .refuseOwnApp:
      fail(.ownApplication)
      return
    case .noFrontmostApp:
      fail(.noFrontmostApp)
      return
    }

    // 3. Plan the route from what Accessibility says about the focused element.
    state = .inserting
    changed()
    let route = VoiceInsertRoutePolicy.plan(
      probe: services.accessibility.probeFocusedElement(of: target.processID),
      target: target,
      isSecureInputActive: services.accessibility.isSecureEventInputEnabled(),
      allowPasteFallback: preferences.allowClipboardPasteFallback
    )

    switch route {
    case .refuse(let error):
      fail(error)
    case .accessibility:
      await insertViaAccessibility(dictation.text, target: target, generation: expected)
    case .pasteboard:
      await insertViaPasteboard(dictation.text, target: target, generation: expected)
    }
  }

  /// Shows the system prompt the first time and deep-links to System Settings afterwards.
  /// Returns `true` only when access is granted by now.
  private func obtainTrust(generation expected: Int) async -> Bool {
    let alreadyPrompted = context.preference(Bool.self, forKey: Self.promptedKey) ?? false
    guard !alreadyPrompted else {
      services.settings.openAccessibilitySettings()
      fail(.accessibilityNotGranted)
      return false
    }

    state = .requestingPermission
    changed()
    do {
      try context.setPreference(true, forKey: Self.promptedKey)
    } catch {
      // Inactive context: nothing else to do; the guard below drops the flow.
    }

    let granted: Bool
    do {
      granted = try await context.requestAccess(to: .accessibility) { [services] in
        if services.accessibility.isTrusted() { return true }
        return services.accessibility.requestTrustPrompt()
      }
    } catch {
      if isCurrent(expected) { fail(.accessibilityNotGranted) }
      return false
    }
    guard isCurrent(expected) else { return false }
    guard granted else {
      fail(.accessibilityPromptShown)
      return false
    }
    return true
  }

  private func insertViaAccessibility(
    _ text: String,
    target: VoiceInsertTarget,
    generation expected: Int
  ) async {
    let status = services.accessibility.setSelectedText(
      text, inFocusedElementOf: target.processID)
    if status == .success {
      succeed(.accessibility)
      return
    }
    let error = VoiceInsertErrorMapper.error(forWrite: status)
    if preferences.allowClipboardPasteFallback,
      VoiceInsertErrorMapper.allowsPasteFallback(after: error)
    {
      await insertViaPasteboard(text, target: target, generation: expected)
    } else {
      fail(error)
    }
  }

  /// The clipboard route. Everything from the field re-check to the key event is synchronous, so a
  /// `stop()` can never land halfway and the original contents are always accounted for.
  private func insertViaPasteboard(
    _ text: String,
    target: VoiceInsertTarget,
    generation expected: Int
  ) async {
    // A previous paste may still be waiting to restore; put its original back first so that this
    // snapshot is the user's data and not our own transient text.
    completePendingRestore()

    // Cmd+V goes to the key window. When one of Notch Hub's own panels (for example the Command
    // Palette that just ran this command) is still key, give it a moment to resign; never paste
    // into it.
    var waits = 0
    while services.apps.isOwnWindowKey {
      guard waits < Self.ownWindowResignAttempts else {
        fail(.ownApplication)
        return
      }
      waits += 1
      do {
        try await time.sleep(Self.ownWindowResignInterval)
      } catch {
        return
      }
      guard isCurrent(expected) else { return }
    }

    // From here to the key event nothing suspends. The target must still be the frontmost app and
    // its focused field must be verified again: it may have changed since the first probe, and a
    // failed Accessibility write says nothing about whether the field is safe to paste into.
    guard let current = services.apps.frontmostApplication(), current.isSameApp(as: target) else {
      fail(.targetUnavailable)
      return
    }
    // Cmd+V goes to the system's key window: another app's non-activating panel can be key while
    // the target is still frontmost. When the system tells us who has focus, it must be the target.
    if let focusedPID = services.accessibility.systemFocusedProcessID(),
      focusedPID != target.processID
    {
      fail(.targetUnavailable)
      return
    }
    let recheck = VoiceInsertRoutePolicy.plan(
      probe: services.accessibility.probeFocusedElement(of: target.processID),
      target: target,
      isSecureInputActive: services.accessibility.isSecureEventInputEnabled(),
      allowPasteFallback: true
    )
    if case .refuse(let error) = recheck {
      fail(error)
      return
    }

    let pasteboard = services.pasteboard
    let snapshot = pasteboard.snapshot()
    guard VoicePasteboardPolicy.canRestore(snapshot) else {
      fail(.clipboardNotRestorable)
      return
    }
    guard let writtenChangeCount = pasteboard.writeTransientText(text) else {
      // The write may have cleared the pasteboard before failing; put the original back.
      if !pasteboard.restore(snapshot) {
        clipboardNotice = Self.restoreFailedNotice
      }
      fail(.clipboardWriteFailed)
      return
    }

    pendingRestore = PendingRestore(snapshot: snapshot, expectedChangeCount: writtenChangeCount)

    guard services.keystrokes.postPasteShortcut() else {
      completePendingRestore()
      fail(.keystrokeFailed)
      return
    }

    scheduleRestore()
    succeed(.pasteboard)
  }

  private func scheduleRestore() {
    restoreTask?.cancel()
    restoreTask = context.run { [weak self, time] in
      do {
        try await time.sleep(VoicePasteboardPolicy.restoreDelay)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !self.isStopped else { return }
      self.completePendingRestore()
    }
  }

  /// Restores the original pasteboard now if it is still holding our transient text. A no-op when
  /// nothing is pending. Used by the delayed restore, by the next paste and by `stop()`.
  private func completePendingRestore() {
    restoreTask?.cancel()
    restoreTask = nil
    guard let restore = pendingRestore else { return }
    pendingRestore = nil

    let decision = VoicePasteboardPolicy.restoreDecision(
      expectedChangeCount: restore.expectedChangeCount,
      currentChangeCount: services.pasteboard.changeCount
    )
    guard decision == .restore else { return }
    if !services.pasteboard.restore(restore.snapshot) {
      clipboardNotice = Self.restoreFailedNotice
      if !isStopped {
        // The paste has already succeeded and its result row may be about to clear: keep the
        // warning on screen long enough to be read.
        if case .inserted = state { scheduleResultClear(after: Self.noticeDisplayDuration) }
        changed()
      }
    }
  }

  // MARK: Results

  private func succeed(_ method: VoiceInsertMethod) {
    pending = nil
    confirmedTarget = nil
    expiryTask?.cancel()
    expiryTask = nil
    state = .inserted(method)
    changed()
    scheduleResultClear()
  }

  private func fail(_ error: VoiceInsertError) {
    guard !isStopped, context.isActive else { return }
    // A confirmation only ever covers one attempt.
    confirmedTarget = nil
    state = .failed(error)
    changed()
  }

  private func scheduleResultClear(
    after duration: TimeInterval = VoiceInsertionModel.resultDisplayDuration
  ) {
    resultTask?.cancel()
    resultTask = context.run { [weak self, time] in
      do {
        try await time.sleep(duration)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !self.isStopped else { return }
      guard case .inserted = self.state else { return }
      self.state = .idle
      self.clipboardNotice = nil
      self.resultTask = nil
      self.changed()
    }
  }

  private func armExpiry() {
    expiryTask?.cancel()
    expiryTask = context.run { [weak self, time] in
      do {
        try await time.sleep(Self.pendingLifetime)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !self.isStopped else { return }
      if self.state.isBusy {
        self.armExpiry()
      } else {
        self.discard()
      }
    }
  }

  // MARK: Helpers

  private func isCurrent(_ expected: Int) -> Bool {
    !isStopped && context.isActive && generation == expected
  }

  private func changed() {
    guard !isStopped else { return }
    onChange()
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // The settings view may emit one trailing write after stop.
    } catch {
      assertionFailure("VoiceInsertPreferences must always be encodable: \(error)")
    }
  }
}
