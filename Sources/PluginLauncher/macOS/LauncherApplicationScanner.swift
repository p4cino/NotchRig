#if os(macOS)
  import Darwin
  import Foundation

  /// Finds `.app` bundles in a few directories. Pure file-system work with no actor isolation, so
  /// the provider can run it off the main actor and tests can run it on a temporary tree.
  ///
  /// Symbolic links are refused, with one exception: a link whose `realpath` ends inside one of
  /// `symlinkAllowList` (or at one) is followed. macOS 26 ships Safari as
  /// `/Applications/Safari.app -> ../System/Cryptexes/App/System/Applications/Safari.app`, so
  /// refusing every link hides it. A link anywhere else (a bundle in a folder the user can write
  /// pointing at an arbitrary place, or a dangling one) is still skipped. The hidden flag is read on
  /// the real item, because macOS itself flags the Safari link hidden; a link someone hid on
  /// purpose therefore still lists its bundle.
  struct LauncherApplicationScanner: Sendable {
    static let maximumInfoPlistBytes = 512 * 1024
    /// Folders below a root that are searched: the root itself and one level of subfolders.
    static let scanDepth = 2

    /// Where a followed link may end.
    static func systemSymlinkAllowList(home: String) -> [String] {
      [
        "/System/Applications",
        "/System/Cryptexes/App/System/Applications",
        "/Applications",
        home + "/Applications",
      ]
    }

    let roots: [String]
    let symlinkAllowList: [String]

    private struct Scan {
      let allowed: [String]
      var seenRealPaths: Set<String> = []
      var results: [LauncherApplication] = []
    }

    func scan() -> [LauncherApplication] {
      // An entry is resolved through its parents (`/System/Cryptexes` is itself behind a link),
      // but an entry that is a link at its last component is not trusted: `~/Applications` is
      // writable by the user, and a link there must not turn its target into an allowed root.
      var scan = Scan(
        allowed: symlinkAllowList.compactMap { Self.isLink($0) ? nil : Self.realPath($0) })
      for root in roots {
        if Task.isCancelled { return [] }
        guard let real = Self.followed(root, allowed: scan.allowed), Self.isDirectory(real) else {
          continue
        }
        scanDirectory(display: root, real: real, remainingDepth: Self.scanDepth, scan: &scan)
      }
      return scan.results.sorted { lhs, rhs in
        let left = LauncherText.fold(lhs.name)
        let right = LauncherText.fold(rhs.name)
        return left == right ? lhs.path < rhs.path : left < right
      }
    }

    /// `display` is the path the user knows (it can go through a link), `real` the directory that
    /// is read. A bundle reached through a followed link keeps its display path, so the result
    /// reads `/Applications/Safari.app`, and is counted once by its real path.
    private func scanDirectory(
      display: String, real: String, remainingDepth: Int, scan: inout Scan
    ) {
      guard remainingDepth > 0, !Task.isCancelled,
        let names = try? FileManager.default.contentsOfDirectory(atPath: real)
      else { return }

      for name in names.sorted() where !name.hasPrefix(".") {
        if Task.isCancelled { return }
        // The hidden flag is read on the real item: macOS itself marks the link
        // `/Applications/Safari.app` hidden, and the bundle behind it is not.
        guard let childReal = Self.followed(real + "/" + name, allowed: scan.allowed),
          !Self.isHidden(childReal), Self.isDirectory(childReal)
        else { continue }
        let childDisplay = display + "/" + name

        if URL(fileURLWithPath: name).pathExtension.lowercased() == "app" {
          // A link named `.app` must still end at a bundle.
          guard URL(fileURLWithPath: childReal).pathExtension.lowercased() == "app",
            scan.seenRealPaths.insert(Self.realPath(childReal) ?? childReal).inserted
          else { continue }
          let metadata = Self.readBundleMetadata(atPath: childReal)
          let fallbackName = URL(fileURLWithPath: childDisplay).deletingPathExtension()
            .lastPathComponent
          let title = LauncherText.title(metadata.displayName ?? fallbackName)
          guard !title.isEmpty else { continue }
          scan.results.append(
            LauncherApplication(
              name: title, path: childDisplay, bundleIdentifier: metadata.bundleIdentifier))
        } else if remainingDepth > 1 {
          scanDirectory(
            display: childDisplay, real: childReal, remainingDepth: remainingDepth - 1,
            scan: &scan)
        }
      }
    }

    /// `path` itself when it is not a link, its `realpath` when it is a link that ends inside the
    /// allow-list, and `nil` for every other link (or when the entry cannot be read).
    static func followed(_ path: String, allowed: [String]) -> String? {
      var info = stat()
      guard lstat(path, &info) == 0 else { return nil }
      guard info.st_mode & S_IFMT == S_IFLNK else { return path }
      guard let target = realPath(path),
        allowed.contains(where: { target == $0 || target.hasPrefix($0 + "/") })
      else { return nil }
      return target
    }

    private static func isLink(_ path: String) -> Bool {
      var info = stat()
      return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func realPath(_ path: String) -> String? {
      guard let resolved = Darwin.realpath(path, nil) else { return nil }
      defer { free(resolved) }
      return String(cString: resolved)
    }

    /// The Finder's hidden flag (`chflags hidden`), which `.skipsHiddenFiles` honoured before.
    private static func isHidden(_ path: String) -> Bool {
      var info = stat()
      return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0
    }

    private static func isDirectory(_ path: String) -> Bool {
      var info = stat()
      return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func readBundleMetadata(
      atPath appPath: String
    ) -> (displayName: String?, bundleIdentifier: String?) {
      let plistPath = appPath + "/Contents/Info.plist"
      var info = stat()
      guard lstat(plistPath, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_size > 0, info.st_size <= maximumInfoPlistBytes,
        let data = FileManager.default.contents(atPath: plistPath),
        let plist = try? PropertyListSerialization.propertyList(
          from: data, options: [], format: nil) as? [String: Any]
      else {
        return (nil, nil)
      }
      let displayName =
        (plist["CFBundleDisplayName"] as? String)
        ?? (plist["CFBundleName"] as? String)
      return (displayName, plist["CFBundleIdentifier"] as? String)
    }
  }
#endif
