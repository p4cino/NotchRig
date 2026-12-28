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
/// Calendar events, Bookmarks, and Keep Awake always require explicit confirmation. A dictation can
/// be inserted into the app that was frontmost when it started; Accessibility is requested only
/// after the user presses Insert.
public final class VoiceCapturePlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.voice-capture"),
    name: "Voice Capture",
    shortName: "Voice",
    summary: "Offline Polish & English voice commands with mandatory confirmation.",
    category: .productivity,
    systemImage: "mic",
    isEnabledByDefault: true,
    permissions: [.microphone, .speechRecognition, .reminders, .calendars, .accessibility]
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
    let insert: VoiceInsertServices?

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
      insert: VoiceInsertServices? = nil
    ) {
      self.insert = insert
      self.transcriber = transcriber
      self.intentParser = intentParser
      self.permissions = permissions
      self.eventKit = eventKit
      self.dispatcher = dispatcher
      self.hotkey = hotkey
      self.time = time
      self.modelDownloader = modelDownloader
      self.modelsDirectory = modelsDirectory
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
      insertServices: services.insert
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init(dispatcher: VoicePluginDispatcher = .unavailable) {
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
          insert: SystemVoiceInsertServices.make()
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
