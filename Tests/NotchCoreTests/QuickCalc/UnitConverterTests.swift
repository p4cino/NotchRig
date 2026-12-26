import Foundation
import Testing

@testable import PluginQuickCalc

@Suite("QuickCalcUnitConverter")
struct QuickCalcUnitConverterTests {
  @Test("Converts all 8 unit families accurately")
  func allEightFamilies() throws {
    // Length (including `in` ambiguity!)
    let inches = try #require(try UnitConverter.parseAndConvert("100 in to cm"))
    #expect(abs(inches.value - 254.0) < 1e-9)
    let toInches = try #require(try UnitConverter.parseAndConvert("10 cm in in"))
    #expect(abs(toInches.value - (10.0 / 2.54)) < 1e-9)
    let fromInInCm = try #require(try UnitConverter.parseAndConvert("10 in in cm"))
    #expect(abs(fromInInCm.value - 25.4) < 1e-9)
    let noSpace = try #require(try UnitConverter.parseAndConvert("10km -> mi"))
    #expect(abs(noSpace.value - 6.213711922) < 1e-6)
    let sci = try #require(try UnitConverter.parseAndConvert("1e3 m to km"))
    #expect(abs(sci.value - 1.0) < 1e-9)

    // Mass
    let lb = try #require(try UnitConverter.parseAndConvert("1 kg to lb"))
    #expect(abs(lb.value - 2.20462262) < 1e-5)

    // Temperature
    let tempF = try #require(try UnitConverter.parseAndConvert("100 c to f"))
    #expect(abs(tempF.value - 212.0) < 1e-9)
    let tempK = try #require(try UnitConverter.parseAndConvert("0 c to k"))
    #expect(abs(tempK.value - 273.15) < 1e-9)
    let absZeroF = try #require(try UnitConverter.parseAndConvert("-459.67 f to k"))
    #expect(absZeroF.value == 0)

    // Volume (US)
    let gal = try #require(try UnitConverter.parseAndConvert("1 gal to L"))
    #expect(abs(gal.value - 3.785411784) < 1e-6)
    let floz = try #require(try UnitConverter.parseAndConvert("1 fl oz to mL"))
    #expect(abs(floz.value - 29.57352956) < 1e-5)

    // Data size (SI vs IEC, bits vs bytes!)
    let iec = try #require(try UnitConverter.parseAndConvert("1 GiB to MB"))
    #expect(abs(iec.value - 1073.741824) < 1e-6)
    let byteToBit = try #require(try UnitConverter.parseAndConvert("1 B to b"))
    #expect(abs(byteToBit.value - 8.0) < 1e-9)
    let megabitToMegabyte = try #require(try UnitConverter.parseAndConvert("8 Mb to MB"))
    #expect(abs(megabitToMegabyte.value - 1.0) < 1e-9)

    // Time
    let mins = try #require(try UnitConverter.parseAndConvert("1.5 h to min"))
    #expect(abs(mins.value - 90.0) < 1e-9)

    // Speed
    let ms = try #require(try UnitConverter.parseAndConvert("36 km/h to m/s"))
    #expect(abs(ms.value - 10.0) < 1e-9)

    // Area
    let area = try #require(try UnitConverter.parseAndConvert("1 ha to m^2"))
    #expect(abs(area.value - 10_000.0) < 1e-9)
    let sqm = try #require(try UnitConverter.parseAndConvert("1 sq m to ft2"))
    #expect(abs(sqm.value - 10.7639104) < 1e-4)
  }

  @Test("Rejects cross-family conversions and below absolute zero")
  func rejectsInvalidConversions() {
    #expect(throws: UnitConversionError.incompatibleUnits(from: "km", to: "kg")) {
      try UnitConverter.parseAndConvert("10 km to kg")
    }
    #expect(throws: UnitConversionError.belowAbsoluteZero) {
      try UnitConverter.parseAndConvert("-300 c to f")
    }
  }
}
