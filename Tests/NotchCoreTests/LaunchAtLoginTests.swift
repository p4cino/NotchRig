import Foundation
import Testing

@testable import NotchCore

#if os(macOS)
  import ServiceManagement
#endif

@MainActor
struct LaunchAtLoginTests {
  @Test func enablesDisablesAndIsIdempotent() {
    let service = MockLaunchAtLoginService(status: .notRegistered)
    let controller = LaunchAtLoginController(service: service)

    #expect(controller.status == .notRegistered)
    #expect(controller.isAvailable)
    #expect(!controller.isEnabled)
    #expect(controller.lastError == nil)

    controller.setEnabled(true)
    #expect(controller.status == .enabled)
    #expect(controller.isEnabled)
    #expect(controller.lastError == nil)
    #expect(service.registerCount == 1)
    #expect(service.unregisterCount == 0)

    controller.setEnabled(true)
    #expect(controller.status == .enabled)
    #expect(service.registerCount == 1)

    controller.setEnabled(false)
    #expect(controller.status == .notRegistered)
    #expect(!controller.isEnabled)
    #expect(controller.lastError == nil)
    #expect(service.unregisterCount == 1)

    controller.setEnabled(false)
    #expect(controller.status == .notRegistered)
    #expect(service.unregisterCount == 1)
  }

  @Test func handlesRequiresApprovalWithoutErrorAndSupportsUnregisterAndExternalApproval() {
    let service = MockLaunchAtLoginService(status: .notRegistered)
    service.onRegister = {
      service.status = .requiresApproval
    }
    let controller = LaunchAtLoginController(service: service)

    controller.setEnabled(true)
    #expect(controller.status == .requiresApproval)
    #expect(controller.isEnabled)
    #expect(controller.isAvailable)
    #expect(controller.lastError == nil)
    #expect(service.registerCount == 1)

    controller.openSystemSettings()
    #expect(service.openSystemSettingsCount == 1)

    controller.setEnabled(false)
    #expect(controller.status == .notRegistered)
    #expect(!controller.isEnabled)
    #expect(service.unregisterCount == 1)

    controller.setEnabled(true)
    #expect(controller.status == .requiresApproval)
    service.status = .enabled
    controller.refresh()
    #expect(controller.status == .enabled)
    #expect(controller.isEnabled)
    #expect(controller.lastError == nil)
  }

  @Test func handlesRequiresApprovalWhenRegisterThrows() {
    let service = MockLaunchAtLoginService(status: .notRegistered)
    service.onRegister = {
      service.status = .requiresApproval
      throw StubError.failed("Approval required")
    }
    let controller = LaunchAtLoginController(service: service)

    controller.setEnabled(true)
    #expect(controller.status == .requiresApproval)
    #expect(controller.isEnabled)
    #expect(controller.lastError == nil)
    #expect(service.registerCount == 1)

    controller.openSystemSettings()
    #expect(service.openSystemSettingsCount == 1)

    controller.setEnabled(false)
    #expect(controller.status == .notRegistered)
    #expect(!controller.isEnabled)
    #expect(service.unregisterCount == 1)
  }

  @Test func refreshReflectsExternalSystemSettingsChanges() {
    let service = MockLaunchAtLoginService(status: .enabled)
    let controller = LaunchAtLoginController(service: service)

    #expect(controller.status == .enabled)
    #expect(controller.isEnabled)

    service.status = .notRegistered
    controller.refresh()
    #expect(controller.status == .notRegistered)
    #expect(!controller.isEnabled)

    service.status = .enabled
    controller.refresh()
    #expect(controller.status == .enabled)
    #expect(controller.isEnabled)
  }

  @Test func notFoundDisablesRegistrationAndIgnoresToggles() {
    let service = MockLaunchAtLoginService(status: .notFound)
    let controller = LaunchAtLoginController(service: service)

    #expect(controller.status == .notFound)
    #expect(!controller.isAvailable)
    #expect(!controller.isEnabled)
    #expect(controller.lastError == nil)

    controller.setEnabled(true)
    #expect(controller.status == .notFound)
    #expect(controller.lastError == nil)
    #expect(service.registerCount == 0)
    #expect(service.unregisterCount == 0)

    controller.setEnabled(false)
    #expect(controller.status == .notFound)
    #expect(controller.lastError == nil)
    #expect(service.registerCount == 0)
    #expect(service.unregisterCount == 0)
  }

  @Test func recordsAndClearsErrorsOnSuccessOrExternalRefresh() {
    let service = MockLaunchAtLoginService(status: .notRegistered)
    service.onRegister = {
      throw StubError.failed("Register failed")
    }
    let controller = LaunchAtLoginController(service: service)

    controller.setEnabled(true)
    #expect(controller.status == .notRegistered)
    #expect(controller.lastError == "Register failed")

    // Re-reading the same failed state does not drop the error prematurely.
    controller.refresh()
    #expect(controller.lastError == "Register failed")

    // Succeeding clears the error.
    service.onRegister = nil
    controller.setEnabled(true)
    #expect(controller.status == .enabled)
    #expect(controller.lastError == nil)

    // Unregister failure sets lastError while remaining enabled, cleared by external refresh.
    service.onUnregister = {
      throw StubError.failed("Unregister failed")
    }
    controller.setEnabled(false)
    #expect(controller.status == .enabled)
    #expect(controller.lastError == "Unregister failed")

    service.status = .notRegistered
    controller.refresh()
    #expect(controller.status == .notRegistered)
    #expect(controller.lastError == nil)
  }

  @Test func unavailableServiceNoOpsSafely() throws {
    let service = UnavailableLaunchAtLoginService()
    #expect(service.status == .notFound)
    try service.register()
    try service.unregister()
    service.openSystemSettings()

    let controller = LaunchAtLoginController(service: service)
    #expect(!controller.isAvailable)
    #expect(!controller.isEnabled)
    controller.setEnabled(true)
    controller.setEnabled(false)
    controller.refresh()
    controller.openSystemSettings()
    #expect(controller.status == .notFound)
    #expect(controller.lastError == nil)
  }

  #if os(macOS)
    @Test func mapsAllSMAppServiceStatuses() {
      #expect(LaunchAtLoginStatus(SMAppService.Status.enabled) == .enabled)
      #expect(LaunchAtLoginStatus(SMAppService.Status.notRegistered) == .notRegistered)
      #expect(LaunchAtLoginStatus(SMAppService.Status.requiresApproval) == .requiresApproval)
      #expect(LaunchAtLoginStatus(SMAppService.Status.notFound) == .notFound)
    }

    @Test func unbundledSystemServiceReportsNotFoundAndIgnoresMutations() throws {
      let service = SystemLaunchAtLoginService(isBundledApp: { false })
      #expect(service.status == .notFound)
      try service.register()
      try service.unregister()
      #expect(service.status == .notFound)
    }
  #endif
}

@MainActor
private final class MockLaunchAtLoginService: LaunchAtLoginService {
  var status: LaunchAtLoginStatus
  var registerCount = 0
  var unregisterCount = 0
  var openSystemSettingsCount = 0
  var onRegister: (() throws -> Void)?
  var onUnregister: (() throws -> Void)?

  init(status: LaunchAtLoginStatus) {
    self.status = status
  }

  func register() throws {
    registerCount += 1
    if let onRegister {
      try onRegister()
    } else {
      status = .enabled
    }
  }

  func unregister() throws {
    unregisterCount += 1
    if let onUnregister {
      try onUnregister()
    } else {
      status = .notRegistered
    }
  }

  func openSystemSettings() {
    openSystemSettingsCount += 1
  }
}

private enum StubError: Error, LocalizedError {
  case failed(String)

  var errorDescription: String? {
    switch self {
    case .failed(let message): message
    }
  }
}
