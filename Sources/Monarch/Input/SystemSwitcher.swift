import Foundation
import MonarchCore
import MonarchKit

/// Turns macOS's own ⌘Tab / ⌘⇧Tab / ⌘` shortcuts off while Monarch owns them, so the
/// combos reach Monarch's ordinary Carbon hotkeys and no keyboard event tap is needed.
///
/// Private SkyLight call (the same one AltTab uses), looked up at runtime. The change lasts
/// for the login session, so Monarch gives them back (as the user had them) whenever it stops
/// owning ⌘Tab and on quit. If Monarch crashes, the crash guard and the next launch give them back.
enum SystemSwitcher {
    private typealias SetEnabled = @convention(c) (Int32, Bool) -> Int32
    private typealias IsEnabled = @convention(c) (Int32) -> Bool

    /// Symbolic hotkey ids (see `SystemShortcuts`).
    private static let ids: [Int32] = SystemShortcuts.all.map(\.id)

    private struct Fns: @unchecked Sendable { let set: SetEnabled; let get: IsEnabled }
    private static let fns: Fns? = {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let h = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let s = dlsym(h, "CGSSetSymbolicHotKeyEnabled"), let g = dlsym(h, "CGSIsSymbolicHotKeyEnabled") else { return nil }
        return Fns(set: unsafeBitCast(s, to: SetEnabled.self), get: unsafeBitCast(g, to: IsEnabled.self))
    }()

    static var isAvailable: Bool { fns != nil }

    /// `false` turns macOS's switcher shortcuts off, `true` gives each back the way it was.
    static func setSystemEnabled(_ enabled: Bool) {
        guard let fns else { return }
        if enabled { healOnce(fns) }
        for id in ids { enabled ? restore(id, fns) : disable(id, fns) }
    }

    /// Builds before 0.2 kept no record of what the user had and turned every switcher shortcut
    /// on at each launch. One killed while it owned ⌘Tab left it off with nothing recorded, so
    /// the first launch of this version does that once more; after it, the record decides.
    private static func healOnce(_ fns: Fns) {
        let key = "systemShortcutPriorStateSince"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        if loadPrior().isEmpty { for id in ids { _ = fns.set(id, true) } }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Turns off exactly the system shortcuts in `owned` (Monarch registered them), and gives
    /// every other one back the way it was.
    static func setOwned(_ owned: Set<Int32>) {
        guard let fns else { return }
        for id in ids { owned.contains(id) ? disable(id, fns) : restore(id, fns) }
    }

    // MARK: What the user had

    /// Each shortcut's state when Monarch first turned it off, kept across launches so a crash
    /// (or a quit that couldn't restore) is put right at the next launch. A shortcut the user
    /// had turned off in System Settings is therefore never turned on by Monarch.
    private static let priorKey = "systemShortcutPriorState"

    private static func loadPrior() -> [Int32: Bool] {
        let raw = UserDefaults.standard.dictionary(forKey: priorKey) as? [String: Bool] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Int32(k).map { ($0, v) } })
    }

    private static func savePrior(_ p: [Int32: Bool]) {
        if p.isEmpty { UserDefaults.standard.removeObject(forKey: priorKey) }
        else { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: p.map { (String($0.key), $0.value) }), forKey: priorKey) }
        syncCrashTable(p)
    }

    private static func disable(_ id: Int32, _ fns: Fns) {
        var p = loadPrior()
        if p[id] == nil { p[id] = fns.get(id); savePrior(p) }      // before the change, only the first time
        _ = fns.set(id, false)
    }

    private static func restore(_ id: Int32, _ fns: Fns) {
        var p = loadPrior()
        guard let was = p[id] else { return }                       // never turned off by Monarch: not ours to touch
        _ = fns.set(id, was)
        p[id] = nil
        savePrior(p)
    }

    /// If Monarch crashes, put macOS's own ⌘Tab back before the process dies, so the user is
    /// never left without a switcher. Best effort: the handler only calls the already-resolved
    /// function pointer, then re-raises the signal so the crash report is still written.
    ///
    /// The handler allocates nothing: it walks a small table (id, state to restore) kept up to
    /// date as shortcuts are turned off and given back, and only restores what Monarch changed.
    /// It runs on its own signal stack, so a stack overflow can still run it. SIGKILL, jetsam
    /// and force-quit can't be caught at all: that's why Monarch also turns macOS's ⌘Tab back
    /// on first thing at every launch.
    static func installCrashGuard() {
        guard let fns else { return }
        crashSet = fns.set
        syncCrashTable(loadPrior())
        // Alternate stack for the handler (a stack overflow leaves no room on the normal one).
        let size = Int(SIGSTKSZ) * 4
        if let mem = malloc(size) {
            var ss = stack_t(ss_sp: mem, ss_size: size, ss_flags: 0)
            sigaltstack(&ss, nil)
        }
        for sig in [SIGTRAP, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { s in
                // Default first: a second fault inside the SkyLight call ends the process
                // instead of re-entering here. The SkyLight call isn't async-signal-safe and can
                // block (e.g. on a lock the crashed thread held): alarm(1) ends the process
                // after a second either way, instead of hanging with macOS ⌘Tab off.
                signal(s, SIG_DFL)
                alarm(1)
                if let set = SystemSwitcher.crashSet {
                    for i in 0..<SystemSwitcher.crashCount where SystemSwitcher.crashRestore[i] >= 0 {
                        _ = set(SystemSwitcher.crashIDs[i], SystemSwitcher.crashRestore[i] == 1)
                    }
                }
                raise(s)
            }
            action.sa_flags = SA_ONSTACK
            sigemptyset(&action.sa_mask)
            sigaction(sig, &action, nil)
        }
    }
    nonisolated(unsafe) private static var crashSet: SetEnabled?

    /// Read by the crash handler, written on main (a torn read at worst skips a shortcut).
    /// `crashRestore`: 1 / 0 = the state to restore, -1 = Monarch hasn't changed it.
    private static let crashCount = SystemShortcuts.all.count
    nonisolated(unsafe) private static let crashIDs = UnsafeMutablePointer<Int32>.allocate(capacity: crashCount)
    nonisolated(unsafe) private static let crashRestore = UnsafeMutablePointer<Int8>.allocate(capacity: crashCount)

    private static func syncCrashTable(_ prior: [Int32: Bool]) {
        for (i, id) in ids.enumerated() {
            crashIDs[i] = id
            crashRestore[i] = prior[id].map { $0 ? 1 : 0 } ?? -1
        }
    }

    static var systemEnabled: Bool { fns.map { f in ids.allSatisfy { f.get($0) } } ?? true }
}
