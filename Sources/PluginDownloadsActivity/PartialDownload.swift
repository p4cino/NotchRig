import Foundation

/// The browser convention a partial file follows.
enum PartialKind: String, CaseIterable, Sendable {
  /// Safari. The partial is a bundle; its `Info.plist` holds the expected size.
  case safari = "download"
  /// Chrome, Brave, Arc and Edge.
  case chromium = "crdownload"
  /// Firefox.
  case firefox = "part"
  /// Other apps and tools.
  case generic = "partial"
}

/// How a finished file's name relates to a download's expected name.
enum NameMatch: Sendable {
  case exact
  /// The browser avoided a clash: `name (1).pdf` (Chrome), `name(1).pdf` (Firefox) or `name 2.pdf`
  /// (Safari).
  case variant
}

/// The name of a partial file, split into what it says about the finished file.
struct PartialName: Hashable, Sendable {
  let kind: PartialKind
  /// The name the file will have once it is finished, when the browser already knows it.
  let stem: String

  /// Chrome writes `Unconfirmed 123456.crdownload` until it knows the real name, so the stem says
  /// nothing about the finished file.
  var isOpaque: Bool {
    guard kind == .chromium, stem.hasPrefix(Self.opaquePrefix) else { return false }
    let digits = stem.dropFirst(Self.opaquePrefix.count)
    return !digits.isEmpty && digits.allSatisfy(\.isASCIIDigit)
  }

  private static let opaquePrefix = "Unconfirmed "

  /// `nil` for a name that is not a partial file, and for hidden files.
  init?(fileName: String) {
    guard !fileName.hasPrefix("."), let dot = fileName.lastIndex(of: ".") else { return nil }
    let ending = fileName[fileName.index(after: dot)...].lowercased()
    guard let kind = PartialKind(rawValue: ending) else { return nil }
    let stem = String(fileName[..<dot])
    guard !stem.isEmpty else { return nil }
    self.kind = kind
    self.stem = stem
  }

  /// Whether `finalName` can be the finished file of this download.
  func match(finalName: String) -> NameMatch? {
    guard !isOpaque else { return nil }
    if finalName == stem { return .exact }
    return Self.isVariant(finalName, of: stem) ? .variant : nil
  }

  /// A file name has no single base and extension (`a.tar.gz`), so every dot is tried as the split.
  private static func isVariant(_ candidate: String, of stem: String) -> Bool {
    var splits = [stem.endIndex]
    var index = stem.startIndex
    while let dot = stem[index...].firstIndex(of: ".") {
      if dot != stem.startIndex { splits.append(dot) }
      index = stem.index(after: dot)
    }
    for split in splits {
      let base = stem[..<split]
      let ending = stem[split...]
      guard candidate.count > base.count + ending.count,
        candidate.hasPrefix(base), candidate.hasSuffix(ending)
      else { continue }
      let start = candidate.index(candidate.startIndex, offsetBy: base.count)
      let end = candidate.index(candidate.endIndex, offsetBy: -ending.count)
      if start <= end, isCounter(candidate[start..<end]) { return true }
    }
    return false
  }

  /// ` (1)`, `(1)` or ` 2`.
  private static func isCounter(_ text: Substring) -> Bool {
    var rest = text
    let hasSpace = rest.first == " "
    if hasSpace { rest = rest.dropFirst() }
    if rest.first == "(", rest.last == ")" {
      let digits = rest.dropFirst().dropLast()
      return !digits.isEmpty && digits.allSatisfy(\.isASCIIDigit)
    }
    return hasSpace && !rest.isEmpty && rest.allSatisfy(\.isASCIIDigit)
  }
}

extension Character {
  fileprivate var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
