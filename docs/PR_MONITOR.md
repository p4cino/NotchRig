# Pull Request monitor

The **Pull Requests** plugin (`PluginGitPRMonitor`) keeps an eye on GitHub for you:

- your open pull requests, each with the state of its checks (failing, running, passing) and a
  badge when it has merge conflicts or is a draft,
- pull requests that people asked you to review, with a dot on the ones you have not seen yet.

In the compact notch it shows a Live Activity for **failing CI** (most urgent), **running CI** and
**new review requests**. All green appears only as a quiet indicator. Click a row to open the pull
request in your browser.

It is on by default, can be turned off in *Settings › Plugins*, and is read-only: it never comments,
approves, merges or changes anything on GitHub.

## Set up

1. Create a token at <https://github.com/settings/tokens>. A fine-grained token needs *read* access
   to *Pull requests*, *Checks* and *Commit statuses* (plus *Metadata*, which GitHub adds itself) on
   the repositories you care about. A classic token needs the `repo` scope for private
   repositories, or no scope for public ones.
2. Open *Settings › Plugins › Pull Requests*, paste the token and press **Save**.
3. Optionally list repositories (`owner/name`, separated by commas or new lines) to watch only
   those. Empty means everything the token can see.

Until you save a token, the plugin makes no network request and does not read the Keychain, even
after a restart. Removing the token stops polling at once and clears what was shown.

## Keychain schema

| Attribute | Value |
| --- | --- |
| Class | Generic password (`kSecClassGenericPassword`) |
| Service | `dev.notchhub.gitprmonitor` |
| Account | `github.com` |
| Synchronizable | `false`: never sent to iCloud Keychain |
| Data | The token as UTF-8 |

The token is never written to preferences or logs, and it is stripped from error messages. To
inspect or delete the item without Notch Hub:

```bash
security find-generic-password -s dev.notchhub.gitprmonitor
security delete-generic-password -s dev.notchhub.gitprmonitor -a github.com
```

## What it asks GitHub

Per poll (default every 2 minutes, never faster than every minute):

| Request | Purpose |
| --- | --- |
| `GET /search/issues` with `author:@me` | Your open pull requests |
| `GET /search/issues` with `review-requested:@me` | Reviews people asked you for |
| `GET /repos/{owner}/{repo}/pulls/{number}` | Head commit and merge conflicts, per authored PR |
| `GET /repos/{owner}/{repo}/commits/{sha}/check-runs` | GitHub Actions and other check runs |
| `GET /repos/{owner}/{repo}/commits/{sha}/status` | Legacy commit statuses |

At most 20 pull requests per list. Every request is conditional (`If-None-Match`), so an unchanged
answer is a `304` that GitHub does not count against your rate limit. When few requests remain, or
GitHub answers with a rate limit, the monitor waits for the reset instead of retrying.

## Not covered yet

- GitLab. The code is split behind `PullRequestProvider`, so a second provider is additive.
- GitHub Enterprise Server hosts: only `github.com` links are accepted.
- Review decisions of your own pull requests (approved, changes requested).
