#if os(macOS)
  import AppKit
  import CoreLocation

  /// The only code that touches CoreLocation.
  ///
  /// Creating this object does nothing. The `CLLocationManager` is created when the user's press
  /// reaches `requestAuthorization()` or `requestFix()` and is released as soon as the answer, the
  /// fix, an error, the timeout or `cancel()` ends the request. There is one fix and no updates.
  @MainActor
  final class CoreLocationProvider: NSObject, LocationProvider {
    static let fixTimeout: Duration = .seconds(20)

    private var manager: CLLocationManager?
    /// `CLLocationManager.delegate` is weak, so the provider keeps the delegate alive.
    private var delegate: Delegate?
    private var authorizationContinuation: CheckedContinuation<LocationAuthorization, Never>?
    private var fixContinuation: CheckedContinuation<LocationFix, any Error>?
    private var timeoutTask: Task<Void, Never>?

    func requestAuthorization() async -> LocationAuthorization {
      guard !Task.isCancelled else { return .undetermined }
      let manager = makeManager()
      let current = Self.authorization(of: manager.authorizationStatus)
      if current != .undetermined {
        // Already answered: nothing will be shown, and the manager is no longer needed unless
        // a fix follows.
        if current != .authorized { releaseManager() }
        return current
      }
      // The notch panel never becomes active, and the system shows the prompt only for an
      // active app.
      NSApplication.shared.activate()
      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          authorizationContinuation = continuation
          manager.requestWhenInUseAuthorization()
        }
      } onCancel: {
        Task { @MainActor [weak self] in self?.cancel() }
      }
    }

    func requestFix() async throws -> LocationFix {
      try Task.checkCancellation()
      let manager = self.manager ?? makeManager()
      manager.desiredAccuracy = kCLLocationAccuracyKilometer
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          fixContinuation = continuation
          timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: Self.fixTimeout)
            guard !Task.isCancelled else { return }
            self?.finishFix(.failure(LocationError.timedOut))
          }
          manager.requestLocation()
        }
      } onCancel: {
        Task { @MainActor [weak self] in self?.cancel() }
      }
    }

    func cancel() {
      if let continuation = authorizationContinuation {
        authorizationContinuation = nil
        continuation.resume(returning: .undetermined)
      }
      finishFix(.failure(CancellationError()))
      releaseManager()
    }

    // MARK: Delegate

    fileprivate func authorizationChanged() {
      guard let manager, let continuation = authorizationContinuation else { return }
      let answer = Self.authorization(of: manager.authorizationStatus)
      guard answer != .undetermined else { return }
      authorizationContinuation = nil
      if answer != .authorized { releaseManager() }
      continuation.resume(returning: answer)
    }

    fileprivate func finishFix(_ result: Result<LocationFix, any Error>) {
      timeoutTask?.cancel()
      timeoutTask = nil
      guard let continuation = fixContinuation else { return }
      fixContinuation = nil
      releaseManager()
      continuation.resume(with: result)
    }

    // MARK: Manager

    private func makeManager() -> CLLocationManager {
      releaseManager()
      let manager = CLLocationManager()
      let delegate = Delegate(owner: self)
      manager.delegate = delegate
      self.delegate = delegate
      self.manager = manager
      return manager
    }

    private func releaseManager() {
      manager?.delegate = nil
      manager = nil
      delegate = nil
    }

    private static func authorization(of status: CLAuthorizationStatus) -> LocationAuthorization {
      switch status {
      case .notDetermined: .undetermined
      case .restricted: .restricted
      case .denied: .denied
      case .authorizedAlways, .authorizedWhenInUse: .authorized
      @unknown default: .restricted
      }
    }
  }

  /// Forwards the manager's callbacks to the provider on the main actor.
  private final class Delegate: NSObject, CLLocationManagerDelegate {
    private weak var owner: CoreLocationProvider?

    init(owner: CoreLocationProvider) {
      self.owner = owner
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
      Task { @MainActor [owner] in owner?.authorizationChanged() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
      guard let location = locations.last else { return }
      let fix = LocationFix(
        latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
      Task { @MainActor [owner] in owner?.finishFix(.success(fix)) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
      let failure: LocationError = (error as? CLError)?.code == .denied ? .denied : .unavailable
      Task { @MainActor [owner] in owner?.finishFix(.failure(failure)) }
    }
  }
#endif
