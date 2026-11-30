import XCTest
@testable import TaskDeck

final class LeadMacTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func c(_ id: String, _ minutes: Double?) -> LeadMac.Candidate {
        LeadMac.Candidate(id: id, presentSince: minutes.map { t0.addingTimeInterval($0 * 60) })
    }

    func testTheMacTheUserSatDownAtLastLeads() {
        XCTAssertEqual(LeadMac.pick([c("laptop", 5), c("desk", 1)], background: "desk"), "laptop")
        XCTAssertEqual(LeadMac.pick([c("laptop", 1), c("desk", 5)], background: nil), "desk")
    }

    func testAtNoMacTheBackgroundMacLeads() {
        XCTAssertEqual(LeadMac.pick([c("laptop", nil), c("desk", nil)], background: "desk"), "desk")
    }

    func testWithoutAChoiceEveryMacPicksTheSameOne() {
        let a = LeadMac.pick([c("b-mac", nil), c("a-mac", nil)], background: nil)
        let b = LeadMac.pick([c("a-mac", nil), c("b-mac", nil)], background: nil)
        XCTAssertEqual(a, "a-mac")
        XCTAssertEqual(a, b)
    }

    func testABackgroundMacThatIsNotThereIsPassedOver() {
        XCTAssertEqual(LeadMac.pick([c("laptop", nil)], background: "desk"), "laptop")
    }

    func testSameMomentOnTwoMacsStillGivesOneAnswerEverywhere() {
        let a = LeadMac.pick([c("x", 3), c("y", 3)], background: nil)
        let b = LeadMac.pick([c("y", 3), c("x", 3)], background: nil)
        XCTAssertEqual(a, b)
    }
}

final class SaidMarksTests: XCTestCase {
    func testANewerCopyWithoutTheMarksDoesNotUnsendAnything() {
        let reminderId = UUID()
        var here = TaskItem(title: "T")
        here.reminders = [TaskReminder(id: reminderId, at: Date(), firedAt: Date())]
        var pr = TaskPullRequest(slug: "o/r", number: 1)
        pr.announced = ["merged"]
        pr.feedbackSeenAt = Date()
        here.pullRequests = [pr]
        // The other Mac edited the title before it heard about any of it.
        var theirs = here
        theirs.title = "Renamed elsewhere"
        theirs.reminders?[0].firedAt = nil
        theirs.pullRequests?[0].announced = ["checks-failing"]
        theirs.pullRequests?[0].feedbackSeenAt = nil
        let merged = theirs.keepingSaidMarks(of: here)
        XCTAssertEqual(merged.title, "Renamed elsewhere")
        XCTAssertNotNil(merged.reminders?[0].firedAt)
        XCTAssertEqual(merged.pullRequests?[0].announced, ["checks-failing", "merged"])
        XCTAssertNotNil(merged.pullRequests?[0].feedbackSeenAt)
    }
}

final class HostNameTests: XCTestCase {
    func testTheOwnerIsLeftOffAMacsName() {
        XCTAssertEqual(AppStore.shortHostName("Geiser’s Mac mini"), "Mac mini")
        XCTAssertEqual(AppStore.shortHostName("Geiser's MacBook Pro (16)"), "MacBook Pro (16)")
        XCTAssertEqual(AppStore.shortHostName("deskserver"), "deskserver")
        XCTAssertEqual(AppStore.shortHostName("Geiser’s "), "Geiser’s ")
    }
}
