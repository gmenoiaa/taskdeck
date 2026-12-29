import SwiftUI

/// Every pull request of a task, newest first, with what GitHub last said about each, and a
/// field to add one by its link.
struct PullRequestsList: View {
    @Environment(AppStore.self) private var store
    let taskId: UUID
    @State private var link = ""
    @State private var refreshing = false
    /// The pull request whose session is being written to.
    @State private var writing: String?

    private var task: TaskItem? { store.task(taskId) }
    private var space: Project? { store.project(task?.projectId) }

    var body: some View {
        let list = task?.pullRequestList ?? []
        VStack(alignment: .leading, spacing: 6) {
            ForEach(list) { pr in row(pr) }
            if list.isEmpty {
                Text("No pull request yet. One opened from this task's agent sessions is added here by itself.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                // Verbatim: as a localised key the address would be drawn as a link.
                TextField("", text: $link, prompt: Text(verbatim: "Paste a pull request's link to add it"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add).disabled(CodeReview.pullRequest(link) == nil)
                    .tint(nil)
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Ask GitHub again now. Open pull requests are read every five minutes anyway.")
                }
            }
            .padding(.top, 4)
            if !link.trimmingCharacters(in: .whitespaces).isEmpty, CodeReview.pullRequest(link) == nil {
                Text("That is not a GitHub pull request's address.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The buttons share the title's line, as in the sessions list, small and without the app's
    /// red: in red three of them read as warnings, and only taking one off the list is a removal.
    private func row(_ pr: TaskPullRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                PullRequestBadge(pr)
                Text(pr.title ?? "\(pr.slug)#\(pr.number)").font(.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 8)
                Group {
                    if let task { AskSessionMenu(pr: pr, task: task) { writing = pr.id } }
                    if let page = pr.url {
                        Button("Open") { Browser.open(page, space: space) }
                            .help("Open the pull request in the browser")
                        CopyLinkButton(link: page)
                    }
                }
                .controlSize(.small)
                .tint(nil)
                Button { store.forgetPullRequest(pr.id, from: taskId) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Take it off this task's list. Nothing changes on GitHub.")
            }
            Text(PullRequestFacts.line(pr, session: session(of: pr))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            PullRequestChips(pr: pr)
            if writing == pr.id, let task {
                SessionMessageField(pr: pr, task: task) { writing = nil }.padding(.top, 4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The name of the session it was found in, when the task still lists it.
    private func session(of pr: TaskPullRequest) -> String? {
        guard let task, let worktree = pr.worktreeId else { return nil }
        return store.sessions(of: task).first { $0.worktreeId == worktree }?.name
    }

    private func add() {
        if store.addPullRequest(link: link, to: taskId) { link = "" }
    }

    private func refresh() {
        refreshing = true
        Task {
            await store.refreshPullRequestStatuses(force: true)
            refreshing = false
        }
    }
}

/// The line under a pull request's title.
enum PullRequestFacts {
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    /// Repository, dates, which session, and how old the answer is.
    static func line(_ pr: TaskPullRequest, session: String? = nil) -> String {
        var parts = [pr.slug]
        if let merged = pr.mergedAt {
            parts.append("merged \(day.string(from: merged))")
        } else if pr.state == "closed", let closed = pr.closedAt {
            parts.append("closed \(day.string(from: closed))")
        } else if let opened = pr.createdAt {
            parts.append("opened \(day.string(from: opened))")
        }
        if let session { parts.append("from \(session)") }
        if let checked = pr.checkedAt {
            // Under a minute the relative style says "in 0 sec".
            if pr.isOpen {
                parts.append(Date().timeIntervalSince(checked) < 60 ? "checked just now"
                             : "checked \(checked.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))")
            }
        } else {
            parts.append("GitHub has not answered yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// What an open pull request's reviews, checks and base branch say, once GitHub answered.
struct PullRequestChips: View {
    let pr: TaskPullRequest

    var body: some View {
        if pr.checkedAt != nil, pr.isOpen {
            HStack(spacing: 6) {
                if let review { chip(review.text, review.color) }
                if let unresolved = pr.unresolvedLabel { chip(unresolved, .orange) }
                if let sonar = pr.sonarLabel { chip(sonar, .orange) }
                if let checks = pr.checks { chip("Checks \(checks)", checks == "failing" ? .red : checks == "passing" ? .green : .secondary) }
                if pr.conflict == true { chip("Merge conflict", .red) }
            }
        }
    }

    private var review: (text: String, color: Color)? {
        let waiting = pr.waiting ?? 0
        if pr.changesRequested == true {
            return pr.hasFeedbackToAnswer ? ("Changes requested", .orange) : ("Changes requested, answered", .secondary)
        }
        if waiting > 0 { return (waiting == 1 ? "1 comment to answer" : "\(waiting) comments to answer", .orange) }
        if pr.approved == true { return ("Approved", .green) }
        return nil
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Puts a pull request's address on the clipboard, and says so for a moment: nothing else on
/// screen changes when something is copied.
struct CopyLinkButton: View {
    let link: URL
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.absoluteString, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "link")
                // Both symbols in the same room, so the buttons beside it do not move.
                .frame(width: 16)
        }
        .tint(nil)
        .help(copied ? "Copied" : "Copy the pull request's link")
        .accessibilityLabel(copied ? "Link copied" : "Copy Link")
    }
}

/// What the pull request's session can be asked to do about it, and the way to write to it in
/// one's own words (`SessionMessageField`, shown by the caller on `onWrite`); nothing when no
/// session can be asked, or the pull request ended.
struct AskSessionMenu: View {
    @Environment(AppStore.self) private var store
    let pr: TaskPullRequest
    let task: TaskItem
    let onWrite: () -> Void

    var body: some View {
        if pr.isOpen, store.sessionToAsk(about: pr, task: task) != nil {
            let asks = PullRequestAsk.fitting(pr)
            Menu("Ask Session") {
                ForEach(asks, id: \.self) { ask in
                    Button(ask.button) { store.ask(ask, pullRequest: pr.id, task: task.id) }
                }
                if !asks.isEmpty { Divider() }
                Button(SessionMessageField.button, action: onWrite)
            }
            .fixedSize()
            .tint(nil)
            .help("Sends the pull request's session a message about it, as if typed there.")
        }
    }
}

/// A field for a message of one's own to a pull request's session. What is typed stays the
/// session's draft until it is sent or cancelled.
struct SessionMessageField: View {
    static let button = "Write to Session…"

    @Environment(AppStore.self) private var store
    @Environment(\.wideRows) private var wide
    let pr: TaskPullRequest
    let task: TaskItem
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        if let session = store.sessionToAsk(about: pr, task: task) {
            let draft = store.sessionDrafts[session.id] ?? ""
            let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let send = {
                guard !empty else { return }
                store.write(draft, to: session, task: task)
                close()
            }
            VStack(alignment: .trailing, spacing: 6) {
                TextField("Your message to \(session.name)", text: Binding(
                    get: { store.sessionDrafts[session.id] ?? "" },
                    set: { store.sessionDrafts[session.id] = $0 }), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...6)
                    .focused($focused)
                    .onSubmit(send)
                HStack(spacing: 6) {
                    Button("Cancel") {
                        store.sessionDrafts[session.id] = nil
                        close()
                    }
                    .tint(nil)
                    Button("Send", action: send).disabled(empty)
                }
                .controlSize(.small)
            }
            .frame(width: wide ? 360 : nil)
            .onAppear { focused = true }
        } else {
            Text("Its session can no longer be sent a message from here.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
