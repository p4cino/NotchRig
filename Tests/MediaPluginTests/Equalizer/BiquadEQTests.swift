import Foundation
import Testing

@testable import PluginAudioOutput
@testable import PluginEqualizer

struct EqualizerBiquadEQTests {
  private let sampleRate = 48_000.0

  @Test func outputListHidesEqualizerAggregateDevice() {
    let uid = EqualizerNaming.aggregateUIDPrefix + "12345678"
    #expect(!AudioOutputDevice.isListable(uid: uid, isHidden: false))
  }

  @Test func allPresetsHaveFiveValidGains() {
    #expect(EqualizerBand.all.map(\.frequencyHz) == [60, 230, 910, 3_600, 14_000])
    for preset in EqualizerPreset.allCases {
      #expect(preset.gains.count == 5)
      for gain in preset.gains {
        #expect(gain >= EqualizerBand.minGainDB && gain <= EqualizerBand.maxGainDB)
      }
    }
    #expect(EqualizerPreset.builtIn.count == 6)
    #expect(EqualizerPreset.allCases.count == 7)
  }

  @Test func flatPresetIsExactUnityPassthrough() {
    let dsp = EqualizerDSPState(gains: EqualizerPreset.flat.gains, sampleRate: sampleRate)
    for coeff in dsp.currentCoefficients() {
      #expect(coeff == .unity)
    }

    let input: [Float] = [0.0, 0.25, -0.5, 0.75, -0.25, 0.1]
    var output = Array(repeating: Float(99.0), count: input.count)
    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        dsp.process(
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in EqualizerBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in EqualizerMutableBufferView(samples: outPtr, channels: 2) })
      }
    }
    #expect(output == input)
  }

  @Test func eachBandHitsTargetDBAtCenterFrequency() {
    for band in EqualizerBand.all {
      for targetDB in [12.0, -12.0, 6.0, -6.0] {
        let coeffs = BiquadCoefficients.peaking(
          frequencyHz: band.frequencyHz, gainDB: targetDB, sampleRate: sampleRate)
        #expect(coeffs.isFinite)
        let measured = coeffs.magnitudeDB(at: band.frequencyHz, sampleRate: sampleRate)
        #expect(abs(measured - targetDB) < 0.05)
      }
    }
  }

  @Test func nyquistGuardReturnsUnityAtLowSampleRate() {
    // 0.45 * 30_000 = 13_500 < 14_000 Hz, so the 14 kHz band must fall back to unity.
    let coeffs = BiquadCoefficients.peaking(
      frequencyHz: 14_000.0, gainDB: 12.0, sampleRate: 30_000.0)
    #expect(coeffs == .unity)
  }

  @Test func sineWaveRMSGainMatchesTheoreticalResponse() {
    let dsp = EqualizerDSPState(gains: [0, 0, 12, 0, 0], sampleRate: sampleRate)
    let freq = 910.0
    let frames = 4_800
    let amplitude: Double = 0.1  // stays well below soft limiter knee (0.9)

    var input = [Float]()
    input.reserveCapacity(frames * 2)
    for n in 0..<frames {
      let s = Float(amplitude * sin(2.0 * Double.pi * freq * Double(n) / sampleRate))
      input.append(s)
      input.append(s)
    }
    var output = Array(repeating: Float(0), count: frames * 2)

    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        dsp.process(
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in EqualizerBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in EqualizerMutableBufferView(samples: outPtr, channels: 2) })
      }
    }

    // Measure steady-state RMS over the second half (after transient settles).
    let startFrame = frames / 2
    var inEnergy = 0.0
    var outEnergy = 0.0
    for frame in startFrame..<frames {
      let x = Double(input[frame * 2])
      let y = Double(output[frame * 2])
      inEnergy += x * x
      outEnergy += y * y
    }
    let measuredDB = 10.0 * log10(outEnergy / inEnergy)
    let theoreticalDB = EqualizerDSP.totalMagnitudeDB(
      coefficients: dsp.currentCoefficients(), at: freq, sampleRate: sampleRate)
    #expect(abs(measuredDB - theoreticalDB) < 0.15)
    #expect(abs(measuredDB - 12.0) < 0.25)
  }

  @Test func softLimiterIsLinearBelowKneeAndStrictlyBounded() {
    #expect(EqualizerDSP.softLimit(0.5) == 0.5)
    #expect(EqualizerDSP.softLimit(-0.9) == -0.9)
    let kneePos = EqualizerDSP.softLimit(1.0)
    #expect(kneePos > 0.9 && kneePos < 1.0)
    let kneeNeg = EqualizerDSP.softLimit(-1.0)
    #expect(kneeNeg < -0.9 && kneeNeg > -1.0)
    let extremePos = EqualizerDSP.softLimit(5.0)
    #expect(extremePos > 0.99 && extremePos <= 1.0)
    let extremeNeg = EqualizerDSP.softLimit(-5.0)
    #expect(extremeNeg < -0.99 && extremeNeg >= -1.0)
    #expect(EqualizerDSP.softLimit(.nan) == 0.0)
    #expect(EqualizerDSP.softLimit(.infinity) == 0.0)
  }

  @Test func nanInputRecoversWithoutPoisoningFilterState() {
    let dsp = EqualizerDSPState(gains: [6, 3, 0, 3, 6], sampleRate: sampleRate)
    let badInput: [Float] = [.nan, .infinity, 0.2, 0.2, 0.2, 0.2]
    var output = Array(repeating: Float(0), count: badInput.count)

    badInput.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        dsp.process(
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in EqualizerBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in EqualizerMutableBufferView(samples: outPtr, channels: 2) })
      }
    }

    #expect(output.allSatisfy { $0.isFinite })
    #expect(output[4] != 0.0)
    #expect(output[5] != 0.0)
  }

  @Test func bypassPassesSamplesUnmodifiedAndZerosExtraChannels() {
    let dsp = EqualizerDSPState(
      gains: [12, 12, 12, 12, 12], sampleRate: sampleRate, isBypassed: true)
    let input: [Float] = [0.3, -0.3, 0.6, -0.6]
    var output: [Float] = [9, 9, 9, 9, 9, 9]
    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        dsp.process(
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in EqualizerBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in EqualizerMutableBufferView(samples: outPtr, channels: 2) })
      }
    }
    #expect(output[0] == 0.3)
    #expect(output[1] == -0.3)
    #expect(output[2] == 0.6)
    #expect(output[3] == -0.6)
    #expect(output[4] == 0.0)
    #expect(output[5] == 0.0)
  }

  @Test func tapSessionTearsDownInExactOrderAndReconfiguresSampleRate() {
    let r1 = EqualizerTapRecorder()
    r1.setFormat(EqualizerTapFormat(sampleRate: 44_100, channelCount: 2))
    let dsp = EqualizerDSPState()
    let s1 = EqualizerTapSession(backend: r1.makeBackend(), dsp: dsp)
    #expect(throws: Never.self) { try s1.start(gains: EqualizerPreset.bassBoost.gains) }
    #expect(s1.isRunning)
    #expect(dsp.sampleRate == 44_100)
    s1.stop()
    s1.stop()
    #expect(r1.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    let r2 = EqualizerTapRecorder()
    r2.setFailure(at: .startIO, error: .startFailed(-42))
    let s2 = EqualizerTapSession(backend: r2.makeBackend(), dsp: EqualizerDSPState())
    #expect(throws: EqualizerError.startFailed(-42)) {
      try s2.start(gains: EqualizerPreset.rock.gains)
    }
    #expect(r2.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    let r3 = EqualizerTapRecorder()
    r3.setFailure(at: .createTap, error: .selfProcessUnavailable)
    let s3 = EqualizerTapSession(backend: r3.makeBackend(), dsp: EqualizerDSPState())
    #expect(throws: EqualizerError.selfProcessUnavailable) {
      try s3.start(gains: EqualizerPreset.flat.gains)
    }
    #expect(r3.teardownEvents.isEmpty)

    let r4 = EqualizerTapRecorder()
    do {
      let s4 = EqualizerTapSession(backend: r4.makeBackend(), dsp: EqualizerDSPState())
      #expect(throws: Never.self) { try s4.start(gains: EqualizerPreset.vocal.gains) }
    }
    #expect(r4.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test func seqlockNeverExposesTornCoefficientBankUnderConcurrentUpdates() {
    let bankA = EqualizerPreset.flat.gains
    let bankB = EqualizerPreset.rock.gains
    let expectedA = EqualizerBand.all.map {
      BiquadCoefficients.peaking(
        frequencyHz: $0.frequencyHz, gainDB: bankA[$0.index], sampleRate: sampleRate)
    }
    let expectedB = EqualizerBand.all.map {
      BiquadCoefficients.peaking(
        frequencyHz: $0.frequencyHz, gainDB: bankB[$0.index], sampleRate: sampleRate)
    }
    let dsp = EqualizerDSPState(gains: bankA, sampleRate: sampleRate)

    let done = DispatchGroup()
    done.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      for i in 0..<20_000 {
        dsp.updateGains(i.isMultiple(of: 2) ? bankB : bankA)
      }
      done.leave()
    }

    var tornCount = 0
    for _ in 0..<20_000 {
      let snapshot = dsp.currentCoefficients()
      if snapshot != expectedA && snapshot != expectedB {
        tornCount += 1
      }
    }
    done.wait()
    #expect(tornCount == 0)
  }
}
