import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore

#if os(macOS)
  @testable import PluginClipboardOCR
  @testable import PluginCloudUpload
  @testable import PluginLANShare
#endif

@MainActor
struct FileDropRouterTests {
  private let anything = RoutePlugin.anything.id
  private let images = RoutePlugin.images.id
  private let documents = RoutePlugin.documents.id

  private func router(
    open: PluginID? = nil, lastUsed: PluginID? = nil, _ plugins: [RoutePlugin] = RoutePlugin.all
  ) -> FileDropRouter {
    FileDropRouter(
      candidates: plugins.map { .init(id: $0.id, offer: $0.offer) }, open: open,
      lastUsed: lastUsed)
  }

  private func urls(_ names: String...) -> [URL] {
    names.map { URL(filePath: "/tmp").appending(path: $0) }
  }

  @Test func noReceiverRefusesTheDrag() {
    #expect(router([]).route(for: urls("a.png")) == .refuse)
  }

  @Test func theOnlyPluginThatTakesAllTheFilesGetsThem() {
    #expect(router().route(for: urls("a.png", "b.zip")) == .direct(anything))
    #expect(router().route(for: urls("deck.key")) == .direct(anything))
  }

  @Test func severalPluginsMakeTheUserChooseInTabOrder() {
    let route = router().route(for: urls("a.png"))
    #expect(route.choiceIDs == [anything, images])
    #expect(router().route(for: urls("a.pdf")).choiceIDs == [anything, documents])
  }

  @Test func theLastUsedPluginComesFirst() {
    let route = router(lastUsed: images).route(for: urls("a.png"))
    #expect(route.choiceIDs == [images, anything])
  }

  @Test func theOpenPluginKeepsTheDropWhenItQualifies() {
    #expect(router(open: images).route(for: urls("a.png")) == .direct(images))
    #expect(router(open: anything).route(for: urls("a.png")) == .direct(anything))
    // An open plugin that cannot take the files does not get them.
    #expect(router(open: images).route(for: urls("a.zip")) == .direct(anything))
  }

  @Test func filesNotKnownYetOfferEveryPlugin() {
    #expect(router().route(for: []).choiceIDs == [anything, images, documents])
  }

  @Test func aPluginMustTakeEveryFileOfAMixedDrop() {
    let route = router().route(for: urls("a.png", "b.pdf"))
    #expect(route == .direct(anything))
  }

  @Test func theMaximumNumberOfFilesIsRespected() {
    #expect(router().route(for: urls("a.png", "b.png")) == .direct(anything))
    #expect(router().route(for: urls("a.png")).choiceIDs == [anything, images])
  }

  @Test func extensionsMatchIgnoringCaseAndFoldersOnlyGoToAcceptAnything() {
    #expect(router().route(for: urls("A.PNG")).choiceIDs == [anything, images])
    let folder = [URL(filePath: "/tmp/photos", directoryHint: .isDirectory)]
    #expect(router().route(for: folder) == .direct(anything))
  }

  @Test func aDropIsCheckedAgainstTheChosenPlugin() {
    let router = router()
    #expect(router.accepts(urls("a.png"), into: images))
    #expect(!router.accepts(urls("a.zip"), into: images))
    #expect(!router.accepts([], into: anything))
    #expect(!router.accepts(urls("a.png"), into: PluginID("nobody")))
  }

  @Test func aRequiresChooserPluginNeverGetsADirectDrop() {
    let chooser = RoutePlugin.chooserImages
    // Sole qualifying plugin still shows the chooser.
    #expect(router([chooser]).route(for: urls("a.png")).choiceIDs == [chooser.id])
    // Even when its tab is already open, it still shows the chooser.
    #expect(router(open: chooser.id, [chooser]).route(for: urls("a.png")).choiceIDs == [chooser.id])
    #expect(
      router(open: chooser.id, [RoutePlugin.images, chooser]).route(for: urls("a.png")).choiceIDs
        == [images, chooser.id])
    // A normal plugin whose tab is open still keeps the drop.
    #expect(
      router(open: images, [RoutePlugin.images, chooser]).route(for: urls("a.png"))
        == .direct(images))
  }
}

@MainActor
struct FileDropChoiceTests {
  private let hub = NotchHub(store: InMemoryStore())
  private let log = RouteLog()

  private func register() throws {
    try hub.plugins.register(AnythingRoutePlugin.self) { [log] in AnythingRoutePlugin(log: log) }
    try hub.plugins.register(ImagesRoutePlugin.self) { [log] in ImagesRoutePlugin(log: log) }
  }

  private let png = [URL(filePath: "/tmp/a.png")]

  @Test func twoPluginsOpenAChooserInsteadOfPickingOne() throws {
    try register()
    #expect(hub.fileDragEntered(png))
    #expect(hub.host.mode == .expanded)
    #expect(hub.host.fileDropChoices.map(\.id) == [RoutePlugin.anything.id, RoutePlugin.images.id])
    #expect(hub.host.fileDropChoices.map(\.title) == ["Anything", "Images"])
    // Where the files go is the user's call, so a drop that is not on a tile is refused.
    #expect(!hub.receiveDroppedFiles(png))
    #expect(log.drops.isEmpty)
  }

  @Test func droppingOnATileGivesTheFilesToThatPluginAndSelectsIt() throws {
    try register()
    #expect(hub.fileDragEntered(png))

    #expect(hub.receiveDroppedFiles(png, into: RoutePlugin.images.id))
    #expect(log.drops == [.init(plugin: RoutePlugin.images.id, urls: png)])
    #expect(hub.host.fileDropChoices.isEmpty)
    #expect(hub.expandedPlugin == RoutePlugin.images.id)
  }

  @Test func theLastChosenPluginIsOfferedFirstNextTime() throws {
    try register()
    #expect(hub.fileDragEntered(png))
    #expect(hub.receiveDroppedFiles(png, into: RoutePlugin.images.id))
    hub.host.collapse()

    #expect(hub.fileDragEntered(png))
    #expect(hub.host.fileDropChoices.first?.id == RoutePlugin.images.id)
  }

  @Test func aTileNeverGetsFilesItDoesNotAccept() throws {
    try register()
    #expect(hub.fileDragEntered(png))

    let zip = [URL(filePath: "/tmp/a.zip")]
    #expect(!hub.receiveDroppedFiles(zip, into: RoutePlugin.images.id))
    #expect(log.drops.isEmpty)
    #expect(hub.host.fileDropChoices.isEmpty)
  }

  @Test func filesOnlyOnePluginTakesGoStraightThere() throws {
    try register()
    let zip = [URL(filePath: "/tmp/a.zip")]
    #expect(hub.fileDragEntered(zip))
    #expect(hub.host.fileDropChoices.isEmpty)
    #expect(hub.expandedPlugin == RoutePlugin.anything.id)

    #expect(hub.receiveDroppedFiles(zip))
    #expect(log.drops == [.init(plugin: RoutePlugin.anything.id, urls: zip)])
  }

  @Test func theChooserSurvivesTheDragUpdatesThatFollow() throws {
    try register()
    // `Anything` is the first tab and takes a png too, so once the notch is expanded it is the
    // fallback tab. That must not turn the next update of the same drag into a direct drop.
    for _ in 0..<5 {
      #expect(hub.fileDragEntered(png))
      #expect(hub.host.fileDropChoices.count == 2)
    }
    #expect(!hub.receiveDroppedFiles(png))
    #expect(hub.receiveDroppedFiles(png, into: RoutePlugin.anything.id))
  }

  @Test func aTileDropAfterTheNotchCollapsedIsRefused() throws {
    try register()
    #expect(hub.fileDragEntered(png))
    hub.host.collapse()

    #expect(!hub.receiveDroppedFiles(png, into: RoutePlugin.images.id))
    #expect(log.drops.isEmpty)
    #expect(hub.host.selectedPlugin == nil)
  }

  @Test func theOpenTabKeepsTheDrop() throws {
    try register()
    hub.host.expand()
    hub.host.selectedPlugin = RoutePlugin.images.id

    #expect(hub.fileDragEntered(png))
    #expect(hub.host.fileDropChoices.isEmpty)
    #expect(hub.receiveDroppedFiles(png))
    #expect(log.drops == [.init(plugin: RoutePlugin.images.id, urls: png)])
  }

  @Test func theChooserGoesAwayWhenTheNotchCollapsesOrTheDragEnds() throws {
    try register()
    #expect(hub.fileDragEntered(png))
    hub.host.collapse()
    #expect(hub.host.fileDropChoices.isEmpty)

    #expect(hub.fileDragEntered(png))
    hub.fileDragEnded()
    #expect(hub.host.fileDropChoices.isEmpty)

    #expect(hub.fileDragEntered(png))
    hub.host.openCommandPalette()
    #expect(hub.host.fileDropChoices.isEmpty)
    #expect(!hub.fileDragEntered(png))
  }

  @Test func aDisabledPluginHasNoTile() throws {
    try register()
    hub.plugins.setEnabled(false, for: RoutePlugin.images.id)

    #expect(hub.fileDragEntered(png))
    #expect(hub.host.fileDropChoices.isEmpty)
    #expect(!hub.receiveDroppedFiles(png, into: RoutePlugin.images.id))
    #expect(hub.receiveDroppedFiles(png))
    #expect(log.drops == [.init(plugin: RoutePlugin.anything.id, urls: png)])
  }

  @Test func aRequiresChooserPluginRequiresAnExplicitTileDrop() throws {
    try hub.plugins.register(ChooserRoutePlugin.self) { [log] in ChooserRoutePlugin(log: log) }
    hub.host.expand()
    hub.host.selectedPlugin = RoutePlugin.chooserImages.id

    // Even as the sole plugin with its tab open, a direct drop is refused.
    #expect(hub.fileDragEntered(png))
    #expect(hub.host.fileDropChoices.map(\.id) == [RoutePlugin.chooserImages.id])
    #expect(!hub.receiveDroppedFiles(png))
    #expect(log.drops.isEmpty)

    // Explicit tile drop still delivers.
    #expect(hub.receiveDroppedFiles(png, into: RoutePlugin.chooserImages.id))
    #expect(log.drops == [.init(plugin: RoutePlugin.chooserImages.id, urls: png)])
  }

  #if os(macOS)
    @Test func clipboardOCRTakesOneImageAndNothingElse() {
      let offer = ClipboardOCRPlugin().fileDropOffer
      #expect(offer.accepts([URL(filePath: "/tmp/scan.PNG")]))
      #expect(offer.accepts([URL(filePath: "/tmp/photo.heic")]))
      #expect(!offer.accepts([URL(filePath: "/tmp/a.png"), URL(filePath: "/tmp/b.png")]))
      #expect(!offer.accepts([URL(filePath: "/tmp/invoice.pdf")]))
      #expect(!offer.accepts([URL(filePath: "/tmp/archive.zip")]))
    }

    @Test func cloudUploadAndLANShareRequireChooser() {
      #expect(CloudUploadPlugin().fileDropOffer.requiresChooser)
      #expect(LANSharePlugin().fileDropOffer.requiresChooser)
    }
  #endif
}

// MARK: Doubles

extension FileDropRouter.Route {
  fileprivate var choiceIDs: [PluginID]? {
    if case .choose(let choices) = self { choices.map(\.id) } else { nil }
  }
}

/// Three imaginary receivers, in tab order.
private struct RoutePlugin {
  let id: PluginID
  let offer: FileDropOffer

  static let anything = RoutePlugin(
    id: PluginID("test.route.anything"),
    offer: FileDropOffer(title: "Anything", systemImage: "tray"))
  static let images = RoutePlugin(
    id: PluginID("test.route.images"),
    offer: FileDropOffer(
      title: "Images", systemImage: "photo", accepted: .fileExtensions(["png", "jpg"]),
      maximumFileCount: 1))
  static let documents = RoutePlugin(
    id: PluginID("test.route.documents"),
    offer: FileDropOffer(
      title: "Documents", systemImage: "doc", accepted: .fileExtensions(["pdf"])))
  static let chooserImages = RoutePlugin(
    id: PluginID("test.route.chooser-images"),
    offer: FileDropOffer(
      title: "Chooser Images", systemImage: "photo.badge.plus",
      accepted: .fileExtensions(["png"]), maximumFileCount: 1, requiresChooser: true))

  static let all = [anything, images, documents]
}

@MainActor
private final class RouteLog {
  struct Drop: Equatable {
    let plugin: PluginID
    let urls: [URL]
  }

  var drops: [Drop] = []
}

private class RouteReceiver: FileDropReceiver {
  class var spec: RoutePlugin { RoutePlugin.anything }
  class var manifest: PluginManifest {
    PluginManifest(
      id: spec.id, name: spec.offer.title, summary: "Accepts files.", category: .system,
      systemImage: "ant")
  }

  private let log: RouteLog

  required init(log: RouteLog) {
    self.log = log
  }

  var fileDropOffer: FileDropOffer { Self.spec.offer }

  func start(context: PluginContext) {}
  func stop() {}

  func receiveDroppedFiles(_ urls: [URL]) {
    log.drops.append(.init(plugin: Self.spec.id, urls: urls))
  }
}

private final class AnythingRoutePlugin: RouteReceiver {}

private final class ImagesRoutePlugin: RouteReceiver {
  override class var spec: RoutePlugin { RoutePlugin.images }
}

private final class ChooserRoutePlugin: RouteReceiver {
  override class var spec: RoutePlugin { RoutePlugin.chooserImages }
}
