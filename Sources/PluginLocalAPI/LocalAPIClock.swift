import NotchPluginSDK

/// Injectable clock for TTL expiration so tests advance time deterministically with zero sleeps.
typealias LocalAPIClock = NotchClock
