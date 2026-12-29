import Foundation

/// Metadata for an official, checksum-pinned `whisper.cpp` GGML model hosted on Hugging Face.
public struct VoiceModelSpec: Equatable, Hashable, Sendable, Identifiable {
  public let id: String
  public let fileName: String
  public let displayName: String
  public let approximateMB: Int
  public let exactBytes: Int64
  public let sha256Hex: String
  public let downloadURL: URL

  public init(
    id: String,
    fileName: String,
    displayName: String,
    approximateMB: Int,
    exactBytes: Int64,
    sha256Hex: String,
    downloadURL: URL
  ) {
    self.id = id
    self.fileName = fileName
    self.displayName = displayName
    self.approximateMB = approximateMB
    self.exactBytes = exactBytes
    self.sha256Hex = sha256Hex
    self.downloadURL = downloadURL
  }
}

/// Official `ggerganov/whisper.cpp` GGML models pinned to their Hugging Face LFS SHA-256 digests
/// and exact byte sizes.
///
/// Checksums and sizes verified against
/// `https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main`.
public enum VoiceModelCatalog {
  public static let repositoryBaseURLString =
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/"

  public static var disclosureText: String {
    L10n.string(
      "Downloads official whisper.cpp GGML models from Hugging Face over HTTPS when you press Download. Nothing is downloaded automatically."
    )
  }

  public static let tiny = VoiceModelSpec(
    id: "tiny",
    fileName: "ggml-tiny.bin",
    displayName: "Tiny (Fastest)",
    approximateMB: 78,
    exactBytes: 77_691_713,
    sha256Hex: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21",
    downloadURL: URL(string: "\(repositoryBaseURLString)ggml-tiny.bin")!
  )

  public static let base = VoiceModelSpec(
    id: "base",
    fileName: "ggml-base.bin",
    displayName: "Base (Balanced)",
    approximateMB: 148,
    exactBytes: 147_951_465,
    sha256Hex: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe",
    downloadURL: URL(string: "\(repositoryBaseURLString)ggml-base.bin")!
  )

  public static let small = VoiceModelSpec(
    id: "small",
    fileName: "ggml-small.bin",
    displayName: "Small (Accurate)",
    approximateMB: 488,
    exactBytes: 487_601_967,
    sha256Hex: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b",
    downloadURL: URL(string: "\(repositoryBaseURLString)ggml-small.bin")!
  )

  public static let models: [VoiceModelSpec] = [tiny, base, small]

  public static func model(id: String) -> VoiceModelSpec? {
    models.first { $0.id == id }
  }

  /// Accepts only flat `.bin` filenames without path separators, traversal, or control bytes.
  public static func isValidFileName(_ fileName: String) -> Bool {
    guard !fileName.isEmpty,
      fileName.utf8.count <= 128,
      fileName.lowercased().hasSuffix(".bin"),
      fileName != ".bin",
      !fileName.hasPrefix("."),
      !fileName.contains("/"),
      !fileName.contains("\\"),
      !fileName.contains(".."),
      !fileName.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F })
    else {
      return false
    }
    return true
  }
}

/// Validates initial and redirected model download URLs strictly: HTTPS only, default port 443,
/// no embedded credentials, and host allowlisted to Hugging Face / official LFS & Xet CDN hosts.
public enum VoiceModelRedirectPolicy {
  /// Returns `true` only for HTTPS URLs without userinfo targeting an allowlisted host.
  ///
  /// Observed live redirect target for `ggerganov/whisper.cpp`: `us.aws.cdn.hf.co`.
  public static func isAllowedDownloadURL(_ url: URL) -> Bool {
    let raw = url.absoluteString
    guard !raw.isEmpty,
      !raw.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }),
      raw.lowercased().hasPrefix("https://")
    else {
      return false
    }

    // Reject backslashes in authority section to prevent parser confusion across URL stacks.
    let afterScheme = raw.dropFirst("https://".count)
    let authorityEnd =
      afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
      ?? afterScheme.endIndex
    let authority = afterScheme[..<authorityEnd]
    guard !authority.isEmpty, !authority.contains("\\"), !authority.contains("@") else {
      return false
    }

    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      components.user == nil,
      components.password == nil
    else {
      return false
    }

    if let port = components.port, port != 443 {
      return false
    }

    guard let rawHost = components.host,
      !rawHost.isEmpty,
      rawHost == url.host
    else {
      return false
    }

    return isAllowedHost(rawHost.lowercased())
  }

  public static func isAllowedHost(_ rawHost: String) -> Bool {
    let host = rawHost.lowercased()
    guard !host.isEmpty,
      host.utf8.count <= 253,
      !host.hasPrefix("."),
      !host.hasSuffix(".")
    else {
      return false
    }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2, labels.allSatisfy(isValidDNSLabel) else {
      return false
    }

    if host == "huggingface.co" {
      return true
    }

    // Allow official *.hf.co CDN / Xet bridge subdomains (e.g. us.aws.cdn.hf.co,
    // cas-bridge.xethub.hf.co, cdn-lfs.hf.co). Reject bare hf.co.
    if host.hasSuffix(".hf.co"), labels.count >= 3 {
      return true
    }

    // Allow single-label cdn-lfs*.huggingface.co hosts (e.g. cdn-lfs.huggingface.co,
    // cdn-lfs-us-1.huggingface.co) without permitting arbitrary subdomains.
    if labels.count == 3,
      labels[1] == "huggingface",
      labels[2] == "co",
      labels[0].hasPrefix("cdn-lfs")
    {
      return true
    }

    return false
  }

  private static func isValidDNSLabel(_ label: Substring) -> Bool {
    guard !label.isEmpty, label.utf8.count <= 63 else { return false }
    guard let first = label.utf8.first, let last = label.utf8.last else { return false }
    guard isASCIIAlphaNumeric(first), isASCIIAlphaNumeric(last) else { return false }
    return label.utf8.allSatisfy { isASCIIAlphaNumeric($0) || $0 == UInt8(ascii: "-") }
  }

  private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }
}
