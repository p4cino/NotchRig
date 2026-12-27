import Foundation
import NotchPluginSDK
import Observation

/// A command together with the plugin that registered it.
public struct RegisteredCommand: Identifiable, Sendable {
  public let id: ContributionID
  public let command: PluginCommand

  fileprivate var sortKey: (String, String, String) {
    (command.title, id.plugin.rawValue, id.key)
  }
}

/// Searchable catalogue of the actions offered by active plugins.
@Observable
@MainActor
public final class CommandPaletteRegistry {
  private var commandsByPlugin: [PluginID: [String: PluginCommand]] = [:]

  public init() {}

  /// Finds commands matching every word of `query`, best match first. An empty query returns all
  /// commands. Case and diacritics are ignored. Commands of `excludingPlugins` are left out.
  public func search(
    _ query: String,
    excludingPlugins: Set<PluginID> = []
  ) -> [RegisteredCommand] {
    let terms = SearchText.words(in: query)
    var matches: [(command: RegisteredCommand, score: Int)] = []
    for (plugin, commands) in commandsByPlugin where !excludingPlugins.contains(plugin) {
      for command in commands.values {
        guard let score = score(command, for: terms) else { continue }
        let id = ContributionID(plugin: plugin, key: command.key)
        matches.append((RegisteredCommand(id: id, command: command), score))
      }
    }
    matches.sort {
      $0.score == $1.score
        ? $0.command.sortKey < $1.command.sortKey
        : $0.score > $1.score
    }
    return matches.map(\.command)
  }

  /// Performs the command. Returns `false` if its plugin has withdrawn it in the meantime.
  @discardableResult
  public func perform(_ id: ContributionID) -> Bool {
    guard let command = commandsByPlugin[id.plugin]?[id.key] else {
      return false
    }
    command.perform()
    return true
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    commandsByPlugin[plugin] = Dictionary(commands.map { ($0.key, $0) }) { _, latest in latest }
  }

  func removeAll(from plugin: PluginID) {
    commandsByPlugin[plugin] = nil
  }

  /// Returns `nil` unless every term matches the title or a keyword.
  private func score(_ command: PluginCommand, for terms: [String]) -> Int? {
    let titleWords = SearchText.words(in: command.title)
    let keywords = command.keywords.flatMap(SearchText.words)
    var total = 0
    for (index, term) in terms.enumerated() {
      if index < titleWords.count, titleWords[index].hasPrefix(term) {
        total += 4
      } else if titleWords.contains(where: { $0.hasPrefix(term) }) {
        total += 3
      } else if keywords.contains(where: { $0.hasPrefix(term) }) {
        total += 2
      } else if titleWords.contains(where: { $0.contains(term) }) {
        total += 1
      } else {
        return nil
      }
    }
    return total
  }
}

private enum SearchText {
  static func words(in text: String) -> [String] {
    text
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      // "ł" is a separate letter rather than "l" with a diacritic, so folding keeps it.
      .replacingOccurrences(of: "ł", with: "l")
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
  }
}
