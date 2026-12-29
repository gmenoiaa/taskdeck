import Foundation

/// The version of what `data.json` holds. Raise it whenever a saved field is added, renamed or
/// changes meaning: a build only merges copies of its own version, and never saves over a file
/// written by a newer one (it would drop the fields it does not know).
enum SyncSchema {
    // 2: sync stamps are written as seconds with their fraction (`SyncMeta`).
    // 3: the standup and unlogged-time reminder dates and the assigned tickets already told
    //    about are synced ("said", "assigned"); an older build would drop them as deleted.
    // 4: a task can carry a session request for another Mac (`TaskItem.startRequest`), and each
    //    Mac publishes the runners, agents and repositories it has (`HostState.runners`).
    // 5: a session can be monitoring (`SessionStatus.Kind.monitoring`, `PublishedSession.watching`);
    //    an older build cannot read a host record that says so.
    // 6: moving a card asks about its ticket's status (`NotificationSettings.askStatusOnMove`), and
    //    a space remembers the status and the assignee picked for each column
    //    (`Project.columnStatuses`, `columnAssignees`, `askAssigneeOnMove`).
    // 7: news on a pull request can go to its session by itself
    //    (`NotificationSettings.autoAskChecks`, `autoAskConflict`, `autoAskFeedback`,
    //    `autoAskApproved`, `autoAskMerged`), in the user's own words (`askMessages`).
    // 8: a space says whether an operator session may see it (`Project.operatorLevel`).
    // 9: a space says how to know a merge reached production and how to check it there
    //    (`Project.deployRule`, `verifyInstructions`, `verifierRunsCommands`).
    // 10: repositories are records of their own ("repo:<owner/name>", `Repository`), and a space
    //    lists the ones it works in (`Project.repositoryKeys`). `Project.verifyInstructions` becomes
    //    the part shared by the space's repositories; each has its own (`Repository.verifyNotes`).
    // 11: `Project.operatorAnswersSessions`, the operator answering this space's sessions.
    // 12: the review requests already told about are synced ("reviews", `ReviewRequests`), with
    //    their two settings (`NotificationSettings.reviewRequests`, `reviewRequestsTeams`).
    // 13: a repository says which branch its deploy workflows run on, and which GitHub environments
    //    mean production (`Repository.deployBranch`, `deployEnvironments`).
    // 14: the comments already told about are marked on each task (`TaskItem.commentMarks`), with
    //    their two settings (`NotificationSettings.comments`, `autoAskComments`).
    // 15: a pull request's unresolved review threads are counted apart (`TaskPullRequest.unresolved`)
    //    and no longer in `waiting`.
    // 16: a pull request's open SonarQube issues (`TaskPullRequest.sonarIssues`).
    // 17: a code review is a task marked as one (`TaskItem.review`, `reviewEnded`), listed in the
    //    Inbox and not on the board; an older build would show it as a card and drop the mark.
    static let current = 17
}

/// This Mac, as told apart from the user's other Macs. Made once and kept in this Mac's user
/// defaults, never in the data file, which is shared.
enum Machine {
    static var id: String {
        // A test peer run on the same Mac (`TaskDeck serve`) must be another Mac to the app.
        if let given = ProcessInfo.processInfo.environment["TASKDECK_MACHINE_ID"], !given.isEmpty { return given }
        let key = "machineId"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: key)
        return made
    }
}

/// When each synced record last changed, and when each deleted one went. Saved in `data.json`
/// beside the records, keyed like `SyncDocument.records` ("task:<id>", "space:<id>"…).
struct SyncMeta: Codable, Equatable {
    var modified: [String: Date] = [:]
    var deleted: [String: Date] = [:]

    init(modified: [String: Date] = [:], deleted: [String: Date] = [:]) {
        self.modified = modified
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey { case modified, deleted }

    // Written as seconds with their fraction, not as the file's ISO dates, which keep whole
    // seconds only: a change a Mac makes while merging (sent marks it keeps) must come out newer
    // than the edit it merged, even within the same second, or it would not travel back.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(modified.mapValues(\.timeIntervalSince1970), forKey: .modified)
        try c.encode(deleted.mapValues(\.timeIntervalSince1970), forKey: .deleted)
    }

    /// Reads both forms: seconds as written now, and the ISO dates of files from before.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func dates(_ key: CodingKeys) throws -> [String: Date] {
            if let seconds = try? c.decodeIfPresent([String: Double].self, forKey: key) {
                return seconds.mapValues { Date(timeIntervalSince1970: $0) }
            }
            return try c.decodeIfPresent([String: Date].self, forKey: key) ?? [:]
        }
        modified = try dates(.modified)
        deleted = try dates(.deleted)
    }
}

/// The part of the data that follows the user between Macs, one record at a time. A record's
/// value is its JSON as saved, with this Mac's own fields left out, so two copies can be compared
/// and the newer one chosen without knowing what kind of record it is.
struct SyncDocument: Codable, Equatable {
    var schema: Int
    var records: [String: Data] = [:]
    var meta = SyncMeta()
}

enum SyncMerge {
    /// How long a deletion is remembered. A copy that was apart for longer can bring a deleted
    /// record back.
    static let keepDeletions: TimeInterval = 30 * 86400

    enum Failure: LocalizedError, Equatable {
        case otherSchema(mine: Int, theirs: Int)

        var errorDescription: String? {
            switch self {
            case let .otherSchema(mine, theirs):
                return theirs > mine
                    ? "The other copy was saved by a newer TaskDeck (data version \(theirs), this one knows \(mine)). Update this Mac first."
                    : "The other copy was saved by an older TaskDeck (data version \(theirs), this one knows \(mine)). Update the other Mac first."
            }
        }
    }

    /// Record by record, the newest wins. A deletion wins over every change made before it, and a
    /// change made after a deletion brings the record back. Times are kept to the second, so two
    /// Macs can stamp the same record in the same second: then the greater contents win, the same
    /// answer on every Mac, or each would keep its own and they would never agree. Merging a copy
    /// with itself changes nothing. Deletions older than `keepDeletions` are forgotten.
    static func merge(_ mine: SyncDocument, _ theirs: SyncDocument, now: Date = Date()) throws -> SyncDocument {
        guard mine.schema == theirs.schema else {
            throw Failure.otherSchema(mine: mine.schema, theirs: theirs.schema)
        }
        var out = SyncDocument(schema: mine.schema)
        let keys = Set(mine.records.keys).union(theirs.records.keys)
            .union(mine.meta.deleted.keys).union(theirs.meta.deleted.keys)
        for key in keys {
            // The newer version of the record that still exists somewhere.
            var best: (value: Data, at: Date)?
            for side in [mine, theirs] {
                guard let value = side.records[key] else { continue }
                let at = side.meta.modified[key] ?? .distantPast
                if let current = best {
                    if at > current.at || (at == current.at && current.value.lexicographicallyPrecedes(value)) {
                        best = (value, at)
                    }
                } else {
                    best = (value, at)
                }
            }
            let deletedAt = [mine.meta.deleted[key], theirs.meta.deleted[key]].compactMap { $0 }.max()
            if let deletedAt, deletedAt >= (best?.at ?? .distantPast) {
                if now.timeIntervalSince(deletedAt) < keepDeletions { out.meta.deleted[key] = deletedAt }
            } else if let best {
                out.records[key] = best.value
                if best.at != .distantPast { out.meta.modified[key] = best.at }
            }
        }
        return out
    }

    /// Brings the stamps up to date for what changed since the last save: a record whose JSON
    /// differs from `before` was changed now, one that is gone was deleted now. Deletions past
    /// `keepDeletions` are dropped.
    static func stamp(_ meta: SyncMeta, before: [String: Data], after: [String: Data], now: Date = Date()) -> SyncMeta {
        var meta = meta
        for (key, value) in after where before[key] != value {
            meta.modified[key] = now
            meta.deleted[key] = nil
        }
        for key in before.keys where after[key] == nil {
            meta.deleted[key] = now
            meta.modified[key] = nil
        }
        meta.deleted = meta.deleted.filter { now.timeIntervalSince($0.value) < keepDeletions }
        return meta
    }
}
