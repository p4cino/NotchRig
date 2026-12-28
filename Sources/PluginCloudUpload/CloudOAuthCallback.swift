import Foundation

/// What the browser delivered to the loopback redirect, after the `state` was checked.
enum CloudOAuthCallback: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  case code(String)
  /// The user (or the provider) refused; carries a known `CloudOAuthErrorCode`-style reason only.
  case denied

  var description: String {
    switch self {
    case .code: "CloudOAuthCallback.code(<redacted>)"
    case .denied: "CloudOAuthCallback.denied"
    }
  }

  var debugDescription: String { description }
}

/// Decides, for one raw HTTP request received on the loopback listener, whether it is the
/// redirect of this sign-in attempt. Pure, so every rejection path is unit-tested.
enum CloudOAuthCallbackEvaluator {
  /// The request head (request line + headers) must fit in this many bytes.
  static let maximumRequestHeadBytes = 8 * 1024
  static let maximumCodeLength = 2048

  enum Outcome: Equatable, Sendable {
    /// Matching `state`: the listener answers 200 and closes.
    case accepted(CloudOAuthCallback)
    /// Anything else: the listener answers with `status` and keeps waiting.
    case rejected(status: Int)
  }

  static func evaluate(head: Data, expectedState: String, port: UInt16) -> Outcome {
    guard !expectedState.isEmpty, head.count <= maximumRequestHeadBytes,
      let text = String(data: head, encoding: .utf8)
    else { return .rejected(status: 400) }

    let lines = text.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return .rejected(status: 400) }
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else {
      return .rejected(status: 400)
    }
    guard parts[0] == "GET" else { return .rejected(status: 405) }

    // DNS-rebinding and cross-site requests carry another Host; the browser's own redirect does not.
    var hosts: [String] = []
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      if line[..<colon].lowercased() == "host" {
        hosts.append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
      }
    }
    guard hosts.count == 1, hosts[0] == "127.0.0.1:\(port)" else { return .rejected(status: 400) }

    let target = String(parts[1])
    guard target.hasPrefix(CloudOAuthRequests.redirectPath),
      let components = URLComponents(string: "http://127.0.0.1" + target),
      components.path == CloudOAuthRequests.redirectPath,
      components.fragment == nil
    else { return .rejected(status: 404) }

    let items = components.queryItems ?? []
    func uniqueValue(_ name: String) -> (value: String?, isDuplicate: Bool) {
      let matches = items.filter { $0.name == name }
      if matches.count > 1 { return (nil, true) }
      return (matches.first?.value, false)
    }

    let state = uniqueValue("state")
    guard !state.isDuplicate, let receivedState = state.value,
      CloudOAuthEncoding.constantTimeEquals(receivedState, expectedState)
    else { return .rejected(status: 400) }

    let error = uniqueValue("error")
    let code = uniqueValue("code")
    if error.isDuplicate || code.isDuplicate { return .rejected(status: 400) }
    if error.value != nil { return .accepted(.denied) }
    guard let value = code.value, !value.isEmpty, value.utf8.count <= maximumCodeLength,
      value.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E })
    else { return .rejected(status: 400) }
    return .accepted(.code(value))
  }

  /// Fixed pages: nothing from the request is reflected, so they cannot carry markup or secrets.
  static func responseData(for outcome: Outcome) -> Data {
    let (status, reason, body): (Int, String, String)
    switch outcome {
    case .accepted(.code):
      (status, reason, body) = (200, "OK", "Notch Hub is connected. You can close this tab.")
    case .accepted(.denied):
      (status, reason, body) = (200, "OK", "Access was not granted. You can close this tab.")
    case .rejected(let code):
      let reasons = [404: "Not Found", 405: "Method Not Allowed"]
      (status, reason, body) = (code, reasons[code] ?? "Bad Request", "Not accepted.")
    }
    let page =
      "<!doctype html><meta charset=\"utf-8\"><title>Notch Hub</title><p>\(body)</p>"
    let head = [
      "HTTP/1.1 \(status) \(reason)",
      "Content-Type: text/html; charset=utf-8",
      "Content-Length: \(page.utf8.count)",
      "Cache-Control: no-store",
      "Referrer-Policy: no-referrer",
      "Content-Security-Policy: default-src 'none'",
      "Connection: close",
      "",
      "",
    ].joined(separator: "\r\n")
    return Data((head + page).utf8)
  }
}
