import Foundation
import NotchPluginSDK
import Testing

@testable import NotchCore

@MainActor
struct FileDropTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let receiver = DropLog()
  private let files = [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b.txt")]

  private func registerPlugins() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }
    try hub.plugins.register(DropPlugin.self) { [receiver] in DropPlugin(log: receiver) }
  }

  @Test func dragExpandsNotchOnReceivingPlugin() throws {
    try registerPlugins()
    #expect(hub.expandedPlugin == ProbePlugin.manifest.id)

    #expect(hub.fileDragEntered())
    #expect(hub.host.mode == .expanded)
    #expect(hub.expandedPlugin == DropPlugin.manifest.id)

    #expect(hub.receiveDroppedFiles(files))
    #expect(receiver.drops == [files])
    #expect(hub.host.mode == .expanded)
  }

  @Test func dragWithoutReceiverLeavesNotchAlone() throws {
    try hub.plugins.register(ProbePlugin.self) { ProbePlugin(probe: Probe()) }

    #expect(!hub.fileDragEntered())
    #expect(hub.host.mode == .compact)
    #expect(!hub.receiveDroppedFiles(files))
  }

  @Test func disabledReceiverGetsNothing() throws {
    try registerPlugins()
    #expect(hub.fileDragEntered())
    hub.plugins.setEnabled(false, for: DropPlugin.manifest.id)

    #expect(!hub.receiveDroppedFiles(files))
    #expect(!hub.fileDragEntered())
    #expect(receiver.drops.isEmpty)
  }

  @Test func openReceiverKeepsTheDropForItself() throws {
    try registerPlugins()
    try hub.plugins.register(OtherDropPlugin.self) { [receiver] in OtherDropPlugin(log: receiver) }
    #expect(hub.fileDropTarget == DropPlugin.manifest.id)

    hub.host.expand()
    hub.host.selectedPlugin = OtherDropPlugin.manifest.id
    #expect(hub.fileDropTarget == OtherDropPlugin.manifest.id)
  }

  @Test func commandPaletteIgnoresDragsAndEmptyDropsAreRefused() throws {
    try registerPlugins()
    #expect(!hub.receiveDroppedFiles([]))

    hub.host.openCommandPalette()
    #expect(!hub.fileDragEntered())
    #expect(!hub.receiveDroppedFiles(files))
    #expect(hub.host.mode == .commandPalette)
    #expect(receiver.drops.isEmpty)
  }
}

@MainActor
private final class DropLog {
  var drops: [[URL]] = []
}

private class DropPlugin: FileDropReceiver {
  class var manifest: PluginManifest {
    PluginManifest(
      id: PluginID("test.drop"), name: "Drop", summary: "Accepts files.", category: .system,
      systemImage: "ant")
  }

  private let log: DropLog

  required init(log: DropLog) {
    self.log = log
  }

  func start(context: PluginContext) {}
  func stop() {}

  func receiveDroppedFiles(_ urls: [URL]) {
    log.drops.append(urls)
  }
}

private final class OtherDropPlugin: DropPlugin {
  override class var manifest: PluginManifest {
    PluginManifest(
      id: PluginID("test.drop.other"), name: "Other", summary: "Accepts files.", category: .system,
      systemImage: "ant")
  }
}
