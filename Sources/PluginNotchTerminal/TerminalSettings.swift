import Foundation
import NotchPluginSDK
import Observation

/// Persistent preferences for `PluginNotchTerminal`.
@Observable
@MainActor
final class TerminalSettings {
  nonisolated static let storageKey = "settings"
  nonisolated static let defaultTimeoutSeconds = 60
  nonisolated static let minimumTimeoutSeconds = 5
  nonisolated static let maximumTimeoutSeconds = 300
  nonisolated static let maximumPinnedCommands = 12

  struct Values: Equatable, Codable, Sendable {
    /// Explicit opt-in for running commands via `/bin/zsh -c`. Off by default.
    var shellModeEnabled = false
    /// Working directory for commands. Empty string resolves to `$HOME`.
    var workingDirectory = ""
    /// Timeout per command run, clamped to `5...300` seconds.
    var timeoutSeconds = TerminalSettings.defaultTimeoutSeconds
    /// Bounded pinned commands, each storing the execution mode it was authored for.
    var pinnedCommands: [TerminalPinnedCommand] = []
    /// When false (default), command outputs are kept in memory only and never persisted to disk.
    var saveOutputInHistory = false
    /// Sets `sharingType = .none` on the pop-out command input panel.
    var hideInputFromScreenCapture = true

    init() {}

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      shellModeEnabled =
        (try? container.decodeIfPresent(Bool.self, forKey: .shellModeEnabled)) ?? false
      workingDirectory =
        (try? container.decodeIfPresent(String.self, forKey: .workingDirectory)) ?? ""
      let rawTimeout =
        (try? container.decodeIfPresent(Int.self, forKey: .timeoutSeconds))
        ?? TerminalSettings.defaultTimeoutSeconds
      timeoutSeconds = TerminalSettings.clampTimeout(rawTimeout)
      let rawPins =
        (try? container.decodeIfPresent([TerminalPinnedCommand].self, forKey: .pinnedCommands))
        ?? []
      pinnedCommands = Array(rawPins.prefix(TerminalSettings.maximumPinnedCommands))
      saveOutputInHistory =
        (try? container.decodeIfPresent(Bool.self, forKey: .saveOutputInHistory)) ?? false
      hideInputFromScreenCapture =
        (try? container.decodeIfPresent(Bool.self, forKey: .hideInputFromScreenCapture)) ?? true
    }
  }

  var values: Values {
    didSet {
      let clamped = Self.clampTimeout(values.timeoutSeconds)
      if values.timeoutSeconds != clamped {
        values.timeoutSeconds = clamped
        return
      }
      if values.pinnedCommands.count > Self.maximumPinnedCommands {
        values.pinnedCommands = Array(values.pinnedCommands.prefix(Self.maximumPinnedCommands))
        return
      }
      guard values != oldValue else { return }
      save()
      onChange?(values, oldValue)
    }
  }

  @ObservationIgnored var onChange: (@MainActor (Values, Values) -> Void)?
  @ObservationIgnored private let context: PluginContext

  init(context: PluginContext) {
    self.context = context
    values = context.preference(Values.self, forKey: Self.storageKey) ?? Values()
  }

  nonisolated static func clampTimeout(_ value: Int) -> Int {
    min(max(value, minimumTimeoutSeconds), maximumTimeoutSeconds)
  }

  private func save() {
    do {
      try context.setPreference(values, forKey: Self.storageKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; ignore stale writes.
    } catch {
      assertionFailure("TerminalSettings.Values must always be encodable: \(error)")
    }
  }
}
