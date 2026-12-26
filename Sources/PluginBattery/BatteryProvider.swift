/// Platform abstraction for reading battery state and observing power source changes.
@MainActor
protocol BatteryProvider: AnyObject {
  func readSnapshot() -> BatterySnapshot
  func startObserving(_ onChange: @escaping @MainActor () -> Void)
  func stopObserving()
}
