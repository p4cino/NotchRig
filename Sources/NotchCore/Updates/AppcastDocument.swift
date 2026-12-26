import Foundation

#if canImport(FoundationXML)
  import FoundationXML
#endif

/// Errors thrown while rendering or validating a Sparkle appcast XML feed.
public enum AppcastError: Error, Equatable, Sendable {
  case invalidURL(String)
  case invalidBundleVersion(String)
  case invalidMinimumSystemVersion(String)
  case invalidEnclosureLength(Int64)
  case invalidSignature
  case invalidPubDate(String)
  case invalidTextField(String)
  case unsafeXMLDeclaration
  case malformedXML(String)
  case invalidRootElement
  case missingSparkleNamespace
  case missingChannel
  case missingChannelTitle
  case missingChannelLink
  case missingItems
  case invalidItem(String)
}

/// Single release item inside a Sparkle 2 appcast feed.
public struct AppcastItem: Equatable, Hashable, Sendable {
  public let tag: ReleaseTag
  public let bundleVersion: String
  public let enclosureURL: URL
  public let enclosureLength: Int64
  public let edSignature: String
  public let minimumSystemVersion: String
  public let pubDateRFC2822: String
  public let releaseNotesURL: URL?

  public init(
    tag: ReleaseTag,
    bundleVersion: String? = nil,
    enclosureURL: URL,
    enclosureLength: Int64,
    edSignature: String,
    minimumSystemVersion: String = "26.0",
    pubDateRFC2822: String,
    releaseNotesURL: URL? = nil
  ) {
    self.tag = tag
    self.bundleVersion = bundleVersion ?? tag.bundleVersion
    self.enclosureURL = enclosureURL
    self.enclosureLength = enclosureLength
    self.edSignature = edSignature
    self.minimumSystemVersion = minimumSystemVersion
    self.pubDateRFC2822 = pubDateRFC2822
    self.releaseNotesURL = releaseNotesURL
  }
}

/// Sparkle 2 appcast document supporting deterministic upsert, sorting, trimming, and XML output.
public struct AppcastFeed: Equatable, Sendable {
  public static let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
  public static let dcNamespace = "http://purl.org/dc/elements/1.1/"
  public static let defaultTitle = "Notch Hub"
  public static let defaultLink = URL(string: "https://github.com/p4cino/cmw-ai-apple")!
  public static let defaultDescription = "Notch Hub releases"
  public static let defaultLanguage = "en"

  public let title: String
  public let link: URL
  public let description: String
  public let language: String
  public let items: [AppcastItem]

  public init(
    title: String = AppcastFeed.defaultTitle,
    link: URL = AppcastFeed.defaultLink,
    description: String = AppcastFeed.defaultDescription,
    language: String = AppcastFeed.defaultLanguage,
    items: [AppcastItem] = []
  ) {
    self.title = title
    self.link = link
    self.description = description
    self.language = language
    self.items = items
  }

  /// Inserts or replaces an item matching `bundleVersion` or `tag.shortVersion`, sorts
  /// newest-first, and trims to `maxItems` while retaining the newest stable and beta items.
  public func upserting(_ item: AppcastItem, maxItems: Int = 20) -> AppcastFeed {
    var merged = items.filter {
      $0.bundleVersion != item.bundleVersion && $0.tag.shortVersion != item.tag.shortVersion
    }
    merged.append(item)
    merged.sort(by: Self.isNewer)

    let limit = max(maxItems, 1)
    let finalItems: [AppcastItem]
    if merged.count <= limit {
      finalItems = merged
    } else {
      var protectedIndices = Set<Int>()
      if let stableIdx = merged.firstIndex(where: { $0.tag.channel == .stable }) {
        protectedIndices.insert(stableIdx)
      }
      if let betaIdx = merged.firstIndex(where: { $0.tag.channel == .beta }) {
        protectedIndices.insert(betaIdx)
      }

      var keptIndices = Array(0..<limit)
      for idx in protectedIndices.sorted() where !keptIndices.contains(idx) {
        if keptIndices.count >= limit,
          let evictPos = keptIndices.lastIndex(where: { !protectedIndices.contains($0) })
        {
          keptIndices.remove(at: evictPos)
        }
        keptIndices.append(idx)
      }
      finalItems = keptIndices.sorted().map { merged[$0] }
    }

    return AppcastFeed(
      title: title,
      link: link,
      description: description,
      language: language,
      items: finalItems
    )
  }

  /// Renders a strictly XML-escaped Sparkle 2 appcast document.
  public func renderXML() throws -> String {
    guard UpdateEnvironment.isValidHTTPSURL(link.absoluteString) != nil else {
      throw AppcastError.invalidURL(link.absoluteString)
    }
    guard Self.isValidText(title) else { throw AppcastError.invalidTextField("title") }
    guard Self.isValidText(description) else {
      throw AppcastError.invalidTextField("description")
    }
    guard Self.isValidText(language) else { throw AppcastError.invalidTextField("language") }

    var lines: [String] = [
      #"<?xml version="1.0" encoding="utf-8"?>"#,
      #"<rss version="2.0" xmlns:sparkle="\#(Self.sparkleNamespace)" "#
        + #"xmlns:dc="\#(Self.dcNamespace)">"#,
      "  <channel>",
      "    <title>\(Self.xmlEscape(title))</title>",
      "    <link>\(Self.xmlEscape(link.absoluteString))</link>",
      "    <description>\(Self.xmlEscape(description))</description>",
      "    <language>\(Self.xmlEscape(language))</language>",
    ]

    for item in items {
      guard Self.isValidNumericVersion(item.bundleVersion) else {
        throw AppcastError.invalidBundleVersion(item.bundleVersion)
      }
      guard Self.isValidNumericVersion(item.minimumSystemVersion) else {
        throw AppcastError.invalidMinimumSystemVersion(item.minimumSystemVersion)
      }
      guard UpdateEnvironment.isValidHTTPSURL(item.enclosureURL.absoluteString) != nil else {
        throw AppcastError.invalidURL(item.enclosureURL.absoluteString)
      }
      guard item.enclosureLength > 0 else {
        throw AppcastError.invalidEnclosureLength(item.enclosureLength)
      }
      guard UpdateEnvironment.isValidEdDSASignature(item.edSignature) else {
        throw AppcastError.invalidSignature
      }
      guard Self.isValidText(item.pubDateRFC2822) else {
        throw AppcastError.invalidPubDate(item.pubDateRFC2822)
      }
      if let notesURL = item.releaseNotesURL,
        UpdateEnvironment.isValidHTTPSURL(notesURL.absoluteString) == nil
      {
        throw AppcastError.invalidURL(notesURL.absoluteString)
      }

      lines.append("    <item>")
      lines.append("      <title>\(Self.xmlEscape("Version \(item.tag.shortVersion)"))</title>")
      lines.append("      <pubDate>\(Self.xmlEscape(item.pubDateRFC2822))</pubDate>")
      lines.append(
        "      <sparkle:version>\(Self.xmlEscape(item.bundleVersion))</sparkle:version>")
      lines.append(
        "      <sparkle:shortVersionString>\(Self.xmlEscape(item.tag.shortVersion))</sparkle:shortVersionString>"
      )
      lines.append(
        "      <sparkle:minimumSystemVersion>\(Self.xmlEscape(item.minimumSystemVersion))</sparkle:minimumSystemVersion>"
      )
      if let channelTag = item.tag.channel.appcastChannelTag {
        lines.append("      <sparkle:channel>\(Self.xmlEscape(channelTag))</sparkle:channel>")
      }
      if let notesURL = item.releaseNotesURL {
        lines.append(
          "      <sparkle:releaseNotesLink>\(Self.xmlEscape(notesURL.absoluteString))</sparkle:releaseNotesLink>"
        )
      }
      let enclosure =
        #"      <enclosure url="\#(Self.xmlEscape(item.enclosureURL.absoluteString))" "#
        + #"length="\#(item.enclosureLength)" "#
        + #"type="application/octet-stream" "#
        + #"sparkle:edSignature="\#(Self.xmlEscape(item.edSignature))"/>"#
      lines.append(enclosure)
      lines.append("    </item>")
    }

    lines.append("  </channel>")
    lines.append("</rss>")
    return lines.joined(separator: "\n") + "\n"
  }

  static func isValidNumericVersion(_ value: String) -> Bool {
    guard !value.isEmpty else { return false }
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    return parts.allSatisfy { part in
      !part.isEmpty && part.allSatisfy { $0 >= "0" && $0 <= "9" }
    }
  }

  private static func isNewer(_ lhs: AppcastItem, _ rhs: AppcastItem) -> Bool {
    if lhs.tag != rhs.tag {
      return lhs.tag > rhs.tag
    }
    let lhsParts = numericVersionParts(lhs.bundleVersion)
    let rhsParts = numericVersionParts(rhs.bundleVersion)
    for (left, right) in zip(lhsParts, rhsParts) where left != right {
      return left > right
    }
    if lhsParts.count != rhsParts.count {
      return lhsParts.count > rhsParts.count
    }
    return lhs.bundleVersion > rhs.bundleVersion
  }

  private static func numericVersionParts(_ version: String) -> [Int] {
    version.split(separator: ".").map { Int($0) ?? 0 }
  }

  private static func isValidText(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return !value.unicodeScalars.contains {
      CharacterSet.controlCharacters.contains($0) && $0 != "\t" && $0 != "\n" && $0 != "\r"
    }
  }

  private static func xmlEscape(_ value: String) -> String {
    var escaped = ""
    escaped.reserveCapacity(value.count)
    for scalar in value.unicodeScalars {
      switch scalar {
      case "&": escaped += "&amp;"
      case "<": escaped += "&lt;"
      case ">": escaped += "&gt;"
      case "\"": escaped += "&quot;"
      case "'": escaped += "&apos;"
      default: escaped.unicodeScalars.append(scalar)
      }
    }
    return escaped
  }
}

/// Validates Sparkle 2 appcast XML documents against XXE and contract requirements.
public enum AppcastValidator {
  public static func validate(xml: String) throws {
    let lowered = xml.lowercased()
    if lowered.contains("<!doctype") || lowered.contains("<!entity") {
      throw AppcastError.unsafeXMLDeclaration
    }

    let parser = XMLParser(data: Data(xml.utf8))
    parser.shouldProcessNamespaces = false
    parser.shouldResolveExternalEntities = false
    let delegate = ParserDelegate()
    parser.delegate = delegate

    if !parser.parse() {
      if let delegateError = delegate.validationError {
        throw delegateError
      }
      throw AppcastError.malformedXML(
        parser.parserError?.localizedDescription ?? "Unknown XML error")
    }
    if let delegateError = delegate.validationError {
      throw delegateError
    }
    try delegate.finalizeValidation()
  }
}

private final class ParserDelegate: NSObject, XMLParserDelegate {
  private struct ParsedItem {
    var version: String?
    var shortVersionString: String?
    var minimumSystemVersion: String?
    var channel: String?
    var releaseNotesLink: String?
    var enclosureCount = 0
    var enclosureURL: String?
    var enclosureLength: String?
    var enclosureType: String?
    var enclosureSignature: String?
  }

  var validationError: AppcastError?

  private var elementStack: [String] = []
  private var currentText = ""
  private var sawRoot = false
  private var channelCount = 0
  private var channelTitle: String?
  private var channelLink: String?
  private var items: [ParsedItem] = []
  private var currentItem: ParsedItem?

  func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String] = [:]
  ) {
    guard validationError == nil else {
      parser.abortParsing()
      return
    }

    currentText = ""

    if elementStack.isEmpty {
      guard elementName == "rss", attributeDict["version"] == "2.0" else {
        fail(.invalidRootElement, parser: parser)
        return
      }
      guard attributeDict["xmlns:sparkle"] == AppcastFeed.sparkleNamespace else {
        fail(.missingSparkleNamespace, parser: parser)
        return
      }
      sawRoot = true
    } else if elementStack == ["rss"] && elementName == "channel" {
      channelCount += 1
      if channelCount > 1 {
        fail(.missingChannel, parser: parser)
        return
      }
    } else if elementStack == ["rss", "channel"] && elementName == "item" {
      currentItem = ParsedItem()
    } else if elementStack == ["rss", "channel", "item"] && elementName == "enclosure" {
      guard var item = currentItem else { return }
      item.enclosureCount += 1
      item.enclosureURL = attributeDict["url"]
      item.enclosureLength = attributeDict["length"]
      item.enclosureType = attributeDict["type"]
      item.enclosureSignature = attributeDict["sparkle:edSignature"]
      currentItem = item
    }

    elementStack.append(elementName)
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    currentText += string
  }

  func parser(
    _ parser: XMLParser,
    didEndElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    guard validationError == nil else {
      parser.abortParsing()
      return
    }

    let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

    if elementStack == ["rss", "channel", "title"] {
      channelTitle = trimmed
    } else if elementStack == ["rss", "channel", "link"] {
      channelLink = trimmed
    } else if elementStack == ["rss", "channel", "item"] {
      if let item = currentItem {
        items.append(item)
        currentItem = nil
      }
    } else if elementStack.count == 4,
      elementStack[0] == "rss",
      elementStack[1] == "channel",
      elementStack[2] == "item",
      var item = currentItem
    {
      switch elementName {
      case "sparkle:version":
        item.version = trimmed
      case "sparkle:shortVersionString":
        item.shortVersionString = trimmed
      case "sparkle:minimumSystemVersion":
        item.minimumSystemVersion = trimmed
      case "sparkle:channel":
        item.channel = trimmed
      case "sparkle:releaseNotesLink":
        item.releaseNotesLink = trimmed
      default:
        break
      }
      currentItem = item
    }

    currentText = ""
    if !elementStack.isEmpty {
      elementStack.removeLast()
    }
  }

  func finalizeValidation() throws {
    guard sawRoot else { throw AppcastError.invalidRootElement }
    guard channelCount == 1 else { throw AppcastError.missingChannel }
    guard let channelTitle, !channelTitle.isEmpty else {
      throw AppcastError.missingChannelTitle
    }
    guard let channelLink, UpdateEnvironment.isValidHTTPSURL(channelLink) != nil else {
      throw AppcastError.missingChannelLink
    }
    guard !items.isEmpty else { throw AppcastError.missingItems }

    for item in items {
      guard let version = item.version, AppcastFeed.isValidNumericVersion(version) else {
        throw AppcastError.invalidItem("Missing or invalid sparkle:version")
      }
      guard let shortVersion = item.shortVersionString, ReleaseTag(tag: shortVersion) != nil else {
        throw AppcastError.invalidItem("Missing or invalid sparkle:shortVersionString")
      }
      guard let minOS = item.minimumSystemVersion, AppcastFeed.isValidNumericVersion(minOS) else {
        throw AppcastError.invalidItem("Missing or invalid sparkle:minimumSystemVersion")
      }
      if let channel = item.channel, channel != "beta" {
        throw AppcastError.invalidItem("Invalid sparkle:channel '\(channel)'")
      }
      if let notesLink = item.releaseNotesLink,
        UpdateEnvironment.isValidHTTPSURL(notesLink) == nil
      {
        throw AppcastError.invalidItem("Invalid sparkle:releaseNotesLink")
      }
      guard item.enclosureCount == 1 else {
        throw AppcastError.invalidItem("Item must contain exactly one enclosure")
      }
      guard let urlString = item.enclosureURL,
        UpdateEnvironment.isValidHTTPSURL(urlString) != nil
      else {
        throw AppcastError.invalidItem("Enclosure URL must be valid HTTPS")
      }
      guard let lengthString = item.enclosureLength,
        let length = Int64(lengthString),
        length > 0
      else {
        throw AppcastError.invalidItem("Enclosure length must be > 0")
      }
      guard item.enclosureType == "application/octet-stream" else {
        throw AppcastError.invalidItem("Enclosure type must be application/octet-stream")
      }
      guard UpdateEnvironment.isValidEdDSASignature(item.enclosureSignature) else {
        throw AppcastError.invalidItem("Invalid sparkle:edSignature")
      }
    }
  }

  private func fail(_ error: AppcastError, parser: XMLParser) {
    validationError = error
    parser.abortParsing()
  }
}
