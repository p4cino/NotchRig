import Foundation
import Testing

@testable import PluginNotifications

@Suite("NotificationFilterPolicy")
struct NotificationFilterPolicyTests {
  @Test func allModeAllowsEveryBundleID() {
    let policy = NotificationFilterPolicy(mode: .all)
    #expect(policy.allows(bundleID: "com.apple.mail"))
    #expect(policy.allows(bundleID: ""))
    #expect(policy.allows(bundleID: "  COM.SLACK.MAC  "))
  }

  @Test func allowListIsCaseInsensitiveAndTrimmed() {
    var policy = NotificationFilterPolicy(
      mode: .allowList,
      allowList: ["  Com.Apple.Mail \n", "", "   ", "com.tinyspeck.slackmacgap"]
    )
    #expect(policy.allowList == ["com.apple.mail", "com.tinyspeck.slackmacgap"])
    #expect(policy.allows(bundleID: "COM.APPLE.MAIL"))
    #expect(policy.allows(bundleID: "  com.tinyspeck.SlackMacGap  "))
    #expect(!policy.allows(bundleID: "com.example.other"))
    #expect(!policy.allows(bundleID: ""))

    let addedFirst = policy.addBundleID("  NET.WHATSAPP.WhatsApp ", to: .allowList)
    let addedDuplicate = policy.addBundleID("net.whatsapp.whatsapp", to: .allowList)
    #expect(addedFirst)
    #expect(!addedDuplicate)
    #expect(policy.allows(bundleID: "net.whatsapp.whatsapp"))

    policy.removeBundleID("  COM.APPLE.MAIL ", from: .allowList)
    #expect(!policy.allows(bundleID: "com.apple.mail"))
  }

  @Test func denyListBlocksMatchingBundleIDsCaseInsensitively() {
    var policy = NotificationFilterPolicy(
      mode: .denyList,
      denyList: ["  Com.Example.NoisyApp  "]
    )
    #expect(!policy.allows(bundleID: "com.example.noisyapp"))
    #expect(!policy.allows(bundleID: "  COM.EXAMPLE.NOISYAPP\t"))
    #expect(policy.allows(bundleID: "com.apple.messages"))
    #expect(policy.allows(bundleID: ""))

    policy.removeBundleID("COM.EXAMPLE.NOISYAPP", from: .denyList)
    #expect(policy.allows(bundleID: "com.example.noisyapp"))
  }

  @Test func emptyAllowListBlocksAll() {
    let policy = NotificationFilterPolicy(mode: .allowList, allowList: [])
    #expect(!policy.allows(bundleID: "com.apple.mail"))
  }

  @Test func decodingNormalizesMixedCaseAndWhitespace() throws {
    let raw = """
      {"mode":"allowList","allowList":["  Com.Apple.Mail  ","   ","com.Example.App"],"denyList":["  COM.DENY.APP "]}
      """
    let decoded = try JSONDecoder().decode(NotificationFilterPolicy.self, from: Data(raw.utf8))
    #expect(decoded.mode == .allowList)
    #expect(decoded.allowList == ["com.apple.mail", "com.example.app"])
    #expect(decoded.denyList == ["com.deny.app"])
  }

  @Test func directMutationNormalizesSets() {
    var policy = NotificationFilterPolicy(mode: .denyList)
    policy.denyList = ["  COM.FOO.BAR ", "", "\t"]
    #expect(policy.denyList == ["com.foo.bar"])
  }

  @Test func formatAndBidiCharactersCannotBypassDenyList() {
    let policy = NotificationFilterPolicy(mode: .denyList, denyList: ["com.apple.mail"])
    #expect(!policy.allows(bundleID: "com.apple.mail\u{200B}"))
    #expect(!policy.allows(bundleID: "\u{202E}com.apple.mail\u{2069}"))
    #expect(!policy.allows(bundleID: "\u{FEFF}COM.APPLE.MAIL\u{200C}\u{200D}\u{061C}"))
    #expect(NotificationFilterPolicy.normalizeBundleID("  \u{200B}\u{202A}\u{FEFF}  ") == nil)
    #expect(NotificationItem.normalizeBundleID("com.apple.mail\nfoo") == "com.apple.mailfoo")
    #expect(NotificationItem.normalizeBundleID("com.apple.mail\u{2028}bar") == "com.apple.mailbar")
  }
}
