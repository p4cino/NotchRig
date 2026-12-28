import Foundation
import Testing

@testable import PluginLauncher

struct LauncherRankingTests {
  private func app(_ name: String, path: String? = nil, bundleID: String? = nil) -> LauncherItem {
    LauncherApplication(
      name: name,
      path: path ?? "/Applications/\(name).app",
      bundleIdentifier: bundleID
    ).asItem()
  }

  private func file(_ name: String, path: String? = nil) -> LauncherItem {
    LauncherFileMatch(name: name, path: path ?? "/Users/me/\(name)").asItem()
  }

  private func snippet(_ title: String, keyword: String = "", body: String = "body") -> LauncherItem
  {
    LauncherSnippet(
      id: UUID(),
      title: title,
      keyword: keyword,
      body: body,
      createdAt: Date(timeIntervalSinceReferenceDate: 1),
      updatedAt: Date(timeIntervalSinceReferenceDate: 1)
    ).asItem()
  }

  @Test func ranksExactPrefixWordAndSubstringDeterministically() {
    let items = [
      file("my-notes-archive.md"),
      app("NotePlan"),
      app("Super Notes"),
      app("Notes"),
    ]
    let ranked = LauncherRanking.rank(items: items, query: "notes")
    #expect(ranked.map(\.title) == ["Notes", "Super Notes", "my-notes-archive.md"])
  }

  @Test func foldsCaseDiacriticsAndPolishLStroke() {
    let items = [
      snippet("Łąka i żółć", keyword: ";łąka", body: "tekst"),
      app("Zażółć Gęślą"),
      file("łódź-raport.pdf"),
    ]

    #expect(LauncherRanking.rank(items: items, query: "laka").map(\.title) == ["Łąka i żółć"])
    #expect(LauncherRanking.rank(items: items, query: "ZAZOLC").map(\.title) == ["Zażółć Gęślą"])
    #expect(LauncherRanking.rank(items: items, query: "lodz").map(\.title) == ["łódź-raport.pdf"])
    #expect(LauncherRanking.rank(items: items, query: "ŁÓDŹ").map(\.title) == ["łódź-raport.pdf"])
  }

  @Test func snippetKeywordExactMatchRanksAboveSubstring() {
    let items = [
      file("signature-notes.txt"),
      snippet("Email signature", keyword: ";sig", body: "Regards"),
    ]
    let ranked = LauncherRanking.rank(items: items, query: ";sig")
    #expect(ranked.first?.title == "Email signature")
  }

  @Test func requiresEveryMultiWordTermToMatch() {
    let items = [
      app("Visual Studio Code"),
      app("Visual Paradigm"),
      file("code-notes.txt"),
    ]
    let ranked = LauncherRanking.rank(items: items, query: "visual code")
    #expect(ranked.map(\.title) == ["Visual Studio Code"])
  }

  @Test func appliesPerKindAndTotalCaps() {
    let apps = (1...20).map { app("App \($0)", path: "/Applications/App\($0).app") }
    let files = (1...20).map { file("App file \($0).txt", path: "/Users/me/AppFile\($0).txt") }
    let limits = LauncherRankingLimits(
      maxTotal: 6,
      perKind: [.app: 4, .file: 3, .snippet: 2, .systemSetting: 2]
    )
    let ranked = LauncherRanking.rank(items: apps + files, query: "app", limits: limits)
    #expect(ranked.count == 6)
    #expect(ranked.filter { $0.kind == .app }.count == 4)
    #expect(ranked.filter { $0.kind == .file }.count == 2)
  }

  @Test func emptyQueryOmitsFilesAndPreservesSnippetOrder() {
    let newest = LauncherSnippet(
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
      title: "Zebra Latest",
      body: "first",
      createdAt: Date(timeIntervalSinceReferenceDate: 10),
      updatedAt: Date(timeIntervalSinceReferenceDate: 20)
    ).asItem()
    let older = LauncherSnippet(
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
      title: "Alpha Older",
      body: "second",
      createdAt: Date(timeIntervalSinceReferenceDate: 10),
      updatedAt: Date(timeIntervalSinceReferenceDate: 10)
    ).asItem()
    let items = [app("Notes"), file("secret.txt"), newest, older]
    let ranked = LauncherRanking.rank(items: items, query: "   ")
    #expect(ranked.allSatisfy { $0.kind != .file })
    let snippetTitles = ranked.filter { $0.kind == .snippet }.map(\.title)
    #expect(snippetTitles == ["Zebra Latest", "Alpha Older"])
  }
}
