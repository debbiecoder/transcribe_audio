import XCTest
@testable import TranscriptionCore

final class SectionTrackerTests: XCTestCase {
    private let song = Song(title: "Amazing Grace", sections: [
        .init(label: "Verse 1", lyrics: "Amazing grace how sweet the sound that saved a wretch like me. Praise the Lord, praise the Lord"),
        .init(label: "Chorus", lyrics: "My chains are gone, I've been set free, my God my Savior has ransomed me"),
        .init(label: "Verse 2", lyrics: "Through many dangers toils and snares I have already come. Praise the Lord, praise the Lord"),
        .init(label: "Verse 1", version: "SUBLIME GRACIA", lyrics: "Sublime gracia del Señor que a un infeliz salvó"),
    ])

    func testFollowsSections() {
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String, _ other: String = "") -> Int? {
            tracker.update(heard: [text, other])
            return tracker.current
        }
        XCTAssertNil(hear("good morning everyone please sit"))
        XCTAssertEqual(hear("amazin grace how sweet this sound"), 0)
        XCTAssertEqual(hear("praise the lord praise the lord"), 0)
        XCTAssertEqual(hear("my chains are gone I been set free"), 1)
        XCTAssertEqual(hear("through many danger toys and snares"), 2)
        XCTAssertEqual(hear("praise the lord praise the lord"), 2)  // Shared line: stay put.
        XCTAssertEqual(hear("so bleeme grass yah", "sublime gracia del señor que a un"), 3)
        XCTAssertEqual(hear("mumble mumble"), 3)
        XCTAssertEqual(hear("my chains are gone I been set free"), 1)  // Back to the chorus.
    }

    func testExpectedNextHeadingForDisplayedSong() {
        let song = Song(title: "Pattern", sections: [
            .init(label: "Verse 1", lyrics: "alpha"),
            .init(label: "Chorus", lyrics: "beta"),
            .init(label: "Verse 2", lyrics: "gamma"),
        ])
        XCTAssertEqual(SectionTracker.expectedNextHeading(in: song, after: 0), "Chorus")
        XCTAssertEqual(SectionTracker.expectedNextHeading(in: song, after: 1), "Verse 2")
        XCTAssertEqual(SectionTracker.expectedNextHeading(in: song, after: 2), "Chorus")
        let single = Song(title: "One part", lyrics: "la")
        XCTAssertNil(SectionTracker.expectedNextHeading(in: single, after: 0))

        // Verse-only songs wrap from their last verse back to Verse 1.
        let verses = Song(title: "Verses", sections: [
            .init(label: "Verse 1", lyrics: "one"),
            .init(label: "Verse 2", lyrics: "two"),
            .init(label: "Verse 3", lyrics: "three"),
        ])
        XCTAssertEqual(SectionTracker.expectedNextHeading(in: verses, after: 0), "Verse 2")
        XCTAssertEqual(SectionTracker.expectedNextHeading(in: verses, after: 2), "Verse 1")
        let oneVerse = Song(title: "One verse", sections: [.init(label: "Verse 1", lyrics: "one")])
        XCTAssertNil(SectionTracker.expectedNextHeading(in: oneVerse, after: 0))
    }

    func testVerseChorusPatternPrefersExpectedNextPart() {
        let song = Song(title: "Pattern", sections: [
            .init(label: "Verse 1", lyrics: "alpha beta gamma delta"),
            .init(label: "Chorus", lyrics: "echo foxtrot golf hotel"),
            .init(label: "Verse 2", lyrics: "echo foxtrot india juliet"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("alpha beta gamma delta"), 0)
        XCTAssertTrue(tracker.isConfident)
        // Both the chorus and Verse 2 fit equally; after a verse the chorus wins.
        XCTAssertEqual(hear("echo foxtrot"), 1)
        XCTAssertEqual(hear("echo foxtrot india juliet"), 2)
        // After Verse 2, the song goes back to the chorus.
        XCTAssertEqual(hear("echo foxtrot golf hotel"), 1)
        XCTAssertEqual(hear("unrelated words only here"), 1)  // Unclear words don't lose the place.
        XCTAssertFalse(tracker.isConfident)
    }

    func testUnexpectedNextPartReplacesWrongExpectedGuess() {
        let song = Song(title: "Pattern", sections: [
            .init(label: "Verse 1", lyrics: "alpha beta gamma delta"),
            .init(label: "Chorus", lyrics: "echo foxtrot golf hotel"),
            .init(label: "Verse 2", lyrics: "echo foxtrot india juliet"),
            .init(label: "Verse 3", lyrics: "alpha beta kilo lima"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("alpha beta gamma delta"), 0)
        XCTAssertEqual(hear("echo foxtrot golf hotel"), 1)
        // The expected next part is Verse 2, but the words actually fit Verse 3.
        XCTAssertEqual(hear("alpha beta kilo lima"), 3)
        XCTAssertTrue(tracker.isConfident)
    }

    func testNoisySingingStillFollowsSections() {
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertNil(hear("good morning everyone please sit"))
        XCTAssertEqual(hear("amazin grace hallelujah how sweet this sound hallelujah"), 0)
        XCTAssertEqual(hear("my chains are gone hallelujah I been set free hallelujah"), 1)
        XCTAssertEqual(hear("through many danger toys hallelujah and snares"), 2)
        XCTAssertEqual(hear("praise the lord hallelujah praise the lord"), 2)  // Shared line: stay put.
        XCTAssertEqual(hear("so bleeme grass yah hallelujah sublime gracia del senor que a un"), 3)
    }
}
