import Foundation
import Synchronization

/// Normalized RBJ peaking EQ biquad filter coefficients in `Double` precision.
///
/// Transfer function: `H(z) = (b0 + b1*z^-1 + b2*z^-2) / (1 + a1*z^-1 + a2*z^-2)`.
struct BiquadCoefficients: Equatable, Sendable {
  var b0: Double
  var b1: Double
  var b2: Double
  var a1: Double
  var a2: Double

  static let unity = BiquadCoefficients(b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0)

  var isFinite: Bool {
    b0.isFinite && b1.isFinite && b2.isFinite && a1.isFinite && a2.isFinite
  }

  /// Standard Robert Bristow-Johnson Audio EQ Cookbook peaking filter.
  ///
  /// Returns `.unity` when gain is negligible, sample rate is invalid, or center frequency is too
  /// close to Nyquist (`>= 0.45 * sampleRate`) to guarantee numerical stability.
  static func peaking(
    frequencyHz: Double,
    gainDB: Double,
    q: Double = EqualizerDSP.defaultQ,
    sampleRate: Double
  ) -> BiquadCoefficients {
    guard sampleRate.isFinite, sampleRate > 0,
      frequencyHz.isFinite, frequencyHz > 0,
      gainDB.isFinite, q.isFinite, q > 0
    else { return .unity }

    let clampedGain = EqualizerBand.clampGain(gainDB)
    guard abs(clampedGain) >= 0.001 else { return .unity }
    guard frequencyHz < sampleRate * 0.45 else { return .unity }

    let a = pow(10.0, clampedGain / 40.0)
    let w0 = 2.0 * Double.pi * frequencyHz / sampleRate
    let cosW0 = cos(w0)
    let sinW0 = sin(w0)
    let alpha = sinW0 / (2.0 * q)

    let a0 = 1.0 + alpha / a
    guard a0.isFinite, abs(a0) > 1e-12 else { return .unity }

    let coeffs = BiquadCoefficients(
      b0: (1.0 + alpha * a) / a0,
      b1: (-2.0 * cosW0) / a0,
      b2: (1.0 - alpha * a) / a0,
      a1: (-2.0 * cosW0) / a0,
      a2: (1.0 - alpha / a) / a0
    )
    return coeffs.isFinite ? coeffs : .unity
  }

  /// Exact magnitude response in decibels at `frequencyHz`.
  func magnitudeDB(at frequencyHz: Double, sampleRate: Double) -> Double {
    guard sampleRate > 0, frequencyHz >= 0 else { return 0.0 }
    let w = 2.0 * Double.pi * frequencyHz / sampleRate
    let cos1 = cos(w)
    let sin1 = sin(w)
    let cos2 = cos(2.0 * w)
    let sin2 = sin(2.0 * w)

    let numReal = b0 + b1 * cos1 + b2 * cos2
    let numImag = -(b1 * sin1 + b2 * sin2)
    let denReal = 1.0 + a1 * cos1 + a2 * cos2
    let denImag = -(a1 * sin1 + a2 * sin2)

    let numSq = numReal * numReal + numImag * numImag
    let denSq = denReal * denReal + denImag * denImag
    guard denSq > 1e-24, numSq > 1e-24 else { return -120.0 }
    return 10.0 * log10(numSq / denSq)
  }
}

/// Pure Swift 5-band graphic EQ constants and soft limiter helpers.
enum EqualizerDSP {
  static let bandCount = 5
  static let maxChannels = 2
  /// Smooth overlapping Q tuned for ~2-octave spacing (60, 230, 910, 3600, 14000 Hz).
  static let defaultQ: Double = 0.9
  static let defaultSampleRate: Double = 48_000.0
  /// Linear below 0.9 so Flat mode stays bit-for-bit transparent for normal audio levels.
  static let limiterThreshold: Double = 0.9
  private static let limiterHeadroom: Double = 0.1
  private static let denormalThreshold: Double = 1e-15

  /// Exact combined magnitude response in decibels for a set of 5 band coefficients.
  static func totalMagnitudeDB(
    coefficients: [BiquadCoefficients],
    at frequencyHz: Double,
    sampleRate: Double
  ) -> Double {
    coefficients.reduce(0.0) { $0 + $1.magnitudeDB(at: frequencyHz, sampleRate: sampleRate) }
  }

  /// Soft-knee limiter: exact identity for `|x| <= 0.9`, smooth `tanh` compression into `(-1, 1)`.
  static func softLimit(_ sample: Double) -> Double {
    guard sample.isFinite else { return 0.0 }
    let magnitude = abs(sample)
    guard magnitude > limiterThreshold else { return sample }
    let excess = (magnitude - limiterThreshold) / limiterHeadroom
    let limited = limiterThreshold + limiterHeadroom * tanh(excess)
    return sample >= 0 ? limited : -limited
  }

  static func flushDenormal(_ value: Double) -> Double {
    abs(value) < denormalThreshold ? 0.0 : value
  }
}

/// Wait-free, lock-free real-time 5-band stereo biquad EQ state shared between the main actor and
/// the Core Audio IO thread.
///
/// Uses a seqlock (`generation` odd while writing, even when complete) over a 25-slot coefficient
/// staging bank (`5 bands × 5 coeffs`), plus an RT-thread-only cached bank so the IO thread never
/// spins and always keeps the previous valid coefficients if a write is in progress. All stored
/// properties are `Synchronization.Atomic` values, so `Sendable` holds without `@unchecked`.
final class EqualizerDSPState: Sendable {
  private static let coeffCount = 25
  private static let delayCount = 20  // 2 channels × 5 bands × 2 delays (z1, z2)

  private let sampleRateBits: Atomic<UInt64>
  private let bypassedFlag: Atomic<UInt8>
  private let generation = Atomic<UInt64>(0)
  private let stagingCoeffs: InlineArray<25, Atomic<UInt64>>
  /// RT-thread only: last committed valid coefficient bank.
  private let cachedCoeffs: InlineArray<25, Atomic<UInt64>>
  /// RT-thread only: generation matching `cachedCoeffs`.
  private let cachedGeneration = Atomic<UInt64>(0)
  /// RT-thread only: Direct Form II Transposed delay elements (`z1`, `z2`).
  private let delayState: InlineArray<20, Atomic<UInt64>>

  init(
    gains: [Double] = EqualizerPreset.flat.gains,
    sampleRate: Double = EqualizerDSP.defaultSampleRate,
    isBypassed: Bool = false
  ) {
    let validRate =
      sampleRate.isFinite && sampleRate > 0 ? sampleRate : EqualizerDSP.defaultSampleRate
    sampleRateBits = Atomic(validRate.bitPattern)
    bypassedFlag = Atomic(isBypassed ? 1 : 0)

    let initial = Self.computeCoefficients(gains: gains, sampleRate: validRate)
    stagingCoeffs = InlineArray { index in
      Atomic(Self.coeffValue(initial, at: index).bitPattern)
    }
    cachedCoeffs = InlineArray { index in
      Atomic(Self.coeffValue(initial, at: index).bitPattern)
    }
    delayState = InlineArray { _ in Atomic<UInt64>(0) }
  }

  var sampleRate: Double {
    Double(bitPattern: sampleRateBits.load(ordering: .acquiring))
  }

  var isBypassed: Bool {
    bypassedFlag.load(ordering: .acquiring) != 0
  }

  /// Main-actor writer: updates sample rate and recomputes all 5 biquad bands atomically via
  /// seqlock before `startIO` or during route rebuild.
  func configure(gains: [Double], sampleRate: Double, isBypassed: Bool = false) {
    let validRate =
      sampleRate.isFinite && sampleRate > 0 ? sampleRate : EqualizerDSP.defaultSampleRate
    sampleRateBits.store(validRate.bitPattern, ordering: .releasing)
    bypassedFlag.store(isBypassed ? 1 : 0, ordering: .releasing)
    writeCoefficients(Self.computeCoefficients(gains: gains, sampleRate: validRate))
  }

  /// Main-actor writer: updates filter gains using the current sample rate.
  func updateGains(_ gains: [Double]) {
    writeCoefficients(Self.computeCoefficients(gains: gains, sampleRate: sampleRate))
  }

  /// Main-actor writer: toggles immediate passthrough bypass without losing delay history.
  func setBypassed(_ bypassed: Bool) {
    bypassedFlag.store(bypassed ? 1 : 0, ordering: .releasing)
  }

  /// Resets DF2T filter delay elements. Must only be called before `startIO` (never while the
  /// real-time IO thread is executing) to avoid racing on delay state or clicking.
  func resetDelays() {
    for index in 0..<Self.delayCount {
      delayState[index].store(0, ordering: .relaxed)
    }
  }

  private func writeCoefficients(_ bands: [BiquadCoefficients]) {
    // Enter write section: odd generation signals writer in progress.
    let current = generation.load(ordering: .relaxed)
    let odd = (current & ~UInt64(1)) &+ 1
    generation.store(odd, ordering: .relaxed)
    // Prevent the relaxed staging stores below from reordering before the odd generation store on
    // weakly-ordered architectures (ARM64).
    atomicMemoryFence(ordering: .releasing)

    for index in 0..<Self.coeffCount {
      stagingCoeffs[index].store(Self.coeffValue(bands, at: index).bitPattern, ordering: .relaxed)
    }

    // Leave write section: even generation publishes complete bank after all staging stores.
    generation.store(odd &+ 1, ordering: .releasing)
  }

  /// Wait-free RT reader: copies a consistent finite bank into `cachedCoeffs` if a newer even
  /// generation is ready, otherwise keeps the previously cached valid coefficients.
  private func refreshCachedCoefficientsIfNeeded() {
    let g1 = generation.load(ordering: .acquiring)
    guard g1 & 1 == 0, g1 != cachedGeneration.load(ordering: .relaxed) else { return }

    var candidate = InlineArray<25, Double>(repeating: 0.0)
    var allFinite = true
    for index in 0..<Self.coeffCount {
      let value = Double(bitPattern: stagingCoeffs[index].load(ordering: .relaxed))
      if !value.isFinite {
        allFinite = false
        break
      }
      candidate[index] = value
    }

    atomicMemoryFence(ordering: .acquiring)
    let g2 = generation.load(ordering: .relaxed)
    guard g1 == g2, allFinite else { return }

    for index in 0..<Self.coeffCount {
      cachedCoeffs[index].store(candidate[index].bitPattern, ordering: .relaxed)
    }
    cachedGeneration.store(g1, ordering: .relaxed)
  }

  /// Reads the cached coefficient bank directly on the RT thread. Exposed for unit tests.
  func currentCoefficients() -> [BiquadCoefficients] {
    refreshCachedCoefficientsIfNeeded()
    var result: [BiquadCoefficients] = []
    result.reserveCapacity(EqualizerDSP.bandCount)
    for band in 0..<EqualizerDSP.bandCount {
      let base = band * 5
      result.append(
        BiquadCoefficients(
          b0: Double(bitPattern: cachedCoeffs[base].load(ordering: .relaxed)),
          b1: Double(bitPattern: cachedCoeffs[base + 1].load(ordering: .relaxed)),
          b2: Double(bitPattern: cachedCoeffs[base + 2].load(ordering: .relaxed)),
          a1: Double(bitPattern: cachedCoeffs[base + 3].load(ordering: .relaxed)),
          a2: Double(bitPattern: cachedCoeffs[base + 4].load(ordering: .relaxed))
        )
      )
    }
    return result
  }

  /// Processes one sample on `channel` (`0..<2`) through the 5 cascaded DF2T biquads.
  private func processSample(_ input: Float, channel: Int) -> Float {
    guard channel >= 0, channel < EqualizerDSP.maxChannels else { return 0.0 }
    var x = input.isFinite ? Double(input) : 0.0

    for band in 0..<EqualizerDSP.bandCount {
      let cBase = band * 5
      let b0 = Double(bitPattern: cachedCoeffs[cBase].load(ordering: .relaxed))
      let b1 = Double(bitPattern: cachedCoeffs[cBase + 1].load(ordering: .relaxed))
      let b2 = Double(bitPattern: cachedCoeffs[cBase + 2].load(ordering: .relaxed))
      let a1 = Double(bitPattern: cachedCoeffs[cBase + 3].load(ordering: .relaxed))
      let a2 = Double(bitPattern: cachedCoeffs[cBase + 4].load(ordering: .relaxed))

      let dBase = (channel * EqualizerDSP.bandCount + band) * 2
      var z1 = Double(bitPattern: delayState[dBase].load(ordering: .relaxed))
      var z2 = Double(bitPattern: delayState[dBase + 1].load(ordering: .relaxed))
      if !z1.isFinite { z1 = 0.0 }
      if !z2.isFinite { z2 = 0.0 }

      var y = b0 * x + z1
      z1 = b1 * x - a1 * y + z2
      z2 = b2 * x - a2 * y

      // Prevent poisoned or denormal delay state from silencing or degrading a band permanently.
      if !y.isFinite || !z1.isFinite || !z2.isFinite {
        y = 0.0
        z1 = 0.0
        z2 = 0.0
      } else {
        z1 = EqualizerDSP.flushDenormal(z1)
        z2 = EqualizerDSP.flushDenormal(z2)
      }

      delayState[dBase].store(z1.bitPattern, ordering: .relaxed)
      delayState[dBase + 1].store(z2.bitPattern, ordering: .relaxed)
      x = y
    }

    return Float(EqualizerDSP.softLimit(x))
  }

  /// Real-time audio buffer processor: zero allocations, zero locks, zero concurrency.
  ///
  /// Copies from the trailing `trailingTapCount` buffers of `input`, runs the 5-band biquad EQ
  /// (or passes samples directly when bypassed), handles interleaved and non-interleaved layouts
  /// independently, and zeros every unfilled output frame/channel.
  func process(
    inputBufferCount: Int,
    trailingTapCount: Int,
    inputAt: (Int) -> EqualizerBufferView,
    outputBufferCount: Int,
    outputAt: (Int) -> EqualizerMutableBufferView
  ) {
    guard inputBufferCount > 0, trailingTapCount > 0, outputBufferCount > 0 else {
      Self.zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    let tapStart = max(0, inputBufferCount - trailingTapCount)
    let activeTapBuffers = inputBufferCount - tapStart
    guard activeTapBuffers > 0 else {
      Self.zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    let firstIn = inputAt(tapStart)
    let firstOut = outputAt(0)
    guard firstIn.channels > 0, firstOut.channels > 0 else {
      Self.zeroAll(outputBufferCount: outputBufferCount, outputAt: outputAt)
      return
    }

    refreshCachedCoefficientsIfNeeded()
    let bypass = isBypassed

    let inFrames = firstIn.samples.count / firstIn.channels
    let outFrames = firstOut.samples.count / firstOut.channels
    let frames = min(inFrames, outFrames)

    let isInputInterleaved = activeTapBuffers == 1 && firstIn.channels > 1
    let isOutputInterleaved = outputBufferCount == 1 && firstOut.channels > 1
    let inputChannelCount = isInputInterleaved ? firstIn.channels : activeTapBuffers
    let outputChannelCount = isOutputInterleaved ? firstOut.channels : outputBufferCount

    for frame in 0..<frames {
      for channel in 0..<outputChannelCount {
        let sourceChannel: Int
        if channel < inputChannelCount {
          sourceChannel = channel
        } else if inputChannelCount == 1 {
          sourceChannel = 0
        } else {
          Self.writeSample(
            0.0, frame: frame, channel: channel, isInterleaved: isOutputInterleaved,
            outputAt: outputAt)
          continue
        }

        let raw = Self.readSample(
          frame: frame, channel: sourceChannel, tapStart: tapStart,
          isInterleaved: isInputInterleaved, inputAt: inputAt)
        let output: Float
        if bypass {
          output = raw.isFinite ? raw : 0.0
        } else if channel < EqualizerDSP.maxChannels {
          output = processSample(raw, channel: channel)
        } else {
          output = 0.0
        }
        Self.writeSample(
          output, frame: frame, channel: channel, isInterleaved: isOutputInterleaved,
          outputAt: outputAt)
      }
    }

    // Zero any trailing output frames beyond `frames` and any extra channels inside multi-channel
    // non-interleaved output buffers so stale hardware audio never leaks.
    for outIndex in 0..<outputBufferCount {
      let out = outputAt(outIndex)
      if !isOutputInterleaved && out.channels > 1 {
        for frame in 0..<frames {
          let base = frame * out.channels
          for ch in 1..<out.channels {
            let idx = base + ch
            if idx < out.samples.count {
              out.samples[idx] = 0.0
            }
          }
        }
      }
      let startSample = frames * out.channels
      if startSample < out.samples.count {
        for idx in startSample..<out.samples.count {
          out.samples[idx] = 0.0
        }
      }
    }
  }

  private static func zeroAll(
    outputBufferCount: Int, outputAt: (Int) -> EqualizerMutableBufferView
  ) {
    for outIndex in 0..<outputBufferCount {
      let out = outputAt(outIndex)
      for idx in 0..<out.samples.count {
        out.samples[idx] = 0.0
      }
    }
  }

  private static func readSample(
    frame: Int,
    channel: Int,
    tapStart: Int,
    isInterleaved: Bool,
    inputAt: (Int) -> EqualizerBufferView
  ) -> Float {
    if isInterleaved {
      let buf = inputAt(tapStart)
      let index = frame * buf.channels + channel
      guard index >= 0, index < buf.samples.count else { return 0.0 }
      return buf.samples[index]
    } else {
      let buf = inputAt(tapStart + channel)
      let index = frame * buf.channels
      guard index >= 0, index < buf.samples.count else { return 0.0 }
      return buf.samples[index]
    }
  }

  private static func writeSample(
    _ value: Float,
    frame: Int,
    channel: Int,
    isInterleaved: Bool,
    outputAt: (Int) -> EqualizerMutableBufferView
  ) {
    if isInterleaved {
      let buf = outputAt(0)
      let index = frame * buf.channels + channel
      guard index >= 0, index < buf.samples.count else { return }
      buf.samples[index] = value
    } else {
      let buf = outputAt(channel)
      let index = frame * buf.channels
      guard index >= 0, index < buf.samples.count else { return }
      buf.samples[index] = value
    }
  }

  private static func computeCoefficients(gains: [Double], sampleRate: Double)
    -> [BiquadCoefficients]
  {
    EqualizerBand.all.map { band in
      let gain = band.index < gains.count ? gains[band.index] : 0.0
      return BiquadCoefficients.peaking(
        frequencyHz: band.frequencyHz,
        gainDB: gain,
        q: EqualizerDSP.defaultQ,
        sampleRate: sampleRate
      )
    }
  }

  private static func coeffValue(_ bands: [BiquadCoefficients], at flatIndex: Int) -> Double {
    let band = flatIndex / 5
    let slot = flatIndex % 5
    guard band < bands.count else { return slot == 0 ? 1.0 : 0.0 }
    let c = bands[band]
    return switch slot {
    case 0: c.b0
    case 1: c.b1
    case 2: c.b2
    case 3: c.a1
    case 4: c.a2
    default: 0.0
    }
  }
}

/// Zero-allocation input audio buffer view passed to `EqualizerDSPState.process`.
struct EqualizerBufferView {
  let samples: UnsafeBufferPointer<Float>
  let channels: Int
}

/// Zero-allocation mutable output audio buffer view passed to `EqualizerDSPState.process`.
struct EqualizerMutableBufferView {
  let samples: UnsafeMutableBufferPointer<Float>
  let channels: Int
}
