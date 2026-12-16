import Foundation

/// A notification this Mac sent, kept so it can be read after its banner is gone. It holds what
/// the banner said and what it was about, never its buttons: hours later, stopping that timer or
/// answering that session may no longer mean the same thing.
struct SentNotice: Codable, Identifiable, Equatable {
    var id = UUID()
    var at = Date()
    /// A `Notice.Kind` by its raw name, so a kind from a newer version still loads.
    var kind: String
    var title: String
    var subtitle: String?
    var body: String
    var task: UUID?
    /// The worktree id of the session a click on the banner opened.
    var session: String?
    var link: URL?
    /// The space whose standup a click on the banner opened.
    var standup: UUID?
}

/// The notifications sent, oldest first, in `notice-history.json` beside `data.json`. Never
/// synced: each Mac keeps the ones it sent itself. The operator's notices are not in it, since
/// `OperatorState.notices` already keeps them with their answers.
enum NoticeHistory {
    static let kept = 200

    static var url: URL { BoardCoding.folder.appendingPathComponent("notice-history.json") }

    static func load(from url: URL = url) -> [SentNotice] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? BoardCoding.decoder.decode([SentNotice].self, from: data)) ?? []
    }

    static func save(_ notices: [SentNotice], to url: URL = url) {
        guard let data = try? BoardCoding.encoder.encode(notices) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Adds a notice and keeps only the newest `kept`.
    static func appending(_ notice: SentNotice, to notices: [SentNotice]) -> [SentNotice] {
        Array((notices + [notice]).suffix(kept))
    }
}

/// One of the Inbox's earlier notifications: one of the operator's notices that no longer waits,
/// or any other notification this Mac sent.
enum EarlierNotice: Identifiable {
    case fromOperator(OperatorNoticeRecord)
    case sent(SentNotice)

    var id: UUID {
        switch self {
        case .fromOperator(let notice): return notice.id
        case .sent(let notice): return notice.id
        }
    }

    var at: Date {
        switch self {
        case .fromOperator(let notice): return notice.at
        case .sent(let notice): return notice.at
        }
    }

    /// Both lists in one, newest first. An operator's notice still waiting is left out: it is
    /// in the list above.
    static func merged(_ notices: [OperatorNoticeRecord], _ sent: [SentNotice]) -> [EarlierNotice] {
        (notices.filter { !$0.open }.map(EarlierNotice.fromOperator) + sent.map(EarlierNotice.sent))
            .sorted { $0.at > $1.at }
    }

    /// The list cut into days, in the order it came.
    static func byDay(_ notices: [EarlierNotice], calendar: Calendar = .current) -> [(day: Date, notices: [EarlierNotice])] {
        var days: [(day: Date, notices: [EarlierNotice])] = []
        for notice in notices {
            let day = calendar.startOfDay(for: notice.at)
            if days.last?.day == day { days[days.count - 1].notices.append(notice) } else { days.append((day, [notice])) }
        }
        return days
    }
}

extension AppStore {
    func keepSentNotice(_ notice: SentNotice) {
        noticeHistory = NoticeHistory.appending(notice, to: noticeHistory)
        NoticeHistory.save(noticeHistory)
    }

    /// The session a kept notification opens, when it still exists. Claude Code gives a session a
    /// new id when it is answered, so one no longer found is looked for among its task's.
    func session(of notice: SentNotice) -> AgentSession? {
        guard let worktree = notice.session else { return nil }
        return noticeSession(named: worktree, task: notice.task, link: notice.link)
    }
}
