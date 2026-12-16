import SwiftUI

/// Where a ticket assigned to the user stands: new until it is put on the board or ignored.
enum AssignedState: CaseIterable {
    case new, onBoard, ignored

    /// Ignored and then put on the board by hand is simply on the board.
    static func of(_ ticket: RemoteTicket, onBoard: Set<String>, ignored: Set<String>) -> AssignedState {
        if onBoard.contains(ticket.id) { return .onBoard }
        return ignored.contains(ticket.id) ? .ignored : .new
    }
}

/// The open tickets assigned to the user in each tracker, to add to the board or ignore, also
/// several at once or with the keyboard.
struct AssignedInbox: View {
    @Environment(AppStore.self) private var store
    @State private var shown = Shown.new
    @State private var search = ""
    @State private var selected: Set<String> = []
    /// The row the keyboard is on.
    @State private var cursor: String?
    private static let searchPrompt = "Search tickets"

    private enum Shown: String, CaseIterable {
        case all = "All", new = "New", onBoard = "On Board", ignored = "Ignored"

        func takes(_ state: AssignedState) -> Bool {
            switch self {
            case .all: return true
            case .new: return state == .new
            case .onBoard: return state == .onBoard
            case .ignored: return state == .ignored
            }
        }
    }

    private typealias Listed = (ticket: RemoteTicket, state: AssignedState)

    private var sources: [Project] {
        store.projects.filter { $0.kind != .other && (store.inboxSpace == nil || $0.id == store.inboxSpace) }
    }

    /// The tickets that match the search, space by space, new ones first in each.
    private var matching: [Listed] {
        let onBoard = store.onBoardIds
        return sources.flatMap { space in
            let all: [Listed] = (store.assignedTickets[space.id] ?? [])
                .filter { WordSearch.matches(search, in: [$0.displayRef, $0.title, $0.context, $0.status, $0.type]) }
                .map { ($0, AssignedState.of($0, onBoard: onBoard, ignored: store.ignoredAssigned)) }
            return AssignedState.allCases.flatMap { state in all.filter { $0.state == state } }
        }
    }

    /// The rows on screen, top to bottom.
    private var rows: [Listed] { matching.filter { shown.takes($0.state) } }

    /// The ticked tickets on screen: one hidden by the search or the space is never added unseen.
    private func chosen(_ rows: [Listed]) -> [RemoteTicket] {
        rows.filter { $0.state == .new && selected.contains($0.ticket.id) }.map(\.ticket)
    }

    var body: some View {
        let matching = matching
        let rows = matching.filter { shown.takes($0.state) }
        let chosen = chosen(rows)
        let selectable = rows.filter { $0.state == .new }.map(\.ticket.id)
        let failed = sources.filter { store.assignedErrors[$0.id] != nil }
        InboxPage(choices: Shown.allCases.map { choice in
                      InboxChoice(value: choice, label: choice.rawValue, count: matching.filter { choice.takes($0.state) }.count)
                  },
                  choice: $shown, search: $search, searchPrompt: Self.searchPrompt,
                  empty: rows.isEmpty && failed.isEmpty ? empty : nil,
                  note: "Trackers are read every 15 minutes.", cursor: cursor) {
            InboxRefresh(loading: store.refreshingAssigned) { Task { await store.refreshAssigned() } }
            Button(chosen.isEmpty ? "Select All" : "Clear Selection") {
                if chosen.isEmpty { selected.formUnion(selectable) } else { selected.removeAll() }
            }
            .tint(nil)
            .disabled(selectable.isEmpty)
            Button(chosen.isEmpty ? "Add to Board" : "Add \(chosen.count) to Board") { add(chosen) }
                .disabled(chosen.isEmpty)
                .primaryGlass()
        } rows: {
            ForEach(sources) { space in
                let listed = rows.filter { $0.ticket.projectId == space.id }
                let error = store.assignedErrors[space.id]
                if !listed.isEmpty || error != nil {
                    Section("\(space.name) · \(space.kind.label) (\(listed.count))") {
                        if let error {
                            // The list under it, if any, is the last one that could be read.
                            Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                        }
                        ForEach(listed, id: \.ticket.id) { row($0) }
                    }
                }
            }
        }
        .background(KeyCatcher(field: Self.searchPrompt, handler: { key($0, inSearch: $1) }))
        // Not tied to the tab's life: leaving it mid-way would cancel the requests and show them as errors.
        .onAppear { Task { await store.refreshAssigned() } }
    }

    private var empty: (title: String, icon: String, text: String) {
        let icon = "tray.and.arrow.down"
        if sources.isEmpty {
            return ("No tracker", icon, store.inboxSpace == nil ? "No space has a tracker set up." : "This space has no tracker.")
        }
        if store.refreshingAssigned, sources.allSatisfy({ store.assignedTickets[$0.id] == nil }) {
            return ("Reading the trackers…", icon, "Tickets assigned to you show up here.")
        }
        if shown == .new, search.isEmpty {
            return ("Nothing new", icon, "Everything assigned to you here is on the board or ignored.")
        }
        return ("Nothing to show", icon, "No ticket matches what is picked above.")
    }

    private func row(_ item: Listed) -> some View {
        let id = item.ticket.id
        return AssignedRow(ticket: item.ticket, state: item.state, naming: false,
                           ticked: Binding(get: { selected.contains(id) },
                                           set: { if $0 { selected.insert(id) } else { selected.remove(id) } }))
            .id(id)
            .listRowBackground(cursor == id ? Theme.accent.opacity(0.12) : nil)
    }

    private func add(_ tickets: [RemoteTicket]) {
        store.addToBoard(tickets)
        selected.removeAll()
    }

    /// Up and down move along the rows, also while the search field has the keyboard. The rest
    /// needs the field empty or elsewhere, so a space or a letter typed into it stays text.
    private func key(_ event: NSEvent, inSearch: Bool) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let rows = rows
        let at = rows.firstIndex { $0.ticket.id == cursor }
        switch event.keyCode {
        // Tab goes from the search to the rows and back. macOS alone would leave it in the
        // field: it only moves Tab between text fields, and this window has one.
        case 48:
            if inSearch {
                event.window?.makeFirstResponder(nil)
                if at == nil { cursor = rows.first?.ticket.id }
            } else {
                focusToolbarSearch(placeholder: Self.searchPrompt)
            }
            return true
        case 125:
            guard !rows.isEmpty else { return false }
            cursor = rows[min((at ?? -1) + 1, rows.count - 1)].ticket.id
            return true
        case 126:
            guard !rows.isEmpty else { return false }
            cursor = rows[max((at ?? 1) - 1, 0)].ticket.id
            return true
        // Return adds what is ticked; with nothing ticked, the row the keyboard is on.
        case 36, 76:
            let chosen = chosen(rows)
            if !chosen.isEmpty { add(chosen); return true }
            guard let at, rows[at].state == .new, !(inSearch && !search.isEmpty) else { return false }
            add([rows[at].ticket])
            return true
        default: break
        }
        guard let at, !(inSearch && !search.isEmpty) else { return false }
        let (ticket, state) = rows[at]
        if event.keyCode == 49 {
            guard state == .new else { return false }
            selected.formSymmetricDifference([ticket.id])
            return true
        }
        guard !inSearch, event.charactersIgnoringModifiers?.lowercased() == "i", state != .onBoard else { return false }
        selected.remove(ticket.id)
        store.setIgnored(ticket, state == .new)
        // Stay in place: the next row moves up under the keyboard.
        cursor = rows.indices.contains(at + 1) ? rows[at + 1].ticket.id : (at > 0 ? rows[at - 1].ticket.id : nil)
        return true
    }
}

/// An assigned ticket in the toolbar's popup and in the Inbox. A click opens it in the tracker;
/// the cross of a new one ignores it.
struct AssignedRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.wideRows) private var wide
    let ticket: RemoteTicket
    let state: AssignedState
    /// Whether the line under the title names the space: not where the list is grouped by it.
    let naming: Bool
    /// Puts a checkbox in the icon's place of a new ticket.
    var ticked: Binding<Bool>?

    private var space: Project? { store.project(ticket.projectId) }

    var body: some View {
        InboxRow(icon: icon, color: .secondary,
                 clearHelp: state == .new ? "Ignore this ticket: it is not listed or announced again. It can be restored from “Ignored” in the Inbox." : nil,
                 ticked: state == .new ? ticked : nil,
                 onOpen: { if let url = URL(string: ticket.url) { Browser.open(url, space: space) } },
                 onClear: { store.setIgnored(ticket, true) }) {
            Text(verbatim: "\(ticket.displayRef) \(ticket.title)").lineLimit(2)
                .foregroundStyle(state == .new ? .primary : .secondary)
        } text: {
            Text(verbatim: [naming ? space?.name ?? "" : "", ticket.type ?? "", ticket.context, ticket.status, wide ? ticket.updated : ""]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .help("Open the ticket in the browser")
        } actions: {
            switch state {
            case .new: RowActions([[RowAction("Add to Board") { store.addToBoard([ticket]) }]])
            case .ignored: RowActions([[RowAction("Restore") { store.setIgnored(ticket, false) }]])
            case .onBoard:
                RowActions([[RowAction("Open Task") {
                    store.openTask = store.task(project: ticket.projectId, ref: ticket.ref)?.id
                }]])
            }
        }
    }

    private var icon: String {
        switch state {
        case .new: return "tray.and.arrow.down"
        case .onBoard: return "checkmark"
        case .ignored: return "eye.slash"
        }
    }
}
