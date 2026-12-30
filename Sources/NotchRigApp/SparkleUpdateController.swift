import AppKit
import Foundation
import NotchCore
import Observation
import Sparkle

@Observable
@MainActor
final class SparkleUpdateController: NSObject, SPUUpdaterDelegate {
  let preferences: UpdatePreferences

  @ObservationIgnored private var controller: SPUStandardUpdaterController?
  @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

  private(set) var isAvailable = false
  private(set) var canCheckForUpdates = false
  private(set) var statusMessage: String?

  var automaticallyChecksForUpdates: Bool {
    get { controller?.updater.automaticallyChecksForUpdates ?? false }
    set {
      guard isAvailable else { return }
      controller?.updater.automaticallyChecksForUpdates = newValue
    }
  }

  var currentVersionDisplay: String {
    let info = Bundle.main.infoDictionary
    let shortVersion = info?["CFBundleShortVersionString"] as? String
    let bundleVersion = info?["CFBundleVersion"] as? String
    switch (shortVersion, bundleVersion) {
    case (let short?, let build?) where !short.isEmpty && !build.isEmpty:
      return "\(short) (\(build))"
    case (let short?, _) where !short.isEmpty:
      return short
    default:
      return AppStrings.string("Development")
    }
  }

  init(preferences: UpdatePreferences, environment: UpdateEnvironment = .current()) {
    self.preferences = preferences
    super.init()

    guard environment.isSparkleSupported else {
      isAvailable = false
      canCheckForUpdates = false
      statusMessage = AppStrings.string(
        "Automatic updates are unavailable outside a packaged, signed release bundle.")
      return
    }

    let updaterController = SPUStandardUpdaterController(
      startingUpdater: false,
      updaterDelegate: self,
      userDriverDelegate: nil
    )
    updaterController.updater.sendsSystemProfile = false
    self.controller = updaterController

    canCheckObservation = updaterController.updater.observe(
      \.canCheckForUpdates,
      options: [.initial, .new]
    ) { [weak self] _, change in
      let value = change.newValue ?? false
      Task { @MainActor [weak self] in
        self?.canCheckForUpdates = value
      }
    }

    do {
      try updaterController.updater.start()
      isAvailable = true
      statusMessage = nil
    } catch {
      isAvailable = false
      canCheckForUpdates = false
      statusMessage = AppStrings.format(
        "Automatic updates could not be started: %@", error.localizedDescription)
    }
  }

  func allowedChannels(for updater: SPUUpdater) -> Set<String> {
    preferences.allowedSparkleChannels
  }

  func setChannel(_ channel: UpdateChannel) {
    preferences.channel = channel
    if isAvailable {
      controller?.updater.resetUpdateCycleAfterShortDelay()
    }
  }

  func checkForUpdates() {
    guard isAvailable && canCheckForUpdates else { return }
    NSApp.activate()
    controller?.checkForUpdates(nil)
  }
}
