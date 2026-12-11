import Foundation

/// Listens on `board.sock`, a Unix socket in TaskDeck's folder, for `TaskDeck board` commands.
/// Only processes of this user on this Mac reach it: the file is 0600 and each connection's
/// user is checked. One line of JSON in, one line out, then the connection closes.
final class BoardServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (BoardRequest) async -> BoardReply

    static let timeout = 5
    static let maxRequest = 64 * 1024

    private let path: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "local.taskdeck.board")
    private var socket: Int32 = -1
    private var source: DispatchSourceRead?

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    func start() throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw ToolFailure.failed("The board's socket path is too long: \(path).") }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        // A file left by a run that was killed (`build.sh --install` uses pkill).
        unlink(path)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ToolFailure.failed("No socket: \(String(cString: strerror(errno))).") }
        // The file is created by bind with the umask's mode: closed to others from the start,
        // not opened and then narrowed with chmod.
        let oldMask = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0, listen(fd, 8) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw ToolFailure.failed("Cannot listen on \(path): \(reason).")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        socket = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptWaiting() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
        socket = -1
        unlink(path)
    }

    private func acceptWaiting() {
        while true {
            let client = accept(socket, nil, nil)
            guard client >= 0 else { return }
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                close(client)
                continue
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.serve(client) }
        }
    }

    /// Reads one line with a deadline, answers it, closes. Runs on its own thread: the socket blocks.
    private func serve(_ client: Int32) {
        defer { close(client) }
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        // Only the request has a deadline here: the answer to `wait` may take many minutes.
        var timeout = timeval(tv_sec: Self.timeout, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        guard let line = BoardWire.readLine(client, limit: Self.maxRequest) else {
            BoardWire.write(BoardReply.failure("The request did not arrive."), to: client)
            return
        }
        guard let request = try? BoardCoding.decoder.decode(BoardRequest.self, from: line) else {
            BoardWire.write(BoardReply.failure("That request could not be read."), to: client)
            return
        }
        let finished = DispatchSemaphore(value: 0)
        var reply = BoardReply.failure("No answer.")
        Task {
            reply = await self.handler(request)
            finished.signal()
        }
        finished.wait()
        BoardWire.write(reply, to: client)
    }
}

/// Reading and writing one line of JSON on a blocking socket; both ends use it.
enum BoardWire {
    static func readLine(_ fd: Int32, limit: Int) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while buffer.count <= limit {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(chunk, count: count)
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) { return buffer[..<end] }
        }
        return buffer.isEmpty || buffer.count > limit ? nil : buffer
    }

    @discardableResult
    static func write<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        guard var data = try? BoardCoding.encoder.encode(value) else { return false }
        data.append(UInt8(ascii: "\n"))
        return data.withUnsafeBytes { raw -> Bool in
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
    }
}

extension AppStore {
    /// Opens or closes `board.sock` to match the setting. Called at launch and when it changes.
    func applyBoardAccess() {
        if BoardAccess.enabled {
            guard boardServer == nil else { return }
            let server = BoardServer(path: BoardCoding.socketURL.path) { [weak self] request in
                await self?.answer(board: request) ?? .failure("TaskDeck is closing.")
            }
            do {
                try server.start()
                boardServer = server
                boardProblem = nil
            } catch {
                boardProblem = error.localizedDescription
            }
        } else {
            boardServer?.stop()
            boardServer = nil
            boardProblem = nil
        }
    }
}
