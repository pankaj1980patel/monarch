import AppKit
import MonarchCore
import MonarchKit

/// Brightness of every connected display, from the menu bar menu.
///
/// Each display gets the best method it supports: macOS's own brightness (built-in screen, Apple
/// displays), the monitor's backlight over DDC when it answers a DDC read, otherwise software
/// dimming (gamma table). See `BrightnessState` for auto mode: the other displays follow the
/// level macOS sets on the built-in screen from the room's light.
///
/// Costs nothing while idle: the 0.5 s tick runs only while auto is on or a display is dimmed in
/// software (to notice macOS putting the gamma table back, e.g. after sleep).
@MainActor
public final class BrightnessController {
    public struct Screen: Equatable {
        public let id: CGDirectDisplayID
        public let uuid: String
        public let name: String
        public let isBuiltin: Bool
        public var method: BrightnessMethod
        public var level: Double
        /// A DDC read is still running: dimmed in software until it answers.
        public var probing = false
    }

    public private(set) var screens: [Screen] = []
    /// Levels changed (auto, a reprobe): an open menu updates its sliders.
    public var onChange: (() -> Void)?

    private let displays: DisplayManager
    private var state: BrightnessState
    private let gamma = GammaDimmer()
    private let writer = DDCWriter()
    private var channels: [CGDirectDisplayID: DDCChannel] = [:]
    /// DDC maximum per display (from its read), usually 100.
    private var ddcMax: [CGDirectDisplayID: UInt16] = [:]
    private var timer: Timer?
    private var lastSource: Double?
    private var saveItem: DispatchWorkItem?
    private var wakeToken: NSObjectProtocol?
    /// DDC reads running, by "uuid/id".
    private var asking: Set<String> = []
    /// What each monitor answered (true: DDC works), by UUID and display id, for this run:
    /// macOS reports a Dock or menu bar change as a display change too, and a monitor that
    /// doesn't answer costs ~6 s of bus time to ask. A new id (another port) is asked again.
    private var ddcAnswers: [String: Bool] = [:]
    /// When a monitor last didn't answer: one asleep or still waking when asked (at login, on a
    /// dock) is asked again after a wake, at most once an hour.
    private var ddcSilentSince: [String: Date] = [:]
    private static let defaultsKey = "brightness"

    public init(displays: DisplayManager) {
        self.displays = displays
        state = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(BrightnessState.self, from: $0) } ?? BrightnessState()
        wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // macOS puts the gamma tables back on wake: dim again once the screens are up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { self?.woke() } }
        }
        displaysChanged()
    }

    // MARK: Reading

    public var isAuto: Bool { state.auto }

    /// The display auto mode follows: the built-in screen, else an Apple display. Nil when there's
    /// neither (a Mac mini with third-party monitors, a closed lid): auto then can't work.
    public var autoSource: Screen? {
        screens.first { $0.isBuiltin && $0.method == .native } ?? screens.first { $0.method == .native }
    }

    /// Reads macOS's level of the native displays again (the brightness keys and macOS's own auto
    /// brightness change them behind Monarch's back). Called when the menu opens.
    public func refreshNativeLevels() {
        for i in screens.indices where screens[i].method == .native {
            if let v = NativeBrightness.get(screens[i].id) { screens[i].level = v }
        }
    }

    // MARK: Changing

    /// A slider moved. In auto mode a follower's change becomes its offset from the source.
    public func setLevel(_ level: Double, for uuid: String) {
        guard let i = screens.firstIndex(where: { $0.uuid == uuid }) else { return }
        let v = Brightness.clamp(level)
        screens[i].level = v
        apply(screens[i])
        if state.auto, let src = autoSource {
            if src.uuid == uuid {
                lastSource = v
                followSource(v, force: true)
            } else {
                state.offsets[uuid] = Brightness.offset(level: v, source: src.level)
            }
        }
        remember(screens[i])
        scheduleSave()
        updateTimer()
    }

    public func setAuto(_ on: Bool) {
        state.auto = on
        if on, let src = autoSource {
            // Start from what each display shows now, so turning auto on changes nothing at once.
            let s = NativeBrightness.get(src.id) ?? src.level
            for f in screens where f.uuid != src.uuid && state.offsets[f.uuid] == nil {
                state.offsets[f.uuid] = Brightness.offset(level: f.level, source: s)
            }
            lastSource = nil
        }
        Log.notice(.displays, "brightness: auto \(on ? "on" : "off")" + (on ? " (following \(autoSource?.name ?? "nothing"))" : ""))
        save()
        updateTimer()
        tick()
        onChange?()
    }

    /// Display plugged in or out, resolution or arrangement changed.
    public func displaysChanged() {
        let old = Dictionary(screens.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [Screen] = []
        for d in displays.displays {
            let native = NativeBrightness.supports(d.id)
            let known = old[d.uuid]
            let answer = native ? nil : ddcAnswers["\(d.uuid)/\(d.id)"]
            var s = Screen(id: d.id, uuid: d.uuid, name: d.name, isBuiltin: d.isBuiltin,
                           method: native ? .native : answer == true ? .ddc : .software,
                           level: native ? (NativeBrightness.get(d.id) ?? 1) : (state.levels[d.uuid] ?? known?.level ?? 1))
            s.probing = !native && answer == nil && DDCBus.isAvailable
            next.append(s)
        }
        screens = next
        channels = DDCBus.channels(for: screens.filter { $0.method != .native }.map(\.id))
        gamma.keep(Set(screens.map(\.id)))
        // Dimmed at once, even while the DDC read runs: a monitor that turns out to answer DDC
        // gets its own picture back then.
        for s in screens where s.method == .software { apply(s) }
        Log.info(.displays, "brightness: " + screens.map { "\($0.name) \($0.method.label)\($0.probing ? "?" : "")" }.joined(separator: ", "))
        probeDDC()
        updateTimer()
        lastSource = nil
        tick()
        onChange?()
    }

    /// Puts every display's own picture back (Monarch quitting), and saves a level changed in
    /// the last second (the save is otherwise debounced).
    public func stop() {
        timer?.invalidate()
        if saveItem != nil { save() }
        for id in gamma.dimmed { gamma.restore(id) }
    }

    // MARK: Internals

    private func woke() {
        let retry = ddcSilentSince.filter { -$0.value.timeIntervalSinceNow > 3600 || $0.value.timeIntervalSince(launched) < 180 }.map(\.key)
        if !retry.isEmpty {
            for k in retry { ddcAnswers[k] = nil; ddcSilentSince[k] = nil }
            displaysChanged()                   // asks those monitors again
        }
        reapply(reason: "wake")
    }
    private let launched = Date()

    /// Asks each external monitor over DDC whether it answers. Those that do switch to DDC (and
    /// to the monitor's own current level); the others stay on software dimming.
    private func probeDDC() {
        for s in screens where s.probing {
            let key = "\(s.uuid)/\(s.id)"
            guard !asking.contains(key) else { continue }       // asked already: its answer is on the way
            guard let ch = channels[s.id] else { finishProbe(key, result: nil); continue }
            asking.insert(key)
            DDCBus.queue.async {
                let result = DDCBus.get(ch)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.finishProbe(key, result: result) } }
            }
        }
    }

    private func finishProbe(_ key: String, result: (current: UInt16, max: UInt16)?) {
        asking.remove(key)
        ddcAnswers[key] = result != nil
        if result == nil { ddcSilentSince[key] = Date() } else { ddcSilentSince[key] = nil }
        // Kept even if displays changed meanwhile: it's about this monitor on this port.
        guard let i = screens.firstIndex(where: { "\($0.uuid)/\($0.id)" == key && $0.probing }) else { return }
        let id = screens[i].id
        screens[i].probing = false
        if let r = result {
            screens[i].method = .ddc
            ddcMax[id] = r.max
            gamma.restore(id)
            screens[i].level = Brightness.clamp(Double(r.current) / Double(r.max))
            Log.notice(.displays, "brightness: \(screens[i].name) answers DDC (\(r.current)/\(r.max))")
        } else {
            screens[i].method = .software
            apply(screens[i])
            Log.notice(.displays, "brightness: \(screens[i].name) doesn't answer DDC: software dimming")
        }
        updateTimer()
        lastSource = nil
        tick()
        onChange?()
    }

    private func apply(_ s: Screen) {
        switch s.method {
        case .native:
            NativeBrightness.set(s.id, s.level)
        case .ddc:
            guard let ch = channels[s.id] else { return }
            writer.send(Brightness.ddcValue(s.level, max: ddcMax[s.id] ?? 100), to: ch, display: s.id)
        case .software:
            gamma.apply(s.id, scale: Brightness.gammaScale(s.level))
        }
    }

    private func remember(_ s: Screen) {
        if s.method != .native { state.levels[s.uuid] = s.level }
    }

    /// macOS put a gamma table back (wake): dim again.
    private func reapply(reason: String) {
        for s in screens where s.method == .software { apply(s) }
        Log.info(.displays, "brightness: reapplied after \(reason)")
    }

    private var following: Bool { state.auto && autoSource != nil }
    private var needsTick: Bool {
        following || screens.contains { $0.method == .software && $0.level < 1 }
    }

    private func updateTimer() {
        guard needsTick else { timer?.invalidate(); timer = nil; return }
        let interval = following ? 0.5 : 2              // only dimmed: the tables are checked every 2 s
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = interval / 5
        RunLoop.main.add(t, forMode: .common)           // keeps following while the menu is open
        timer = t
    }

    private var tickCount = 0

    private func tick() {
        tickCount += 1
        if state.auto, let src = autoSource, let v = NativeBrightness.get(src.id) {
            if let i = screens.firstIndex(where: { $0.uuid == src.uuid }) { screens[i].level = v }
            followSource(v, force: false)
        }
        // Every 2 s: did macOS (or another app) replace a table Monarch dimmed?
        if !following || tickCount % 4 == 0 {
            for s in screens where s.method == .software && s.level < 1 && gamma.wasReplaced(s.id) {
                Log.info(.displays, "brightness: \(s.name)'s colors were reset: dimming again")
                apply(s)
            }
        }
    }

    /// Moves every follower to the source level plus its offset, when the source changed.
    private func followSource(_ v: Double, force: Bool) {
        if !force, let last = lastSource, Brightness.sameStep(last, v) { return }
        lastSource = v
        guard let src = autoSource else { return }
        var changed = false
        for i in screens.indices where screens[i].uuid != src.uuid {
            let target = Brightness.follow(source: v, offset: state.offsets[screens[i].uuid] ?? 0)
            guard !Brightness.sameStep(target, screens[i].level) else { continue }
            screens[i].level = target
            apply(screens[i])
            remember(screens[i])
            changed = true
        }
        if changed { scheduleSave(); onChange?() }
    }

    private func scheduleSave() {
        saveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    private func save() {
        saveItem?.cancel()
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }
}
