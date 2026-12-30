import Foundation
import NotchPluginSDK
import Observation

/// One task the summary found, which the user may edit before it goes to the Tasks & Planner.
struct VoiceActionItemDraft: Identifiable, Hashable, Sendable {
  enum Status: Hashable, Sendable {
    case pending
    case added
    case failed(String)
  }

  let id: UUID
  var title: String
  var status: Status = .pending
}

/// A finished recording that the user can read, edit, summarize and hand on.
///
/// Everything here happens on a button the user pressed: nothing summarizes, adds a task or starts
/// an agent by itself. The text lives only in memory and is dropped by `discard()` and `stop()`;
/// nothing is stored, logged or sent anywhere. The model that summarizes runs on this Mac.
@Observable
@MainActor
final class VoiceTranscriptWorkspace {
  enum SummaryState: Equatable {
    case idle
    case summarizing
    case ready
    /// The model cannot run now. The user may pick the plain summary or leave it.
    case unavailable(VoiceSummaryUnavailableReason)
    case failed(VoiceSummaryError)
  }

  enum AgentState: Equatable {
    case idle
    case running(runnerName: String)
    /// Stop was pressed and the agent is shutting down. A new run waits for it.
    case stopping(runnerName: String)
    case finished(runnerName: String)
    case failed(String)
  }

  /// Whether a recording is open. The view shows the workspace exactly then.
  private(set) var isOpen = false

  /// What the user sees and edits. Cut to `maxTranscriptCharacters`.
  var transcript = "" {
    didSet {
      if transcript.count > VoiceSummaryLimits.maxTranscriptCharacters {
        transcript = String(transcript.prefix(VoiceSummaryLimits.maxTranscriptCharacters))
      }
    }
  }

  private(set) var summaryState: SummaryState = .idle
  private(set) var summary: VoiceSummaryResult?
  private(set) var actionItems: [VoiceActionItemDraft] = []
  private(set) var taskMessage: String?

  var agentSource: VoiceAgentPromptSource = .transcript
  var selectedRunnerID: String?
  var agentDirectoryText = ""
  private(set) var agentState: AgentState = .idle

  var hasText: Bool { !VoiceTranscriptText.normalized(transcript).isEmpty }
  var isSummarizing: Bool { summaryState == .summarizing }
  /// True from "Send" until the agent has ended, also while it is stopping.
  var isAgentRunning: Bool {
    switch agentState {
    case .running, .stopping: true
    case .idle, .finished, .failed: false
    }
  }
  var pendingActionItemCount: Int {
    actionItems.filter { $0.status != .added }.count
  }

  /// Whether the AI Agents plugin is currently enabled.
  var isAgentPluginEnabled: Bool { agentHandoff.isAgentPluginEnabled }

  /// The agents that can run now, read at the moment of asking.
  var runners: [VoiceAgentRunner] { agentHandoff.runners }

  func refreshRunners() { agentHandoff.refreshRunners() }

  /// The exact text an agent would receive, or `nil` when there is nothing to send.
  var agentPromptPreview: String? {
    VoiceAgentPromptBuilder.prompt(
      source: agentSource, transcript: transcript, summary: summary?.summary,
      actionItems: actionItems.map(\.title))
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let summarizer: any VoiceSummarizer
  @ObservationIgnored private let fallback = RuleBasedVoiceSummarizer()
  @ObservationIgnored private let dispatcher: VoicePluginDispatcher
  @ObservationIgnored private let agentHandoff: any VoiceAgentHandoff
  @ObservationIgnored private let folderChooser: any VoiceFolderChooser
  @ObservationIgnored private let homeDirectory: String
  @ObservationIgnored private let probe: @Sendable (String) -> VoiceAgentDirectory.Kind

  @ObservationIgnored private var isStopped = false
  /// Titles already added to the Tasks & Planner from this recording, so a second summary does
  /// not offer them again. Held in memory only.
  @ObservationIgnored private var addedKeys = Set<String>()
  @ObservationIgnored private var summaryGeneration = 0
  @ObservationIgnored private var agentGeneration = 0
  @ObservationIgnored private var folderGeneration = 0
  @ObservationIgnored private var summaryTask: Task<Void, Never>?
  @ObservationIgnored private var agentTask: Task<Void, Never>?
  @ObservationIgnored private var folderTask: Task<Void, Never>?

  init(
    context: PluginContext,
    summarizer: any VoiceSummarizer,
    dispatcher: VoicePluginDispatcher,
    agentHandoff: any VoiceAgentHandoff,
    folderChooser: any VoiceFolderChooser,
    homeDirectory: String = NSHomeDirectory(),
    probe: @escaping @Sendable (String) -> VoiceAgentDirectory.Kind = {
      VoiceAgentDirectory.fileSystemProbe($0)
    }
  ) {
    self.context = context
    self.summarizer = summarizer
    self.dispatcher = dispatcher
    self.agentHandoff = agentHandoff
    self.folderChooser = folderChooser
    self.homeDirectory = homeDirectory
    self.probe = probe
  }

  // MARK: Lifecycle

  /// Opens a finished recording, replacing any earlier one.
  func open(transcript text: String) {
    guard !isStopped, context.isActive else { return }
    reset()
    agentHandoff.refreshRunners()
    transcript = VoiceTranscriptText.normalized(text)
    isOpen = true
  }

  /// Drops the recording, the summary and every draft.
  func discard() {
    reset()
  }

  /// Synchronous. Cancels the model, the agent run and the folder panel, and drops the text.
  func stop() {
    isStopped = true
    reset()
  }

  /// Cancels without waiting. Safe because the callers are `stop()` and a new recording, which
  /// `VoiceCaptureModel` refuses while an agent runs.
  private func reset() {
    summaryGeneration += 1
    agentGeneration += 1
    folderGeneration += 1
    summaryTask?.cancel()
    summaryTask = nil
    agentTask?.cancel()
    agentTask = nil
    folderTask?.cancel()
    folderTask = nil
    isOpen = false
    transcript = ""
    summaryState = .idle
    summary = nil
    actionItems = []
    taskMessage = nil
    addedKeys = []
    agentSource = .transcript
    selectedRunnerID = nil
    agentDirectoryText = ""
    agentState = .idle
  }

  // MARK: Summary

  /// Summarizes with the on-device model. Does nothing while a summary is running. When the model
  /// cannot run, nothing else runs instead: the state says why and offers the plain summary.
  ///
  /// - Parameter useFoundationModels: The user's setting. When it is off, the model is not asked.
  func summarize(useFoundationModels: Bool, language: VoiceLanguage) {
    guard canStartSummary else { return }
    summaryGeneration += 1
    let current = summaryGeneration
    // The old summary does not describe the text any more once a new one is asked for, whatever
    // comes of the request. A stale one must not be what "Send: Summary" hands to an agent.
    summary = nil
    actionItems = []
    taskMessage = nil

    let text = VoiceTranscriptText.normalized(transcript)
    guard !text.isEmpty else {
      summaryState = .failed(.emptyTranscript)
      return
    }

    guard useFoundationModels else {
      summaryState = .unavailable(.disabledInSettings)
      return
    }
    if case .unavailable(let reason) = summarizer.availability() {
      summaryState = .unavailable(reason)
      return
    }
    summaryState = .summarizing
    summaryTask = context.run { [weak self, summarizer] in
      let outcome: Result<VoiceSummaryResult, VoiceSummaryError>
      do {
        outcome = .success(try await summarizer.summarize(text, language: language))
      } catch is CancellationError {
        return
      } catch let error as VoiceSummaryError {
        outcome = .failure(error)
      } catch {
        outcome = .failure(.failed)
      }
      guard !Task.isCancelled else { return }
      self?.finishSummary(outcome, generation: current)
    }
  }

  /// The plain, rule-based summary the user chose after the model was unavailable or failed.
  func useFallbackSummary() {
    guard !isStopped, context.isActive, isOpen else { return }
    switch summaryState {
    case .unavailable, .failed: break
    case .idle, .summarizing, .ready: return
    }
    summaryGeneration += 1
    do {
      apply(try fallback.summarizeSync(transcript))
    } catch {
      summaryState = .failed(error)
    }
  }

  /// Closes the "model unavailable" notice without summarizing at all.
  func dismissSummaryNotice() {
    switch summaryState {
    case .unavailable, .failed: summaryState = .idle
    case .idle, .summarizing, .ready: break
    }
  }

  func cancelSummary() {
    guard isSummarizing else { return }
    summaryGeneration += 1
    summaryTask?.cancel()
    summaryTask = nil
    summaryState = .idle
  }

  private var canStartSummary: Bool {
    guard !isStopped, context.isActive, isOpen else { return false }
    return !isSummarizing
  }

  private func finishSummary(
    _ outcome: Result<VoiceSummaryResult, VoiceSummaryError>, generation expected: Int
  ) {
    guard !isStopped, context.isActive, summaryGeneration == expected, isSummarizing else { return }
    summaryTask = nil
    switch outcome {
    case .success(let result):
      // A model's output is validated again here, whoever handed it over.
      do {
        apply(
          try VoiceSummaryValidator.validated(
            summary: result.summary, actionItems: result.actionItems, source: result.source))
      } catch {
        summaryState = .failed(error)
      }
    case .failure(.unavailable(let reason)):
      summaryState = .unavailable(reason)
    case .failure(let error):
      summaryState = .failed(error)
    }
  }

  private func apply(_ result: VoiceSummaryResult) {
    // A task that is already in the Tasks & Planner stays marked, so "Add All" after a second
    // summary does not add it again.
    summary = result
    actionItems = result.actionItems.map {
      VoiceActionItemDraft(
        id: UUID(), title: $0,
        status: addedKeys.contains(VoiceTextSanitizer.foldForMatching($0)) ? .added : .pending)
    }
    taskMessage = nil
    summaryState = .ready
  }

  // MARK: Action items

  func setActionItemTitle(_ id: UUID, to title: String) {
    guard let index = actionItems.firstIndex(where: { $0.id == id }) else { return }
    // An edited item is a new item, and an added one stays added.
    guard actionItems[index].status != .added else { return }
    actionItems[index].title = String(title.prefix(4 * VoiceIntent.maxTitleLength))
    actionItems[index].status = .pending
  }

  func removeActionItem(_ id: UUID) {
    actionItems.removeAll { $0.id == id }
  }

  /// Adds one item to the Tasks & Planner. The user pressed its button.
  func addActionItem(_ id: UUID) {
    guard !isStopped, context.isActive else { return }
    guard let index = actionItems.firstIndex(where: { $0.id == id }) else { return }
    guard actionItems[index].status != .added else { return }
    let result = send(index)
    switch result {
    case .performed: taskMessage = L10n.string("Added 1 task.")
    case .unavailable(let name): taskMessage = VoiceCaptureError.pluginUnavailable(name).userMessage
    case .failed(let message): taskMessage = message
    }
  }

  /// Adds every item that is not added yet, in order. The user pressed the button after reading
  /// the list. Stops at the first answer that says the Tasks & Planner is off.
  func addAllActionItems() {
    guard !isStopped, context.isActive else { return }
    var added = 0
    var problem: String?
    for index in actionItems.indices where actionItems[index].status != .added {
      switch send(index) {
      case .performed:
        added += 1
      case .unavailable(let name):
        problem = VoiceCaptureError.pluginUnavailable(name).userMessage
      case .failed:
        break
      }
      if problem != nil { break }
    }
    let failed = actionItems.filter {
      if case .failed = $0.status { return true }
      return false
    }.count
    if let problem {
      taskMessage = added > 0 ? L10n.format("Added %lld. %@", added, problem) : problem
    } else if failed > 0 {
      taskMessage = L10n.format("Added %lld, %lld could not be added.", added, failed)
    } else {
      taskMessage =
        added == 1 ? L10n.string("Added 1 task.") : L10n.format("Added %lld tasks.", added)
    }
  }

  private func send(_ index: Int) -> VoiceDispatchResult {
    guard let title = VoiceSummaryValidator.cleanActionItem(actionItems[index].title) else {
      let message = L10n.string("The title is empty.")
      actionItems[index].status = .failed(message)
      return .failed(message)
    }
    let result = dispatcher.addTask(title, nil)
    switch result {
    case .performed:
      actionItems[index].title = title
      actionItems[index].status = .added
      addedKeys.insert(VoiceTextSanitizer.foldForMatching(title))
    case .unavailable(let name):
      actionItems[index].status = .failed(VoiceCaptureError.pluginUnavailable(name).userMessage)
    case .failed(let message):
      actionItems[index].status = .failed(message)
    }
    return result
  }

  // MARK: Agents

  /// Opens the folder panel. The user pressed "Choose…".
  func chooseAgentDirectory() {
    guard !isStopped, context.isActive, isOpen, folderTask == nil else { return }
    // The panel does not block the notch, so the user can press other buttons while it is open.
    // Only a reset (discard, a new recording, stop) makes its answer obsolete.
    let generation = folderGeneration
    folderTask = context.run { [weak self, folderChooser] in
      let url = await folderChooser.chooseFolder()
      guard let self, self.folderGeneration == generation else { return }
      self.folderTask = nil
      guard !Task.isCancelled, !self.isStopped, let url else { return }
      var path = url.path(percentEncoded: false)
      while path.count > 1, path.hasSuffix("/") { path.removeLast() }
      self.agentDirectoryText = path
    }
  }

  /// Hands the transcript, or the summary, to the chosen agent as its task. The agent's own
  /// confirmation and approvals apply unchanged. The user pressed "Send".
  func sendToAgent() {
    guard !isStopped, context.isActive, isOpen, !isAgentRunning else { return }
    guard let runner = runners.first(where: { $0.id == selectedRunnerID }) else {
      agentState = .failed(L10n.string("Choose an agent."))
      return
    }
    guard let prompt = agentPromptPreview else {
      agentState = .failed(
        agentSource == .summary
          ? L10n.string("There is no summary yet. Press Summarize first.")
          : L10n.string("There is no text to send."))
      return
    }
    let directory: URL
    do {
      directory = try VoiceAgentDirectory.resolve(
        agentDirectoryText, home: homeDirectory, probe: probe)
    } catch {
      agentState = .failed(error.message)
      return
    }
    let request = VoiceAgentRequest(
      title: VoiceAgentPromptBuilder.runTitle,
      runnerID: runner.id, prompt: prompt, directory: directory)

    agentGeneration += 1
    let current = agentGeneration
    agentState = .running(runnerName: runner.name)
    agentTask = context.run { [weak self, agentHandoff] in
      var failure: VoiceAgentHandoffError?
      do throws(VoiceAgentHandoffError) {
        try await agentHandoff.run(request)
      } catch {
        failure = error
      }
      self?.finishAgent(failure, runnerName: runner.name, generation: current)
    }
  }

  /// Stops the run that this hand-off started.
  func cancelAgent() {
    guard case .running(let name) = agentState else { return }
    // The task stays until the agent has really ended, so a new run cannot overlap this one.
    agentTask?.cancel()
    agentState = .stopping(runnerName: name)
  }

  func dismissAgentMessage() {
    switch agentState {
    case .finished, .failed: agentState = .idle
    case .idle, .running, .stopping: break
    }
  }

  private func finishAgent(
    _ failure: VoiceAgentHandoffError?, runnerName: String, generation expected: Int
  ) {
    guard !isStopped, context.isActive, agentGeneration == expected, isAgentRunning else { return }
    agentTask = nil
    if case .stopping = agentState {
      agentState = .idle
      return
    }
    switch failure {
    case nil: agentState = .finished(runnerName: runnerName)
    case .cancelled?: agentState = .idle
    case let error?: agentState = .failed(error.userMessage)
    }
  }
}
