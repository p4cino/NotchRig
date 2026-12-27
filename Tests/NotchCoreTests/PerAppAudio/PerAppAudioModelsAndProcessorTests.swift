import Foundation
import Testing

@testable import PluginAudioOutput
@testable import PluginPerAppAudio

struct PerAppAudioModelsAndProcessorTests {
  @Test func outputListHidesPerAppAudioAggregateDevice() {
    let uid = PerAppAudioNaming.aggregateUIDPrefix + "ABCDEF12"
    #expect(!AudioOutputDevice.isListable(uid: uid, isHidden: false))
  }

  @Test func volumePreferenceClampsAndTracksNeedsTap() {
    #expect(AppVolumePreference(volume: -0.5).volume == 0.0)
    #expect(AppVolumePreference(volume: 1.5).volume == 1.0)
    #expect(AppVolumePreference(volume: .nan).volume == 0.0)
    #expect(AppVolumePreference(volume: .infinity).volume == 0.0)

    #expect(!AppVolumePreference(volume: 1.0, isMuted: false).needsTap)
    #expect(AppVolumePreference(volume: 0.99, isMuted: false).needsTap)
    #expect(AppVolumePreference(volume: 1.0, isMuted: true).needsTap)
  }

  @Test func gainStateSeedsSmoothedGainWithoutInitialBurst() {
    let state = PerAppAudioGainState(volume: 0.25, isMuted: false)
    #expect(abs(state.targetGain - 0.25) < 1e-6)
    #expect(abs(state.smoothedGain - 0.25) < 1e-6)

    let muted = PerAppAudioGainState(volume: 0.8, isMuted: true)
    #expect(muted.isMuted)
    #expect(muted.smoothedGain == 0.0)
  }

  @Test func processorScalesInterleavedStereoAndZerosExtraFrames() {
    let state = PerAppAudioGainState(volume: 0.5, isMuted: false)
    let input: [Float] = [1.0, -1.0, 0.5, -0.5]
    var output: [Float] = [9.0, 9.0, 9.0, 9.0, 9.0, 9.0]

    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        PerAppAudioProcessor.process(
          gainState: state,
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in PerAppAudioBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in PerAppAudioMutableBufferView(samples: outPtr, channels: 2) })
      }
    }

    #expect(abs(output[0] - 0.5) < 1e-5)
    #expect(abs(output[1] + 0.5) < 1e-5)
    #expect(abs(output[2] - 0.25) < 1e-5)
    #expect(abs(output[3] + 0.25) < 1e-5)
    // Extra frame past input must be zeroed.
    #expect(output[4] == 0.0)
    #expect(output[5] == 0.0)
  }

  @Test func processorAppliesIdenticalRampToNonInterleavedStereoChannels() {
    let state = PerAppAudioGainState(volume: 1.0, isMuted: false)
    state.update(volume: 0.0, isMuted: false)

    let leftIn: [Float] = [1.0, 1.0, 1.0, 1.0]
    let rightIn: [Float] = [1.0, 1.0, 1.0, 1.0]
    var leftOut: [Float] = [0.0, 0.0, 0.0, 0.0]
    var rightOut: [Float] = [0.0, 0.0, 0.0, 0.0]

    leftIn.withUnsafeBufferPointer { lIn in
      rightIn.withUnsafeBufferPointer { rIn in
        leftOut.withUnsafeMutableBufferPointer { lOut in
          rightOut.withUnsafeMutableBufferPointer { rOut in
            PerAppAudioProcessor.process(
              gainState: state,
              inputBufferCount: 2,
              trailingTapCount: 2,
              inputAt: { idx in
                PerAppAudioBufferView(samples: idx == 0 ? lIn : rIn, channels: 1)
              },
              outputBufferCount: 2,
              outputAt: { idx in
                PerAppAudioMutableBufferView(samples: idx == 0 ? lOut : rOut, channels: 1)
              },
              smoothing: 0.25)
          }
        }
      }
    }

    for frame in 0..<4 {
      #expect(leftOut[frame] == rightOut[frame])
    }
    #expect(leftOut[0] < 1.0)
    #expect(leftOut[3] < leftOut[0])
  }

  @Test func processorSanitizesNonFiniteSamplesAndZerosOnMissingInput() {
    let state = PerAppAudioGainState(volume: 1.0, isMuted: false)
    let input: [Float] = [.nan, .infinity, -.infinity, 0.4]
    var output: [Float] = [1.0, 1.0, 1.0, 1.0]

    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        PerAppAudioProcessor.process(
          gainState: state,
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in PerAppAudioBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in PerAppAudioMutableBufferView(samples: outPtr, channels: 2) })
      }
    }
    #expect(output[0] == 0.0)
    #expect(output[1] == 0.0)
    #expect(output[2] == 0.0)
    #expect(abs(output[3] - 0.4) < 1e-6)

    output = [5.0, 5.0, 5.0, 5.0]
    output.withUnsafeMutableBufferPointer { outPtr in
      PerAppAudioProcessor.process(
        gainState: state,
        inputBufferCount: 0,
        trailingTapCount: 1,
        inputAt: { _ in
          PerAppAudioBufferView(samples: UnsafeBufferPointer(start: nil, count: 0), channels: 0)
        },
        outputBufferCount: 1,
        outputAt: { _ in PerAppAudioMutableBufferView(samples: outPtr, channels: 2) })
    }
    #expect(output.allSatisfy { $0 == 0.0 })
  }

  @Test func processorZerosOutputWhenMuted() {
    let state = PerAppAudioGainState(volume: 0.9, isMuted: true)
    let input: [Float] = [0.8, -0.8, 0.4, -0.4]
    var output: [Float] = [1.0, 1.0, 1.0, 1.0]

    input.withUnsafeBufferPointer { inPtr in
      output.withUnsafeMutableBufferPointer { outPtr in
        PerAppAudioProcessor.process(
          gainState: state,
          inputBufferCount: 1,
          trailingTapCount: 1,
          inputAt: { _ in PerAppAudioBufferView(samples: inPtr, channels: 2) },
          outputBufferCount: 1,
          outputAt: { _ in PerAppAudioMutableBufferView(samples: outPtr, channels: 2) })
      }
    }
    #expect(output.allSatisfy { $0 == 0.0 })
  }

  @Test func tapSessionTearsDownInExactOrderOnStopFailureAndDeinit() {
    // Normal stop
    let r1 = PerAppAudioTapRecorder()
    let s1 = PerAppAudioTapSession(
      backend: r1.makeBackend(), processObjectIDs: [10, 11],
      gainState: PerAppAudioGainState(volume: 0.5))
    #expect(throws: Never.self) { try s1.start() }
    #expect(s1.isRunning)
    s1.stop()
    s1.stop()  // idempotent
    #expect(r1.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    // Failure at startIO rolls back all three
    let r2 = PerAppAudioTapRecorder()
    r2.setFailure(at: .startIO, error: .startFailed(-50))
    let s2 = PerAppAudioTapSession(
      backend: r2.makeBackend(), processObjectIDs: [20],
      gainState: PerAppAudioGainState(volume: 0.5))
    #expect(throws: PerAppAudioError.startFailed(-50)) { try s2.start() }
    #expect(r2.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])

    // Failure at createAggregate rolls back tap only
    let r3 = PerAppAudioTapRecorder()
    r3.setFailure(at: .createAggregate, error: .unsupportedOutputDevice)
    let s3 = PerAppAudioTapSession(
      backend: r3.makeBackend(), processObjectIDs: [30],
      gainState: PerAppAudioGainState(volume: 0.5))
    #expect(throws: PerAppAudioError.unsupportedOutputDevice) { try s3.start() }
    #expect(r3.teardownEvents == [.destroyTap])

    // Deinit tears down
    let r4 = PerAppAudioTapRecorder()
    do {
      let s4 = PerAppAudioTapSession(
        backend: r4.makeBackend(), processObjectIDs: [40],
        gainState: PerAppAudioGainState(volume: 0.5))
      #expect(throws: Never.self) { try s4.start() }
    }
    #expect(r4.teardownEvents == [.stopIO, .destroyAggregate, .destroyTap])
  }

  @Test func processesSortRunningFirstThenDisplayName() {
    let items = [
      AudioProcessInfo(
        bundleID: "com.zeta.app", displayName: "Zeta", objectIDs: [1], isRunningOutput: false),
      AudioProcessInfo(
        bundleID: "com.beta.app", displayName: "Beta", objectIDs: [2], isRunningOutput: true),
      AudioProcessInfo(
        bundleID: "com.alpha.app", displayName: "Alpha", objectIDs: [3], isRunningOutput: true),
    ]
    let sorted = AudioProcessInfo.sorted(items)
    #expect(sorted.map(\.bundleID) == ["com.alpha.app", "com.beta.app", "com.zeta.app"])
  }
}
