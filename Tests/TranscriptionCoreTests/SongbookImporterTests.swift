import AppKit
import XCTest
@testable import TranscriptionCore

final class SongbookImporterTests: XCTestCase {
    private func line(_ text: String, bold: Bool = false, italic: Bool = false, size: Double = 9) -> SongbookImporter.Line {
        .init(text: text, isBold: bold, isItalic: italic, size: size)
    }

    func testTitlesChordsVersesAndCredits() {
        let songs = SongbookImporter.parse([
            line("21. AMAZING GRACE", bold: true), line("HOW SWEET", bold: true), line("John Newton", italic: true, size: 8),
            line("G C/E D7sus - G", bold: true, size: 8), line("1. Amazing grace how sweet", bold: true),
            line("the sound Am-G/B"), line("2x"), line("Chorus:", bold: true), line("A wretch like me"),
            line("Rev2013.06", size: 8), line("22. SANTO", bold: true), line("23. G C Am", bold: true), line("Santo, santo, Señor"),
            line("STRAY NUMBER", bold: true), line("Early in the morning"),
            line("NUMBER AFTER", bold: true), line("24. E", bold: true), line("Our song shall rise"),
            line("25.", bold: true), line("OLD HYMN", bold: true), line("1.", bold: true), line("Was blind"),
            line("12426. PSALM 121", size: 8), line("I lift my eyes"),
        ])
        XCTAssertEqual(songs.map { Song(title: $0.title, lyrics: $0.lyrics) }, [
            Song(title: "21. AMAZING GRACE HOW SWEET", lyrics: "Amazing grace how sweet\nthe sound\nA wretch like me"),
            Song(title: "22. SANTO", lyrics: "Santo, santo, Señor"),
            Song(title: "23. STRAY NUMBER", lyrics: "Early in the morning"),
            Song(title: "24. NUMBER AFTER", lyrics: "Our song shall rise"),
            Song(title: "25. OLD HYMN", lyrics: "Was blind"),
            Song(title: "26. PSALM 121", lyrics: "I lift my eyes"),
        ])
    }

    func testSectionsAndSpanishVersion() {
        let song = SongbookImporter.parse([
            line("21. YES, I KNOW!", bold: true), line("Anna Waterman", italic: true, size: 8),
            line("1. Come, ye sinners,", bold: true), line("lost and hopeless"),
            line("Chorus:", bold: true), line("And I know, yes, I know"),
            line("Last Chorus:", bold: true), line("Glory, I know"), line("(Ending: Amen)"),
            line("EN PECADO", bold: true), line("YO VAGABA", bold: true),
            line("1. En pecado yo vagaba", bold: true), line("Coro:", bold: true), line("Y yo sé, sí, yo sé"),
        ])
        XCTAssertEqual(song, [Song(title: "21. YES, I KNOW!", sections: [
            .init(label: "Verse 1", lyrics: "Come, ye sinners,\nlost and hopeless"),
            .init(label: "Chorus", lyrics: "And I know, yes, I know"),
            .init(label: "Last Chorus", lyrics: "Glory, I know"),
            .init(label: "Ending", lyrics: "Amen"),
            .init(label: "Verse 1", version: "EN PECADO YO VAGABA", lyrics: "En pecado yo vagaba"),
            .init(label: "Chorus", version: "EN PECADO YO VAGABA", lyrics: "Y yo sé, sí, yo sé"),
        ])])
    }

    func testChordFontRunsAreRemovedFromLyrics() {
        let lyric = NSFont(name: "TimesNewRomanPSMT", size: 10)!
        let chord = NSFont(name: "TimesNewRomanPS-BoldMT", size: 8)!
        let bold = NSFont(name: "TimesNewRomanPS-BoldMT", size: 10)!
        let sample = NSMutableAttributedString()
        func append(_ text: String, _ font: NSFont) {
            sample.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        let annotation = NSFont(name: "TimesNewRomanPSMT", size: 8)!
        append("1", bold)
        append(". By faith we see the hand ", lyric)
        append("A - Amaj7 - D/A", chord)
        append("\nA - D/A\n", chord)
        append("We will fix our eyes on Him, ", lyric)
        append("A E", chord)
        append(" (if going to the verse:", annotation)
        append("\nOf a holy city built by God's own hand, A place where peace", lyric)
        let lines = SongbookImporter.lines(in: sample)
        XCTAssertEqual(lines.map(\.text), [
            "1. By faith we see the hand",
            "We will fix our eyes on Him,",
            "Of a holy city built by God's own hand, A place where peace",
        ])
        XCTAssertEqual(lines.map(\.isBold), [true, false, false])
    }

    func testBareNextNumberWaitsForItsTitle() {
        let songs = SongbookImporter.parse([
            line("21. FIRST SONG", bold: true), line("First lyric"),
            line("22.", bold: true), line("Second lyric"),
            line("SECOND SONG", bold: true), line("More second lyric"),
            line("23. THIRD SONG", bold: true), line("Third lyric"),
            line("x"),
        ])
        XCTAssertEqual(songs, [
            Song(title: "21. FIRST SONG", sections: [.init(label: "Verse 1", lyrics: "First lyric\nSecond lyric")]),
            Song(title: "22. SECOND SONG", sections: [.init(label: "Verse 1", lyrics: "More second lyric")]),
            Song(title: "23. THIRD SONG", sections: [.init(label: "Verse 1", lyrics: "Third lyric")]),
        ])
    }

    func testSongWithoutLabelsIsVerse1() {
        let songs = SongbookImporter.parse([
            line("21. MORE LIKE YOU", bold: true), line("Lord, I want to be"),
            line("SER COMO TÚ", bold: true), line("Señor, quiero ser"),
        ])
        XCTAssertEqual(songs.first?.sections, [
            .init(label: "Verse 1", lyrics: "Lord, I want to be"),
            .init(label: "Verse 1", version: "SER COMO TÚ", lyrics: "Señor, quiero ser"),
        ])
        XCTAssertEqual(SectionTracker(songIndex: 0, song: Song(title: "One part", lyrics: "la")).current, 0)
    }
}
