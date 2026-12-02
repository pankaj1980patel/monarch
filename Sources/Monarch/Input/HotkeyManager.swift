import Carbon.HIToolbox
import MonarchCore

/// Global shortcuts through Carbon's RegisterEventHotKey. The system matches the key combo and
/// wakes us only for our own shortcuts, so no keystroke ever passes through this app otherwise:
/// no event tap and no Input Monitoring permission.
@MainActor
final class HotkeyManager {
    struct Registration { let shortcut: Shortcut; let ok: Bool }

    /// Called with the action and the key event's timestamp (seconds since boot).
    var handler: ((Action, Double) -> Void)?
    private(set) var registrations: [Action: Registration] = [:]

    private var refs: [EventHotKeyRef] = []
    // Short-lived keys (the switcher's ⌘← ⌘→ ⌘↩ ⌘⎋ while it is open), ids from 1000.
    private var tempRefs: [EventHotKeyRef] = []
    private var tempHandlers: [UInt32: () -> Void] = [:]
    private var actions: [UInt32: Action] = [:]
    // App shortcuts (config.jsonc "appShortcuts"), ids from 500: key -> bundle id.
    private var appRefs: [EventHotKeyRef] = []
    private var apps: [UInt32: String] = [:]
    /// Called with the bundle id of the app an app shortcut opens.
    var appHandler: ((String) -> Void)?
    /// App shortcuts that registered, and those another app holds.
    private(set) var appRegistrations: [(key: String, app: String, ok: Bool)] = []
    // keyGrid "both": the left-hand grid keys for the same actions, ids from 600.
    private var extraRefs: [EventHotKeyRef] = []
    /// Extra grid keys that registered, and those another app holds.
    private(set) var extraRegistrations: [(action: Action, shortcut: Shortcut, ok: Bool)] = []
    private var eventHandler: EventHandlerRef?
    /// Key code of each registered id, and the ids whose key is down (pressed, not released).
    private var keyCodes: [UInt32: UInt32] = [:]
    private var down = Set<UInt32>()
    private static let signature: OSType = 0x4D4E_5243   // 'MNRC'

    func install() {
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

    func register(_ bindings: [(Action, Shortcut)]) {
        unregisterAll()
        for (i, (action, shortcut)) in bindings.enumerated() {
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                             EventHotKeyID(signature: Self.signature, id: id),
                                             GetEventDispatcherTarget(), 0, &ref)
            let ok = status == noErr && ref != nil
            if ok, let ref { refs.append(ref); actions[id] = action; keyCodes[id] = shortcut.keyCode }
            registrations[action] = Registration(shortcut: shortcut, ok: ok)
        }
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        actions.removeAll()
        registrations.removeAll()
        keyCodes.removeAll()
        down.removeAll()
        unregisterApps()
        unregisterExtras()
    }

    /// Lets go of every shortcut at the system level for a moment (the shortcut recorder),
    /// keeping `registrations` so nothing else reads it as "shortcuts off". `register` ends it.
    func suspend() {
        for r in refs + appRefs + extraRefs { UnregisterEventHotKey(r) }
        refs.removeAll(); appRefs.removeAll(); extraRefs.removeAll()
    }

    /// Second keys for actions (keyGrid "both"). Replaces any previous set; call after `register`.
    func registerExtras(_ list: [(Action, Shortcut)]) {
        unregisterExtras()
        for (i, (action, shortcut)) in list.enumerated() {
            let id = UInt32(600 + i)
            var ref: EventHotKeyRef?
            let ok = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref) == noErr && ref != nil
            if ok, let ref { extraRefs.append(ref); actions[id] = action; keyCodes[id] = shortcut.keyCode }
            extraRegistrations.append((action, shortcut, ok))
        }
    }

    private func unregisterExtras() {
        for r in extraRefs { UnregisterEventHotKey(r) }
        extraRefs.removeAll()
        for id in actions.keys where (600..<1000).contains(id) { actions[id] = nil }
        extraRegistrations.removeAll()
    }

    /// Registers the app shortcuts. Replaces any previous set; call after `register`.
    func registerApps(_ list: [(key: String, shortcut: Shortcut, app: String)]) {
        unregisterApps()
        for (i, item) in list.enumerated() {
            let id = UInt32(500 + i)
            var ref: EventHotKeyRef?
            let ok = RegisterEventHotKey(item.shortcut.keyCode, item.shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref) == noErr && ref != nil
            if ok, let ref { appRefs.append(ref); apps[id] = item.app }
            appRegistrations.append((item.key, item.app, ok))
        }
    }

    private func unregisterApps() {
        for r in appRefs { UnregisterEventHotKey(r) }
        appRefs.removeAll()
        apps.removeAll()
        appRegistrations.removeAll()
    }

    /// Registers keys that exist only for a moment (while a panel is open). Replaces any previous set.
    func registerTemporary(_ keys: [(Shortcut, () -> Void)]) {
        unregisterTemporary()
        for (i, (shortcut, action)) in keys.enumerated() {
            let id = UInt32(1000 + i)
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                   GetEventDispatcherTarget(), 0, &ref) == noErr, let ref {
                tempRefs.append(ref)
                tempHandlers[id] = action
            }
        }
    }

    func unregisterTemporary() {
        for r in tempRefs { UnregisterEventHotKey(r) }
        tempRefs.removeAll()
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
