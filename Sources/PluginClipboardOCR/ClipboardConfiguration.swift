import Foundation

/// Language presets offered for offline text recognition.
enum OCRLanguagePreset: String, CaseIterable, Codable, Sendable {
  case polishAndEnglish
  case englishOnly
  case polishOnly

  var languages: [String] {
    switch self {
    case .polishAndEnglish: ["pl-PL", "en-US"]
    case .englishOnly: ["en-US"]
    case .polishOnly: ["pl-PL"]
    }
  }

  var title: String {
    switch self {
    case .polishAndEnglish: L10n.string("Polish + English")
    case .englishOnly: L10n.string("English")
    case .polishOnly: L10n.string("Polish")
    }
  }
}

/// User-configurable clipboard capture, retention and OCR settings.
struct ClipboardConfiguration: Codable, Equatable, Sendable {
  static let maxHistoryRange: ClosedRange<Int> = 10...200
  static let retentionHoursRange: ClosedRange<Int> = 0...168

  var maxHistoryCount: Int {
    didSet {
      maxHistoryCount = Self.clamp(maxHistoryCount, to: Self.maxHistoryRange)
    }
  }

  /// Hours before unpinned entries expire. `0` keeps unpinned entries indefinitely.
  var retentionHours: Int {
    didSet {
      retentionHours = Self.clamp(retentionHours, to: Self.retentionHoursRange)
    }
  }

  var isCapturePaused: Bool
  var ocrLanguagePreset: OCRLanguagePreset
  var ignoredBundleIDs: [String]

  init(
    maxHistoryCount: Int = 50,
    retentionHours: Int = 24,
    isCapturePaused: Bool = false,
    ocrLanguagePreset: OCRLanguagePreset = .polishAndEnglish,
    ignoredBundleIDs: [String] = []
  ) {
    self.maxHistoryCount = Self.clamp(maxHistoryCount, to: Self.maxHistoryRange)
    self.retentionHours = Self.clamp(retentionHours, to: Self.retentionHoursRange)
    self.isCapturePaused = isCapturePaused
    self.ocrLanguagePreset = ocrLanguagePreset
    self.ignoredBundleIDs = ignoredBundleIDs
  }

  private enum CodingKeys: String, CodingKey {
    case maxHistoryCount
    case retentionHours
    case isCapturePaused
    case ocrLanguagePreset
    case ignoredBundleIDs
  }

  init(from decoder: any Decoder) throws {
    guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
      self.init()
      return
    }
    let rawMax = (try? container.decode(Int.self, forKey: .maxHistoryCount)) ?? 50
    let rawRetention = (try? container.decode(Int.self, forKey: .retentionHours)) ?? 24
    let isPaused = (try? container.decode(Bool.self, forKey: .isCapturePaused)) ?? false
    let preset =
      (try? container.decode(OCRLanguagePreset.self, forKey: .ocrLanguagePreset))
      ?? .polishAndEnglish
    let ignored = (try? container.decode([String].self, forKey: .ignoredBundleIDs)) ?? []

    self.init(
      maxHistoryCount: rawMax,
      retentionHours: rawRetention,
      isCapturePaused: isPaused,
      ocrLanguagePreset: preset,
      ignoredBundleIDs: ignored
    )
  }

  private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}
