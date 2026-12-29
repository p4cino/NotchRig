import Foundation
import NotchHTTP
import Testing

@Suite struct NotchHTTPTests {
  private func policy(
    allowedHosts: Set<String>? = nil,
    requireHTTPS: Bool = true,
    rejectCredentialsInURL: Bool = true,
    redirectPolicy: NotchHTTPRedirectPolicy = .refuse
  ) -> NotchHTTPPolicy {
    NotchHTTPPolicy(
      allowedHosts: allowedHosts,
      requireHTTPS: requireHTTPS,
      rejectCredentialsInURL: rejectCredentialsInURL,
      redirectPolicy: redirectPolicy,
      maxResponseBytes: 1024
    )
  }

  @Test func acceptsValidHTTPSURL() throws {
    let url = try #require(URL(string: "https://api.example.com/v1/items?limit=10"))
    try NotchHTTPURLValidator.validate(url, against: policy())
  }

  @Test func rejectsHTTPWhenHTTPSRequired() throws {
    let url = try #require(URL(string: "http://api.example.com/v1/items"))
    #expect(throws: NotchHTTPError.insecureURL(url)) {
      try NotchHTTPURLValidator.validate(url, against: policy())
    }
  }

  @Test func allowsHTTPOnlyWhenHTTPSNotRequired() throws {
    let httpURL = try #require(URL(string: "http://api.example.com/v1/items"))
    try NotchHTTPURLValidator.validate(httpURL, against: policy(requireHTTPS: false))

    let fileURL = try #require(URL(string: "file:///etc/passwd"))
    #expect(throws: NotchHTTPError.insecureURL(fileURL)) {
      try NotchHTTPURLValidator.validate(fileURL, against: policy(requireHTTPS: false))
    }
  }

  @Test func rejectsEmbeddedCredentials() throws {
    let userURL = try #require(URL(string: "https://alice@api.example.com/data"))
    #expect(throws: NotchHTTPError.insecureURL(userURL)) {
      try NotchHTTPURLValidator.validate(userURL, against: policy())
    }

    let userPassURL = try #require(URL(string: "https://alice:secret@api.example.com/data"))
    #expect(throws: NotchHTTPError.insecureURL(userPassURL)) {
      try NotchHTTPURLValidator.validate(userPassURL, against: policy())
    }

    let emptyCredURL = try #require(URL(string: "https://:@api.example.com/data"))
    #expect(throws: NotchHTTPError.insecureURL(emptyCredURL)) {
      try NotchHTTPURLValidator.validate(emptyCredURL, against: policy())
    }
  }

  @Test func allowsCredentialsOnlyWhenExplicitlyPermitted() throws {
    let url = try #require(URL(string: "https://alice:secret@api.example.com/data"))
    try NotchHTTPURLValidator.validate(url, against: policy(rejectCredentialsInURL: false))
  }

  @Test func matchesAllowedHostsCaseInsensitivelyAndRejectsOthers() throws {
    let restricted = policy(allowedHosts: ["API.Example.com", "cdn.example.net"])
    let matching = try #require(URL(string: "https://api.example.com/v1"))
    try NotchHTTPURLValidator.validate(matching, against: restricted)

    let upperHost = try #require(URL(string: "https://CDN.EXAMPLE.NET/file.json"))
    try NotchHTTPURLValidator.validate(upperHost, against: restricted)

    let evil = try #require(URL(string: "https://evil.example.com/v1"))
    #expect(throws: NotchHTTPError.disallowedHost("evil.example.com")) {
      try NotchHTTPURLValidator.validate(evil, against: restricted)
    }

    let trailingDot = try #require(URL(string: "https://api.example.com./v1"))
    #expect(throws: NotchHTTPError.disallowedHost("api.example.com.")) {
      try NotchHTTPURLValidator.validate(trailingDot, against: restricted)
    }
  }

  @Test func handlesExplicitPortsAndEmptyHost() throws {
    let restricted = policy(allowedHosts: ["api.example.com"])

    let defaultPort = try #require(URL(string: "https://api.example.com:443/v1"))
    try NotchHTTPURLValidator.validate(defaultPort, against: restricted)

    let customPort = try #require(URL(string: "https://api.example.com:8443/v1"))
    try NotchHTTPURLValidator.validate(customPort, against: restricted)

    let emptyHost = try #require(URL(string: "https:///path"))
    #expect(throws: NotchHTTPError.disallowedHost("")) {
      try NotchHTTPURLValidator.validate(emptyHost, against: restricted)
    }
  }

  @Test func enforcesRedirectPolicies() throws {
    let httpsURL = try #require(URL(string: "https://cdn.example.com/asset"))
    let upperHTTPSURL = try #require(URL(string: "https://CDN.EXAMPLE.COM:443/asset"))
    let otherHostURL = try #require(URL(string: "https://other.example.org/asset"))
    let httpURL = try #require(URL(string: "http://cdn.example.com/asset"))
    let credURL = try #require(URL(string: "https://user:pass@cdn.example.com/asset"))

    let refusePolicy = policy(redirectPolicy: .refuse)
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: httpsURL, against: refusePolicy))

    let httpsOnlyPolicy = policy(requireHTTPS: false, redirectPolicy: .httpsOnly)
    #expect(NotchHTTPURLValidator.allowsRedirect(to: httpsURL, against: httpsOnlyPolicy))
    #expect(NotchHTTPURLValidator.allowsRedirect(to: otherHostURL, against: httpsOnlyPolicy))
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: httpURL, against: httpsOnlyPolicy))
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: credURL, against: httpsOnlyPolicy))

    let hostPolicy = policy(
      requireHTTPS: false,
      rejectCredentialsInURL: false,
      redirectPolicy: .allowedHosts(["cdn.example.com"])
    )
    #expect(NotchHTTPURLValidator.allowsRedirect(to: httpsURL, against: hostPolicy))
    #expect(NotchHTTPURLValidator.allowsRedirect(to: upperHTTPSURL, against: hostPolicy))
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: otherHostURL, against: hostPolicy))
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: httpURL, against: hostPolicy))
    #expect(!NotchHTTPURLValidator.allowsRedirect(to: credURL, against: hostPolicy))
  }
}
