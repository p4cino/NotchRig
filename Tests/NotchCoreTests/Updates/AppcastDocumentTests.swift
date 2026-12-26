import Foundation
import Testing

@testable import NotchCore

struct AppcastDocumentTests {
  private let validSignature = Data(repeating: 0x5A, count: 64).base64EncodedString()

  private func makeItem(
    tagString: String,
    bundleVersion: String? = nil,
    enclosureURL: String =
      "https://github.com/p4cino/cmw-ai-apple/releases/download/v1.0.0/NotchHub.dmg",
    length: Int64 = 12_345_678,
    signature: String? = nil,
    minimumSystemVersion: String = "26.0",
    pubDate: String = "Sat, 26 Dec 2026 18:00:00 +0000",
    releaseNotesURL: URL? = nil
  ) throws -> AppcastItem {
    let tag = try #require(ReleaseTag(tag: tagString))
    let url = try #require(URL(string: enclosureURL))
    return AppcastItem(
      tag: tag,
      bundleVersion: bundleVersion,
      enclosureURL: url,
      enclosureLength: length,
      edSignature: signature ?? validSignature,
      minimumSystemVersion: minimumSystemVersion,
      pubDateRFC2822: pubDate,
      releaseNotesURL: releaseNotesURL
    )
  }

  @Test func rendersAndValidatesStableAndBetaItems() throws {
    let stable = try makeItem(
      tagString: "v1.0.0",
      enclosureURL:
        "https://github.com/p4cino/cmw-ai-apple/releases/download/v1.0.0/NotchHub-1.0.0-arm64.dmg",
      releaseNotesURL: URL(string: "https://github.com/p4cino/cmw-ai-apple/releases/tag/v1.0.0")
    )
    let beta = try makeItem(
      tagString: "v1.1.0-beta.1",
      enclosureURL:
        "https://github.com/p4cino/cmw-ai-apple/releases/download/v1.1.0-beta.1/NotchHub-1.1.0-beta.1-arm64.dmg"
    )

    let feed = AppcastFeed().upserting(stable).upserting(beta)
    let xml = try feed.renderXML()

    try AppcastValidator.validate(xml: xml)
    #expect(xml.contains(#"xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle""#))
    #expect(xml.contains("<sparkle:channel>beta</sparkle:channel>"))
    // Stable item must not emit a channel tag; beta item emits exactly one.
    let channelOccurrences = xml.components(separatedBy: "<sparkle:channel>").count - 1
    #expect(channelOccurrences == 1)
    #expect(xml.contains("<sparkle:releaseNotesLink>"))
  }

  @Test func upsertingDeduplicatesSortsAndRetainsLatestStableAndBeta() throws {
    let stableOld = try makeItem(tagString: "v1.0.0")
    let stableReplacement = try makeItem(tagString: "v1.0.0", length: 99_999_999)
    let beta1 = try makeItem(tagString: "v1.1.0-beta.1")
    let beta2 = try makeItem(tagString: "v1.1.0-beta.2")
    let beta3 = try makeItem(tagString: "v1.1.0-beta.3")

    let feed = AppcastFeed()
      .upserting(stableOld, maxItems: 3)
      .upserting(beta1, maxItems: 3)
      .upserting(beta2, maxItems: 3)
      .upserting(beta3, maxItems: 3)
      .upserting(stableReplacement, maxItems: 3)

    // Newest-first order with maxItems=3 must keep beta3, beta2, and the latest stable (1.0.0).
    #expect(feed.items.count == 3)
    #expect(feed.items.map(\.tag.shortVersion) == ["1.1.0-beta.3", "1.1.0-beta.2", "1.0.0"])
    #expect(feed.items.last?.enclosureLength == 99_999_999)

    // Tie-breaking by numeric bundleVersion parts descending when tags match via different build.
    let tag1 = try #require(ReleaseTag(tag: "1.2.0"))
    let itemLow = AppcastItem(
      tag: tag1,
      bundleVersion: "1.2.1",
      enclosureURL: try #require(URL(string: "https://example.com/a.dmg")),
      enclosureLength: 100,
      edSignature: validSignature,
      pubDateRFC2822: "Sat, 26 Dec 2026 18:00:00 +0000"
    )
    let itemHigh = AppcastItem(
      tag: tag1,
      bundleVersion: "1.2.10",
      enclosureURL: try #require(URL(string: "https://example.com/b.dmg")),
      enclosureLength: 200,
      edSignature: validSignature,
      pubDateRFC2822: "Sat, 26 Dec 2026 18:00:00 +0000"
    )
    let tieFeed = AppcastFeed(items: [itemLow]).upserting(itemHigh)
    #expect(tieFeed.items.count == 1)
    #expect(tieFeed.items.first?.bundleVersion == "1.2.10")
  }

  @Test func escapesSpecialXMLCharacters() throws {
    let item = try makeItem(
      tagString: "v1.0.0",
      enclosureURL: "https://example.com/dl?a=1&b=2",
      pubDate: #"Sat, 26 Dec 2026 <18:00> & "UTC" '0'"#
    )
    let feed = AppcastFeed(
      title: #"Notch & <Hub> "Dev" 'App'"#,
      description: "Notes & <more>",
      items: [item]
    )
    let xml = try feed.renderXML()
    #expect(xml.contains("&amp;"))
    #expect(xml.contains("&lt;Hub&gt;"))
    #expect(xml.contains("&quot;Dev&quot;"))
    #expect(xml.contains("&apos;App&apos;"))
    try AppcastValidator.validate(xml: xml)
  }

  @Test func validatorRejectsInvalidAndUnsafeDocuments() throws {
    let validXML = try AppcastFeed().upserting(try makeItem(tagString: "v1.0.0")).renderXML()

    // XXE / DOCTYPE / ENTITY rejection (case-insensitive).
    let doctypeXML = validXML.replacingOccurrences(
      of: "<rss",
      with: "<!doctype rss [<!entity xxe SYSTEM \"file:///etc/passwd\">]>\n<rss"
    )
    #expect(throws: AppcastError.unsafeXMLDeclaration) {
      try AppcastValidator.validate(xml: doctypeXML)
    }

    // HTTP enclosure URL rejected.
    let httpEnclosure = validXML.replacingOccurrences(
      of: "https://github.com/p4cino/cmw-ai-apple/releases/download/v1.0.0/NotchHub.dmg",
      with: "http://github.com/p4cino/cmw-ai-apple/releases/download/v1.0.0/NotchHub.dmg"
    )
    #expect(throws: (any Error).self) {
      try AppcastValidator.validate(xml: httpEnclosure)
    }

    // Bad EdDSA signature rejected.
    let badSig = validXML.replacingOccurrences(of: validSignature, with: "AAAA")
    #expect(throws: (any Error).self) {
      try AppcastValidator.validate(xml: badSig)
    }

    // Zero enclosure length rejected.
    let zeroLength = validXML.replacingOccurrences(of: #"length="12345678""#, with: #"length="0""#)
    #expect(throws: (any Error).self) {
      try AppcastValidator.validate(xml: zeroLength)
    }

    // Unknown channel rejected.
    let betaXML = try AppcastFeed().upserting(try makeItem(tagString: "v1.0.0-beta.1")).renderXML()
    let badChannel = betaXML.replacingOccurrences(
      of: "<sparkle:channel>beta</sparkle:channel>",
      with: "<sparkle:channel>alpha</sparkle:channel>"
    )
    #expect(throws: (any Error).self) {
      try AppcastValidator.validate(xml: badChannel)
    }

    // Missing items rejected.
    let emptyXML = try AppcastFeed().renderXML()
    #expect(throws: AppcastError.missingItems) {
      try AppcastValidator.validate(xml: emptyXML)
    }
  }
}
