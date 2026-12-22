import Darwin
import Foundation
import MonarchCore
import MonarchKit

/// `monarch <command>`: the app's own binary acting as a client of the running copy over its
/// socket. Runs before anything else in main.swift and always exits: it never creates an
/// NSApplication, so it can't start a second instance or trigger the takeover logic.
enum CommandClient {
    static func runIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())
        let name = URL(fileURLWithPath: CommandLine.arguments.first ?? "").lastPathComponent
        guard CommandProtocol.isCommandInvocation(args: args, invokedAs: name) else { return }
        if args.isEmpty || ["--help", "-h", "help"].contains(args[0]) {
            print(CommandProtocol.helpText)
            exit(0)
        }
        switch CommandProtocol.request(for: args) {
        case let .failure(e):
            fputs("monarch: \(e.message)\n", stderr)
            exit(1)
        case let .success(line):
            exit(send(line))
        }
    }

    /// Sends one request; prints the reply; the exit code (0 ok, 1 error, 2 not running).
    private static func send(_ line: String) -> Int32 {
        func notRunning() -> Int32 { fputs("monarch: Monarch isn't running\n", stderr); return 2 }
        guard let addr = CommandSocket.address(CommandSocket.path) else {
            fputs("monarch: socket path too long\n", stderr)
            return 1
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return 1 }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected = CommandSocket.withSockaddr(addr) { connect(fd, $0, $1) } == 0
        guard connected else { return errno == ENOENT || errno == ECONNREFUSED ? notRunning() : 1 }
        CommandSocket.writeAll(fd, line + "\n")
        shutdown(fd, SHUT_WR)
        let reply = CommandSocket.readAll(fd, stopAtNewline: false)
        guard !reply.isEmpty else { fputs("monarch: no answer from Monarch\n", stderr); return 1 }
        let (code, text) = CommandProtocol.interpret(reply: reply)
        if !text.isEmpty {
            let line = text.hasSuffix("\n") ? text : text + "\n"
            if code == 0 { print(line, terminator: "") } else { fputs("monarch: " + line, stderr) }
        }
        return code
    }
}
