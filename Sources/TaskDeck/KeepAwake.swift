import SwiftUI
import IOKit.pwr_mgt

/// Keeps this Mac from going to sleep by itself, so sessions, sync and notifications carry on with
/// nobody at it: whenever the app is open, or only while one of the ticked rules holds. The
/// display may still turn off, and closing the lid or choosing Sleep still sleeps: the assertion
/// only stops idle sleep.
///
/// Settings of this Mac only (`UserDefaults`): an always-on Mac stays awake while a laptop on
/// battery should not.
enum KeepAwake {
    enum Mode: String {
        /// Whenever the app is open.
        case always
        /// Only while a ticked rule holds.
        case rules
    }

    enum Key {
        static let enabled = "keepAwake"
        static let mode = "keepAwakeMode"
        static let sessions = "keepAwakeSessions"
        static let queue = "keepAwakeQueue"
    }

    struct Prefs: Equatable {
        var enabled = false
        var mode = Mode.always
        /// Rule: a session on this Mac is working or monitoring.
        var sessions = true
        /// Rule: a task waits in the agents' column to start on this Mac.
        var queue = true

        static var current: Prefs {
            let defaults = UserDefaults.standard
            return Prefs(
                enabled: defaults.bool(forKey: Key.enabled),
                mode: defaults.string(forKey: Key.mode).flatMap(Mode.init) ?? .always,
                sessions: defaults.object(forKey: Key.sessions) as? Bool ?? true,
                queue: defaults.object(forKey: Key.queue) as? Bool ?? true)
        }

        /// Whether staying awake depends on what this Mac's sessions are doing, so their status
        /// has to be read while the app is in the background too.
        var watchesSessions: Bool { enabled && mode == .rules && sessions }
    }

    /// Why the Mac should be awake now, in words that end "Keeping this Mac awake now: …", or nil
    /// when it should not be.
    static func reason(_ prefs: Prefs, busySessions: Int, waitingInQueue: Int) -> String? {
        guard prefs.enabled else { return nil }
        switch prefs.mode {
        case .always:
            return "TaskDeck is open"
        case .rules:
            if prefs.sessions, busySessions > 0 {
                return busySessions == 1 ? "a session is working" : "\(busySessions) sessions are working"
            }
            if prefs.queue, waitingInQueue > 0 {
                return waitingInQueue == 1 ? "a task waits for an agent" : "\(waitingInQueue) tasks wait for an agent"
            }
            return nil
        }
    }

    /// The assertion held now, if any. macOS drops it by itself when the app exits, however it exits.
    @MainActor private static var assertion: IOPMAssertionID?

    /// Takes or releases the assertion. Returns whether the Mac is now kept awake, which is false
    /// after asking for it only when macOS refused.
    @MainActor @discardableResult
    static func hold(_ wanted: Bool) -> Bool {
        if wanted, assertion == nil {
            var id = IOPMAssertionID(0)
            // "PreventUserIdleSystemSleep", not "…DisplaySleep": the screen is free to turn off.
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "TaskDeck keeps this Mac awake" as CFString,
                &id)
            if result == kIOReturnSuccess { assertion = id }
        } else if !wanted, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
        return assertion != nil
    }
}

extension AppStore {
    /// Sessions of this Mac that are working or monitoring, or started so recently that their
    /// runner may not show them as working yet: the Mac must not fall asleep in that gap.
    private var busySessionsHere: Int {
        tasks.flatMap { $0.sessions ?? [] }.filter { session in
            guard !session.isRemote else { return false }
            if Date().timeIntervalSince(session.startedAt) < 120 { return true }
            return status(of: session)?.isBusy == true
        }.count
    }

    /// Takes or releases the assertion to match the settings and what is going on now. Called at
    /// launch, when a setting changes and every few seconds, since the rules follow the sessions
    /// and the queue.
    func applyKeepAwake() {
        let prefs = KeepAwake.Prefs.current
        // Not counted unless a rule asks: the answer is the same and this runs every few seconds.
        let rules = prefs.enabled && prefs.mode == .rules
        let reason = KeepAwake.reason(
            prefs,
            busySessions: rules && prefs.sessions ? busySessionsHere : 0,
            waitingInQueue: rules && prefs.queue ? queueWaiting.count : 0)
        let state: KeepAwakeState = if let reason {
            KeepAwake.hold(true) ? .awake(reason) : .refused
        } else {
            { KeepAwake.hold(false); return .idle }()
        }
        // Setting an observed value redraws its views even when nothing changed.
        if keepAwake != state { keepAwake = state }
    }
}

/// What the keep-awake setting is doing now, for the settings.
enum KeepAwakeState: Equatable {
    case idle
    case awake(String)
    /// macOS did not give the assertion.
    case refused
}

/// The board's status bar: whether this Mac is kept awake now, and why. Nothing with the setting
/// off. A click opens the settings it comes from.
struct KeepAwakeStatusView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage(KeepAwake.Key.enabled) private var on = false

    var body: some View {
        if on {
            Button {
                UserDefaults.standard.set("general", forKey: "settingsTab")
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Label(title, systemImage: icon)
                    .foregroundStyle(store.keepAwake == .refused ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
        }
    }

    private var title: String {
        switch store.keepAwake {
        case .awake(let reason): "Awake: \(reason)"
        case .refused: "Cannot keep awake"
        case .idle: "May sleep"
        }
    }

    private var icon: String {
        switch store.keepAwake {
        case .awake: "cup.and.saucer.fill"
        case .refused: "exclamationmark.triangle.fill"
        case .idle: "moon.zzz"
        }
    }

    private var help: String {
        switch store.keepAwake {
        case .awake(let reason): "Keeping this Mac awake now: \(reason). The screen can still turn off. Click for the settings."
        case .refused: "macOS refused, so this Mac may still go to sleep. Click for the settings."
        case .idle: "Not keeping this Mac awake now: no rule holds. Click for the settings."
        }
    }
}
