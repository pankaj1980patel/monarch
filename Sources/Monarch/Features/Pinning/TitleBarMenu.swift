import AppKit
import MonarchCore
import MonarchKit

/// Right-click on a window's title bar: a small menu to pin the window on its workspace or on
/// every workspace (see `Pin`).
///
/// The click itself isn't taken from the app (a listen-only monitor): the menu shows only
/// when the click landed on the bare title bar, that is when Accessibility reports the window
/// itself, its toolbar or its title text under the cursor. Tabs, buttons and anything else an
/// app gives its own right-click menu are left to the app.
@MainActor
final class TitleBarMenu: NSObject {
    private let engine: WindowEngine
    private let workspaces: WorkspaceManager
    private var monitor: Any?
    /// How far below a window's top edge a click can be and still be on its title bar (tall
    /// unified toolbars included).
    private static let titleBarHeight: CGFloat = 52
    private static let titleBarRoles: Set<String> = [kAXWindowRole, kAXToolbarRole]

    init(engine: WindowEngine, workspaces: WorkspaceManager) {
        self.engine = engine
        self.workspaces = workspaces
    }

    func configure(enabled: Bool) {
        if enabled, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { [weak self] _ in
                MainActor.assumeIsolated { self?.rightClick() }
            }
        } else if !enabled, let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    private func rightClick() {
        let cocoa = NSEvent.mouseLocation
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let p = CGPoint(x: cocoa.x, y: top - cocoa.y)                       // AX: global, top-left
        guard let id = WindowList.topWindow(at: p), let w = engine.windows[id], let app = engine.apps[w.pid],
              let f = WindowList.frame(of: id), p.y - f.minY < Self.titleBarHeight else { return }
        let roles = Self.titleBarRoles
        // Asking the app what's under the cursor can be slow: on its own queue.
        app.queue.async { @Sendable in
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app.element, Float(p.x), Float(p.y), &hit) == .success, let hit else { return }
            let role = Self.string(hit, kAXRoleAttribute)
            let onTitle = role.map(roles.contains) ?? false
                || (role == kAXStaticTextRole && Self.parent(hit).flatMap { Self.string($0, kAXRoleAttribute) } == kAXWindowRole)
            guard onTitle else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.show(for: id, at: cocoa) } }
        }
    }

    nonisolated private static func string(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    nonisolated private static func parent(_ e: AXUIElement) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(v, to: AXUIElement.self)
    }

    func show(for id: CGWindowID, at p: NSPoint) {
        guard engine.windows[id] != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = workspaces.pin(of: id)
        for kind in Pin.allCases {
            let item = NSMenuItem(title: kind.label, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = PinChoice(id: id, kind: kind)
            item.state = current == kind ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: p, in: nil)
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let c = item.representedObject as? PinChoice else { return }
        workspaces.togglePin(c.kind, id: c.id)
    }
}

/// What a menu item stands for: pin this window this way.
private final class PinChoice: NSObject {
    let id: CGWindowID
    let kind: Pin
    init(id: CGWindowID, kind: Pin) { self.id = id; self.kind = kind }
}
