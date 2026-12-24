import CoreGraphics
import Darwin
import Foundation
import MonarchKit

/// One OCR process per user, shared by Monarch and Monarch Shot: `Monarch OCR.app`, inside each
/// app's Contents/Helpers.
///
/// macOS compiles Vision's accurate text model for each app that uses it (half a minute on a
/// busy Mac, again after every macOS update) and keeps the result in that app's cache folder.
/// Reading in one helper app with its own bundle id means the model is compiled and kept once,
/// in ~/Library/Caches/dev.monarch.OCR, whichever app asks. The worker stays running between
/// reads, so a read is a socket round trip instead of a process start and a model load. It stays
/// while Monarch or Monarch Shot is open (it holds 30-40 MB), so the loaded model is never
/// dropped between reads, and exits a couple of minutes after the last of them quits; each app
/// starts it again at launch.
///
/// Reads are one at a time: two compiles of the model at once are what made one of them fail.
/// After a failed read the worker answers and exits, because the failure stays in the process
/// (every later read in it fails at once) and a fresh process reads fine.
///
/// The socket is `~/Library/Application Support/Monarch OCR/ocr.sock` (folder 700, socket 600)
/// and the worker answers only processes of the same user. A request is a 12-byte header (magic,
/// protocol version, length of the model name), the model name, then the picture exactly as a
/// one-shot child reads it on stdin (see `TextRecognitionChild`). The answer is a 4-byte length
/// and a JSON `TextRecognitionChild.Reply`.
public enum OCRWorker {
    public static let bundleID = "dev.monarch.OCR"
    public static let protocolVersion: UInt32 = 1
    public static let requestMagic: UInt32 = 0x4D4F_4351      // "MOCQ"
    /// The worker exits after this many checks a minute apart find neither app running (more
    /// than one, so Monarch restarting itself doesn't cost the loaded model).
    static let checksWithoutApps = 2
    /// The executables the worker stays for: Monarch and Monarch Shot, wherever installed.
    static let clientExecutables = [".app/Contents/MacOS/Monarch", ".app/Contents/MacOS/MonarchShot"]
    /// The longest reply the client accepts: a screen of text is a few hundred kilobytes.
    static let maxReply = 64 << 20

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Monarch OCR", isDirectory: true)
    }
    static var socketPath: String { folder.appendingPathComponent("ocr.sock").path }

    // MARK: Wire format (public for the checks)

    public static func requestHeader(_ model: TextRecognitionChild.Model) -> Data {
        let name = Data(model.rawValue.utf8)
        var head = Data(count: 12)
        head.withUnsafeMutableBytes { r in
            r.storeBytes(of: requestMagic, toByteOffset: 0, as: UInt32.self)
            r.storeBytes(of: protocolVersion, toByteOffset: 4, as: UInt32.self)
            r.storeBytes(of: UInt32(name.count), toByteOffset: 8, as: UInt32.self)
        }
        return head + name
    }

    public enum Header: Equatable { case model(TextRecognitionChild.Model), otherVersion(UInt32), invalid }

    /// The 12-byte header's fields; `name` is read after it, `nameLength` bytes.
    public static func parseHeader(_ head: Data) -> (magic: UInt32, version: UInt32, nameLength: Int)? {
        guard head.count == 12 else { return nil }
        return head.withUnsafeBytes { r in
            (r.loadUnaligned(fromByteOffset: 0, as: UInt32.self), r.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
             Int(r.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        }
    }

    public static func header(magic: UInt32, version: UInt32, name: Data) -> Header {
        guard magic == requestMagic else { return .invalid }
        guard version == protocolVersion else { return .otherVersion(version) }
        guard let m = TextRecognitionChild.Model(rawValue: String(decoding: name, as: UTF8.self)) else { return .invalid }
        return .model(m)
    }

    public static func frame(_ reply: TextRecognitionChild.Reply) -> Data {
        let body = (try? JSONEncoder().encode(reply)) ?? Data("{}".utf8)
        var len = UInt32(body.count)
        return Data(bytes: &len, count: 4) + body
    }

    // MARK: Worker (in Monarch OCR.app)

    /// Serves reads until idle or a read fails; never returns. Exits at once when another
    /// worker already holds the lock.
    public static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
        let lock = open(folder.appendingPathComponent("worker.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(0) }      // one worker per user

        let path = socketPath
        guard let addr = UnixSocket.address(path) else { Log.error(.app, "OCR worker: socket path too long"); exit(1) }
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { Log.error(.app, "OCR worker: no socket (\(errno))"); exit(1) }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        let old = umask(0o177)                                    // the socket is born 600
        let bound = UnixSocket.withSockaddr(addr) { bind(listener, $0, $1) } == 0
        umask(old)
        guard bound, listen(listener, 8) == 0 else { Log.error(.app, "OCR worker: can't listen (\(errno))"); exit(1) }
        Log.info(.app, "OCR worker: ready (pid \(getpid()))")

        let state = Activity()
        /// Exits now when no read is running, else right after it.
        @Sendable func leave(_ why: String) {
            let now = state.lock.withLock { () -> Bool in
                if state.busy { state.leaveAfterRead = why }
                return !state.busy
            }
            guard now else { return }
            Log.info(.app, "OCR worker: \(why), exiting")
            unlink(path)
            exit(0)
        }
        let installed = executableStamp()
        let idle = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        idle.schedule(deadline: .now() + 60, repeating: 60)
        idle.setEventHandler {
            // An update replaced the app around this process: the next read starts the new code.
            if let installed, executableStamp() != installed { leave("its app was updated"); return }
            let running = isClientRunning()
            let alone = state.lock.withLock { () -> Int in
                state.checksAlone = state.busy || running ? 0 : state.checksAlone + 1
                return state.checksAlone
            }
            if alone >= checksWithoutApps { leave("Monarch and Monarch Shot have quit") }
        }
        idle.resume()
        // The model is worth keeping, but not when macOS is short of memory: the next read reloads it.
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .global(qos: .utility))
        pressure.setEventHandler { leave("macOS is critically short of memory") }
        pressure.resume()

        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; Log.error(.app, "OCR worker: accept failed (\(errno))"); exit(1) }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard UnixSocket.peerIsThisUser(client) else { close(client); continue }
            state.lock.withLock { state.busy = true }
            let failed = handle(client)
            close(client)
            let pending = state.lock.withLock { () -> String? in state.busy = false; return state.leaveAfterRead }
            if failed {
                // Vision stays broken in a process after a failed read (or a newer app is asking):
                // the next read gets a new worker.
                unlink(path)
                exit(0)
            }
            if let pending { leave(pending) }
        }
    }

    /// True while a process of this user runs Monarch or Monarch Shot. When the process list
    /// can't be read it answers true: staying costs memory, exiting costs a recompile.
    static func isClientRunning() -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return true }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let got = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard got > 0 else { return true }
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))     // PROC_PIDPATHINFO_MAXSIZE
        for pid in pids.prefix(Int(got)) where pid > 0 {
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { continue }
            if isClient(path: String(decoding: path.prefix(Int(length)), as: UTF8.self)) { return true }
        }
        return false
    }

    public static func isClient(path: String) -> Bool { clientExecutables.contains { path.hasSuffix($0) } }

    /// One request. True when Vision failed (the worker should exit).
    private static func handle(_ fd: Int32) -> Bool {
        // A client that stops sending mid-request must not hold the worker: 30 s per read call.
        var slow = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &slow, socklen_t(MemoryLayout<timeval>.size))
        guard let head = UnixSocket.read(fd, count: 12), let h = parseHeader(head), h.nameLength <= 64,
              let name = UnixSocket.read(fd, count: h.nameLength) else { return false }
        var reply = TextRecognitionChild.Reply()
        switch header(magic: h.magic, version: h.version, name: name) {
        case .invalid:
            return false
        case .otherVersion(let v):
            reply.error = "worker speaks protocol \(protocolVersion), not \(v)"
            UnixSocket.writeAll(fd, frame(reply))
            // A newer app: make way, so its retry starts the worker from its own (updated) bundle.
            // An older one gets the error until it is updated too, instead of the two taking turns.
            if v > protocolVersion { Log.info(.app, "OCR worker: an app speaks protocol \(v), newer than \(protocolVersion)") }
            return v > protocolVersion
        case .model(let model):
            guard let image = TextRecognitionChild.readPixels(from: FileHandle(fileDescriptor: fd, closeOnDealloc: false)) else { return false }
            reply = VisionTextEngine.recognize(image, model: model)
            if reply.error != nil || reply.seconds > 3 {
                Log.info(.app, "OCR worker: \(model.rawValue): \(reply.error ?? "read with \(reply.model) in \(String(format: "%.1f", reply.seconds)) s")")
            }
            UnixSocket.writeAll(fd, frame(reply))                // false: the app gave up waiting
            return reply.error != nil
        }
    }

    // MARK: Client (in the apps)

    public enum Outcome: Sendable {
        case answer(TextRecognitionChild.Reply)
        /// No worker to ask (a development build has no Monarch OCR.app) or one that speaks
        /// another protocol: read in a one-shot child instead.
        case unavailable(String)
        /// It went away, broke the protocol or took too long (it was then stopped).
        case failed(String)
        case cancelled
    }

    /// The Monarch OCR.app inside the running app, if there is one.
    static var helperExecutable: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Monarch OCR.app/Contents/MacOS/MonarchOCR")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Reads `pixels` (as `TextRecognitionChild.pixels` makes them) with `model`, starting the
    /// worker if it isn't running. Waits in line behind another app's read. Blocking.
    public static func read(_ pixels: Data, model: TextRecognitionChild.Model, timeout: Double,
                            isCancelled: () -> Bool) -> Outcome {
        let deadline = Date().addingTimeInterval(timeout)
        guard let addr = UnixSocket.address(socketPath) else { return .unavailable("socket path too long") }
        var fd = connect(addr)
        if fd == nil {
            guard let exe = helperExecutable else { return .unavailable("no Monarch OCR.app in this build") }
            let p = Process()
            p.executableURL = exe
            p.arguments = ["--serve"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return .unavailable("couldn't start Monarch OCR: \(error.localizedDescription)") }
            Launched.keep(p)
            // It is up in tens of milliseconds; a busy Mac gets a few seconds.
            let startBy = Date().addingTimeInterval(5)
            while fd == nil, Date() < startBy {
                if isCancelled() { return .cancelled }
                usleep(30_000)
                fd = connect(addr)
            }
        }
        guard let fd else { return .unavailable("Monarch OCR didn't start") }
        defer { close(fd) }
        let worker = UnixSocket.peerPID(fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        func timedOut() -> Outcome {
            // A read stuck for this long won't finish: stop the worker, the next read starts a new one.
            // Wait until it has gone, or the next read could connect to it while it dies.
            if let worker, kill(worker, SIGKILL) == 0 {
                for _ in 0..<50 where kill(worker, 0) == 0 { usleep(20_000) }
            }
            return .failed("no answer in \(Int(timeout)) s")
        }
        // Two sends, so the picture (tens of MB) isn't copied to put the header in front.
        var sent = transfer(fd, send: requestHeader(model), deadline: deadline, isCancelled: isCancelled)
        if case .done = sent { sent = transfer(fd, send: pixels, deadline: deadline, isCancelled: isCancelled) }
        switch sent {
        case .done: break
        case .cancelled: return .cancelled
        case .timedOut: return timedOut()
        case .closed: return .failed("the worker closed the connection")
        }
        var lengthBytes = Data()
        switch receive(fd, into: &lengthBytes, count: 4, deadline: deadline, isCancelled: isCancelled) {
        case .done: break
        case .cancelled: return .cancelled
        case .timedOut: return timedOut()
        case .closed: return .failed("the worker went away (crashed or exited)")
        }
        let length = Int(lengthBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length > 0, length <= maxReply else { return .failed("a reply of \(length) bytes") }
        var body = Data()
        switch receive(fd, into: &body, count: length, deadline: deadline, isCancelled: isCancelled) {
        case .done: break
        case .cancelled: return .cancelled
        case .timedOut: return timedOut()
        case .closed: return .failed("the reply was cut short")
        }
        guard let reply = try? JSONDecoder().decode(TextRecognitionChild.Reply.self, from: body) else {
            return .failed("a reply that isn't JSON")
        }
        if let e = reply.error, e.hasPrefix("worker speaks protocol") { return .unavailable(e) }
        return .answer(reply)
    }

    private static func connect(_ addr: sockaddr_un) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard UnixSocket.withSockaddr(addr, { Darwin.connect(fd, $0, $1) }) == 0, UnixSocket.peerIsThisUser(fd) else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Whether the worker is reading, and how many checks in a row found neither app running.
    private final class Activity: @unchecked Sendable {      // fields guarded by `lock`
        let lock = NSLock()
        var busy = false
        var checksAlone = 0
        /// Why to exit once the running read is done (memory pressure, an update), if so.
        var leaveAfterRead: String?
    }

    /// The executable's identity on disk: an update replaces the file (new inode) or rewrites it.
    private static func executableStamp() -> [Int]? {
        guard let path = Bundle.main.executablePath else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return [] }          // gone: the app was moved or deleted
        return [Int(st.st_ino), Int(st.st_mtimespec.tv_sec), Int(st.st_size)]
    }

    /// Workers this app started, kept until they exit so Foundation reaps them.
    private enum Launched {
        nonisolated(unsafe) private static var running: [Process] = []      // guarded by `lock`
        private static let lock = NSLock()
        static func keep(_ p: Process) {
            lock.withLock {
                running.removeAll { !$0.isRunning }
                running.append(p)
            }
        }
    }

    private enum IO { case done, cancelled, timedOut, closed }

    /// Waits for `events` on `fd` in tenths of a second, so a cancel or the deadline ends the wait.
    private static func wait(_ fd: Int32, _ events: Int16, deadline: Date, isCancelled: () -> Bool) -> IO? {
        while true {
            if isCancelled() { return .cancelled }
            if Date() >= deadline { return .timedOut }
            var p = pollfd(fd: fd, events: events, revents: 0)
            let n = poll(&p, 1, 100)
            if n < 0, errno != EINTR { return .closed }
            if n > 0 { return nil }                  // ready, or hung up: the read or write says which
        }
    }

    private static func transfer(_ fd: Int32, send data: Data, deadline: Date, isCancelled: () -> Bool) -> IO {
        var sent = 0
        while sent < data.count {
            if let stop = wait(fd, Int16(POLLOUT), deadline: deadline, isCancelled: isCancelled) { return stop }
            let n = data.withUnsafeBytes { write(fd, $0.baseAddress! + sent, data.count - sent) }
            if n < 0 { if errno == EAGAIN || errno == EINTR { continue }; return .closed }
            sent += n
        }
        return .done
    }

    private static func receive(_ fd: Int32, into out: inout Data, count: Int, deadline: Date, isCancelled: () -> Bool) -> IO {
        var buf = [UInt8](repeating: 0, count: min(count, 1 << 16))
        while out.count < count {
            if let stop = wait(fd, Int16(POLLIN), deadline: deadline, isCancelled: isCancelled) { return stop }
            let n = Darwin.read(fd, &buf, min(buf.count, count - out.count))
            if n < 0 { if errno == EAGAIN || errno == EINTR { continue }; return .closed }
            if n == 0 { return .closed }
            out.append(buf, count: n)
        }
        return .done
    }
}
