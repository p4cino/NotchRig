import Foundation

/// Unit categories supported offline by `UnitConverter`.
enum UnitCategory: String, CaseIterable, Identifiable, Codable, Sendable {
  case length
  case mass
  case temperature
  case volume
  case dataSize
  case time
  case speed
  case area

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .length: L10n.string("Length")
    case .mass: L10n.string("Mass")
    case .temperature: L10n.string("Temperature")
    case .volume: L10n.string("Volume (US)")
    case .dataSize: L10n.string("Data Size (SI & IEC)")
    case .time: L10n.string("Time")
    case .speed: L10n.string("Speed")
    case .area: L10n.string("Area")
    }
  }
}

/// Errors produced by `UnitConverter`.
enum UnitConversionError: Error, Equatable, Sendable {
  case unknownUnit(String)
  case incompatibleUnits(from: String, to: String)
  case belowAbsoluteZero
  case notFinite

  var userMessage: String {
    switch self {
    case .unknownUnit(let symbol):
      L10n.format("Unknown unit: %@.", symbol)
    case .incompatibleUnits(let from, let to):
      L10n.format("Cannot convert between %1$@ and %2$@.", from, to)
    case .belowAbsoluteZero:
      L10n.string("Temperature is below absolute zero (0 K).")
    case .notFinite:
      L10n.string("Conversion result overflows.")
    }
  }
}

/// A unit definition with canonical symbol, category, and conversion relative to the category base.
struct UnitDefinition: Identifiable, Hashable, Sendable {
  enum Transform: Hashable, Sendable {
    case linear(factorToBase: Double)
    case celsius
    case fahrenheit
    case kelvin
  }

  let id: String
  let symbol: String
  let displayName: String
  let category: UnitCategory
  let transform: Transform
  /// Exact case-sensitive aliases (e.g. `b` for bits vs `B` for bytes).
  let exactAliases: [String]
  /// Case-insensitive aliases for unambiguous units.
  let foldedAliases: [String]
}

/// Result of an offline unit conversion.
struct UnitConversionResult: Equatable, Sendable {
  let value: Double
  let fromUnit: UnitDefinition
  let toUnit: UnitDefinition
  let formattedInput: String
  let formattedValue: String
}

/// Pure Swift offline converter covering length, mass, temperature, volume (US), data size
/// (SI & IEC, distinguishing bits vs bytes), time, speed, and area.
enum UnitConverter {
  static let allUnits: [UnitDefinition] =
    lengthUnits + massUnits + temperatureUnits + volumeUnits + dataSizeUnits + timeUnits
    + speedUnits + areaUnits

  private static let exactLookup: [String: UnitDefinition] = {
    var table: [String: UnitDefinition] = [:]
    for unit in allUnits {
      for alias in unit.exactAliases {
        table[alias] = unit
      }
    }
    return table
  }()

  private static let foldedLookup: [String: UnitDefinition] = {
    var table: [String: UnitDefinition] = [:]
    for unit in allUnits {
      for alias in unit.foldedAliases {
        table[alias.lowercased()] = unit
      }
    }
    return table
  }()

  static func units(in category: UnitCategory) -> [UnitDefinition] {
    allUnits.filter { $0.category == category }
  }

  /// Resolves a unit symbol preserving case first (for `b`/`B`, `Mb`/`MB`, etc.), then falling
  /// back to case-insensitive aliases for unambiguous units.
  static func resolveUnit(_ raw: String) -> UnitDefinition? {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return nil }
    if let exact = exactLookup[normalized] {
      return exact
    }
    let collapsed = normalized.replacingOccurrences(of: " ", with: "")
    if let exact = exactLookup[collapsed] {
      return exact
    }
    if let folded = foldedLookup[normalized.lowercased()] {
      return folded
    }
    return foldedLookup[collapsed.lowercased()]
  }

  static func convert(
    _ value: Double,
    from source: UnitDefinition,
    to target: UnitDefinition
  ) throws(UnitConversionError) -> UnitConversionResult {
    guard value.isFinite else { throw .notFinite }
    guard source.category == target.category else {
      throw .incompatibleUnits(from: source.symbol, to: target.symbol)
    }

    let baseValue: Double
    switch source.transform {
    case .linear(let factor):
      baseValue = value * factor
    case .celsius:
      baseValue = value + 273.15
    case .fahrenheit:
      baseValue = (value - 32.0) * (5.0 / 9.0) + 273.15
    case .kelvin:
      baseValue = value
    }

    guard baseValue.isFinite else { throw .notFinite }
    let clampedBase: Double
    if source.category == .temperature {
      guard baseValue >= -1e-9 else { throw .belowAbsoluteZero }
      clampedBase = max(0, baseValue)
    } else {
      clampedBase = baseValue
    }

    let result: Double
    switch target.transform {
    case .linear(let factor):
      result = clampedBase / factor
    case .celsius:
      result = clampedBase - 273.15
    case .fahrenheit:
      result = (clampedBase - 273.15) * (9.0 / 5.0) + 32.0
    case .kelvin:
      result = clampedBase
    }

    guard result.isFinite else { throw .notFinite }
    let normalizedResult = result == 0 ? 0 : result
    let formattedValue = MathEvaluator.formatNumber(normalizedResult)
    let formattedInput = "\(MathEvaluator.formatNumber(value)) \(source.symbol)"
    return UnitConversionResult(
      value: normalizedResult,
      fromUnit: source,
      toUnit: target,
      formattedInput: formattedInput,
      formattedValue: "\(formattedValue) \(target.symbol)"
    )
  }

  /// Parses queries like `"10 km to mi"`, `"100 in to cm"`, `"10 cm in in"`, `"10km -> mi"`,
  /// `"1 fl oz to ml"`, `"1e3 m to km"`, or `"10 sq m to ft2"`.
  ///
  /// Returns `nil` when the input does not match a conversion query shape (so `QuickCalcEngine`
  /// can fall through to currency conversion or math evaluation). Throws when it matches a
  /// conversion shape with invalid/incompatible units or domain errors.
  static func parseAndConvert(_ input: String) throws(UnitConversionError) -> UnitConversionResult?
  {
    guard let parts = ConversionQueryParser.split(input) else { return nil }
    guard let fromUnit = resolveUnit(parts.fromToken),
      let toUnit = resolveUnit(parts.toToken)
    else {
      return nil
    }
    return try convert(parts.value, from: fromUnit, to: toUnit)
  }

  // MARK: Unit tables

  private static let lengthUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "len.mm", symbol: "mm", displayName: "Millimeter", category: .length,
      transform: .linear(factorToBase: 0.001), exactAliases: [],
      foldedAliases: ["mm", "millimeter", "millimeters", "millimetre", "millimetres"]),
    UnitDefinition(
      id: "len.cm", symbol: "cm", displayName: "Centimeter", category: .length,
      transform: .linear(factorToBase: 0.01), exactAliases: [],
      foldedAliases: ["cm", "centimeter", "centimeters", "centimetre", "centimetres"]),
    UnitDefinition(
      id: "len.m", symbol: "m", displayName: "Meter", category: .length,
      transform: .linear(factorToBase: 1.0), exactAliases: ["m"],
      foldedAliases: ["meter", "meters", "metre", "metres"]),
    UnitDefinition(
      id: "len.km", symbol: "km", displayName: "Kilometer", category: .length,
      transform: .linear(factorToBase: 1000.0), exactAliases: [],
      foldedAliases: ["km", "kilometer", "kilometers", "kilometre", "kilometres"]),
    UnitDefinition(
      id: "len.in", symbol: "in", displayName: "Inch", category: .length,
      transform: .linear(factorToBase: 0.0254), exactAliases: [],
      foldedAliases: ["in", "inch", "inches"]),
    UnitDefinition(
      id: "len.ft", symbol: "ft", displayName: "Foot", category: .length,
      transform: .linear(factorToBase: 0.3048), exactAliases: [],
      foldedAliases: ["ft", "foot", "feet"]),
    UnitDefinition(
      id: "len.yd", symbol: "yd", displayName: "Yard", category: .length,
      transform: .linear(factorToBase: 0.9144), exactAliases: [],
      foldedAliases: ["yd", "yard", "yards"]),
    UnitDefinition(
      id: "len.mi", symbol: "mi", displayName: "Mile", category: .length,
      transform: .linear(factorToBase: 1609.344), exactAliases: [],
      foldedAliases: ["mi", "mile", "miles"]),
    UnitDefinition(
      id: "len.nmi", symbol: "nmi", displayName: "Nautical Mile", category: .length,
      transform: .linear(factorToBase: 1852.0), exactAliases: [],
      foldedAliases: ["nmi", "nauticalmile", "nauticalmiles"]),
  ]

  private static let massUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "mass.mg", symbol: "mg", displayName: "Milligram", category: .mass,
      transform: .linear(factorToBase: 0.000_001), exactAliases: [],
      foldedAliases: ["mg", "milligram", "milligrams"]),
    UnitDefinition(
      id: "mass.g", symbol: "g", displayName: "Gram", category: .mass,
      transform: .linear(factorToBase: 0.001), exactAliases: ["g"],
      foldedAliases: ["gram", "grams"]),
    UnitDefinition(
      id: "mass.kg", symbol: "kg", displayName: "Kilogram", category: .mass,
      transform: .linear(factorToBase: 1.0), exactAliases: [],
      foldedAliases: ["kg", "kilogram", "kilograms"]),
    UnitDefinition(
      id: "mass.t", symbol: "t", displayName: "Metric Ton", category: .mass,
      transform: .linear(factorToBase: 1000.0), exactAliases: ["t"],
      foldedAliases: ["tonne", "tonnes", "metricton", "metrictons"]),
    UnitDefinition(
      id: "mass.oz", symbol: "oz", displayName: "Ounce", category: .mass,
      transform: .linear(factorToBase: 0.028_349_523_125), exactAliases: [],
      foldedAliases: ["oz", "ounce", "ounces"]),
    UnitDefinition(
      id: "mass.lb", symbol: "lb", displayName: "Pound", category: .mass,
      transform: .linear(factorToBase: 0.453_592_37), exactAliases: [],
      foldedAliases: ["lb", "lbs", "pound", "pounds"]),
    UnitDefinition(
      id: "mass.st", symbol: "st", displayName: "Stone", category: .mass,
      transform: .linear(factorToBase: 6.350_293_18), exactAliases: [],
      foldedAliases: ["st", "stone", "stones"]),
  ]

  private static let temperatureUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "temp.c", symbol: "°C", displayName: "Celsius", category: .temperature,
      transform: .celsius, exactAliases: [],
      foldedAliases: ["c", "°c", "degc", "celsius"]),
    UnitDefinition(
      id: "temp.f", symbol: "°F", displayName: "Fahrenheit", category: .temperature,
      transform: .fahrenheit, exactAliases: [],
      foldedAliases: ["f", "°f", "degf", "fahrenheit"]),
    UnitDefinition(
      id: "temp.k", symbol: "K", displayName: "Kelvin", category: .temperature,
      transform: .kelvin, exactAliases: [],
      foldedAliases: ["k", "kelvin"]),
  ]

  /// Base unit: liters (`L`). Customary units are US liquid measures.
  private static let volumeUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "vol.ml", symbol: "mL", displayName: "Milliliter", category: .volume,
      transform: .linear(factorToBase: 0.001), exactAliases: [],
      foldedAliases: ["ml", "milliliter", "milliliters", "millilitre", "millilitres"]),
    UnitDefinition(
      id: "vol.cl", symbol: "cL", displayName: "Centiliter", category: .volume,
      transform: .linear(factorToBase: 0.01), exactAliases: [],
      foldedAliases: ["cl", "centiliter", "centiliters"]),
    UnitDefinition(
      id: "vol.l", symbol: "L", displayName: "Liter", category: .volume,
      transform: .linear(factorToBase: 1.0), exactAliases: [],
      foldedAliases: ["l", "liter", "liters", "litre", "litres"]),
    UnitDefinition(
      id: "vol.m3", symbol: "m³", displayName: "Cubic Meter", category: .volume,
      transform: .linear(factorToBase: 1000.0), exactAliases: [],
      foldedAliases: ["m3", "m^3", "m³", "cum"]),
    UnitDefinition(
      id: "vol.tsp", symbol: "tsp", displayName: "Teaspoon (US)", category: .volume,
      transform: .linear(factorToBase: 0.004_928_921_593_75), exactAliases: [],
      foldedAliases: ["tsp", "teaspoon", "teaspoons"]),
    UnitDefinition(
      id: "vol.tbsp", symbol: "tbsp", displayName: "Tablespoon (US)", category: .volume,
      transform: .linear(factorToBase: 0.014_786_764_781_25), exactAliases: [],
      foldedAliases: ["tbsp", "tablespoon", "tablespoons"]),
    UnitDefinition(
      id: "vol.floz", symbol: "fl oz", displayName: "Fluid Ounce (US)", category: .volume,
      transform: .linear(factorToBase: 0.029_573_529_562_5), exactAliases: [],
      foldedAliases: ["floz", "fl oz", "fl.oz", "fluidounce", "fluidounces"]),
    UnitDefinition(
      id: "vol.cup", symbol: "cup", displayName: "Cup (US)", category: .volume,
      transform: .linear(factorToBase: 0.236_588_236_5), exactAliases: [],
      foldedAliases: ["cup", "cups"]),
    UnitDefinition(
      id: "vol.pt", symbol: "pt", displayName: "Pint (US)", category: .volume,
      transform: .linear(factorToBase: 0.473_176_473), exactAliases: [],
      foldedAliases: ["pt", "pint", "pints"]),
    UnitDefinition(
      id: "vol.qt", symbol: "qt", displayName: "Quart (US)", category: .volume,
      transform: .linear(factorToBase: 0.946_352_946), exactAliases: [],
      foldedAliases: ["qt", "quart", "quarts"]),
    UnitDefinition(
      id: "vol.gal", symbol: "gal", displayName: "Gallon (US)", category: .volume,
      transform: .linear(factorToBase: 3.785_411_784), exactAliases: [],
      foldedAliases: ["gal", "gallon", "gallons", "usgal"]),
  ]

  /// Base unit: bytes (`B`). Distinguishes lowercase bits (`b`, `kb`, `Mb`, `Gb`, `Tb`, `Pb`)
  /// from uppercase bytes (`B`, `kB`/`KB`, `MB`, `GB`, `TB`, `PB`) and IEC binary units (`KiB`..`PiB`).
  private static let dataSizeUnits: [UnitDefinition] = [
    // Bits (SI)
    UnitDefinition(
      id: "data.bit", symbol: "b", displayName: "Bit", category: .dataSize,
      transform: .linear(factorToBase: 0.125), exactAliases: ["b"],
      foldedAliases: ["bit", "bits"]),
    UnitDefinition(
      id: "data.kbit", symbol: "kb", displayName: "Kilobit (SI)", category: .dataSize,
      transform: .linear(factorToBase: 125.0), exactAliases: ["kb", "Kb"],
      foldedAliases: ["kbit", "kilobit", "kilobits"]),
    UnitDefinition(
      id: "data.mbit", symbol: "Mb", displayName: "Megabit (SI)", category: .dataSize,
      transform: .linear(factorToBase: 125_000.0), exactAliases: ["Mb", "mb"],
      foldedAliases: ["mbit", "megabit", "megabits"]),
    UnitDefinition(
      id: "data.gbit", symbol: "Gb", displayName: "Gigabit (SI)", category: .dataSize,
      transform: .linear(factorToBase: 125_000_000.0), exactAliases: ["Gb", "gb"],
      foldedAliases: ["gbit", "gigabit", "gigabits"]),
    UnitDefinition(
      id: "data.tbit", symbol: "Tb", displayName: "Terabit (SI)", category: .dataSize,
      transform: .linear(factorToBase: 125_000_000_000.0), exactAliases: ["Tb", "tb"],
      foldedAliases: ["tbit", "terabit", "terabits"]),
    UnitDefinition(
      id: "data.pbit", symbol: "Pb", displayName: "Petabit (SI)", category: .dataSize,
      transform: .linear(factorToBase: 125_000_000_000_000.0), exactAliases: ["Pb", "pb"],
      foldedAliases: ["pbit", "petabit", "petabits"]),
    // Bytes (SI, powers of 1000)
    UnitDefinition(
      id: "data.B", symbol: "B", displayName: "Byte", category: .dataSize,
      transform: .linear(factorToBase: 1.0), exactAliases: ["B"],
      foldedAliases: ["byte", "bytes"]),
    UnitDefinition(
      id: "data.KB", symbol: "KB", displayName: "Kilobyte (SI)", category: .dataSize,
      transform: .linear(factorToBase: 1_000.0), exactAliases: ["kB", "KB"],
      foldedAliases: ["kilobyte", "kilobytes"]),
    UnitDefinition(
      id: "data.MB", symbol: "MB", displayName: "Megabyte (SI)", category: .dataSize,
      transform: .linear(factorToBase: 1_000_000.0), exactAliases: ["MB"],
      foldedAliases: ["megabyte", "megabytes"]),
    UnitDefinition(
      id: "data.GB", symbol: "GB", displayName: "Gigabyte (SI)", category: .dataSize,
      transform: .linear(factorToBase: 1_000_000_000.0), exactAliases: ["GB"],
      foldedAliases: ["gigabyte", "gigabytes"]),
    UnitDefinition(
      id: "data.TB", symbol: "TB", displayName: "Terabyte (SI)", category: .dataSize,
      transform: .linear(factorToBase: 1_000_000_000_000.0), exactAliases: ["TB"],
      foldedAliases: ["terabyte", "terabytes"]),
    UnitDefinition(
      id: "data.PB", symbol: "PB", displayName: "Petabyte (SI)", category: .dataSize,
      transform: .linear(factorToBase: 1_000_000_000_000_000.0), exactAliases: ["PB"],
      foldedAliases: ["petabyte", "petabytes"]),
    // Bytes (IEC, powers of 1024)
    UnitDefinition(
      id: "data.KiB", symbol: "KiB", displayName: "Kibibyte (IEC)", category: .dataSize,
      transform: .linear(factorToBase: 1_024.0), exactAliases: ["KiB"],
      foldedAliases: ["kib", "kibibyte", "kibibytes"]),
    UnitDefinition(
      id: "data.MiB", symbol: "MiB", displayName: "Mebibyte (IEC)", category: .dataSize,
      transform: .linear(factorToBase: 1_048_576.0), exactAliases: ["MiB"],
      foldedAliases: ["mib", "mebibyte", "mebibytes"]),
    UnitDefinition(
      id: "data.GiB", symbol: "GiB", displayName: "Gibibyte (IEC)", category: .dataSize,
      transform: .linear(factorToBase: 1_073_741_824.0), exactAliases: ["GiB"],
      foldedAliases: ["gib", "gibibyte", "gibibytes"]),
    UnitDefinition(
      id: "data.TiB", symbol: "TiB", displayName: "Tebibyte (IEC)", category: .dataSize,
      transform: .linear(factorToBase: 1_099_511_627_776.0), exactAliases: ["TiB"],
      foldedAliases: ["tib", "tebibyte", "tebibytes"]),
    UnitDefinition(
      id: "data.PiB", symbol: "PiB", displayName: "Pebibyte (IEC)", category: .dataSize,
      transform: .linear(factorToBase: 1_125_899_906_842_624.0), exactAliases: ["PiB"],
      foldedAliases: ["pib", "pebibyte", "pebibytes"]),
  ]

  /// Base unit: seconds (`s`). Year uses the Julian mean year (365.25 days).
  private static let timeUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "time.ms", symbol: "ms", displayName: "Millisecond", category: .time,
      transform: .linear(factorToBase: 0.001), exactAliases: [],
      foldedAliases: ["ms", "millisecond", "milliseconds"]),
    UnitDefinition(
      id: "time.s", symbol: "s", displayName: "Second", category: .time,
      transform: .linear(factorToBase: 1.0), exactAliases: [],
      foldedAliases: ["s", "sec", "secs", "second", "seconds"]),
    UnitDefinition(
      id: "time.min", symbol: "min", displayName: "Minute", category: .time,
      transform: .linear(factorToBase: 60.0), exactAliases: [],
      foldedAliases: ["min", "mins", "minute", "minutes"]),
    UnitDefinition(
      id: "time.h", symbol: "h", displayName: "Hour", category: .time,
      transform: .linear(factorToBase: 3600.0), exactAliases: [],
      foldedAliases: ["h", "hr", "hrs", "hour", "hours"]),
    UnitDefinition(
      id: "time.d", symbol: "d", displayName: "Day", category: .time,
      transform: .linear(factorToBase: 86_400.0), exactAliases: [],
      foldedAliases: ["d", "day", "days"]),
    UnitDefinition(
      id: "time.wk", symbol: "wk", displayName: "Week", category: .time,
      transform: .linear(factorToBase: 604_800.0), exactAliases: [],
      foldedAliases: ["wk", "wks", "week", "weeks"]),
    UnitDefinition(
      id: "time.yr", symbol: "yr", displayName: "Year (365.25 d)", category: .time,
      transform: .linear(factorToBase: 31_557_600.0), exactAliases: [],
      foldedAliases: ["yr", "yrs", "year", "years"]),
  ]

  /// Base unit: meters per second (`m/s`).
  private static let speedUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "spd.ms", symbol: "m/s", displayName: "Meters per second", category: .speed,
      transform: .linear(factorToBase: 1.0), exactAliases: [],
      foldedAliases: ["m/s", "mps"]),
    UnitDefinition(
      id: "spd.kmh", symbol: "km/h", displayName: "Kilometers per hour", category: .speed,
      transform: .linear(factorToBase: 1.0 / 3.6), exactAliases: [],
      foldedAliases: ["km/h", "kmh", "kph"]),
    UnitDefinition(
      id: "spd.mph", symbol: "mph", displayName: "Miles per hour", category: .speed,
      transform: .linear(factorToBase: 1609.344 / 3600.0), exactAliases: [],
      foldedAliases: ["mph", "mi/h"]),
    UnitDefinition(
      id: "spd.kn", symbol: "kn", displayName: "Knot", category: .speed,
      transform: .linear(factorToBase: 1852.0 / 3600.0), exactAliases: [],
      foldedAliases: ["kn", "kt", "kts", "knot", "knots"]),
    UnitDefinition(
      id: "spd.fts", symbol: "ft/s", displayName: "Feet per second", category: .speed,
      transform: .linear(factorToBase: 0.3048), exactAliases: [],
      foldedAliases: ["ft/s", "fps"]),
  ]

  /// Base unit: square meters (`m²`).
  private static let areaUnits: [UnitDefinition] = [
    UnitDefinition(
      id: "area.mm2", symbol: "mm²", displayName: "Square Millimeter", category: .area,
      transform: .linear(factorToBase: 0.000_001), exactAliases: [],
      foldedAliases: ["mm2", "mm^2", "mm²", "sqmm"]),
    UnitDefinition(
      id: "area.cm2", symbol: "cm²", displayName: "Square Centimeter", category: .area,
      transform: .linear(factorToBase: 0.000_1), exactAliases: [],
      foldedAliases: ["cm2", "cm^2", "cm²", "sqcm"]),
    UnitDefinition(
      id: "area.m2", symbol: "m²", displayName: "Square Meter", category: .area,
      transform: .linear(factorToBase: 1.0), exactAliases: [],
      foldedAliases: ["m2", "m^2", "m²", "sqm"]),
    UnitDefinition(
      id: "area.km2", symbol: "km²", displayName: "Square Kilometer", category: .area,
      transform: .linear(factorToBase: 1_000_000.0), exactAliases: [],
      foldedAliases: ["km2", "km^2", "km²", "sqkm"]),
    UnitDefinition(
      id: "area.ha", symbol: "ha", displayName: "Hectare", category: .area,
      transform: .linear(factorToBase: 10_000.0), exactAliases: [],
      foldedAliases: ["ha", "hectare", "hectares"]),
    UnitDefinition(
      id: "area.in2", symbol: "in²", displayName: "Square Inch", category: .area,
      transform: .linear(factorToBase: 0.000_645_16), exactAliases: [],
      foldedAliases: ["in2", "in^2", "in²", "sqin"]),
    UnitDefinition(
      id: "area.ft2", symbol: "ft²", displayName: "Square Foot", category: .area,
      transform: .linear(factorToBase: 0.092_903_04), exactAliases: [],
      foldedAliases: ["ft2", "ft^2", "ft²", "sqft"]),
    UnitDefinition(
      id: "area.yd2", symbol: "yd²", displayName: "Square Yard", category: .area,
      transform: .linear(factorToBase: 0.836_127_36), exactAliases: [],
      foldedAliases: ["yd2", "yd^2", "yd²", "sqyd"]),
    UnitDefinition(
      id: "area.ac", symbol: "ac", displayName: "Acre", category: .area,
      transform: .linear(factorToBase: 4_046.856_422_4), exactAliases: [],
      foldedAliases: ["ac", "acre", "acres"]),
    UnitDefinition(
      id: "area.mi2", symbol: "mi²", displayName: "Square Mile", category: .area,
      transform: .linear(factorToBase: 2_589_988.110_336), exactAliases: [],
      foldedAliases: ["mi2", "mi^2", "mi²", "sqmi"]),
  ]
}

/// Shared parser for `<number> <from-unit> (to|in|->) <to-unit>` queries.
enum ConversionQueryParser {
  struct Parts: Equatable, Sendable {
    let value: Double
    let fromToken: String
    let toToken: String
  }

  /// Splits conversion text while handling ambiguous `"in"` (inch vs separator) cleanly:
  /// - `"100 in to cm"` -> separator `" to "`, from `"in"`, to `"cm"`
  /// - `"10 cm in in"` -> separator `" in "`, from `"cm"`, to `"in"`
  /// - `"100 USD in EUR"` -> separator `" in "`, from `"USD"`, to `"EUR"`
  /// - `"10km -> mi"` -> separator `"->"`, from `"km"`, to `"mi"`
  static func split(_ input: String) -> Parts? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else { return nil }

    if let range = trimmed.range(of: "->") {
      return makeParts(
        left: String(trimmed[..<range.lowerBound]),
        right: String(trimmed[range.upperBound...])
      )
    }
    if let parts = firstValidKeywordSplit(in: trimmed, keyword: "to") {
      return parts
    }
    return firstValidKeywordSplit(in: trimmed, keyword: "in")
  }

  private static func makeParts(left: String, right: String) -> Parts? {
    let leftTrimmed = left.trimmingCharacters(in: .whitespacesAndNewlines)
    let toToken = right.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !leftTrimmed.isEmpty, !toToken.isEmpty else { return nil }
    guard let (value, fromToken) = parseValueAndUnit(leftTrimmed), !fromToken.isEmpty else {
      return nil
    }
    return Parts(value: value, fromToken: fromToken, toToken: toToken)
  }

  /// Tries every whitespace-delimited occurrence of `keyword` so ambiguous queries like
  /// `"10 in in cm"` match the separator `" in "` rather than the source unit `"in"`.
  private static func firstValidKeywordSplit(in text: String, keyword: String) -> Parts? {
    var searchStart = text.startIndex
    while searchStart < text.endIndex,
      let match = text.range(
        of: keyword, options: .caseInsensitive, range: searchStart..<text.endIndex)
    {
      let hasLeadingSpace =
        match.lowerBound > text.startIndex
        && text[text.index(before: match.lowerBound)].isWhitespace
      let hasTrailingSpace =
        match.upperBound < text.endIndex
        && text[match.upperBound].isWhitespace
      if hasLeadingSpace && hasTrailingSpace {
        let left = String(text[..<match.lowerBound])
        let right = String(text[match.upperBound...])
        if let parts = makeParts(left: left, right: right) {
          return parts
        }
      }
      searchStart = match.upperBound
    }
    return nil
  }

  private static func parseValueAndUnit(_ left: String) -> (Double, String)? {
    let chars = Array(left)
    var index = 0
    if index < chars.count && (chars[index] == "+" || chars[index] == "-") {
      index += 1
    }
    var hasDigits = false
    while index < chars.count && chars[index].isASCII && chars[index].isNumber {
      hasDigits = true
      index += 1
    }
    if index < chars.count && chars[index] == "." {
      index += 1
      while index < chars.count && chars[index].isASCII && chars[index].isNumber {
        hasDigits = true
        index += 1
      }
    }
    guard hasDigits else { return nil }

    // Optional scientific exponent (only if followed by digits, so `10 m` or `10 EUR` stays intact).
    if index < chars.count && (chars[index] == "e" || chars[index] == "E") {
      var expIdx = index + 1
      if expIdx < chars.count && (chars[expIdx] == "+" || chars[expIdx] == "-") {
        expIdx += 1
      }
      var hasExpDigits = false
      while expIdx < chars.count && chars[expIdx].isASCII && chars[expIdx].isNumber {
        hasExpDigits = true
        expIdx += 1
      }
      if hasExpDigits {
        index = expIdx
      }
    }

    let numberText = String(chars[..<index])
    guard let value = Double(numberText), value.isFinite else { return nil }
    let unitText = String(chars[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
    return (value, unitText)
  }
}
