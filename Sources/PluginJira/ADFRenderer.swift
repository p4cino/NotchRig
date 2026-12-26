import DevHubCore
import Foundation

/// Converts Atlassian Document Format, which Jira uses for rich text, to Markdown.
///
/// Unknown nodes are replaced by their content, so new node types lose formatting but no text.
enum ADFRenderer {
  /// Deeper content is dropped. A node takes two levels of JSON, so parsed documents never get
  /// this deep.
  private static let maximumDepth = JSONValue.maximumDepth / 2

  /// Accepts a document, a plain string (older fields) or nothing.
  static func markdown(from value: JSONValue?) -> String {
    guard let value else { return "" }
    let text = value.stringValue ?? block(value, depth: 0)
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: Blocks

  private static func block(_ node: JSONValue, depth: Int) -> String {
    guard depth < maximumDepth else { return "" }
    let attributes = node["attrs"]
    switch node["type"]?.stringValue {
    case "paragraph":
      return inline(node, depth: depth)
    case "heading":
      let level = min(max(attributes?["level"]?.intValue ?? 1, 1), 6)
      return "\(String(repeating: "#", count: level)) \(inline(node, depth: depth))"
    case "bulletList", "decisionList":
      return list(node, depth: depth) { _, _ in "- " }
    case "orderedList":
      let start = attributes?["order"]?.intValue ?? 1
      return list(node, depth: depth) { index, _ in "\(start &+ index). " }
    case "taskList":
      return list(node, depth: depth) { _, item in
        item["attrs"]?["state"]?.stringValue == "DONE" ? "- [x] " : "- [ ] "
      }
    case "codeBlock":
      let language = attributes?["language"]?.stringValue ?? ""
      return "```\(language)\n\(inline(node, depth: depth))\n```"
    case "blockquote", "panel":
      return blocks(in: node, depth: depth)
        .components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
    case "rule":
      return "---"
    case "expand", "nestedExpand":
      let title = attributes?["title"]?.stringValue ?? ""
      let content = blocks(in: node, depth: depth)
      return title.isEmpty ? content : "**\(title)**\n\n\(content)"
    case "table":
      return table(node, depth: depth)
    case "media":
      let name = attributes?["alt"]?.stringValue ?? "file"
      return "[attachment: \(name)]"
    default:
      return isInline(node) ? inlineText(node, depth: depth) : blocks(in: node, depth: depth)
    }
  }

  private static func blocks(in node: JSONValue, depth: Int) -> String {
    let children = node["content"]?.arrayValue ?? []
    if let first = children.first, isInline(first) {
      return inline(node, depth: depth)
    }
    return children.map { block($0, depth: depth + 1) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n\n")
  }

  private static func list(
    _ node: JSONValue, depth: Int, marker: (Int, JSONValue) -> String
  ) -> String {
    var index = 0
    return (node["content"]?.arrayValue ?? []).map { item in
      // Nested task lists are siblings of the items they belong to.
      if item["type"]?.stringValue == node["type"]?.stringValue {
        return indented(block(item, depth: depth + 1), by: 2)
      }
      defer { index += 1 }
      let marker = marker(index, item)
      let children = item["content"]?.arrayValue ?? []
      let content =
        children.first.map(isInline) == true
        ? inline(item, depth: depth + 1)
        : children.map { block($0, depth: depth + 1) }.joined(separator: "\n")
      return marker + indented(content, by: marker.count).drop { $0 == " " }
    }.joined(separator: "\n")
  }

  private static func table(_ node: JSONValue, depth: Int) -> String {
    let rows = (node["content"]?.arrayValue ?? []).map { row in
      (row["content"]?.arrayValue ?? []).map { cell in
        blocks(in: cell, depth: depth + 2)
          .components(separatedBy: "\n").filter { !$0.isEmpty }.joined(separator: " ")
          .replacingOccurrences(of: "|", with: "\\|")
      }
    }
    guard let header = rows.first else { return "" }
    let separator = header.map { _ in "---" }
    return ([header, separator] + rows.dropFirst())
      .map { "| \($0.joined(separator: " | ")) |" }
      .joined(separator: "\n")
  }

  private static func indented(_ text: String, by width: Int) -> String {
    let padding = String(repeating: " ", count: width)
    return text.components(separatedBy: "\n")
      .map { $0.isEmpty ? $0 : padding + $0 }
      .joined(separator: "\n")
  }

  // MARK: Inline content

  private static let inlineTypes: Set<String> = [
    "text", "hardBreak", "mention", "emoji", "inlineCard", "date", "status", "mediaInline",
    "placeholder",
  ]

  private static func isInline(_ node: JSONValue) -> Bool {
    inlineTypes.contains(node["type"]?.stringValue ?? "")
  }

  private static func inline(_ node: JSONValue, depth: Int) -> String {
    (node["content"]?.arrayValue ?? []).map { inlineText($0, depth: depth + 1) }.joined()
  }

  private static func inlineText(_ node: JSONValue, depth: Int) -> String {
    guard depth < maximumDepth else { return "" }
    let attributes = node["attrs"]
    switch node["type"]?.stringValue {
    case "text":
      return marked(node["text"]?.stringValue ?? "", with: node["marks"]?.arrayValue ?? [])
    case "hardBreak":
      return "\n"
    case "mention", "status":
      return attributes?["text"]?.stringValue ?? ""
    case "emoji":
      return attributes?["text"]?.stringValue ?? attributes?["shortName"]?.stringValue ?? ""
    case "inlineCard":
      return attributes?["url"]?.stringValue ?? ""
    case "date":
      return date(attributes?["timestamp"])
    case "mediaInline":
      return "[attachment]"
    default:
      return inline(node, depth: depth)
    }
  }

  private static func marked(_ text: String, with marks: [JSONValue]) -> String {
    marks.reduce(text) { text, mark in
      switch mark["type"]?.stringValue {
      case "code": return "`\(text)`"
      case "strong": return "**\(text)**"
      case "em": return "*\(text)*"
      case "strike": return "~~\(text)~~"
      case "link":
        guard let target = mark["attrs"]?["href"]?.stringValue, target != text else { return text }
        return "[\(text)](\(target))"
      default: return text
      }
    }
  }

  /// Milliseconds since 1970, sent as a string.
  private static func date(_ timestamp: JSONValue?) -> String {
    guard
      let timestamp,
      let milliseconds = timestamp.stringValue.flatMap(Double.init)
        ?? timestamp.doubleValue,
      milliseconds.isFinite, (-8.64e15...8.64e15).contains(milliseconds)
    else { return "" }
    return Date(timeIntervalSince1970: milliseconds / 1000).formatted(.iso8601.year().month().day())
  }
}
