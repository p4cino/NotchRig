#if os(macOS)
  import Foundation
  import ServiceManagement

  /// `LaunchAtLoginService` backed by `SMAppService.mainApp` for bundled macOS apps.
  @MainActor
  public final class SystemLaunchAtLoginService: LaunchAtLoginService {
    private let service: SMAppService
    private let isBundledApp: () -> Bool

    public init(
      service: SMAppService = .mainApp,
      isBundledApp: @escaping () -> Bool = {
        Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
      }
    ) {
      self.service = service
      self.isBundledApp = isBundledApp
    }

    public var status: LaunchAtLoginStatus {
      guard isBundledApp() else { return .notFound }
      return LaunchAtLoginStatus(service.status)
    }

    public func register() throws {
      guard isBundledApp() else { return }
      try service.register()
    }

    public func unregister() throws {
      guard isBundledApp() else { return }
      try service.unregister()
    }

    public func openSystemSettings() {
      SMAppService.openSystemSettingsLoginItems()
    }
  }

  extension LaunchAtLoginStatus {
    init(_ status: SMAppService.Status) {
      switch status {
      case .enabled: self = .enabled
      case .notRegistered: self = .notRegistered
      case .requiresApproval: self = .requiresApproval
      case .notFound: self = .notFound
      @unknown default: self = .notFound
      }
    }
  }
#endif
