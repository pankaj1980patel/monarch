import Foundation

/// What the `monarch` command line asks the running app to do.
public enum MonarchCommand: Equatable, Sendable {
    /// Exactly what the action's hotkey does.
    case action(Action)
    /// The action names.
    case list
    /// Workspaces per display, as JSON.
    case status
    /// Re-read config.jsonc (like ⌃⌥⇧ R).
    case reload
    /// Is anyone there.
    case ping
}

/// The line protocol between the `monarch` command and the app, over a Unix socket in the
/// app's support folder. One request line ("workspace.3", "list", "status", "reload", "ping"),
/// one reply: a first line "ok" or "error", then the text to print. The connection then closes.
public enum CommandProtocol {
    public static let maxLine = 256

    public static func parse(_ line: String) -> Result<MonarchCommand, CommandError> {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(CommandError("empty command")) }
        guard t.count <= maxLine else { return .failure(CommandError("command too long")) }
        switch t {
        case "list": return .success(.list)
        case "status": return .success(.status)
        case "reload": return .success(.reload)
        case "ping": return .success(.ping)
        default:
            if let a = Action(rawValue: t) {
                // The switcher stays open while ⌘ is held and closes when it's released: from a
                // terminal ⌘ isn't held, so it would stay open, taking ⌘W / ⌘Q from every app.
                guard !a.isSwitcherAction else { return .failure(CommandError("\(t) works only from its keys (it needs ⌘ held)")) }
                // Any program of this user can use the socket: it must not get a picture of the
                // screen through Monarch's Screen Recording permission without the user choosing
                // one. The other screenshot modes wait for the user to select something.
                guard a != .screenshotScreen else { return .failure(CommandError("\(t) works only from its keys or the menu")) }
                return .success(.action(a))
            }
            return .failure(CommandError("unknown action \"\(t)\" (monarch list shows them)"))
        }
    }

    /// Whether this process was started as the `monarch` command rather than as the app.
    /// `args` excludes the program name; `invokedAs` is its file name. Flags the app already
    /// has (--login-status, --render-overview-demo, ...) and the arguments macOS adds when it
    /// launches an app (-psn_..., -NSDocument...) are never commands. With no arguments it is
    /// the command only when run under the name "monarch" (it then prints the help).
    public static func isCommandInvocation(args: [String], invokedAs: String) -> Bool {
        guard let first = args.first else { return invokedAs == "monarch" }
        if ["--help", "-h", "help"].contains(first) { return true }
        return !first.hasPrefix("-")
    }

    /// The request line for command-line arguments, or an error to print (exit 1).
    public static func request(for args: [String]) -> Result<String, CommandError> {
        guard args.count == 1 else {
            return .failure(CommandError(args.isEmpty ? "no command given (monarch --help)" : "one command at a time (monarch --help)"))
        }
        if case let .failure(e) = parse(args[0]) { return .failure(e) }
        return .success(args[0])
    }

    public static func ok(_ body: String = "") -> String { "ok\n" + body }
    public static func fail(_ message: String) -> String { "error\n" + message }

    /// A reply as the exit code and text for the command (0 ok, 1 error).
    public static func interpret(reply: String) -> (code: Int32, text: String) {
        let first = reply.prefix { $0 != "\n" }
        let body = reply.dropFirst(first.count + (reply.count > first.count ? 1 : 0))
        return (first == "ok" ? 0 : 1, String(body))
    }

    /// Every action the command can run, one per line (not the switcher's or the full-screen
    /// capture: see `parse`).
    public static func listText() -> String {
        Action.allCases.filter { !$0.isSwitcherAction && $0 != .screenshotScreen }.map(\.rawValue).joined(separator: "\n")
    }

    public static let helpText = """
    monarch: control the running Monarch from a terminal, Raycast, Alfred or Shortcuts.

    Usage:
      monarch <action>    run an action as its shortcut would (workspace.3, snap.left, scratchpad.toggle, ...)
      monarch list        print every action name
      monarch status      print workspaces per display as JSON
      monarch reload      re-read config.jsonc
      monarch --help      this text

    Actions that use "the screen under the mouse" or "the focused window" act on whatever
    that is when the command runs.

    Exit codes: 0 done, 1 unknown action or error, 2 Monarch isn't running.
    """

    // MARK: Status

    public struct StatusReport: Codable, Equatable, Sendable {
        public struct DisplayStatus: Codable, Equatable, Sendable {
            public var name: String
            public var uuid: String
            public var active: Int
            public var activeName: String?
            public var previous: Int?
            public var occupied: [Int]
        }
        public struct Scratchpad: Codable, Equatable, Sendable {
            public var set: Bool
            public var hidden: Bool
        }
        /// False while Monarch isn't managing workspaces (shortcuts are paused, or Accessibility is off).
        public var workspacesActive: Bool
        public var displays: [DisplayStatus]
        public var scratchpad: Scratchpad

        public func json() -> String {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }
    }

    public static func status(displays: [(name: String, uuid: String)], state: WorkspaceState,
                              names: [Int: String], workspacesActive: Bool) -> StatusReport {
        StatusReport(
            workspacesActive: workspacesActive,
            displays: displays.map { d in
                let act = state.activeWorkspace(d.uuid)
                return .init(name: d.name, uuid: d.uuid, active: act, activeName: names[act],
                             previous: state.previousWorkspace(d.uuid), occupied: state.used(on: d.uuid).sorted())
            },
            scratchpad: .init(set: state.scratchpad != nil, hidden: state.scratchpadIsHidden))
    }
}

public struct CommandError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}
