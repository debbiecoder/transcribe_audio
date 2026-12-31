import XCTest
@testable import TranscriptionCore

final class ActivityTrackerTests: XCTestCase {
    func testTimesOutAfterQuietPeriod() {
        var tracker = ActivityTracker(timeout: 10)
        let start = Date(timeIntervalSince1970: 1000)

        // Nothing heard yet: never times out.
        XCTAssertFalse(tracker.hasTimedOut(at: start.addingTimeInterval(100)))

        tracker.record(at: start)
        XCTAssertFalse(tracker.hasTimedOut(at: start.addingTimeInterval(9.9)))
        XCTAssertTrue(tracker.hasTimedOut(at: start.addingTimeInterval(10)))

        // New words push the quiet spell back.
        tracker.record(at: start.addingTimeInterval(8))
        XCTAssertFalse(tracker.hasTimedOut(at: start.addingTimeInterval(12)))
        XCTAssertTrue(tracker.hasTimedOut(at: start.addingTimeInterval(18)))

        tracker.reset()
        XCTAssertFalse(tracker.hasTimedOut(at: start.addingTimeInterval(100)))
    }
}
