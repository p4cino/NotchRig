import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Temporarily blocks keyboard and pointer input for safe keyboard/screen cleaning.
///
/// Always guarantees the `5× Esc` rolling failsafe, a hard-capped auto-unlock timeout
/// (`30...300` s), and immediate fail-open on tap disable, sleep, or plugin teardown.
public final class CleaningLockPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.cleaning-lock"),
    name: L10n.string("Cleaning Lock"),
    shortName: L10n.string("Clean Lock"),
    summary: L10n.string(
      "Temporarily locks input for safe cleaning with a 5× Esc failsafe and auto-unlock."),
    category: .system,
    systemImage: "lock.shield",
    isEnabledByDefault: false,
    permissions: [.accessibility],
    tabGroup: .system
  )

  private(set) var model: CleaningLockModel?
  private let inputGuard: any CleaningLockGuard
  private let permissions: any CleaningLockPermissionClient
  private let clock: CleaningLockClock

  #if os(macOS)
    public convenience init() {
      self.init(
        inputGuard: SystemCleaningLockGuard(),
        permissions: SystemCleaningLockPermissionClient(),
        clock: .system
      )
    }
  #endif

  init(
    inputGuard: any CleaningLockGuard,
    permissions: any CleaningLockPermissionClient,
    clock: CleaningLockClock
  ) {
    self.inputGuard = inputGuard
    self.permissions = permissions
    self.clock = clock
  }

  public func start(context: PluginContext) {
    model = CleaningLockModel(
      context: context,
      inputGuard: inputGuard,
      permissions: permissions,
      clock: clock
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(CleaningLockView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(CleaningLockSettingsView(model: $0)) }
    }
  #endif
}
