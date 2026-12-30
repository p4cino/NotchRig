import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Shows "In a call" while the microphone or the camera is in use by an app, and counts the
/// minutes per day for a week. It never records or listens: it reads whether the hardware is
/// running, which needs no permission.
public final class MeetingStatusPlugin: NotchPlugin, MeetingStatusProviding {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.meeting-status"),
    name: L10n.string("Meeting Status"),
    shortName: L10n.string("Call"),
    summary: L10n.string(
      "Shows when a call is on, from microphone and camera use. Nothing is recorded."),
    category: .communication,
    systemImage: "person.wave.2",
    isEnabledByDefault: false,
    permissions: [],
    tabGroup: .calls
  )

  private(set) var model: MeetingStatusModel?
  private let source: any MeetingSignalSource
  private let clock: MeetingStatusClock

  #if os(macOS)
    public convenience init() {
      self.init(source: SystemMeetingSignalSource(), clock: .system)
    }
  #endif

  init(source: any MeetingSignalSource, clock: MeetingStatusClock) {
    self.source = source
    self.clock = clock
  }

  public var isInCall: Bool { model?.isInCall ?? false }
  public var callStartedAt: Date? { model?.callStartedAt }

  public func start(context: PluginContext) {
    model = MeetingStatusModel(context: context, source: source, clock: clock)
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(MeetingStatusView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(MeetingStatusSettingsView(model: $0)) }
    }
  #endif
}
