import Foundation

/// Pure Swift planner that maps staged input files to valid target formats and safe output names.
public enum ConversionPlanner {
  /// Maximum UTF-8 byte length for a sanitized output filename stem (safely under `NAME_MAX`).
  public static let maximumStemUTF8Bytes = 128

  /// Returns ordered target formats supported for a single file extension.
  public static func targets(forExtension rawExtension: String) -> [ConverterOutputFormat] {
    let canonical = ConverterFormat.canonicalExtension(for: rawExtension)
    guard let kind = ConverterFormat.mediaKind(forExtension: canonical) else { return [] }

    switch kind {
    case .image:
      return [.png, .jpg, .heic, .webp].filter { $0.fileExtension != canonical }
    case .video:
      return [.mp4, .gif, .m4a, .mp3].filter { $0.fileExtension != canonical }
    case .animatedImage:
      return [.mp4, .png, .jpg, .heic, .webp]
    case .audio:
      return [.m4a, .mp3].filter { $0.fileExtension != canonical }
    case .document:
      switch canonical {
      case "pdf":
        return [.txt]
      case "txt", "md":
        return [.pdf]
      case "rtf":
        return [.pdf, .txt]
      default:
        return []
      }
    }
  }

  /// Returns target formats supported for a single URL, or empty if unsupported/directory.
  public static func targets(for url: URL) -> [ConverterOutputFormat] {
    guard ConverterFormat.isSupportedInput(url) else { return [] }
    return targets(forExtension: url.pathExtension)
  }

  /// Returns target formats valid for EVERY input in `extensions`, preserving deterministic order.
  public static func commonTargets(forExtensions extensions: [String]) -> [ConverterOutputFormat] {
    guard let first = extensions.first else { return [] }
    var common = targets(forExtension: first)
    for ext in extensions.dropFirst() {
      let allowed = Set(targets(forExtension: ext))
      common.removeAll { !allowed.contains($0) }
      if common.isEmpty { return [] }
    }
    return common
  }

  /// Returns target formats valid for EVERY input URL.
  public static func commonTargets(for urls: [URL]) -> [ConverterOutputFormat] {
    commonTargets(forExtensions: urls.map(\.pathExtension))
  }

  /// Chooses the best initial target format given the current host capabilities.
  public static func preferredTarget(
    from targets: [ConverterOutputFormat],
    capabilities: ConversionCapabilities
  ) -> ConverterOutputFormat? {
    targets.first { capabilities.isAvailable($0) } ?? targets.first
  }

  /// Validates that converting `rawExtension` to `target` is allowed.
  public static func canConvert(extension rawExtension: String, to target: ConverterOutputFormat)
    -> Bool
  {
    targets(forExtension: rawExtension).contains(target)
  }

  /// Sanitizes an input filename into a safe output filename with the target extension.
  ///
  /// Strips path separators, colons, NUL/control characters, leading dots/hyphens, and clamps
  /// UTF-8 byte length so the resulting name cannot escape its directory or exceed `NAME_MAX`.
  public static func outputFileName(for inputName: String, target: ConverterOutputFormat) -> String
  {
    let rawStem = stripExtension(from: inputName)
    let stem = sanitizeStem(rawStem)
    return "\(stem).\(target.fileExtension)"
  }

  /// Strips the final `.ext` consistently across macOS and Linux.
  private static func stripExtension(from fileName: String) -> String {
    let base = lastComponent(of: fileName)
    guard let dot = base.lastIndex(of: "."), dot != base.startIndex else {
      return base
    }
    return String(base[..<dot])
  }

  /// Extracts the trailing component across both `/` and `\` separators.
  private static func lastComponent(of value: String) -> String {
    value.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
  }

  /// Produces a safe non-empty filename stem bounded to `maximumStemUTF8Bytes`.
  public static func sanitizeStem(_ raw: String) -> String {
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(min(raw.unicodeScalars.count, maximumStemUTF8Bytes))
    var byteCount = 0

    for scalar in raw.unicodeScalars {
      // Drop control characters (including NUL) and path/volume separators.
      if scalar.value < 0x20 || scalar.value == 0x7F { continue }
      if scalar == "/" || scalar == "\\" || scalar == ":" { continue }

      let encodedLength = scalar.utf8.count
      if byteCount + encodedLength > maximumStemUTF8Bytes { break }
      scalars.append(scalar)
      byteCount += encodedLength
    }

    var cleaned = String(String.UnicodeScalarView(scalars))
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // Strip leading dots and hyphens so outputs are neither hidden files, `.`/`..`, nor CLI flags.
    while let first = cleaned.first, first == "." || first == "-" || first == " " {
      cleaned.removeFirst()
    }
    while let last = cleaned.last, last == "." || last == " " {
      cleaned.removeLast()
    }

    return cleaned.isEmpty ? "converted" : cleaned
  }
}
