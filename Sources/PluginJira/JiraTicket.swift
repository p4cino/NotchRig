import DevHubCore
import Foundation

/// A search result, as listed in the notch.
struct JiraTicket: Identifiable, Hashable, Sendable {
  let key: IssueKey
  let summary: String
  let status: String
  let type: String

  var id: IssueKey { key }

  init(key: IssueKey, summary: String, status: String = "", type: String = "") {
    self.key = key
    self.summary = summary
    self.status = status
    self.type = type
  }

  /// Returns `nil` for an entry without a usable key, so that one odd ticket cannot hide the rest.
  init?(_ issue: JSONValue) {
    guard let key = issue["key"]?.stringValue.flatMap(IssueKey.init) else { return nil }
    let fields = issue["fields"]
    self.init(
      key: key,
      summary: fields?["summary"]?.stringValue?.sanitizedForDisplay ?? "",
      status: fields?["status"]?["name"]?.stringValue?.sanitizedForDisplay ?? "",
      type: fields?["issuetype"]?["name"]?.stringValue?.sanitizedForDisplay ?? ""
    )
  }
}

enum JiraIssueParser {
  static func workItem(
    for key: IssueKey, issue: JSONValue, comments: JSONValue
  ) throws -> WorkItem {
    guard let fields = issue["fields"], let summary = fields["summary"]?.stringValue else {
      throw JiraError.unreadableResponse
    }
    let details = ADFRenderer.markdown(from: fields["description"])
    let latestComments = comments["comments"]?.arrayValue ?? []
    return WorkItem(
      key: key,
      summary: summary,
      details: details,
      acceptanceCriteria: criteriaField(in: fields, names: issue["names"])
        ?? criteriaSection(of: details),
      comments: latestComments.reversed().compactMap { comment in
        let text = ADFRenderer.markdown(from: comment["body"])
        let author = comment["author"]?["displayName"]?.stringValue ?? "Unknown"
        return text.isEmpty ? nil : WorkItem.Comment(author: author, text: text)
      }
    )
  }

  /// The custom field that the site calls “Acceptance Criteria”.
  private static func criteriaField(in fields: JSONValue, names: JSONValue?) -> String? {
    let candidates = (names?.objectValue ?? [:])
      .filter { isCriteriaTitle($0.value.stringValue ?? "") }
      .keys.sorted()
    return candidates.lazy
      .map { ADFRenderer.markdown(from: fields[$0]) }
      .first { !$0.isEmpty }
  }

  /// The part of the description below an “Acceptance Criteria” heading, up to the next heading
  /// of the same or a higher level.
  static func criteriaSection(of markdown: String) -> String? {
    var level: Int?
    var section: [String] = []
    for line in markdown.components(separatedBy: "\n") {
      let depth = headingLevel(of: line)
      if let current = level {
        if let depth, depth <= current { break }
        section.append(line)
      } else if isCriteriaTitle(line) {
        // A bold line used as a heading ends at any real heading.
        level = depth ?? 6
      }
    }
    let text = section.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  private static func headingLevel(of line: String) -> Int? {
    let level = line.prefix { $0 == "#" }.count
    return (1...6).contains(level) && line.dropFirst(level).first == " " ? level : nil
  }

  private static func isCriteriaTitle(_ text: String) -> Bool {
    let title = text.lowercased().trimmingCharacters(in: .letters.inverted)
    return ["acceptance criteria", "acceptance criterion", "kryteria akceptacji"].contains(title)
  }
}
