import Testing

@testable import PluginDownloadsActivity

struct PartialDownloadTests {
  @Test(arguments: [
    ("report.pdf.download", PartialKind.safari, "report.pdf"),
    ("report.pdf.crdownload", .chromium, "report.pdf"),
    ("report.pdf.part", .firefox, "report.pdf"),
    ("report.pdf.partial", .generic, "report.pdf"),
    ("REPORT.PDF.CRDOWNLOAD", .chromium, "REPORT.PDF"),
    ("archive.tar.gz.crdownload", .chromium, "archive.tar.gz"),
    ("no extension.part", .firefox, "no extension"),
  ])
  func parsesEveryBrowserFormat(fileName: String, kind: PartialKind, stem: String) throws {
    let name = try #require(PartialName(fileName: fileName))
    #expect(name.kind == kind)
    #expect(name.stem == stem)
  }

  @Test(arguments: [
    "report.pdf", "report.pdf.zip", ".hidden.crdownload", ".crdownload", "crdownload",
    "report.crdownloads", "", "report.pdf.",
  ])
  func ignoresEverythingElse(fileName: String) {
    #expect(PartialName(fileName: fileName) == nil)
  }

  @Test func chromesTemporaryNameIsOpaque() throws {
    let temporary = try #require(PartialName(fileName: "Unconfirmed 123456.crdownload"))
    #expect(temporary.isOpaque)
    #expect(temporary.match(finalName: "Unconfirmed 123456") == nil)
    #expect(try #require(PartialName(fileName: "Unconfirmed.crdownload")).isOpaque == false)
    #expect(try #require(PartialName(fileName: "Unconfirmed 12.part")).isOpaque == false)
    #expect(try #require(PartialName(fileName: "report.pdf.crdownload")).isOpaque == false)
  }

  @Test func exactNameMatches() throws {
    let name = try #require(PartialName(fileName: "report.pdf.crdownload"))
    #expect(name.match(finalName: "report.pdf") == .exact)
    #expect(name.match(finalName: "other.pdf") == nil)
    #expect(name.match(finalName: "report.pdf.crdownload") == nil)
  }

  @Test(arguments: [
    // Chrome, Firefox and Safari each avoid a clash their own way.
    ("report.pdf.crdownload", "report (1).pdf"),
    ("report.pdf.part", "report(1).pdf"),
    ("report.pdf.download", "report 2.pdf"),
    ("report.pdf.crdownload", "report (12).pdf"),
    ("archive.tar.gz.crdownload", "archive (1).tar.gz"),
    ("archive.tar.gz.crdownload", "archive.tar (1).gz"),
    ("README.crdownload", "README (1)"),
  ])
  func collisionVariantsMatch(partial: String, final: String) throws {
    let name = try #require(PartialName(fileName: partial))
    #expect(name.match(finalName: final) == .variant)
  }

  @Test(arguments: [
    "report ().pdf", "report (a).pdf", "report 2a.pdf", "report2.pdf", "reports.pdf",
    "report (1)pdf", "report  2.pdf", "my report (1).pdf", "report (1).doc",
  ])
  func unrelatedNamesDoNotMatch(final: String) throws {
    let name = try #require(PartialName(fileName: "report.pdf.crdownload"))
    #expect(name.match(finalName: final) == nil)
  }
}
