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
        XCTAssertEqual(songs, [
            Song(title: "21. AMAZING GRACE HOW SWEET", lyrics: "Amazing grace how sweet\nthe sound\nA wretch like me"),
            Song(title: "22. SANTO", lyrics: "Santo, santo, Señor"),
            Song(title: "23. STRAY NUMBER", lyrics: "Early in the morning"),
            Song(title: "24. NUMBER AFTER", lyrics: "Our song shall rise"),
            Song(title: "25. OLD HYMN", lyrics: "Was blind"),
            Song(title: "26. PSALM 121", lyrics: "I lift my eyes"),
        ])
    }
}
