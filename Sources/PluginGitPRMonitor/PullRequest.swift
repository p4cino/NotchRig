import Foundation

/// Identifies one pull request. Hosts and numbers are not secret.
struct PullRequestRef: Hashable, Codable, Sendable, CustomStringConvertible {
  let owner: String
  let repository: String
  let number: Int

  /// Stable text form such as `apple/swift#42`, used as a key and in the interface.
  var id: String { "\(owner)/\(repository)#\(number)" }
  var description: String { id }
}

/// Outcome of a pull request's checks, ordered by how urgently the user must look at it.
enum CIState: Int, Comparable, Hashable, Sendable {
  /// No checks exist, or none has reported yet.
  case none
  case passing
  case pending
  case failing

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

enum PullRequestRole: Hashable, Sendable {
  /// The user opened it and wants to know whether CI is green.
  case authored
  /// Someone asked the user for a review.
  case reviewRequested
}

/// An open pull request. Text fields come from the network, so the parser sanitizes them.
struct PullRequest: Identifiable, Hashable, Sendable {
  let ref: PullRequestRef
  var title: String
  var author: String
  /// Always an `https` URL on github.com, so opening it can never reach another host.
  var url: URL
  var isDraft: Bool
  var role: PullRequestRole
  var ci: CIState
  var hasConflicts: Bool
  var updatedAt: Date?

  var id: String { ref.id }
}

/// What GitHub allows the token to do, taken from the `x-ratelimit-*` headers.
struct RateLimit: Hashable, Sendable {
  var remaining: Int
  var resetAt: Date
}

/// Everything one poll learned.
struct PullRequestSnapshot: Hashable, Sendable {
  var authored: [PullRequest]
  var reviewRequests: [PullRequest]
  var fetchedAt: Date
  var rateLimit: RateLimit?

  static func empty(at date: Date) -> Self {
    Self(authored: [], reviewRequests: [], fetchedAt: date, rateLimit: nil)
  }
}
