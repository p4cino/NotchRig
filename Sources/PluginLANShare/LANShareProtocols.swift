import Foundation

/// A candidate LAN IPv4 address bound to a local network interface.
public struct LANShareAddress: Equatable, Hashable, Sendable {
  public let interfaceName: String
  public let ipAddress: String

  public init(interfaceName: String, ipAddress: String) {
    self.interfaceName = interfaceName
    self.ipAddress = ipAddress
  }
}

/// Pure-Swift IPv4 validation and interface selection logic.
///
/// Rejects `0.0.0.0/8`, loopback (`127.0.0.0/8`), link-local (`169.254.0.0/16`), multicast
/// (`224.0.0.0/4`), and reserved (`240.0.0.0/4`) addresses, plus virtual/tunnel/peer-to-peer
/// interfaces (`lo*`, `utun*`, `tun*`, `tap*`, `awdl*`, `llw*`, `bridge*`, `gif*`, `stf*`,
/// `anpi*`, `ap*`). Prefers private RFC 1918 addresses on `en0`, then other `en*` interfaces.
public enum LANShareAddressSelector {
  private static let excludedInterfacePrefixes = [
    "lo", "utun", "tun", "tap", "awdl", "llw", "bridge", "gif", "stf", "anpi", "ap",
  ]

  public static func selectBest(from candidates: [LANShareAddress]) -> LANShareAddress? {
    let eligible = candidates.filter { address in
      guard let octets = parseIPv4Octets(address.ipAddress) else { return false }
      guard isUsableIPv4(octets) else { return false }
      return !isExcludedInterface(address.interfaceName)
    }

    return eligible.min { lhs, rhs in
      priorityRank(for: lhs) < priorityRank(for: rhs)
    }
  }

  /// Returns `true` when `ipAddress` is a syntactically valid unicast IPv4 literal outside
  /// `0.0.0.0/8`, `127.0.0.0/8`, `169.254.0.0/16`, `224.0.0.0/4`, and `240.0.0.0/4`.
  public static func isUsableBindAddress(_ ipAddress: String) -> Bool {
    guard let octets = parseIPv4Octets(ipAddress) else { return false }
    return isUsableIPv4(octets)
  }

  public static func isRFC1918(_ ipAddress: String) -> Bool {
    guard let octets = parseIPv4Octets(ipAddress) else { return false }
    return isRFC1918(octets)
  }

  private static func priorityRank(for address: LANShareAddress) -> (Int, Int, String, String) {
    let privateRank: Int
    if let octets = parseIPv4Octets(address.ipAddress), isRFC1918(octets) {
      privateRank = 0
    } else {
      privateRank = 1
    }

    let ifaceRank: Int
    if address.interfaceName == "en0" {
      ifaceRank = 0
    } else if address.interfaceName.hasPrefix("en") {
      ifaceRank = 1
    } else {
      ifaceRank = 2
    }

    return (privateRank, ifaceRank, address.interfaceName, address.ipAddress)
  }

  private static func isExcludedInterface(_ name: String) -> Bool {
    let lower = name.lowercased()
    return excludedInterfacePrefixes.contains { lower.hasPrefix($0) }
  }

  private static func parseIPv4Octets(_ ipAddress: String) -> (UInt8, UInt8, UInt8, UInt8)? {
    let parts = ipAddress.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var values: [UInt8] = []
    values.reserveCapacity(4)
    for part in parts {
      guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
      // Reject leading zeros (e.g. "010") to prevent octal ambiguity.
      if part.count > 1 && part.first == "0" { return nil }
      guard let value = UInt8(part) else { return nil }
      values.append(value)
    }
    return (values[0], values[1], values[2], values[3])
  }

  private static func isUsableIPv4(_ octets: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
    let (a, b, _, _) = octets
    if a == 0 { return false }  // 0.0.0.0/8 unspecified / this-network
    if a == 127 { return false }  // 127.0.0.0/8 loopback
    if a == 169 && b == 254 { return false }  // 169.254.0.0/16 link-local
    if a >= 224 { return false }  // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved/broadcast
    return true
  }

  private static func isRFC1918(_ octets: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
    let (a, b, _, _) = octets
    if a == 10 { return true }
    if a == 172 && (16...31).contains(b) { return true }
    if a == 192 && b == 168 { return true }
    return false
  }
}

/// Pure-Swift connection-slot tracker enforcing the concurrent connection cap deterministically.
public struct LANShareConnectionGate: Sendable {
  public let maxConcurrent: Int
  public private(set) var activeConnectionIDs: Set<UUID> = []

  public init(maxConcurrent: Int = LANShareHTTPConstants.maxConcurrentConnections) {
    self.maxConcurrent = max(0, maxConcurrent)
  }

  public var activeCount: Int { activeConnectionIDs.count }

  /// Attempts to admit `connectionID`. Returns `false` if the cap is already reached or the ID is
  /// already registered.
  public mutating func tryAcquire(_ connectionID: UUID) -> Bool {
    guard activeConnectionIDs.count < maxConcurrent else { return false }
    return activeConnectionIDs.insert(connectionID).inserted
  }

  /// Idempotently releases `connectionID`.
  public mutating func release(_ connectionID: UUID) {
    activeConnectionIDs.remove(connectionID)
  }

  /// Clears all tracked connection slots and returns the IDs that were active.
  @discardableResult
  public mutating func drainAll() -> Set<UUID> {
    let removed = activeConnectionIDs
    activeConnectionIDs.removeAll()
    return removed
  }
}

public protocol LANShareAddressProvider: Sendable {
  func availableAddresses() -> [LANShareAddress]
}

public protocol LANShareQRRenderer: Sendable {
  func renderPNG(for text: String) -> Data?
}

public struct LANShareClock: Sendable {
  public let now: @Sendable () -> Date
  public let sleep: @Sendable (Duration) async throws -> Void

  public init(
    now: @escaping @Sendable () -> Date,
    sleep: @escaping @Sendable (Duration) async throws -> Void
  ) {
    self.now = now
    self.sleep = sleep
  }

  public static let system = LANShareClock(
    now: { Date() },
    sleep: { duration in try await Task.sleep(for: duration) }
  )
}

public struct LANShareServerSessionConfig: Sendable {
  public let sessionID: UUID
  public let bindAddress: String
  public let token: String
  public let filename: String
  public let byteCount: Int64
  public let fileHandle: LANShareFileHandle
  public let maxConcurrentConnections: Int
  public let maxHeaderBytes: Int
  public let requestReadTimeout: Duration
  public let writeStallTimeout: Duration
  public let chunkSizeBytes: Int

  public init(
    sessionID: UUID,
    bindAddress: String,
    token: String,
    filename: String,
    byteCount: Int64,
    fileHandle: LANShareFileHandle,
    maxConcurrentConnections: Int = LANShareHTTPConstants.maxConcurrentConnections,
    maxHeaderBytes: Int = LANShareHTTPConstants.maxHeaderBytes,
    requestReadTimeout: Duration = LANShareHTTPConstants.requestReadTimeout,
    writeStallTimeout: Duration = LANShareHTTPConstants.writeStallTimeout,
    chunkSizeBytes: Int = LANShareHTTPConstants.chunkSizeBytes
  ) {
    self.sessionID = sessionID
    self.bindAddress = bindAddress
    self.token = token
    self.filename = filename
    self.byteCount = byteCount
    self.fileHandle = fileHandle
    self.maxConcurrentConnections = maxConcurrentConnections
    self.maxHeaderBytes = maxHeaderBytes
    self.requestReadTimeout = requestReadTimeout
    self.writeStallTimeout = writeStallTimeout
    self.chunkSizeBytes = chunkSizeBytes
  }
}

public enum LANShareServerEvent: Equatable, Sendable {
  case ready(sessionID: UUID, port: UInt16)
  /// Emitted ONLY after a full `GET` transfer sends all `byteCount` bytes and completes without
  /// error or cancellation (never for `HEAD` and never for partial/aborted transfers).
  case downloadCompleted(sessionID: UUID)
  case listenerFailed(sessionID: UUID, reason: String)
}

@MainActor
public protocol LANShareServer: AnyObject {
  func start(
    config: LANShareServerSessionConfig,
    onEvent: @escaping @MainActor @Sendable (LANShareServerEvent) -> Void
  ) throws

  /// Synchronously cancels the active listener, closes all active connections, and prevents any
  /// further callbacks for the stopped session.
  func stop()
}

/// Injectable platform dependencies for `LANSharePlugin` and `LANShareModel`.
public struct LANShareServices: Sendable {
  public let serverFactory: @MainActor @Sendable () -> any LANShareServer
  public let addressProvider: any LANShareAddressProvider
  public let qrRenderer: any LANShareQRRenderer
  public let fileOpener: any LANShareFileOpener
  public let tokenGenerator: @Sendable () throws -> String
  public let clock: LANShareClock
  public let copyToClipboard: @MainActor @Sendable (String) -> Void

  public init(
    serverFactory: @escaping @MainActor @Sendable () -> any LANShareServer,
    addressProvider: any LANShareAddressProvider,
    qrRenderer: any LANShareQRRenderer,
    fileOpener: any LANShareFileOpener = SystemLANShareFileOpener(),
    tokenGenerator: @escaping @Sendable () throws -> String = { try LANShareToken.generate() },
    clock: LANShareClock = .system,
    copyToClipboard: @escaping @MainActor @Sendable (String) -> Void
  ) {
    self.serverFactory = serverFactory
    self.addressProvider = addressProvider
    self.qrRenderer = qrRenderer
    self.fileOpener = fileOpener
    self.tokenGenerator = tokenGenerator
    self.clock = clock
    self.copyToClipboard = copyToClipboard
  }
}
