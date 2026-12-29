#if os(macOS)
  import AppKit
  import Foundation
  import NotchPluginSDK

  extension FileConverterServices {
    static var system: FileConverterServices {
      FileConverterServices(
        image: AppleImageConversionEngine(),
        media: AppleMediaConversionEngine(),
        document: AppleDocumentConversionEngine(),
        workspace: LocalOutputWorkspace(),
        clock: .system,
        reveal: { url in
          NSWorkspace.shared.activateFileViewerSelecting([url])
        },
        chooseFFmpegPath: {
          let panel = NSOpenPanel()
          panel.title = L10n.string("Choose local ffmpeg executable")
          panel.canChooseFiles = true
          panel.canChooseDirectories = false
          panel.allowsMultipleSelection = false
          panel.treatsFilePackagesAsDirectories = false
          guard await panel.begin() == .OK else { return nil }
          return panel.url?.path
        }
      )
    }
  }
#endif
