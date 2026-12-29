import Foundation
import PluginMediaCore

/// An AppleScript invocation and its positional `argv` arguments for YouTube Music browser control.
public struct YouTubeMusicCommandScript: Hashable, Sendable {
  public let source: String
  public let arguments: [String]

  public init(source: String, arguments: [String] = []) {
    self.source = source
    self.arguments = arguments
  }
}

/// Builds AppleScript and JavaScript commands for reading and controlling YouTube Music tabs.
public enum YouTubeMusicScript {
  public static let youTubeMusicOrigin = "https://music.youtube.com"
  static let notRunningError = -600
  static let notPermittedError = -1743
  /// AppleScript integers have 30 bits, which is about 149 hours in milliseconds.
  static let maximumSeekSeconds: Double = 500_000
  static let maximumQueueIndex = 500_000

  public static func stateScript(in browser: YouTubeMusicBrowser) -> YouTubeMusicCommandScript {
    YouTubeMusicCommandScript(
      source: appleScript(for: browser, evaluatesIntegerArgument: false),
      arguments: [stateJavaScript]
    )
  }

  /// Builds a script that clicks the queue item at `index` in `ytmusic-player-queue`.
  /// The index travels strictly as an integer `argv` parameter and is never interpolated.
  public static func playQueueItemScript(
    at index: Int,
    in browser: YouTubeMusicBrowser
  ) -> YouTubeMusicCommandScript? {
    guard index >= 0, index <= maximumQueueIndex else { return nil }
    return YouTubeMusicCommandScript(
      source: appleScript(for: browser, evaluatesIntegerArgument: true),
      arguments: [playQueueItemJavaScript, String(index)]
    )
  }

  public static func script(
    for command: PlaybackCommand,
    in browser: YouTubeMusicBrowser
  ) -> YouTubeMusicCommandScript {
    switch command {
    case .play:
      return YouTubeMusicCommandScript(
        source: appleScript(for: browser, evaluatesIntegerArgument: false),
        arguments: [playJavaScript]
      )
    case .pause:
      return YouTubeMusicCommandScript(
        source: appleScript(for: browser, evaluatesIntegerArgument: false),
        arguments: [pauseJavaScript]
      )
    case .next:
      return YouTubeMusicCommandScript(
        source: appleScript(for: browser, evaluatesIntegerArgument: false),
        arguments: [nextJavaScript]
      )
    case .previous:
      return YouTubeMusicCommandScript(
        source: appleScript(for: browser, evaluatesIntegerArgument: false),
        arguments: [previousJavaScript]
      )
    case .seek(let elapsed):
      let milliseconds =
        elapsed.isFinite
        ? Int(min(max(0, elapsed), maximumSeekSeconds) * 1000)
        : 0
      return YouTubeMusicCommandScript(
        source: appleScript(for: browser, evaluatesIntegerArgument: true),
        arguments: [seekJavaScript, String(milliseconds)]
      )
    }
  }

  /// Maps `osascript` standard error output to a `MediaError`.
  public static func error(from stderr: String) -> MediaError {
    let trimmedMessage = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedMessage.contains("(\(notPermittedError))") {
      return .accessDenied
    }
    if trimmedMessage.contains("(\(notRunningError))") {
      return .playerNotRunning
    }
    return .commandFailed(trimmedMessage)
  }

  private static func appleScript(
    for browser: YouTubeMusicBrowser,
    evaluatesIntegerArgument: Bool
  ) -> String {
    let bundleID = browser.bundleIdentifier
    precondition(
      !bundleID.isEmpty
        && bundleID.allSatisfy {
          $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_")
        },
      "Invalid bundle identifier: \(bundleID)"
    )

    let jsPrepStatement =
      if evaluatesIntegerArgument {
        """
        set argValue to (item 2 of argv) as integer
        set jsCode to (item 1 of argv) & "(" & (argValue as text) & ")"
        """
      } else {
        "set jsCode to (item 1 of argv)"
      }

    let executeStatement =
      if browser.isChromium {
        "set jsResult to execute targetTab javascript jsCode"
      } else {
        "set jsResult to do JavaScript jsCode in targetTab"
      }

    return """
      on run argv
        if application id "\(bundleID)" is not running then
          error "The browser is not running." number \(notRunningError)
        end if
        with timeout of 5 seconds
          tell application id "\(bundleID)"
            set targetTab to missing value
            repeat with w in windows
              repeat with t in tabs of w
                try
                  set tabURL to URL of t
                  if tabURL is not missing value then
                    if tabURL is "\(youTubeMusicOrigin)" or tabURL starts with "\(youTubeMusicOrigin)/" or tabURL starts with "\(youTubeMusicOrigin)?" or tabURL starts with "\(youTubeMusicOrigin)#" then
                      set targetTab to t
                      exit repeat
                    end if
                  end if
                end try
              end repeat
              if targetTab is not missing value then exit repeat
            end repeat
            if targetTab is missing value then
              return "{\\"status\\":\\"noTab\\"}"
            end if
            \(jsPrepStatement)
            \(executeStatement)
            if jsResult is missing value then
              return ""
            end if
            return jsResult as text
          end tell
        end timeout
      end run
      """
  }

  private static let stateJavaScript = #"""
    (() => {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const video = document.querySelector('video');
      const meta = navigator.mediaSession && navigator.mediaSession.metadata;
      const titleEl = document.querySelector('ytmusic-player-bar .title');
      const bylineEl = document.querySelector('ytmusic-player-bar .byline');
      const imgEl = document.querySelector('ytmusic-player-bar img.image');

      const title = (meta && meta.title ? String(meta.title) : '') || (titleEl ? titleEl.textContent : '') || '';
      const artist = meta && meta.artist ? String(meta.artist) : '';
      const album = meta && meta.album ? String(meta.album) : '';
      const byline = bylineEl && bylineEl.textContent ? bylineEl.textContent : '';

      let artworkURL = '';
      if (meta && Array.isArray(meta.artwork)) {
        let bestArea = -1;
        for (const item of meta.artwork) {
          if (!item || typeof item.src !== 'string') continue;
          let parsed;
          try {
            parsed = new URL(item.src, location.href);
          } catch {
            continue;
          }
          if (parsed.protocol !== 'https:' || !parsed.hostname) continue;
          let area = 0;
          if (typeof item.sizes === 'string') {
            const parts = item.sizes.toLowerCase().split('x');
            if (parts.length === 2) {
              const w = parseInt(parts[0], 10);
              const h = parseInt(parts[1], 10);
              if (isFinite(w) && isFinite(h) && w > 0 && h > 0) area = w * h;
            }
          }
          if (area >= bestArea) {
            bestArea = area;
            artworkURL = parsed.href;
          }
        }
      }
      if (!artworkURL && imgEl && typeof imgEl.src === 'string') {
        try {
          const parsed = new URL(imgEl.src, location.href);
          if (parsed.protocol === 'https:' && parsed.hostname) {
            artworkURL = parsed.href;
          }
        } catch {}
      }

      const videoId = new URLSearchParams(location.search).get('v') || '';
      const hasVideoSrc = Boolean(video && (video.currentSrc || video.src));
      const hasTitle = title.trim().length > 0;

      if (!hasTitle && !hasVideoSrc) {
        return JSON.stringify({ status: 'idle' });
      }

      let status = 'idle';
      if (video) {
        status = !video.paused && !video.ended ? 'playing' : 'paused';
      } else if (navigator.mediaSession && navigator.mediaSession.playbackState === 'playing') {
        status = 'playing';
      } else if (hasTitle) {
        status = 'paused';
      }

      const duration = video && isFinite(video.duration) && video.duration > 0 ? video.duration : null;
      const elapsed = video && isFinite(video.currentTime) && video.currentTime >= 0 ? video.currentTime : null;
      const playbackRate = video && isFinite(video.playbackRate) && video.playbackRate > 0 ? video.playbackRate : 1;

      const queue = [];
      const queueItems = document.querySelectorAll('ytmusic-player-queue #contents ytmusic-player-queue-item');
      let selectedIndex = -1;
      for (let i = 0; i < queueItems.length; i++) {
        if (queueItems[i].hasAttribute('selected')) {
          selectedIndex = i;
          break;
        }
      }
      if (selectedIndex === -1) {
        for (let i = 0; i < queueItems.length; i++) {
          const playState = queueItems[i].getAttribute('play-button-state');
          if (playState === 'playing' || playState === 'paused') {
            selectedIndex = i;
            break;
          }
        }
      }
      if (selectedIndex >= 0) {
        for (let i = selectedIndex + 1; i < queueItems.length && queue.length < 50; i++) {
          const item = queueItems[i];
          const qTitleEl = item.querySelector('.song-title, .title');
          const qTitle = qTitleEl && qTitleEl.textContent ? qTitleEl.textContent.trim() : '';
          if (!qTitle) continue;
          const qBylineEl = item.querySelector('.byline, .song-byline');
          const qByline = qBylineEl && qBylineEl.textContent ? qBylineEl.textContent.trim() : '';
          const qDurationEl = item.querySelector('.duration');
          const qDuration = qDurationEl && qDurationEl.textContent ? qDurationEl.textContent.trim() : '';
          queue.push({ index: i, title: qTitle, byline: qByline, duration: qDuration });
        }
      }

      return JSON.stringify({
        status,
        title,
        artist,
        album,
        byline,
        videoId,
        duration,
        elapsed,
        artworkURL: artworkURL || null,
        playbackRate,
        queue,
      });
    })()
    """#

  private static let playJavaScript = #"""
    (() => {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const video = document.querySelector('video');
      if (video) {
        if (video.paused) {
          const button = document.querySelector('ytmusic-player-bar #play-pause-button, ytmusic-player-bar .play-pause-button, [aria-label="Play"]');
          if (button) {
            button.click();
          } else {
            video.play();
          }
        }
        return JSON.stringify({ status: 'playing' });
      }
      const button = document.querySelector('[aria-label="Play"]');
      if (button) button.click();
      return JSON.stringify({ status: 'playing' });
    })()
    """#

  private static let pauseJavaScript = #"""
    (() => {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const video = document.querySelector('video');
      if (video) {
        if (!video.paused) {
          const button = document.querySelector('ytmusic-player-bar #play-pause-button, ytmusic-player-bar .play-pause-button, [aria-label="Pause"]');
          if (button) {
            button.click();
          } else {
            video.pause();
          }
        }
        return JSON.stringify({ status: 'paused' });
      }
      const button = document.querySelector('[aria-label="Pause"]');
      if (button) button.click();
      return JSON.stringify({ status: 'paused' });
    })()
    """#

  private static let nextJavaScript = #"""
    (() => {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const button = document.querySelector('ytmusic-player-bar .next-button, [aria-label="Next song"], button.next-button');
      if (button) button.click();
      return JSON.stringify({ status: 'ok' });
    })()
    """#

  private static let previousJavaScript = #"""
    (() => {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const button = document.querySelector('ytmusic-player-bar .previous-button, [aria-label="Previous song"], button.previous-button');
      if (button) button.click();
      return JSON.stringify({ status: 'ok' });
    })()
    """#

  private static let seekJavaScript = #"""
    (function(ms) {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const video = document.querySelector('video');
      if (!video) return JSON.stringify({ status: 'idle' });
      const target = Math.max(0, Math.min(isFinite(video.duration) ? video.duration : Infinity, ms / 1000));
      video.currentTime = target;
      return JSON.stringify({ status: video.paused ? 'paused' : 'playing' });
    })
    """#

  private static let playQueueItemJavaScript = #"""
    (function(index) {
      if (location.origin !== 'https://music.youtube.com') return JSON.stringify({ status: 'noTab' });
      const items = document.querySelectorAll('ytmusic-player-queue #contents ytmusic-player-queue-item');
      if (!Number.isInteger(index) || index < 0 || index >= items.length) {
        return JSON.stringify({ status: 'outOfBounds' });
      }
      const item = items[index];
      const target =
        item.querySelector('ytmusic-play-button-renderer button, ytmusic-play-button-renderer, .play-button') ||
        item.querySelector('.song-title, .title');
      if (!target) return JSON.stringify({ status: 'notFound' });
      target.click();
      return JSON.stringify({ status: 'ok' });
    })
    """#
}
