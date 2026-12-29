import DevHubCore
import Testing

@testable import PluginJira

struct ADFRendererTests {
  private func render(_ content: String) throws -> String {
    let document = #"{"type":"doc","version":1,"content":[\#(content)]}"#
    let json: JSONValue = try #require(JSONValue(parsing: document))
    return ADFRenderer.markdown(from: json)
  }

  @Test func rendersHeadingsMarksAndLinks() throws {
    let markdown = try render(
      """
      {"type":"heading","attrs":{"level":2},"content":[{"type":"text","text":"Goal"}]},
      {"type":"paragraph","content":[
        {"type":"text","text":"Use "},
        {"type":"text","text":"bold","marks":[{"type":"strong"}]},
        {"type":"hardBreak"},
        {"type":"text","text":"docs","marks":[{"type":"link","attrs":{"href":"https://a.b"}}]},
        {"type":"mention","attrs":{"text":"@Ola"}}]}
      """)
    #expect(markdown == "## Goal\n\nUse **bold**\n[docs](https://a.b)@Ola")
  }

  @Test func rendersNestedAndNumberedLists() throws {
    let item = { (text: String, more: String) in
      """
      {"type":"listItem","content":[{"type":"paragraph","content":[
        {"type":"text","text":"\(text)"}]}\(more)]}
      """
    }
    let nested = #",{"type":"bulletList","content":[\#(item("Inner", ""))]}"#
    let markdown = try render(
      """
      {"type":"orderedList","attrs":{"order":3},"content":[\(item("A", nested)),\(item("B", ""))]}
      """)
    #expect(markdown == "3. A\n   - Inner\n4. B")
  }

  @Test func rendersTasksCodeQuotesAndTables() throws {
    let cell = { (text: String) in
      """
      {"type":"tableCell","content":[{"type":"paragraph","content":[
        {"type":"text","text":"\(text)"}]}]}
      """
    }
    let markdown = try render(
      """
      {"type":"taskList","content":[
        {"type":"taskItem","attrs":{"state":"DONE"},"content":[{"type":"text","text":"a"}]},
        {"type":"taskItem","attrs":{"state":"TODO"},"content":[{"type":"text","text":"b"}]}]},
      {"type":"codeBlock","attrs":{"language":"swift"},"content":[{"type":"text","text":"let x"}]},
      {"type":"panel","content":[{"type":"paragraph","content":[{"type":"text","text":"n"}]}]},
      {"type":"table","content":[
        {"type":"tableRow","content":[\(cell("H|1")),\(cell("H2"))]},
        {"type":"tableRow","content":[\(cell("1")),\(cell("2"))]}]}
      """)
    #expect(
      markdown == """
        - [x] a
        - [ ] b

        ```swift
        let x
        ```

        > n

        | H\\|1 | H2 |
        | --- | --- |
        | 1 | 2 |
        """)
  }

  @Test func keepsTextOfUnknownNodes() throws {
    let markdown = try render(
      """
      {"type":"futureBlock","content":[{"type":"paragraph","content":[
        {"type":"futureInline","content":[{"type":"text","text":"kept"}]}]}]}
      """)
    #expect(markdown == "kept")
  }

  @Test func acceptsPlainTextAndNothing() {
    #expect(ADFRenderer.markdown(from: " plain ") == "plain")
    #expect(ADFRenderer.markdown(from: nil) == "")
    #expect(ADFRenderer.markdown(from: .null) == "")
    #expect(ADFRenderer.markdown(from: ["type": "doc", "content": "wrong"]) == "")
  }

  @Test func boundsNestingDepth() {
    var node: JSONValue = ["type": "text", "text": "deep"]
    for _ in 0..<100 { node = ["type": "blockquote", "content": .array([node])] }
    #expect(!ADFRenderer.markdown(from: node).contains("deep"))
  }

  @Test func rendersDatesAndIgnoresInvalidTimestamps() throws {
    let markdown = try render(
      """
      {"type":"paragraph","content":[
        {"type":"date","attrs":{"timestamp":"1704067200000"}},
        {"type":"text","text":","},
        {"type":"date","attrs":{"timestamp":"NaN"}},
        {"type":"date","attrs":{"timestamp":"inf"}},
        {"type":"date","attrs":{"timestamp":"1e30"}}]}
      """)
    #expect(markdown == "2024-01-01,")
  }
}
