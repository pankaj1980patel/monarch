import Carbon.HIToolbox
import MonarchCore

/// Global shortcuts through Carbon's RegisterEventHotKey. The system matches the key combo and
/// wakes us only for our own shortcuts, so no keystroke ever passes through this app otherwise:
/// no event tap and no Input Monitoring permission.
@MainActor
public final class HotkeyManager {
    public struct Registration { public let shortcut: Shortcut; public let ok: Bool }

    public init() {}

    /// Called with the action and the key event's timestamp (seconds since boot).
    public var handler: ((Action, Double) -> Void)?
    public private(set) var registrations: [Action: Registration] = [:]

    /// Carbon hotkey ids, one range per kind of key so they can't collide.
    private enum IDRange {
        case actions        // the bindings of config.jsonc "shortcuts"
        case apps           // config.jsonc "appShortcuts": key -> bundle id
        case extras         // keyGrid "both": the left-hand grid keys for the same actions
        case temporary      // short-lived keys (the switcher's ⌘← ⌘→ ⌘↩ ⌘⎋ while it is open)

        var range: Range<UInt32> {
            switch self {
            case .actions: 1..<500
            case .apps: 500..<600
            case .extras: 600..<1000
            case .temporary: 1000..<1100
            }
        }

        /// The id of the `i`th key of this kind; nil (logged) if there are more than the range holds.
        func id(at i: Int) -> UInt32? {
            let v = UInt64(range.lowerBound) + UInt64(i)
            guard v < UInt64(range.upperBound) else {
                Log.error(.app, "hotkeys: more \(self) keys than the id range holds (\(range.count)): the rest aren't registered")
                return nil
            }
            return UInt32(v)
        }
    }

    private var refs: [EventHotKeyRef] = []
    private var tempRefs: [EventHotKeyRef] = []
    private var tempHandlers: [UInt32: () -> Void] = [:]
    private var actions: [UInt32: Action] = [:]
    // App shortcuts: key -> bundle id.
    private var appRefs: [EventHotKeyRef] = []
    private var apps: [UInt32: String] = [:]
    /// Called with the bundle id of the app an app shortcut opens.
    public var appHandler: ((String) -> Void)?
    /// App shortcuts that registered, and those another app holds.
    public private(set) var appRegistrations: [(key: String, app: String, ok: Bool)] = []
    private var extraRefs: [EventHotKeyRef] = []
    /// Extra grid keys that registered, and those another app holds.
    public private(set) var extraRegistrations: [(action: Action, shortcut: Shortcut, ok: Bool)] = []
    private var eventHandler: EventHandlerRef?
    /// Key code of each registered id, and the ids whose key is down (pressed, not released).
    private var keyCodes: [UInt32: UInt32] = [:]
    private var down = Set<UInt32>()
    private static let signature: OSType = 0x4D4E_5243   // 'MNRC'

    public func install() {
        guard eventHandler == nil else { return }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard err == noErr, hk.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let time = GetEventTime(event)
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { if released { mgr.down.remove(hk.id) } else { mgr.fire(hk.id, time) } }
            return noErr
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    /// One Carbon registration; nil if another app holds the key.
    private func hotKey(_ shortcut: Shortcut, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        return status == noErr ? ref : nil
    }

    private func unregister(_ refs: inout [EventHotKeyRef]) {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
    }

    public func register(_ bindings: [(Action, Shortcut)]) {
        unregisterAll()
        for (i, (action, shortcut)) in bindings.enumerated() {
            guard let id = IDRange.actions.id(at: i) else { break }
            let ref = hotKey(shortcut, id: id)
            if let ref { refs.append(ref); actions[id] = action; keyCodes[id] = shortcut.keyCode }
            registrations[action] = Registration(shortcut: shortcut, ok: ref != nil)
        }
    }

    public func unregisterAll() {
        unregister(&refs)
        actions.removeAll()
        registrations.removeAll()
        keyCodes.removeAll()
        down.removeAll()
        unregisterApps()
        unregisterExtras()
    }

    /// Lets go of every shortcut at the system level for a moment (the shortcut recorder),
    /// keeping `registrations` so nothing else reads it as "shortcuts off". `register` ends it.
    public func suspend() {
        unregister(&refs); unregister(&appRefs); unregister(&extraRefs)
    }

    /// Second keys for actions (keyGrid "both"). Replaces any previous set; call after `register`.
    public func registerExtras(_ list: [(Action, Shortcut)]) {
        unregisterExtras()
        for (i, (action, shortcut)) in list.enumerated() {
            guard let id = IDRange.extras.id(at: i) else { break }
            let ref = hotKey(shortcut, id: id)
            if let ref { extraRefs.append(ref); actions[id] = action; keyCodes[id] = shortcut.keyCode }
            extraRegistrations.append((action, shortcut, ref != nil))
        }
    }

    private func unregisterExtras() {
        unregister(&extraRefs)
        for id in actions.keys where IDRange.extras.range.contains(id) { actions[id] = nil }
        extraRegistrations.removeAll()
    }

    /// Registers the app shortcuts. Replaces any previous set; call after `register`.
    public func registerApps(_ list: [(key: String, shortcut: Shortcut, app: String)]) {
        unregisterApps()
        for (i, item) in list.enumerated() {
            guard let id = IDRange.apps.id(at: i) else { break }
            let ref = hotKey(item.shortcut, id: id)
            if let ref { appRefs.append(ref); apps[id] = item.app }
            appRegistrations.append((item.key, item.app, ref != nil))
        }
    }

    private func unregisterApps() {
        unregister(&appRefs)
        apps.removeAll()
        appRegistrations.removeAll()
    }

    /// Registers keys that exist only for a moment (while a panel is open). Replaces any previous set.
    public func registerTemporary(_ keys: [(Shortcut, () -> Void)]) {
        unregisterTemporary()
        for (i, (shortcut, action)) in keys.enumerated() {
            guard let id = IDRange.temporary.id(at: i) else { break }
            if let ref = hotKey(shortcut, id: id) {
                tempRefs.append(ref)
                tempHandlers[id] = action
            }
        }
    }

    public func unregisterTemporary() {
        unregister(&tempRefs)
        tempHandlers.removeAll()
    }

    private func fire(_ id: UInt32, _ time: Double) {
        if let temp = tempHandlers[id] { temp(); return }
        if let app = apps[id] { appHandler?(app); return }
        guard let action = actions[id] else { return }
        // A second "pressed" without a release in between is the key repeating. Checked against
        // the key's real state too, so a release that never arrived can't swallow the next press.
        let repeating = down.contains(id) && keyCodes[id].map { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) } == true
        down.insert(id)
        if repeating && !action.repeatsWhenHeld { return }
        handler?(action, time)
    }
}
