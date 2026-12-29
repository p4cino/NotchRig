import Foundation
import NotchPluginSDK
import Observation

/// Coordinates offline voice capture, lazy permission requests, intent parsing, mandatory
/// confirmation gating, execution across EventKit and sibling plugins, hotkey opt-in, and
/// synchronous teardown.
@Observable
@MainActor
final class VoiceCaptureModel {
  static let preferencesKey = "preferences"
  static let activityKey = "voice-capture"
  static let completionDisplayDuration: TimeInterval = 4

  private(set) var phase: VoiceCapturePhase = .idle
  private(set) var hotkeyConflict = false
  private(set) var isHotkeyRegistered = false
  let modelManager: VoiceModelManager
  /// Insert-into-active-app flow for dictations (PLG-VOICE-06).
  let insertion: VoiceInsertionModel
  /// The recording the user can read, summarize and hand on after `beginRecording()`.
  let workspace: VoiceTranscriptWorkspace

  var preferences: VoiceCapturePreferences {
    didSet {
      guard preferences != oldValue else { return }
      let clamped = VoiceCapturePreferences.clampTimeout(preferences.confirmationTimeoutSeconds)
      if clamped != preferences.confirmationTimeoutSeconds {
        preferences.confirmationTimeoutSeconds = clamped
      }
      savePreferences()
      if preferences.hotkeyEnabled != oldValue.hotkeyEnabled {
        syncHotkey()
      }
    }
  }

  /// Current availability status for the selected engine (pure check, prompts for nothing).
  var engineAvailability: VoiceTranscriberAvailability {
    transcriber.availability(for: preferences)
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let transcriber: any VoiceTranscriber
  @ObservationIgnored private let intentParser: any VoiceIntentParser
  @ObservationIgnored private let permissions: any VoicePermissionBridge
  @ObservationIgnored private let eventKit: any VoiceEventKitStore
  @ObservationIgnored private let dispatcher: VoicePluginDispatcher
  @ObservationIgnored private let hotkey: any VoiceHotkeyRegistrar
  @ObservationIgnored private let time: VoiceTimeSource

  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var lastCaptureMode = VoiceCaptureMode.command
  @ObservationIgnored private var generation = 0
  /// Text currently shown by the listening activity, so an unchanged partial is not republished.
  @ObservationIgnored private var publishedListeningText: String?
  @ObservationIgnored private var captureTask: Task<Void, Never>?
  @ObservationIgnored private var confirmationTimeoutTask: Task<Void, Never>?
  @ObservationIgnored private var clearTask: Task<Void, Never>?

  init(
    context: PluginContext,
    transcriber: any VoiceTranscriber,
    intentParser: any VoiceIntentParser,
    permissions: any VoicePermissionBridge,
    eventKit: any VoiceEventKitStore,
    dispatcher: VoicePluginDispatcher,
    hotkey: any VoiceHotkeyRegistrar,
    time: VoiceTimeSource,
    modelDownloader: any VoiceModelDownloader = NoOpVoiceModelDownloader(),
    modelsDirectory: URL = VoiceModelManager.defaultModelsDirectory(),
    insertServices: VoiceInsertServices? = nil,
    summarizer: any VoiceSummarizer = UnavailableVoiceSummarizer(),
    agentHandoff: any VoiceAgentHandoff = UnavailableVoiceAgentHandoff(),
    folderChooser: any VoiceFolderChooser = NoOpVoiceFolderChooser()
  ) {
    self.context = context
    self.transcriber = transcriber
    self.intentParser = intentParser
    self.permissions = permissions
    self.eventKit = eventKit
    self.dispatcher = dispatcher
    self.hotkey = hotkey
    self.time = time
    self.modelManager = VoiceModelManager(
      modelsDirectory: modelsDirectory,
      downloader: modelDownloader
    )
    self.insertion = VoiceInsertionModel(
      context: context,
      services: insertServices ?? .unavailable,
      time: time
    )
    self.workspace = VoiceTranscriptWorkspace(
      context: context,
      summarizer: summarizer,
      dispatcher: dispatcher,
      agentHandoff: agentHandoff,
      folderChooser: folderChooser
    )
    preferences = context.preference(forKey: Self.preferencesKey) ?? VoiceCapturePreferences()

    self.modelManager.bind(
      onSelectModel: { [weak self] path in
        guard let self, !self.isStopped else { return }
        self.preferences.whisperModelPath = path
      },
      onClearModelPath: { [weak self] in
        guard let self, !self.isStopped else { return }
        self.preferences.whisperModelPath = ""
      }
    )

    self.insertion.bind(onChange: { [weak self] in
      self?.insertionDidChange()
    })

    // Register global hotkey ONLY when the user explicitly opted in via Settings.
    if preferences.hotkeyEnabled {
      registerHotkey()
    }
    refreshCommands()
  }

  // MARK: User triggers

  /// Entry point for Command Palette and opt-in global hotkey (`⌥ Space`).
  ///
  /// - When idle / completed / failed: begins a new voice capture.
  /// - When listening: stops listening and finalizes transcription.
  /// - When awaiting confirmation: does NOT confirm automatically (prevents accidental bypass).
  func triggerFromShortcut() {
    guard !isStopped, context.isActive else { return }
    switch phase {
    case .idle, .completed, .failed:
      beginCapture()
    case .listening:
      finishListening()
    case .transcribing, .awaitingConfirmation, .executing:
      break
    }
  }

  /// Starts a lazy, fully offline capture cycle that is parsed into an action.
  func beginCapture() {
    startCapture(mode: .command)
  }

  /// Starts a dictation: the transcript is kept for "Insert into active app" instead of being parsed.
  func beginDictation() {
    startCapture(mode: .dictation)
  }

  /// Records speech and keeps the transcript as text in `workspace`, without parsing it into an
  /// action. Summaries and hand-offs are separate buttons on that text.
  func beginRecording() {
    startCapture(mode: .recording)
  }

  /// Asks the on-device model for a summary of the open recording. The user pressed the button.
  func summarizeRecording() {
    guard !isStopped, context.isActive else { return }
    workspace.summarize(
      useFoundationModels: preferences.useFoundationModels, language: preferences.language)
  }

  /// Repeats the capture that just failed, in the mode it had.
  func retryCapture() {
    startCapture(mode: lastCaptureMode)
  }

  /// Entry point of the Dictate command: starts, or stops listening when already listening.
  func triggerDictation() {
    guard !isStopped, context.isActive else { return }
    switch phase {
    case .idle, .completed, .failed:
      beginDictation()
    case .listening:
      finishListening()
    case .transcribing, .awaitingConfirmation, .executing:
      break
    }
  }

  private func startCapture(mode: VoiceCaptureMode) {
    guard !isStopped, context.isActive else { return }
    if case .listening = phase { return }
    if case .transcribing = phase { return }
    if case .executing = phase { return }
    // Recording again replaces the open note, and that would cancel an agent it started.
    if mode == .recording, workspace.isAgentRunning { return }

    lastCaptureMode = mode
    cancelBackgroundTasks()
    generation += 1
    let currentGeneration = generation
    let activePreferences = preferences

    // Fail fast on missing/invalid engine configuration BEFORE prompting for microphone access.
    let readiness = transcriber.availability(for: activePreferences)
    switch readiness {
    case .available:
      break
    case .modelUnavailable(let locale):
      fail(.onDeviceModelUnavailable(locale: locale))
      return
    case .notConfigured:
      fail(.whisperNotConfigured)
      return
    case .invalidConfiguration(let reason):
      fail(.whisperInvalidPath(reason))
      return
    }

    switch mode {
    case .dictation: insertion.beginDictation()
    case .command, .recording: insertion.discard()
    }

    phase = .listening(partialTranscript: "")
    publishListeningActivity(partial: "", isRecording: mode == .recording)
    refreshCommands()

    captureTask = context.run { [weak self] in
      await self?.runCaptureFlow(
        preferences: activePreferences, mode: mode, generation: currentGeneration)
    }
  }

  /// Stops active listening so transcription runs on captured audio (or completes Apple Speech).
  func finishListening() {
    guard !isStopped, context.isActive else { return }
    guard case .listening = phase else { return }
    transcriber.finishRecording()
  }

  /// Explicitly confirms a pending intent awaiting confirmation.
  ///
  /// Clears the pending state synchronously *before* awaiting execution so double-taps or a
  /// concurrent timeout can never execute the action twice.
  func confirm() {
    guard !isStopped, context.isActive else { return }
    guard case .awaitingConfirmation(let intent, _) = phase else { return }

    confirmationTimeoutTask?.cancel()
    confirmationTimeoutTask = nil
    generation += 1
    let currentGeneration = generation
    phase = .executing(intent)
    publishExecutingActivity(for: intent)
    refreshCommands()

    captureTask = context.run { [weak self] in
      await self?.execute(intent, generation: currentGeneration)
    }
  }

  /// Cancels any active capture, transcription, or pending confirmation without executing anything.
  func cancel() {
    guard !isStopped else { return }
    generation += 1
    cancelBackgroundTasks()
    transcriber.stop()
    insertion.discard()
    phase = .idle
    endListeningActivity()
    refreshCommands()
  }

  /// Synchronously releases audio engines, subprocesses, temp files, hotkey, tasks, commands, and
  /// Live Activity. Late callbacks are dropped via `isStopped` and `generation`.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation += 1
    cancelBackgroundTasks()
    modelManager.stop()
    workspace.stop()
    insertion.stop()
    transcriber.stop()
    hotkey.unregister()
    isHotkeyRegistered = false
    phase = .idle
    endListeningActivity()
    context.setCommands([])
  }

  // MARK: Capture & parse pipeline

  private func runCaptureFlow(
    preferences: VoiceCapturePreferences,
    mode: VoiceCaptureMode,
    generation expected: Int
  ) async {
    // 1. Lazily request Microphone permission through PluginContext.
    do {
      let micGranted = try await context.requestAccess(to: .microphone) { [permissions] in
        await permissions.requestMicrophone()
      }
      guard isCurrent(expected) else { return }
      guard micGranted else {
        fail(.microphoneDenied)
        return
      }
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch {
      guard isCurrent(expected) else { return }
      fail(.microphoneDenied)
      return
    }

    // 2. For Apple Speech, lazily request Speech Recognition permission too.
    if preferences.engine == .appleSpeech {
      do {
        let speechGranted = try await context.requestAccess(to: .speechRecognition) {
          [permissions] in
          await permissions.requestSpeechRecognition()
        }
        guard isCurrent(expected) else { return }
        guard speechGranted else {
          fail(.speechRecognitionDenied)
          return
        }
      } catch PluginContextError.inactive, is CancellationError {
        return
      } catch {
        guard isCurrent(expected) else { return }
        fail(.speechRecognitionDenied)
        return
      }
    }

    // 3. Run offline transcription.
    let transcript: String
    do {
      transcript = try await transcriber.transcribe(
        preferences: preferences,
        onPartial: { [weak self] partial in
          guard let self, self.isCurrent(expected) else { return }
          guard case .listening = self.phase else { return }
          let clean = VoiceTextSanitizer.cleanField(partial, maxLength: VoiceIntent.maxNotesLength)
          self.phase = .listening(partialTranscript: clean)
          // A dictation's words stay out of the Live Activity; the card in the notch shows them.
          // A dictated or recorded note is private: the notch strip shows no words of it.
          self.publishListeningActivity(
            partial: mode == .command ? clean : "", isRecording: mode == .recording)
        },
        onTranscribing: { [weak self] in
          guard let self, self.isCurrent(expected) else { return }
          self.phase = .transcribing
          self.publishTranscribingActivity()
          self.refreshCommands()
        }
      )
    } catch is CancellationError {
      return
    } catch let error as VoiceCaptureError {
      guard isCurrent(expected) else { return }
      if error == .cancelled { return }
      fail(error)
      return
    } catch {
      guard isCurrent(expected) else { return }
      fail(.audioEngineFailed(L10n.string("Transcription failed.")))
      return
    }

    guard isCurrent(expected) else { return }

    if mode == .recording {
      finishRecording(transcript, generation: expected)
      return
    }

    let trimmed = VoiceTextSanitizer.cleanField(transcript, maxLength: VoiceIntent.maxNotesLength)
    guard !trimmed.isEmpty else {
      fail(.emptyTranscript)
      return
    }

    // A dictation keeps the text for insertion and skips intent parsing and execution.
    if mode == .dictation {
      phase = .idle
      insertion.receive(transcript: trimmed)
      refreshCommands()
      return
    }

    // 4. Parse intent locally (Foundation Models if enabled & available, else deterministic fallback).
    phase = .transcribing
    publishTranscribingActivity()
    refreshCommands()

    let intent: VoiceIntent
    do {
      intent = try await intentParser.parse(
        trimmed,
        language: preferences.language,
        useFoundationModels: preferences.useFoundationModels,
        now: time.now(),
        calendar: time.calendar()
      )
    } catch is CancellationError {
      return
    } catch let error as VoiceCaptureError {
      guard isCurrent(expected) else { return }
      fail(error)
      return
    } catch {
      guard isCurrent(expected) else { return }
      fail(.unrecognizedIntent)
      return
    }

    guard isCurrent(expected) else { return }

    // 5. Enforce mandatory confirmation gate strictly on the domain type.
    if intent.requiresConfirmation {
      enterConfirmation(for: intent, timeoutSeconds: preferences.confirmationTimeoutSeconds)
      return
    }

    phase = .executing(intent)
    publishExecutingActivity(for: intent)
    refreshCommands()
    await execute(intent, generation: expected)
  }

  private func enterConfirmation(for intent: VoiceIntent, timeoutSeconds: Int) {
    let clamped = VoiceCapturePreferences.clampTimeout(timeoutSeconds)
    let startedAt = time.now()
    let expiresAt = startedAt.addingTimeInterval(TimeInterval(clamped))
    generation += 1
    let confirmGeneration = generation

    phase = .awaitingConfirmation(intent, expiresAt: expiresAt)
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.format("Confirm: %@", intent.kind.displayTitle),
        systemImage: intent.kind.systemImage,
        content: .countdown(startedAt...expiresAt),
        priority: .timeSensitive,
        action: LiveActivity.Action(title: L10n.string("Confirm"), commandKey: "voice.confirm")
      )
    )
    refreshCommands()

    confirmationTimeoutTask?.cancel()
    confirmationTimeoutTask = context.run { [weak self, time] in
      do {
        try await time.sleep(TimeInterval(clamped))
      } catch {
        return
      }
      guard !Task.isCancelled, let self, self.isCurrent(confirmGeneration) else { return }
      guard case .awaitingConfirmation = self.phase else { return }
      self.phase = .idle
      self.confirmationTimeoutTask = nil
      self.endListeningActivity()
      self.refreshCommands()
    }
  }

  // MARK: Action execution

  private func execute(_ intent: VoiceIntent, generation expected: Int) async {
    guard isCurrent(expected) else { return }

    switch intent.kind {
    case .reminder:
      await executeReminder(intent, generation: expected)
    case .calendarEvent:
      await executeCalendarEvent(intent, generation: expected)
    case .task:
      applyDispatchResult(
        dispatcher.addTask(intent.title, intent.date),
        successMessage: L10n.format("Added task: %@", intent.title),
        generation: expected
      )
    case .quickNote:
      applyDispatchResult(
        dispatcher.addNote(intent.notes ?? intent.title),
        successMessage: L10n.string("Saved quick note."),
        generation: expected
      )
    case .timer:
      let kind = intent.timerKind ?? .focus
      let label = kind == .pomodoro ? "Pomodoro" : L10n.string("Focus Timer")
      let message =
        if kind == .focus, let minutes = intent.timerDurationMinutes {
          L10n.format("Started Focus Timer (%lld min).", minutes)
        } else {
          L10n.format("Started %@.", label)
        }
      applyDispatchResult(
        dispatcher.startTimer(kind, intent.timerDurationMinutes),
        successMessage: message,
        generation: expected
      )
    case .bookmark:
      applyDispatchResult(
        dispatcher.saveBookmark(),
        successMessage: L10n.string("Saved active browser tab."),
        generation: expected
      )
    case .keepAwake:
      let action = intent.keepAwakeAction ?? .toggle
      let message =
        action == .stop
        ? L10n.string("Keep Awake turned off.")
        : (action == .toggle
          ? L10n.string("Toggled Keep Awake.")
          : L10n.format("Keep Awake: %@.", action.displayLabel))
      applyDispatchResult(
        dispatcher.keepAwake(action),
        successMessage: message,
        generation: expected
      )
    }
  }

  private func executeReminder(_ intent: VoiceIntent, generation expected: Int) async {
    await performEventKit(
      access: .reminders,
      request: { [permissions] in await permissions.requestReminders() },
      denied: .remindersDenied,
      success: L10n.format("Added reminder: %@", intent.title),
      generation: expected,
      write: {
        try await self.eventKit.createReminder(
          title: intent.title, notes: intent.notes, dueDate: intent.date)
      }
    )
  }

  private func executeCalendarEvent(_ intent: VoiceIntent, generation expected: Int) async {
    let start = intent.date ?? time.now()
    let end =
      intent.endDate
      ?? time.calendar().date(byAdding: .minute, value: 30, to: start)
      ?? start.addingTimeInterval(1800)
    await performEventKit(
      access: .calendars,
      request: { [permissions] in await permissions.requestCalendars() },
      denied: .calendarsDenied,
      success: L10n.format("Added event: %@", intent.title),
      generation: expected,
      write: {
        try await self.eventKit.createCalendarEvent(
          title: intent.title,
          notes: intent.notes,
          startDate: start,
          endDate: end,
          isAllDay: intent.isAllDay
        )
      }
    )
  }

  /// Requests access, runs one EventKit write and reports the outcome.
  ///
  /// The reminder and calendar paths were the same function twice: request, guard currency, guard
  /// the grant, write, complete, then the identical four-branch `catch` ladder. Keeping it in one
  /// place means a new EventKit action cannot get a different error story.
  private func performEventKit(
    access: PluginPermission,
    request: @escaping @MainActor () async -> Bool,
    denied: VoiceCaptureError,
    success: String,
    generation expected: Int,
    write: @escaping @MainActor () async throws -> Void
  ) async {
    do {
      let granted = try await context.requestAccess(to: access, using: request)
      guard isCurrent(expected) else { return }
      guard granted else {
        fail(denied)
        return
      }
      try await write()
      guard isCurrent(expected) else { return }
      complete(message: success, generation: expected)
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch let error as VoiceCaptureError {
      guard isCurrent(expected) else { return }
      fail(error)
    } catch {
      guard isCurrent(expected) else { return }
      fail(.eventKitFailed(error.localizedDescription))
    }
  }

  private func applyDispatchResult(
    _ result: VoiceDispatchResult,
    successMessage: String,
    generation expected: Int
  ) {
    guard isCurrent(expected) else { return }
    switch result {
    case .performed:
      complete(message: successMessage, generation: expected)
    case .unavailable(let pluginName):
      fail(.pluginUnavailable(pluginName))
    case .failed(let message):
      fail(.pluginActionFailed(message))
    }
  }

  private func complete(message: String, generation expected: Int) {
    guard isCurrent(expected) else { return }
    phase = .completed(message: message)
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Voice Capture"),
        systemImage: "checkmark.circle.fill",
        content: .text(message),
        priority: .ambient
      )
    )
    refreshCommands()

    clearTask?.cancel()
    clearTask = context.run { [weak self, time] in
      do {
        try await time.sleep(Self.completionDisplayDuration)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, self.isCurrent(expected) else { return }
      guard case .completed = self.phase else { return }
      self.phase = .idle
      self.clearTask = nil
      self.endListeningActivity()
      self.refreshCommands()
    }
  }

  private func fail(_ error: VoiceCaptureError) {
    guard !isStopped, context.isActive else { return }
    confirmationTimeoutTask?.cancel()
    confirmationTimeoutTask = nil
    clearTask?.cancel()
    clearTask = nil
    phase = .failed(error)
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Voice Capture"),
        systemImage: "exclamationmark.triangle.fill",
        content: .text(error.userMessage),
        priority: .standard
      )
    )
    refreshCommands()
  }

  // MARK: Hotkey

  private func syncHotkey() {
    guard !isStopped else { return }
    if preferences.hotkeyEnabled {
      registerHotkey()
    } else {
      hotkey.unregister()
      isHotkeyRegistered = false
      hotkeyConflict = false
    }
  }

  private func registerHotkey() {
    let ok = hotkey.register { [weak self] in
      self?.triggerFromShortcut()
    }
    isHotkeyRegistered = ok
    hotkeyConflict = !ok
  }

  // MARK: Helpers

  private func isCurrent(_ expected: Int) -> Bool {
    !isStopped && context.isActive && generation == expected
  }

  private func cancelBackgroundTasks() {
    captureTask?.cancel()
    captureTask = nil
    confirmationTimeoutTask?.cancel()
    confirmationTimeoutTask = nil
    clearTask?.cancel()
    clearTask = nil
  }

  /// Opens the recording in the workspace. Nothing is parsed, saved or sent.
  private func finishRecording(_ transcript: String, generation expected: Int) {
    guard isCurrent(expected) else { return }
    guard !VoiceTranscriptText.normalized(transcript).isEmpty else {
      fail(.emptyTranscript)
      return
    }
    workspace.open(transcript: transcript)
    phase = .idle
    endListeningActivity()
    refreshCommands()
  }

  /// Ends the listening activity and forgets the text it showed, so the next session publishes
  /// its first partial even when it reads the same as the last one.
  private func endListeningActivity() {
    publishedListeningText = nil
    context.endActivity(key: Self.activityKey)
  }

  private func publishListeningActivity(partial: String, isRecording: Bool = false) {
    // Partials arrive about ten times a second. Publishing on each one would write to the
    // coordinator and re-render the compact notch at that rate, which the host contract forbids,
    // and in dictation mode every write would carry the same empty text.
    let text =
      isRecording
      ? L10n.string("Recording…") : (partial.isEmpty ? L10n.string("Speak command…") : partial)
    guard text != publishedListeningText else { return }
    publishedListeningText = text
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Listening"),
        systemImage: "mic.fill",
        content: .text(text),
        priority: .timeSensitive,
        action: LiveActivity.Action(title: L10n.string("Stop"), commandKey: "voice.stop")
      )
    )
  }

  private func publishTranscribingActivity() {
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.string("Voice Capture"),
        systemImage: "waveform",
        content: .text(L10n.string("Processing…")),
        priority: .timeSensitive,
        action: LiveActivity.Action(title: L10n.string("Cancel"), commandKey: "voice.cancel")
      )
    )
  }

  private func publishExecutingActivity(for intent: VoiceIntent) {
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: intent.kind.displayTitle,
        systemImage: intent.kind.systemImage,
        content: .text(L10n.string("Saving…")),
        priority: .standard
      )
    )
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // Settings view may emit one trailing write after stop.
    } catch {
      assertionFailure("VoiceCapturePreferences must always be encodable: \(error)")
    }
  }

  /// Keeps the Command Palette and the Live Activity in step with the insertion state.
  private func insertionDidChange() {
    guard !isStopped, context.isActive else { return }
    refreshCommands()
    // Never clobber the activity of a capture that is in progress.
    switch phase {
    case .idle, .completed, .failed: break
    case .listening, .transcribing, .awaitingConfirmation, .executing: return
    }
    if insertion.hasPending {
      context.publish(insertionActivity())
    } else if let notice = insertion.clipboardNotice {
      context.publish(clipboardNoticeActivity(notice))
    } else if case .idle = phase {
      endListeningActivity()
    }
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: "voice.capture",
        title: L10n.string("Voice Command"),
        keywords: ["voice", "dictate", "speech", "microphone", "głos", "polecenie"],
        systemImage: "mic"
      ) { [weak self] in
        self?.triggerFromShortcut()
      },
      PluginCommand(
        key: "voice.dictate",
        title: L10n.string("Dictate into Active App"),
        keywords: ["voice", "dictate", "dictation", "insert", "type", "podyktuj", "wstaw"],
        systemImage: "text.cursor"
      ) { [weak self] in
        self?.triggerDictation()
      },
      PluginCommand(
        key: "voice.record",
        title: L10n.string("Record Voice Note"),
        keywords: ["voice", "record", "dictate", "summary", "nagranie", "notatka", "podsumowanie"],
        systemImage: "waveform"
      ) { [weak self] in
        self?.beginRecording()
      },
    ]

    switch phase {
    case .listening:
      commands.append(
        PluginCommand(
          key: "voice.stop",
          title: L10n.string("Stop Listening"),
          keywords: ["voice", "stop", "done"],
          systemImage: "stop.circle"
        ) { [weak self] in
          self?.finishListening()
        }
      )
      commands.append(
        PluginCommand(
          key: "voice.cancel",
          title: L10n.string("Cancel Voice Command"),
          keywords: ["voice", "cancel", "abort"],
          systemImage: "xmark"
        ) { [weak self] in
          self?.cancel()
        }
      )
    case .transcribing:
      commands.append(
        PluginCommand(
          key: "voice.cancel",
          title: L10n.string("Cancel Voice Command"),
          keywords: ["voice", "cancel", "abort"],
          systemImage: "xmark"
        ) { [weak self] in
          self?.cancel()
        }
      )
    case .awaitingConfirmation:
      commands.append(
        PluginCommand(
          key: "voice.confirm",
          title: L10n.string("Confirm Voice Command"),
          keywords: ["voice", "confirm", "approve", "yes"],
          systemImage: "checkmark.circle"
        ) { [weak self] in
          self?.confirm()
        }
      )
      commands.append(
        PluginCommand(
          key: "voice.cancel",
          title: L10n.string("Cancel Voice Command"),
          keywords: ["voice", "cancel", "reject", "no"],
          systemImage: "xmark"
        ) { [weak self] in
          self?.cancel()
        }
      )
    case .idle, .executing, .completed, .failed:
      break
    }

    commands.append(contentsOf: insertionCommands())
    context.setCommands(commands)
  }
}

/// Whether a capture is parsed into an action, kept as text to insert, or kept as a note to read,
/// summarize and hand on.
enum VoiceCaptureMode: Equatable, Sendable {
  case command
  case dictation
  case recording
}
