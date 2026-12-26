/// Decides which network interfaces count towards the throughput shown.
///
/// Only up, running `en*` interfaces (Wi-Fi, Ethernet, Thunderbolt and USB adapters) are summed.
/// Loopback, `utun*` VPN tunnels, `awdl*` and bridges would count the same bytes twice or only
/// show local traffic.
enum InterfaceFilter {
  static func isIncluded(_ interface: InterfaceCounters) -> Bool {
    interface.isRunning && interface.name.hasPrefix("en")
  }
}
