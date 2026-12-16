import Foundation

/// What the trackers list as assigned to me: kept between launches so the screen opens with the
/// last answer, read again in the background, and compared with the last look to report new ones.
extension AppStore {
    private static var assignedURL: URL {
        dataURL.deletingLastPathComponent().appendingPathComponent("assigned.json")
    }

    func loadAssigned() {
        guard let data = try? Data(contentsOf: Self.assignedURL),
              let saved = try? JSONDecoder().decode([String: [RemoteTicket]].self, from: data) else { return }
        // Pull requests saved before the list was limited to issues would show until the next refresh.
        assignedTickets = Dictionary(uniqueKeysWithValues: saved.compactMap { key, list in
            UUID(uuidString: key).map { ($0, list.filter { $0.status != "Open PR" }) }
        })
    }

    private func saveAssigned() {
        let byName = Dictionary(uniqueKeysWithValues: assignedTickets.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(byName) { try? data.write(to: Self.assignedURL, options: .atomic) }
    }

    /// The ids (`RemoteTicket.id`) the board's tasks have, archived ones too.
    var onBoardIds: Set<String> {
        Set(tasks.map { "\($0.projectId?.uuidString ?? "")|\($0.ref.lowercased())" })
    }

    /// Tickets assigned to me that still need a decision: not on the board and not ignored.
    var assignedPending: [RemoteTicket] {
        let onBoard = onBoardIds
        return projects.flatMap { assignedTickets[$0.id] ?? [] }
            .filter { !onBoard.contains($0.id) && !ignoredAssigned.contains($0.id) }
    }

    /// The spaces whose tickets are listed from `space`: that one, or every one with a tracker when
    /// none is picked or it has no tracker, as the Inbox opens (`showInbox`).
    func assignedSources(in space: UUID?) -> [Project] {
        if let space = project(space), space.kind != .other { return [space] }
        return projects.filter { $0.kind != .other }
    }

    /// `assignedPending` of those spaces: what the toolbar counts and its popup lists.
    func assignedPending(in space: UUID?) -> [RemoteTicket] {
        let sources = Set(assignedSources(in: space).map(\.id))
        return assignedPending.filter { sources.contains($0.projectId) }
    }

    /// Puts assigned tickets on the board, in the column new tasks go to.
    func addToBoard(_ tickets: [RemoteTicket]) {
        let added = tickets.map { t in
            // GitHub's list only says "open"; the read below gets the real state (draft, merged…).
            TaskItem(projectId: t.projectId, ref: t.ref, title: t.title, url: t.url, status: defaultColumnId,
                     remoteStatus: project(t.projectId)?.kind == .github ? nil : t.status, remoteType: t.type)
        }
        for task in added { upsert(task) }
        // Only these: the whole board is read every 15 minutes anyway, and a read of it already
        // running would not know them.
        Task {
            for task in added {
                guard let space = project(task.projectId),
                      let detail = try? await TicketFetcher.fetch(project: space, ref: task.ref, url: task.url) else { continue }
                received(detail, for: task.id)
            }
        }
    }

    func setIgnored(_ ticket: RemoteTicket, _ ignored: Bool) {
        if ignored { ignoredAssigned.insert(ticket.id) } else { ignoredAssigned.remove(ticket.id) }
        save()
    }

    /// Asks every tracker again. A tracker that cannot be read keeps its last list and reports why.
    func refreshAssigned() async {
        guard !refreshingAssigned else { return }
        refreshingAssigned = true
        defer { refreshingAssigned = false }
        let sources = projects.filter { $0.kind != .other }
        var complete = !sources.isEmpty
        await withTaskGroup(of: (UUID, Result<[RemoteTicket], Error>).self) { group in
            for project in sources {
                group.addTask {
                    do { return (project.id, .success(try await TicketFetcher.assigned(project: project))) }
                    catch { return (project.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let list):
                    assignedTickets[id] = list
                    assignedErrors[id] = nil
                case .failure(let error):
                    assignedErrors[id] = error.localizedDescription
                    complete = false
                }
            }
        }
        // Lists of spaces that no longer exist would otherwise stay in the file for ever.
        let known = Set(projects.map(\.id))
        assignedTickets = assignedTickets.filter { known.contains($0.key) }
        saveAssigned()
        noticeNewAssignments(complete: complete)
    }

    /// Asks one space's tracker again, for a standup. New tickets are not announced here: the
    /// regular look over every tracker does that, and needs all of them to compare.
    func refreshAssigned(space: Project) async {
        guard space.kind != .other else { return }
        do {
            assignedTickets[space.id] = try await TicketFetcher.assigned(project: space)
            assignedErrors[space.id] = nil
        } catch {
            assignedErrors[space.id] = error.localizedDescription
        }
        saveAssigned()
    }

    /// Reports tickets that were not assigned to me at the last look. The very first look only
    /// takes note, so the whole backlog is not reported; ignored tickets never are.
    private func noticeNewAssignments(complete: Bool) {
        let current = projects.flatMap { assignedTickets[$0.id] ?? [] }
        let ids = Set(current.map(\.id))
        guard let known = knownAssigned else {
            // Only a full answer is a fair starting point; a partial one would report the rest later.
            if complete {
                knownAssigned = ids
                save()
            }
            return
        }
        // The list is shared between Macs and moved on only by the one that tells: another Mac
        // taking note silently would leave the lead, once it takes over, nothing to tell.
        guard ids != known, isLead else { return }
        // What is assigned now, not everything ever seen: a ticket handed to someone else and
        // then back to me is news again. A tracker that failed keeps its last list in
        // `assignedTickets`, so its tickets are not forgotten by one bad answer.
        knownAssigned = ids
        save()
        // On the board or not: a card already there is the usual case of a ticket coming back.
        let fresh = current.filter { !known.contains($0.id) && !ignoredAssigned.contains($0.id) }
        guard notify.assigned, !fresh.isEmpty else { return }
        let lines = fresh.prefix(4).map { "\($0.displayRef) \($0.title)" }.joined(separator: "\n")
        // A ticket that came back may have its card already.
        let card = fresh.count == 1 ? task(project: fresh[0].projectId, ref: fresh[0].ref).flatMap { $0.archived ? nil : $0.id } : nil
        Notifier.send(kind: .assigned, title: fresh.count == 1 ? "Ticket assigned to you" : "\(fresh.count) tickets assigned to you",
                      body: lines + (fresh.count > 4 ? "\n…" : ""), opens: [.task, .assigned], task: card)
    }
}
