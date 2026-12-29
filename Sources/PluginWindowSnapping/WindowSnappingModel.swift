import Foundation
import NotchPluginSDK
import Observation

/// Coordinates lazy Accessibility permission prompts, snap actions, Command Palette commands, and
/// the optional drag-to-top-edge watcher.
@Observable
@MainActor
public final class WindowSnappingModel {
  static let configurationKey = "configuration"

  public private(set) var configuration: WindowSnappingConfiguration
  public private(set) var notice: String?

  public var isDragToTopEnabled: Bool { configuration.isDragToTopEnabled }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let snapper: any WindowSnapper
  @ObservationIgnored private let permissions: any WindowSnapPermissionClient
  @ObservationIgnored private let dragWatcher: any DragToTopWatcher
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    snapper: any WindowSnapper,
    permissions: any WindowSnapPermissionClient,
    dragWatcher: any DragToTopWatcher
  ) {
    self.context = context
    self.snapper = snapper
    self.permissions = permissions
    self.dragWatcher = dragWatcher
    self.configuration =
      context.preference(WindowSnappingConfiguration.self, forKey: Self.configurationKey)
      ?? WindowSnappingConfiguration()
    registerCommands()

    // Never prompt at start(). Only attach the drag watcher if the user explicitly enabled it in a
    // prior session AND Accessibility trust is already granted passively.
    if configuration.isDragToTopEnabled && permissions.isTrusted() {
      startDragWatcher()
    }
  }

  /// Lazily requests Accessibility permission if needed and snaps the focused window to `zone`.
  @discardableResult
  public func snap(_ zone: SnapZone) async -> Bool {
    guard !isStopped, context.isActive else { return false }

    let granted: Bool
    do {
      granted = try await context.requestAccess(to: .accessibility) { [permissions] in
        if permissions.isTrusted() { return true }
        return permissions.requestAccess()
      }
    } catch PluginContextError.inactive, is CancellationError {
      return false
    } catch {
      notice = L10n.string("Could not verify Accessibility permission.")
      return false
    }

    guard !isStopped, context.isActive else { return false }
    guard granted else {
      notice = L10n.string(
        "Allow Accessibility in System Settings › Privacy & Security to snap windows.")
      return false
    }

    return applySnap(zone)
  }

  /// Enables or disables the optional drag-to-top-edge watcher. Enabling requests Accessibility
  /// lazily and stays OFF if denied.
  public func setDragToTopEnabled(_ enabled: Bool) async {
    guard !isStopped, context.isActive else { return }

    if !enabled {
      dragWatcher.stop()
      configuration.isDragToTopEnabled = false
      saveConfiguration()
      notice = L10n.string("Drag-to-top snapping disabled.")
      return
    }

    let granted: Bool
    do {
      granted = try await context.requestAccess(to: .accessibility) { [permissions] in
        if permissions.isTrusted() { return true }
        return permissions.requestAccess()
      }
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch {
      notice = L10n.string("Could not verify Accessibility permission.")
      return
    }

    guard !isStopped, context.isActive else { return }
    guard granted else {
      configuration.isDragToTopEnabled = false
      dragWatcher.stop()
      saveConfiguration()
      notice = L10n.string("Allow Accessibility to enable drag-to-top snapping.")
      return
    }

    configuration.isDragToTopEnabled = true
    saveConfiguration()
    startDragWatcher()
    notice = L10n.string("Drag-to-top snapping enabled.")
  }

  public func stop() {
    isStopped = true
    dragWatcher.stop()
    context.setCommands([])
  }

  private func applySnap(_ zone: SnapZone) -> Bool {
    let displays = snapper.displays()
    guard !displays.isEmpty else {
      notice = WindowSnapError.noDisplaysAvailable.description
      return false
    }

    let currentFrame: SnapRect
    switch snapper.focusedWindowFrame() {
    case .success(let frame):
      currentFrame = frame
    case .failure(let error):
      notice = error.description
      return false
    }

    guard
      let targetAX = WindowSnapGeometry.snapTargetAXRect(
        for: zone,
        windowAXFrame: currentFrame,
        displays: displays
      )
    else {
      notice = WindowSnapError.noDisplaysAvailable.description
      return false
    }

    switch snapper.setFocusedWindowFrame(targetAX) {
    case .success:
      notice = L10n.format("Snapped window to %@.", zone.title)
      return true
    case .failure(let error):
      notice = error.description
      return false
    }
  }

  private func startDragWatcher() {
    dragWatcher.start { [weak self] zone in
      guard let self, !self.isStopped, self.context.isActive, self.permissions.isTrusted() else {
        return
      }
      _ = self.applySnap(zone)
    }
  }

  private func registerCommands() {
    let commands = SnapZone.allCases.map { zone in
      PluginCommand(
        key: "window-snap.\(zone.rawValue)",
        title: L10n.format("Snap Window: %@", zone.title),
        keywords: ["window", "snap", "tile", "resize", zone.rawValue.lowercased()],
        systemImage: zone.systemImage
      ) { [weak self] in
        guard let self else { return }
        self.context.run { [weak self] in
          _ = await self?.snap(zone)
        }
      }
    }
    context.setCommands(commands)
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // Settings view can emit one final update during teardown.
    } catch {
      assertionFailure("WindowSnappingConfiguration must be encodable: \(error)")
    }
  }
}
