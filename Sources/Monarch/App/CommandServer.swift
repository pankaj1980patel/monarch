import Darwin
import Foundation
import MonarchCore
import MonarchKit

/// Listens on a Unix socket in the app's support folder (folder 700, socket 600, and the peer's
/// uid must be ours) for the `monarch` command. Event driven: a dispatch source wakes on a
/// new connection, each connection is read on its own queue, and the command runs on main.
/// `start`, its retries and `stop` all run on the main thread, so they never race.
final class CommandServer: @unchecked Sendable {
    /// Runs on the main actor; returns the reply (`CommandProtocol.ok` / `fail`).
    var handler: (@MainActor @Sendable (MonarchCommand) -> String)?

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "monarch.command.accept", qos: .userInitiated)
    private let connections = DispatchQueue(label: "monarch.command.conn", qos: .userInitiated, attributes: .concurrent)

    /// What we bound: stop() removes the socket file only if it is still this one.
    private var bound: (dev: dev_t, ino: ino_t)?
    /// Set by stop(): a retry still waiting (a handover in progress) doesn't bind after quit.
    private var stopped = false

    /// Binds the socket. A leftover file from a crash is removed. A file a live process still
    /// answers on belongs to a copy that is shutting down (a handover waits for it to quit) or
    /// to another build: wait briefly for it to go, then leave it alone rather than steal it.
    func start(attempt: Int = 0) {
        dispatchPrecondition(condition: .onQueue(.main))
        if attempt == 0 { stopped = false }
        guard !stopped, fd < 0 else { return }
        let dir = CommandSocket.directory.path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        let path = CommandSocket.path
        guard let addr = CommandSocket.address(path) else { Log.error(.app, "command socket: path too long"); return }
        if Self.isLive(path) {
            guard attempt < 6 else { Log.error(.app, "command socket: another Monarch answers on it, not taking it"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.start(attempt: attempt + 1) }
            return
        }
        unlink(path)                                     // stale: nobody answers
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return }
        let old = umask(0o177)                           // created 600
        let ok = CommandSocket.withSockaddr(addr) { bind(s, $0, $1) } == 0
        umask(old)
        guard ok, listen(s, 8) == 0 else {
            Log.error(.app, "command socket: couldn't listen (\(String(cString: strerror(errno))))")
            close(s); return
        }
        chmod(path, 0o600)
        var st = stat()
        if stat(path, &st) == 0 { bound = (st.st_dev, st.st_ino) }
        fd = s
        // Non-blocking: a connection that went away between the event and accept() returns at
        // once instead of blocking the queue. The socket is closed only once the source is
        // cancelled, so a late event never accepts on a closed (or reused) descriptor.
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        src.setEventHandler { [weak self] in self?.accept(on: s) }
        src.setCancelHandler { close(s) }
        src.resume()
        source = src
        Log.info(.app, "command socket ready")
    }

    func stop() {
        stopped = true
        source?.cancel()                                   // closes the socket (its cancel handler)
        source = nil
        guard fd >= 0 else { return }
        fd = -1
        // A newer copy may have bound the same path by now: only remove our own file.
        var st = stat()
        if let b = bound, stat(CommandSocket.path, &st) == 0, st.st_dev == b.dev, st.st_ino == b.ino { unlink(CommandSocket.path) }
        bound = nil
    }

    /// True if something accepts connections on the socket file.
    private static func isLive(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path), let addr = CommandSocket.address(path) else { return false }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        return CommandSocket.withSockaddr(addr) { connect(s, $0, $1) } == 0
    }

    private func accept(on listener: Int32) {
        let client = Darwin.accept(listener, nil, nil)
        guard client >= 0 else { return }
        // Accepted sockets inherit O_NONBLOCK: the read below relies on its timeout instead.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); return }   // only this user
        var noSigPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        connections.async { [weak self] in
            let line = CommandSocket.readAll(client, stopAtNewline: true, limit: CommandProtocol.maxLine * 4)
            switch CommandProtocol.parse(String(line.prefix { $0 != "\n" })) {
            case let .failure(e):
                CommandSocket.writeAll(client, CommandProtocol.fail(e.message)); close(client)
            case let .success(cmd):
                DispatchQueue.main.async {
                    let reply = MainActor.assumeIsolated { self?.handler?(cmd) } ?? CommandProtocol.fail("Monarch is shutting down")
                    CommandSocket.writeAll(client, reply)
                    close(client)
                }
            }
        }
    }
}
