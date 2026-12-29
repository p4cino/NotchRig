import Foundation
import Testing

@testable import PluginFileConverter

struct ConverterFormatTests {
  @Test func supportedInputExtensionsMatchExactSpecification() {
    let expected: Set<String> = [
      // images
      "png", "jpg", "jpeg", "webp", "heic", "tiff", "bmp",
      // media
      "mp4", "mov", "m4v", "m4a", "wav", "mp3", "aac", "gif",
      // docs
      "pdf", "txt", "rtf", "md",
    ]
    #expect(ConverterFormat.supportedInputExtensions == expected)
    #expect(ConverterFormat.supportedInputExtensions.allSatisfy { $0 == $0.lowercased() })
    #expect(ConverterFormat.supportedInputExtensions.allSatisfy { !$0.contains(".") })
  }

  @Test func imageTargetsExcludeSelfAndCanonicalizeJPEG() {
    #expect(ConversionPlanner.targets(forExtension: "png") == [.jpg, .heic, .webp])
    #expect(ConversionPlanner.targets(forExtension: "jpg") == [.png, .heic, .webp])
    #expect(ConversionPlanner.targets(forExtension: "JPEG") == [.png, .heic, .webp])
    #expect(ConversionPlanner.targets(forExtension: "webp") == [.png, .jpg, .heic])
    #expect(ConversionPlanner.targets(forExtension: "heic") == [.png, .jpg, .webp])
    #expect(ConversionPlanner.targets(forExtension: "tiff") == [.png, .jpg, .heic, .webp])
    #expect(ConversionPlanner.targets(forExtension: "bmp") == [.png, .jpg, .heic, .webp])
  }

  @Test func videoAudioAnimatedAndDocumentTargets() {
    #expect(ConversionPlanner.targets(forExtension: "mp4") == [.gif, .m4a, .mp3])
    #expect(ConversionPlanner.targets(forExtension: "mov") == [.mp4, .gif, .m4a, .mp3])
    #expect(ConversionPlanner.targets(forExtension: "m4v") == [.mp4, .gif, .m4a, .mp3])
    #expect(ConversionPlanner.targets(forExtension: "gif") == [.mp4, .png, .jpg, .heic, .webp])
    #expect(ConversionPlanner.targets(forExtension: "m4a") == [.mp3])
    #expect(ConversionPlanner.targets(forExtension: "mp3") == [.m4a])
    #expect(ConversionPlanner.targets(forExtension: "wav") == [.m4a, .mp3])
    #expect(ConversionPlanner.targets(forExtension: "aac") == [.m4a, .mp3])
    #expect(ConversionPlanner.targets(forExtension: "pdf") == [.txt])
    #expect(ConversionPlanner.targets(forExtension: "txt") == [.pdf])
    #expect(ConversionPlanner.targets(forExtension: "md") == [.pdf])
    #expect(ConversionPlanner.targets(forExtension: "rtf") == [.pdf, .txt])
    #expect(ConversionPlanner.targets(forExtension: "zip").isEmpty)
  }

  @Test func commonTargetsComputeIntersection() {
    #expect(
      ConversionPlanner.commonTargets(forExtensions: ["png", "jpg"]) == [.heic, .webp]
    )
    #expect(
      ConversionPlanner.commonTargets(forExtensions: ["mp4", "wav"]) == [.m4a, .mp3]
    )
    #expect(
      ConversionPlanner.commonTargets(forExtensions: ["png", "pdf"]).isEmpty
    )
    #expect(
      ConversionPlanner.commonTargets(forExtensions: ["txt", "rtf"]) == [.pdf]
    )
    #expect(
      ConversionPlanner.commonTargets(forExtensions: ["gif", "png"]) == [.jpg, .heic, .webp]
    )
    #expect(ConversionPlanner.commonTargets(forExtensions: []).isEmpty)
  }

  @Test func preferredTargetSkipsUnavailableEncodersAndMissingFFmpeg() {
    let noWebPNoFFmpeg = ConversionCapabilities(
      availableImageOutputs: [.png, .jpg, .heic],
      isFFmpegAvailable: false
    )
    #expect(
      ConversionPlanner.preferredTarget(
        from: [.webp, .jpg],
        capabilities: noWebPNoFFmpeg
      ) == .jpg
    )
    #expect(
      ConversionPlanner.preferredTarget(
        from: [.mp3, .m4a],
        capabilities: noWebPNoFFmpeg
      ) == .m4a
    )
    // Falls back to first when all are unavailable so UI still displays the requirement reason.
    #expect(
      ConversionPlanner.preferredTarget(
        from: [.mp3],
        capabilities: noWebPNoFFmpeg
      ) == .mp3
    )
  }

  @Test func outputFileNameSanitizationPreventsTraversalAndFlags() {
    #expect(ConversionPlanner.outputFileName(for: "photo.png", target: .jpg) == "photo.jpg")
    #expect(
      ConversionPlanner.outputFileName(for: "../../etc/passwd.txt", target: .pdf) == "passwd.pdf"
    )
    #expect(
      ConversionPlanner.outputFileName(for: "-flag.png", target: .jpg) == "flag.jpg"
    )
    #expect(
      ConversionPlanner.outputFileName(for: "...hidden.png", target: .jpg) == "hidden.jpg"
    )
    #expect(
      ConversionPlanner.outputFileName(for: "..", target: .pdf) == "converted.pdf"
    )
    #expect(
      ConversionPlanner.outputFileName(for: "a:b\u{0000}c.md", target: .pdf) == "abc.pdf"
    )
    let longName = String(repeating: "é", count: 200) + ".png"
    let sanitized = ConversionPlanner.outputFileName(for: longName, target: .jpg)
    #expect(sanitized.hasSuffix(".jpg"))
    let stem = String(sanitized.dropLast(4))
    #expect(stem.utf8.count <= ConversionPlanner.maximumStemUTF8Bytes)
  }
}
