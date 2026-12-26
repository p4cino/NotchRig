import Foundation
import Observation

/// Mirrors `SMAppService.Status` without importing `ServiceManagement` in pure-Swift targets.
public enum LaunchAtLoginStatus: Equatable, Hashable, Sendable {
  case enabled
  case notRegistered
  case requiresApproval
  case notFound
}

/// Platform abstraction for querying and changing launch-at-login registration.
@MainActor
public protocol LaunchAtLoginService: AnyObject {
  var status: LaunchAtLoginStatus { get }
  func register() throws
  func unregister() throws
  func openSystemSettings()
}

/// Fallback service used on platforms or environments without launch-at-login support.
@MainActor
public final class UnavailableLaunchAtLoginService: LaunchAtLoginService {
  public init() {}

  public var status: LaunchAtLoginStatus { .notFound }

  public func register() throws {}

  public func unregister() throws {}

  public func openSystemSettings() {}
}

/// Observable controller coordinating launch-at-login state, errors, and System Settings handoff.
@Observable
@MainActor
public final class LaunchAtLoginController {
  public private(set) var status: LaunchAtLoginStatus
  public private(set) var lastError: String?

  @ObservationIgnored private let service: any LaunchAtLoginService

  public init(service: any LaunchAtLoginService) {
    self.service = service
    status = service.status
  }

  public var isEnabled: Bool {
    status == .enabled || status == .requiresApproval
  }

  public var isAvailable: Bool {
    status != .notFound
  }

  public func refresh() {
    let current = service.status
    if current != status || current == .enabled || current == .notFound {
      lastError = nil
    }
    status = current
  }

  public func setEnabled(_ enabled: Bool) {
    let current = service.status
    status = current
    if current == .notFound {
      lastError = nil
      return
    }
    lastError = nil
    do {
      if enabled {
        if current != .enabled {
          try service.register()
        }
      } else {
        if current != .notRegistered {
          try service.unregister()
        }
      }
      status = service.status
    } catch {
      let updated = service.status
      status = updated
      if updated != .notFound && updated != .requiresApproval {
        lastError = error.localizedDescription
      }
    }
  }

  public func openSystemSettings() {
    service.openSystemSettings()
  }
}
