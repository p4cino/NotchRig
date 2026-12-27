import Foundation
import Testing

@testable import PluginQuickCalc

@Suite("QuickCalcMathEvaluator")
struct QuickCalcMathEvaluatorTests {
  @Test("Evaluates operator precedence, right-associative power, and unary minus")
  func precedenceAndUnary() throws {
    #expect(try MathEvaluator.evaluate("2 + 3 * 4").value == 14)
    #expect(try MathEvaluator.evaluate("(2 + 3) * 4").value == 20)
    #expect(try MathEvaluator.evaluate("-2^2").value == -4)
    #expect(try MathEvaluator.evaluate("2^-3").value == 0.125)
    #expect(try MathEvaluator.evaluate("2^3^2").value == 512)
    #expect(try MathEvaluator.evaluate("--3").value == 3)
    #expect(try MathEvaluator.evaluate("1e3 + 0.5").value == 1000.5)
  }

  @Test("Handles percent-of, postfix percent, and binary modulo deterministically")
  func percentAndModulo() throws {
    #expect(try MathEvaluator.evaluate("20% of 150").value == 30)
    #expect(try MathEvaluator.evaluate("100 + 10%").value == 100.1)
    #expect(try MathEvaluator.evaluate("10% * 50").value == 5)
    #expect(try MathEvaluator.evaluate("50%").value == 0.5)
    #expect(try MathEvaluator.evaluate("10 % 3").value == 1)
    #expect(try MathEvaluator.evaluate("10 % (-2)").value == 0)
  }

  @Test("Supports constants, all math functions, and hex/binary literals")
  func constantsFunctionsAndRadix() throws {
    let piVal = try MathEvaluator.evaluate("pi").value
    #expect(abs(piVal - Double.pi) < 1e-12)
    let eVal = try MathEvaluator.evaluate("e").value
    #expect(abs(eVal - 2.71828182845904523536) < 1e-12)

    #expect(try MathEvaluator.evaluate("sqrt(16)").value == 4)
    #expect(try MathEvaluator.evaluate("abs(-42)").value == 42)
    #expect(abs(try MathEvaluator.evaluate("sin(pi / 2)").value - 1.0) < 1e-12)
    #expect(abs(try MathEvaluator.evaluate("cos(0)").value - 1.0) < 1e-12)
    #expect(abs(try MathEvaluator.evaluate("tan(0)").value) < 1e-12)
    #expect(abs(try MathEvaluator.evaluate("log(1000)").value - 3.0) < 1e-12)
    #expect(abs(try MathEvaluator.evaluate("ln(e)").value - 1.0) < 1e-12)
    #expect(try MathEvaluator.evaluate("round(-0.1)").formatted == "0")
    #expect(try MathEvaluator.evaluate("round(-0.1)").value.sign == .plus)
    #expect(try MathEvaluator.evaluate("floor(2.9)").value == 2)
    #expect(try MathEvaluator.evaluate("ceil(2.1)").value == 3)

    let hex = try MathEvaluator.evaluate("0x1e2")
    #expect(hex.value == 482)
    #expect(hex.alternateFormat == "0x1E2 · 0b111100010")

    let bin = try MathEvaluator.evaluate("0b1010 + 0x05")
    #expect(bin.value == 15)

    // Large hex > 2^53 must not crash when computing alternate format.
    let huge = try MathEvaluator.evaluate("0xffffffffffffffff")
    #expect(huge.value.isFinite)
    #expect(huge.alternateFormat == nil)
  }

  @Test("Guards division by zero, domain errors, overflow, invalid literals, and deep nesting")
  func guardsAndLimits() {
    #expect(throws: MathError.divisionByZero) {
      try MathEvaluator.evaluate("1 / 0")
    }
    #expect(throws: MathError.divisionByZero) {
      try MathEvaluator.evaluate("10 % 0")
    }
    #expect(throws: MathError.domainError("sqrt expects a non-negative number.")) {
      try MathEvaluator.evaluate("sqrt(-1)")
    }
    #expect(throws: MathError.domainError("log expects a positive number.")) {
      try MathEvaluator.evaluate("log(0)")
    }
    #expect(throws: MathError.domainError("ln expects a positive number.")) {
      try MathEvaluator.evaluate("ln(-5)")
    }
    #expect(throws: MathError.domainError("tan is undefined at odd multiples of pi/2.")) {
      try MathEvaluator.evaluate("tan(pi / 2)")
    }
    #expect(throws: MathError.notFinite) {
      try MathEvaluator.evaluate("10 ^ 400")
    }
    #expect(throws: MathError.notFinite) {
      try MathEvaluator.evaluate("(-1) ^ 0.5")
    }
    #expect(throws: MathError.invalidNumber) {
      try MathEvaluator.evaluate("0x")
    }
    #expect(throws: MathError.invalidNumber) {
      try MathEvaluator.evaluate("0b2")
    }
    #expect(throws: MathError.invalidNumber) {
      try MathEvaluator.evaluate("0x10.5")
    }
    #expect(throws: MathError.invalidNumber) {
      try MathEvaluator.evaluate("1e")
    }

    let deep = String(repeating: "(", count: 40) + "1" + String(repeating: ")", count: 40)
    #expect(throws: MathError.nestingTooDeep) {
      try MathEvaluator.evaluate(deep)
    }

    let tooLong = String(repeating: "1+", count: 300) + "1"
    #expect(throws: MathError.inputTooLong) {
      try MathEvaluator.evaluate(tooLong)
    }
  }
}
