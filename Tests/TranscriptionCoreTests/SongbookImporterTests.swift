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
            line("Rev2013.06", size: 8), line("22. G C Am", bold: true), line("Santo, santo, Señor"),
            line("23.", bold: true), line("OLD HYMN", bold: true), line("1.", bold: true), line("Early in the morning"),
        ])
        XCTAssertEqual(songs, [
            Song(title: "21. AMAZING GRACE HOW SWEET", lyrics: "Amazing grace how sweet\nthe sound\nA wretch like me"),
            Song(title: "22. Santo, santo, Señor", lyrics: "Santo, santo, Señor"),
            Song(title: "23. OLD HYMN", lyrics: "Early in the morning"),
        ])
    }
}
