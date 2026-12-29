import Foundation
import NotchTestSupport
import Testing

@testable import NotchPluginSDK
@testable import PluginVoiceCapture

@MainActor
final class VoiceSummaryHarness {
  let host = VoiceCaptureFakeHost()
  let context: PluginContext
  let summarizer = VoiceSummaryFakeSummarizer()
  let handoff = VoiceAgentFakeHandoff()
  let chooser = VoiceAgentFakeFolderChooser()
  let recorder = VoiceCaptureDispatchRecorder()
  let workspace: VoiceTranscriptWorkspace
  private(set) var probedPaths: [String] = []

  init(dispatcher: VoicePluginDispatcher? = nil) {
    context = PluginContext(
      manifest: VoiceCapturePlugin.manifest, host: host, store: VoiceCaptureMemoryStore())
    workspace = VoiceTranscriptWorkspace(
      context: context,
      summarizer: summarizer,
      dispatcher: dispatcher ?? recorder.dispatcher,
      agentHandoff: handoff,
      folderChooser: chooser,
      homeDirectory: "/Users/me",
      probe: { $0 == "/Users/me/project" ? .directory : .missing }
    )
  }

  func summarize(useFoundationModels: Bool = true, language: VoiceLanguage = .english) {
    workspace.summarize(useFoundationModels: useFoundationModels, language: language)
  }
}

@MainActor
func voiceSummaryWait(_ predicate: @MainActor () -> Bool) async {
  for _ in 0..<200 {
    if predicate() { return }
    await Task.yield()
  }
}

@MainActor
struct VoiceTranscriptWorkspaceTests {
  // MARK: Summary

  @Test func nothingRunsBeforeTheUserPressesSummarize() async {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "We met. I need to call Anna.")
    await voiceSummaryWait { false }
    #expect(h.summarizer.state.withLock { $0.calls == 0 && $0.availabilityChecks == 0 })
    #expect(h.workspace.summaryState == .idle)
    #expect(h.workspace.summary == nil)
    #expect(h.context.runningTaskCount == 0)
    #expect(h.recorder.tasks.isEmpty)
    #expect(h.handoff.requests.isEmpty)
  }

  @Test func summarizeFillsSummaryAndEditableItems() async throws {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "  We met.\n\nI need to call Anna. ")
    h.summarize(language: .polish)
    #expect(h.workspace.summaryState == .summarizing)
    await voiceSummaryWait { h.workspace.summaryState == .ready }
    #expect(h.workspace.summary?.summary == "A short summary.")
    #expect(h.workspace.actionItems.map(\.title) == ["Call Anna", "Send the report"])
    #expect(h.summarizer.state.withLock { $0.lastTranscript } == "We met.\nI need to call Anna.")
    #expect(h.summarizer.state.withLock { $0.lastLanguage } == .polish)
    #expect(h.recorder.tasks.isEmpty)
  }

  @Test func modelOutputIsValidatedAgain() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock {
      $0.result = .success(
        VoiceSummaryResult(
          summary: "ok\u{0}\u{202E}",
          actionItems: ["- A", "a", String(repeating: "x ", count: 300)],
          source: .foundationModels))
    }
    h.workspace.open(transcript: "text")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .ready }
    #expect(h.workspace.summary?.summary == "ok")
    #expect(h.workspace.actionItems.count == 2)
    #expect(
      h.workspace.actionItems.allSatisfy {
        $0.title.count <= VoiceSummaryLimits.maxActionItemCharacters
      })
  }

  @Test func unavailableModelShowsReasonAndNeverCallsIt() {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.availability = .unavailable(.appleIntelligenceDisabled) }
    h.workspace.open(transcript: "text")
    h.summarize()
    #expect(h.workspace.summaryState == .unavailable(.appleIntelligenceDisabled))
    #expect(h.summarizer.state.withLock { $0.calls } == 0)
    #expect(h.workspace.summary == nil)
    #expect(h.context.runningTaskCount == 0)
  }

  @Test func settingOffSkipsTheModelAndOffersFallbackOrNothing() {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "We met. Remember to call Anna.")
    h.summarize(useFoundationModels: false)
    #expect(h.workspace.summaryState == .unavailable(.disabledInSettings))
    #expect(h.summarizer.state.withLock { $0.availabilityChecks + $0.calls } == 0)

    h.workspace.dismissSummaryNotice()
    #expect(h.workspace.summaryState == .idle)
    #expect(h.workspace.summary == nil)

    h.summarize(useFoundationModels: false)
    h.workspace.useFallbackSummary()
    #expect(h.workspace.summaryState == .ready)
    #expect(h.workspace.summary?.source == .ruleBased)
    #expect(h.workspace.actionItems.map(\.title) == ["Call Anna"])
  }

  @Test func fallbackIsOnlyOfferedAfterAnUnavailableOrFailedModel() {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "We met.")
    h.workspace.useFallbackSummary()
    #expect(h.workspace.summaryState == .idle)
    #expect(h.workspace.summary == nil)
  }

  @Test func modelFailureOffersFallback() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.result = .failure(VoiceSummaryError.refused) }
    h.workspace.open(transcript: "We met. Don't forget to pay.")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .failed(.refused) }
    #expect(h.workspace.summaryState == .failed(.refused))
    h.workspace.useFallbackSummary()
    #expect(h.workspace.summary?.source == .ruleBased)
    #expect(h.workspace.actionItems.map(\.title) == ["Pay"])
  }

  @Test func aModelThatIsNotReadyReportsUnavailableNotAFailure() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock {
      $0.result = .failure(VoiceSummaryError.unavailable(.modelNotReady))
    }
    h.workspace.open(transcript: "text")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState != .summarizing }
    #expect(h.workspace.summaryState == .unavailable(.modelNotReady))
  }

  @Test func anyOtherErrorBecomesAGenericFailureWithoutItsText() async {
    struct Boom: Error, CustomStringConvertible {
      var description: String { "secret transcript words" }
    }
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.result = .failure(Boom()) }
    h.workspace.open(transcript: "text")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState != .summarizing }
    #expect(h.workspace.summaryState == .failed(.failed))
    #expect(!VoiceSummaryError.failed.userMessage.contains("secret"))
  }

  @Test func emptyTextIsRefusedWithoutAskingTheModel() {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "text")
    h.workspace.transcript = "  \n "
    #expect(!h.workspace.hasText)
    h.summarize()
    #expect(h.workspace.summaryState == .failed(.emptyTranscript))
    #expect(h.summarizer.state.withLock { $0.calls } == 0)
  }

  @Test func cancelAndDiscardDropAStaleResult() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.hold = true }
    h.workspace.open(transcript: "text")
    h.summarize()
    await voiceSummaryWait { h.summarizer.state.withLock { $0.pending != nil } }
    h.workspace.cancelSummary()
    #expect(h.workspace.summaryState == .idle)
    h.summarizer.release()
    await voiceSummaryWait { false }
    #expect(h.workspace.summaryState == .idle)
    #expect(h.workspace.summary == nil)

    h.summarize()
    await voiceSummaryWait { h.summarizer.state.withLock { $0.pending != nil } }
    h.workspace.discard()
    h.summarizer.release()
    await voiceSummaryWait { false }
    #expect(!h.workspace.isOpen)
    #expect(h.workspace.summary == nil)
    #expect(h.workspace.transcript.isEmpty)
  }

  @Test func secondSummarizeWhileRunningIsIgnored() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.hold = true }
    h.workspace.open(transcript: "text")
    h.summarize()
    h.summarize()
    await voiceSummaryWait { h.summarizer.state.withLock { $0.pending != nil } }
    #expect(h.summarizer.state.withLock { $0.calls } == 1)
    h.summarizer.release()
    await voiceSummaryWait { h.workspace.summaryState == .ready }
  }

  @Test func stopCancelsEverythingAndDropsTheText() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock { $0.hold = true }
    h.workspace.open(transcript: "secret words")
    h.summarize()
    await voiceSummaryWait { h.summarizer.state.withLock { $0.pending != nil } }
    h.workspace.stop()
    h.summarizer.release()
    await voiceSummaryWait { false }
    #expect(!h.workspace.isOpen)
    #expect(h.workspace.transcript.isEmpty)
    #expect(h.workspace.summary == nil)
    #expect(h.workspace.actionItems.isEmpty)
    #expect(h.context.runningTaskCount == 0)
    // Nothing can open or run again after stop.
    h.workspace.open(transcript: "more")
    #expect(!h.workspace.isOpen)
    h.summarize()
    #expect(h.summarizer.state.withLock { $0.calls } == 1)
  }

  @Test func transcriptEditsAreCappedAndOpenReplacesAnEarlierRecording() {
    let h = VoiceSummaryHarness()
    h.workspace.open(transcript: "first")
    h.workspace.transcript = String(repeating: "a", count: 9000)
    #expect(h.workspace.transcript.count == VoiceSummaryLimits.maxTranscriptCharacters)
    h.workspace.open(transcript: "second")
    #expect(h.workspace.transcript == "second")
    #expect(h.workspace.summary == nil)
  }

  // MARK: Action items

  private func summarized(_ h: VoiceSummaryHarness) async {
    h.workspace.open(transcript: "text")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .ready }
  }

  @Test func itemsGoToTasksOneByOneWithEditedTitles() async throws {
    let h = VoiceSummaryHarness()
    await summarized(h)
    let first = try #require(h.workspace.actionItems.first)
    h.workspace.setActionItemTitle(first.id, to: "  - Call Anna about the launch.  ")
    h.workspace.addActionItem(first.id)
    #expect(h.recorder.tasks.map(\.title) == ["Call Anna about the launch"])
    #expect(h.recorder.tasks.first?.scheduledOn == nil)
    #expect(h.workspace.actionItems[0].status == .added)
    #expect(h.workspace.pendingActionItemCount == 1)

    // An added item is neither added again nor editable.
    h.workspace.addActionItem(first.id)
    h.workspace.setActionItemTitle(first.id, to: "Changed")
    #expect(h.recorder.tasks.count == 1)
    #expect(h.workspace.actionItems[0].title == "Call Anna about the launch")
  }

  @Test func addAllAddsOnlyPendingItemsInOrder() async throws {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.workspace.addActionItem(h.workspace.actionItems[1].id)
    h.workspace.addAllActionItems()
    #expect(h.recorder.tasks.map(\.title) == ["Send the report", "Call Anna"])
    #expect(h.workspace.taskMessage == "Added 1 task.")
    #expect(h.workspace.pendingActionItemCount == 0)
    h.workspace.addAllActionItems()
    #expect(h.recorder.tasks.count == 2)
  }

  @Test func summarizingAgainDoesNotOfferAlreadyAddedTasksAgain() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.workspace.addActionItem(h.workspace.actionItems[0].id)
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .ready }
    #expect(h.workspace.actionItems.map(\.status) == [.added, .pending])
    h.workspace.addAllActionItems()
    #expect(h.recorder.tasks.map(\.title) == ["Call Anna", "Send the report"])
  }

  @Test func addAllKeepsTheCountWhenTheTasksPluginTurnsOffHalfway() async {
    let calls = Box<Int>()
    var dispatcher = VoicePluginDispatcher.unavailable
    dispatcher.addTask = { _, _ in
      let call = (calls.value ?? 0) + 1
      calls.set(call)
      return call == 1 ? .performed : .unavailable(pluginName: "Tasks & Planner")
    }
    let h = VoiceSummaryHarness(dispatcher: dispatcher)
    await summarized(h)
    h.workspace.addAllActionItems()
    #expect(h.workspace.taskMessage == "Added 1. Tasks & Planner plugin is disabled.")
    #expect(h.workspace.actionItems.map(\.status).first == .added)
    #expect(calls.value == 2)
  }

  @Test func removedAndEmptyItemsAreNotAdded() async throws {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.workspace.removeActionItem(h.workspace.actionItems[0].id)
    let rest = try #require(h.workspace.actionItems.first)
    h.workspace.setActionItemTitle(rest.id, to: "  - ")
    h.workspace.addAllActionItems()
    #expect(h.recorder.tasks.isEmpty)
    #expect(h.workspace.actionItems[0].status == .failed("The title is empty."))
  }

  @Test func disabledTasksPluginStopsAddAllAndKeepsItems() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.recorder.nextResult = .unavailable(pluginName: "Tasks & Planner")
    h.workspace.addAllActionItems()
    #expect(h.workspace.taskMessage == "Tasks & Planner plugin is disabled.")
    #expect(h.recorder.tasks.isEmpty)
    // The second item was not even tried.
    #expect(h.workspace.actionItems[1].status == .pending)
    h.recorder.nextResult = .performed
    h.workspace.addAllActionItems()
    #expect(h.recorder.tasks.count == 2)
  }

  @Test func failedItemCanBeRetried() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.recorder.nextResult = .failed("Limit reached.")
    h.workspace.addActionItem(h.workspace.actionItems[0].id)
    #expect(h.workspace.actionItems[0].status == .failed("Limit reached."))
    #expect(h.workspace.taskMessage == "Limit reached.")
    h.recorder.nextResult = .performed
    h.workspace.addActionItem(h.workspace.actionItems[0].id)
    #expect(h.workspace.actionItems[0].status == .added)
  }

  // MARK: Agent hand-off

  private func ready(
    _ h: VoiceSummaryHarness, runner: String? = "claude", directory: String = "/Users/me/project"
  ) {
    h.workspace.open(transcript: "Please add dark mode. $(touch /tmp/x)")
    h.workspace.selectedRunnerID = runner
    h.workspace.agentDirectoryText = directory
  }

  @Test func transcriptGoesToTheChosenAgentAsPromptOnly() async throws {
    let h = VoiceSummaryHarness()
    ready(h)
    h.workspace.sendToAgent()
    #expect(h.workspace.agentState == .running(runnerName: "Claude Code"))
    await voiceSummaryWait { h.workspace.agentState == .finished(runnerName: "Claude Code") }
    let request = try #require(h.handoff.requests.first)
    #expect(h.handoff.requests.count == 1)
    #expect(request.runnerID == "claude")
    #expect(request.directory.path(percentEncoded: false) == "/Users/me/project")
    #expect(request.prompt.hasPrefix(VoiceAgentPromptBuilder.transcriptHeader))
    #expect(request.prompt.hasSuffix("Please add dark mode. $(touch /tmp/x)"))
    #expect(request.title == "Voice note")
    #expect(!request.title.contains("dark mode"))
  }

  @Test func editedTranscriptIsWhatIsSent() async throws {
    let h = VoiceSummaryHarness()
    ready(h)
    h.workspace.transcript = "Edited task text"
    #expect(h.workspace.agentPromptPreview?.hasSuffix("Edited task text") == true)
    h.workspace.sendToAgent()
    await voiceSummaryWait { !h.handoff.requests.isEmpty }
    #expect(h.handoff.requests.first?.prompt.hasSuffix("Edited task text") == true)
  }

  @Test func summaryGoesAsSummaryWithEditedItems() async throws {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.workspace.selectedRunnerID = "custom-1"
    h.workspace.agentDirectoryText = "~/project"
    h.workspace.agentSource = .summary
    h.workspace.setActionItemTitle(h.workspace.actionItems[0].id, to: "Phone Anna")
    h.workspace.sendToAgent()
    await voiceSummaryWait { !h.handoff.requests.isEmpty }
    let prompt = try #require(h.handoff.requests.first?.prompt)
    #expect(prompt.hasPrefix(VoiceAgentPromptBuilder.summaryHeader))
    #expect(prompt.hasSuffix("A short summary.\n\nAction items:\n- Phone Anna\n- Send the report"))
    #expect(h.handoff.requests.first?.runnerID == "custom-1")
  }

  @Test func summaryHandOffNeedsASummary() {
    let h = VoiceSummaryHarness()
    ready(h)
    h.workspace.agentSource = .summary
    h.workspace.sendToAgent()
    #expect(h.handoff.requests.isEmpty)
    guard case .failed(let message) = h.workspace.agentState else {
      Issue.record("Expected a failure")
      return
    }
    #expect(message.contains("Summarize"))
  }

  @Test func handOffRefusesWithoutRunnerOrValidFolder() {
    let h = VoiceSummaryHarness()
    ready(h, runner: nil)
    h.workspace.sendToAgent()
    #expect(h.workspace.agentState == .failed("Choose an agent."))

    h.workspace.selectedRunnerID = "gone"
    h.workspace.sendToAgent()
    #expect(h.workspace.agentState == .failed("Choose an agent."))

    h.workspace.selectedRunnerID = "claude"
    for path in ["", "relative", "/Users/me/../etc", "/", "/Users/me/missing"] {
      h.workspace.agentDirectoryText = path
      h.workspace.sendToAgent()
      guard case .failed = h.workspace.agentState else {
        Issue.record("Expected a failure for \(path)")
        continue
      }
    }
    #expect(h.handoff.requests.isEmpty)
  }

  @Test func agentsOffMeansNoRunnersAndAFailureMessage() async {
    let h = VoiceSummaryHarness()
    h.handoff.runners = []
    #expect(h.workspace.runners.isEmpty)
    ready(h, runner: "claude")
    h.workspace.sendToAgent()
    #expect(h.workspace.agentState == .failed("Choose an agent."))

    // The plugin can also switch off between choosing and sending.
    let g = VoiceSummaryHarness()
    ready(g)
    g.handoff.failure = .unavailable(pluginName: "AI Agents")
    g.workspace.sendToAgent()
    await voiceSummaryWait { g.workspace.agentState != .running(runnerName: "Claude Code") }
    guard case .failed(let message) = g.workspace.agentState else {
      Issue.record("Expected a failure")
      return
    }
    #expect(message.contains("AI Agents"))
  }

  @Test func agentFailureAndRefusalAreShown() async {
    let h = VoiceSummaryHarness()
    ready(h)
    h.handoff.failure = .failed("The first run of this agent was not approved.")
    h.workspace.sendToAgent()
    await voiceSummaryWait { h.workspace.agentState != .running(runnerName: "Claude Code") }
    #expect(h.workspace.agentState == .failed("The first run of this agent was not approved."))
    h.workspace.dismissAgentMessage()
    #expect(h.workspace.agentState == .idle)
  }

  @Test func stopButtonCancelsTheRunningAgent() async {
    let h = VoiceSummaryHarness()
    h.handoff.holds = true
    ready(h)
    h.workspace.sendToAgent()
    await voiceSummaryWait { !h.handoff.requests.isEmpty }
    #expect(h.workspace.isAgentRunning)
    // A second press while it runs sends nothing.
    h.workspace.sendToAgent()
    #expect(h.handoff.requests.count == 1)
    h.workspace.cancelAgent()
    #expect(h.workspace.agentState == .stopping(runnerName: "Claude Code"))
    // A new run waits until the old one has really ended.
    #expect(h.workspace.isAgentRunning)
    h.workspace.sendToAgent()
    #expect(h.handoff.requests.count == 1)
    await voiceSummaryWait { h.workspace.agentState == .idle }
    #expect(h.handoff.cancelledRuns == 1)
    #expect(h.workspace.agentState == .idle)
    #expect(!h.workspace.isAgentRunning)
  }

  @Test func anEmptiedTranscriptAlsoLeavesNoStaleSummaryToSend() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.workspace.transcript = "  \n "
    h.summarize()
    #expect(h.workspace.summaryState == .failed(.emptyTranscript))
    h.workspace.dismissSummaryNotice()
    #expect(h.workspace.summary == nil)
    h.workspace.agentSource = .summary
    #expect(h.workspace.agentPromptPreview == nil)
  }

  @Test func addedTasksStayMarkedWhenThePlainSummaryFollowsAnUnavailableModel() async {
    let h = VoiceSummaryHarness()
    h.summarizer.state.withLock {
      $0.result = .success(
        VoiceSummaryResult(
          summary: "We met.", actionItems: ["Call Anna"], source: .foundationModels))
    }
    h.workspace.open(transcript: "We met. Remember to call Anna. Don't forget to pay.")
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .ready }
    h.workspace.addActionItem(h.workspace.actionItems[0].id)
    h.summarizer.state.withLock { $0.availability = .unavailable(.modelNotReady) }
    h.summarize()
    h.workspace.useFallbackSummary()
    #expect(h.workspace.actionItems.map(\.title) == ["Call Anna", "Pay"])
    #expect(h.workspace.actionItems.map(\.status) == [.added, .pending])
  }

  @Test func anUnavailableModelAlsoLeavesNoStaleSummaryToSend() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    h.summarizer.state.withLock { $0.availability = .unavailable(.modelNotReady) }
    h.summarize()
    #expect(h.workspace.summaryState == .unavailable(.modelNotReady))
    h.workspace.dismissSummaryNotice()
    #expect(h.workspace.summary == nil)
    #expect(h.workspace.actionItems.isEmpty)
    h.workspace.agentSource = .summary
    #expect(h.workspace.agentPromptPreview == nil)

    h.summarize(useFoundationModels: false)
    #expect(h.workspace.summary == nil)
  }

  @Test func aFailedSecondSummaryLeavesNoStaleSummaryToSend() async {
    let h = VoiceSummaryHarness()
    await summarized(h)
    #expect(h.workspace.summary != nil)
    h.summarizer.state.withLock { $0.result = .failure(VoiceSummaryError.refused) }
    h.summarize()
    await voiceSummaryWait { h.workspace.summaryState == .failed(.refused) }
    #expect(h.workspace.summary == nil)
    #expect(h.workspace.actionItems.isEmpty)
    #expect(h.workspace.agentPromptPreview != nil)
    h.workspace.agentSource = .summary
    #expect(h.workspace.agentPromptPreview == nil)
    h.workspace.selectedRunnerID = "claude"
    h.workspace.agentDirectoryText = "/Users/me/project"
    h.workspace.sendToAgent()
    #expect(h.handoff.requests.isEmpty)
  }

  @Test func stopCancelsTheRunningAgentAndLateAnswersAreDropped() async {
    let h = VoiceSummaryHarness()
    h.handoff.holds = true
    ready(h)
    h.workspace.sendToAgent()
    await voiceSummaryWait { !h.handoff.requests.isEmpty }
    h.workspace.stop()
    await voiceSummaryWait { h.handoff.cancelledRuns == 1 }
    #expect(h.handoff.cancelledRuns == 1)
    #expect(h.workspace.agentState == .idle)
    #expect(h.context.runningTaskCount == 0)
  }

  @Test func folderChoiceFillsTheFieldOnlyWhenChosen() async {
    let h = VoiceSummaryHarness()
    ready(h, directory: "")
    h.chooser.result = URL(fileURLWithPath: "/Users/me/project", isDirectory: true)
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.workspace.agentDirectoryText == "/Users/me/project" }
    #expect(h.workspace.agentDirectoryText == "/Users/me/project")

    h.chooser.result = nil
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { false }
    #expect(h.workspace.agentDirectoryText == "/Users/me/project")
    #expect(h.chooser.calls == 2)
  }

  @Test func sendingOrStoppingAnAgentWhileThePanelIsOpenDoesNotBreakTheFolderButton() async {
    let h = VoiceSummaryHarness()
    h.chooser.holds = true
    ready(h, directory: "")
    h.chooser.result = URL(fileURLWithPath: "/Users/me/project")
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.chooser.isPanelOpen }
    // The user presses Send while the panel is open: it fails (no folder yet) and bumps nothing
    // that matters to the panel.
    h.workspace.sendToAgent()
    guard case .failed = h.workspace.agentState else {
      Issue.record("Expected a failure")
      return
    }
    h.workspace.cancelAgent()
    h.chooser.closePanel()
    await voiceSummaryWait { h.workspace.agentDirectoryText == "/Users/me/project" }
    #expect(h.workspace.agentDirectoryText == "/Users/me/project")

    // The button works again.
    h.chooser.holds = false
    h.workspace.agentDirectoryText = ""
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.workspace.agentDirectoryText == "/Users/me/project" }
    #expect(h.chooser.calls == 2)
  }

  @Test func aFolderChosenAfterDiscardOrStopIsDropped() async {
    let h = VoiceSummaryHarness()
    h.chooser.holds = true
    ready(h, directory: "")
    h.chooser.result = URL(fileURLWithPath: "/Users/me/project")
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.chooser.isPanelOpen }
    h.workspace.discard()
    h.chooser.closePanel()
    await voiceSummaryWait { false }
    #expect(h.workspace.agentDirectoryText.isEmpty)

    // A new recording can use the button, even though the old panel's task ended late.
    ready(h, directory: "")
    h.chooser.holds = false
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.workspace.agentDirectoryText == "/Users/me/project" }
    #expect(h.workspace.agentDirectoryText == "/Users/me/project")

    h.chooser.holds = true
    h.workspace.agentDirectoryText = ""
    h.workspace.chooseAgentDirectory()
    await voiceSummaryWait { h.chooser.isPanelOpen }
    h.workspace.stop()
    h.chooser.closePanel()
    await voiceSummaryWait { false }
    #expect(h.workspace.agentDirectoryText.isEmpty)
  }
}
