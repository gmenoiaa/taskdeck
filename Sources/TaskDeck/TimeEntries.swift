import SwiftUI

/// One tracked stretch of a task: editable start (and end, once stopped), its state and a delete button.
/// An entry that was already sent to the tracker is read-only.
struct TimeEntryRow: View {
    @Binding var entry: TimeEntry
    let now: Date
    let onDelete: () -> Void

    private var logged: Bool { entry.loggedAt != nil }

    var body: some View {
        HStack(spacing: 6) {
            if logged {
                Text(entry.start.formatted(date: .abbreviated, time: .shortened))
                Text("→").foregroundStyle(.secondary)
                Text((entry.end ?? now).formatted(date: .omitted, time: .shortened))
            } else {
                DatePicker("Start", selection: $entry.start, in: ...(entry.end ?? now),
                           displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                    .fixedSize()
                    .help("When this stretch started")
                Text("→").foregroundStyle(.secondary)
                if entry.end == nil {
                    Text("running").foregroundStyle(Theme.accent)
                } else {
                    DatePicker("End", selection: Binding(get: { entry.end ?? now }, set: { entry.end = $0 }),
                               in: entry.start..., displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.stepperField)
                        .fixedSize()
                        .help("When this stretch ended")
                }
            }
            Spacer(minLength: 8)
            if logged {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .help("Already logged to the tracker")
            } else if entry.end != nil {
                Text("to log").font(.caption).foregroundStyle(.orange)
            }
            Text(Fmt.short(entry.duration(now: now))).monospacedDigit()
                .frame(minWidth: 52, alignment: .trailing)
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(logged ? "Remove from this app (the time stays on the tracker)"
                      : entry.end == nil ? "Stop the timer and discard this stretch" : "Remove this entry")
        }
        .font(.callout)
    }
}

/// Adds time that no timer measured: when it started and how long it took. Saved as an ordinary
/// entry in this app only; nothing is sent to the tracker from here.
struct AddTimeRow: View {
    @Environment(AppStore.self) private var store
    let taskId: UUID
    @State private var adding = false
    @State private var start = Date()
    @State private var length = ""
    @FocusState private var focused: Bool

    private var duration: TimeInterval? { TimeEntry.typedDuration(length) }
    private var entry: TimeEntry? {
        duration.flatMap { TimeEntry.typed(start: start, duration: $0, now: Date()) }
    }

    var body: some View {
        if adding {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    DatePicker("Start", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                        .datePickerStyle(.stepperField)
                        .fixedSize()
                        .help("When the work started")
                    Text("for").foregroundStyle(.secondary)
                    TextField("", text: $length, prompt: Text("1.5 or 1:30"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                        .focused($focused)
                        .onSubmit(add)
                        .help("How long it took: hours (1.5), hours and minutes (1:30) or minutes (45m)")
                    Spacer(minLength: 8)
                    Button("Cancel") { adding = false }.tint(nil)
                    Button("Add", action: add).disabled(entry == nil)
                }
                if !length.trimmingCharacters(in: .whitespaces).isEmpty, duration == nil {
                    Text("Type hours (1.5), hours and minutes (1:30) or minutes (45m).")
                        .font(.caption).foregroundStyle(.red)
                } else if duration != nil, entry == nil {
                    Text("That would end after now. Set an earlier start or a shorter time.")
                        .font(.caption).foregroundStyle(.red)
                }
            }
            .font(.callout)
        } else {
            Button {
                // An hour ago, on the minute: the usual case is work just done with no timer on.
                let hourAgo = Date().addingTimeInterval(-3600)
                start = Calendar.current.date(bySetting: .second, value: 0, of: hourAgo) ?? hourAgo
                if start > hourAgo { start = start.addingTimeInterval(-60) }
                length = ""
                adding = true
                focused = true
            } label: {
                Label("Add time…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .help("Add time you worked with no timer running. It is saved in TaskDeck only.")
        }
    }

    private func add() {
        guard let entry else { return }
        store.addEntry(task: taskId, entry)
        adding = false
    }
}

/// The task's time entries, newest first, edited live in the store.
struct TimeEntriesList: View {
    @Environment(AppStore.self) private var store
    let taskId: UUID
    @State private var deleting: TimeEntry?

    var body: some View {
        let entries = (store.task(taskId)?.entries ?? []).sorted { $0.start > $1.start }
        VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                Text("No time tracked yet.").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                TimeEntryRow(entry: Binding(get: { entry }, set: { store.updateEntry(task: taskId, $0) }),
                             now: store.now,
                             onDelete: { deleting = entry })
                    .padding(.vertical, 4)
                Divider()
            }
        }
        .confirmationDialog("Delete this time entry?", isPresented: Binding(get: { deleting != nil },
                                                                          set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { entry in
            Button("Delete", role: .destructive) { store.deleteEntry(task: taskId, entry: entry.id) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("\(entry.start.formatted(date: .abbreviated, time: .shortened)) · \(Fmt.short(entry.duration(now: store.now)))"
                 + (entry.loggedAt != nil ? "\nIt was already logged; the time stays on the tracker." : ""))
        }
    }
}
