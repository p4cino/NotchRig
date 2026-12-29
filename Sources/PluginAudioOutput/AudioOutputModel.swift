import Foundation
import NotchPluginSDK
import Observation

/// Mirrors the system's output devices into Command Palette actions and a list for the view.
///
/// Nothing polls and no task runs: CoreAudio calls back on every change, so the model only reacts.
/// It publishes no Live Activity: a changed output is not worth a compact-notch slot.
@Observable
@MainActor
final class AudioOutputModel {
  /// The palette offers at most this many "Switch Output to…" actions.
  static let maxCommands = 10

  private(set) var state: AudioOutputState
  private(set) var lastError: AudioOutputError?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let provider: any AudioOutputProvider
  @ObservationIgnored private var observation: (any AudioOutputObservation)?
  /// Set once by `shutDown()`. Late calls check it, so a stopped model cannot change anything.
  @ObservationIgnored private var isShutDown = false

  init(context: PluginContext, provider: any AudioOutputProvider) {
    self.context = context
    self.provider = provider
    state = provider.readState()
    observation = provider.observe { [weak self] in self?.refresh() }
    // A change between the first read and the subscription would otherwise go unnoticed.
    state = provider.readState()
    publishCommands()
  }

  // MARK: Actions

  /// Makes the device with this UID the default output.
  func select(_ id: String) {
    guard !isShutDown else { return }
    var failure: AudioOutputError?
    do {
      try provider.setDefaultOutput(id)
    } catch {
      failure = error
    }
    // The device is the source of truth, so the state is read back even after a failure. The
    // error is recorded afterwards, because a changed state clears the previous one.
    refresh()
    lastError = failure
  }

  /// Re-reads the devices. Called by the observation and after every `select`.
  func refresh() {
    guard !isShutDown else { return }
    let current = provider.readState()
    // The waveform's private aggregate device fires the device-list listener on every pause and
    // resume, so an unchanged state must not touch the palette or the view.
    guard current != state else { return }
    state = current
    // An error about a device that has come or gone is stale.
    lastError = nil
    publishCommands()
  }

  func shutDown() {
    guard !isShutDown else { return }
    isShutDown = true
    observation?.cancel()
    observation = nil
    context.setCommands([])
  }

  // MARK: Publishing

  private func publishCommands() {
    context.setCommands(commands)
  }

  /// One action per device that is not already the output; none when there is nothing to switch to.
  private var commands: [PluginCommand] {
    state.devices
      .filter { $0.id != state.defaultID }
      .prefix(Self.maxCommands)
      .map { device in
        let id = device.id
        return PluginCommand(
          key: "select.\(id)",
          title: L10n.format("Switch Output to %@", device.name),
          keywords: [
            "output", "audio", "speaker", "headphones", "airpods", "bluetooth", device.name,
            device.transport.title,
          ],
          systemImage: device.transport.systemImage
        ) { [weak self] in
          self?.select(id)
        }
      }
  }
}
