#if os(macOS)
  import AppKit
  import Foundation
  import UniformTypeIdentifiers

  extension ClipboardServices {
    @MainActor static func system(
      hidesFromScreenCapture: @escaping @MainActor @Sendable () -> Bool
    ) -> Self {
      Self(
        pasteboard: MacPasteboard(),
        environmentObserver: MacClipboardEnvironmentObserver(),
        storage: FileClipboardStorage(),
        imageProcessor: ImageThumbnailer(),
        textRecognizer: VisionTextRecognizer(),
        workspace: MacClipboardWorkspace(),
        screenOCR: .system(hidesFromScreenCapture: hidesFromScreenCapture),
        time: .system
      )
    }
  }

  /// AppKit-backed pasteboard adapter.
  @MainActor
  final class MacPasteboard: ClipboardPasteboard {
    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
    private static let jpegMagic: [UInt8] = [0xFF, 0xD8, 0xFF]

    private let pasteboard: NSPasteboard
    private let frontmostBundleID: @MainActor () -> String?

    init(
      pasteboard: NSPasteboard = .general,
      frontmostBundleID: @escaping @MainActor () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
      }
    ) {
      self.pasteboard = pasteboard
      self.frontmostBundleID = frontmostBundleID
    }

    var changeCount: Int {
      pasteboard.changeCount
    }

    func readMetadata() -> PasteboardMetadata {
      let before = pasteboard.changeCount
      let types = Set(pasteboard.types?.map(\.rawValue) ?? [])
      let declaredSource =
        types.contains(Self.sourceType.rawValue)
        ? pasteboard.string(forType: Self.sourceType)
        : nil
      let after = pasteboard.changeCount
      return PasteboardMetadata(
        changeCount: before == after ? after : -1,
        types: types,
        declaredSourceBundleID: declaredSource,
        frontmostAppBundleID: frontmostBundleID()
      )
    }

    func readPayload(expectedChangeCount: Int) -> PasteboardPayload? {
      guard pasteboard.changeCount == expectedChangeCount else {
        return nil
      }

      let types = Set(pasteboard.types ?? [])
      let payload: PasteboardPayload

      // Check plain text before images because rich apps often attach TIFF previews to text.
      if types.contains(.string), let text = pasteboard.string(forType: .string), !text.isEmpty {
        payload = .text(text)
      } else if types.contains(.URL),
        let rawURL = pasteboard.string(forType: .URL)?
          .trimmingCharacters(in: .whitespacesAndNewlines),
        let url = URL(string: rawURL),
        ClipboardItem.isSafeWebURL(url)
      {
        payload = .link(url)
      } else if types.contains(.png), let data = pasteboard.data(forType: .png), !data.isEmpty {
        payload = .image(data)
      } else if types.contains(.tiff), let data = pasteboard.data(forType: .tiff), !data.isEmpty {
        payload = .image(data)
      } else {
        payload = .empty
      }

      guard pasteboard.changeCount == expectedChangeCount else {
        return nil
      }
      return payload
    }

    @discardableResult
    func writeString(_ string: String) -> Int {
      pasteboard.clearContents()
      pasteboard.setString(string, forType: .string)
      return pasteboard.changeCount
    }

    @discardableResult
    func writeImageData(_ data: Data) -> Int {
      let type: NSPasteboard.PasteboardType =
        if data.starts(with: Self.pngMagic) {
          .png
        } else if data.starts(with: Self.jpegMagic) {
          Self.jpegType
        } else {
          .png
        }
      pasteboard.clearContents()
      pasteboard.setData(data, forType: type)
      return pasteboard.changeCount
    }
  }

  /// Watches app activation and sleep/wake events to trigger pasteboard checks without polling.
  @MainActor
  final class MacClipboardEnvironmentObserver: ClipboardEnvironmentObserver {
    private var tokens: [any NSObjectProtocol] = []

    func start(
      onAppActivated: @escaping @MainActor () -> Void,
      onWillSleep: @escaping @MainActor () -> Void,
      onDidWake: @escaping @MainActor () -> Void
    ) {
      stop()
      let center = NSWorkspace.shared.notificationCenter
      register(
        center: center,
        name: NSWorkspace.didActivateApplicationNotification,
        handler: onAppActivated
      )
      register(
        center: center,
        name: NSWorkspace.willSleepNotification,
        handler: onWillSleep
      )
      register(
        center: center,
        name: NSWorkspace.didWakeNotification,
        handler: onDidWake
      )
    }

    func stop() {
      let center = NSWorkspace.shared.notificationCenter
      for token in tokens {
        center.removeObserver(token)
      }
      tokens.removeAll()
    }

    isolated deinit {
      stop()
    }

    private func register(
      center: NotificationCenter,
      name: Notification.Name,
      handler: @escaping @MainActor () -> Void
    ) {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated(handler)
      }
      tokens.append(token)
    }
  }

  /// Opens validated web links and presents an image picker panel for OCR.
  @MainActor
  final class MacClipboardWorkspace: ClipboardWorkspace {
    @discardableResult
    func openURL(_ url: URL) -> Bool {
      guard ClipboardItem.isSafeWebURL(url) else { return false }
      return NSWorkspace.shared.open(url)
    }

    func chooseImageFiles() async -> [URL] {
      guard !Task.isCancelled else { return [] }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.image]
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.prompt = "Scan"
      // A menu bar app is never frontmost, so the panel would open behind the current app.
      NSApp.activate()
      let response = await withTaskCancellationHandler {
        await panel.begin()
      } onCancel: {
        // Non-isolated onCancel cannot call @MainActor panel.cancel(nil) directly;
        // matches PluginFileShelf/macOS/SystemServices.swift.
        Task { @MainActor in panel.cancel(nil) }
      }
      return response == .OK ? panel.urls : []
    }
  }
#endif
