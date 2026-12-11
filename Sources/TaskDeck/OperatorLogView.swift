import SwiftUI

/// The operator log, newest first: what was changed through `board.sock` and what the operator
/// wrote. A line about a task opens it on the board.
struct OperatorLogView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var clearing = false

    var body: some View {
        VStack(spacing: 0) {
            if store.operatorLog.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "list.bullet.rectangle",
                                       description: Text(BoardAccess.enabled
                                                         ? "Moves made with “TaskDeck board” and lines the operator writes show here."
                                                         : "Turn on “Let an operator session use the board” in Settings, Agents."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.operatorLog.reversed()) { entry in
                    row(entry)
                }
            }
            Divider()
            HStack {
                Text("\(store.operatorLog.count) lines, this Mac only")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear…") { clearing = true }
                    .disabled(store.operatorLog.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 480, minHeight: 300)
        .confirmationDialog("Clear the operator log?", isPresented: $clearing) {
            Button("Clear", role: .destructive) { store.clearOperatorLog() }
        } message: {
            Text("Every line is deleted from this Mac. This cannot be undone.")
        }
    }

    private func row(_ entry: OperatorLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: entry.source == .board ? "arrow.left.arrow.right" : "text.bubble")
                .foregroundStyle(entry.source == .board ? Theme.accent : .secondary)
                .help(entry.source == .board ? "A change, written by TaskDeck" : "Written by the operator")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(entry.at.formatted(date: .abbreviated, time: .shortened))
                    if let id = entry.task, let task = store.task(id) {
                        // The line already names the task in full; the link only needs to say which one.
                        Button(task.displayRef.isEmpty ? task.title : task.displayRef) {
                            store.openTask = id
                            openWindow(id: "main")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        .buttonStyle(.link)
                        .lineLimit(1)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
