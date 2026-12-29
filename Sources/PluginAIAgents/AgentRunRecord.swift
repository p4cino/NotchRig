import DevHubCore
import Foundation
import NotchPluginSDK

/// What the UI shows about one run.
struct AgentRunRecord: Identifiable, Hashable, Sendable {
  enum Status: Hashable, Sendable {
    case running
    case succeeded
    case failed(String)
    case cancelled
  }

  struct LogEntry: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
      case message
      case tool
      case diagnostic
    }

    let id: Int
    let kind: Kind
    let text: String
  }

  static let maximumLogEntries = 300

  let id: UUID
  let title: String
  let runnerName: String
  var status = Status.running
  /// Open requests, oldest first.
  var approvals: [ApprovalRequest] = []
  private(set) var log: [LogEntry] = []
  private(set) var usage: TokenUsage?
  /// The tool in use, for the compact notch.
  private(set) var currentStep = L10n.string("Starting")
  private var nextEntryID = 0

  init(id: UUID = UUID(), title: String, runnerName: String) {
    self.id = id
    self.title = title
    self.runnerName = runnerName
  }

  var isRunning: Bool { status == .running }

  mutating func apply(_ event: AgentEvent) {
    switch event {
    case .started:
      currentStep = L10n.string("Working")
    case .message(let text):
      currentStep = L10n.string("Working")
      append(.message, text.sanitizedForDisplay.truncated(to: 4000))
    case .toolUse(let name, let summary):
      currentStep = name.logExcerpt
      append(.tool, summary.isEmpty ? name.logExcerpt : "\(name.logExcerpt): \(summary)")
    case .approvalRequested(let request):
      append(.tool, L10n.format("Asks to use %@", request.toolName.logExcerpt))
    case .approvalWithdrawn(let id):
      approvals.removeAll { $0.id == id }
    case .usage(let usage):
      self.usage = usage
    case .diagnostic(let text):
      append(.diagnostic, text)
    case .finished:
      currentStep = L10n.string("Finishing")
    }
  }

  private mutating func append(_ kind: LogEntry.Kind, _ text: String) {
    log.append(LogEntry(id: nextEntryID, kind: kind, text: text))
    nextEntryID += 1
    if log.count > Self.maximumLogEntries {
      log.removeFirst(log.count - Self.maximumLogEntries)
    }
  }

  // MARK: Live Activity

  var activityKey: String { "run.\(id)" }

  /// Waiting for an approval is critical: the agent is blocked until the user answers.
  var liveActivity: LiveActivity {
    let needsApproval = !approvals.isEmpty
    return LiveActivity(
      key: activityKey,
      title: "\(title), \(runnerName)",
      systemImage: needsApproval ? "hand.raised" : "sparkles",
      content: .text(needsApproval ? L10n.string("Approve?") : currentStep),
      priority: needsApproval ? .critical : .standard,
      relevantContexts: [.development]
    )
  }
}
