import Foundation
import NotchPluginSDK
import Observation

/// State and behaviour of the timers: one focus timer or Pomodoro, plus an independent stopwatch.
@Observable
@MainActor
final class TimersModel {
  enum SessionKind: Hashable, Sendable {
    case focus
    case pomodoro(PomodoroPhase)
  }

  struct Session: Hashable, Sendable {
    var kind: SessionKind
    var countdown: Countdown
  }

  static let configurationKey = "configuration"
  static let completionNoticeDuration: TimeInterval = 8

  private(set) var session: Session?
  private(set) var stopwatch: Stopwatch?
  var configuration: TimersConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let time: TimeSource
  /// Waits for the current countdown to end. At most one exists, and none while paused or idle.
  @ObservationIgnored private var driver: Task<Void, Never>?

  init(context: PluginContext, time: TimeSource) {
    self.context = context
    self.time = time
    configuration = context.preference(forKey: Self.configurationKey) ?? TimersConfiguration()
    refreshCommands()
  }

  // MARK: Focus timer and Pomodoro

  func startFocus() {
    let duration = TimeInterval(max(1, configuration.focusMinutes) * 60)
    begin(Session(kind: .focus, countdown: Countdown(duration: duration, startingAt: time.now())))
  }

  func startPomodoro() {
    begin(pomodoroSession(.first))
  }

  /// Ends the current Pomodoro phase early.
  func skipPhase() {
    guard case .pomodoro(let phase) = session?.kind else { return }
    begin(pomodoroSession(phase.next(configuration)))
  }

  func toggleSessionPause() {
    guard var session else { return }
    if session.countdown.isPaused {
      session.countdown.resume(at: time.now())
    } else {
      session.countdown.pause(at: time.now())
    }
    begin(session)
  }

  func cancelSession() {
    driver?.cancel()
    driver = nil
    session = nil
    context.endActivity(key: ActivityKey.session)
    refreshCommands()
  }

  // MARK: Stopwatch

  func startStopwatch() {
    setStopwatch(Stopwatch(startingAt: time.now()))
  }

  func toggleStopwatchPause() {
    guard var stopwatch else { return }
    if stopwatch.isPaused {
      stopwatch.resume(at: time.now())
    } else {
      stopwatch.pause(at: time.now())
    }
    setStopwatch(stopwatch)
  }

  func recordLap() {
    guard var stopwatch, !stopwatch.isPaused else { return }
    stopwatch.recordLap(at: time.now())
    setStopwatch(stopwatch)
  }

  func resetStopwatch() {
    setStopwatch(nil)
  }

  // MARK: Session driver

  /// Makes `newSession` current and restarts the driver to match it.
  private func begin(_ newSession: Session) {
    driver?.cancel()
    driver = nil
    session = newSession
    context.publish(newSession.liveActivity(at: time.now()))
    refreshCommands()
    if !newSession.countdown.isPaused {
      driver = context.run { [weak self, time] in
        // Loops because the system clock may be set back while waiting.
        while !Task.isCancelled, let remaining = self?.remainingTime, remaining > 0 {
          do {
            try await time.sleep(remaining)
          } catch {
            return
          }
        }
        guard !Task.isCancelled else { return }
        await self?.completeCountdown()
      }
    }
  }

  private var remainingTime: TimeInterval? {
    session?.countdown.remaining(at: time.now())
  }

  private func completeCountdown() async {
    switch session?.kind {
    case .pomodoro(let phase):
      begin(pomodoroSession(phase.next(configuration)))
    case .focus:
      await finishFocus()
    case nil:
      break
    }
  }

  private func finishFocus() async {
    session = nil
    refreshCommands()
    context.publish(.focusComplete)
    do {
      try await time.sleep(Self.completionNoticeDuration)
    } catch {
      return
    }
    guard !Task.isCancelled else { return }
    context.endActivity(key: ActivityKey.session)
  }

  private func pomodoroSession(_ phase: PomodoroPhase) -> Session {
    let countdown = Countdown(duration: phase.duration(configuration), startingAt: time.now())
    return Session(kind: .pomodoro(phase), countdown: countdown)
  }

  private func setStopwatch(_ newValue: Stopwatch?) {
    stopwatch = newValue
    if let newValue {
      context.publish(newValue.liveActivity)
    } else {
      context.endActivity(key: ActivityKey.stopwatch)
    }
    refreshCommands()
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("TimersConfiguration must always be encodable: \(error)")
    }
  }

  // MARK: Commands

  /// Offers only the actions that make sense in the current state.
  private func refreshCommands() {
    var commands = [
      command("focus.start", "Start Focus Timer", ["countdown", "deep work"], "timer") {
        $0.startFocus()
      },
      command("pomodoro.start", "Start Pomodoro", ["focus", "break"], "repeat") {
        $0.startPomodoro()
      },
    ]
    if let session {
      let isPaused = session.countdown.isPaused
      commands.append(
        command(
          "session.toggle", isPaused ? "Resume Timer" : "Pause Timer", ["focus", "pomodoro"],
          isPaused ? "play" : "pause"
        ) { $0.toggleSessionPause() })
      commands.append(
        command("session.cancel", "Cancel Timer", ["stop", "focus", "pomodoro"], "xmark") {
          $0.cancelSession()
        })
      if case .pomodoro = session.kind {
        commands.append(
          command("pomodoro.skip", "Skip Pomodoro Phase", ["next", "break"], "forward.end") {
            $0.skipPhase()
          })
      }
    }
    if let stopwatch {
      let isPaused = stopwatch.isPaused
      commands.append(
        command(
          "stopwatch.toggle", isPaused ? "Resume Stopwatch" : "Pause Stopwatch", [],
          isPaused ? "play" : "pause"
        ) { $0.toggleStopwatchPause() })
      if !isPaused {
        commands.append(
          command("stopwatch.lap", "Record Lap", ["stopwatch", "split"], "flag") {
            $0.recordLap()
          })
      }
      commands.append(
        command("stopwatch.reset", "Reset Stopwatch", ["stop", "clear"], "arrow.counterclockwise") {
          $0.resetStopwatch()
        })
    } else {
      commands.append(
        command("stopwatch.start", "Start Stopwatch", ["elapsed"], "stopwatch") {
          $0.startStopwatch()
        })
    }
    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (TimersModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
