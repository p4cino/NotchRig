import Foundation
import NotchPluginSDK
import Observation

/// User-visible status of the most recent shortcut operation.
public enum ShortcutsStatus: Equatable, Sendable {
  case succeeded(name: String, output: String)
  case failed(name: String, message: String)
  case cancelled(name: String)
  case listFailed(String)
  case invalidName
  case busy(runningName: String)
}

/// State and orchestration for pinned Apple Shortcuts.
///
/// Does zero work at `start()`: no `/usr/bin/shortcuts list` call runs until the view appears
/// or the user clicks *Refresh*. Persists only validated pinned shortcut names. Publishes a
/// transient Live Activity only while a shortcut is running, and kills any running subprocess
/// (process group `SIGKILL`) synchronously in `stop()`.
@MainActor
@Observable
public final class ShortcutsModel {
  static let pinnedPreferenceKey = "pinnedShortcuts"
  static let runningActivityKey = "running-shortcut"

  public private(set) var availableShortcuts: [String] = []
  public private(set) var pinnedNames: [String] = []
  public private(set) var isRefreshing = false
  public private(set) var hasLoadedOnce = false
  public private(set) var runningShortcut: String?
  public private(set) var lastStatus: ShortcutsStatus?

  private let context: PluginContext
  private let runner: any ShortcutsRunner
  private var isStopped = false
  private var listGeneration: UInt64 = 0
  private var runGeneration: UInt64 = 0
  private var listTask: Task<Void, Never>?
  private var runTask: Task<Void, Never>?

  public init(context: PluginContext, runner: any ShortcutsRunner) {
    self.context = context
    self.runner = runner
    loadPinnedShortcuts()
    registerCommands()
  }

  /// Lazily refreshes the shortcuts list only the first time the expanded view appears.
  public func onViewAppear() {
    guard !isStopped, context.isActive, !hasLoadedOnce, !isRefreshing else { return }
    refreshShortcuts()
  }

  public func refreshShortcuts() {
    guard !isStopped, context.isActive, !isRefreshing else { return }
    isRefreshing = true
    listGeneration &+= 1
    let activeGeneration = listGeneration

    listTask = context.run { [weak self] in
      guard let self else { return }
      do {
        let names = try await self.runner.listShortcuts()
        guard !self.isStopped, self.context.isActive, self.listGeneration == activeGeneration,
          !Task.isCancelled
        else {
          return
        }
        var seen: Set<String> = []
        let validated = names.compactMap { raw -> String? in
          guard let name = try? ValidatedShortcutName.validate(raw),
            seen.insert(name.value).inserted
          else { return nil }
          return name.value
        }
        self.availableShortcuts = validated
        self.hasLoadedOnce = true
        self.isRefreshing = false
        self.listTask = nil
      } catch is CancellationError {
        guard !self.isStopped, self.context.isActive, self.listGeneration == activeGeneration else {
          return
        }
        self.isRefreshing = false
        self.listTask = nil
      } catch let listError as ShortcutsListError where listError == .cancelled {
        guard !self.isStopped, self.context.isActive, self.listGeneration == activeGeneration else {
          return
        }
        self.isRefreshing = false
        self.listTask = nil
      } catch {
        guard !self.isStopped, self.context.isActive, self.listGeneration == activeGeneration else {
          return
        }
        self.isRefreshing = false
        self.listTask = nil
        // Never wipe persisted pinned shortcuts on a transient list failure.
        self.lastStatus = .listFailed(error.localizedDescription)
      }
    }
  }

  public func isPinned(_ name: String) -> Bool {
    pinnedNames.contains(name)
  }

  public func togglePin(_ rawName: String) {
    guard !isStopped, context.isActive else { return }
    guard let validated = try? ValidatedShortcutName.validate(rawName) else {
      lastStatus = .invalidName
      return
    }
    if let index = pinnedNames.firstIndex(of: validated.value) {
      pinnedNames.remove(at: index)
    } else {
      pinnedNames.append(validated.value)
    }
    persistPinnedShortcuts()
    registerCommands()
  }

  public func runShortcut(_ rawName: String) {
    guard !isStopped, context.isActive else { return }
    guard let validated = try? ValidatedShortcutName.validate(rawName) else {
      lastStatus = .invalidName
      return
    }
    if let active = runningShortcut {
      lastStatus = .busy(runningName: active)
      return
    }

    runningShortcut = validated.value
    lastStatus = nil
    runGeneration &+= 1
    let activeGeneration = runGeneration
    publishRunningActivity(name: validated.value)
    registerCommands()

    runTask = context.run { [weak self] in
      guard let self else { return }
      do {
        let outcome = try await self.runner.runShortcut(named: validated)
        guard !self.isStopped, self.context.isActive, self.runGeneration == activeGeneration,
          !Task.isCancelled
        else {
          return
        }
        self.runningShortcut = nil
        self.runTask = nil
        self.context.endActivity(key: Self.runningActivityKey)
        switch outcome {
        case .succeeded(let output):
          self.lastStatus = .succeeded(name: validated.value, output: output)
        case .failed(let exitCode, let stderr):
          let message = stderr.isEmpty ? L10n.format("Exited with status %d.", exitCode) : stderr
          self.lastStatus = .failed(name: validated.value, message: message)
        case .cancelled:
          self.lastStatus = .cancelled(name: validated.value)
        case .binaryUnavailable:
          self.lastStatus = .failed(
            name: validated.value, message: L10n.string("/usr/bin/shortcuts not found."))
        }
        self.registerCommands()
      } catch is CancellationError {
        return
      } catch {
        guard !self.isStopped, self.context.isActive, self.runGeneration == activeGeneration else {
          return
        }
        self.runningShortcut = nil
        self.runTask = nil
        self.context.endActivity(key: Self.runningActivityKey)
        self.lastStatus = .failed(name: validated.value, message: error.localizedDescription)
        self.registerCommands()
      }
    }
  }

  public func cancelRunning() {
    guard !isStopped, context.isActive, let name = runningShortcut else { return }
    runGeneration &+= 1
    runTask?.cancel()
    runTask = nil
    runningShortcut = nil
    runner.cancelAll()
    context.endActivity(key: Self.runningActivityKey)
    lastStatus = .cancelled(name: name)
    registerCommands()
  }

  /// Synchronously terminates any active subprocesses (`list` or `run`) via `SIGKILL` to their
  /// process groups and clears transient state and Live Activities.
  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    listGeneration &+= 1
    runGeneration &+= 1
    runner.cancelAll()
    listTask?.cancel()
    listTask = nil
    runTask?.cancel()
    runTask = nil
    isRefreshing = false
    runningShortcut = nil
    lastStatus = nil
    context.endActivity(key: Self.runningActivityKey)
  }

  private func publishRunningActivity(name: String) {
    context.publish(
      LiveActivity(
        key: Self.runningActivityKey,
        title: name,
        systemImage: "play.fill",
        content: .text(L10n.string("Running…")),
        priority: .standard,
        action: LiveActivity.Action(
          title: L10n.string("Cancel"),
          commandKey: ShortcutsPlugin.CommandKey.cancelRunning
        )
      )
    )
  }

  private func loadPinnedShortcuts() {
    guard let stored = context.preference([String].self, forKey: Self.pinnedPreferenceKey) else {
      return
    }
    var seen: Set<String> = []
    pinnedNames = stored.compactMap { raw in
      guard let valid = try? ValidatedShortcutName.validate(raw),
        seen.insert(valid.value).inserted
      else { return nil }
      return valid.value
    }
  }

  private func persistPinnedShortcuts() {
    try? context.setPreference(pinnedNames, forKey: Self.pinnedPreferenceKey)
  }

  private func registerCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: ShortcutsPlugin.CommandKey.refresh,
        title: L10n.string("Refresh Shortcuts"),
        keywords: ["shortcuts", "refresh", "reload", "list"],
        systemImage: "arrow.clockwise"
      ) { [weak self] in
        self?.refreshShortcuts()
      }
    ]

    if runningShortcut != nil {
      commands.append(
        PluginCommand(
          key: ShortcutsPlugin.CommandKey.cancelRunning,
          title: L10n.string("Cancel Running Shortcut"),
          keywords: ["shortcut", "cancel", "stop"],
          systemImage: "stop.fill"
        ) { [weak self] in
          self?.cancelRunning()
        }
      )
    }

    for name in pinnedNames {
      commands.append(
        PluginCommand(
          key: ValidatedShortcutName.commandKey(for: name),
          title: L10n.format("Run Shortcut: %@", name),
          keywords: ["shortcut", "run", name],
          systemImage: "command.square"
        ) { [weak self] in
          self?.runShortcut(name)
        }
      )
    }

    context.setCommands(commands)
  }
}
