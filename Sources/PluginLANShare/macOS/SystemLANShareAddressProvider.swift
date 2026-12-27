#if os(macOS)
  import Darwin
  import Foundation

  /// Discovers active IPv4 LAN interface addresses via POSIX `getifaddrs`.
  struct SystemLANShareAddressProvider: LANShareAddressProvider {
    func availableAddresses() -> [LANShareAddress] {
      var head: UnsafeMutablePointer<ifaddrs>?
      guard getifaddrs(&head) == 0, let first = head else {
        return []
      }
      defer { freeifaddrs(head) }

      var results: [LANShareAddress] = []
      var cursor: UnsafeMutablePointer<ifaddrs>? = first

      while let entry = cursor {
        defer { cursor = entry.pointee.ifa_next }

        let flags = Int32(entry.pointee.ifa_flags)
        let isUp = (flags & IFF_UP) != 0
        let isRunning = (flags & IFF_RUNNING) != 0
        let isLoopback = (flags & IFF_LOOPBACK) != 0
        guard isUp, isRunning, !isLoopback else { continue }

        guard let rawAddr = entry.pointee.ifa_addr,
          let rawName = entry.pointee.ifa_name,
          rawAddr.pointee.sa_family == UInt8(AF_INET)
        else {
          continue
        }

        let name = String(cString: rawName)
        var address = rawAddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
          $0.pointee.sin_addr
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else {
          continue
        }

        let ip = buffer.withUnsafeBufferPointer { pointer -> String in
          guard let base = pointer.baseAddress else { return "" }
          return String(cString: base)
        }
        guard LANShareAddressSelector.isUsableBindAddress(ip) else { continue }

        results.append(LANShareAddress(interfaceName: name, ipAddress: ip))
      }

      return results
    }
  }
#endif
