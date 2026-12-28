import Foundation
import Observation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Manages on-demand `whisper.cpp` GGML model downloads, streaming SHA-256 verification, private
/// permissions (`0700` directory, `0600` model files), symlink-safe selection, and deletion.
///
/// Performs zero network access and creates no directories during initialization.
@Observable
@MainActor
public final class VoiceModelManager {
  public let catalog: [VoiceModelSpec]
  public let modelsDirectory: URL

  private(set) var states: [String: VoiceModelState] = [:]
  private(set) var activeModelID: String?

  @ObservationIgnored private let downloader: any VoiceModelDownloader
  @ObservationIgnored private var onSelectModel: (@MainActor (String) -> Void)?
  @ObservationIgnored private var onClearModelPath: (@MainActor () -> Void)?
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var activeDownloadTask: Task<Void, Never>?
  @ObservationIgnored private var activePartURL: URL?

  public nonisolated static func defaultModelsDirectory() -> URL {
    let appSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support", isDirectory: true)
    return
      appSupport
      .appendingPathComponent("NotchHub", isDirectory: true)
      .appendingPathComponent("VoiceModels", isDirectory: true)
  }

  public init(
    catalog: [VoiceModelSpec] = VoiceModelCatalog.models,
    modelsDirectory: URL = VoiceModelManager.defaultModelsDirectory(),
    downloader: any VoiceModelDownloader = NoOpVoiceModelDownloader(),
    onSelectModel: (@MainActor (String) -> Void)? = nil,
    onClearModelPath: (@MainActor () -> Void)? = nil
  ) {
    self.catalog = catalog
    self.modelsDirectory = modelsDirectory
    self.downloader = downloader
    self.onSelectModel = onSelectModel
    self.onClearModelPath = onClearModelPath
    refreshInstalledStates()
  }

  func bind(
    onSelectModel: @escaping @MainActor (String) -> Void,
    onClearModelPath: @escaping @MainActor () -> Void
  ) {
    guard !isStopped else { return }
    self.onSelectModel = onSelectModel
    self.onClearModelPath = onClearModelPath
  }

  public func state(for model: VoiceModelSpec) -> VoiceModelState {
    states[model.id] ?? .idle
  }

  public var isBusy: Bool {
    activeModelID != nil
  }

  /// Checks whether `currentModelPath` points at `model` inside `modelsDirectory`.
  public func isSelected(_ model: VoiceModelSpec, currentModelPath: String) -> Bool {
    let trimmed = currentModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, VoiceModelCatalog.isValidFileName(model.fileName) else { return false }
    let candidate = modelsDirectory.appendingPathComponent(model.fileName, isDirectory: false).path
    if trimmed == candidate { return true }
    guard let dirReal = resolveRealPath(modelsDirectory.path) else { return false }
    let expectedReal = "\(dirReal)/\(model.fileName)"
    if trimmed == expectedReal { return true }
    if let currentReal = resolveRealPath(trimmed), currentReal == expectedReal { return true }
    return false
  }

  /// Refreshes local installed status without creating any directory or touching the network.
  public func refreshInstalledStates() {
    for model in catalog {
      if activeModelID == model.id { continue }
      if (try? verifiedInstalledRealPath(for: model)) != nil {
        states[model.id] = .installed
      } else if case .failed = states[model.id] {
        continue
      } else {
        states[model.id] = .idle
      }
    }
  }

  /// Starts an explicit user-triggered download into `<fileName>.part`, verifies exact byte size
  /// and streaming SHA-256, sets mode `0600`, and atomically moves into `<fileName>`.
  @discardableResult
  public func download(_ model: VoiceModelSpec) -> Task<Void, Never>? {
    guard !isStopped, activeModelID == nil else { return nil }
    guard catalog.contains(where: { $0.id == model.id }),
      VoiceModelCatalog.isValidFileName(model.fileName)
    else {
      states[model.id] = .failed(VoiceModelError.invalidFileName.userMessage)
      return nil
    }
    guard VoiceModelRedirectPolicy.isAllowedDownloadURL(model.downloadURL) else {
      states[model.id] = .failed(VoiceModelError.invalidURL.userMessage)
      return nil
    }

    do {
      try ensurePrivateModelsDirectory()
    } catch let error as VoiceModelError {
      states[model.id] = .failed(error.userMessage)
      return nil
    } catch {
      states[model.id] = .failed(VoiceModelError.fileIO(error.localizedDescription).userMessage)
      return nil
    }

    let partURL = modelsDirectory.appendingPathComponent(
      "\(model.fileName).part", isDirectory: false)
    let finalURL = modelsDirectory.appendingPathComponent(model.fileName, isDirectory: false)
    do {
      try removePartFileIfPresent(at: partURL)
    } catch let error as VoiceModelError {
      states[model.id] = .failed(error.userMessage)
      return nil
    } catch {
      states[model.id] = .failed(VoiceModelError.fileIO(error.localizedDescription).userMessage)
      return nil
    }

    generation += 1
    let currentGeneration = generation
    activeModelID = model.id
    activePartURL = partURL
    states[model.id] = .downloading(progress: 0, bytesReceived: 0)

    let downloader = self.downloader
    let task = Task { @MainActor [weak self] in
      var installedAtomically = false
      defer {
        if !installedAtomically {
          try? Self.unlinkNonDirectory(at: partURL.path)
        }
        if let self, self.generation == currentGeneration {
          self.activeDownloadTask = nil
          self.activeModelID = nil
          self.activePartURL = nil
        }
      }

      do {
        try await downloader.download(model, to: partURL) { [weak self] bytesReceived in
          let clamped = max(0, min(bytesReceived, model.exactBytes))
          let progress =
            model.exactBytes > 0 ? Double(clamped) / Double(model.exactBytes) : 0
          Task { @MainActor [weak self] in
            guard let self, self.isCurrent(currentGeneration),
              self.activeModelID == model.id,
              case .downloading = self.states[model.id]
            else { return }
            self.states[model.id] = .downloading(progress: progress, bytesReceived: clamped)
          }
        }

        try Task.checkCancellation()
        guard let self, self.isCurrent(currentGeneration) else { return }

        self.states[model.id] = .verifying
        try await self.verifyAndInstall(
          model: model,
          partURL: partURL,
          finalURL: finalURL,
          expectedGeneration: currentGeneration
        )
        installedAtomically = true
        if self.isCurrent(currentGeneration) {
          self.states[model.id] = .installed
        }
      } catch is CancellationError {
        try? Self.unlinkNonDirectory(at: partURL.path)
        if let self, self.isCurrent(currentGeneration) {
          self.states[model.id] = self.restoredIdleOrInstalledState(for: model)
        }
      } catch let error as VoiceModelError {
        try? Self.unlinkNonDirectory(at: partURL.path)
        if let self, self.isCurrent(currentGeneration) {
          if error == .cancelled {
            self.states[model.id] = self.restoredIdleOrInstalledState(for: model)
          } else {
            self.states[model.id] = .failed(error.userMessage)
          }
        }
      } catch {
        try? Self.unlinkNonDirectory(at: partURL.path)
        if let self, self.isCurrent(currentGeneration) {
          self.states[model.id] = .failed(
            VoiceModelError.network(error.localizedDescription).userMessage)
        }
      }
    }

    activeDownloadTask = task
    return task
  }

  /// Cancels any active download (or the specific `model`'s active download) synchronously and
  /// deletes its `.part` file immediately.
  public func cancel(_ model: VoiceModelSpec? = nil) {
    guard let currentID = activeModelID else { return }
    if let model, model.id != currentID { return }

    generation += 1
    let task = activeDownloadTask
    let partURL = activePartURL
    activeDownloadTask = nil
    activeModelID = nil
    activePartURL = nil

    task?.cancel()
    downloader.cancel(modelID: currentID)
    if let partURL {
      try? Self.unlinkNonDirectory(at: partURL.path)
    }
    if let spec = catalog.first(where: { $0.id == currentID }) {
      states[currentID] = restoredIdleOrInstalledState(for: spec)
    }
  }

  /// Selects an installed model after strict `realpath` and non-symlink regular-file checks.
  @discardableResult
  public func use(_ model: VoiceModelSpec) -> Result<String, VoiceModelError> {
    guard !isStopped else { return .failure(.cancelled) }
    do {
      let realPath = try verifiedInstalledRealPath(for: model)
      states[model.id] = .installed
      onSelectModel?(realPath)
      return .success(realPath)
    } catch let error as VoiceModelError {
      states[model.id] = .failed(error.userMessage)
      return .failure(error)
    } catch {
      let modelError = VoiceModelError.fileIO(error.localizedDescription)
      states[model.id] = .failed(modelError.userMessage)
      return .failure(modelError)
    }
  }

  /// Deletes an installed model after strict `realpath` and non-symlink regular-file checks.
  /// Clears `currentModelPath` via `onClearModelPath` when deleting the active model.
  @discardableResult
  public func delete(
    _ model: VoiceModelSpec,
    currentModelPath: String
  ) -> Result<Void, VoiceModelError> {
    guard !isStopped else { return .failure(.cancelled) }
    if activeModelID == model.id {
      cancel(model)
    }

    let realPath: String
    do {
      realPath = try containedRegularFilePath(for: model)
    } catch let error as VoiceModelError {
      states[model.id] = .failed(error.userMessage)
      return .failure(error)
    } catch {
      let modelError = VoiceModelError.fileIO(error.localizedDescription)
      states[model.id] = .failed(modelError.userMessage)
      return .failure(modelError)
    }

    let wasSelected = isSelected(model, currentModelPath: currentModelPath)
    let candidatePath = modelsDirectory.appendingPathComponent(
      model.fileName, isDirectory: false
    ).path

    guard unlink(candidatePath) == 0 else {
      let reason = String(cString: strerror(errno))
      let modelError = VoiceModelError.fileIO(reason)
      states[model.id] = .failed(modelError.userMessage)
      return .failure(modelError)
    }

    // Ensure no stale .part file remains for this model either.
    let partPath = modelsDirectory.appendingPathComponent(
      "\(model.fileName).part", isDirectory: false
    ).path
    try? Self.unlinkNonDirectory(at: partPath)

    _ = realPath
    if wasSelected {
      onClearModelPath?()
    }
    states[model.id] = .idle
    return .success(())
  }

  /// Synchronously cancels any active download task, deletes any in-flight `.part` file, and drops
  /// all future callbacks.
  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation += 1

    let task = activeDownloadTask
    let modelID = activeModelID
    let partURL = activePartURL
    activeDownloadTask = nil
    activeModelID = nil
    activePartURL = nil

    task?.cancel()
    if let modelID {
      downloader.cancel(modelID: modelID)
    }
    if let partURL {
      try? Self.unlinkNonDirectory(at: partURL.path)
    }
    onSelectModel = nil
    onClearModelPath = nil
  }

  // MARK: Private verification & containment helpers

  private struct VerifiedPartInfo: Sendable {
    let sha256Hex: String
    let bytesRead: Int64
    let device: UInt64
    let inode: UInt64
  }

  private func verifyAndInstall(
    model: VoiceModelSpec,
    partURL: URL,
    finalURL: URL,
    expectedGeneration: Int
  ) async throws {
    let expectedBytes = model.exactBytes
    let expectedSHA = model.sha256Hex.lowercased()
    let partPath = partURL.path

    // Open with O_NOFOLLOW before hashing, enforce S_ISREG and exact size, stream SHA-256 off main,
    // then fchmod(0600) on the verified descriptor before renaming atomically.
    let fd = open(partPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if fd < 0 {
      if errno == ELOOP { throw VoiceModelError.symlinkRejected }
      throw VoiceModelError.fileIO("Downloaded temporary file could not be opened.")
    }

    var fileInfo = stat()
    guard fstat(fd, &fileInfo) == 0 else {
      close(fd)
      throw VoiceModelError.fileIO("Could not inspect downloaded temporary file.")
    }
    guard (fileInfo.st_mode & S_IFMT) == S_IFREG else {
      close(fd)
      throw VoiceModelError.notRegularFile
    }
    let actualSize = Int64(fileInfo.st_size)
    guard actualSize == expectedBytes else {
      close(fd)
      throw VoiceModelError.sizeMismatch(expected: expectedBytes, actual: actualSize)
    }
    let dev = UInt64(fileInfo.st_dev)
    let ino = UInt64(fileInfo.st_ino)

    let verificationTask = Task.detached(priority: .userInitiated) {
      () throws -> VerifiedPartInfo in
      let (hex, bytesRead) = try VoiceModelSHA256.hexDigest(
        ofFileDescriptor: fd,
        maxBytes: expectedBytes,
        isCancelled: { Task.isCancelled }
      )
      return VerifiedPartInfo(sha256Hex: hex, bytesRead: bytesRead, device: dev, inode: ino)
    }

    let info: VerifiedPartInfo
    do {
      info = try await withTaskCancellationHandler {
        try await verificationTask.value
      } onCancel: {
        verificationTask.cancel()
      }
    } catch VoiceModelSHA256.DigestError.cancelled {
      close(fd)
      throw CancellationError()
    } catch VoiceModelSHA256.DigestError.fileTooLarge(let actual) {
      close(fd)
      throw VoiceModelError.sizeMismatch(expected: expectedBytes, actual: actual)
    } catch VoiceModelSHA256.DigestError.unreadableFile(let reason) {
      close(fd)
      throw VoiceModelError.fileIO(reason)
    } catch {
      close(fd)
      throw error
    }

    // Ensure stop()/cancel() did not fire while hashing off-actor, and verify bytes + digest
    // BEFORE applying 0600 or renaming.
    guard isCurrent(expectedGeneration), !Task.isCancelled else {
      close(fd)
      throw CancellationError()
    }
    guard info.bytesRead == expectedBytes else {
      close(fd)
      throw VoiceModelError.sizeMismatch(expected: expectedBytes, actual: info.bytesRead)
    }
    guard info.sha256Hex.lowercased() == expectedSHA else {
      close(fd)
      throw VoiceModelError.checksumMismatch
    }
    guard fchmod(fd, 0o600) == 0 else {
      let reason = String(cString: strerror(errno))
      close(fd)
      throw VoiceModelError.fileIO("Could not set permissions: \(reason)")
    }
    close(fd)

    // Re-check directory containment and ensure partPath still refers to the exact verified inode.
    try assertModelsDirectoryIsRealDirectory()
    var linkInfo = stat()
    guard lstat(partPath, &linkInfo) == 0 else {
      throw VoiceModelError.fileIO("Temporary file vanished before installation.")
    }
    guard (linkInfo.st_mode & S_IFMT) == S_IFREG,
      UInt64(linkInfo.st_dev) == info.device,
      UInt64(linkInfo.st_ino) == info.inode
    else {
      throw VoiceModelError.symlinkRejected
    }

    guard isCurrent(expectedGeneration), !Task.isCancelled else {
      throw CancellationError()
    }

    guard rename(partPath, finalURL.path) == 0 else {
      let reason = String(cString: strerror(errno))
      throw VoiceModelError.fileIO("Could not install model file: \(reason)")
    }
  }

  private func ensurePrivateModelsDirectory() throws {
    let dirPath = modelsDirectory.path
    var info = stat()
    if lstat(dirPath, &info) != 0 {
      if errno != ENOENT {
        throw VoiceModelError.fileIO(String(cString: strerror(errno)))
      }
      // Create missing parent directories first without altering permissions on Application Support.
      let parentURL = modelsDirectory.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: parentURL, withIntermediateDirectories: true, attributes: nil)
      if mkdir(dirPath, 0o700) != 0 && errno != EEXIST {
        throw VoiceModelError.fileIO(String(cString: strerror(errno)))
      }
    }

    try assertModelsDirectoryIsRealDirectory()

    let dirFD = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard dirFD >= 0 else {
      if errno == ELOOP { throw VoiceModelError.symlinkRejected }
      throw VoiceModelError.invalidDirectory
    }
    defer { close(dirFD) }

    guard fchmod(dirFD, 0o700) == 0 else {
      throw VoiceModelError.fileIO("Could not secure models directory permissions.")
    }
  }

  private func assertModelsDirectoryIsRealDirectory() throws {
    var info = stat()
    guard lstat(modelsDirectory.path, &info) == 0 else {
      throw VoiceModelError.invalidDirectory
    }
    guard (info.st_mode & S_IFMT) == S_IFDIR else {
      throw VoiceModelError.invalidDirectory
    }
  }

  private func containedRegularFilePath(for model: VoiceModelSpec) throws -> String {
    guard VoiceModelCatalog.isValidFileName(model.fileName) else {
      throw VoiceModelError.invalidFileName
    }
    try assertModelsDirectoryIsRealDirectory()
    guard let dirReal = resolveRealPath(modelsDirectory.path) else {
      throw VoiceModelError.invalidDirectory
    }

    let candidatePath = modelsDirectory.appendingPathComponent(
      model.fileName, isDirectory: false
    ).path
    var info = stat()
    guard lstat(candidatePath, &info) == 0 else {
      throw VoiceModelError.notInstalled
    }
    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw VoiceModelError.symlinkRejected
    }
    guard fileType == S_IFREG else {
      throw VoiceModelError.notRegularFile
    }

    guard let fileReal = resolveRealPath(candidatePath) else {
      throw VoiceModelError.pathOutsideModelsDirectory
    }
    let expectedReal = "\(dirReal)/\(model.fileName)"
    guard fileReal == expectedReal else {
      throw VoiceModelError.pathOutsideModelsDirectory
    }
    return fileReal
  }

  private func verifiedInstalledRealPath(for model: VoiceModelSpec) throws -> String {
    let realPath = try containedRegularFilePath(for: model)
    let fd = open(realPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if fd < 0 {
      if errno == ELOOP { throw VoiceModelError.symlinkRejected }
      throw VoiceModelError.notInstalled
    }
    defer { close(fd) }

    var info = stat()
    guard fstat(fd, &info) == 0 else {
      throw VoiceModelError.notInstalled
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      throw VoiceModelError.notRegularFile
    }
    guard (info.st_mode & 0o022) == 0 else {
      throw VoiceModelError.writableByOthers
    }
    guard Int64(info.st_size) == model.exactBytes else {
      throw VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: Int64(info.st_size))
    }
    return realPath
  }

  private func restoredIdleOrInstalledState(for model: VoiceModelSpec) -> VoiceModelState {
    (try? verifiedInstalledRealPath(for: model)) != nil ? .installed : .idle
  }

  private func removePartFileIfPresent(at url: URL) throws {
    try Self.unlinkNonDirectory(at: url.path)
  }

  private nonisolated static func unlinkNonDirectory(at path: String) throws {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return }
      throw VoiceModelError.fileIO(String(cString: strerror(errno)))
    }
    guard (info.st_mode & S_IFMT) != S_IFDIR else {
      throw VoiceModelError.notRegularFile
    }
    if unlink(path) != 0 && errno != ENOENT {
      throw VoiceModelError.fileIO(String(cString: strerror(errno)))
    }
  }

  private func resolveRealPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private func isCurrent(_ expected: Int) -> Bool {
    !isStopped && generation == expected
  }
}
