import NotchPluginSDK
import Observation

/// State and actions of the onboarding window. It uses the registry and the settings the app
/// already has, so a choice is stored as the same plugin overrides as Settings › Plugins.
///
/// It never asks for a permission and never starts a plugin by itself. On a first run the app defers
/// plugin activation until `finish()` or `skip()`, so a plugin that is about to be switched off is
/// not even created.
@Observable
@MainActor
public final class OnboardingController {
  public let catalog: OnboardingCatalog
  public private(set) var selection: OnboardingSelection
  public private(set) var isFinished = false

  /// What was enabled when the window opened, so that Done changes only what the user changed and
  /// does not undo a toggle made meanwhile in Settings.
  @ObservationIgnored private let initialSelection: OnboardingSelection
  @ObservationIgnored private let plugins: PluginRegistry
  @ObservationIgnored private let settings: NotchSettings

  /// The choice starts as what is enabled now: the defaults on a first run, the user's current
  /// choice when the window is reopened from Settings.
  public init(
    plugins: PluginRegistry,
    settings: NotchSettings,
    groups: [PluginID: OnboardingGroup]
  ) {
    self.plugins = plugins
    self.settings = settings
    let manifests = plugins.entries.map(\.manifest)
    catalog = OnboardingCatalog(manifests: manifests, groups: groups)
    let initial = OnboardingSelection(
      enabled: Set(manifests.filter { plugins.isEnabled($0.id) }.map(\.id)))
    initialSelection = initial
    selection = initial
  }

  /// The preset the current selection equals, or `nil` for a custom mix.
  public var activePreset: OnboardingPreset? {
    selection.matchingPreset(among: catalog.manifests)
  }

  public func choose(_ preset: OnboardingPreset) {
    guard !isFinished else { return }
    selection.apply(preset, among: catalog.manifests)
  }

  public func setEnabled(_ isEnabled: Bool, for plugin: PluginID) {
    guard !isFinished else { return }
    selection.setEnabled(isEnabled, for: plugin)
  }

  /// Applies the selection, records that the onboarding is done and lets deferred plugins start.
  public func finish() {
    guard !isFinished else { return }
    isFinished = true
    for manifest in catalog.manifests {
      let wanted = selection.isEnabled(manifest.id)
      // Only a real change is stored, so the plugins the user left alone keep following their
      // default.
      if wanted != initialSelection.isEnabled(manifest.id) {
        plugins.setEnabled(wanted, for: manifest.id)
      }
    }
    settings.values.onboardingStatus = .completed
    plugins.resumeActivation()
  }

  /// Keeps today's settings. The first time, that also records that the onboarding was seen.
  public func skip() {
    guard !isFinished else { return }
    isFinished = true
    if settings.values.onboardingStatus == nil {
      settings.values.onboardingStatus = .skipped
    }
    plugins.resumeActivation()
  }
}
