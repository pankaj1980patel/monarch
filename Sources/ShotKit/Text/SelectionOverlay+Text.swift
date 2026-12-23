import AppKit
import MonarchCore
import MonarchKit

/// Selecting the shot's text in place (T): the overlay lays a `LiveTextView` over the
/// selection, shows "Reading text…" in the label above it, then the text to drag over.
extension SelectionOverlayView {
    var isSelectingText: Bool { liveText != nil }

    /// Covers the selection with the reading sweep; `showLiveText` fills it in.
    func beginLiveText() {
        guard let sel = selection, liveText == nil else { return }
        let v = LiveTextView(frame: sel)
        if let bar = session?.toolbar, bar.superview === self { addSubview(v, positioned: .below, relativeTo: bar) }
        else { addSubview(v) }
        liveText = v
        liveStatus = "Reading text…"
        refresh()
        // After an update, or once macOS has dropped its copy of the text model, the first read
        // waits while macOS prepares the model again: up to half a minute on a busy Mac.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak v] in
            guard let self, let v, self.liveText === v, !v.hasText else { return }
            self.liveStatus = "Reading text… macOS is preparing its text model (up to 30 s, once)"
            self.refresh()
        }
    }

    /// `isFinal` false: a quick read, shown while the accurate one finishes. The final reading
    /// replaces it unless text is already selected (the selection would jump); a final reading
    /// that finds nothing, or only a code, leaves the quick read where it is.
    func showLiveText(_ result: ShotText, isFinal: Bool = true) {
        guard let v = liveText, let sel = selection else { return }
        let ready = "Drag to select · ⌘C copies (all if none) · Esc"
        switch result {
        case .text(let pieces, let plain):
            let t = SelectableText(pieces: pieces, size: sel.size)
            guard !t.isEmpty else { return showLiveText(.empty, isFinal: isFinal) }
            if isFinal, v.hasText, !v.selection.isEmpty {
                liveStatus = ready
                refresh()
                return
            }
            liveTextPlain = plain
            v.show(t)
            liveStatus = isFinal ? ready : "Quick read: checking it… · " + ready
            if let m = mouse { pointerMoved(to: m) }
        case .code(let payload):
            guard !v.hasText else { liveStatus = ready; refresh(); return }
            onCommit?(self, .copyCode(payload))
            return
        case .empty, .failed:
            guard !v.hasText else { liveStatus = ready; refresh(); return }
            let failed = if case .failed = result { true } else { false }
            endLiveText()
            liveStatus = failed ? "Couldn't read the text" : "No text found"
            let shown = liveStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, self.liveText == nil, self.liveStatus == shown else { return }
                self.liveStatus = nil
                self.refresh()
            }
        }
        refresh()
    }

    func endLiveText() {
        guard let v = liveText else { return }
        v.removeFromSuperview()
        liveText = nil
        liveTextPlain = ""
        liveStatus = nil
        refresh()
    }

    /// C, ⌘C and Return copy the selected text (all of it when nothing or everything is selected,
    /// laid out with its columns), ⌘A selects all, Esc, T and ⌘⇧T go back to the picture. While still
    /// reading, every other key waits too. Keys this doesn't take go on to the toolbar's shortcuts.
    func handleLiveTextKey(_ event: NSEvent) -> Bool {
        guard let v = liveText else { return false }
        let f = event.modifierFlags
        let ch = event.charactersIgnoringModifiers?.lowercased()
        let plain = f.intersection([.command, .option, .control]).isEmpty
        if event.keyCode == 53 || (ch == "t" && (plain || (f.contains(.command) && f.contains(.shift)))) { endLiveText(); return true }
        guard v.hasText else { return true }
        if (ch == "c" && (plain || f.contains(.command))) || event.keyCode == 36 || event.keyCode == 76 {
            onCommit?(self, .copyRecognized(v.selectedText ?? liveTextPlain))
            return true
        }
        if f.contains(.command) && ch == "a" { v.selectAll(); return true }
        return false
    }
}
