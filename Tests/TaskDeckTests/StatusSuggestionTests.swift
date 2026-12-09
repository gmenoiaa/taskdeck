import XCTest
@testable import TaskDeck

final class StatusSuggestionTests: XCTestCase {
    private func choices(_ names: String...) -> [TrackerChoice] { names.map { TrackerChoice(id: $0, name: $0) } }
    private let redmine = ["New", "In Progress", "Code Review", "Feedback", "Resolved", "Closed", "Reopened"]
        .map { TrackerChoice(id: $0, name: $0) }

    private func pick(_ name: String, _ role: ColumnRole, remembered: String? = nil) -> String? {
        StatusSuggestion.pick(column: BoardColumn(name: name, role: role), among: redmine, remembered: remembered)?.name
    }

    func testTheColumnsOwnNameWins() {
        XCTAssertEqual(pick("In progress", .inProgress), "In Progress")
        XCTAssertEqual(pick("in-progress", .normal), "In Progress")
        XCTAssertEqual(pick("Closed", .done), "Closed")
    }

    func testASharedWordIsEnough() {
        XCTAssertEqual(pick("Review", .normal), "Code Review")
        XCTAssertEqual(pick("In Review", .normal), "Code Review")
    }

    func testTheKindOfColumnDecidesOtherwise() {
        XCTAssertEqual(pick("To Do", .backlog), "New")
        XCTAssertEqual(pick("Doing", .inProgress), "In Progress")
        XCTAssertEqual(pick("Shipped", .done), "Resolved")
        XCTAssertEqual(pick("Waiting on client", .watching), "Feedback")
    }

    func testNothingFitsAnAgentsOrPlainColumn() {
        XCTAssertNil(pick("For agents", .agents))
        XCTAssertNil(pick("Later", .normal))
    }

    func testAShortNameInsideAnotherIsNotAMatch() {
        // "open" is inside "Reopened".
        XCTAssertNil(StatusSuggestion.pick(column: BoardColumn(name: "Open", role: .normal), among: choices("Reopened", "Done")))
    }

    func testTheStatusPickedLastTimeWinsWhileItExists() {
        XCTAssertEqual(pick("Done", .done, remembered: "closed"), "Closed")
        XCTAssertEqual(pick("Done", .done, remembered: "Gone from the tracker"), "Resolved")
    }

    private func question(_ name: String, _ role: ColumnRole, current: String?, _ statuses: [TrackerChoice],
                          remembered: String? = nil) -> StatusQuestion? {
        StatusQuestion.make(task: UUID(), column: BoardColumn(name: name, role: role),
                            options: TicketOptions(statuses: statuses, currentStatus: current), remembered: remembered)
    }

    func testAsksWithTheFittingStatusAndLeavesOutTheCurrentOne() {
        let asked = question("Done", .done, current: "In Progress", redmine)
        XCTAssertEqual(asked?.suggestion?.name, "Resolved")
        XCTAssertEqual(asked?.statuses.contains { $0.name == "In Progress" }, false)
    }

    func testDoesNotAskWhenTheTicketIsAlreadyThere() {
        XCTAssertNil(question("In Progress", .inProgress, current: "In Progress", redmine))
        // Jira lists only the steps from here, so the current status is not among them.
        XCTAssertNil(question("In Progress", .inProgress, current: "In Progress", choices("To Do", "Done")))
    }

    func testAsksWithoutASuggestionOnlyWhenThereIsAChoice() {
        let asked = question("Later", .normal, current: "New", redmine)
        XCTAssertNotNil(asked)
        XCTAssertNil(asked?.suggestion)
        // A GitHub issue in no project: open, and nothing about "In progress" to offer.
        XCTAssertNil(question("In Progress", .inProgress, current: "Open", choices("Open", "Closed")))
        XCTAssertEqual(question("Done", .done, current: "Open", choices("Open", "Closed"))?.suggestion?.name, "Closed")
    }

    private let people = [TrackerChoice(id: "1", name: "Me"), TrackerChoice(id: "2", name: "Reviewer")]

    private func handover(current: String, column: String = "Review", status: String = "In Progress",
                          remembered: String?, several: Bool = false) -> StatusQuestion? {
        var options = TicketOptions(statuses: redmine, currentStatus: status)
        options.assignees = people
        options.currentAssignees = [current]
        options.severalAssignees = several
        return StatusQuestion.make(task: UUID(), column: BoardColumn(name: column, role: .normal), options: options,
                                   remembered: nil, askAssignee: true, rememberedAssignee: remembered)
    }

    func testTheAssigneeRidesAlongAndOffersWhoWasPickedLastTime() {
        let asked = handover(current: "1", remembered: "2")
        XCTAssertEqual(asked?.suggestion?.name, "Code Review")
        XCTAssertEqual(asked?.assigneeSuggestion?.name, "Reviewer")
        XCTAssertEqual(asked?.currentAssignee, "Me")
        XCTAssertEqual(asked?.assignees.map(\.name), ["Nobody", "Reviewer"])
        XCTAssertNil(handover(current: "1", remembered: nil)?.assigneeSuggestion)
    }

    func testTheAssigneeAloneAsksOnlyWhenSomeoneElseIsRemembered() {
        // The status already fits, so only the assignee is left to ask about.
        let asked = handover(current: "1", status: "Code Review", remembered: "2")
        XCTAssertEqual(asked?.statuses, [])
        XCTAssertEqual(asked?.assigneeSuggestion?.name, "Reviewer")
        XCTAssertNil(handover(current: "2", status: "Code Review", remembered: "2"))
        XCTAssertNil(handover(current: "1", status: "Code Review", remembered: nil))
    }

    func testNobodyCanBeRememberedButNotWhereSeveralAreAssigned() {
        XCTAssertEqual(handover(current: "1", remembered: "")?.assigneeSuggestion, StatusQuestion.nobody)
        let several = handover(current: "1", remembered: "2", several: true)
        XCTAssertEqual(several?.assignees.map(\.name), ["Reviewer"])
        XCTAssertEqual(several?.keptAssignees, ["1"])
    }

    func testASpaceThatDoesNotAskHasNoAssignees() {
        XCTAssertEqual(question("Done", .done, current: "New", redmine)?.assignees, [])
    }
}
