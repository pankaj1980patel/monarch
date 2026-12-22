import AppKit
import MonarchCore
import MonarchKit

// macOS full screen.
extension WorkspaceManager {
    /// In macOS full screen, owned by a workspace that isn't the one showing on its display.
    func isFullScreenElsewhere(_ id: CGWindowID) -> Bool {
        guard let fs = state.fullScreenOwner(id) else { return false }
        return fs.ws != state.activeWorkspace(fs.scr)
    }

    /// A window entered or left macOS full screen. Entering: it stays with the workspace showing
    /// on its display (it was showing there). Leaving: if that workspace isn't the one showing
    /// now, it goes back to it (parked there) once the exit animation is over.
    func noteFullScreen(_ w: ManagedWindow) {
        guard isActive else { return }
        if w.isFullScreen {
            guard state.fullScreenOwner(w.id) == nil, let d = Geometry.display(for: w.frame, in: displays.displays) else { return }
            let ws = state.parked(w.id)?.ws ?? state.activeWorkspace(d.uuid)
            state.hidden.removeValue(forKey: w.id)
            state.noteFullScreen(w.id, scr: d.uuid, ws: ws)
            Log.info(.workspaces, "\(who(w.id)) went full screen on \(d.name): stays on workspace \(ws)")
            save()
        } else if let fs = state.forgetFullScreen(w.id) {
            save()
            guard fs.ws != state.activeWorkspace(fs.scr), let d = display(fs.scr) else { return }
            Log.info(.workspaces, "\(who(w.id)) left full screen: back to workspace \(fs.ws)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, let now = self.engine.windows[w.id], !now.isFullScreen, !self.state.isParked(w.id) else { return }
                self.place(w.id, on: d, workspace: fs.ws)
            }
        }
    }

    /// Back to the desktop from a full-screen Space when no window there can be focused:
    /// activating Finder (which owns the desktop) makes macOS change Space.
    func showDesktop() {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        NSApp.yieldActivation(to: finder)
        finder.activate()
    }
}
