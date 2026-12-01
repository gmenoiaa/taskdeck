import XCTest
@testable import TaskDeck

final class BoardSortTests: XCTestCase {
    private let alpha = UUID(), beta = UUID()
    private func name(_ id: UUID?) -> String? { id == alpha ? "Alpha" : id == beta ? "beta" : nil }

    private func task(_ ref: String, order: Double, space: UUID? = nil) -> TaskItem {
        var task = TaskItem(projectId: space, ref: ref)
        task.order = order
        return task
    }

    func testRefParts() {
        XCTAssertEqual(task("unify#13143", order: 0).refProject, "unify")
        XCTAssertEqual(task("unify#13143", order: 0).refNumber, 13143)
        XCTAssertEqual(task("WEBSITE-31803", order: 0).refProject, "WEBSITE")
        XCTAssertEqual(task("farmwatch-cloud#18", order: 0).refProject, "farmwatch-cloud")
        XCTAssertNil(task("50712", order: 0).refProject)
        XCTAssertEqual(task("50712", order: 0).refNumber, 50712)
        XCTAssertNil(task("", order: 0).refProject)
        XCTAssertNil(task("", order: 0).refNumber)
    }

    func testPriorityIsTheManualOrder() {
        let tasks = [task("a#2", order: 3), task("a#1", order: 1), task("a#3", order: 2)]
        XCTAssertEqual(BoardSort.priority.apply(tasks, spaceName: name).map(\.ref), ["a#1", "a#3", "a#2"])
    }

    func testNumberLowestFirstWithoutTicketLast() {
        let tasks = [task("", order: 0), task("WEBSITE-31803", order: 1), task("unify#13143", order: 2), task("50712", order: 3)]
        XCTAssertEqual(BoardSort.number.apply(tasks, spaceName: name).map(\.ref),
                       ["unify#13143", "WEBSITE-31803", "50712", ""])
    }

    func testProjectKeepsPriorityInsideAGroup() {
        let tasks = [task("unify#9", order: 1), task("WEBSITE-1", order: 2), task("unify#1", order: 3),
                     task("", order: 0), task("50712", order: 4, space: alpha)]
        // "50712" is a Redmine ticket: it sorts under its space's name.
        XCTAssertEqual(BoardSort.project.apply(tasks, spaceName: name).map(\.ref),
                       ["50712", "unify#9", "unify#1", "WEBSITE-1", ""])
    }

    func testSpaceIgnoresCaseAndPutsNoSpaceLast() {
        let tasks = [task("x", order: 1), task("b2", order: 3, space: beta), task("a", order: 2, space: alpha),
                     task("b1", order: 2, space: beta)]
        XCTAssertEqual(BoardSort.space.apply(tasks, spaceName: name).map(\.ref), ["a", "b1", "b2", "x"])
    }
}
