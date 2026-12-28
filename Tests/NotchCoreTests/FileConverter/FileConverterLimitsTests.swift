import Foundation
import Testing

@testable import PluginFileConverter

struct FileConverterLimitsTests {
  @Test func documentedLimitsAreWhatTheCodeEnforces() {
    #expect(ImageDimensionLimits.image.maximumDimension == 16_384)
    #expect(ImageDimensionLimits.image.maximumPixels == 64_000_000)
    #expect(ImageDimensionLimits.gifFrame.maximumDimension == 8_192)
    #expect(ImageDimensionLimits.gifFrame.maximumPixels == 16_000_000)
    #expect(DocumentLimits.maximumPDFPages == 500)
    // A GIF frame must be held to a stricter budget than a still image.
    #expect(ImageDimensionLimits.gifFrame.maximumPixels < ImageDimensionLimits.image.maximumPixels)
  }

  @Test func acceptsSizesUpToTheLimits() throws {
    let limits = ImageDimensionLimits.image
    try limits.validate(width: 1, height: 1, name: "a.png")
    try limits.validate(width: 8_064, height: 6_048, name: "48mp.heic")
    try limits.validate(width: 8_000, height: 8_000, name: "exactly-64mp.png")
    try limits.validate(width: 16_384, height: 3_906, name: "pano.jpg")  // 63.99 MP
  }

  @Test func rejectsATooLongSideEvenWhenThePixelCountIsSmall() {
    let limits = ImageDimensionLimits.image
    #expect(
      throws: ConversionError.imageTooLarge(
        name: "strip.png", width: 70_000, height: 3, maximumDimension: 16_384,
        maximumPixels: 64_000_000)
    ) {
      try limits.validate(width: 70_000, height: 3, name: "strip.png")
    }
    #expect(throws: ConversionError.self) {
      try limits.validate(width: 3, height: 16_385, name: "tall.png")
    }
  }

  @Test func rejectsTooManyPixelsEvenWhenEverySideIsAllowed() {
    let limits = ImageDimensionLimits.image
    #expect(throws: ConversionError.self) {
      try limits.validate(width: 8_001, height: 8_000, name: "bomb.png")
    }
    #expect(throws: ConversionError.self) {
      try limits.validate(width: 16_384, height: 16_384, name: "bomb.png")
    }
  }

  @Test func overflowingProductIsRejectedNotWrapped() {
    let limits = ImageDimensionLimits(maximumDimension: Int.max, maximumPixels: Int.max)
    #expect(throws: ConversionError.self) {
      try limits.validate(width: Int.max, height: 2, name: "overflow.png")
    }
  }

  @Test func missingOrNonPositiveSizesAreRefusedBeforeDecoding() {
    let limits = ImageDimensionLimits.image
    #expect(throws: ConversionError.imageSizeUnreadable("x.png")) {
      try limits.validate(width: nil, height: 10, name: "x.png")
    }
    #expect(throws: ConversionError.imageSizeUnreadable("x.png")) {
      try limits.validate(width: 10, height: nil, name: "x.png")
    }
    #expect(throws: ConversionError.imageSizeUnreadable("x.png")) {
      try limits.validate(width: 0, height: 10, name: "x.png")
    }
    #expect(throws: ConversionError.imageSizeUnreadable("x.png")) {
      try limits.validate(width: -4, height: 10, name: "x.png")
    }
  }

  @Test func gifFramesUseTheTighterBudget() throws {
    try ImageDimensionLimits.gifFrame.validate(width: 4_000, height: 4_000, name: "ok.gif")
    #expect(throws: ConversionError.self) {
      try ImageDimensionLimits.gifFrame.validate(width: 4_001, height: 4_000, name: "big.gif")
    }
    #expect(throws: ConversionError.self) {
      try ImageDimensionLimits.gifFrame.validate(width: 65_535, height: 65_535, name: "max.gif")
    }
  }

  @Test func errorMessagesNameTheFileAndTheLimit() throws {
    let tooLarge = ConversionError.imageTooLarge(
      name: "bomb.png", width: 20_000, height: 20_000, maximumDimension: 16_384,
      maximumPixels: 64_000_000)
    let message = try #require(tooLarge.errorDescription)
    #expect(message.contains("bomb.png"))
    #expect(message.contains("20000 × 20000"))
    #expect(message.contains("16384"))
    #expect(message.contains("64 megapixels"))

    let unreadable = try #require(ConversionError.imageSizeUnreadable("x.png").errorDescription)
    #expect(unreadable.contains("x.png"))

    let long = try #require(
      ConversionError.documentTooLong(name: "log.txt", maximumPages: 500).errorDescription)
    #expect(long.contains("log.txt"))
    #expect(long.contains("500"))
  }
}
