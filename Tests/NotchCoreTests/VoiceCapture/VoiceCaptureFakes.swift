import Foundation
import NotchPluginSDK
import Synchronization

@testable import PluginVoiceCapture

final class VoiceCaptureMemoryStore: KeyValueStore, Sendable {
  private let storage = Mutex<[String: Data]>([:])

  func data(forKey key: String) -> Data? {
    storage.withLock { $0[key] }
  }

  func setData(_ data: Data?, forKey key: String) {
    storage.withLock { $0[key] = data }
  }
}

@MainActor
final class VoiceCaptureFakeHost: PluginHost {
  private(set) var activities: [String: LiveActivity] = [:]
  private(set) var endedKeys: [String] = []
  private(set) var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.removeValue(forKey: key)
    endedKeys.append(key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }

  func performCommand(_ key: String) -> Bool {
    guard let cmd = commands.first(where: { $0.key == key }) else { return false }
    cmd.perform()
    return true
  }
}

/// Safer manual clock using UUID-keyed waiters so cancellation never double-resumes!
final class VoiceCaptureClock: Sendable {
  private struct State {
    var now: Date
    var waiters: [UUID: (deadline: Date, continuation: CheckedContinuation<Void, any Error>)] = [:]
  }

  private let state: Mutex<State>
  let calendar: Calendar

  init(
    start: Date = Date(timeIntervalSince1970: 1_760_000_000),
    timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!
  ) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    self.calendar = cal
    self.state = Mutex(State(now: start))
  }

  var now: Date {
    state.withLock { $0.now }
  }

  var pendingWaiterCount: Int {
    state.withLock { $0.waiters.count }
  }

  var timeSource: VoiceTimeSource {
    VoiceTimeSource(
      now: { [self] in self.now },
      calendar: { [self] in self.calendar },
      sleep: { [self] seconds in try await self.sleep(seconds) }
    )
  }

  func sleep(_ seconds: TimeInterval) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let cancelled = state.withLock { s -> Bool in
          if Task.isCancelled { return true }
          s.waiters[id] = (s.now.addingTimeInterval(seconds), continuation)
          return false
        }
        if cancelled {
          continuation.resume(throwing: CancellationError())
        }
      }
    } onCancel: {
      let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.continuation.resume(throwing: CancellationError())
    }
  }

  func advance(by seconds: TimeInterval) {
    let ready: [CheckedContinuation<Void, any Error>] = state.withLock { s in
      s.now = s.now.addingTimeInterval(seconds)
      let ids = s.waiters.filter { $0.value.deadline <= s.now }.map(\.key)
      return ids.compactMap { s.waiters.removeValue(forKey: $0)?.continuation }
    }
    for continuation in ready {
      continuation.resume()
    }
  }
}

final class VoiceCaptureFakeTranscriber: VoiceTranscriber, Sendable {
  struct State {
    var availability: VoiceTranscriberAvailability = .available
    var result: Result<String, any Error> = .success("add task buy milk")
    var partials: [String] = []
    var holdUntilFinished = false
    var transcribeCalls = 0
    var finishCalls = 0
    var stopCalls = 0
    var pendingContinuation: CheckedContinuation<String, any Error>?
  }

  let state = Mutex(State())

  func availability(for preferences: VoiceCapturePreferences) -> VoiceTranscriberAvailability {
    state.withLock { $0.availability }
  }

  func transcribe(
    preferences: VoiceCapturePreferences,
    onPartial: @escaping @MainActor @Sendable (String) -> Void,
    onTranscribing: @escaping @MainActor @Sendable () -> Void
  ) async throws -> String {
    let (partials, result, hold) = state.withLock { s in
      s.transcribeCalls += 1
      return (s.partials, s.result, s.holdUntilFinished)
    }
    for partial in partials {
      await onPartial(partial)
    }
    if hold {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          state.withLock { s in
            if s.stopCalls > 0 {
              continuation.resume(throwing: CancellationError())
            } else {
              s.pendingContinuation = continuation
            }
          }
        }
      } onCancel: {
        let cont = state.withLock { s -> CheckedContinuation<String, any Error>? in
          let c = s.pendingContinuation
          s.pendingContinuation = nil
          return c
        }
        cont?.resume(throwing: CancellationError())
      }
    }
    await onTranscribing()
    return try result.get()
  }

  @MainActor
  func finishRecording() {
    let (cont, result) = state.withLock {
      s -> (CheckedContinuation<String, any Error>?, Result<String, any Error>) in
      s.finishCalls += 1
      let c = s.pendingContinuation
      s.pendingContinuation = nil
      return (c, s.result)
    }
    cont?.resume(with: result)
  }

  @MainActor
  func stop() {
    let cont = state.withLock { s -> CheckedContinuation<String, any Error>? in
      s.stopCalls += 1
      let c = s.pendingContinuation
      s.pendingContinuation = nil
      return c
    }
    cont?.resume(throwing: CancellationError())
  }
}

final class VoiceCaptureFakePermissions: VoicePermissionBridge, Sendable {
  struct State {
    var micGranted = true
    var speechGranted = true
    var remindersGranted = true
    var calendarsGranted = true
    var micCalls = 0
    var speechCalls = 0
    var remindersCalls = 0
    var calendarsCalls = 0
    var holdMicPrompt = false
    var pendingMic: CheckedContinuation<Bool, Never>?
  }

  let state = Mutex(State())

  func requestMicrophone() async -> Bool {
    let hold = state.withLock { s -> Bool in
      s.micCalls += 1
      return s.holdMicPrompt
    }
    if hold {
      return await withCheckedContinuation { continuation in
        state.withLock { $0.pendingMic = continuation }
      }
    }
    return state.withLock { $0.micGranted }
  }

  func resolvePendingMic(_ granted: Bool) {
    let cont = state.withLock { s -> CheckedContinuation<Bool, Never>? in
      let c = s.pendingMic
      s.pendingMic = nil
      return c
    }
    cont?.resume(returning: granted)
  }

  func requestSpeechRecognition() async -> Bool {
    state.withLock { s in
      s.speechCalls += 1
      return s.speechGranted
    }
  }

  func requestReminders() async -> Bool {
    state.withLock { s in
      s.remindersCalls += 1
      return s.remindersGranted
    }
  }

  func requestCalendars() async -> Bool {
    state.withLock { s in
      s.calendarsCalls += 1
      return s.calendarsGranted
    }
  }
}

final class VoiceCaptureFakeEventKit: VoiceEventKitStore, Sendable {
  struct SavedReminder: Equatable, Sendable {
    let title: String
    let notes: String?
    let dueDate: Date?
  }

  struct SavedEvent: Equatable, Sendable {
    let title: String
    let notes: String?
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
  }

  struct State {
    var reminders: [SavedReminder] = []
    var events: [SavedEvent] = []
    var errorToThrow: (any Error)?
  }

  let state = Mutex(State())

  func createReminder(title: String, notes: String?, dueDate: Date?) async throws {
    try state.withLock { s in
      if let err = s.errorToThrow { throw err }
      s.reminders.append(SavedReminder(title: title, notes: notes, dueDate: dueDate))
    }
  }

  func createCalendarEvent(
    title: String,
    notes: String?,
    startDate: Date,
    endDate: Date,
    isAllDay: Bool
  ) async throws {
    try state.withLock { s in
      if let err = s.errorToThrow { throw err }
      s.events.append(
        SavedEvent(
          title: title, notes: notes, startDate: startDate, endDate: endDate, isAllDay: isAllDay))
    }
  }
}

final class VoiceCaptureFakeParser: VoiceIntentParser, Sendable {
  struct State {
    var result: Result<VoiceIntent, any Error>?
    var calls = 0
  }

  let state = Mutex(State())
  private let fallback = RuleBasedVoiceIntentParser()

  func parse(
    _ transcript: String,
    language: VoiceLanguage,
    useFoundationModels: Bool,
    now: Date,
    calendar: Calendar
  ) async throws -> VoiceIntent {
    let custom = state.withLock { s -> Result<VoiceIntent, any Error>? in
      s.calls += 1
      return s.result
    }
    if let custom {
      return try custom.get()
    }
    return try fallback.parseSync(transcript, language: language, now: now, calendar: calendar)
  }
}

@MainActor
final class VoiceCaptureFakeHotkey: VoiceHotkeyRegistrar {
  var shouldSucceed = true
  private(set) var registerCalls = 0
  private(set) var unregisterCalls = 0
  private(set) var isRegistered = false
  private var onTrigger: (@MainActor () -> Void)?

  func register(onTrigger: @escaping @MainActor @Sendable () -> Void) -> Bool {
    registerCalls += 1
    guard shouldSucceed else {
      isRegistered = false
      return false
    }
    self.onTrigger = onTrigger
    isRegistered = true
    return true
  }

  func unregister() {
    unregisterCalls += 1
    isRegistered = false
    onTrigger = nil
  }

  func fire() {
    onTrigger?()
  }
}

@MainActor
final class VoiceCaptureDispatchRecorder {
  var tasks: [(title: String, scheduledOn: Date?)] = []
  var notes: [String] = []
  var timers: [VoiceTimerKind] = []
  var timerDurations: [Int?] = []
  var bookmarkCalls = 0
  var keepAwakeActions: [VoiceKeepAwakeAction] = []
  var nextResult: VoiceDispatchResult = .performed

  var dispatcher: VoicePluginDispatcher {
    VoicePluginDispatcher(
      addTask: { [weak self] title, date in
        guard let self else { return .unavailable(pluginName: "Tasks & Planner") }
        if self.nextResult == .performed { self.tasks.append((title, date)) }
        return self.nextResult
      },
      addNote: { [weak self] text in
        guard let self else { return .unavailable(pluginName: "Tasks & Planner") }
        if self.nextResult == .performed { self.notes.append(text) }
        return self.nextResult
      },
      startTimer: { [weak self] kind, durationMinutes in
        guard let self else { return .unavailable(pluginName: "Timers") }
        if self.nextResult == .performed {
          self.timers.append(kind)
          self.timerDurations.append(durationMinutes)
        }
        return self.nextResult
      },
      saveBookmark: { [weak self] in
        guard let self else { return .unavailable(pluginName: "Bookmarks") }
        if self.nextResult == .performed { self.bookmarkCalls += 1 }
        return self.nextResult
      },
      keepAwake: { [weak self] action in
        guard let self else { return .unavailable(pluginName: "Keep Awake") }
        if self.nextResult == .performed { self.keepAwakeActions.append(action) }
        return self.nextResult
      }
    )
  }
}
