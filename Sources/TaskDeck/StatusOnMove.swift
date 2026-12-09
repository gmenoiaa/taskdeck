import SwiftUI

/// Which of a ticket's statuses fits the column its card was moved to.
enum StatusSuggestion {
    /// A name with only its letters and digits, lower case: "In Progress" and "in-progress" are
    /// the same status.
    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// What a status is usually called for each kind of column, most fitting first. The agents'
    /// column has none: a card waiting for an agent is not being worked on yet.
    private static func words(for role: ColumnRole) -> [String] {
        switch role {
        case .backlog: return ["todo", "new", "open", "backlog", "ready"]
        case .inProgress: return ["inprogress", "progress", "doing", "development", "working", "started"]
        case .watching: return ["feedback", "waiting", "review", "blocked", "onhold", "pending"]
        case .done: return ["done", "resolved", "closed", "complete", "fixed", "finished"]
        case .agents, .normal: return []
        }
    }

    /// The status to offer. `remembered` is the one picked the last time a card of this space
    /// went to this column, which wins over any guess while the tracker still has it.
    static func pick(column: BoardColumn, among statuses: [TrackerChoice], remembered: String? = nil) -> TrackerChoice? {
        let keyed = statuses.map { (choice: $0, key: key($0.name)) }.filter { !$0.key.isEmpty }
        if let remembered, let match = keyed.first(where: { $0.key == key(remembered) }) { return match.choice }
        let name = key(column.name)
        if let match = keyed.first(where: { $0.key == name }) { return match.choice }
        // Short names are left out: "open" is inside "reopened", "do" inside "done".
        if name.count >= 5, let match = keyed.first(where: { $0.key.contains(name) || ($0.key.count >= 5 && name.contains($0.key)) }) {
            return match.choice
        }
        // "In Review" and "Code Review" share the word that matters.
        let parts = column.name.split { !$0.isLetter && !$0.isNumber }.map { key(String($0)) }.filter { $0.count >= 5 }
        if let match = keyed.first(where: { status in parts.contains { status.key.contains($0) } }) { return match.choice }
        let usual = words(for: column.role)
        for word in usual { if let match = keyed.first(where: { $0.key == word }) { return match.choice } }
        for word in usual { if let match = keyed.first(where: { $0.key.contains(word) }) { return match.choice } }
        return nil
    }
}

/// Asked at the bottom of the board after a card changed column: whether its ticket's status,
/// and in the spaces that want it its assignee, should follow. Never saved.
struct StatusQuestion: Identifiable, Equatable {
    /// "Nobody" in the assignee menu; its empty id is also what a space remembers for it.
    static let nobody = TrackerChoice(id: "", name: "Nobody")

    let id = UUID()
    let taskId: UUID
    let columnId: String
    /// What the ticket can be changed to, without the status it has now. Empty when the status
    /// is not asked about, or was already changed by an answer whose assignee part failed.
    var statuses: [TrackerChoice] = []
    var current: String?
    /// The status that fits the column best; nil when none does, and then it is kept unless picked.
    var suggestion: TrackerChoice?
    /// Who the ticket can be given to, without who has it now. Empty when the space does not ask.
    var assignees: [TrackerChoice] = []
    /// Who has the ticket now, by name; nil for nobody.
    var currentAssignee: String?
    /// Who got the ticket the last time a card of this space went to this column.
    var assigneeSuggestion: TrackerChoice?
    /// GitHub: the person picked is added to the ones the ticket has.
    var addsAssignee = false
    var keptAssignees: [String] = []
    var sending = false
    var failure: String?
    /// A status the tracker can take the ticket through after refusing the direct change.
    var detour: TrackerChoice?
    var made = Date()

    /// Nil when there is nothing worth asking: the ticket already has the status that fits, or
    /// nothing fits and there is no real choice either (a GitHub issue that is only open or
    /// closed). The assignee alone brings the question up only when the person remembered for
    /// the column is not who has the ticket; otherwise it rides along with the status.
    static func make(task: UUID, column: BoardColumn, options: TicketOptions, remembered: String?,
                     askAssignee: Bool = false, rememberedAssignee: String? = nil) -> StatusQuestion? {
        var question = StatusQuestion(taskId: task, columnId: column.id, current: options.currentStatus)
        let current = options.currentStatus.map(StatusSuggestion.key) ?? ""
        let others = options.statuses.filter { StatusSuggestion.key($0.name) != current }
        // Jira lists only where the ticket can go, so the status it has takes part by name.
        var candidates = others
        if let name = options.currentStatus, !current.isEmpty { candidates.insert(TrackerChoice(id: "", name: name), at: 0) }
        let pick = StatusSuggestion.pick(column: column, among: candidates, remembered: remembered)
        let alreadyThere = pick.map { StatusSuggestion.key($0.name) == current } ?? false
        let asksStatus = !alreadyThere && !others.isEmpty && (pick != nil || others.count > 1)
        if asksStatus {
            question.statuses = others
            question.suggestion = pick
        }
        if askAssignee, !options.assignees.isEmpty {
            let has = options.currentAssignees
            var people = options.assignees.filter { !has.contains($0.id) }
            if !options.severalAssignees, !has.isEmpty { people.insert(nobody, at: 0) }
            let names = options.assignees.filter { has.contains($0.id) }.map(\.name)
            question.assignees = people
            question.currentAssignee = names.isEmpty ? nil : names.joined(separator: ", ")
            question.assigneeSuggestion = rememberedAssignee.flatMap { id in people.first { $0.id == id } }
            question.addsAssignee = options.severalAssignees
            question.keptAssignees = has.sorted()
        }
        guard asksStatus || question.assigneeSuggestion != nil else { return nil }
        return question
    }
}

extension AppStore {
    /// After a card went to another column by hand: reads what its ticket's status can be and
    /// asks whether to change it. A tracker that does not answer just means no question.
    func askStatus(afterMoving id: UUID, to column: BoardColumn) {
        statusQuestions.removeAll { $0.taskId == id }
        guard notify.askStatusOnMove, let task = task(id), let project = project(task.projectId),
              TicketFetcher.canEdit(project.kind), TicketFetcher.canFetch(project: project, task: task) else { return }
        Task {
            guard let options = try? await TicketFetcher.options(project: project, ref: task.ref, url: task.url) else { return }
            // The card may have moved on, or gone, while the tracker answered.
            guard let now = self.task(id), now.status == column.id, !now.archived else { return }
            let space = self.project(now.projectId)
            guard let question = StatusQuestion.make(task: id, column: column, options: options,
                                                     remembered: space?.columnStatuses?[column.id],
                                                     askAssignee: space?.askAssigneeOnMove == true,
                                                     rememberedAssignee: space?.columnAssignees?[column.id]) else { return }
            statusQuestions.removeAll { $0.taskId == id }
            statusQuestions.append(question)
        }
    }

    /// Changes the ticket to what was picked; nil keeps that part as it is. `via` is the detour
    /// offered after the tracker refused the direct change of status.
    func answerStatus(_ questionId: UUID, status: TrackerChoice?, assignee: TrackerChoice? = nil,
                      via: TrackerChoice? = nil) async {
        guard let question = statusQuestions.first(where: { $0.id == questionId }), !question.sending,
              let task = task(question.taskId), let project = project(task.projectId) else {
            statusQuestions.removeAll { $0.id == questionId }
            return
        }
        update(questionId) { $0.sending = true; $0.failure = nil; $0.detour = nil }
        if let status {
            do {
                try await TicketFetcher.setStatus(project: project, ref: task.ref, url: task.url, to: status,
                                                  via: via, among: question.statuses)
            } catch let refused as StatusRefused {
                update(questionId) { $0.sending = false; $0.failure = refused.message; $0.detour = refused.via }
                return
            } catch {
                update(questionId) { $0.sending = false; $0.failure = "Could not change the status: \(error.localizedDescription)" }
                return
            }
            remember(status.name, for: question.columnId, in: project.id, at: \.columnStatuses)
            // Done: if the assignee fails next, trying again must not send the status twice
            // (Jira would refuse a step it has already taken).
            update(questionId) { $0.statuses = []; $0.suggestion = nil; $0.current = status.name }
        }
        if let assignee {
            do {
                let ids = assignee.id.isEmpty ? [] : question.addsAssignee ? question.keptAssignees + [assignee.id] : [assignee.id]
                try await TicketFetcher.setAssignees(project: project, ref: task.ref, url: task.url, to: ids)
            } catch {
                update(questionId) { $0.sending = false; $0.failure = "Could not change who it is assigned to: \(error.localizedDescription)" }
                if status != nil { await refresh(task, in: project) }
                return
            }
            remember(assignee.id, for: question.columnId, in: project.id, at: \.columnAssignees)
        }
        statusQuestions.removeAll { $0.id == questionId }
        await refresh(task, in: project)
    }

    /// The card shows what the tracker really holds now.
    private func refresh(_ task: TaskItem, in project: Project) async {
        if let detail = try? await TicketFetcher.fetch(project: project, ref: task.ref, url: task.url) {
            received(detail, for: task.id)
        }
    }

    private func remember(_ value: String, for column: String, in space: UUID,
                          at path: WritableKeyPath<Project, [String: String]?>) {
        guard let i = projects.firstIndex(where: { $0.id == space }), projects[i][keyPath: path]?[column] != value else { return }
        projects[i][keyPath: path] = (projects[i][keyPath: path] ?? [:]).merging([column: value]) { $1 }
        save()
    }

    func dismissStatusQuestion(_ id: UUID) {
        statusQuestions.removeAll { $0.id == id }
    }

    /// A question nobody answered goes away by itself, unless it is showing why a change failed.
    func expireStatusQuestions() {
        guard !statusQuestions.isEmpty else { return }
        let old = statusQuestions.filter { !$0.sending && $0.failure == nil && Date().timeIntervalSince($0.made) > 300 }
        if !old.isEmpty { statusQuestions.removeAll { old.contains($0) } }
    }

    private func update(_ id: UUID, _ change: (inout StatusQuestion) -> Void) {
        guard let i = statusQuestions.firstIndex(where: { $0.id == id }) else { return }
        change(&statusQuestions[i])
    }
}

/// The questions waiting at the bottom of the board, newest last.
struct StatusQuestionBanners: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            // More than a few would cover the board; the older ones show as these are answered.
            ForEach(store.statusQuestions.suffix(3)) { question in
                StatusQuestionBanner(question: question)
            }
        }
    }
}

private struct StatusQuestionBanner: View {
    @Environment(AppStore.self) private var store
    let question: StatusQuestion
    /// What the menus show: the suggestion until the user picks, and nil for "keep".
    @State private var status: TrackerChoice?
    @State private var assignee: TrackerChoice?
    @State private var touched = false

    private var task: TaskItem? { store.task(question.taskId) }
    private var tracker: String { store.project(task?.projectId)?.kind.label ?? "the tracker" }
    // Only what the question still offers: the status is taken off once it has been changed.
    private var pickedStatus: TrackerChoice? {
        (touched ? status : question.suggestion).flatMap { question.statuses.contains($0) ? $0 : nil }
    }
    private var pickedAssignee: TrackerChoice? {
        (touched ? assignee : question.assigneeSuggestion).flatMap { question.assignees.contains($0) ? $0 : nil }
    }
    private var what: String {
        question.assignees.isEmpty ? "its status" : question.statuses.isEmpty ? "who it is assigned to" : "its ticket"
    }

    private func pick(status new: TrackerChoice?? = nil, assignee who: TrackerChoice?? = nil) {
        if !touched { status = question.suggestion; assignee = question.assigneeSuggestion; touched = true }
        if let new { status = new }
        if let who { assignee = who }
    }

    var body: some View {
        if let task {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.accent)
                    Text("\(task.displayRef.isEmpty ? task.title : task.displayRef) moved to \(store.column(question.columnId)?.displayName ?? "another column"). Change \(what) in \(tracker) too?")
                        .font(.callout.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 8)
                    Button { store.dismissStatusQuestion(question.id) } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Leave the ticket as it is")
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    if !question.statuses.isEmpty {
                        GridRow {
                            Text("Status").font(.callout).foregroundStyle(.secondary)
                            Picker("Status", selection: Binding(get: { pickedStatus }, set: { pick(status: .some($0)) })) {
                                Text("Keep \(question.current ?? "as it is")").tag(TrackerChoice?.none)
                                Divider()
                                ForEach(question.statuses) { Text($0.name).tag(TrackerChoice?.some($0)) }
                            }
                            .labelsHidden().fixedSize().tint(nil)
                        }
                    }
                    if !question.assignees.isEmpty {
                        GridRow {
                            Text(question.addsAssignee ? "Also assign" : "Assign to").font(.callout).foregroundStyle(.secondary)
                            Picker("Assignee", selection: Binding(get: { pickedAssignee }, set: { pick(assignee: .some($0)) })) {
                                Text("Keep \(question.currentAssignee ?? "unassigned")").tag(TrackerChoice?.none)
                                Divider()
                                ForEach(question.assignees) { Text($0.name).tag(TrackerChoice?.some($0)) }
                            }
                            .labelsHidden().fixedSize().tint(nil)
                        }
                    }
                }
                .controlSize(.small)
                .disabled(question.sending)
                HStack(spacing: 8) {
                    Button("Change Ticket") {
                        let status = pickedStatus, assignee = pickedAssignee
                        Task { await store.answerStatus(question.id, status: status, assignee: assignee) }
                    }
                    .disabled(question.sending || (pickedStatus == nil && pickedAssignee == nil))
                    if question.sending { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
                if let failure = question.failure {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        if let detour = question.detour, let pickedStatus {
                            Button("Go through \(detour.name)") {
                                let assignee = pickedAssignee
                                Task { await store.answerStatus(question.id, status: pickedStatus, assignee: assignee, via: detour) }
                            }
                            .controlSize(.small).disabled(question.sending)
                        }
                    }
                }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
    }
}
