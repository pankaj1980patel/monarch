import AppKit
import MonarchCore
import MonarchKit

// App rules (ignore, place on a workspace).
extension WorkspaceManager {
    func bundleID(of pid: pid_t) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }

    /// Processes of apps Monarch must not move ("ignore" rules). Empty (and free) without such rules.
    func ignoredPIDs() -> Set<pid_t> {
        let bundles = AppRules.ignoredBundles(rules)
        guard !bundles.isEmpty else { return [] }
        return Set(engine.apps.keys.filter { pid in bundleID(of: pid).map { bundles.contains($0.lowercased()) } ?? false })
    }

    func isIgnored(pid: pid_t) -> Bool {
        guard !rules.isEmpty, let b = bundleID(of: pid) else { return false }
        return AppRules.ignoredBundles(rules).contains(b.lowercased())
    }

    func isIgnored(_ id: CGWindowID) -> Bool { engine.windows[id].map { isIgnored(pid: $0.pid) } ?? false }

    /// A new window appeared: the scratchpad app's first window becomes the scratchpad window;
    /// an app rule sends it to its display and workspace without switching the view.
    func windowAdded(_ w: ManagedWindow) {
        guard isActive, engine.settlingFor == 0, !ruled.contains(w.id), !state.isParked(w.id) else { return }
        guard let bid = bundleID(of: w.pid) else { return }
        if let l = scratchLaunch, PerformanceMonitor.now() < l.until, l.bundleID.lowercased() == bid.lowercased() {
            scratchLaunch = nil
            state.scratchpad = w.id
            save()
        }
        guard let rule = AppRules.match(rules, bundleID: bid), !rule.isIgnore else { return }
        ruled.insert(w.id)
        // Apps place a window themselves just after creating it: look again once that's done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.applyRule(rule, to: w.id) }
    }

    func applyRule(_ rule: AppRule, to id: CGWindowID) {
        guard isActive, let w = engine.windows[id], !state.isParked(id), !w.isMinimized, !moves.isParking(id) else { return }
        let frame = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame)
        guard !isOffScreen(frame) else { return }
        let from = Geometry.display(for: frame, in: displays.displays)
        guard let p = AppRules.placement(for: rule, windowDisplay: from, displays: displays.displays,
                                         active: { self.state.activeWorkspace($0) }) else { return }
        Log.info(.workspaces, "app rule \(rule.app): \(who(id)) → workspace \(p.workspace) on \(p.display.name)")
        let wasFocused = engine.focusedID == id
        place(id, on: p.display, workspace: p.workspace) { [weak self] in
            // It left the screen it was opened on: focus what's there now.
            guard let self, wasFocused, let from, p.workspace != self.state.activeWorkspace(p.display.uuid) || from.uuid != p.display.uuid
            else { return }
            self.focusTopOrNothing(on: from, eventTime: PerformanceMonitor.now())
        }
    }
}
