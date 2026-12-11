import Foundation

/// One line of the operator's log. `board` lines are written by the app for every change made
/// through `board.sock`, so the log does not depend on the operator saying what it did;
/// `operator` lines are what the operator chose to write (`TaskDeck board log`).
struct OperatorLogEntry: Codable, Equatable, Identifiable {
    enum Source: String, Codable { case board, `operator` }

    var id = UUID()
    var at = Date()
    var source: Source
    var text: String
    var task: UUID?
}

/// The log is this Mac's own, beside `data.json` and never synced: the operator runs on one Mac.
enum OperatorLog {
    static let kept = 2000

    static var url: URL { BoardCoding.folder.appendingPathComponent("operator-log.json") }

    static func load(from url: URL = url) -> [OperatorLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? BoardCoding.decoder.decode([OperatorLogEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [OperatorLogEntry], to url: URL = url) {
        guard let data = try? BoardCoding.encoder.encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Adds an entry and keeps only the newest `kept`.
    static func appending(_ entry: OperatorLogEntry, to entries: [OperatorLogEntry]) -> [OperatorLogEntry] {
        Array((entries + [entry]).suffix(kept))
    }
}

extension AppStore {
    @discardableResult
    func logOperator(_ source: OperatorLogEntry.Source, _ text: String, task: UUID? = nil) -> OperatorLogEntry {
        let entry = OperatorLogEntry(source: source, text: String(text.prefix(4000)), task: task)
        operatorLog = OperatorLog.appending(entry, to: operatorLog)
        OperatorLog.save(operatorLog)
        return entry
    }

    func clearOperatorLog() {
        operatorLog = []
        OperatorLog.save([])
    }
}
