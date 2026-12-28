import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Offline Polish + English voice commands from the notch.
///
/// Supports on-device Apple Speech (`requiresOnDeviceRecognition = true`) or a user-configured local
/// `whisper.cpp` CLI + `.bin` model, with optional Apple Foundation Models intent parsing and a
/// deterministic pure-Swift fallback. All permissions are requested lazily on user action, and
/// Calendar events, Bookmarks, and Keep Awake always require explicit confirmation.
public final class VoiceCapturePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.voice-capture"),
    name: "Voice Capture",
    shortName: "Voice",
    summary: "Offline Polish & English voice commands with mandatory confirmation.",
    category: .productivity,
    systemImage: "mic",
    isEnabledByDefault: true,
    permissions: [.microphone, .speechRecognition, .reminders, .calendars]
  )

  private(set) var model: VoiceCaptureModel?
  private let makeServices: @MainActor () -> Services

  struct Services {
    let transcriber: any VoiceTranscriber
    let intentParser: any VoiceIntentParser
    let permissions: any VoicePermissionBridge
    let eventKit: any VoiceEventKitStore
    let dispatcher: VoicePluginDispatcher
    let hotkey: any VoiceHotkeyRegistrar
    let time: VoiceTimeSource
    let modelDownloader: any VoiceModelDownloader
    let modelsDirectory: URL
    let summarizer: any VoiceSummarizer
    let agentHandoff: any VoiceAgentHandoff
    let folderChooser: any VoiceFolderChooser

    @MainActor
    init(
      transcriber: any VoiceTranscriber,
      intentParser: any VoiceIntentParser,
      permissions: any VoicePermissionBridge,
      eventKit: any VoiceEventKitStore,
      dispatcher: VoicePluginDispatcher,
      hotkey: any VoiceHotkeyRegistrar,
      time: VoiceTimeSource,
      modelDownloader: any VoiceModelDownloader = NoOpVoiceModelDownloader(),
      modelsDirectory: URL = VoiceModelManager.defaultModelsDirectory(),
      summarizer: any VoiceSummarizer = UnavailableVoiceSummarizer(),
      agentHandoff: any VoiceAgentHandoff = UnavailableVoiceAgentHandoff(),
      folderChooser: any VoiceFolderChooser = NoOpVoiceFolderChooser()
    ) {
      self.transcriber = transcriber
      self.intentParser = intentParser
      self.permissions = permissions
      self.eventKit = eventKit
      self.dispatcher = dispatcher
      self.hotkey = hotkey
      self.time = time
      self.modelDownloader = modelDownloader
      self.modelsDirectory = modelsDirectory
      self.summarizer = summarizer
      self.agentHandoff = agentHandoff
      self.folderChooser = folderChooser
    }
  }

  init(makeServices: @escaping @MainActor () -> Services) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    let services = makeServices()
    model = VoiceCaptureModel(
      context: context,
      transcriber: services.transcriber,
      intentParser: services.intentParser,
      permissions: services.permissions,
      eventKit: services.eventKit,
      dispatcher: services.dispatcher,
      hotkey: services.hotkey,
      time: services.time,
      modelDownloader: services.modelDownloader,
      modelsDirectory: services.modelsDirectory,
      summarizer: services.summarizer,
      agentHandoff: services.agentHandoff,
      folderChooser: services.folderChooser
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    /// Creates the plugin with the real on-device services.
    ///
    /// - Parameter dispatcher: Routes tasks and notes to the sibling plugins.
    /// - Parameter agentHandoff: Resolves the AI Agents plugin when the user sends a transcript to
    ///   an agent. The default has no agents.
    public convenience init(
      dispatcher: VoicePluginDispatcher = .unavailable,
      agentHandoff: @escaping @MainActor () -> any VoiceAgentHandoff = {
        UnavailableVoiceAgentHandoff()
      }
    ) {
      self.init(makeServices: {
        Services(
          transcriber: CompositeVoiceTranscriber(),
          intentParser: FoundationModelsIntentParser(),
          permissions: MacVoicePermissionBridge(),
          eventKit: EventKitVoiceStore(),
          dispatcher: dispatcher,
          hotkey: CarbonHotkeyRegistrar(),
          time: .system,
          modelDownloader: URLSessionVoiceModelDownloader(),
          modelsDirectory: VoiceModelManager.defaultModelsDirectory(),
          summarizer: FoundationModelsVoiceSummarizer(),
          agentHandoff: agentHandoff(),
          folderChooser: MacVoiceFolderChooser()
        )
      })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(VoiceCaptureView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(VoiceCaptureSettingsView(model: $0)) }
    }
  #endif
}
