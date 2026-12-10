import XCTest
@testable import TaskDeck

final class LinkSpaceTests: XCTestCase {
    private func space(_ name: String, _ kind: TrackerKind, _ base: String, org: String? = nil, target: String? = nil) -> Project {
        var p = Project()
        p.name = name
        p.kind = kind
        p.baseURL = base
        p.githubOrg = org
        p.createTarget = target
        return p
    }

    func testSpaceOfLink() {
        let redmine = space("R", .redmine, "https://redmine.example.com")
        let jira = space("J", .jira, "https://acme.atlassian.net/")
        let plain = space("G", .github, "")
        let org = space("O", .github, "https://github.com", org: "Acme")
        let based = space("B", .github, "https://github.com/widgets")
        let last = space("L", .github, "", target: "solo/tool")
        let other = space("X", .other, "https://redmine.example.com")
        let all = [other, redmine, jira, plain, org, based, last]
        func name(_ link: String, preferring: UUID? = nil) -> String? {
            LinkResolver.space(of: link, among: all, preferring: preferring)?.name
        }
        XCTAssertEqual(name("https://redmine.example.com/issues/12"), "R")
        XCTAssertEqual(name(" https://acme.atlassian.net/browse/AB-1 "), "J")
        XCTAssertEqual(name("https://github.com/acme/api/issues/3"), "O")
        XCTAssertEqual(name("https://github.com/widgets/app/issues/3"), "B")
        XCTAssertEqual(name("https://github.com/solo/tool/issues/3"), "L")
        // Nothing names a space: the one in use, else the first on that host.
        XCTAssertEqual(name("https://github.com/unknown/x/issues/3"), "G")
        XCTAssertEqual(name("https://github.com/unknown/x/issues/3", preferring: last.id), "L")
        // What the link names beats the space in use.
        XCTAssertEqual(name("https://github.com/acme/api/issues/3", preferring: last.id), "O")
        XCTAssertNil(name("https://elsewhere.example.com/issues/1"))
        XCTAssertNil(name("12345"))
        XCTAssertNil(name("see https://redmine.example.com/issues/12"))
    }
}
