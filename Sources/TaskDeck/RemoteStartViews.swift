import SwiftUI

/// "Run on" in the start sheets: this Mac, or another one that takes session requests. Hidden
/// while there is no other.
struct RunOnPicker: View {
    @Environment(AppStore.self) private var store
    @Binding var host: String

    var body: some View {
        if !store.startTargets.isEmpty {
            Picker("Run on", selection: $host) {
                Text("This Mac").tag(Machine.id)
                ForEach(store.startTargets, id: \.id) { Text($0.name).tag($0.id) }
            }
            .help("Another Mac starts the session with its own settings for the space. It shows on this board, and opens here over SSH.")
            if host != Machine.id {
                let name = store.hostName(host)
                Text("\(name) starts it with its own Claude home and GitHub account for the space, and clones a repository it lacks beside its others.")
                    .font(.caption).foregroundStyle(.secondary)
                if !store.isLive(host) {
                    Text("\(name) has not synced in the last 10 minutes. The session starts once it is back.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

/// A task's request for another Mac to start a session: waiting, or why it was not started, with
/// a way to try again, give it to another Mac or drop it.
struct StartRequestBadge: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem

    var body: some View {
        if let request = task.startRequest {
            let name = store.hostName(request.host)
            Menu {
                if let error = request.error {
                    Text(error)
                    Button("Try Again") { store.retryStartRequest(for: task.id) }
                }
                let others = ([(id: Machine.id, name: "This Mac")] + store.startTargets).filter { $0.id != request.host }
                if !others.isEmpty {
                    Menu("Run on") {
                        ForEach(others, id: \.id) { host in
                            Button(host.name) { store.moveStartRequest(to: host.id, for: task.id) }
                        }
                    }
                }
                Button("Cancel Session Request") { store.cancelStartRequest(for: task.id) }
            } label: {
                if request.error != nil {
                    chip("Not started on \(name)", icon: "exclamationmark.triangle", color: .red)
                } else {
                    chip("Starting on \(name)", icon: "hourglass", color: .secondary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            // Its own width when it fits, the line's when the Mac's name makes it longer.
            .fixedSize(horizontal: false, vertical: true)
            .help(request.error.map { "\(name) could not start the session: \($0)" }
                  ?? (store.isLive(request.host)
                      ? "Waiting for \(name) to start the session \(request.name)."
                      : "\(name) has not synced in the last 10 minutes. The session \(request.name) starts once it is back."))
        }
    }

    /// As the queue's chips look, so the two read as one kind of thing.
    private func chip(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.caption.weight(.medium))
        }
        // No fixedSize: a Mac's name can make the chip wider than the card, and the flow layout
        // then gives it the line's width to cut the text short in.
        .lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: Capsule())
        .contentShape(Capsule())
    }
}
