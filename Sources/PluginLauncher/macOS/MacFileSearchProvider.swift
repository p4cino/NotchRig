#if os(macOS)
  import Foundation

  /// Local filename search backed by `NSMetadataQuery` scoped to the user's home directory.
  ///
  /// Performs no custom content indexing, avoids direct disk probing of TCC-protected folders, and
  /// tears down the query and notification observers synchronously in `stopSearch()`.
  @MainActor
  final class MacFileSearchProvider: FileSearchProvider {
    private static let maximumGatheredMatches = 40

    private var activeQuery: NSMetadataQuery?
    private var observers: [any NSObjectProtocol] = []
    private var activeGeneration: UInt64 = 0
    private var onResults: (@MainActor @Sendable (UInt64, [LauncherFileMatch], Bool) -> Void)?
    private var onStatus: (@MainActor @Sendable (UInt64, FileSearchStatus) -> Void)?

    func startSearch(
      query: String,
      generation: UInt64,
      onResults: @escaping @MainActor @Sendable (UInt64, [LauncherFileMatch], Bool) -> Void,
      onStatus: @escaping @MainActor @Sendable (UInt64, FileSearchStatus) -> Void
    ) {
      stopSearch()
      let trimmed = LauncherText.query(query)
      guard !trimmed.isEmpty else {
        onResults(generation, [], true)
        return
      }

      let metadataQuery = NSMetadataQuery()
      metadataQuery.searchScopes = [NSMetadataQueryUserHomeScope]
      metadataQuery.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
        NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, trimmed),
        NSPredicate(
          format: "%K != %@",
          NSMetadataItemContentTypeTreeKey,
          "com.apple.application-bundle"
        ),
      ])
      metadataQuery.notificationBatchingInterval = 0.15

      activeQuery = metadataQuery
      activeGeneration = generation
      self.onResults = onResults
      self.onStatus = onStatus

      let center = NotificationCenter.default
      let updateObserver = center.addObserver(
        forName: .NSMetadataQueryDidUpdate,
        object: metadataQuery,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.publishResults(isFinal: false, for: generation)
        }
      }
      let finishObserver = center.addObserver(
        forName: .NSMetadataQueryDidFinishGathering,
        object: metadataQuery,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.publishResults(isFinal: true, for: generation)
        }
      }
      observers = [updateObserver, finishObserver]

      guard metadataQuery.start() else {
        stopSearch()
        onStatus(
          generation,
          .restricted(
            message:
              L10n.string(
                "Spotlight file search could not start. Check System Settings › Spotlight or Privacy & Security › Files & Folders for Notch Hub."
              )
          )
        )
        return
      }
    }

    func stopSearch() {
      activeGeneration &+= 1
      if let query = activeQuery {
        query.disableUpdates()
        query.stop()
        activeQuery = nil
      }
      let center = NotificationCenter.default
      for observer in observers {
        center.removeObserver(observer)
      }
      observers.removeAll()
      onResults = nil
      onStatus = nil
    }

    isolated deinit {
      stopSearch()
    }

    private func publishResults(isFinal: Bool, for generation: UInt64) {
      guard generation == activeGeneration, let query = activeQuery else { return }
      query.disableUpdates()
      var matches: [LauncherFileMatch] = []
      let total = min(query.resultCount, Self.maximumGatheredMatches)
      matches.reserveCapacity(total)

      for index in 0..<total {
        guard let item = query.result(at: index) as? NSMetadataItem,
          let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
          !path.isEmpty,
          !path.lowercased().hasSuffix(".app")
        else { continue }
        let name =
          (item.value(forAttribute: NSMetadataItemFSNameKey) as? String)
          ?? URL(fileURLWithPath: path).lastPathComponent
        let contentType = item.value(forAttribute: NSMetadataItemContentTypeKey) as? String
        let isDirectory = contentType == "public.folder"
        matches.append(LauncherFileMatch(name: name, path: path, isDirectory: isDirectory))
      }

      if !isFinal {
        query.enableUpdates()
      }

      let callback = onResults
      let statusCallback = onStatus
      callback?(generation, matches, isFinal)
      if isFinal {
        statusCallback?(generation, .finished)
      }
    }
  }
#endif
