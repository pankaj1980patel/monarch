import AppKit
import MonarchCore
import MonarchKit

// Pinned windows.
extension WorkspaceManager {
    /// How a window is pinned, if it is (the title-bar menu shows it).
    func pin(of id: CGWindowID) -> Pin? { state.pin(of: id) }

    /// ⌃⌥ P / ⌥⌘ P (or the title-bar menu): pins `id` (the focused window when nil) as `kind`;
    /// already pinned that way, unpins it.
    func togglePin(_ kind: Pin, id: CGWindowID? = nil) {
        let d = mouseDisplay()
        guard isActive, let id = id ?? engine.focusedID, engine.windows[id] != nil,
              !state.isParked(id), !isIgnored(id), id != state.scratchpad else { NSSound.beep(); return }
        let now = state.togglePin(id, kind)
        save()
        let app = engine.windows[id].flatMap { engine.apps[$0.pid]?.name } ?? "?"
        Log.info(.workspaces, "pin \(app) \(id): \(now?.rawValue ?? "off")")
        let done = now.map { $0 == .workspace ? "Pinned on this workspace" : "Pinned on every workspace" } ?? "Unpinned"
        if now != nil, !WindowPreviews.allowed {
            // The copy that keeps it on top is a screen capture. One toast: a second would replace the first.
            hud.toast(done + " · allow Screen Recording to keep it on top", on: d)
            WindowPreviews.requestOnce()
        } else {
            hud.toast(done, on: d)
        }
        syncPins()
    }

    func syncPins() { overlays.set(isActive ? state.pinned : []) }

    /// A pinned window's frame when it shows where it belongs: on screen, not parked (its workspace left),
    /// minimized, of a hidden app or in full screen. The window server is asked last.
    func pinFrame(_ id: CGWindowID) -> CGRect? {
        guard isActive, let w = engine.windows[id], !state.isParked(id), !moves.isParking(id), !isAsleep(w), !w.isFullScreen,
              let f = WindowList.frame(of: id), !isOffScreen(f) else { return nil }
        return f
    }
}
