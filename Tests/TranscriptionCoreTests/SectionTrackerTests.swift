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
        // The shared line ends Verse 2, so the tracker moves straight to the expected chorus.
        XCTAssertEqual(hear("praise the lord praise the lord"), 1)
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
        // End of Verse 2 predicts the chorus immediately.
        XCTAssertEqual(hear("praise the lord hallelujah praise the lord"), 1)
        XCTAssertEqual(hear("so bleeme grass yah hallelujah sublime gracia del senor que a un"), 3)
    }

    func testEndOfVerseAdvancesImmediatelyToPredictedPart() {
        let song = Song(title: "Pattern", sections: [
            .init(label: "Verse 1", lyrics: "one two three four five six seven eight"),
            .init(label: "Chorus", lyrics: "red orange yellow green blue indigo violet"),
            .init(label: "Verse 2", lyrics: "nine ten eleven twelve thirteen fourteen fifteen"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("one two three four"), 0)
        // Matching continues through the verse; its last word predicts the chorus.
        XCTAssertEqual(hear("five six seven eight"), 1)
        XCTAssertEqual(hear("red orange yellow green"), 1)
        // The chorus also advances as soon as its final lyric word is matched.
        XCTAssertEqual(hear("blue indigo violet"), 2)
        XCTAssertEqual(hear("nine ten eleven twelve"), 2)
    }

    func testFourVersesAlternateWithChorusInOrder() {
        let song = Song(title: "Four verses", sections: [
            .init(label: "Verse 1", lyrics: "alpha beta gamma delta"),
            .init(label: "Chorus", lyrics: "echo foxtrot golf hotel"),
            .init(label: "Verse 2", lyrics: "india juliet kilo lima"),
            .init(label: "Verse 3", lyrics: "mike november oscar papa"),
            .init(label: "Verse 4", lyrics: "quebec romeo sierra tango"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("alpha beta"), 0)
        XCTAssertEqual(hear("gamma delta"), 1)
        XCTAssertEqual(hear("echo foxtrot"), 1)
        XCTAssertEqual(hear("golf hotel"), 2)
        XCTAssertEqual(hear("india juliet"), 2)
        XCTAssertEqual(hear("kilo lima"), 1)
        XCTAssertEqual(hear("echo foxtrot"), 1)
        XCTAssertEqual(hear("golf hotel"), 3)
        XCTAssertEqual(hear("mike november"), 3)
        XCTAssertEqual(hear("oscar papa"), 1)
        XCTAssertEqual(hear("echo foxtrot"), 1)
        XCTAssertEqual(hear("golf hotel"), 4)
        XCTAssertEqual(hear("quebec romeo"), 4)
        XCTAssertEqual(hear("sierra tango"), 1)
        XCTAssertEqual(hear("echo foxtrot"), 1)
        // After the last verse's chorus the sequence starts over at Verse 1.
        XCTAssertEqual(hear("golf hotel"), 0)
    }

    func testUnexpectedPartReplacesUnconfirmedPrediction() {
        let song = Song(title: "Pattern", sections: [
            .init(label: "Verse 1", lyrics: "one two three four five six seven eight"),
            .init(label: "Chorus", lyrics: "red orange yellow green blue indigo violet"),
            .init(label: "Verse 2", lyrics: "nine ten eleven twelve thirteen fourteen fifteen"),
            .init(label: "Bridge", lyrics: "silver gold copper iron"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("one two three four"), 0)
        XCTAssertEqual(hear("five six seven eight"), 1)  // Predicted chorus, not sung yet.
        XCTAssertEqual(hear("silver gold copper iron"), 3)
    }

    func testCurrentPartStaysWhileItsLyricsContinueToMatch() {
        let song = Song(title: "Overlap", sections: [
            .init(label: "Verse 1", lyrics: "alpha beta gamma delta epsilon zeta eta theta iota kappa"),
            .init(label: "Verse 2", lyrics: "alpha beta gamma delta epsilon zeta eta theta lambda mu"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("alpha beta gamma delta"), 0)
        XCTAssertTrue(tracker.currentPartMatches)
        // The next words still belong to Verse 1, even though Verse 2 shares them
        // and is favored as the expected next part.
        XCTAssertEqual(hear("epsilon zeta eta theta"), 0)
        XCTAssertTrue(tracker.currentPartMatches)
        // Only once Verse 1's lyrics no longer match does it move on.
        XCTAssertEqual(hear("lambda mu"), 1)
    }

    func testPredictedPartStaysWhileItsLyricsMatch() {
        let song = Song(title: "Overlap", sections: [
            .init(label: "Verse 1", lyrics: "one two three four five six"),
            .init(label: "Chorus", lyrics: "red orange yellow green blue indigo"),
            .init(label: "Verse 2", lyrics: "red orange yellow green violet crimson"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        func hear(_ text: String) -> Int? {
            tracker.update(heard: [text])
            return tracker.current
        }
        XCTAssertEqual(hear("one two three"), 0)
        XCTAssertEqual(hear("four five six"), 1)  // Predicted chorus.
        // These words also fit Verse 2 better, but they still match the chorus.
        XCTAssertEqual(hear("red orange yellow green violet crimson"), 1)
        XCTAssertTrue(tracker.currentPartMatches)
    }

    func testRepeatedRefrainDoesNotJumpBetweenParts() {
        let song = Song(title: "Repeated Refrain", sections: [
            .init(label: "Verse 1", lyrics: "alpha bravo charlie delta echo foxtrot golf hotel shared refrain words"),
            .init(label: "Chorus", lyrics: "shared refrain words shared refrain words chorus unique phrase one chorus unique phrase two"),
            .init(label: "Verse 2", lyrics: "india juliet kilo lima mike november oscar papa shared refrain words"),
            .init(label: "Verse 3", lyrics: "quebec romeo sierra tango uniform victor whiskey xray shared refrain words"),
            .init(label: "Verse 4", lyrics: "yankee zulu amber bronze copper silver golden platinum shared refrain words"),
        ])
        var tracker = SectionTracker(songIndex: 0, song: song)
        let order = [0, 1, 2, 1, 3, 1, 4]
        var heard: [String] = []

        for (visit, sectionIndex) in order.enumerated() {
            let words = SongMatcher.words(song.sections[sectionIndex].lyrics)
            for start in stride(from: 0, to: words.count, by: 3) {
                heard.append(contentsOf: words[start..<min(start + 3, words.count)])
                let recent = heard.suffix(8).joined(separator: " ")
                tracker.update(heard: [recent])
                // Repeated polls must not re-read the old window and jump away.
                tracker.update(heard: [recent])
                let reachedEnd = start + 3 >= words.count
                if !reachedEnd {
                    XCTAssertEqual(tracker.current, sectionIndex,
                                   "visit \(visit), word \(start): \(recent)")
                } else if visit < order.count - 1 {
                    XCTAssertEqual(tracker.current, order[visit + 1],
                                   "after \(sectionIndex): \(recent)")
                }
            }
            // Let the predicted next part start from the new words only.
            heard = Array(heard.suffix(8))
        }
    }
}
