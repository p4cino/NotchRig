import Foundation

/// Errors returned by the pure Swift recursive-descent math evaluator.
enum MathError: Error, Equatable, Sendable {
  case emptyInput
  case inputTooLong
  case tooManyTokens
  case nestingTooDeep
  case invalidNumber
  case unexpectedToken
  case expectedClosingParen
  case unknownIdentifier(String)
  case wrongArgumentCount(function: String)
  case divisionByZero
  case domainError(String)
  case notFinite

  var userMessage: String {
    switch self {
    case .emptyInput:
      L10n.string("Enter an expression.")
    case .inputTooLong:
      L10n.string("Expression exceeds the 512-byte limit.")
    case .tooManyTokens:
      L10n.string("Expression has too many tokens.")
    case .nestingTooDeep:
      L10n.string("Expression is nested too deeply.")
    case .invalidNumber:
      L10n.string("Invalid number literal.")
    case .unexpectedToken:
      L10n.string("Unexpected syntax in expression.")
    case .expectedClosingParen:
      L10n.string("Missing closing parenthesis.")
    case .unknownIdentifier(let name):
      L10n.format("Unknown identifier: %@.", name)
    case .wrongArgumentCount(let function):
      L10n.format("Function %@ expects exactly 1 argument.", function)
    case .divisionByZero:
      L10n.string("Cannot divide by zero.")
    case .domainError(let detail):
      detail
    case .notFinite:
      L10n.string("Result overflows or is undefined.")
    }
  }
}

/// Successful evaluation of a math expression.
struct MathEvaluation: Equatable, Sendable {
  let value: Double
  let formatted: String
  /// Non-nil when the input used hexadecimal/binary literals or fits cleanly in an exact integer
  /// within IEEE 754 exact-integer range (`<= 2^53`).
  let alternateFormat: String?
}

/// Pure Swift tokenizer and recursive-descent evaluator. Never uses `NSExpression` or `JSContext`.
///
/// Grammar (trigonometric functions use radians; `log` is base 10; `ln` is natural log):
/// ```
/// expr       := additive EOF
/// additive   := multiplicative (('+' | '-') multiplicative)*
/// multiplicative := unary (('*' | '/' | 'of' | '%' <when followed by primary>) unary)*
/// unary      := ('+' | '-') unary | power
/// power      := postfix ('^' unary)?
/// postfix    := primary ('%' <when at EOF or followed by ')', '+', '-', '*', '/', '^', 'of'>)*
/// primary    := NUMBER | CONSTANT | IDENT '(' expr ')' | '(' expr ')'
/// ```
enum MathEvaluator {
  static let maximumInputBytes = 512
  static let maximumTokens = 256
  static let maximumRecursionDepth = 32
  static let exactIntegerLimit: Double = 9_007_199_254_740_992  // 2^53

  private enum Token: Equatable {
    case number(Double, wasRadixLiteral: Bool)
    case identifier(String)
    case plus
    case minus
    case star
    case slash
    case caret
    case percent
    case leftParen
    case rightParen
  }

  static func evaluate(_ input: String) throws(MathError) -> MathEvaluation {
    guard input.utf8.count <= maximumInputBytes else { throw .inputTooLong }
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw .emptyInput }

    let (tokens, usedRadix) = try tokenize(trimmed)
    guard !tokens.isEmpty else { throw .emptyInput }
    guard tokens.count <= maximumTokens else { throw .tooManyTokens }

    var parser = Parser(tokens: tokens)
    let rawValue = try parser.parseAdditive()
    guard parser.isAtEnd else { throw .unexpectedToken }
    let value = try checkFinite(rawValue)
    let formatted = formatNumber(value)
    let alt = makeAlternateFormat(value: value, usedRadix: usedRadix)
    return MathEvaluation(value: value, formatted: formatted, alternateFormat: alt)
  }

  static func formatNumber(_ raw: Double) -> String {
    let value = normalizeZero(raw)
    guard value.isFinite else { return "undefined" }

    let magnitude = abs(value)
    if magnitude > 0 && (magnitude >= 1e12 || magnitude < 1e-9) {
      let formatted = String(format: "%.10g", value)
      return formatted == "-0" ? "0" : formatted
    }

    if value == value.rounded(.towardZero), magnitude <= exactIntegerLimit {
      return String(Int64(value))
    }

    // Format up to 10 significant fractional digits and strip trailing zeros.
    let rawText = String(format: "%.10f", value)
    if let dotIndex = rawText.firstIndex(of: ".") {
      var trimmed = rawText
      while trimmed.last == "0" {
        trimmed.removeLast()
      }
      if trimmed.last == "." {
        trimmed.removeLast()
      }
      _ = dotIndex
      return trimmed == "-0" ? "0" : trimmed
    }
    return rawText == "-0" ? "0" : rawText
  }

  private static func makeAlternateFormat(value: Double, usedRadix: Bool) -> String? {
    guard usedRadix,
      value.isFinite,
      value == value.rounded(.towardZero),
      abs(value) <= exactIntegerLimit
    else { return nil }
    let integer = Int64(value)
    let absVal = integer == Int64.min ? UInt64.max : UInt64(abs(integer))
    let sign = integer < 0 ? "-" : ""
    let hex = "\(sign)0x" + String(absVal, radix: 16, uppercase: true)
    let bin = "\(sign)0b" + String(absVal, radix: 2)
    if absVal <= 0xFFFF {
      return "\(hex) · \(bin)"
    }
    return hex
  }

  // MARK: Tokenizer

  private static func tokenize(_ input: String) throws(MathError) -> ([Token], Bool) {
    var tokens: [Token] = []
    var usedRadix = false
    let chars = Array(input)
    var index = 0

    while index < chars.count {
      let ch = chars[index]
      if ch.isWhitespace {
        index += 1
        continue
      }

      switch ch {
      case "+":
        tokens.append(.plus)
        index += 1
      case "-":
        tokens.append(.minus)
        index += 1
      case "*", "×":
        tokens.append(.star)
        index += 1
      case "/", "÷":
        tokens.append(.slash)
        index += 1
      case "^":
        tokens.append(.caret)
        index += 1
      case "%":
        tokens.append(.percent)
        index += 1
      case "(":
        tokens.append(.leftParen)
        index += 1
      case ")":
        tokens.append(.rightParen)
        index += 1
      case "−":  // Unicode minus
        tokens.append(.minus)
        index += 1
      default:
        if ch.isASCII && ch.isNumber || ch == "." {
          let (token, nextIndex, isRadix) = try scanNumber(chars, from: index)
          if isRadix { usedRadix = true }
          tokens.append(token)
          index = nextIndex
        } else if ch.isASCII && (ch.isLetter || ch == "_") {
          let start = index
          while index < chars.count
            && ((chars[index].isASCII && (chars[index].isLetter || chars[index].isNumber))
              || chars[index] == "_")
          {
            index += 1
          }
          tokens.append(.identifier(String(chars[start..<index]).lowercased()))
        } else {
          throw .unexpectedToken
        }
      }

      if tokens.count > maximumTokens {
        throw .tooManyTokens
      }
    }

    return (tokens, usedRadix)
  }

  private static func scanNumber(
    _ chars: [Character],
    from start: Int
  ) throws(MathError) -> (Token, Int, Bool) {
    // Check for 0x / 0X hex and 0b / 0B binary prefixes.
    if chars[start] == "0", start + 1 < chars.count {
      let prefix = chars[start + 1]
      if prefix == "x" || prefix == "X" {
        var idx = start + 2
        while idx < chars.count && isHexDigit(chars[idx]) {
          idx += 1
        }
        guard idx > start + 2 else { throw .invalidNumber }
        // Reject trailing dot or invalid alphanumeric characters glued to hex literal (e.g. 0x10.5 or 0x1g).
        if idx < chars.count && (chars[idx] == "." || (chars[idx].isASCII && chars[idx].isLetter)) {
          throw .invalidNumber
        }
        let digitText = String(chars[(start + 2)..<idx])
        guard let value = UInt64(digitText, radix: 16) else { throw .notFinite }
        let dbl = Double(value)
        guard dbl.isFinite else { throw .notFinite }
        return (.number(dbl, wasRadixLiteral: true), idx, true)
      }
      if prefix == "b" || prefix == "B" {
        var idx = start + 2
        while idx < chars.count && (chars[idx] == "0" || chars[idx] == "1") {
          idx += 1
        }
        guard idx > start + 2 else { throw .invalidNumber }
        if idx < chars.count
          && (chars[idx] == "."
            || (chars[idx].isASCII && (chars[idx].isNumber || chars[idx].isLetter)))
        {
          throw .invalidNumber
        }
        let digitText = String(chars[(start + 2)..<idx])
        guard let value = UInt64(digitText, radix: 2) else { throw .notFinite }
        let dbl = Double(value)
        guard dbl.isFinite else { throw .notFinite }
        return (.number(dbl, wasRadixLiteral: true), idx, true)
      }
    }

    var idx = start
    var hasIntegerDigits = false
    while idx < chars.count && chars[idx].isASCII && chars[idx].isNumber {
      hasIntegerDigits = true
      idx += 1
    }

    var hasFractionDigits = false
    if idx < chars.count && chars[idx] == "." {
      idx += 1
      while idx < chars.count && chars[idx].isASCII && chars[idx].isNumber {
        hasFractionDigits = true
        idx += 1
      }
    }

    guard hasIntegerDigits || hasFractionDigits else { throw .invalidNumber }

    // Scientific notation (e.g. 1e5, 1.5e-3) — require at least one exponent digit.
    if idx < chars.count && (chars[idx] == "e" || chars[idx] == "E") {
      let expStart = idx
      idx += 1
      if idx < chars.count && (chars[idx] == "+" || chars[idx] == "-") {
        idx += 1
      }
      var hasExpDigits = false
      while idx < chars.count && chars[idx].isASCII && chars[idx].isNumber {
        hasExpDigits = true
        idx += 1
      }
      if !hasExpDigits {
        // Distinguish `2e` (constant multiplication not supported -> invalid) vs `1e` syntax error.
        _ = expStart
        throw .invalidNumber
      }
    }

    let text = String(chars[start..<idx])
    guard let value = Double(text) else { throw .invalidNumber }
    guard value.isFinite else { throw .notFinite }
    return (.number(normalizeZero(value), wasRadixLiteral: false), idx, false)
  }

  private static func isHexDigit(_ ch: Character) -> Bool {
    ch.isASCII && ch.isHexDigit
  }

  // MARK: Recursive-descent Parser

  private struct Parser {
    let tokens: [Token]
    var index = 0
    var depth = 0

    var isAtEnd: Bool { index >= tokens.count }

    private var current: Token? {
      isAtEnd ? nil : tokens[index]
    }

    private func peek(offset: Int) -> Token? {
      let target = index + offset
      guard target >= 0 && target < tokens.count else { return nil }
      return tokens[target]
    }

    private mutating func enterRecursion() throws(MathError) {
      depth += 1
      guard depth <= MathEvaluator.maximumRecursionDepth else {
        depth -= 1
        throw .nestingTooDeep
      }
    }

    private mutating func leaveRecursion() {
      depth -= 1
    }

    /// Iterative additive chain so long flat expressions never consume recursion depth.
    mutating func parseAdditive() throws(MathError) -> Double {
      var left = try parseMultiplicative()
      while let token = current {
        switch token {
        case .plus:
          index += 1
          let right = try parseMultiplicative()
          left = try MathEvaluator.checkFinite(left + right)
        case .minus:
          index += 1
          let right = try parseMultiplicative()
          left = try MathEvaluator.checkFinite(left - right)
        default:
          return left
        }
      }
      return left
    }

    /// Iterative multiplicative chain covering `*`, `/`, `of`, and binary modulo `%`.
    mutating func parseMultiplicative() throws(MathError) -> Double {
      var left = try parseUnary()
      while let token = current {
        switch token {
        case .star:
          index += 1
          let right = try parseUnary()
          left = try MathEvaluator.checkFinite(left * right)
        case .slash:
          index += 1
          let right = try parseUnary()
          guard right != 0 else { throw .divisionByZero }
          left = try MathEvaluator.checkFinite(left / right)
        case .identifier("of"):
          index += 1
          let right = try parseUnary()
          left = try MathEvaluator.checkFinite(left * right)
        case .percent:
          // Only treat `%` here as binary modulo when followed by a primary expression starter.
          // Postfix `%` and `% of` are consumed inside `parsePostfix()`.
          guard let next = peek(offset: 1), Self.isPrimaryStarter(next) else {
            return left
          }
          index += 1
          let right = try parseUnary()
          guard right != 0 else { throw .divisionByZero }
          left = try MathEvaluator.checkFinite(left.truncatingRemainder(dividingBy: right))
        default:
          return left
        }
      }
      return left
    }

    /// `unary := ('+' | '-') unary | power`
    /// Ensures `-2^2 == -4` while `2^-3 == 0.125`.
    mutating func parseUnary() throws(MathError) -> Double {
      guard let token = current else { throw .unexpectedToken }
      switch token {
      case .plus:
        try enterRecursion()
        defer { leaveRecursion() }
        index += 1
        return try MathEvaluator.checkFinite(parseUnary())
      case .minus:
        try enterRecursion()
        defer { leaveRecursion() }
        index += 1
        return try MathEvaluator.checkFinite(-parseUnary())
      default:
        return try parsePower()
      }
    }

    /// `power := postfix ('^' unary)?` (right-associative).
    mutating func parsePower() throws(MathError) -> Double {
      let base = try parsePostfix()
      guard case .caret = current else { return base }
      try enterRecursion()
      defer { leaveRecursion() }
      index += 1
      let exponent = try parseUnary()
      let result = pow(base, exponent)
      return try MathEvaluator.checkFinite(result)
    }

    /// Consumes postfix `%` (`* 0.01`) when at EOF or followed by `)`, binary operator, or `of`.
    mutating func parsePostfix() throws(MathError) -> Double {
      var value = try parsePrimary()
      while case .percent = current {
        let next = peek(offset: 1)
        if let next, Self.isPrimaryStarter(next) {
          // Followed by a value starter: leave `%` for binary modulo in `parseMultiplicative`.
          break
        }
        index += 1
        value = try MathEvaluator.checkFinite(value * 0.01)
      }
      return value
    }

    mutating func parsePrimary() throws(MathError) -> Double {
      guard let token = current else { throw .unexpectedToken }
      switch token {
      case .number(let value, _):
        index += 1
        return value

      case .leftParen:
        try enterRecursion()
        defer { leaveRecursion() }
        index += 1
        let value = try parseAdditive()
        guard case .rightParen = current else { throw .expectedClosingParen }
        index += 1
        return value

      case .identifier(let name):
        if case .leftParen = peek(offset: 1) {
          try enterRecursion()
          defer { leaveRecursion() }
          index += 2
          if case .rightParen = current {
            throw .wrongArgumentCount(function: name)
          }
          let argument = try parseAdditive()
          guard case .rightParen = current else { throw .expectedClosingParen }
          index += 1
          return try MathEvaluator.applyFunction(name, argument: argument)
        }
        index += 1
        switch name {
        case "pi":
          return Double.pi
        case "e":
          return 2.71828182845904523536
        default:
          throw .unknownIdentifier(name)
        }

      default:
        throw .unexpectedToken
      }
    }

    private static func isPrimaryStarter(_ token: Token) -> Bool {
      switch token {
      case .number, .leftParen:
        return true
      case .identifier(let name):
        return name != "of"
      default:
        return false
      }
    }
  }

  private static func applyFunction(_ name: String, argument: Double) throws(MathError) -> Double {
    let result: Double
    switch name {
    case "sqrt":
      guard argument >= 0 else {
        throw .domainError(L10n.string("sqrt expects a non-negative number."))
      }
      result = Foundation.sqrt(argument)
    case "abs":
      result = Swift.abs(argument)
    case "sin":
      result = Foundation.sin(argument)
    case "cos":
      result = Foundation.cos(argument)
    case "tan":
      let c = Foundation.cos(argument)
      guard abs(c) > 1e-12 else {
        throw .domainError(L10n.string("tan is undefined at odd multiples of pi/2."))
      }
      result = Foundation.tan(argument)
    case "log":
      guard argument > 0 else { throw .domainError(L10n.string("log expects a positive number.")) }
      result = Foundation.log10(argument)
    case "ln":
      guard argument > 0 else { throw .domainError(L10n.string("ln expects a positive number.")) }
      result = Foundation.log(argument)
    case "round":
      result = argument.rounded()
    case "floor":
      result = argument.rounded(.down)
    case "ceil":
      result = argument.rounded(.up)
    default:
      throw .unknownIdentifier(name)
    }
    return try checkFinite(result)
  }

  private static func checkFinite(_ value: Double) throws(MathError) -> Double {
    guard value.isFinite else { throw .notFinite }
    return normalizeZero(value)
  }

  private static func normalizeZero(_ value: Double) -> Double {
    value == 0 ? 0 : value
  }
}
