import NotchPluginSDK
import Testing

@testable import NotchCore

@MainActor
struct CommandPaletteRegistryTests {
  private let registry = CommandPaletteRegistry()
  private let timers = PluginID("test.timers")
  private let audio = PluginID("test.audio")

  private func command(
    _ title: String,
    keywords: [String] = [],
    perform: @escaping @MainActor @Sendable () -> Void = {}
  ) -> PluginCommand {
    PluginCommand(
      key: title, title: title, keywords: keywords, systemImage: "ant", perform: perform)
  }

  private func titles(_ query: String) -> [String] {
    registry.search(query).map(\.command.title)
  }

  @Test func emptyQueryListsEverythingAlphabetically() {
    registry.setCommands([command("Start Timer"), command("Cancel Timer")], from: timers)
    registry.setCommands([command("Mute Microphone")], from: audio)

    #expect(titles("  ") == ["Cancel Timer", "Mute Microphone", "Start Timer"])
  }

  @Test func ranksTitleAboveKeywordAboveSubstring() {
    registry.setCommands(
      [
        command("Restart"),
        command("Begin", keywords: ["start"]),
        command("Quick Start"),
        command("Start Timer"),
      ], from: timers)

    #expect(titles("start") == ["Start Timer", "Quick Start", "Begin", "Restart"])
  }

  @Test func requiresEveryWordInAnyOrder() {
    registry.setCommands([command("Start Focus Timer"), command("Start Stopwatch")], from: timers)

    #expect(titles("start") == ["Start Focus Timer", "Start Stopwatch"])
    #expect(titles("tim sta") == ["Start Focus Timer"])
    #expect(titles("start volume").isEmpty)
  }

  @Test(arguments: ["zolw", "ŻÓŁW", "żółw", "Zolw"])
  func ignoresCaseAndPolishDiacritics(query: String) {
    registry.setCommands([command("Żółw")], from: timers)
    #expect(titles(query) == ["Żółw"])
  }

  @Test func performsCommandUntilItsPluginIsDisabled() throws {
    var performCount = 0
    registry.setCommands([command("Start") { performCount += 1 }], from: timers)
    let id = try #require(registry.search("start").first?.id)

    #expect(registry.perform(id))
    registry.removeAll(from: timers)
    #expect(!registry.perform(id))
    #expect(performCount == 1)
  }

  @Test func removalAndReplacementAffectOnlyThatPlugin() {
    registry.setCommands([command("Pause")], from: timers)
    registry.setCommands([command("Mute")], from: audio)

    registry.setCommands([command("Resume")], from: timers)
    #expect(titles("") == ["Mute", "Resume"])

    registry.removeAll(from: timers)
    #expect(titles("") == ["Mute"])
  }

  @Test func deduplicatesDuplicateCommandKeysWithinSamePlugin() throws {
    var ran = ""
    registry.setCommands(
      [
        PluginCommand(key: "dup", title: "Old Title", systemImage: "ant") { ran = "old" },
        PluginCommand(key: "dup", title: "New Title", systemImage: "ant") { ran = "new" },
      ], from: timers)

    let results = registry.search("")
    #expect(results.map(\.command.title) == ["New Title"])
    let id = try #require(results.first?.id)
    #expect(registry.perform(id))
    #expect(ran == "new")
  }
}
