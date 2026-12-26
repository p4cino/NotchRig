/// Errors returned when acquiring a system sleep assertion fails.
enum SleepAssertionError: Error, Equatable, Sendable {
  case creationFailed(code: Int32)
}

/// Active handle for an acquired sleep assertion. Calling `release()` is idempotent.
@MainActor
protocol SleepAssertionToken: AnyObject {
  func release()
}

/// Creates sleep assertions, abstracted so tests can avoid mutating real power state.
@MainActor
protocol SleepAssertionDriver: AnyObject {
  func acquire(mode: KeepAwakeMode, reason: String) throws -> any SleepAssertionToken
}
