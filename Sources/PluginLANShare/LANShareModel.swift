import Foundation
import NotchPluginSDK
import Observation

public struct LANSharePreferences: Codable, Equatable, Sendable {
  public static let defaultTimeoutMinutes = 5
  public static let minimumTimeoutMinutes = 1
  public static let maximumTimeoutMinutes = 60
  public static let allowedTimeoutOptions = [1, 5, 10, 15, 30, 60]

  public var timeoutMinutes: Int
  public var expireAfterSingleDownload: Bool

  public init(
    timeoutMinutes: Int = Self.defaultTimeoutMinutes,
    expireAfterSingleDownload: Bool = true
  ) {
    self.timeoutMinutes = Self.clampTimeout(timeoutMinutes)
    self.expireAfterSingleDownload = expireAfterSingleDownload
  }

  public static func clampTimeout(_ value: Int) -> Int {
    min(max(value, minimumTimeoutMinutes), maximumTimeoutMinutes)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let rawTimeout =
      try container.decodeIfPresent(Int.self, forKey: .timeoutMinutes)
      ?? Self.defaultTimeoutMinutes
    let expire =
      try container.decodeIfPresent(Bool.self, forKey: .expireAfterSingleDownload) ?? true
    self.init(timeoutMinutes: rawTimeout, expireAfterSingleDownload: expire)
  }
}

public struct LANShareSessionSummary: Equatable, Sendable {
  public let sessionID: UUID
  public let displayName: String
  public let byteCount: Int64
  public let interfaceName: String
  public let ipAddress: String
  public let startedAt: Date
  public let expiresAt: Date

  public init(
    sessionID: UUID,
    displayName: String,
    byteCount: Int64,
    interfaceName: String,
    ipAddress: String,
    startedAt: Date,
    expiresAt: Date
  ) {
    self.sessionID = sessionID
    self.displayName = displayName
    self.byteCount = byteCount
    self.interfaceName = interfaceName
    self.ipAddress = ipAddress
    self.startedAt = startedAt
    self.expiresAt = expiresAt
  }
}

public enum LANShareState: Equatable, Sendable {
  case idle
  case starting(session: LANShareSessionSummary)
  case sharing(
    session: LANShareSessionSummary,
    url: URL,
    qrPNGData: Data?,
    downloadCount: Int
  )
}

public enum LANShareStopReason: Equatable, Sendable {
  case userCancelled
  case expiredByTimeout
  case completedSingleDownload
  case replacedByNewShare
  case listenerFailed(String)
  case pluginStopped
}

/// Manages temporary local Wi-Fi file-sharing sessions with strict lifecycle cleanup.
@MainActor
@Observable
public final class LANShareModel {
  static let activityKey = "active-share"
  static let stopCommandKey = "stop"
  private static let preferencesKey = "preferences"

  public private(set) var state: LANShareState = .idle
  public private(set) var preferences: LANSharePreferences
  public private(set) var notice: String?
  public private(set) var didCopyURL = false

  private let context: PluginContext
  private let services: LANShareServices
  private var server: (any LANShareServer)?
  private var activeFileHandle: LANShareFileHandle?
  private var activeSession: LANShareSessionSummary?
  private var activeToken: String?
  private var expiryTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var isStopped = false

  public init(context: PluginContext, services: LANShareServices) {
    self.context = context
    self.services = services
    let loaded =
      context.preference(LANSharePreferences.self, forKey: Self.preferencesKey)
      ?? LANSharePreferences()
    self.preferences = LANSharePreferences(
      timeoutMinutes: loaded.timeoutMinutes,
      expireAfterSingleDownload: loaded.expireAfterSingleDownload
    )
    // Zero sockets, zero listeners, zero timers, zero address queries, and zero prompts at start().
  }

  public var isActive: Bool {
    switch state {
    case .idle:
      return false
    case .starting, .sharing:
      return true
    }
  }

  public func setTimeoutMinutes(_ minutes: Int) {
    guard !isStopped else { return }
    let clamped = LANSharePreferences.clampTimeout(minutes)
    preferences.timeoutMinutes = clamped
    try? context.setPreference(preferences, forKey: Self.preferencesKey)
  }

  public func setExpireAfterSingleDownload(_ enabled: Bool) {
    guard !isStopped else { return }
    preferences.expireAfterSingleDownload = enabled
    try? context.setPreference(preferences, forKey: Self.preferencesKey)
  }

  public func dismissNotice() {
    notice = nil
  }

  public func receiveDroppedFiles(_ urls: [URL]) {
    guard !isStopped else { return }
    guard urls.count == 1, let url = urls.first else {
      notice = L10n.string("Drop a single regular file to share on local Wi-Fi.")
      return
    }
    guard url.isFileURL else {
      notice = L10n.string("Only local files can be shared.")
      return
    }

    // Validate the new drop before tearing down any active session so an accidental invalid drop
    // never kills an in-progress download.
    let fileHandle: LANShareFileHandle
    do {
      fileHandle = try services.fileOpener.openPinnedRegularFile(at: url)
    } catch let error as LANShareFileError {
      notice = Self.describe(error)
      return
    } catch {
      notice = L10n.string("Could not open the dropped file.")
      return
    }

    guard
      let address = LANShareAddressSelector.selectBest(
        from: services.addressProvider.availableAddresses())
    else {
      fileHandle.close()
      notice = L10n.string("No active Wi-Fi or LAN IPv4 address found.")
      return
    }

    let token: String
    do {
      token = try services.tokenGenerator()
      guard LANShareToken.isValidFormat(token) else {
        fileHandle.close()
        notice = L10n.string("Could not generate a secure share token.")
        return
      }
    } catch {
      fileHandle.close()
      notice = L10n.string("Could not generate a secure share token.")
      return
    }

    // Synchronously stop any previous share before starting the new one.
    if activeSession != nil || server != nil {
      stopSharing(reason: .replacedByNewShare, preserveNotice: true)
    }

    let sessionID = UUID()
    generation &+= 1
    let currentGeneration = generation

    let startedAt = services.clock.now()
    let timeoutDuration = Duration.seconds(Int64(preferences.timeoutMinutes) * 60)
    let expiresAt = startedAt.addingTimeInterval(TimeInterval(preferences.timeoutMinutes * 60))
    let sanitizedDisplay = LANShareHeaderSanitizer.sanitizeFilename(fileHandle.displayName)

    let session = LANShareSessionSummary(
      sessionID: sessionID,
      displayName: sanitizedDisplay,
      byteCount: fileHandle.byteCount,
      interfaceName: address.interfaceName,
      ipAddress: address.ipAddress,
      startedAt: startedAt,
      expiresAt: expiresAt
    )

    let newServer = services.serverFactory()
    let config = LANShareServerSessionConfig(
      sessionID: sessionID,
      bindAddress: address.ipAddress,
      token: token,
      filename: fileHandle.displayName,
      byteCount: fileHandle.byteCount,
      fileHandle: fileHandle
    )

    do {
      try newServer.start(config: config) { [weak self] event in
        self?.handleServerEvent(event, generation: currentGeneration)
      }
    } catch {
      newServer.stop()
      fileHandle.close()
      notice = L10n.string("Could not start the local sharing server.")
      return
    }

    server = newServer
    activeFileHandle = fileHandle
    activeSession = session
    activeToken = token
    didCopyURL = false
    notice = nil
    state = .starting(session: session)
    context.setCommands([
      PluginCommand(
        key: Self.stopCommandKey,
        title: L10n.string("Stop LAN Share"),
        systemImage: "stop.circle"
      ) { [weak self] in
        self?.stopSharing(reason: .userCancelled)
      }
    ])

    let clock = services.clock
    expiryTask = context.run { [weak self] in
      do {
        try await clock.sleep(for: timeoutDuration)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.handleExpiry(sessionID: sessionID, generation: currentGeneration)
    }
  }

  public func copyURL() {
    guard !isStopped, case .sharing(_, let url, _, _) = state else { return }
    services.copyToClipboard(url.absoluteString)
    didCopyURL = true
  }

  public func stopSharing(reason: LANShareStopReason = .userCancelled) {
    stopSharing(reason: reason, preserveNotice: false)
  }

  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    stopSharing(reason: .pluginStopped, preserveNotice: true)
  }

  private func stopSharing(reason: LANShareStopReason, preserveNotice: Bool) {
    generation &+= 1

    expiryTask?.cancel()
    expiryTask = nil

    let currentServer = server
    server = nil
    currentServer?.stop()

    let currentHandle = activeFileHandle
    activeFileHandle = nil
    currentHandle?.close()

    activeSession = nil
    activeToken = nil
    didCopyURL = false
    state = .idle

    context.endActivity(key: Self.activityKey)
    context.setCommands([])

    if !preserveNotice {
      notice = Self.noticeMessage(for: reason)
    }
  }

  private func handleServerEvent(_ event: LANShareServerEvent, generation eventGeneration: UInt64) {
    guard !isStopped, eventGeneration == generation, let session = activeSession else { return }

    switch event {
    case .ready(let sessionID, let port):
      guard sessionID == session.sessionID, let token = activeToken else { return }
      guard let url = Self.buildShareURL(ipAddress: session.ipAddress, port: port, token: token)
      else {
        stopSharing(reason: .listenerFailed(L10n.string("Invalid listener address or port.")))
        return
      }
      let qrData = services.qrRenderer.renderPNG(for: url.absoluteString)
      state = .sharing(session: session, url: url, qrPNGData: qrData, downloadCount: 0)
      publishActiveActivity(for: session)

    case .downloadCompleted(let sessionID):
      guard sessionID == session.sessionID else { return }
      guard case .sharing(let current, let url, let qrData, let count) = state else { return }
      let nextCount = count + 1
      if preferences.expireAfterSingleDownload {
        stopSharing(reason: .completedSingleDownload)
      } else {
        state = .sharing(session: current, url: url, qrPNGData: qrData, downloadCount: nextCount)
      }

    case .listenerFailed(let sessionID, let reason):
      guard sessionID == session.sessionID else { return }
      stopSharing(reason: .listenerFailed(reason))
    }
  }

  private func handleExpiry(sessionID: UUID, generation taskGeneration: UInt64) {
    guard !isStopped, taskGeneration == generation, activeSession?.sessionID == sessionID else {
      return
    }
    stopSharing(reason: .expiredByTimeout)
  }

  private func publishActiveActivity(for session: LANShareSessionSummary) {
    let range = min(session.startedAt, session.expiresAt)...session.expiresAt
    let activity = LiveActivity(
      key: Self.activityKey,
      title: session.displayName,
      systemImage: "qrcode",
      content: .countdown(range),
      priority: .standard,
      action: LiveActivity.Action(title: L10n.string("Stop"), commandKey: Self.stopCommandKey)
    )
    context.publish(activity)
  }

  private static func buildShareURL(ipAddress: String, port: UInt16, token: String) -> URL? {
    guard port > 0, LANShareAddressSelector.isUsableBindAddress(ipAddress),
      LANShareToken.isValidFormat(token)
    else {
      return nil
    }
    var components = URLComponents()
    components.scheme = "http"
    components.host = ipAddress
    components.port = Int(port)
    components.path = "\(LANShareRouter.routePrefix)\(token)"
    return components.url
  }

  private static func describe(_ error: LANShareFileError) -> String {
    switch error {
    case .notAFileURL:
      return L10n.string("Only local files can be shared.")
    case .emptyPath, .containsNul:
      return L10n.string("The dropped file path is invalid.")
    case .notFound:
      return L10n.string("The dropped file could not be found.")
    case .symlinkRefused:
      return L10n.string("Symbolic links cannot be shared.")
    case .notRegularFile:
      return L10n.string(
        "Only regular files can be shared (folders and special files are rejected).")
    case .permissionDenied:
      return L10n.string("Permission denied when opening the dropped file.")
    case .invalidFileSize, .statFailed, .openFailed, .readFailed, .truncated, .closed:
      return L10n.string("Could not read the dropped file.")
    }
  }

  private static func noticeMessage(for reason: LANShareStopReason) -> String? {
    switch reason {
    case .userCancelled:
      return L10n.string("Sharing stopped.")
    case .expiredByTimeout:
      return L10n.string("Share link expired and server stopped.")
    case .completedSingleDownload:
      return L10n.string("File downloaded — server stopped.")
    case .replacedByNewShare, .pluginStopped:
      return nil
    case .listenerFailed(let detail):
      return detail.isEmpty
        ? L10n.string("Local server stopped unexpectedly.")
        : L10n.format("Server error: %@", detail)
    }
  }
}

/// Human-readable byte size formatting shared by tests and UI.
public enum LANShareByteFormat {
  public static func string(from byteCount: Int64) -> String {
    let clamped = max(0, byteCount)
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: clamped)
  }
}
