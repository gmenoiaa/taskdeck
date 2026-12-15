import XCTest
@testable import TaskDeck

/// The standup window compares the meeting its text is for with the one coming up, to know when it
/// was left open past its meeting.
final class StandupMeetingTests: XCTestCase {
    private func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Double = 0) -> Date {
        let whole = DateComponents(calendar: .current, year: 2026, month: 12, day: day, hour: hour, minute: minute).date!
        return whole.addingTimeInterval(second)
    }

    private var settings: StandupSettings {
        var settings = StandupSettings()
        settings.enabled = true
        settings.hour = 10
        settings.minute = 0
        return settings
    }

    func testTheSameMeetingUntilLateWritingEnds() {
        // Tuesday 15 December 2026, with odd fractions of a second: the dates must be equal exactly.
        let before = settings.meetingFor(date(15, 9, 41, 12.345))
        XCTAssertEqual(before, date(15, 10, 0))
        XCTAssertEqual(before, settings.meetingFor(date(15, 12, 59, 3.21)))
    }

    func testTheNextMeetingAfterThat() {
        let today = settings.meetingFor(date(15, 9, 41))
        XCTAssertNotEqual(today, settings.meetingFor(date(15, 13, 1)))
        XCTAssertEqual(settings.meetingFor(date(16, 9, 0)), date(16, 10, 0))
    }
}
