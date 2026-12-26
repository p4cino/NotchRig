#if canImport(CoreAudio)
  import CoreAudio
  import Testing

  @testable import PluginAudioOutput

  /// The plain-Swift transport codes must be the ones CoreAudio defines.
  struct AudioOutputCoreAudioConstantsTests {
    @Test func rawTransportCodesMatchCoreAudio() {
      #expect(AudioOutputTransport.RawType.builtIn == kAudioDeviceTransportTypeBuiltIn)
      #expect(AudioOutputTransport.RawType.bluetooth == kAudioDeviceTransportTypeBluetooth)
      #expect(AudioOutputTransport.RawType.bluetoothLE == kAudioDeviceTransportTypeBluetoothLE)
      #expect(AudioOutputTransport.RawType.usb == kAudioDeviceTransportTypeUSB)
      #expect(AudioOutputTransport.RawType.hdmi == kAudioDeviceTransportTypeHDMI)
      #expect(AudioOutputTransport.RawType.displayPort == kAudioDeviceTransportTypeDisplayPort)
      #expect(AudioOutputTransport.RawType.airPlay == kAudioDeviceTransportTypeAirPlay)
      #expect(AudioOutputTransport.RawType.virtual == kAudioDeviceTransportTypeVirtual)
    }
  }
#endif
