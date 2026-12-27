import Foundation
import Testing

@testable import PluginLANShare

@Suite("LANShareRouter, ConnectionGate, and AddressSelector")
struct LANShareRouterAndAddressTests {
  private let token = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk012345"

  @Test("Routes only GET and HEAD on exact token; 405 for other methods on valid token")
  func validRouteMethods() {
    let getReq = LANShareHTTPRequest(
      method: "GET",
      target: "/download/\(token)",
      version: "HTTP/1.1",
      headers: ["host": "192.168.1.5:55555"]
    )
    #expect(
      LANShareRouter.route(
        request: getReq, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
      ) == .serveFile(isHead: false)
    )

    let headReq = LANShareHTTPRequest(
      method: "HEAD",
      target: "/download/\(token)",
      version: "HTTP/1.1",
      headers: ["host": "192.168.1.5:55555"]
    )
    #expect(
      LANShareRouter.route(
        request: headReq, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
      ) == .serveFile(isHead: true)
    )

    for method in ["POST", "PUT", "DELETE", "PATCH", "OPTIONS"] {
      let req = LANShareHTTPRequest(
        method: method,
        target: "/download/\(token)",
        version: "HTTP/1.1",
        headers: ["host": "192.168.1.5:55555"]
      )
      #expect(
        LANShareRouter.route(
          request: req, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
        ) == .methodNotAllowed
      )
    }
  }

  @Test(
    "Returns uniform 404 for wrong token, traversal, encoded slashes, NUL, queries, and Host mismatch"
  )
  func rejectsInvalidTargetsAndHost() {
    let wrongToken = "ZBCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk012345"
    let badTargets = [
      "/download/\(wrongToken)",
      "/download/..",
      "/download/../etc/passwd",
      "/download/%2e%2e/etc/passwd",
      "/download/\(token)/extra",
      "/download/\(token)%2fextra",
      "/download/\(token)\\extra",
      "/download/\(token)?foo=bar",
      "/download/\(token)#frag",
      "/download/\(token)\0",
      "/downloads/\(token)",
      "/",
      "/etc/passwd",
    ]

    for target in badTargets {
      let req = LANShareHTTPRequest(
        method: "GET",
        target: target,
        version: "HTTP/1.1",
        headers: ["host": "192.168.1.5:55555"]
      )
      #expect(
        LANShareRouter.route(
          request: req, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
        ) == .notFound
      )
    }

    // Wrong token with POST must also return uniform 404 (no route oracle).
    let wrongPost = LANShareHTTPRequest(
      method: "POST",
      target: "/download/\(wrongToken)",
      version: "HTTP/1.1",
      headers: ["host": "192.168.1.5:55555"]
    )
    #expect(
      LANShareRouter.route(
        request: wrongPost, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
      ) == .notFound
    )

    // DNS rebinding / mismatched Host header returns uniform 404.
    let badHost = LANShareHTTPRequest(
      method: "GET",
      target: "/download/\(token)",
      version: "HTTP/1.1",
      headers: ["host": "attacker.example:55555"]
    )
    #expect(
      LANShareRouter.route(
        request: badHost, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: 55555
      ) == .notFound
    )
  }

  @Test("Host check fails closed when the bound port is not known yet")
  func hostCheckFailsClosedWithoutPort() {
    let request = LANShareHTTPRequest(
      method: "GET",
      target: "/download/\(token)",
      version: "HTTP/1.1",
      headers: ["host": "192.168.1.5:55555"]
    )
    #expect(
      LANShareRouter.route(
        request: request, expectedToken: token, expectedHost: "192.168.1.5", expectedPort: nil
      ) == .notFound
    )
  }

  @Test("Connection gate caps concurrent slots at 4 and releases idempotently")
  func connectionGateCap() {
    var gate = LANShareConnectionGate(maxConcurrent: 4)
    let ids = (0..<5).map { _ in UUID() }

    let acquired0 = gate.tryAcquire(ids[0])
    let acquired1 = gate.tryAcquire(ids[1])
    let acquired2 = gate.tryAcquire(ids[2])
    let acquired3 = gate.tryAcquire(ids[3])
    let acquired4 = gate.tryAcquire(ids[4])
    #expect(acquired0)
    #expect(acquired1)
    #expect(acquired2)
    #expect(acquired3)
    #expect(!acquired4)
    #expect(gate.activeCount == 4)

    // Releasing an active ID frees one slot; releasing again is a no-op.
    gate.release(ids[1])
    gate.release(ids[1])
    #expect(gate.activeCount == 3)
    let reacquired4 = gate.tryAcquire(ids[4])
    #expect(reacquired4)
    #expect(gate.activeCount == 4)

    let drained = gate.drainAll()
    #expect(drained.count == 4)
    #expect(gate.activeCount == 0)
  }

  @Test(
    "Address selector skips loopback, link-local, unspecified, multicast, and virtual interfaces")
  func addressSelection() {
    let candidates = [
      LANShareAddress(interfaceName: "lo0", ipAddress: "127.0.0.1"),
      LANShareAddress(interfaceName: "en0", ipAddress: "127.0.1.1"),
      LANShareAddress(interfaceName: "en0", ipAddress: "169.254.12.34"),
      LANShareAddress(interfaceName: "en0", ipAddress: "0.0.0.0"),
      LANShareAddress(interfaceName: "en0", ipAddress: "224.0.0.1"),
      LANShareAddress(interfaceName: "en0", ipAddress: "240.0.0.1"),
      LANShareAddress(interfaceName: "utun3", ipAddress: "10.8.0.2"),
      LANShareAddress(interfaceName: "awdl0", ipAddress: "192.168.50.1"),
      LANShareAddress(interfaceName: "bridge0", ipAddress: "192.168.64.1"),
      LANShareAddress(interfaceName: "en5", ipAddress: "172.16.0.9"),
      LANShareAddress(interfaceName: "en0", ipAddress: "192.168.1.42"),
    ]

    let best = LANShareAddressSelector.selectBest(from: candidates)
    #expect(best == LANShareAddress(interfaceName: "en0", ipAddress: "192.168.1.42"))

    let onlyInvalid = [
      LANShareAddress(interfaceName: "lo0", ipAddress: "127.0.0.1"),
      LANShareAddress(interfaceName: "en0", ipAddress: "169.254.1.2"),
      LANShareAddress(interfaceName: "utun0", ipAddress: "10.0.0.2"),
      LANShareAddress(interfaceName: "en0", ipAddress: "010.0.0.1"),
    ]
    #expect(LANShareAddressSelector.selectBest(from: onlyInvalid) == nil)
  }

  @Test("Address selector restricts bind addresses strictly to RFC 1918 private LAN IPv4")
  func rejectsPublicAndCGNATAddresses() {
    for allowed in ["10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.254", "192.168.1.42"] {
      #expect(LANShareAddressSelector.isUsableBindAddress(allowed))
      #expect(LANShareAddressSelector.isRFC1918(allowed))
    }

    for rejected in [
      "203.0.113.10",
      "8.8.8.8",
      "100.64.0.1",
      "100.127.255.254",
      "172.15.255.255",
      "172.32.0.1",
      "127.0.0.1",
      "169.254.1.2",
      "0.0.0.0",
      "224.0.0.1",
      "240.0.0.1",
    ] {
      #expect(!LANShareAddressSelector.isUsableBindAddress(rejected))
      #expect(!LANShareAddressSelector.isRFC1918(rejected))
    }

    let publicAndCGNATOnly = [
      LANShareAddress(interfaceName: "en0", ipAddress: "203.0.113.10"),
      LANShareAddress(interfaceName: "en1", ipAddress: "8.8.8.8"),
      LANShareAddress(interfaceName: "en2", ipAddress: "100.64.0.1"),
    ]
    #expect(LANShareAddressSelector.selectBest(from: publicAndCGNATOnly) == nil)

    let publicOnEn0PrivateOnEn5 = [
      LANShareAddress(interfaceName: "en0", ipAddress: "203.0.113.10"),
      LANShareAddress(interfaceName: "en0", ipAddress: "100.64.0.1"),
      LANShareAddress(interfaceName: "en5", ipAddress: "172.16.0.9"),
    ]
    #expect(
      LANShareAddressSelector.selectBest(from: publicOnEn0PrivateOnEn5)
        == LANShareAddress(interfaceName: "en5", ipAddress: "172.16.0.9")
    )
  }
}
