import Foundation

/// Gets a stopped operator going again: an operator that neither works nor waits for news hears of
/// nothing, and nobody notices until a task sits in a column for a day.
enum OperatorRevival {
    /// Per Mac (`UserDefaults`), on unless turned off.
    static let key = "operatorRevive"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// How long it must be stopped first: between two waits it is idle for a moment by itself.
    static let grace: TimeInterval = 90
    /// Messages to one session before it is replaced: one that stops again right after each
    /// would be asked forever, and every ask is a turn on the user's account.
    static let nudgeLimit = 2
    static let nudgeWindow: TimeInterval = 3600
    /// New sessions before the user is told instead: something is wrong that a start cannot fix.
    static let restartLimit = 3
    static let restartWindow: TimeInterval = 3 * 3600

    /// Fixed text, like every message the app sends a session by itself.
    static let message = "TaskDeck noticed that you stopped. Carry on as the operator: read CLAUDE.md in this folder again if you need to, look at the board with `bin/taskdeck list`, then wait for news with `bin/taskdeck wait` and keep waiting."

    enum Step: Equatable { case leave, nudge, restart, giveUp }

    /// What to do about the operator's session as just read. `status` is nil while its runner
    /// does not answer, `stoppedFor` how long it has been seen neither working nor waiting.
    static func step(status: SessionStatus?, waits: Int, stoppedFor: TimeInterval?, takesMessage: Bool,
                     startsAlone: Bool, nudges: [Date], restarts: [Date], now: Date = Date()) -> Step {
        guard let status, waits == 0, !status.isBusy, let stoppedFor, stoppedFor >= grace else { return .leave }
        // A permission or a list of choices: only the user answers those, and a new session
        // would only hide the question.
        if status.kind == .yourTurn, AppStore.waitsOnChoice(status) { return .leave }
        let nudged = nudges.filter { now.timeIntervalSince($0) < nudgeWindow }.count
        if status.kind != .gone, takesMessage, status.takesReply, nudged < nudgeLimit { return .nudge }
        // A runner that needs the user to begin a session would only open a window nobody sends.
        guard startsAlone else { return .leave }
        let restarted = restarts.filter { now.timeIntervalSince($0) < restartWindow }.count
        return restarted < restartLimit ? .restart : .giveUp
    }
}

extension AppStore {
    /// Looks at the operator after each round of the session loop, and acts once it has been
    /// stopped for a while. Never after the user's own Stop, which holds until the next Start.
    func reviveOperator() async {
        guard OperatorRevival.enabled, BoardAccess.enabled, !operatorStarting, !operatorReviving,
              let session = operatorState.session, operatorState.stoppedByUser != true else {
            operatorStoppedSince = nil
            return
        }
        guard operatorWaits == 0, operatorStatus?.isBusy != true else {
            operatorStoppedSince = nil
            operatorGaveUp = false
            return
        }
        // Not answering is not stopped: the runner may be closed, and says nothing either way.
        guard operatorStatus != nil else { return }
        let since = operatorStoppedSince ?? Date()
        operatorStoppedSince = since
        guard Date().timeIntervalSince(since) >= OperatorRevival.grace, let runner = Runners.of(session) else { return }

        operatorReviving = true
        defer { operatorReviving = false }
        // What is known may be half a minute old, and it may have gone back to work since.
        await refreshSessionStatuses(force: true)
        guard let session = operatorState.session, operatorState.stoppedByUser != true else { return }
        let step = OperatorRevival.step(
            status: operatorStatus, waits: operatorWaits, stoppedFor: Date().timeIntervalSince(since),
            takesMessage: runner.capabilities.contains(.message),
            startsAlone: operatorRunner.capabilities.contains(.startsAlone),
            nudges: operatorNudges, restarts: operatorRestarts)
        switch step {
        case .leave:
            break
        case .nudge:
            operatorNudges.append(Date())
            operatorStoppedSince = nil
            do {
                // Claude Code resumes a background session under a new id.
                if let moved = try await runner.send(OperatorRevival.message, to: session) {
                    setOperatorState { $0.session?.worktreeId = moved }
                }
                logOperator(.board, "The operator had stopped: asked it to carry on.")
                await refreshSessionStatuses(force: true)
            } catch {
                logOperator(.board, "The operator had stopped and took no message (\(error.localizedDescription)): starting a new one.")
                await restartOperator()
            }
        case .restart:
            logOperator(.board, "The operator had stopped: starting a new session.")
            await restartOperator()
        case .giveUp:
            guard !operatorGaveUp else { return }
            operatorGaveUp = true
            operatorProblem = "The operator keeps stopping: it was started again \(OperatorRevival.restartLimit) times and stopped each time. Open it to see why, or Forget it and Start a new one."
            logOperator(.board, "The operator keeps stopping. Not starting it again for now.")
            Notifier.send(kind: .sessions, title: "The operator keeps stopping",
                          body: "It was started again \(OperatorRevival.restartLimit) times and stopped each time. It is left as it is for now.",
                          opens: [.operator])
        }
    }

    /// Forgets the stopped session and starts a new one. Its conversation stays in the runner.
    private func restartOperator() async {
        operatorRestarts.append(Date())
        operatorNudges = []
        operatorStoppedSince = nil
        let old = operatorState.session
        setOperatorState { $0.session = nil }
        await startOperator()
        // A start that failed keeps the old one listed, so the panel still opens it; the next
        // rounds try again, up to the limit.
        if operatorState.session == nil, let old { setOperatorState { $0.session = old } }
    }
}
