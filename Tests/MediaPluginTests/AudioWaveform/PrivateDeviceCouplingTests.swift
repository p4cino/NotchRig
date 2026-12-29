import Testing

@testable import PluginAudioOutput
@testable import PluginAudioWaveform

/// The two plugins cannot import each other, so they share a UID prefix by convention only.
struct AudioWaveformPrivateDeviceCouplingTests {
  @Test func theOutputListHidesTheWaveformsAggregateDevice() {
    let uid = ProcessTapNaming.aggregateUIDPrefix + "0F6A3C1E"
    #expect(!AudioOutputDevice.isListable(uid: uid, isHidden: false))
  }
}
