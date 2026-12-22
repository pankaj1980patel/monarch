import AppKit
import MonarchCore

/// Caches display geometry in Accessibility coordinates. Rebuilt only when macOS reports
/// a screen change (plug/unplug, resolution, arrangement, Dock or menu-bar changes).
@MainActor
public final class DisplayManager {
    public private(set) var displays: [Display] = []
    public var onChange: (() -> Void)?
    private var token: NSObjectProtocol?

    public init() {
        refresh()
        token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { self.refresh(); self.onChange?() } }
    }

    public func refresh() {
        displays = Self.read()
        // Just after a display is plugged in, macOS can report it without a name for a moment
        // (logs said "display  is back"). Read the names again shortly; only names change, so
        // nothing else is told.
        if NSScreen.screens.contains(where: { $0.localizedName.isEmpty }) {
            for delay in [1.0, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    let fresh = Self.read()
                    guard fresh.map(\.id) == self.displays.map(\.id) else { return }        // changed meanwhile: its own refresh
                    self.displays = zip(self.displays, fresh).map { old, new in
                        Display(id: old.id, name: new.name, isBuiltin: old.isBuiltin, frame: old.frame,
                                visibleFrame: old.visibleFrame, uuid: old.hasStableUUID ? old.uuid : "")
                    }
                }
            }
        }
    }

    private static func read() -> [Display] {
        let screens = NSScreen.screens
        // screens[0] is the primary display: Cocoa origin (0,0), the reference for AX coordinates.
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map {
                CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
            } ?? ""
            let name = s.localizedName.isEmpty ? "Display \(id)" : s.localizedName
            return Display(id: id, name: name, isBuiltin: CGDisplayIsBuiltin(id) != 0,
                           frame: Geometry.cocoaToAX(s.frame, primaryHeight: primaryHeight),
                           visibleFrame: Geometry.cocoaToAX(s.visibleFrame, primaryHeight: primaryHeight),
                           uuid: uuid)
        }
    }
}
