import XCTest
@testable import TaskDeck

final class TypedTimeTests: XCTestCase {
    func testDurationsAsTyped() {
        XCTAssertEqual(TimeEntry.typedDuration("1.5"), 5400)
        XCTAssertEqual(TimeEntry.typedDuration("1,5"), 5400)
        XCTAssertEqual(TimeEntry.typedDuration("2h"), 7200)
        XCTAssertEqual(TimeEntry.typedDuration("1:30"), 5400)
        XCTAssertEqual(TimeEntry.typedDuration("0:05"), 300)
        XCTAssertEqual(TimeEntry.typedDuration("45m"), 2700)
        XCTAssertEqual(TimeEntry.typedDuration("1h 30m"), 5400)
    }

    func testWhatIsNotADuration() {
        for text in ["", " ", "abc", "0", "-1", "1:75", "1:", ":30", "m", "h", "1h30", "nan", "inf"] {
            XCTAssertNil(TimeEntry.typedDuration(text), text)
        }
    }

    func testAnEntryNeverEndsAfterNow() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let entry = TimeEntry.typed(start: now.addingTimeInterval(-3600), duration: 3600, now: now)
        XCTAssertEqual(entry?.end, now)
        XCTAssertNil(entry?.loggedAt)
        XCTAssertNil(TimeEntry.typed(start: now.addingTimeInterval(-3600), duration: 3660, now: now))
        XCTAssertNil(TimeEntry.typed(start: now, duration: 0, now: now))
    }
}
