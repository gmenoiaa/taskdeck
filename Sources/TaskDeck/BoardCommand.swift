import Foundation

/// `TaskDeck board <verb> …`: reads and changes the board of the TaskDeck that is open on this
/// Mac, through `board.sock`. It never reads or writes `data.json` itself: the open app does not
/// watch that file and would save over the change. Prints the answer as JSON.
enum BoardCommand {
    static let usage = """
    Usage: TaskDeck board <command>
      spaces                              Spaces shared with the operator
      columns                             The board's columns and what each means
      list [--space <s>] [--column <c>]   Tasks, in board order
      show <task>                         One task, with its sessions and pull requests
      move <task> <column>                Move a card (asks nothing, sends nothing to the tracker)
      log <text> [--task <task>]          Write a line in the operator log
      wait [--since <cursor>] [--timeout <seconds>]
                                          Wait for news on the board (540 s at most by default)
      suggest <task> <reason>             Suggest starting a task; shown on its card
      unsuggest <task>                    Take a suggestion back
      ticket <task>                       The ticket's text, comments and related tickets
      readiness <task> ready|blocked|unclear <reason> [--blocked-by <ticket>]
                                          Say whether a task can start; shown on its card
      readiness <task> clear              Take a verdict back
      scout <task> [--repo <name>] <question>
                                          Start a read-only session to look into a task
      queue <task> [--repo <name>]        Queue a task judged ready for the agents
      ask <task> checks|conflict|feedback|approved [--pr <n>]
                                          Send the pull request's session its fixed message
      ask <task> comment                  Ask the task's session to read the new comment on its ticket
      reply <task> [--session <name>] <answer>
                                          Answer a session that finished its turn and waits for text
      pr <task> [--pr <n>]                Read a pull request: checks, reviews, comments
      mergeable <task> <reason> [--pr <n>] [--option <answer>]...
                                          Say a pull request is ready for the user to merge
      escalate [--task <task>] <reason> [--option <answer>]...
                                          Tell the user they are needed, with up to three answers to pick
      verify <task> [--pr <n>]            Start a session that checks the task's deployed merges in production
      verified <task> passed|failed|unclear <reason> [--pr <n>] [--option <answer>]...
                                          Record the production check's verdict
    A task is its ticket reference (#123, ABC-12, repo#4), its address or the start of its id.
    A column or space is its name or id.
    """

    /// 0 done, 1 refused, 2 bad usage, 3 TaskDeck not open or not sharing its board.
    static func runIfAsked(_ arguments: [String]) -> Int32? {
        guard arguments.count > 1, arguments[1] == "board" else { return nil }
        let request: BoardRequest
        switch parse(Array(arguments.dropFirst(2))) {
        case .failure(let problem):
            if !problem.message.isEmpty { FileHandle.standardError.write(Data((problem.message + "\n").utf8)) }
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return problem.message.isEmpty ? 0 : 2
        case .success(let parsed):
            request = parsed
        }
        let reply: BoardReply
        switch send(request, to: BoardCoding.socketURL.path) {
        case .failure(let problem):
            FileHandle.standardError.write(Data((problem.message + "\n").utf8))
            return 3
        case .success(let answer):
            reply = answer
        }
        let printer = JSONEncoder()
        printer.dateEncodingStrategy = .iso8601
        printer.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? printer.encode(reply), let text = String(data: data, encoding: .utf8) { print(text) }
        if let error = reply.error { FileHandle.standardError.write(Data((error + "\n").utf8)) }
        return reply.ok ? 0 : 1
    }

    struct Problem: Error, Equatable {
        /// Empty for a request for help, which is not an error.
        var message: String
        init(_ message: String) { self.message = message }
    }

    static func parse(_ words: [String]) -> Result<BoardRequest, Problem> {
        guard let first = words.first else { return .failure(Problem("Name a command.")) }
        if ["-h", "--help", "help"].contains(first) { return .failure(Problem("")) }
        guard let verb = BoardRequest.Verb(rawValue: first) else { return .failure(Problem("Unknown command “\(first)”.")) }

        var options: [String: String] = [:]
        var rest: [String] = []
        var choices: [String] = []
        var words = words.dropFirst()
        while let word = words.popFirst() {
            if word == "--option" {
                guard let value = words.popFirst(), !value.isEmpty else { return .failure(Problem("--option needs a value.")) }
                choices.append(value)
            } else if word.hasPrefix("--") {
                let name = String(word.dropFirst(2))
                guard ["space", "column", "task", "since", "timeout", "blocked-by", "repo", "pr", "session"].contains(name) else { return .failure(Problem("Unknown option \(word).")) }
                guard let value = words.popFirst(), !value.isEmpty else { return .failure(Problem("\(word) needs a value.")) }
                options[name] = value
            } else {
                rest.append(word)
            }
        }

        var request = BoardRequest(verb: verb)
        if verb != .wait, options["since"] != nil || options["timeout"] != nil {
            return .failure(Problem("--since and --timeout are for “wait”."))
        }
        if verb != .readiness, options["blocked-by"] != nil { return .failure(Problem("--blocked-by is for “readiness”.")) }
        if verb != .scout, verb != .queue, options["repo"] != nil { return .failure(Problem("--repo is for “scout” and “queue”.")) }
        if ![.ask, .pr, .mergeable, .verify, .verified].contains(verb), options["pr"] != nil {
            return .failure(Problem("--pr is for “ask”, “pr”, “mergeable”, “verify” and “verified”."))
        }
        if !choices.isEmpty {
            guard [.escalate, .mergeable, .verified].contains(verb) else {
                return .failure(Problem("--option is for “escalate”, “mergeable” and “verified”."))
            }
            switch OperatorChoices.clean(choices) {
            case .failure(let problem): return .failure(Problem(problem.message))
            case .success(let clean): request.choices = clean
            }
        }
        if let text = options["pr"] {
            guard let number = Int(text.hasPrefix("#") ? String(text.dropFirst()) : text), number > 0 else {
                return .failure(Problem("--pr is a pull request number."))
            }
            request.pr = number
        }
        switch verb {
        case .spaces, .columns:
            guard rest.isEmpty, options.isEmpty else { return .failure(Problem("“\(verb.rawValue)” takes nothing more.")) }
        case .list:
            guard rest.isEmpty, options["task"] == nil else { return .failure(Problem("“list” takes only --space and --column.")) }
            request.space = options["space"]
            request.column = options["column"]
        case .show:
            guard rest.count == 1, options.isEmpty else { return .failure(Problem("“show” takes one task.")) }
            request.task = rest[0]
        case .move:
            guard rest.count == 2, options.isEmpty else { return .failure(Problem("“move” takes a task and a column.")) }
            request.task = rest[0]
            request.column = rest[1]
        case .log:
            guard !rest.isEmpty, options["space"] == nil, options["column"] == nil else {
                return .failure(Problem("“log” takes the text, and --task if it is about one."))
            }
            request.text = rest.joined(separator: " ")
            request.task = options["task"]
        case .wait:
            guard rest.isEmpty, options["space"] == nil, options["column"] == nil, options["task"] == nil else {
                return .failure(Problem("“wait” takes only --since and --timeout."))
            }
            request.since = options["since"]
            if let text = options["timeout"] {
                guard let seconds = Int(text), seconds > 0, seconds <= BoardRequest.waitLimit else {
                    return .failure(Problem("--timeout is a number of seconds, 1 to \(BoardRequest.waitLimit)."))
                }
                request.timeout = seconds
            }
        case .suggest:
            guard rest.count >= 2, options.isEmpty else { return .failure(Problem("“suggest” takes a task and the reason.")) }
            request.task = rest[0]
            request.text = rest.dropFirst().joined(separator: " ")
        case .unsuggest:
            guard rest.count == 1, options.isEmpty else { return .failure(Problem("“unsuggest” takes one task.")) }
            request.task = rest[0]
        case .ticket:
            guard rest.count == 1, options.isEmpty else { return .failure(Problem("“ticket” takes one task.")) }
            request.task = rest[0]
        case .readiness:
            guard rest.count >= 2, options.keys.allSatisfy({ $0 == "blocked-by" }) else {
                return .failure(Problem("“readiness” takes a task, ready, blocked, unclear or clear, and the reason."))
            }
            let word = rest[1].lowercased()
            request.task = rest[0]
            if word == "clear" {
                guard rest.count == 2, options.isEmpty else { return .failure(Problem("“readiness <task> clear” takes nothing more.")) }
                request.verdict = "clear"
            } else {
                guard OperatorReadiness.Verdict(rawValue: word) != nil else {
                    return .failure(Problem("The verdict is ready, blocked or unclear, not “\(rest[1])”."))
                }
                guard rest.count >= 3 else { return .failure(Problem("Say why, after the verdict.")) }
                request.verdict = word
                request.text = rest.dropFirst(2).joined(separator: " ")
                request.blockedBy = options["blocked-by"]
            }
        case .scout:
            guard rest.count >= 2, options.keys.allSatisfy({ $0 == "repo" }) else {
                return .failure(Problem("“scout” takes a task and the question, and --repo if the space has several."))
            }
            request.task = rest[0]
            request.text = rest.dropFirst().joined(separator: " ")
            request.repo = options["repo"]
        case .queue:
            guard rest.count == 1, options.keys.allSatisfy({ $0 == "repo" }) else {
                return .failure(Problem("“queue” takes one task, and --repo to choose the repository."))
            }
            request.task = rest[0]
            request.repo = options["repo"]
        case .ask:
            guard rest.count == 2, options.keys.allSatisfy({ $0 == "pr" }) else {
                return .failure(Problem("“ask” takes a task and checks, conflict, feedback, approved or comment, and --pr if it has several."))
            }
            let kind = rest[1].lowercased()
            guard ([PullRequestAsk.checks, .conflict, .feedback, .approved].map(\.rawValue) + [TicketCommentAsk.name]).contains(kind) else {
                return .failure(Problem("Ask checks, conflict, feedback, approved or comment, not “\(rest[1])”."))
            }
            guard kind != TicketCommentAsk.name || options.isEmpty else {
                return .failure(Problem("“ask <task> comment” is about the ticket, so it takes no --pr."))
            }
            request.task = rest[0]
            request.kind = kind
        case .reply:
            guard rest.count >= 2, options.keys.allSatisfy({ $0 == "session" }) else {
                return .failure(Problem("“reply” takes a task and the answer, and --session if more than one of its sessions waits."))
            }
            request.task = rest[0]
            request.text = rest.dropFirst().joined(separator: " ")
            request.session = options["session"]
        case .pr:
            guard rest.count == 1, options.keys.allSatisfy({ $0 == "pr" }) else {
                return .failure(Problem("“pr” takes one task, and --pr if it has several."))
            }
            request.task = rest[0]
        case .mergeable:
            guard rest.count >= 2, options.keys.allSatisfy({ $0 == "pr" }) else {
                return .failure(Problem("“mergeable” takes a task and the reason, and --pr if it has several."))
            }
            request.task = rest[0]
            request.text = rest.dropFirst().joined(separator: " ")
        case .verify:
            guard rest.count == 1, options.keys.allSatisfy({ $0 == "pr" }) else {
                return .failure(Problem("“verify” takes one task, and --pr if it has several merges."))
            }
            request.task = rest[0]
        case .verified:
            guard rest.count >= 3, options.keys.allSatisfy({ $0 == "pr" }) else {
                return .failure(Problem("“verified” takes a task, passed, failed or unclear, and the reason."))
            }
            let verdict = rest[1].lowercased()
            guard VerifyVerdict(rawValue: verdict) != nil else {
                return .failure(Problem("The verdict is passed, failed or unclear, not “\(rest[1])”."))
            }
            request.task = rest[0]
            request.verdict = verdict
            request.text = rest.dropFirst(2).joined(separator: " ")
        case .escalate:
            guard !rest.isEmpty, options.keys.allSatisfy({ $0 == "task" }) else {
                return .failure(Problem("“escalate” takes the reason, and --task if it is about one."))
            }
            request.text = rest.joined(separator: " ")
            request.task = options["task"]
        }
        return .success(request)
    }

    static func send(_ request: BoardRequest, to path: String) -> Result<BoardReply, Problem> {
        let closed = Problem("TaskDeck is not open on this Mac, or it does not share its board (Settings, Agents, Operator).")
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return .failure(Problem("The socket path is too long.")) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(closed) }
        defer { close(fd) }
        // `wait` holds the connection until news comes or its own time runs out.
        // `ticket` asks the tracker several times, and `scout` starts a session.
        let seconds: Int
        switch request.verb {
        case .wait: seconds = (request.timeout ?? BoardRequest.waitDefault) + 30
        case .ticket: seconds = 120
        case .scout: seconds = 240
        case .queue, .ask, .pr, .reply: seconds = 120
        case .verify: seconds = 240
        default: seconds = 15
        }
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return .failure(closed) }
        guard BoardWire.write(request, to: fd) else { return .failure(Problem("TaskDeck closed the connection.")) }
        guard let line = BoardWire.readLine(fd, limit: 32 * 1024 * 1024) else {
            return .failure(Problem("TaskDeck did not answer in time."))
        }
        guard let reply = try? BoardCoding.decoder.decode(BoardReply.self, from: line) else {
            return .failure(Problem("TaskDeck's answer could not be read. Is this command from the same TaskDeck as the open app?"))
        }
        return .success(reply)
    }
}
