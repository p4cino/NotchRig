#if os(macOS)
  import DevHubCore
  import Dispatch
  import Foundation
  import PluginMediaCore

  @testable import PluginAIQuota
  @testable import PluginAudioWaveform
  @testable import PluginSystemMonitor

  // The outside world of the plugins that read the machine or talk to its audio hardware: the
  // system monitor, the AI quota providers and the audio tap. Nothing here touches the real Mac.

  /// A Mac at work: busy cores, a rising and falling network, a GPU that wakes up now and then.
  /// Counters are cumulative, as the real ones are, so the plugin derives the rates itself.
  final class DemoMetrics: SystemMetricsProvider {
    private var reads = 0
    private var busy: UInt64 = 0
    private var idle: UInt64 = 0
    private var received: UInt32 = 0
    private var sent: UInt32 = 0

    func read(_ metrics: Set<MonitorMetric>) -> RawSample {
      reads += 1
      let step = Double(reads)
      // About a third of the CPU, with a slow wave and a faster one on top.
      let load = 0.34 + 0.16 * sin(step / 3) + 0.08 * sin(step * 1.7)
      busy += UInt64(1_000 * load)
      idle += UInt64(1_000 * (1 - load))
      received &+= UInt32(900_000 + 700_000 * (1 + sin(step / 4)))
      sent &+= UInt32(120_000 + 90_000 * (1 + sin(step / 2.3)))
      let gigabyte: UInt64 = 1_073_741_824
      return RawSample(
        cpu: CPUTicks(busy: busy, idle: idle),
        memory: MemoryReading(usedBytes: 21 * gigabyte + 600_000_000, totalBytes: 32 * gigabyte),
        gpuUtilizationPercent: max(2, 22 + 18 * sin(step / 5)),
        interfaces: [
          InterfaceCounters(name: "en0", receivedBytes: received, sentBytes: sent, isRunning: true)
        ],
        disk: DiskReading(totalBytes: 994 * gigabyte, availableBytes: 412 * gigabyte))
    }
  }

  /// Thirty times faster than the wall clock, so that the sparklines already have a history after
  /// the two seconds the screenshot waits.
  func demoMonitorClock() -> MonitorClock {
    let start = Date()
    return MonitorClock(
      now: { start.addingTimeInterval(Date().timeIntervalSince(start) * 30) },
      sleep: { try await Task.sleep(for: .seconds($0 / 30)) })
  }

  /// Usage that a provider reports, whatever it is asked.
  struct DemoQuotaProvider: QuotaProvider {
    let id: QuotaProviderID
    let windows: [(label: String, percent: Int, hours: Double)]
    var minimumInterval: TimeInterval { 60 }

    func fetch(now: Date) async throws -> QuotaReading {
      QuotaReading(
        windows: windows.enumerated().map { index, window in
          QuotaWindow(
            id: "window\(index)", label: window.label, usedFraction: Double(window.percent) / 100,
            resetsAt: now.addingTimeInterval(window.hours * 3_600))
        }, fetchedAt: now)
    }
  }

  /// A tap that "captures" a made-up mix instead of the system's audio: a bass note and two
  /// overtones whose level follows a beat and a phrase, like a song.
  final class DemoTapBackend: ProcessTapBackend {
    private var timer: (any DispatchSourceTimer)?

    func createTap() throws(ProcessTapError) {}

    func readFormat() throws(ProcessTapError) -> TapFormat {
      TapFormat(sampleRate: 48_000, channelCount: 2)
    }

    func createAggregateDevice() throws(ProcessTapError) {}

    func startIO(into ring: SampleRing) throws(ProcessTapError) {
      let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "demo.tap"))
      let frames = 1_600
      nonisolated(unsafe) var position = 0
      timer.schedule(deadline: .now(), repeating: .milliseconds(33))
      timer.setEventHandler {
        ring.write(frameCount: frames) { index in
          let time = Double(position + index) / 48_000
          // A beat and a phrase: the level rises and falls the way music does.
          // The meter is logarithmic, so the dips must be deep to show as dips.
          let beat = pow(0.5 + 0.5 * sin(2 * Double.pi * 1.6 * time), 3)
          let phrase = 0.3 + 0.7 * (0.5 + 0.5 * sin(2 * Double.pi * 0.37 * time))
          let envelope = 0.002 + 0.5 * beat * phrase
          let note = sin(2 * Double.pi * 110 * time) * 0.7
          let overtone = sin(2 * Double.pi * 440 * time) * 0.3
          let shimmer = sin(2 * Double.pi * 1_760 * time) * 0.12
          return Float(envelope * (note + overtone + shimmer))
        }
        position += frames
      }
      timer.resume()
      self.timer = timer
    }

    func stopIO() {
      timer?.cancel()
      timer = nil
    }

    func destroyAggregateDevice() {}
    func destroyTap() {}
  }

  struct DemoCaptureAccess: AudioCaptureAccess {
    func promptForAccess() async -> Bool { true }
  }

  @MainActor
  final class DemoRoutes: OutputRouteObserver {
    func observe(_ onChange: @escaping @MainActor () -> Void) -> any CaptureObservation {
      DemoObservation()
    }
  }

  @MainActor
  private final class DemoObservation: CaptureObservation {
    func cancel() {}
  }
#endif
