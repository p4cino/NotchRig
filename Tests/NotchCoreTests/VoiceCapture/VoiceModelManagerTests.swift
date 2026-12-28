import Foundation
import NotchPluginSDK
import Synchronization
import Testing

@testable import PluginVoiceCapture

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

private final class FakeVoiceModelDownloader: VoiceModelDownloader, Sendable {
  struct State {
    var downloadCalls = 0
    var cancelCalls = 0
    var cancelledModelIDs: [String] = []
    var payload: Data?
    var errorToThrow: (any Error)?
    var holdUntilReleased = false
    var writePartialBeforeHold: Data?
    var partURLSeen: URL?
    var startedContinuation: CheckedContinuation<Void, Never>?
    var releaseContinuation: CheckedContinuation<Void, any Error>?
  }

  let state = Mutex(State())

  func download(
    _ model: VoiceModelSpec,
    to destinationPartURL: URL,
    onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
  ) async throws {
    let (payload, errorToThrow, hold, partial) = state.withLock { s in
      s.downloadCalls += 1
      s.partURLSeen = destinationPartURL
      return (s.payload, s.errorToThrow, s.holdUntilReleased, s.writePartialBeforeHold)
    }

    if let partial {
      try partial.write(to: destinationPartURL)
      onProgress(Int64(partial.count))
    }

    if hold {
      let starter = state.withLock { s -> CheckedContinuation<Void, Never>? in
        let c = s.startedContinuation
        s.startedContinuation = nil
        return c
      }
      starter?.resume()

      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, any Error>) in
          let alreadyCancelled = state.withLock { s -> Bool in
            if s.cancelCalls > 0 || Task.isCancelled { return true }
            s.releaseContinuation = continuation
            return false
          }
          if alreadyCancelled {
            continuation.resume(throwing: CancellationError())
          }
        }
      } onCancel: {
        let cont = state.withLock { s -> CheckedContinuation<Void, any Error>? in
          let c = s.releaseContinuation
          s.releaseContinuation = nil
          return c
        }
        cont?.resume(throwing: CancellationError())
      }
    }

    if let errorToThrow {
      throw errorToThrow
    }

    if let payload {
      try payload.write(to: destinationPartURL)
      let half = Int64(payload.count / 2)
      if half > 0 {
        onProgress(half)
      }
      onProgress(Int64(payload.count))
    }
  }

  func cancel(modelID: String) {
    let cont = state.withLock { s -> CheckedContinuation<Void, any Error>? in
      s.cancelCalls += 1
      s.cancelledModelIDs.append(modelID)
      let c = s.releaseContinuation
      s.releaseContinuation = nil
      return c
    }
    cont?.resume(throwing: CancellationError())
  }

  func waitUntilStarted() async {
    await withCheckedContinuation { continuation in
      let alreadyStarted = state.withLock { s -> Bool in
        if s.downloadCalls > 0 { return true }
        s.startedContinuation = continuation
        return false
      }
      if alreadyStarted {
        continuation.resume()
      }
    }
  }

  func release(error: (any Error)? = nil) {
    let cont = state.withLock { s -> CheckedContinuation<Void, any Error>? in
      let c = s.releaseContinuation
      s.releaseContinuation = nil
      return c
    }
    if let error {
      cont?.resume(throwing: error)
    } else {
      cont?.resume()
    }
  }
}

private func makeTempDir() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
    "voice-models-test-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

private func failure(of result: Result<Void, VoiceModelError>) -> VoiceModelError? {
  if case .failure(let error) = result { return error }
  return nil
}

private func makeSpec(
  id: String = "tiny-test",
  fileName: String = "ggml-tiny-test.bin",
  payload: Data,
  sha256Hex: String? = nil,
  exactBytes: Int64? = nil
) -> VoiceModelSpec {
  VoiceModelSpec(
    id: id,
    fileName: fileName,
    displayName: "Tiny Test",
    approximateMB: 1,
    exactBytes: exactBytes ?? Int64(payload.count),
    sha256Hex: sha256Hex ?? VoiceModelSHA256.hexDigest(of: payload),
    downloadURL: URL(
      string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!
  )
}

@MainActor
struct VoiceModelManagerTests {
  // MARK: Catalog & Redirect Policy

  @Test func catalogPinsRealUniqueLowercaseSHA256AndHTTPSURLs() {
    let models = VoiceModelCatalog.models
    #expect(models.count == 3)
    #expect(Set(models.map(\.id)).count == 3)
    #expect(Set(models.map(\.fileName)).count == 3)
    #expect(Set(models.map(\.sha256Hex)).count == 3)

    let hexChars = Set("0123456789abcdef")
    for spec in models {
      #expect(spec.sha256Hex.count == 64)
      #expect(spec.sha256Hex.allSatisfy { hexChars.contains($0) })
      #expect(spec.exactBytes > 0)
      #expect(spec.approximateMB > 0)
      #expect(VoiceModelCatalog.isValidFileName(spec.fileName))
      #expect(
        spec.downloadURL.absoluteString
          == "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(spec.fileName)"
      )
      #expect(VoiceModelRedirectPolicy.isAllowedDownloadURL(spec.downloadURL))
    }

    #expect(
      VoiceModelCatalog.tiny.sha256Hex
        == "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"
    )
    #expect(VoiceModelCatalog.tiny.exactBytes == 77_691_713)
    #expect(
      VoiceModelCatalog.base.sha256Hex
        == "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
    )
    #expect(VoiceModelCatalog.base.exactBytes == 147_951_465)
    #expect(
      VoiceModelCatalog.small.sha256Hex
        == "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
    )
    #expect(VoiceModelCatalog.small.exactBytes == 487_601_967)
    #expect(
      VoiceModelCatalog.disclosureText
        == "Downloads official whisper.cpp GGML models from Hugging Face over HTTPS when you press Download. Nothing is downloaded automatically."
    )

    #expect(!VoiceModelCatalog.isValidFileName("../ggml-tiny.bin"))
    #expect(!VoiceModelCatalog.isValidFileName("sub/ggml-tiny.bin"))
    #expect(!VoiceModelCatalog.isValidFileName("sub\\ggml-tiny.bin"))
    #expect(!VoiceModelCatalog.isValidFileName(".hidden.bin"))
    #expect(!VoiceModelCatalog.isValidFileName("ggml-tiny.txt"))
    #expect(!VoiceModelCatalog.isValidFileName(".bin"))
    #expect(!VoiceModelCatalog.isValidFileName("ggml-tiny.bin\0.txt"))
  }

  @Test func sha256MatchesFIPS180_4VectorsAndStreamingMultiChunkFD() throws {
    let vectors: [(Data, String)] = [
      (Data(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
      (Data("abc".utf8), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
      (
        Data(repeating: 0x61, count: 55),
        "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
      ),
      (
        Data(repeating: 0x61, count: 56),
        "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
      ),
      (
        Data(repeating: 0x61, count: 64),
        "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
      ),
    ]
    for (input, expected) in vectors {
      #expect(VoiceModelSHA256.hexDigest(of: input) == expected)
    }

    // Multi-block file (> 2 * 64 KiB chunk size) streamed via file descriptor.
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let largePayload = Data(repeating: 0x5A, count: 150_000)
    let fileURL = dir.appendingPathComponent("multi.bin")
    try largePayload.write(to: fileURL)

    let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    #expect(fd >= 0)
    defer { close(fd) }

    let (hex, bytesRead) = try VoiceModelSHA256.hexDigest(
      ofFileDescriptor: fd, maxBytes: Int64(largePayload.count))
    #expect(bytesRead == Int64(largePayload.count))
    #expect(hex == VoiceModelSHA256.hexDigest(of: largePayload))

    #expect(throws: VoiceModelSHA256.DigestError.fileTooLarge(Int64(VoiceModelSHA256.chunkSize))) {
      _ = try VoiceModelSHA256.hexDigest(ofFileDescriptor: fd, maxBytes: 100)
    }
  }

  @Test func redirectPolicyAllowsOnlyAllowlistedHTTPSHostsWithoutUserinfo() {
    let allowed = [
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin",
      "https://huggingface.co:443/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin",
      "https://us.aws.cdn.hf.co/xet-bridge-us/abc/def",
      "https://cas-bridge.xethub.hf.co/foo",
      "https://eu-1.xethub.hf.co/bar",
      "https://cdn-lfs.hf.co/object/123",
      "https://cdn-lfs-us-1.huggingface.co/repos/xyz",
      "https://cdn-lfs.huggingface.co/repos/xyz",
    ]
    for raw in allowed {
      let url = URL(string: raw)!
      #expect(VoiceModelRedirectPolicy.isAllowedDownloadURL(url), "Expected allow: \(raw)")
    }

    let rejected = [
      "http://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin",
      "http://us.aws.cdn.hf.co/xet-bridge-us/abc",
      "https://huggingface.co.evil.com/ggml-tiny.bin",
      "https://evilhuggingface.co/ggml-tiny.bin",
      "https://evil.hf.co.attacker.com/ggml-tiny.bin",
      "https://hf.co/ggml-tiny.bin",
      "https://cdn-lfs.evil.huggingface.co/ggml-tiny.bin",
      "https://user:pass@huggingface.co/ggml-tiny.bin",
      "https://user@us.aws.cdn.hf.co/ggml-tiny.bin",
      "https://@huggingface.co/ggml-tiny.bin",
      "https://huggingface.co:8443/ggml-tiny.bin",
      "https://.hf.co/ggml-tiny.bin",
      "https://huggingface.co./ggml-tiny.bin",
      "https://example.com/ggml-tiny.bin",
      "file:///etc/passwd",
      "ftp://huggingface.co/ggml-tiny.bin",
    ]
    for raw in rejected {
      let url = URL(string: raw)!
      #expect(!VoiceModelRedirectPolicy.isAllowedDownloadURL(url), "Expected reject: \(raw)")
    }
    if let backslashURL = URL(string: "https://huggingface.co\\@evil.com/file") {
      #expect(!VoiceModelRedirectPolicy.isAllowedDownloadURL(backslashURL))
    }
  }

  // MARK: Download, Verification, Selection, Deletion & Teardown

  @Test func zeroNetworkOrDirectoryCreationAtModelStart() throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let downloader = FakeVoiceModelDownloader()

    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    let model = VoiceCaptureModel(
      context: context,
      transcriber: VoiceCaptureFakeTranscriber(),
      intentParser: VoiceCaptureFakeParser(),
      permissions: VoiceCaptureFakePermissions(),
      eventKit: VoiceCaptureFakeEventKit(),
      dispatcher: VoiceCaptureDispatchRecorder().dispatcher,
      hotkey: VoiceCaptureFakeHotkey(),
      time: VoiceCaptureClock().timeSource,
      modelDownloader: downloader,
      modelsDirectory: modelsDir
    )
    defer { model.stop() }

    #expect(downloader.state.withLock { $0.downloadCalls } == 0)
    #expect(!FileManager.default.fileExists(atPath: modelsDir.path))
  }

  @Test func downloadHappyPathCreates0700Dir0600ModelAndInstallsAtomically() async throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let payload = Data("official-whisper-model-bytes-test-payload".utf8)
    let spec = makeSpec(payload: payload)
    let downloader = FakeVoiceModelDownloader()
    downloader.state.withLock { $0.payload = payload }

    var selectedPath: String?
    let manager = VoiceModelManager(
      catalog: [spec],
      modelsDirectory: modelsDir,
      downloader: downloader,
      onSelectModel: { selectedPath = $0 }
    )

    let task = manager.download(spec)
    #expect(task != nil)
    await task?.value

    #expect(manager.state(for: spec) == .installed)
    #expect(!manager.isBusy)

    let partURL = modelsDir.appendingPathComponent("\(spec.fileName).part")
    let finalURL = modelsDir.appendingPathComponent(spec.fileName)
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(FileManager.default.fileExists(atPath: finalURL.path))
    #expect(downloader.state.withLock { $0.partURLSeen } == partURL)
    #expect(try Data(contentsOf: finalURL) == payload)

    var dirStat = stat()
    #expect(stat(modelsDir.path, &dirStat) == 0)
    #expect((dirStat.st_mode & 0o777) == 0o700)

    var fileStat = stat()
    #expect(stat(finalURL.path, &fileStat) == 0)
    #expect((fileStat.st_mode & 0o777) == 0o600)

    let useResult = manager.use(spec)
    if case .success(let path) = useResult {
      #expect(selectedPath == path)
      #expect(manager.isSelected(spec, currentModelPath: path))
    } else {
      Issue.record("Expected use(spec) to succeed, got \(useResult)")
    }
  }

  @Test func checksumMismatchDeletesPartAndPreservesExistingModel() async throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let goodPayload = Data("good-model-payload-12345".utf8)
    let badPayload = Data("evil-model-payload-12345".utf8)
    #expect(goodPayload.count == badPayload.count)
    let spec = makeSpec(payload: goodPayload)

    let downloader = FakeVoiceModelDownloader()
    downloader.state.withLock { $0.payload = badPayload }
    let manager = VoiceModelManager(
      catalog: [spec], modelsDirectory: modelsDir, downloader: downloader)

    let failTask = manager.download(spec)
    await failTask?.value

    let partURL = modelsDir.appendingPathComponent("\(spec.fileName).part")
    let finalURL = modelsDir.appendingPathComponent(spec.fileName)
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
    if case .failed(let message) = manager.state(for: spec) {
      #expect(message.contains("SHA-256"))
    } else {
      Issue.record("Expected .failed state on checksum mismatch")
    }

    // Install valid model, then re-download corrupt bytes of equal length: existing file survives.
    downloader.state.withLock { $0.payload = goodPayload }
    await manager.download(spec)?.value
    #expect(manager.state(for: spec) == .installed)

    downloader.state.withLock { $0.payload = badPayload }
    await manager.download(spec)?.value
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(try Data(contentsOf: finalURL) == goodPayload)
  }

  @Test func sizeMismatchAndHTTPErrorDeletePartWithoutInstalling() async throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let expected = Data("0123456789".utf8)
    let spec = makeSpec(payload: expected)
    let downloader = FakeVoiceModelDownloader()
    let manager = VoiceModelManager(
      catalog: [spec], modelsDirectory: modelsDir, downloader: downloader)
    let partURL = modelsDir.appendingPathComponent("\(spec.fileName).part")
    let finalURL = modelsDir.appendingPathComponent(spec.fileName)

    // Too short.
    downloader.state.withLock { $0.payload = Data("0123".utf8) }
    await manager.download(spec)?.value
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
    if case .failed(let message) = manager.state(for: spec) {
      #expect(message.contains("size"))
    } else {
      Issue.record("Expected .failed on short payload")
    }

    // Too long.
    downloader.state.withLock { $0.payload = Data("0123456789ABCDEF".utf8) }
    await manager.download(spec)?.value
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
    if case .failed(let message) = manager.state(for: spec) {
      #expect(message.contains("size"))
    } else {
      Issue.record("Expected .failed on oversized payload")
    }

    // HTTP error after writing partial bytes.
    downloader.state.withLock {
      $0.payload = nil
      $0.writePartialBeforeHold = Data("partial".utf8)
      $0.holdUntilReleased = false
      $0.errorToThrow = VoiceModelError.httpStatus(503)
    }
    await manager.download(spec)?.value
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
    if case .failed(let message) = manager.state(for: spec) {
      #expect(message.contains("503"))
    } else {
      Issue.record("Expected .failed on HTTP 503")
    }
  }

  @Test func cancelMidDownloadAndStopTeardownDeletePartSynchronously() async throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let payload = Data("abcdefghijklmnopqrstuvwxyz".utf8)
    let spec = makeSpec(payload: payload)
    let downloader = FakeVoiceModelDownloader()
    downloader.state.withLock {
      $0.payload = payload
      $0.holdUntilReleased = true
      $0.writePartialBeforeHold = Data("partial-bytes".utf8)
    }
    let manager = VoiceModelManager(
      catalog: [spec], modelsDirectory: modelsDir, downloader: downloader)
    let partURL = modelsDir.appendingPathComponent("\(spec.fileName).part")
    let finalURL = modelsDir.appendingPathComponent(spec.fileName)

    // Cancel mid-download.
    let task1 = manager.download(spec)
    await downloader.waitUntilStarted()
    #expect(FileManager.default.fileExists(atPath: partURL.path))
    manager.cancel(spec)
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!manager.isBusy)
    #expect(manager.state(for: spec) == .idle)
    #expect(downloader.state.withLock { $0.cancelledModelIDs } == [spec.id])
    await task1?.value
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))

    // Reset fake downloader and test stop() teardown synchronously.
    downloader.state.withLock {
      $0.downloadCalls = 0
      $0.cancelCalls = 0
      $0.cancelledModelIDs = []
      $0.startedContinuation = nil
      $0.releaseContinuation = nil
    }
    let task2 = manager.download(spec)
    await downloader.waitUntilStarted()
    #expect(FileManager.default.fileExists(atPath: partURL.path))
    manager.stop()
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!manager.isBusy)
    #expect(downloader.state.withLock { $0.cancelCalls } == 1)
    // Release gen 1 and verify late completion does not recreate or install files.
    downloader.release()
    await task2?.value
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
  }

  @Test func cancellingThenImmediatelyRestartingSameModelPreservesNewPartFile() async throws {
    final class SequentialGateDownloader: VoiceModelDownloader, Sendable {
      struct State {
        var callCount = 0
        var firstStarted: CheckedContinuation<Void, Never>?
        var firstAllowUnwind: CheckedContinuation<Void, Never>?
        var firstCancelled = false
        var firstUnwindReleased = false
        var secondStarted: CheckedContinuation<Void, Never>?
        var secondRelease: CheckedContinuation<Void, Never>?
        var secondReleased = false
      }

      let payload: Data
      let state = Mutex(State())

      init(payload: Data) {
        self.payload = payload
      }

      func download(
        _ model: VoiceModelSpec,
        to destinationPartURL: URL,
        onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
      ) async throws {
        let attempt = state.withLock { s -> Int in
          s.callCount += 1
          return s.callCount
        }
        if attempt == 1 {
          try Data("gen1-partial".utf8).write(to: destinationPartURL)
          let starter = state.withLock { s -> CheckedContinuation<Void, Never>? in
            let c = s.firstStarted
            s.firstStarted = nil
            return c
          }
          starter?.resume()

          // Wait explicitly until the test allows gen 1 to unwind after gen 2 has written .part.
          await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyReleased = state.withLock { s -> Bool in
              if s.firstUnwindReleased { return true }
              s.firstAllowUnwind = cont
              return false
            }
            if alreadyReleased {
              cont.resume()
            }
          }
          throw CancellationError()
        } else {
          try payload.write(to: destinationPartURL)
          onProgress(Int64(payload.count))
          let starter = state.withLock { s -> CheckedContinuation<Void, Never>? in
            let c = s.secondStarted
            s.secondStarted = nil
            return c
          }
          starter?.resume()

          await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyReleased = state.withLock { s -> Bool in
              if s.secondReleased { return true }
              s.secondRelease = cont
              return false
            }
            if alreadyReleased {
              cont.resume()
            }
          }
        }
      }

      func cancel(modelID: String) {
        state.withLock { $0.firstCancelled = true }
      }

      func waitForFirstStart() async {
        await withCheckedContinuation { cont in
          let ready = state.withLock { s -> Bool in
            if s.callCount >= 1 { return true }
            s.firstStarted = cont
            return false
          }
          if ready { cont.resume() }
        }
      }

      func waitForSecondStart() async {
        await withCheckedContinuation { cont in
          let ready = state.withLock { s -> Bool in
            if s.callCount >= 2 { return true }
            s.secondStarted = cont
            return false
          }
          if ready { cont.resume() }
        }
      }

      func allowFirstToUnwind() {
        let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
          s.firstUnwindReleased = true
          let c = s.firstAllowUnwind
          s.firstAllowUnwind = nil
          return c
        }
        cont?.resume()
      }

      func releaseSecond() {
        let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
          s.secondReleased = true
          let c = s.secondRelease
          s.secondRelease = nil
          return c
        }
        cont?.resume()
      }
    }

    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    let payload = Data("generation-two-verified-model-bytes".utf8)
    let spec = makeSpec(payload: payload)
    let downloader = SequentialGateDownloader(payload: payload)
    let manager = VoiceModelManager(
      catalog: [spec], modelsDirectory: modelsDir, downloader: downloader)
    let partURL = modelsDir.appendingPathComponent("\(spec.fileName).part")
    let finalURL = modelsDir.appendingPathComponent(spec.fileName)

    let task1 = manager.download(spec)
    await downloader.waitForFirstStart()
    #expect(FileManager.default.fileExists(atPath: partURL.path))

    // Cancel gen 1 and immediately restart gen 2 before gen 1 unwinds on @MainActor.
    manager.cancel(spec)
    #expect(!FileManager.default.fileExists(atPath: partURL.path))

    let task2 = manager.download(spec)
    await downloader.waitForSecondStart()
    #expect(try Data(contentsOf: partURL) == payload)

    // Now let gen 1 finish unwinding: it must NOT delete gen 2's active .part file or state.
    downloader.allowFirstToUnwind()
    await task1?.value
    #expect(manager.isBusy)
    #expect(manager.activeModelID == spec.id)
    #expect(FileManager.default.fileExists(atPath: partURL.path))
    #expect(try Data(contentsOf: partURL) == payload)

    // Finish gen 2 and verify clean atomic installation.
    downloader.releaseSecond()
    await task2?.value
    #expect(manager.state(for: spec) == .installed)
    #expect(!manager.isBusy)
    #expect(!FileManager.default.fileExists(atPath: partURL.path))
    #expect(try Data(contentsOf: finalURL) == payload)
  }

  @Test func symlinkTraversalAndNonRegularFilesAreRefusedOnUseAndDelete() throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)

    let outsideSecret = tempRoot.appendingPathComponent("outside.bin")
    let payload = Data("outside-secret-file".utf8)
    try payload.write(to: outsideSecret)

    let symlinkSpec = makeSpec(id: "sym", fileName: "ggml-sym.bin", payload: payload)
    let symlinkPath = modelsDir.appendingPathComponent(symlinkSpec.fileName)
    try FileManager.default.createSymbolicLink(at: symlinkPath, withDestinationURL: outsideSecret)

    let dirSpec = makeSpec(id: "dir", fileName: "ggml-dir.bin", payload: payload)
    try FileManager.default.createDirectory(
      at: modelsDir.appendingPathComponent(dirSpec.fileName), withIntermediateDirectories: true)

    let traversalSpec = makeSpec(
      id: "trav", fileName: "../outside.bin", payload: payload)

    let writableSpec = makeSpec(id: "writ", fileName: "ggml-writ.bin", payload: payload)
    let writableURL = modelsDir.appendingPathComponent(writableSpec.fileName)
    try payload.write(to: writableURL)
    _ = chmod(writableURL.path, 0o666)

    var selected: String?
    var cleared = false
    let manager = VoiceModelManager(
      catalog: [symlinkSpec, dirSpec, traversalSpec, writableSpec],
      modelsDirectory: modelsDir,
      downloader: FakeVoiceModelDownloader(),
      onSelectModel: { selected = $0 },
      onClearModelPath: { cleared = true }
    )

    #expect(manager.use(symlinkSpec) == .failure(.symlinkRejected))
    #expect(
      failure(of: manager.delete(symlinkSpec, currentModelPath: symlinkPath.path))
        == .symlinkRejected
    )
    #expect(FileManager.default.fileExists(atPath: outsideSecret.path))
    #expect(selected == nil)
    #expect(!cleared)

    #expect(manager.use(dirSpec) == .failure(.notRegularFile))
    #expect(failure(of: manager.delete(dirSpec, currentModelPath: "")) == .notRegularFile)

    #expect(manager.use(traversalSpec) == .failure(.invalidFileName))
    #expect(failure(of: manager.delete(traversalSpec, currentModelPath: "")) == .invalidFileName)

    #expect(manager.use(writableSpec) == .failure(.writableByOthers))

    // Symlinked modelsDirectory itself must be rejected.
    let linkDir = tempRoot.appendingPathComponent("LinkedVoiceModels", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: modelsDir)
    let linkedManager = VoiceModelManager(
      catalog: [symlinkSpec],
      modelsDirectory: linkDir,
      downloader: FakeVoiceModelDownloader()
    )
    #expect(linkedManager.download(symlinkSpec) == nil)
    if case .failed = linkedManager.state(for: symlinkSpec) {
      // Expected
    } else {
      Issue.record("Expected symlinked modelsDirectory to fail download")
    }
    #expect(linkedManager.use(symlinkSpec) == .failure(.invalidDirectory))
    #expect(
      failure(of: linkedManager.delete(symlinkSpec, currentModelPath: "")) == .invalidDirectory)
  }

  @Test func deletingActiveModelClearsWhisperModelPathInVoiceCaptureModel() throws {
    let tempRoot = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let modelsDir = tempRoot.appendingPathComponent("VoiceModels", isDirectory: true)
    try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
    _ = chmod(modelsDir.path, 0o700)

    let spec = VoiceModelCatalog.tiny
    let otherSpec = VoiceModelCatalog.base
    let tinyPayload = Data("small-fixture-model".utf8)
    let modelURL = modelsDir.appendingPathComponent(spec.fileName)
    let otherURL = modelsDir.appendingPathComponent(otherSpec.fileName)
    try tinyPayload.write(to: modelURL)
    try tinyPayload.write(to: otherURL)
    _ = chmod(modelURL.path, 0o600)
    _ = chmod(otherURL.path, 0o600)

    let store = VoiceCaptureMemoryStore()
    let host = VoiceCaptureFakeHost()
    let context = PluginContext(manifest: VoiceCapturePlugin.manifest, host: host, store: store)
    let captureModel = VoiceCaptureModel(
      context: context,
      transcriber: VoiceCaptureFakeTranscriber(),
      intentParser: VoiceCaptureFakeParser(),
      permissions: VoiceCaptureFakePermissions(),
      eventKit: VoiceCaptureFakeEventKit(),
      dispatcher: VoiceCaptureDispatchRecorder().dispatcher,
      hotkey: VoiceCaptureFakeHotkey(),
      time: VoiceCaptureClock().timeSource,
      modelDownloader: FakeVoiceModelDownloader(),
      modelsDirectory: modelsDir
    )
    defer { captureModel.stop() }

    captureModel.preferences.whisperModelPath = modelURL.path
    #expect(captureModel.preferences.whisperModelPath == modelURL.path)

    // Deleting a non-selected model preserves whisperModelPath.
    let otherResult = captureModel.modelManager.delete(
      otherSpec, currentModelPath: captureModel.preferences.whisperModelPath)
    #expect(failure(of: otherResult) == nil)
    #expect(captureModel.preferences.whisperModelPath == modelURL.path)
    #expect(!FileManager.default.fileExists(atPath: otherURL.path))

    // Deleting the active model via VoiceCaptureModel's bound modelManager clears whisperModelPath.
    let result = captureModel.modelManager.delete(
      spec, currentModelPath: captureModel.preferences.whisperModelPath)
    #expect(failure(of: result) == nil)
    #expect(captureModel.preferences.whisperModelPath.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: modelURL.path))
  }
}
