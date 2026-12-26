import Foundation
import PluginMediaCore
import Testing

@testable import PluginLyrics

struct LRCParserTests {
  @Test func parsesStandardAndVariantTimestampFormats() throws {
    let raw = """
      [0:05.5] One digit fraction
      [00:10.25] Two digit fraction
      [00:15.125] Three digit fraction
      [00:20.000005] Six digit fraction
      [00:25] Whole seconds
      [01:02:50] Colon fraction
      [1234:59.99] Four digit minutes
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.lines.count == 7)
    #expect(parsed.lines[0] == LyricLine(id: 0, timestamp: 5.5, text: "One digit fraction"))
    #expect(parsed.lines[1] == LyricLine(id: 1, timestamp: 10.25, text: "Two digit fraction"))
    #expect(parsed.lines[2] == LyricLine(id: 2, timestamp: 15.125, text: "Three digit fraction"))
    #expect(
      abs(parsed.lines[3].timestamp - 20.000005) < 1e-9
        && parsed.lines[3].text == "Six digit fraction"
    )
    #expect(parsed.lines[4] == LyricLine(id: 4, timestamp: 25.0, text: "Whole seconds"))
    #expect(parsed.lines[5] == LyricLine(id: 5, timestamp: 62.5, text: "Colon fraction"))
    #expect(
      abs(parsed.lines[6].timestamp - (1234 * 60 + 59.99)) < 1e-9
        && parsed.lines[6].text == "Four digit minutes"
    )
  }

  @Test func expandsMultipleTimestampsPerLineAndStablySorts() throws {
    let raw = """
      [00:30.00] Chorus second
      [00:10.00][00:30.00]  [00:20.00] Chorus first
      [00:20.00] Middle line
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(
      parsed.lines == [
        LyricLine(id: 0, timestamp: 10.0, text: "Chorus first"),
        LyricLine(id: 1, timestamp: 20.0, text: "Chorus first"),
        LyricLine(id: 2, timestamp: 20.0, text: "Middle line"),
        LyricLine(id: 3, timestamp: 30.0, text: "Chorus second"),
        LyricLine(id: 4, timestamp: 30.0, text: "Chorus first"),
      ])
  }

  @Test func parsesMetadataTagsIgnoresUnknownAndAppliesOffset() throws {
    let raw = """
      [TI:  Song Title ]
      [Ar:The Artist]
      [al:The Album]
      [AU:Lyricist]
      [by:LRC Maker]
      [length:03:45]
      [re:Editor]
      [ve:1.2.3]
      [OFFSET:+500]
      [00:00.20] Clamped to zero
      [00:01.00] Shifted earlier
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.metadata.title == "Song Title")
    #expect(parsed.metadata.artist == "The Artist")
    #expect(parsed.metadata.album == "The Album")
    #expect(parsed.metadata.author == "Lyricist")
    #expect(parsed.metadata.by == "LRC Maker")
    #expect(parsed.metadata.offsetMilliseconds == 500)
    #expect(parsed.lines.count == 2)
    #expect(parsed.lines[0] == LyricLine(id: 0, timestamp: 0.0, text: "Clamped to zero"))
    #expect(abs(parsed.lines[1].timestamp - 0.5) < 1e-9)
    #expect(parsed.lines[1].text == "Shifted earlier")
  }

  @Test func appliesNegativeOffsetAndClampsOutOfRangeOffsets() throws {
    let negativeRaw = """
      [offset:-500]
      [00:01.00] Shifted later
      """
    let negativeParsed = try #require(LRCParser.parse(negativeRaw))
    #expect(negativeParsed.metadata.offsetMilliseconds == -500)
    #expect(abs(negativeParsed.lines[0].timestamp - 1.5) < 1e-9)

    let hugePositiveRaw = """
      [offset:99999999]
      [15:00.00] Way later
      """
    let hugePositiveParsed = try #require(LRCParser.parse(hugePositiveRaw))
    #expect(
      hugePositiveParsed.metadata.offsetMilliseconds == LRCParser.maximumOffsetMilliseconds
    )
    #expect(abs(hugePositiveParsed.lines[0].timestamp - 300.0) < 1e-9)

    let hugeNegativeRaw = """
      [offset:-99999999]
      [00:10.00] Line
      """
    let hugeNegativeParsed = try #require(LRCParser.parse(hugeNegativeRaw))
    #expect(
      hugeNegativeParsed.metadata.offsetMilliseconds == -LRCParser.maximumOffsetMilliseconds
    )
    #expect(abs(hugeNegativeParsed.lines[0].timestamp - 610.0) < 1e-9)

    let nonFiniteRaw = """
      [offset:inf]
      [00:10.00] Line
      """
    let nonFiniteParsed = try #require(LRCParser.parse(nonFiniteRaw))
    #expect(nonFiniteParsed.metadata.offsetMilliseconds == 0)
    #expect(nonFiniteParsed.lines[0].timestamp == 10.0)
  }

  @Test func stripsBOMAndHandlesCRLFAndCRLineEndings() throws {
    let raw = "\u{FEFF}[00:01.00] Line one\r\n[00:02.00] Line two\r[00:03.00] Line three"
    let parsed = try #require(LRCParser.parse(raw))
    #expect(
      parsed.lines == [
        LyricLine(id: 0, timestamp: 1.0, text: "Line one"),
        LyricLine(id: 1, timestamp: 2.0, text: "Line two"),
        LyricLine(id: 2, timestamp: 3.0, text: "Line three"),
      ])
  }

  @Test func stripsInlineEnhancedTagsWhilePreservingNonTagAngles() throws {
    let raw = """
      [00:10.00]<00:10.00>Hello <00:10.50>world <0:11>again
      [00:12.00] Keep <chorus> and <3 and 1 < 2 > 0 and <00:12.> and <00:12.34 unclosed
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.lines[0].text == "Hello world again")
    #expect(
      parsed.lines[1].text
        == "Keep <chorus> and <3 and 1 < 2 > 0 and <00:12.> and <00:12.34 unclosed"
    )
  }

  @Test func preservesInstrumentalBreaksAndRejectsAllEmptyDocuments() throws {
    let mixed = """
      [00:10.00] First line
      [00:20.00]
      [00:25.00] <00:25.50>
      [00:30.00] Second line
      """
    let parsed = try #require(LRCParser.parse(mixed))
    #expect(
      parsed.lines == [
        LyricLine(id: 0, timestamp: 10.0, text: "First line"),
        LyricLine(id: 1, timestamp: 20.0, text: ""),
        LyricLine(id: 2, timestamp: 25.0, text: ""),
        LyricLine(id: 3, timestamp: 30.0, text: "Second line"),
      ])
    #expect(parsed.displayLines.count == 2)

    let allEmpty = """
      [ti:Instrumental]
      [00:10.00]
      [00:20.00]   
      """
    #expect(LRCParser.parse(allEmpty) == nil)
    #expect(LRCParser.parse("") == nil)
    #expect(LRCParser.parse("Plain text without timestamps") == nil)
  }

  @Test func ignoresMalformedLinesWithoutFailingValidLines() throws {
    let raw = """
      Plain intro text
      [bad]
      [00:99.00] Invalid seconds
      [00:10.00 Unclosed bracket
      [12345:00.00] Too many minute digits
      [00:05.1234567] Too many fraction digits
      [00:05.00] Valid line
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.lines == [LyricLine(id: 0, timestamp: 5.0, text: "Valid line")])
  }

  @Test func sanitizesControlAndBidiCharactersAndTruncatesLongLines() throws {
    let longText = String(repeating: "a", count: LRCParser.maximumLineCharacters + 50)
    let raw = """
      [00:01.00] Hello\t\u{202E}world\u{0007}!\u{2066} 👨‍👩‍👧
      [00:02.00] \(longText)
      """
    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.lines[0].text == "Hello world! 👨‍👩‍👧")
    #expect(parsed.lines[1].text.count == LRCParser.maximumLineCharacters + 1)
    #expect(parsed.lines[1].text.hasSuffix("…"))
  }

  @Test func capsSyncedEntriesAtMaximumLines() throws {
    let totalLines = LRCParser.maximumLines + 250
    let raw = (0..<totalLines).map { index in
      let minutes = index / 60
      let seconds = index % 60
      let minuteString = minutes < 10 ? "0\(minutes)" : "\(minutes)"
      let secondString = seconds < 10 ? "0\(seconds)" : "\(seconds)"
      return "[\(minuteString):\(secondString).00] Line \(index)"
    }.joined(separator: "\n")

    let parsed = try #require(LRCParser.parse(raw))
    #expect(parsed.lines.count == LRCParser.maximumLines)
    #expect(parsed.lines.first?.text == "Line 0")
    #expect(parsed.lines.last?.text == "Line \(LRCParser.maximumLines - 1)")
  }

  @Test func parsePlainStripsBOMSanitizesTruncatesDropsEmptyAndCaps() {
    let longLine = String(repeating: "x", count: LRCParser.maximumLineCharacters + 10)
    let raw = "\u{FEFF}First\tline\u{202E}\r\n\r\n   \rSecond line\n\(longLine)"
    let lines = LRCParser.parsePlain(raw)
    #expect(lines.count == 3)
    #expect(lines[0] == "First line")
    #expect(lines[1] == "Second line")
    #expect(lines[2].count == LRCParser.maximumLineCharacters + 1)
    #expect(lines[2].hasSuffix("…"))

    let oversized = (0..<(LRCParser.maximumLines + 100))
      .map { "Plain \($0)" }
      .joined(separator: "\n")
    let capped = LRCParser.parsePlain(oversized)
    #expect(capped.count == LRCParser.maximumLines)
    #expect(capped.last == "Plain \(LRCParser.maximumLines - 1)")
  }
}

struct LyricsTimelineTests {
  private let source = MediaSource.ID("test-player")
  private let referenceDate = Date(timeIntervalSinceReferenceDate: 1_000)

  private func makeSynced(_ timestamps: [TimeInterval]) -> SyncedLyrics {
    SyncedLyrics(
      lines: timestamps.enumerated().map { index, timestamp in
        LyricLine(id: index, timestamp: timestamp, text: "Line \(index)")
      }
    )
  }

  private func makeSnapshot(
    elapsed: TimeInterval?,
    isPlaying: Bool = true,
    playbackRate: Double = 1.0,
    duration: TimeInterval? = 180.0
  ) -> PlaybackSnapshot {
    PlaybackSnapshot(
      source: source,
      track: MediaTrack(title: "Song", artist: "Artist", duration: duration),
      isPlaying: isPlaying,
      playbackRate: playbackRate,
      elapsed: elapsed,
      at: referenceDate
    )
  }

  @Test func evaluatesBeforeFirstLineExactBoundaryAndBetweenLines() {
    let lyrics = makeSynced([10.0, 20.0, 30.0])

    let before = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 4.0),
      at: referenceDate
    )
    #expect(before.activeIndex == nil)
    #expect(before.nextIndex == 0)
    #expect(before.delayUntilNext == 6.0)

    let exact = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 10.0),
      at: referenceDate
    )
    #expect(exact.activeIndex == 0)
    #expect(exact.nextIndex == 1)
    #expect(exact.delayUntilNext == 10.0)

    let between = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 15.0),
      at: referenceDate
    )
    #expect(between.activeIndex == 0)
    #expect(between.nextIndex == 1)
    #expect(between.delayUntilNext == 5.0)
  }

  @Test func duplicateTimestampsNeverProduceZeroDelay() {
    let lyrics = makeSynced([10.0, 10.0, 10.0, 25.0])

    let atDuplicate = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 10.0),
      at: referenceDate
    )
    #expect(atDuplicate.activeIndex == 2)
    #expect(atDuplicate.nextIndex == 3)
    #expect(atDuplicate.delayUntilNext == 15.0)

    let allDuplicates = makeSynced([10.0, 10.0])
    let atEnd = LyricsSchedule.evaluate(
      lyrics: allDuplicates,
      snapshot: makeSnapshot(elapsed: 10.0),
      at: referenceDate
    )
    #expect(atEnd.activeIndex == 1)
    #expect(atEnd.nextIndex == nil)
    #expect(atEnd.delayUntilNext == nil)
  }

  @Test func scalesDelayByPlaybackRate() {
    let lyrics = makeSynced([10.0, 20.0])

    let halfSpeed = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 12.0, playbackRate: 0.5),
      at: referenceDate
    )
    #expect(halfSpeed.activeIndex == 0)
    #expect(halfSpeed.nextIndex == 1)
    #expect(halfSpeed.delayUntilNext == 16.0)

    let normalSpeed = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 12.0, playbackRate: 1.0),
      at: referenceDate
    )
    #expect(normalSpeed.delayUntilNext == 8.0)

    let doubleSpeed = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 12.0, playbackRate: 2.0),
      at: referenceDate
    )
    #expect(doubleSpeed.delayUntilNext == 4.0)
  }

  @Test func pausedPreservesActiveIndexWithNilDelay() {
    let lyrics = makeSynced([10.0, 20.0])
    let paused = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 12.0, isPlaying: false),
      at: referenceDate.addingTimeInterval(30)
    )
    #expect(paused.activeIndex == 0)
    #expect(paused.nextIndex == 1)
    #expect(paused.delayUntilNext == nil)
  }

  @Test func unknownElapsedAndPastLastLineYieldNilDelay() {
    let lyrics = makeSynced([10.0, 20.0])

    let unknown = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: nil),
      at: referenceDate
    )
    #expect(unknown == LyricsSchedule(activeIndex: nil, nextIndex: nil, delayUntilNext: nil))

    let pastLast = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 25.0),
      at: referenceDate
    )
    #expect(pastLast.activeIndex == 1)
    #expect(pastLast.nextIndex == nil)
    #expect(pastLast.delayUntilNext == nil)
  }

  @Test func dropsNextLineExceedingTrackDuration() {
    let lyrics = makeSynced([10.0, 200.0])
    let schedule = LyricsSchedule.evaluate(
      lyrics: lyrics,
      snapshot: makeSnapshot(elapsed: 180.0, duration: 180.0),
      at: referenceDate
    )
    #expect(schedule.activeIndex == 0)
    #expect(schedule.nextIndex == nil)
    #expect(schedule.delayUntilNext == nil)
  }

  @Test func handlesNonFiniteElapsedSafely() {
    let lyrics = makeSynced([10.0, 20.0])
    #expect(lyrics.activeLineIndex(at: .nan) == nil)
    #expect(lyrics.activeLineIndex(at: .infinity) == nil)
    #expect(lyrics.nextLineIndex(after: .nan) == nil)
    #expect(lyrics.nextLineIndex(after: -.infinity) == nil)
  }
}
