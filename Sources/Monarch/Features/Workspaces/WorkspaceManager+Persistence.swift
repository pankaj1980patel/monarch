import AppKit
import MonarchCore
import MonarchKit

// Saved state: loading and the background writer.
extension WorkspaceManager {
    func load() {
        if let data = try? Data(contentsOf: Self.fileURL) {
            if let s = try? JSONDecoder().decode(WorkspaceState.self, from: data) {
                state = s
            } else {
                // Unreadable: keep it aside (it may help) rather than overwrite it silently. The
                // windows it knew about are found again by `rescueParkedOrphans`.
                let bad = Self.fileURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: bad)
                try? FileManager.default.moveItem(at: Self.fileURL, to: bad)
                Log.error(.workspaces, "workspaces.json unreadable: moved aside to workspaces.json.corrupt")
                hud.toast("workspaces.json was unreadable: windows brought back", on: mouseDisplay())
            }
        }
        // Saved during an earlier boot: its window ids mean other windows now. (Windows left
        // off screen are found again by `rescueParkedOrphans`.)
        let savedBoot = state.boot
        if let boot = Self.bootSession { state.adopt(boot: boot) }
        let oldBoot = state.boot != savedBoot                    // changed (or first recorded): save it
        // Forget windows that closed while Monarch wasn't running. The window server knows
        // every window that exists, so this is exact and needs no waiting for app discovery.
        // Empty: the window server isn't answering yet (or lists nothing), which says nothing
        // about which windows closed, so nothing is dropped (see `WindowEngine.pruneDeadWindows`).
        let alive = WindowList.existingIDs()
        let before = oldBoot ? -1 : state.hidden.count
        if !alive.isEmpty {
            state.hidden = state.hidden.filter { alive.contains($0.key) }
            if let s = state.scratchpad, !alive.contains(s) { state.scratchpad = nil }     // closed meanwhile
            state.pruneSnapshots(exists: alive.contains)
        }
        let shown = state.dropShown(shows: { [self] id in WindowList.frame(of: id).map { !isOffScreen($0) } ?? false })
        Log.info(.workspaces, "loaded \(state.hidden.count) parked window(s)"
                 + (state.boot != savedBoot && savedBoot != nil ? " (entries from an earlier boot dropped)" : "")
                 + (shown.isEmpty ? "" : ", \(shown.count) dropped: on screen"))
        if state.hidden.count != before || !FileManager.default.fileExists(atPath: Self.fileURL.path) { save() }
    }

    /// Encodes on main (the state is small), writes on a background queue so a slow disk never
    /// delays the HUD or the focus change. Writes that come in quick succession collapse into
    /// one: only the newest state is written.
    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(state) { Self.writer.write(data, to: Self.fileURL) }
        onChange?()
    }

    fileprivate static let writer = StateWriter()

    /// Waits for a queued write (on quit, so the last switch isn't lost).
    func flushSave() { Self.writer.flush() }
}

/// Background, coalescing writer for workspaces.json.
fileprivate final class StateWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "monarch.workspaces.save", qos: .utility)
    private let lock = NSLock()
    private var pending: Data?

    func write(_ data: Data, to url: URL) {
        lock.lock()
        let scheduled = pending != nil
        pending = data
        lock.unlock()
        guard !scheduled else { return }                       // a write is already queued: it takes the newest
        queue.async { [self] in
            lock.lock(); let d = pending; pending = nil; lock.unlock()
            guard let d else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: url, options: .atomic)
            } catch {
                Log.error(.workspaces, "workspaces.json not saved: \(error.localizedDescription)")
            }
        }
    }

    /// Blocks until queued writes are on disk.
    func flush() { queue.sync {} }
}
