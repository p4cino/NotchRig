import Foundation

/// Evaluation result returned by `QuickCalcEngine`.
struct QuickCalcResult: Equatable, Sendable {
  enum Kind: String, Sendable {
    case math
    case unit
    case currency
  }

  let kind: Kind
  let expression: String
  let value: String
  let copyText: String
  let detail: String?
  let sourceBadge: String
}

/// Evaluates user input offline across units, currency (static/user/cached rates), and math.
enum QuickCalcEngine {
  enum EngineError: Error, Equatable, Sendable {
    case empty
    case message(String)

    var userMessage: String {
      switch self {
      case .empty:
        L10n.string("Enter an expression or conversion.")
      case .message(let text):
        text
      }
    }
  }

  static func evaluate(
    _ input: String,
    currencyRates: CurrencyRates
  ) -> Result<QuickCalcResult, EngineError> {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .failure(.empty) }

    // 1. Offline unit conversion (e.g. "10 km to mi", "1 GiB to MB", "100 in to cm").
    do {
      if let unitResult = try UnitConverter.parseAndConvert(trimmed) {
        let numericOnly = MathEvaluator.formatNumber(unitResult.value)
        return .success(
          QuickCalcResult(
            kind: .unit,
            expression: trimmed,
            value: unitResult.formattedValue,
            copyText: numericOnly,
            detail: "\(unitResult.formattedInput) = \(unitResult.formattedValue)",
            sourceBadge: L10n.format(
              "Offline unit · %@", unitResult.fromUnit.category.displayName)
          ))
      }
    } catch {
      return .failure(.message(error.userMessage))
    }

    // 2. Currency conversion using local rates (zero network calls).
    do {
      if let currencyResult = try CurrencyConverter.parseAndConvert(trimmed, rates: currencyRates) {
        let copyText = CurrencyConverter.formatCurrencyValue(currencyResult.converted)
        return .success(
          QuickCalcResult(
            kind: .currency,
            expression: trimmed,
            value: currencyResult.formattedValue,
            copyText: copyText,
            detail: "\(currencyResult.formattedInput) = \(currencyResult.formattedValue)",
            sourceBadge: currencyResult.sourceDescription
          ))
      }
    } catch {
      return .failure(.message(error.userMessage))
    }

    // 3. Pure Swift recursive-descent math evaluator.
    do {
      let evaluation = try MathEvaluator.evaluate(trimmed)
      return .success(
        QuickCalcResult(
          kind: .math,
          expression: trimmed,
          value: evaluation.formatted,
          copyText: evaluation.formatted,
          detail: evaluation.alternateFormat,
          sourceBadge: L10n.string("Offline math")
        ))
    } catch {
      return .failure(.message(error.userMessage))
    }
  }
}
