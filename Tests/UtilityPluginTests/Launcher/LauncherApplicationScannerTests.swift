#if os(macOS)
  import Foundation
  import NotchTestSupport
  import Testing

  @testable import PluginLauncher

  /// App discovery on a temporary tree that imitates `/Applications/Safari.app`, a link into
  /// `/System/Cryptexes/App/System/Applications`. Nothing here reads the real application folders
  /// except the last test, which only runs on a Mac that has such a link.
  struct LauncherApplicationScannerTests {
    private let folder = try! TemporaryFolder()

    /// A real bundle with a minimal `Info.plist`.
    @discardableResult
    private func bundle(_ relativePath: String, name: String? = nil) throws -> String {
      let plist: [String: Any] = [
        "CFBundleName": name
          ?? URL(fileURLWithPath: relativePath).deletingPathExtension()
          .lastPathComponent,
        "CFBundleIdentifier": "test.\(relativePath.replacingOccurrences(of: "/", with: "."))",
      ]
      let data = try PropertyListSerialization.data(
        fromPropertyList: plist, format: .xml, options: 0)
      let info = folder.url.appending(path: relativePath + "/Contents/Info.plist")
      try FileManager.default.createDirectory(
        at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: info)
      return folder.path(relativePath)
    }

    private func link(_ relativePath: String, to destination: String) throws {
      let url = folder.url.appending(path: relativePath)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    private func scan(roots: [String], allowing allowed: [String]) -> [LauncherApplication] {
      LauncherApplicationScanner(
        roots: roots.map(folder.path), symlinkAllowList: allowed.map(folder.path)
      ).scan()
    }

    @Test func followsALinkThatEndsInsideTheAllowList() throws {
      try bundle("Cryptex/Safari.app")
      try bundle("Apps/Notes.app")
      // Relative, as in `/Applications/Safari.app -> ../System/Cryptexes/App/...`.
      try link("Apps/Safari.app", to: "../Cryptex/Safari.app")

      let found = scan(roots: ["Apps"], allowing: ["Cryptex"])

      #expect(found.map(\.name) == ["Notes", "Safari"])
      let safari = try #require(found.last)
      // The user knows the app by the path in the link's folder, and its metadata is read.
      #expect(safari.path == folder.path("Apps/Safari.app"))
      #expect(safari.bundleIdentifier == "test.Cryptex.Safari.app")
    }

    @Test func refusesALinkThatEndsOutsideTheAllowList() throws {
      try bundle("Elsewhere/Evil.app")
      try bundle("Cryptex/Safari.app")
      try link("Apps/Evil.app", to: "../Elsewhere/Evil.app")
      try link("Apps/Safari.app", to: "../Cryptex/Safari.app")

      let found = scan(roots: ["Apps"], allowing: ["Cryptex"])

      #expect(found.map(\.name) == ["Safari"])
    }

    @Test func refusesADanglingLink() throws {
      try link("Apps/Gone.app", to: "../Cryptex/Gone.app")
      try FileManager.default.createDirectory(
        at: folder.url.appending(path: "Cryptex"), withIntermediateDirectories: true)

      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func comparesWholePathComponentsNotPrefixes() throws {
      try bundle("CryptexEvil/Fake.app")
      try link("Apps/Fake.app", to: "../CryptexEvil/Fake.app")

      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func refusesALinkThatEscapesThroughDotDot() throws {
      try bundle("Elsewhere/Sneaky.app")
      try FileManager.default.createDirectory(
        at: folder.url.appending(path: "Cryptex"), withIntermediateDirectories: true)
      // Starts inside the allow-list, ends outside it once resolved.
      try link("Apps/Sneaky.app", to: "../Cryptex/../Elsewhere/Sneaky.app")

      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func aLinkNamedAppToAFolderIsNotABundleEvenInsideTheAllowList() throws {
      try bundle("Cryptex/Real.app")
      try link("Apps/Loop.app", to: "../Cryptex")

      // It ends at an allowed folder, but that folder is not a bundle.
      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func aLinkNamedAppMustEndAtABundle() throws {
      try bundle("Cryptex/Tools/Terminal.app")
      try FileManager.default.createDirectory(
        at: folder.url.appending(path: "Cryptex/Plain"), withIntermediateDirectories: true)
      try link("Apps/Fake.app", to: "../Cryptex/Plain")

      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func followsAChainOfLinksOnlyWhenItsEndIsAllowed() throws {
      try bundle("Cryptex/Deep.app")
      try bundle("Elsewhere/Hidden.app")
      try link("Hop/Deep.app", to: "../Cryptex/Deep.app")
      try link("Apps/Deep.app", to: "../Hop/Deep.app")
      try link("Hop/Hidden.app", to: "../Elsewhere/Hidden.app")
      // The first link points into the allow-list, the last one out of it.
      try link("Apps/Hidden.app", to: "../Hop/Hidden.app")

      let found = scan(roots: ["Apps"], allowing: ["Cryptex", "Hop"])

      #expect(found.map(\.name) == ["Deep"])
    }

    @Test func followsAFolderLinkInsideTheAllowListAndRefusesOtherFolderLinks() throws {
      try bundle("Cryptex/Utilities/Console.app")
      try bundle("Elsewhere/Utilities/Spy.app")
      try link("Apps/Utilities", to: "../Cryptex/Utilities")
      try link("Apps/Other", to: "../Elsewhere/Utilities")

      let found = scan(roots: ["Apps"], allowing: ["Cryptex"])

      #expect(found.map(\.path) == [folder.path("Apps/Utilities/Console.app")])
    }

    @Test func aRootThatIsALinkFollowsTheSameRule() throws {
      try bundle("Cryptex/Safari.app")
      try bundle("Elsewhere/Evil.app")
      try link("AllowedRoot", to: "Cryptex")
      try link("ForbiddenRoot", to: "Elsewhere")

      #expect(scan(roots: ["AllowedRoot"], allowing: ["Cryptex"]).map(\.name) == ["Safari"])
      #expect(scan(roots: ["ForbiddenRoot"], allowing: ["Cryptex"]).isEmpty)
    }

    @Test func anAllowListEntryThatIsItselfALinkIsNotTrusted() throws {
      // `~/Applications` is writable by the user: a link there must not make its target a root.
      try bundle("Real/Safari.app")
      try link("Allowed", to: "Real")
      try link("Apps/Safari.app", to: "../Real/Safari.app")

      #expect(scan(roots: ["Apps"], allowing: ["Allowed"]).isEmpty)
    }

    @Test func anAllowListEntryBehindALinkedParentIsResolved() throws {
      // Like `/System/Cryptexes`, which is reached through a link above the entry.
      try bundle("Real/Cryptex/Safari.app")
      try link("Parent", to: "Real")
      try link("Apps/Safari.app", to: "../Real/Cryptex/Safari.app")

      #expect(scan(roots: ["Apps"], allowing: ["Parent/Cryptex"]).map(\.name) == ["Safari"])
    }

    @Test func listsABundleOnceWhenTwoRootsReachIt() throws {
      try bundle("Cryptex/Safari.app")
      try link("Apps/Safari.app", to: "../Cryptex/Safari.app")

      let found = scan(roots: ["Apps", "Cryptex"], allowing: ["Cryptex"])

      #expect(found.map(\.path) == [folder.path("Apps/Safari.app")])
    }

    @Test func plainBundlesStillWorkWithAnEmptyAllowList() throws {
      try bundle("Apps/Notes.app")
      try bundle("Apps/Group/Pages.app")
      try bundle("Apps/Group/Deeper/Too Deep.app")
      try bundle("Apps/.Hidden.app")

      let found = scan(roots: ["Apps", "Missing"], allowing: [])

      #expect(found.map(\.name) == ["Notes", "Pages"])
    }

    @Test func skipsBundlesCarryingTheFinderHiddenFlag() throws {
      let hidden = try bundle("Apps/Secret.app")
      try bundle("Apps/Notes.app")
      try #require(chflags(hidden, UInt32(UF_HIDDEN)) == 0)

      #expect(scan(roots: ["Apps"], allowing: []).map(\.name) == ["Notes"])
    }

    @Test func theHiddenFlagOfALinkDoesNotHideTheBundleBehindIt() throws {
      // macOS flags `/Applications/Safari.app` itself as hidden.
      try bundle("Cryptex/Safari.app")
      try link("Apps/Safari.app", to: "../Cryptex/Safari.app")
      try #require(lchflags(folder.path("Apps/Safari.app"), UInt32(UF_HIDDEN)) == 0)

      #expect(scan(roots: ["Apps"], allowing: ["Cryptex"]).map(\.name) == ["Safari"])
    }

    @Test func systemAllowListNamesTheFourSystemRoots() {
      #expect(
        LauncherApplicationScanner.systemSymlinkAllowList(home: "/Users/someone") == [
          "/System/Applications",
          "/System/Cryptexes/App/System/Applications",
          "/Applications",
          "/Users/someone/Applications",
        ])
    }

    /// The live case that motivated the allow-list, on a Mac that ships Safari as a link.
    @Test(
      .enabled(
        if: (try? FileManager.default.destinationOfSymbolicLink(
          atPath: "/Applications/Safari.app")) != nil))
    func findsSafariWhereTheSystemKeepsItBehindALink() {
      let scanner = LauncherApplicationScanner(
        roots: ["/Applications"],
        symlinkAllowList: LauncherApplicationScanner.systemSymlinkAllowList(
          home: FileManager.default.homeDirectoryForCurrentUser.path))

      #expect(scanner.scan().contains { $0.path == "/Applications/Safari.app" })
    }
  }
#endif
