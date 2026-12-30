import DevHubTestSupport
import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Synchronization
import Testing

@testable import PluginAIQuota

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Shared fixtures of the usage tests. They are synthetic: counters and made-up ids, no data of any
// real tool, and nothing here touches the home folder or the network.

/// 2026-12-23 12:00:00 UTC.
let aiUsageNow = Date(timeIntervalSince1970: 1_798_027_200)

func aiUsageCalendar(_ zone: String = "UTC") -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
  return calendar
}

/// A date in a zone, for the day-boundary tests.
func aiUsageDate(
  _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0,
  zone: String = "UTC"
) -> Date {
  aiUsageCalendar(zone).date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
    ?? Date(timeIntervalSince1970: 0)
}

func aiUsageRecord(
  _ id: String = "r1", model: String = "claude-sonnet-4-5", at date: Date = aiUsageNow,
  session: String = "s1", uncached: Int = 0, cached: Int = 0, written: Int = 0,
  writtenHour: Int = 0,
  output: Int = 0, reasoning: Int = 0, source: UsageSourceID = .antigravity
) -> UsageRecord {
  UsageRecord(
    id: id, source: source, model: model, timestamp: Int(date.timeIntervalSince1970),
    session: session, uncachedInput: uncached, cachedInput: cached, cacheCreation: written,
    cacheCreation1h: writtenHour, output: output, reasoning: reasoning)
}

/// A table with a few made-up prices, in USD per token.
func aiUsageTable() -> ModelPriceTable {
  ModelPriceTable(models: [
    "claude-sonnet-4-5": ModelPrice(
      input: 3e-6, output: 15e-6, cacheRead: 0.3e-6, cacheWrite: 3.75e-6, cacheWrite1h: 6e-6),
    "claude-opus-4-5-20251101": ModelPrice(input: 5e-6, output: 25e-6, cacheRead: 0.5e-6),
    "gemini/gemini-2.5-pro": ModelPrice(
      input: 1.25e-6, output: 10e-6, cacheRead: 0.125e-6,
      longContext: .init(
        threshold: 200_000, input: 2.5e-6, output: 15e-6, cacheRead: 0.25e-6, cacheWrite: nil)),
    "vertex_ai/claude-sonnet-4-5": ModelPrice(input: 99e-6, output: 99e-6),
  ])
}

// MARK: Protobuf encoder for synthetic blobs

enum AIUsageProto {
  static func varint(_ value: UInt64) -> [UInt8] {
    var value = value
    var bytes: [UInt8] = []
    repeat {
      var byte = UInt8(value & 0x7F)
      value >>= 7
      if value != 0 { byte |= 0x80 }
      bytes.append(byte)
    } while value != 0
    return bytes
  }

  static func field(_ number: Int, varint value: UInt64) -> [UInt8] {
    varint(UInt64(number) << 3) + varint(value)
  }

  static func field(_ number: Int, bytes: [UInt8]) -> [UInt8] {
    varint(UInt64(number) << 3 | 2) + varint(UInt64(bytes.count)) + bytes
  }

  static func field(_ number: Int, string: String) -> [UInt8] {
    field(number, bytes: Array(string.utf8))
  }

  /// A response id as Antigravity writes it: base64url of the creation time, little endian, then
  /// some more bytes.
  static func responseID(seconds: UInt32, tail: [UInt8] = [0x2B, 0x6B, 0x95, 0x6F, 0xAA, 0x01])
    -> String
  {
    let bytes: [UInt8] = [
      UInt8(seconds & 0xFF), UInt8(seconds >> 8 & 0xFF), UInt8(seconds >> 16 & 0xFF),
      UInt8(seconds >> 24 & 0xFF),
    ]
    return Data(bytes + tail).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// A `gen_metadata` row with the fields the parser reads, and a few it does not.
  static func row(
    responseID: String, uncached: UInt64? = 1_200, output: UInt64? = 300, cached: UInt64? = 8_000,
    modelEnum: String? = "MODEL_PLACEHOLDER_M556", modelNumber: UInt64 = 1_556,
    extra: [UInt8] = []
  ) -> [UInt8] {
    var usage: [UInt8] = field(1, varint: modelNumber)
    if let uncached { usage += field(2, varint: uncached) }
    if let output {
      usage += field(3, varint: output)
      usage += field(9, varint: output / 3) + field(10, varint: output - output / 3)
    }
    if let cached { usage += field(5, varint: cached) }
    usage += field(6, varint: 24) + field(7, string: responseID)
    usage += field(8, bytes: field(1, string: "sessionID") + field(2, string: "1234"))
    var generation: [UInt8] = field(3, varint: modelNumber) + field(4, bytes: usage)
    if let modelEnum {
      generation += field(20, bytes: field(1, string: "model_enum") + field(2, string: modelEnum))
    }
    generation += field(20, bytes: field(1, string: "trajectory_source") + field(2, string: "X"))
    return field(2, bytes: [1, 2]) + field(1, bytes: generation + extra)
      + field(4, string: "00000000-0000-0000-0000-000000000000")
  }
}

// MARK: Fakes

/// A store that lives in memory.
final class AIUsageMemoryStore: UsageDataStore {
  private let state = Mutex<(data: Data?, saves: Int, removals: Int, attempts: Int)>((nil, 0, 0, 0))
  var attempts: Int { state.withLock { $0.attempts } }

  init(_ data: Data? = nil) { state.withLock { $0.data = data } }

  var data: Data? { state.withLock { $0.data } }
  var saves: Int { state.withLock { $0.saves } }
  var removals: Int { state.withLock { $0.removals } }

  func load() -> Data? { state.withLock { $0.data } }

  /// Make `save` fail this many times before it works.
  func failNextSaves(_ count: Int) { failures.withLock { $0 = count } }
  private let failures = Mutex<Int>(0)

  @discardableResult
  func save(_ data: Data) -> Bool {
    let fails = failures.withLock { value -> Bool in
      guard value > 0 else { return false }
      value -= 1
      return true
    }
    state.withLock { $0.attempts += 1 }
    guard !fails else { return false }
    state.withLock {
      $0.data = data
      $0.saves += 1
    }
    return true
  }

  func remove() {
    state.withLock {
      $0.data = nil
      $0.removals += 1
    }
  }
}

/// A source that serves made-up files and counts what is read.
final class AIUsageFakeSource: UsageSource {
  struct File {
    var fingerprint: UsageFileFingerprint
    var records: [UsageRecord]
    var skipped = 0
    var fails = false
  }

  let id: UsageSourceID
  private let state = Mutex<(files: [String: File], reads: [String], error: UsageSourceError?)>(
    ([:], [], nil))

  init(id: UsageSourceID = .antigravity, files: [String: File] = [:]) {
    self.id = id
    state.withLock { $0.files = files }
  }

  var reads: [String] { state.withLock { $0.reads } }

  func set(_ key: String, _ file: File?) {
    state.withLock { $0.files[key] = file }
  }

  func setError(_ error: UsageSourceError?) {
    state.withLock { $0.error = error }
  }

  func discover(limits: UsageScanLimits) throws -> [UsageSourceFile] {
    try state.withLock { state in
      if let error = state.error { throw error }
      return state.files.map { UsageSourceFile(key: $0.key, fingerprint: $0.value.fingerprint) }
    }
  }

  func read(_ file: UsageSourceFile, limits: UsageScanLimits) throws -> UsageParseResult {
    try state.withLock { state in
      state.reads.append(file.key)
      guard let found = state.files[file.key], !found.fails else {
        throw UsageSourceError.unreadable
      }
      return UsageParseResult(records: found.records, skippedRecords: found.skipped)
    }
  }
}

func aiUsageFile(
  size: Int64 = 100, modified: Int64 = 1_000, records: [UsageRecord] = [], skipped: Int = 0
) -> AIUsageFakeSource.File {
  .init(
    fingerprint: UsageFileFingerprint(size: size, modified: modified), records: records,
    skipped: skipped)
}

/// Answers the price request from a closure and records the requests.
final class AIUsageStubHTTP: QuotaHTTPClient {
  struct Answer {
    var status = 200
    var body = Data()
    var error: (any Error)?
  }

  private let state = Mutex<(requests: [URLRequest], maxBytes: [Int])>(([], []))
  private let answer: @Sendable () -> Answer

  init(_ answer: @escaping @Sendable () -> Answer = { Answer() }) { self.answer = answer }

  var requests: [URLRequest] { state.withLock { $0.requests } }
  var maxBytes: [Int] { state.withLock { $0.maxBytes } }

  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
    state.withLock {
      $0.requests.append(request)
      $0.maxBytes.append(maxBytes)
    }
    let answer = answer()
    if let error = answer.error { throw error }
    let url = try #require(request.url)
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: [:]))
    return (answer.body, response)
  }
}

/// A LiteLLM-shaped table with `count` made-up chat models and one known price.
func aiUsageLiteLLMBody(count: Int = 60) -> Data {
  var entries = (0..<count).map {
    "\"filler-model-\($0)\":{\"litellm_provider\":\"openai\",\"mode\":\"chat\","
      + "\"input_cost_per_token\":1e-6,\"output_cost_per_token\":2e-6}"
  }
  entries.append(
    "\"claude-test-model\":{\"litellm_provider\":\"anthropic\",\"mode\":\"chat\","
      + "\"input_cost_per_token\":7e-6,\"output_cost_per_token\":9e-6}")
  return Data(("{" + entries.joined(separator: ",") + "}").utf8)
}

// MARK: Hub fixture

/// The moment the model sees, which a test moves.
final class AIUsageClockBox: Sendable {
  private let state = Mutex<Date>(aiUsageNow)

  var date: Date { state.withLock { $0 } }

  func advance(_ seconds: TimeInterval) {
    state.withLock { $0 = $0.addingTimeInterval(seconds) }
  }
}

/// A hub with the AI Quota plugin, a usage service on fakes, and a clock the test moves.
@MainActor
final class AIUsageFixture {
  let store = InMemoryStore()
  let hub: NotchHub
  let source: AIUsageFakeSource
  let cache = AIUsageMemoryStore()
  let prices = AIUsageMemoryStore()
  let http: AIUsageStubHTTP
  let now = AIUsageClockBox()

  init(
    settings: AIUsageSettings = AIUsageSettings(), files: [String: AIUsageFakeSource.File] = [:],
    limits: UsageScanLimits = .standard,
    http: AIUsageStubHTTP = AIUsageStubHTTP { .init(body: aiUsageLiteLLMBody()) }
  ) throws {
    var configuration = AIQuotaConfiguration()
    configuration.usage = settings
    try store.setValue(configuration, forKey: "plugin.dev.notchhub.aiquota.configuration")
    source = AIUsageFakeSource(files: files)
    self.http = http
    let service = UsageService(
      sources: [source], cacheStore: cache, priceStore: prices, http: http, limits: limits)
    let box = now
    let clock = QuotaClock(now: { box.date }, sleep: { _ in })
    let hub = NotchHub(store: store)
    try hub.plugins.register(AIQuotaPlugin.self) {
      AIQuotaPlugin(
        keychain: InMemoryKeychain(), makeProvider: { _, _, _ in nil }, clock: clock,
        usageService: service, usageCalendar: { aiUsageCalendar() })
    }
    hub.plugins.setEnabled(true, for: AIQuotaPlugin.manifest.id)
    self.hub = hub
  }

  var model: AIQuotaModel? {
    (hub.plugins.activePlugin(AIQuotaPlugin.manifest.id) as? AIQuotaPlugin)?.model
  }

  var usage: AIUsageModel? { model?.usage }

  func advance(_ seconds: TimeInterval) {
    now.advance(seconds)
  }

  func waitForReady() async throws {
    try await waitUntil { self.usage?.phase == .ready }
  }

  func settings(_ change: (inout AIUsageSettings) -> Void) throws {
    var settings = try #require(model).configuration.usage
    change(&settings)
    model?.configuration.usage = settings
  }
}
