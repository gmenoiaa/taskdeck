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

    func testTheReminderWaitsForTheTextButNotLongNorIntoTheMeeting() {
        let meeting = date(15, 10, 0)
        XCTAssertTrue(StandupSettings.reminderWaits(writingSince: date(15, 9, 50), meeting: meeting, now: date(15, 9, 51)))
        XCTAssertFalse(StandupSettings.reminderWaits(writingSince: date(15, 9, 50), meeting: meeting, now: date(15, 9, 52)))
        // Opened just before the meeting: the reminder goes out while there is still time.
        XCTAssertFalse(StandupSettings.reminderWaits(writingSince: date(15, 9, 58, 50), meeting: meeting, now: date(15, 9, 59)))
    }

    func testTheNextMeetingAfterThat() {
        let today = settings.meetingFor(date(15, 9, 41))
        XCTAssertNotEqual(today, settings.meetingFor(date(15, 13, 1)))
        XCTAssertEqual(settings.meetingFor(date(16, 9, 0)), date(16, 10, 0))
    }
}
