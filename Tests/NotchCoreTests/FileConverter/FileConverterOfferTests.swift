import Foundation
import NotchPluginSDK
import Testing

@testable import PluginFileConverter

@MainActor
struct FileConverterOfferTests {
  private func makePlugin() -> FileConverterPlugin {
    FileConverterPlugin(
      services: FileConverterServices(
        image: FileConverterFakeImageEngine(),
        media: FileConverterFakeMediaEngine(),
        document: FileConverterFakeDocumentEngine(),
        workspace: LocalOutputWorkspace(),
        reveal: { _ in }
      )
    )
  }

  @Test func offerIsNarrowAndNeverAnything() {
    let offer = makePlugin().fileDropOffer
    #expect(offer.title == "Convert")
    #expect(offer.systemImage == "arrow.triangle.2.circlepath")
    #expect(offer.maximumFileCount == 10)
    #expect(offer.accepted == .fileExtensions(ConverterFormat.supportedInputExtensions))
    #expect(offer.accepted != .anything)
  }

  @Test(arguments: [
    "a.png", "b.JPG", "c.jpeg", "d.webp", "e.heic", "f.tiff", "g.bmp",
    "h.mp4", "i.mov", "j.m4v", "k.m4a", "l.wav", "m.mp3", "n.aac", "o.gif",
    "p.pdf", "q.txt", "r.rtf", "s.md",
  ])
  func offerAcceptsEverySupportedExtension(fileName: String) {
    let offer = makePlugin().fileDropOffer
    #expect(offer.accepts([URL(filePath: "/tmp/\(fileName)")]))
  }

  @Test(arguments: ["a.exe", "b.zip", "c.docx", "d.sh", "e.app", "f.noext"])
  func offerRejectsUnsupportedExtensions(fileName: String) {
    let offer = makePlugin().fileDropOffer
    #expect(!offer.accepts([URL(filePath: "/tmp/\(fileName)")]))
  }

  @Test func offerRejectsEmptyDirectoriesMixedAndOversizedDrops() {
    let offer = makePlugin().fileDropOffer
    #expect(!offer.accepts([]))
    #expect(!offer.accepts([URL(filePath: "/tmp/folder.png", directoryHint: .isDirectory)]))
    #expect(!offer.accepts([URL(filePath: "/tmp/a.png"), URL(filePath: "/tmp/b.zip")]))

    let eleven = (1...11).map { URL(filePath: "/tmp/file\($0).png") }
    #expect(!offer.accepts(eleven))

    let ten = (1...10).map { URL(filePath: "/tmp/file\($0).png") }
    #expect(offer.accepts(ten))
  }
}
