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
