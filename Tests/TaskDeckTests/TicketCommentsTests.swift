import XCTest
@testable import TaskDeck

final class TicketCommentsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func comment(_ minute: Double, by author: String = "ana", _ body: String = "Hello", bot: Bool = false) -> TicketDetail.Comment {
        TicketDetail.Comment(id: "\(minute)", author: author.capitalized, date: "", body: body, raw: nil, authorId: author,
                             at: t0.addingTimeInterval(minute * 60), automated: bot ? true : nil)
    }

    private func look(_ comments: [TicketDetail.Comment], _ marks: TicketCommentMarks?, ticket: String = "s|abc-1")
        -> (marks: TicketCommentMarks, fresh: [TicketDetail.Comment])? {
        TicketComments.look(at: comments, ticket: ticket, marks: marks, mine: ["me"])
    }

    func testTheFirstLookOnlyTakesNote() throws {
        let first = try XCTUnwrap(look([comment(1), comment(2)], nil))
        XCTAssertTrue(first.fresh.isEmpty)
        XCTAssertNil(first.marks.waiting)
        XCTAssertNil(look([comment(1), comment(2)], first.marks))
        let next = try XCTUnwrap(look([comment(1), comment(2), comment(3, "**Broken** again")], first.marks))
        XCTAssertEqual(next.fresh.map(\.id), ["3.0"])
        XCTAssertEqual(next.marks.waiting, TicketCommentNews(count: 1, author: "Ana", text: "Broken again", at: t0.addingTimeInterval(180)))
        // Told once.
        XCTAssertNil(look([comment(1), comment(2), comment(3)], next.marks))
    }

    func testATicketWithNoCommentsYetTellsItsFirst() throws {
        let first = try XCTUnwrap(look([], nil))
        XCTAssertEqual(look([comment(1)], first.marks)?.fresh.count, 1)
    }

    /// Mine, a bot's, and Redmine's changes with no text are no news; a reply of mine does not
    /// hide somebody else's comment either, since an agent may have posted it.
    func testOnlyWhatOtherPeopleWroteIsNews() throws {
        let start = try XCTUnwrap(look([comment(0)], nil)).marks
        let quiet = try XCTUnwrap(look([comment(0), comment(1, by: "Me"), comment(2, by: "ci", bot: true), comment(9, "  ")], start))
        XCTAssertTrue(quiet.fresh.isEmpty)
        XCTAssertNil(quiet.marks.news)
        XCTAssertEqual(quiet.marks.seenAt, t0.addingTimeInterval(120))
        let answered = try XCTUnwrap(look([comment(0), comment(1), comment(2, by: "me")], start))
        XCTAssertEqual(answered.fresh.count, 1)
        XCTAssertNotNil(answered.marks.waiting)
    }

    func testUnclearedCommentsAddUp() throws {
        var marks = try XCTUnwrap(look([comment(0)], nil)).marks
        marks = try XCTUnwrap(look([comment(1)], marks)).marks
        marks = try XCTUnwrap(look([comment(2, by: "bo"), comment(3, by: "bo")], marks)).marks
        XCTAssertEqual(marks.waiting?.count, 3)
        marks.readAt = marks.news?.at
        XCTAssertNil(marks.waiting)
        XCTAssertEqual(look([comment(4)], marks)?.marks.waiting?.count, 1)
    }

    func testAnotherTicketStartsOver() throws {
        let marks = try XCTUnwrap(look([comment(0)], nil)).marks
        let other = try XCTUnwrap(look([comment(5)], marks, ticket: "s|abc-2"))
        XCTAssertTrue(other.fresh.isEmpty)
        XCTAssertEqual(other.marks.ticket, "s|abc-2")
    }

    /// A saved copy from before comments had dates must not set the mark.
    func testACommentWithNoDateIsNotCompared() {
        var old = comment(1)
        old.at = nil
        XCTAssertNil(look([old], nil))
    }

    func testAMarkSurvivesBeingSaved() throws {
        let iso = "2026-12-16T10:11:12.987+0000"
        let at = try XCTUnwrap(RedmineDate.second(iso))
        let marks = TicketCommentMarks(ticket: "s|abc-1", seenAt: at)
        let data = try AppStore.Snapshot.recordEncoder.encode(marks)
        XCTAssertEqual(try AppStore.Snapshot.recordDecoder.decode(TicketCommentMarks.self, from: data).seenAt, at)
    }

    func testANewerCopyOfTheTaskDoesNotTellOrListAgain() throws {
        var here = TaskItem(title: "T")
        here.commentMarks = TicketCommentMarks(ticket: "a", seenAt: t0, readAt: t0,
                                               news: TicketCommentNews(count: 1, author: "Ana", text: "", at: t0))
        var theirs = here
        theirs.title = "Renamed elsewhere"
        theirs.commentMarks?.seenAt = t0.addingTimeInterval(-600)
        theirs.commentMarks?.readAt = nil
        XCTAssertEqual(theirs.keepingSaidMarks(of: here).commentMarks, here.commentMarks)
        theirs.commentMarks = nil
        XCTAssertEqual(theirs.keepingSaidMarks(of: here).commentMarks, here.commentMarks)
        // Cleared here while a newer comment was told there: that one still waits.
        theirs.commentMarks = TicketCommentMarks(ticket: "a", seenAt: t0.addingTimeInterval(60),
                                                 news: TicketCommentNews(count: 2, author: "Bo", text: "", at: t0.addingTimeInterval(60)))
        XCTAssertEqual(theirs.keepingSaidMarks(of: here).commentMarks?.waiting?.author, "Bo")
    }

    func testTheMessageIsFixedTextOnOneLine() {
        let text = TicketCommentAsk.message(ref: "ABC-1", url: "https://j/browse/ABC-1")
        XCTAssertTrue(text.hasPrefix("There is a new comment on ticket ABC-1 (https://j/browse/ABC-1)."))
        XCTAssertEqual(TicketCommentAsk.message(ref: "#5", url: "", custom: "Look\nat {ref}"), "Look at #5")
        XCTAssertEqual(TicketCommentAsk.message(ref: "#5", url: "https://r/5", custom: "Look"), "Look Ticket: #5 (https://r/5)")
        XCTAssertFalse(TicketCommentAsk.message(ref: "#5", url: "").contains("("))
    }

    func testTheSettingsStartOnAndAskingStartsOff() throws {
        let old = try JSONDecoder().decode(NotificationSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(old.comments)
        XCTAssertFalse(old.autoAskComments)
    }

    func testTheOperatorCanAskAboutAComment() throws {
        XCTAssertEqual(try BoardCommand.parse(["ask", "ABC-1", "comment"]).get(), BoardRequest(verb: .ask, task: "ABC-1", kind: "comment"))
        XCTAssertThrowsError(try BoardCommand.parse(["ask", "ABC-1", "comment", "--pr", "3"]).get())
        XCTAssertTrue(OperatorHome.runbook.contains("bin/taskdeck ask <task> comment"))
    }
}
