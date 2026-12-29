import Foundation
import NotchPluginSDK
import Synchronization

@testable import PluginFileConverter

final class FileConverterFakeImageEngine: ImageConversionEngine, Sendable {
  struct State: Sendable {
    var calls: [(input: URL, format: ConverterOutputFormat, output: URL)] = []
    var errorByFileName: [String: any Error] = [:]
  }

  let supportedOutputFormats: Set<ConverterOutputFormat>
  let state = Mutex(State())

  init(supportedOutputFormats: Set<ConverterOutputFormat> = [.png, .jpg, .heic, .webp]) {
    self.supportedOutputFormats = supportedOutputFormats
  }

  func setError(_ error: any Error, forFileName name: String) {
    state.withLock { $0.errorByFileName[name] = error }
  }

  func clearErrors() {
    state.withLock { $0.errorByFileName.removeAll() }
  }

  var calls: [(input: URL, format: ConverterOutputFormat, output: URL)] {
    state.withLock { $0.calls }
  }

  func convert(input: URL, to format: ConverterOutputFormat, output: URL) async throws {
    let injectedError = state.withLock { s -> (any Error)? in
      s.calls.append((input, format, output))
      return s.errorByFileName[input.lastPathComponent]
    }
    if let injectedError { throw injectedError }
    try Data("fake-image-\(format.rawValue)".utf8).write(to: output)
  }
}

final class FileConverterFakeMediaEngine: MediaConversionEngine, Sendable {
  struct State: Sendable {
    var calls: [(input: URL, format: ConverterOutputFormat, output: URL, ffmpegPath: String?)] = []
    var cancelAllCount = 0
    var validateCallCount = 0
    var validFFmpegPaths: Set<String> = []
    var errorByFileName: [String: any Error] = [:]
    var shouldHoldConversion = false
    var continuation: CheckedContinuation<Void, Never>?
    var enteredConversion: CheckedContinuation<Void, Never>?
  }

  let state = Mutex(State())

  func addValidFFmpegPath(_ path: String) {
    state.withLock { _ = $0.validFFmpegPaths.insert(path) }
  }

  func removeValidFFmpegPath(_ path: String) {
    state.withLock { _ = $0.validFFmpegPaths.remove(path) }
  }

  func setHold(_ hold: Bool) {
    state.withLock { $0.shouldHoldConversion = hold }
  }

  func waitUntilEntered() async {
    await withCheckedContinuation { continuation in
      let alreadyCalled = state.withLock { s -> Bool in
        if !s.calls.isEmpty { return true }
        s.enteredConversion = continuation
        return false
      }
      if alreadyCalled {
        continuation.resume()
      }
    }
  }

  func releaseHeldConversion() {
    let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
      let c = s.continuation
      s.continuation = nil
      return c
    }
    cont?.resume()
  }

  var calls: [(input: URL, format: ConverterOutputFormat, output: URL, ffmpegPath: String?)] {
    state.withLock { $0.calls }
  }

  var cancelAllCount: Int {
    state.withLock { $0.cancelAllCount }
  }

  /// How often the model asked to validate an `ffmpeg` path (each real one costs a `realpath`
  /// and a `stat`).
  var validateCallCount: Int {
    state.withLock { $0.validateCallCount }
  }

  func validateFFmpegPath(_ path: String?) -> Result<String, ConversionError> {
    state.withLock { $0.validateCallCount += 1 }
    guard let path, !path.isEmpty else {
      return .failure(.invalidFFmpegPath("No ffmpeg path is configured."))
    }
    let isValid = state.withLock { $0.validFFmpegPaths.contains(path) }
    return isValid ? .success(path) : .failure(.invalidFFmpegPath("File does not exist."))
  }

  func convert(
    input: URL,
    to format: ConverterOutputFormat,
    output: URL,
    ffmpegPath: String?
  ) async throws {
    if format == .mp3 {
      switch validateFFmpegPath(ffmpegPath) {
      case .success: break
      case .failure: throw ConversionError.ffmpegRequired(.mp3)
      }
    }

    let (shouldHold, injectedError, entered) = state.withLock { s in
      s.calls.append((input, format, output, ffmpegPath))
      let enteredCont = s.enteredConversion
      s.enteredConversion = nil
      return (s.shouldHoldConversion, s.errorByFileName[input.lastPathComponent], enteredCont)
    }
    entered?.resume()

    if shouldHold {
      await withCheckedContinuation { continuation in
        state.withLock { $0.continuation = continuation }
      }
    }

    if let injectedError { throw injectedError }
    try Data("fake-media-\(format.rawValue)".utf8).write(to: output)
  }

  func cancelAll() {
    let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
      s.cancelAllCount += 1
      let c = s.continuation
      s.continuation = nil
      return c
    }
    cont?.resume()
  }
}

final class FileConverterFakeDocumentEngine: DocumentConversionEngine, Sendable {
  struct State: Sendable {
    var calls: [(input: URL, format: ConverterOutputFormat, output: URL)] = []
    var errorByFileName: [String: any Error] = [:]
  }

  let state = Mutex(State())

  func setError(_ error: any Error, forFileName name: String) {
    state.withLock { $0.errorByFileName[name] = error }
  }

  var calls: [(input: URL, format: ConverterOutputFormat, output: URL)] {
    state.withLock { $0.calls }
  }

  func convert(
    input: URL,
    to format: ConverterOutputFormat,
    output: URL,
    workspace: any OutputWorkspace
  ) async throws {
    let injectedError = state.withLock { s -> (any Error)? in
      s.calls.append((input, format, output))
      return s.errorByFileName[input.lastPathComponent]
    }
    if let injectedError { throw injectedError }
    try workspace.writeNewOutputFile(Data("fake-doc-\(format.rawValue)".utf8), to: output)
  }
}

@MainActor
final class FileConverterRecordedURLs {
  private(set) var urls: [URL] = []

  func record(_ url: URL) {
    urls.append(url)
  }
}
