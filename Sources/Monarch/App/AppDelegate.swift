import AppKit
import ApplicationServices
import MonarchCore
import ServiceManagement
import MonarchKit
import ShotKit
import DisplaysKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, SettingsHost {
    private let perf = PerformanceMonitor()
    private var spaceObserver: NSObjectProtocol?
    private let displays = DisplayManager()
    private let engine = WindowEngine()
    private let hotkeys = HotkeyManager()
    private let permissions = PermissionsManager()
    private let toast = Toast()
    private lazy var appOpener = AppOpener(toast: toast)
    private lazy var dragSnap = DragSnapController(engine: engine, displays: displays)
    private lazy var snap = SnapManager(engine: engine, displays: displays, perf: perf)
    private lazy var autoFocus = AutoFocusManager(engine: engine, displays: displays, perf: perf, toast: toast)
    private lazy var workspaces = WorkspaceManager(engine: engine, displays: displays, perf: perf)
    private lazy var titleBarMenu = TitleBarMenu(engine: engine, workspaces: workspaces)
    private lazy var overview = OverviewController(engine: engine, displays: displays, workspaces: workspaces,
                                                   perf: perf)
    private lazy var appExpose = AppExposeController(engine: engine, displays: displays, workspaces: workspaces,
                                                     autoFocus: autoFocus, perf: perf)
    private lazy var gestures = GestureController(config: config.gestures ?? GestureConfig(), workspaces: workspaces,
                                                  overview: overview, appExpose: appExpose, perf: perf)
    private let sheet = SheetPanel()
    private lazy var brightness = BrightnessController(displays: displays)
    private lazy var brightnessBar = BrightnessTouchBar(brightness: brightness)
    /// Screenshots: built at launch so the overlay is ready the moment its key is pressed.
    private lazy var screenshots = ScreenshotController.standard(
        settings: screenshotSettings,
        notice: { [unowned self] in toast.show($0, seconds: 1.6) },
        record: { [unowned self] name, ms in perf.stats.record(name, ms: ms) })
    private lazy var brightnessMenu = BrightnessMenu(brightness: brightness)
    private lazy var switcher = SwitcherController(engine: engine, displays: displays, autoFocus: autoFocus,
                                                   hotkeys: hotkeys, workspaces: workspaces, perf: perf)

    private let commandServer = CommandServer()
    private lazy var settingsWindow = SettingsWindow(host: self)
    private lazy var shortcutsWindow = ShortcutsWindow(host: self)
    private var config = AppConfiguration()
    /// True while an action from the `monarch` command runs (the log then says so, not "key").
    private var runningCommand = false
    /// The pending re-read of window frames after displays change.
    private var frameRefresh: DispatchWorkItem?
    private var wakeRecheck: DispatchWorkItem?
    private var wakeTokens: [NSObjectProtocol] = []
    private var unlockToken: NSObjectProtocol?

    /// Reads every frame again and brings back windows stuck on a display that is gone, once
    /// (wake, screens on and unlock come close together), after apps answer again.
    private func recheckAfterWake() {
        wakeRecheck?.cancel()
        let item = DispatchWorkItem { [unowned self] in
            engine.refreshFrames(reason: "wake")
            // Once the frames are in: a stale one can say a stranded window is on screen.
            let rescue = DispatchWorkItem { [unowned self] in workspaces.recheckAfterWake() }
            wakeRecheck = rescue
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: rescue)
        }
        wakeRecheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }
    private var configErrors: [String] = []
    /// False while running on defaults because config.jsonc couldn't be used: nothing may be
    /// saved over the user's file until a reload succeeds.
    private var configWritable = true
    private var bindingErrors: [String] = []
    private var statusItem: NSStatusItem?
    private var statusText: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.notice(.app, "launch: \(Self.versionLine) · pid \(getpid()) · \(ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == monarchAgentLabel ? "login agent" : "started by hand")")
        // A previous run killed while it owned ⌘Tab (SIGKILL, jetsam, force quit) couldn't give
        // it back: give macOS its ⌘Tab now. Monarch takes it again only once its own is ready.
        SystemSwitcher.setSystemEnabled(true)
        // Bound every Accessibility call this process makes: a hung app costs at most this long.
        loadConfig()
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Float(config.axTimeout))
        if let first = configErrors.first {
            let more = configErrors.count > 1 ? " (+\(configErrors.count - 1) more in the menu)" : ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.toast.show("config.jsonc: \(first)" + more, seconds: 3) }
            }
        }

        SystemSwitcher.installCrashGuard()
        // After an update, let macOS compile the text model before the first text read needs it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { TextRecognitionJob.warmUp() }
        hotkeys.install()
        hotkeys.appHandler = { [unowned self] bundleID in
            guard permissions.isTrusted else { permissions.prompt(); return }
            if screenshots.isOpen { screenshots.cancel() }
            if appExpose.isOpen { appExpose.close() }
            appOpener.open(bundleID: bundleID)
        }
        hotkeys.handler = { [unowned self] action, time in
            // Screenshots use Screen Recording (the controller asks for it), not Accessibility:
            // if Accessibility is taken away after the keys were registered they keep working
            // instead of prompting. (Without it no keys are registered at all: see applyBindings.)
            if action.isScreenshotAction {
                if appExpose.isOpen { appExpose.close() }        // one overlay at a time
                if overview.isOpen { overview.close() }
                if switcher.isOpen { switcher.cancel() }
                if let mode = CaptureMode(action: action) { screenshots.perform(mode) }
                return
            }
            guard permissions.isTrusted else { permissions.prompt(); return }
            // A shortcut for anything else closes the screenshot overlay: it would sit over the result.
            if screenshots.isOpen { screenshots.cancel() }
            // Any other shortcut closes App Exposé first: it would keep showing windows as they were.
            if appExpose.isOpen, action != .toggleAppExpose { appExpose.close() }
            if action.isSwitcherAction {
                if overview.isOpen { overview.close() }          // one overlay at a time
                switcher.perform(action, eventTime: time)
            }
            else if action.isWorkspaceAction || action.isScratchpadAction {
                workspaces.perform(action, eventTime: time, via: runningCommand ? "monarch command" : "key")
            }
            else if action == .toggleOverview {
                overview.toggle(eventTime: time)
            }
            else if action == .toggleAppExpose { appExpose.toggle(eventTime: time) }
            else if action.isFocusAction || action.isSwapAction {
                autoFocus.perform(action, eventTime: time)
            }
            else if action == .showHelp { showHelp() }
            else if action == .gestureStatus { showGestureStatus() }
            else if action == .reloadConfig { reload() }
            else if action.isTerminalAction { appOpener.openTerminal(config.terminalApp, newWindow: action == .newTerminalWindow) }
            else { snap.perform(action, eventTime: time) }
        }
        autoFocus.onToggle = { [unowned self] cross, hover in
            config.crossScreenFocus = cross
            config.sameAppHover = hover
            saveSetting(["crossScreenFocus": cross, "sameAppHover": hover])
        }
        brightness.onChange = { [unowned self] in
            brightnessMenu.update()
            brightnessBar.refresh()
        }
        displays.onChange = { [unowned self] in
            brightness.displaysChanged()
            screenshots.displaysChanged()
            autoFocus.displaysChanged()
            workspaces.displaysChanged()
            dragSnap.displaysChanged()
            overview.displaysChanged()
            appExpose.displaysChanged()
            updateStatusTitle()
            // macOS moves windows between screens itself here, some while their app is too busy
            // to answer: read every frame again once things settle (after the 2 s display handling).
            frameRefresh?.cancel()
            let item = DispatchWorkItem { [unowned self] in engine.refreshFrames(reason: "displays changed") }
            frameRefresh = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
        }
        // Apps don't answer while the Mac goes to sleep or is locked: frames read then are stale.
        let recheck: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.recheckAfterWake() } }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main, using: recheck))
        }
        unlockToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: recheck)
        gestures.onNotice = { [unowned self] text in toast.show(text, seconds: 1.4) }
        appExpose.onNotice = { [unowned self] text in toast.show(text, seconds: 1.4) }
        appExpose.willOpen = { [unowned self] in   // one overlay at a time
            if overview.isOpen { overview.close() }
            if switcher.isOpen { switcher.cancel() }
        }
        autoFocus.parkedDisplay = { [unowned self] id in workspaces.homeDisplayID(of: id) }
        autoFocus.suspended = { [unowned self] in overview.isOpen || switcher.isOpen || appExpose.isOpen || screenshots.isOpen }
        workspaces.focus = { [unowned self] id, metric, start in
            guard let w = engine.windows[id], let app = engine.apps[w.pid] else { return }
            // Monarch is focusing it (⌥ N, swipe, overview, Dock reveal): it's the most recent
            // window now, even while it's still coming back from off screen.
            autoFocus.noteFocusing(id)
            WindowFocuser.focus(id, of: app, perf: perf, metric: metric, since: start,
                                otherSpace: engine.needsSpaceSwitch(to: id, displays: displays.displays))
        }
        workspaces.onChange = { [unowned self] in updateStatusTitle(); overview.refreshIfOpen() }
        workspaces.recentWindows = { [unowned self] in autoFocus.mru }
        // Shortcuts are registered only once Accessibility is allowed: until then Monarch
        // couldn't act on them, and would only take the keys from other apps.
        // Granted (again): start fresh. Observers from before a revoke are dead, so the engine
        // was stopped then and is rebuilt now.
        permissions.onGranted = { [unowned self] in Log.notice(.app, "Accessibility allowed"); engine.start(); applyBindings(); prewarmOverview() }
        permissions.onRevoked = { [unowned self] in Log.error(.app, "Accessibility revoked: shortcuts and workspaces off"); engine.stop(); applyBindings() }
        if permissions.isTrusted { engine.start(); applyBindings(); prewarmOverview() } else { permissions.prompt() }

        // The agent-managed copy takes over from this one when it starts (see main.swift).
        handoverToken = DistributedNotificationCenter.default().addObserver(
            forName: monarchHandoverNote, object: nil, queue: .main
        ) { note in
            // Any app can post this notification. Quit only if another copy of Monarch really
            // is starting (the agent's): the posted pid must be a live process running this
            // same executable, so a stray post can't switch Monarch off. (Looking it up by
            // bundle id never found it: it isn't a registered app until this copy has quit.)
            guard let pid = (note.object as? String).flatMap({ pid_t($0) }),
                  Self.isAnotherCopy(pid) else { return }
            MainActor.assumeIsolated { Log.notice(.app, "handover to pid \(pid)"); self.restarting = true; NSApp.terminate(nil) }
        }
        migrateLoginItem()
        commandServer.handler = { [unowned self] cmd in handle(command: cmd) }
        commandServer.start()
        // Entering macOS full screen switches to the window's new Space: with fullScreen "fill",
        // take it straight back out and fill its display instead.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.spaceChanged() }
        }

        _ = brightness             // dims the screens kept dimmed, and starts auto brightness
        _ = screenshots            // overlay panels made now, so the first capture is instant
        setUpStatusItem()
        // From the moment the process started (not when this object was made). Window discovery
        // carries on in the background after this, so the name says so.
        perf.stats.record("0 process start → app ready (discovery continues)", ms: Self.secondsSinceProcessStart() * 1000)
    }

    func applicationWillTerminate(_ notification: Notification) {
        brightness.stop()
        brightnessBar.uninstall()
        screenshots.flushClipboard()              // a lazily copied shot must outlive Monarch
        commandServer.stop()
        hotkeys.unregisterAll()
        SystemSwitcher.setSystemEnabled(true)      // give ⌘Tab back to macOS
        Log.notice(.app, restarting ? "quit to restart (parked windows stay parked)" : "quit")
        workspaces.prepareForQuit(keepParked: restarting)
        engine.stop()
        Log.flush()
    }

    /// A command from the `monarch` command line (see CommandServer). Actions run exactly as
    /// their hotkey does.
    private func handle(command: MonarchCommand) -> String {
        switch command {
        case .ping: return CommandProtocol.ok("pong")
        case .list: return CommandProtocol.ok(CommandProtocol.listText())
        case .reload:
            reload()
            return configErrors.isEmpty ? CommandProtocol.ok() : CommandProtocol.fail(configErrors[0])
        case .status:
            let order = displays.displays.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
            return CommandProtocol.ok(CommandProtocol.status(
                displays: order.map { ($0.name, $0.uuid) }, state: workspaces.state,
                names: config.workspaceLabels, workspacesActive: workspaces.isActive).json())
        case let .action(a):
            guard let h = hotkeys.handler else { return CommandProtocol.fail("Monarch isn't ready yet") }
            // Paused (shortcuts off, or Accessibility not allowed): nothing runs, as with the keys.
            // A workspace switch now would park windows that nothing brings back until it's on.
            guard config.snappingEnabled, !hotkeys.registrations.isEmpty else {
                return CommandProtocol.fail("Monarch is paused: turn the shortcuts on first")
            }
            if a.isWorkspaceAction || a.isScratchpadAction, !workspaces.isActive {
                return CommandProtocol.fail("workspaces aren't running")
            }
            runningCommand = true
            defer { runningCommand = false }
            h(a, PerformanceMonitor.now())
            return CommandProtocol.ok()
        }
    }

    /// Wall-clock time since the kernel started this process.
    private static func secondsSinceProcessStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let t = info.kp_proc.p_starttime
        return Date().timeIntervalSince1970 - (Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    /// After discovery has settled: overview panels, windows and card images ready ahead of time.
    private func prewarmOverview() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.overview.prewarm() }
    }

    // MARK: Configuration

    private func loadConfig() {
        let outcome = ConfigurationStore.read()
        let (c, err) = ConfigFile.resolve(outcome)
        // Checked like ⌃⌥⇧ R: problems are listed in the menu, and values out of range are
        // replaced by their defaults rather than applied.
        config = c.withDefaultsForOutOfRange()
        let shortcutErrors = Set(c.resolvedBindings().errors)       // listed as binding errors already
        configErrors = err.map { [$0] } ?? c.validate().filter { !shortcutErrors.contains($0) }
        configWritable = ConfigFile.mayWrite(after: outcome)
        if configErrors.isEmpty { Log.info(.config, "config.jsonc loaded") }
        else { Log.error(.config, "config.jsonc problems at launch: \(configErrors.joined(separator: "; "))") }
        // First time: write the default gesture settings into the file. Never when the file
        // couldn't be used: saving would replace the user's (broken) file with defaults.
        if config.gestures == nil, ConfigFile.mayWrite(after: outcome) {
            config.gestures = GestureConfig()
            // Only "gestures" is added to the file (see `ConfigFile.patch`): the rest stays as written.
            if let d = try? JSONEncoder().encode(GestureConfig()),
               let g = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                ConfigurationStore.update(["gestures": g])
            }
        }
    }

    /// "1.2.3 (commit abc1234, build 202611260830) · macOS 26.6.2".
    static var versionLine: String {
        let i = Bundle.main.infoDictionary ?? [:]
        let v = i["CFBundleShortVersionString"] as? String ?? "dev"
        let b = i["CFBundleVersion"] as? String ?? "?"
        let c = i["MonarchCommit"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "Monarch \(v) (commit \(c), build \(b)) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private func logRegistrations() {
        let failed = hotkeys.registrations.filter { !$0.value.ok }.map { "\($0.key.rawValue) (\($0.value.shortcut))" }.sorted()
        if failed.isEmpty { Log.info(.hotkeys, "\(hotkeys.registrations.count) shortcuts registered") }
        else { Log.error(.hotkeys, "\(failed.count) shortcut(s) failed to register (taken by another app?): \(failed.joined(separator: ", "))") }
    }

    private func applyBindings() {
        defer { syncAutoFocus() }
        if config.touchBarBrightness { brightnessBar.install() } else { brightnessBar.uninstall() }
        screenshots.update(settings: screenshotSettings)
        guard config.snappingEnabled, permissions.isTrusted else { hotkeys.unregisterAll(); return }
        let (bindings, errors) = config.resolvedBindings()
        bindingErrors = errors
        hotkeys.register(bindings)
        hotkeys.registerApps(config.resolvedAppShortcuts())
        for a in hotkeys.appRegistrations where !a.ok { Log.error(.hotkeys, "app shortcut \(a.key) (\(a.app)) is taken by another app") }
        hotkeys.registerExtras(config.gridExtras())
        for e in hotkeys.extraRegistrations where !e.ok { Log.error(.hotkeys, "left-hand key \(e.shortcut) for \(e.action.rawValue) is taken by another app") }
        logRegistrations()
        // Monarch Shot lets go of its screenshot keys when it sees Monarch start, which can be a
        // moment after Monarch registered its own: try those again once it has.
        let shotKeysTaken = hotkeys.registrations.contains { $0.key.isScreenshotAction && !$0.value.ok }
        if shotKeysTaken, !shotKeysRetried, !NSRunningApplication.runningApplications(withBundleIdentifier: "dev.monarch.Shot").isEmpty {
            shotKeysRetried = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.applyBindings() }
            }
        }
    }
    /// The one retry above has been made (Monarch Shot may really be holding the keys).
    private var shotKeysRetried = false

    /// After a Space change: with `fullScreen: "fill"`, a window that just went full screen is
    /// filled instead. Checked again a little later in case the focus hadn't moved yet (the
    /// full-screen animation takes about half a second).
    private func spaceChanged() {
        guard config.fullScreen == .fill, config.snappingEnabled, !hotkeys.registrations.isEmpty, permissions.isTrusted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated { self?.snap.fillIfFullScreen(retry: true) }
        }
    }

    /// Auto focus, workspaces and gestures run only while the shortcuts are on (and registered).
    private func syncAutoFocus() {
        let active = !hotkeys.registrations.isEmpty
        autoFocus.configure(cross: config.crossScreenFocus, hover: config.sameAppHover, active: active)
        // Each of macOS's own ⌘Tab, ⌘⇧Tab and ⌘` is off only while Monarch has that exact
        // shortcut registered.
        let registered = active ? hotkeys.registrations.values.filter(\.ok).map(\.shortcut) : []
        SystemSwitcher.setOwned(SystemShortcuts.owned(by: registered))
        _ = switcher                                // build the hidden panel now, not on first ⌘Tab
        workspaces.names = config.workspaceLabels
        workspaces.followOnSend = config.followOnSend
        workspaces.minimizedOpen = config.minimizedOpen
        appExpose.previews = config.appExposePreviews
        workspaces.rules = AppRules.usable(config.appRules)
        workspaces.scratchpadApp = config.scratchpadApp
        snap.gaps = config.gaps.clamped
        dragSnap.configure(enabled: config.dragToSnap && active, gaps: config.gaps.clamped)
        snap.isExcluded = { [workspaces] pid in workspaces.isIgnored(pid: pid) }
        workspaces.setActive(active)
        titleBarMenu.configure(enabled: active)
        workspaces.pinMenu = { [unowned self] id, p in titleBarMenu.show(for: id, at: p) }
        if !active { overview.close(); appExpose.close() }
        gestures.configure(config.gestures ?? GestureConfig(), active: active)
        updateStatusTitle()
    }

    // MARK: Restart and handover

    private var handoverToken: NSObjectProtocol?
    /// Quitting to be started again (a newer copy taking over, or a rebuild's SIGUSR1): parked
    /// windows stay parked for the next copy, which loads the saved state.
    var restarting = false
    private var agentRepairStopped = false

    // MARK: Menu bar

    /// Workspace indicator next to the icon: occupied workspaces per display, active in
    /// brackets, external display first, e.g. "[1] 3  │  [2]". With workspace names the active
    /// one carries its label: "[1 web] 3  │  [2 code]".
    private func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        let order = displays.displays.sorted { !$0.isBuiltin && $1.isBuiltin }.map(\.uuid)
        let text = workspaces.isActive ? " " + workspaces.state.menuTitle(displayOrder: order, names: config.workspaceLabels) : ""
        guard text != statusText else { return }           // the menu bar redraws only on a real change
        statusText = text
        button.imagePosition = .imageLeading
        button.attributedTitle = NSAttributedString(
            string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Monarch")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusTitle()
    }

    /// Rebuilt each time the menu opens, so it costs nothing while closed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        menu.addItem(info("Monarch \(version)"))

        if permissions.isTrusted {
            menu.addItem(info("Accessibility: allowed"))
        } else {
            menu.addItem(action("Allow Accessibility…", #selector(openAccessibility)))
        }

        let regs = hotkeys.registrations.values
        let failed = regs.filter { !$0.ok }
        menu.addItem(info("Shortcuts: \(regs.count - failed.count) active" + (failed.isEmpty ? "" : ", \(failed.count) taken by another app")))
        if !failed.isEmpty {
            for r in failed { menu.addItem(info("    ✕ \(r.shortcut)")) }
        }
        for e in configErrors + bindingErrors { menu.addItem(info("Config: \(e)")) }
        menu.addItem(info("Tracking \(engine.windows.count) windows in \(engine.apps.count) apps · \(displays.displays.count) displays"))
        if autoFocus.tapFailed { menu.addItem(info("Mouse listener refused by macOS: auto focus is off")) }
        if config.dragToSnap { dragSnap.refreshPermission() }          // Input Monitoring allowed since: start the listener now
        if config.dragToSnap, dragSnap.tapFailed { menu.addItem(info("Mouse listener refused by macOS: drag to snap is off (allow Monarch in Input Monitoring)")) }
        if !WindowFocuser.usesPrivateAPI { menu.addItem(info("Single-window focus unavailable: using app activation")) }
        let g = config.gestures ?? GestureConfig()
        gestures.refreshConflicts()
        let gTitle: String
        if gestures.incompatible { gTitle = "Gestures: off (touch data changed in this macOS)" }
        else if !MultitouchBridge.isAvailable { gTitle = "Gestures: unavailable" }
        else if gestures.isRunning {
            gTitle = String(format: "Gestures: %d trackpad%@ · %@ · 3f %.2f · 4f %.2f · ratio %.1f", gestures.deviceCount,
                            gestures.deviceCount == 1 ? "" : "s", g.trigger.rawValue, g.threeFinger, g.fourFinger, g.ratio)
        } else { gTitle = "Gestures: off" }
        let gItem = NSMenuItem(title: gTitle, action: nil, keyEquivalent: "")
        let gMenu = NSMenu()
        gMenu.addItem(info("Dock: " + gestures.dock.describe + (gestures.dock.isWatching ? "" : " (not watching)")))
        if !gestures.conflicts.isEmpty {
            gMenu.addItem(.separator())
            gMenu.addItem(info("macOS gestures on the same swipes (Monarch leaves these alone):"))
            for c in gestures.conflicts { gMenu.addItem(info("    ⚠︎ " + c)) }
            gMenu.addItem(action("Open Trackpad Settings…", #selector(openTrackpadSettings)))
        }
        gMenu.addItem(.separator())
        if gestures.log.isEmpty { gMenu.addItem(info("No swipes yet")) }
        for l in gestures.log.reversed() { gMenu.addItem(info(l)) }
        gItem.submenu = gMenu
        menu.addItem(gItem)
        if !gestures.conflicts.isEmpty { menu.addItem(info("    ⚠︎ \(gestures.conflicts.count) macOS gesture conflict\(gestures.conflicts.count == 1 ? "" : "s"): see Gestures")) }

        menu.addItem(.separator())
        brightnessMenu.add(to: menu)

        menu.addItem(.separator())
        let perfItem = NSMenuItem(title: "Performance", action: nil, keyEquivalent: "")
        let perfMenu = NSMenu()
        perfMenu.addItem(info(String(format: "Memory %.1f MB · CPU time %.2f s since launch",
                                     PerformanceMonitor.memoryMB(), PerformanceMonitor.cpuSeconds())))
        let lines = perf.report()
        if lines.isEmpty { perfMenu.addItem(info("No actions yet: try ⌥ A")) }
        for l in lines { perfMenu.addItem(info(l)) }
        perfMenu.addItem(.separator())
        perfMenu.addItem(action("Copy Report", #selector(copyReport)))
        perfItem.submenu = perfMenu
        menu.addItem(perfItem)
        menu.addItem(action("Save Diagnostics Report…", #selector(saveDiagnostics)))
        menu.addItem(action("Open Log Folder", #selector(openLogFolder)))

        menu.addItem(.separator())
        let cross = action("Cross-Screen Focus  ⌃⌥M", #selector(toggleCross))
        cross.state = config.crossScreenFocus ? .on : .off
        menu.addItem(cross)
        let hover = action("Same-App Hover Focus  ⌃⌥H", #selector(toggleHover))
        hover.state = config.sameAppHover ? .on : .off
        menu.addItem(hover)
        let toggle = action("Shortcuts Enabled (off = pause Monarch)", #selector(toggleSnapping))
        toggle.state = config.snappingEnabled ? .on : .off
        menu.addItem(toggle)
        let agent = Self.loginAgent
        let login = action("Launch at Login (restarts after a crash)", #selector(toggleLogin))
        login.state = agent.status == .enabled ? .on : agent.status == .requiresApproval ? .mixed : .off
        menu.addItem(login)
        if agent.status == .requiresApproval {
            menu.addItem(action("    Allow Monarch in Login Items…", #selector(openLoginItems)))
        }
        menu.addItem(screenshotMenuItem())
        menu.addItem(action("Settings…", #selector(openSettings), key: ","))
        menu.addItem(action("Shortcuts…", #selector(openShortcuts)))
        menu.addItem(action("Open Configuration File", #selector(openConfig)))
        menu.addItem(action("Reload Configuration", #selector(reloadConfig)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Monarch", #selector(NSApplication.terminate(_:)), key: "q"))
    }

    // MARK: Screenshots

    private var screenshotSettings: ScreenshotSettings {
        var s = ScreenshotSettings()
        s.folder = URL(fileURLWithPath: config.screenshotFolderPath, isDirectory: true)
        s.format = config.screenshotFormat
        s.showThumbnail = config.screenshotThumbnail
        s.copyOnSelect = config.screenshotCopyOnSelect
        return s
    }

    /// "Screenshot ▸" with every capture mode and its key.
    private func screenshotMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Screenshot", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let modes: [(Action, String)] = [
            (.screenshotRegion, "Capture Region or Window"), (.screenshotWindow, "Capture Window"),
            (.screenshotScreen, "Capture Screen to Clipboard"), (.screenshotText, "Copy Text from Screen"),
            (.screenshotScroll, "Scrolling Capture"), (.screenshotPin, "Pin a Region"),
        ]
        for (a, title) in modes {
            let key = hotkeys.registrations[a].flatMap { $0.ok ? $0.shortcut.description : nil }
            let i = action(title + (key.map { "  " + $0 } ?? ""), #selector(captureFromMenu(_:)))
            i.representedObject = a.rawValue
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(action("Close All Pinned Shots", #selector(closePinnedShots)))
        sub.addItem(action("Open Screenshots Folder", #selector(openScreenshotFolder)))
        if !CGPreflightScreenCaptureAccess() {
            sub.addItem(.separator())
            sub.addItem(action("Allow Screen Recording…", #selector(allowScreenRecording)))
        }
        item.submenu = sub
        return item
    }

    @objc private func captureFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let a = Action(rawValue: raw), let mode = CaptureMode(action: a) else { return }
        // After the menu has closed, so it isn't in the frozen picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [unowned self] in screenshots.perform(mode) }
    }

    @objc private func closePinnedShots() { screenshots.closeAllPins() }

    @objc private func openScreenshotFolder() {
        let url = URL(fileURLWithPath: config.screenshotFolderPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    @objc private func allowScreenRecording() {
        if !CGRequestScreenCaptureAccess(),
           let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(u)
        }
    }

    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func action(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = sel == #selector(NSApplication.terminate(_:)) ? NSApp : self
        return i
    }

    @objc private func openAccessibility() { permissions.openSettings() }

    @objc private func toggleSnapping() {
        config.snappingEnabled.toggle()
        saveSetting(["snappingEnabled": config.snappingEnabled])
        applyBindings()
    }

    /// Writes only these settings into config.jsonc, leaving the rest of the file (including
    /// edits not reloaded yet) as it is. A file that can't be read or parsed is never written.
    private func saveSetting(_ changes: [String: Bool]) {
        guard configWritable, ConfigurationStore.update(changes) else {
            Log.error(.config, "setting not saved (config.jsonc unreadable or broken): \(changes)")
            toast.show("Not saved: config.jsonc can't be read (fix it and press ⌃⌥⇧ R)", seconds: 2.5)
            return
        }
    }

    @objc private func toggleCross() { autoFocus.perform(.toggleCrossScreenFocus, eventTime: PerformanceMonitor.now()) }
    @objc private func toggleHover() { autoFocus.perform(.toggleSameAppHover, eventTime: PerformanceMonitor.now()) }

    /// Login item + crash restart: a launch agent inside the bundle (KeepAlive on a crash only).
    private static let loginAgent = SMAppService.agent(plistName: monarchAgentLabel + ".plist")

    @objc private func toggleLogin() {
        agentRepairStopped = true                       // the user decides from here on
        do {
            if Self.loginAgent.status == .enabled || Self.loginAgent.status == .requiresApproval {
                try Self.loginAgent.unregister()
                Self.repairPending = false
                Log.notice(.app, "login agent: turned off")
            } else {
                try Self.loginAgent.register()
                Self.repairPending = false
                Log.notice(.app, "login agent: turned on (\(Self.agentStatus))")
                if Self.loginAgent.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            Log.error(.app, "login agent: couldn't change Launch at Login: \(error.localizedDescription)")
            let a = NSAlert()
            a.messageText = "Couldn't change Launch at Login"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    /// True if `pid` is another live process running this app's executable.
    nonisolated static func isAnotherCopy(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid(), kill(pid, 0) == 0 else { return false }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0, let mine = Bundle.main.executableURL else { return false }
        let theirs = URL(fileURLWithPath: String(cBuffer: buf)).resolvingSymlinksInPath().path
        return theirs == mine.resolvingSymlinksInPath().path
    }

    @objc private func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    /// Keeps the login agent working:
    /// - the old plain login item becomes the agent (same intent: start at login), once;
    /// - started by hand while the agent is enabled (so the agent's copy isn't running: after
    ///   Quit, or after a rebuild, which launchd refuses to start until it's registered again):
    ///   register again. The agent's copy then starts from this bundle and takes over (main.swift),
    ///   so crash restarts are back in effect.
    ///
    /// A repair unregisters the agent and registers it again a second later; a quit in between
    /// (a rebuild's restart) used to leave it off for good. `repairPending` marks that second, so
    /// the next copy started by hand (and build-app.sh) finishes the repair. Only that: an agent
    /// the user switched off (here or in Login Items) stays off.
    private func migrateLoginItem() {
        UserDefaults.standard.removeObject(forKey: "launchAtLogin")      // kept for a day by 6510150
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
            Self.registerAgent("old login item moved to the agent")
            return
        }
        let status = Self.loginAgent.status
        let fromAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == monarchAgentLabel
        if fromAgent { Self.repairPending = false; return }
        if status == .enabled { reregisterAgent(attempt: 0) }
        else if Self.repairPending, status == .notRegistered {
            Log.notice(.app, "login agent: the last repair was cut off between unregister and register; finishing it")
            reregisterAgent(attempt: 0)
        }
    }

    /// True from a repair's unregister until its register: if Monarch quits in between, the next
    /// copy registers the agent again (build-app.sh reads it too).
    private static var repairPending: Bool {
        get { UserDefaults.standard.bool(forKey: "loginRepairPending") }
        set { UserDefaults.standard.set(newValue, forKey: "loginRepairPending") }
    }

    private static var agentStatus: String {
        switch loginAgent.status {
        case .notRegistered: "not registered"
        case .enabled: "enabled"
        case .requiresApproval: "waiting for approval in Login Items"
        case .notFound: "not found"
        @unknown default: "status \(loginAgent.status.rawValue)"
        }
    }

    private static func registerAgent(_ why: String) {
        do { try loginAgent.register(); repairPending = false; Log.info(.app, "login agent: registered (\(why)): \(agentStatus)") }
        catch { Log.error(.app, "login agent: register failed (\(why)): \(error.localizedDescription)") }
    }

    /// Right after a rebuild launchd can still refuse the new code (EX_CONFIG) for up to a
    /// minute or so. If the agent's copy hasn't taken over (this copy would have quit on its
    /// handover), try again, further apart each time. This copy keeps running meanwhile.
    private func reregisterAgent(attempt: Int) {
        let delays: [Double] = [6, 15, 30, 60, 90]
        guard attempt <= delays.count, !agentRepairStopped else { return }
        if Self.loginAgent.status != .notRegistered {
            Self.repairPending = true
            do { try Self.loginAgent.unregister() }
            catch { Log.error(.app, "login agent: unregister failed (repair \(attempt)): \(error.localizedDescription)") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            // Not if the user turned Launch at Login off in this second.
            guard self?.agentRepairStopped == false else { Self.repairPending = false; return }
            Self.registerAgent("repair \(attempt)")
        }
        guard attempt < delays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            self?.reregisterAgent(attempt: attempt + 1)      // still here: the agent didn't start
        }
    }

    /// In the app set for .jsonc files, or TextEdit when there's none (a fresh Mac has no app
    /// for .jsonc, and opening would then do nothing).
    @objc private func openConfig() {
        let url = ConfigurationStore.url
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil { NSWorkspace.shared.open(url); return }
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func openShortcuts() { shortcutsWindow.show() }

    // MARK: Settings window

    func settingsApply(_ changes: [String: Any]) -> String? {
        guard ConfigurationStore.update(changes) else {
            Log.error(.config, "settings window: not saved (config.jsonc unreadable or broken): \(changes.keys.sorted())")
            return "Not saved: config.jsonc can't be read or has an error. Fix it, then press Reload."
        }
        return applyFile(quiet: true)
    }

    func settingsReload() -> String? { applyFile(quiet: false) }

    func settingsPauseShortcuts(_ paused: Bool) {
        if paused { hotkeys.suspend() } else { applyBindings() }
    }

    func settingsOpenShortcuts() { shortcutsWindow.show() }

    /// Applies config.jsonc as reload() does; a notice when it was rejected.
    private func applyFile(quiet: Bool) -> String? {
        reload(quiet: quiet)
        return configErrors.first.map { "Saved, but not applied: \($0)" }
    }

    var settingsLoginEnabled: Bool { Self.loginAgent.status == .enabled }
    func settingsToggleLogin() { toggleLogin() }
    func settingsOpenConfig() { openConfig() }

    @objc private func reloadConfig() { reload() }

    /// ⌃⌥⇧ R / the menu: re-reads config.jsonc and applies it only if it's valid. A file that
    /// doesn't parse, or has a bad shortcut, an unknown action, one key bound twice or a value
    /// out of range, keeps the current settings; the problems are listed in the menu.
    private func reload(quiet: Bool = false) {
        let (c, err) = ConfigurationStore.load()
        let problems = err.map { [$0] } ?? c.validate()
        if !problems.isEmpty {
            configErrors = problems
            Log.error(.config, "reload rejected: \(problems.joined(separator: "; "))")
            let first = problems[0]
            toast.show("config.jsonc not applied: \(first)" + (problems.count > 1 ? " (+\(problems.count - 1) more in the menu)" : ""), seconds: 3)
            return
        }
        config = c
        configErrors = []
        configWritable = true
        if config.gestures == nil { config.gestures = GestureConfig() }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Float(config.axTimeout))
        applyBindings()
        Log.notice(.config, "config reloaded")
        if !quiet { toast.show("Config reloaded") }
    }

    // MARK: Help, gesture status

    private func showHelp() {
        var bindings: [Action: Shortcut] = [:]
        for (a, r) in hotkeys.registrations where r.ok { bindings[a] = r.shortcut }
        let g = (config.gestures?.enabled ?? false) && gestures.isRunning
        var sections = HelpSheet.sections(bindings: bindings, states: .init(cross: config.crossScreenFocus, hover: config.sameAppHover), gestures: g,
                                         dockAppExpose: config.gestures?.appExpose == .dock,
                                         alsoLeftGrid: hotkeys.extraRegistrations.contains { $0.ok })
        let apps = config.resolvedAppShortcuts().filter { item in hotkeys.appRegistrations.contains { $0.key == item.key && $0.ok } }
        if !apps.isEmpty {
            sections.append(.init(title: "Apps", rows: apps.map { item in
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.app)?
                    .deletingPathExtension().lastPathComponent ?? item.app
                return .init(keys: item.shortcut.description, text: "Open \(name)")
            }))
        }
        let (l, r) = HelpSheet.columns(sections)
        let n = displays.displays.count
        sheet.toggle(kind: "help", title: "Window shortcuts · \(n) screen\(n == 1 ? "" : "s")   (\(bindings[.showHelp].map { "\($0) " } ?? "")or click to close)", left: l, right: r)
    }

    private func showGestureStatus() {
        typealias S = HelpSheet.Section
        typealias R = HelpSheet.Row
        let g = config.gestures ?? GestureConfig()
        gestures.refreshConflicts()
        let state = gestures.incompatible ? "off: touch data changed in this macOS"
            : !MultitouchBridge.isAvailable ? "unavailable" : gestures.isRunning ? "on · \(gestures.deviceCount) trackpad(s)" : "off"
        var left = [S(title: "Gestures", rows: [
            R(keys: "State", text: state),
            R(keys: "Trigger", text: g.trigger == .swipe ? "swipe (4 fingers act mid-swipe)" : "lift (act when fingers lift)"),
            R(keys: "3 fingers", text: String(format: "%.3f of the trackpad", g.threeFinger)),
            R(keys: "4 fingers", text: String(format: "%.3f of the trackpad", g.fourFinger)),
            R(keys: "Ratio", text: String(format: "%.2f (lock needs ≥ %.1f)", g.ratio, GestureRecognizer.minimumLockRatio)),
            R(keys: "Lock", text: String(format: "%.3f", g.lockDistance)),
            R(keys: "Thumb", text: !g.thumbRejection ? "counted (thumbRejection off)"
                : g.thumbArea == .anywhere ? "resting thumb ignored anywhere"
                : "resting thumb ignored in \(g.thumbArea == .both ? "left and right" : g.thumbArea.rawValue) \(Int((g.thumbAreaWidth * 100).rounded()))%"
                    + (g.thumbCorner > 0 && !g.effectiveThumbCorners.isEmpty
                       ? ", always in " + GestureConfig.Corner.allCases.filter(g.effectiveThumbCorners.contains).map(\.rawValue).joined(separator: ", ") : "")),
            R(keys: "Scroll", text: !g.blockScroll ? "not blocked (blockScroll off)" : ScrollBlocker.isInstalled ? "blocked during swipes" : "not blocked (couldn't install the scroll tap)"),
            R(keys: "Overview", text: String(format: "full at %.2f travel", g.overviewTravel)),
            R(keys: "Click guard", text: String(format: "%.2f s", g.clickGuard)),
            R(keys: "Dock", text: gestures.dock.describe + (gestures.dock.isWatching ? "" : " (not watching)"))])]
        if !gestures.conflicts.isEmpty {
            left.append(S(title: "macOS gestures on the same swipes", rows: gestures.conflicts.map { R(keys: "⚠︎", text: $0) }))
        }
        let log = gestures.log.reversed().map { line -> R in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return R(keys: parts.first ?? "", text: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
        }
        let right = [S(title: "Recent swipes (newest first)", rows: log.isEmpty ? [R(keys: "—", text: "No swipes yet")] : log)]
        sheet.toggle(kind: "gestures", title: "Gesture status   (⌃⌥⇧ G or click to close · edit [gestures] in config.jsonc to tune)", left: left, right: right)
    }

    @objc private func openTrackpadSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    @objc private func openLogFolder() {
        try? FileManager.default.createDirectory(at: Log.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Log.folder)
    }

    /// One text file with everything an issue report needs (no window titles), saved in the log
    /// folder and shown in Finder.
    @objc private func saveDiagnostics() {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = Log.folder.appendingPathComponent("Monarch-report-\(f.string(from: Date())).txt")
        let text = diagnosticsReport()
        try? FileManager.default.createDirectory(at: Log.folder, withIntermediateDirectories: true)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            Log.info(.app, "diagnostics report saved: \(url.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            toast.show("Couldn't save the report: copied to the clipboard instead", seconds: 2.5)
        }
    }

    private func diagnosticsReport() -> String {
        var r: [String] = ["# Monarch diagnostics report", Self.versionLine]
        func section(_ t: String) { r.append(""); r.append("## " + t) }

        section("System")
        var size = 0; sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1)); sysctlbyname("hw.model", &model, &size, nil, 0)
        r.append("Model: \(String(cBuffer: model)) · uptime \(Int(ProcessInfo.processInfo.systemUptime / 60)) min")
        r.append(String(format: "Monarch: memory %.1f MB · CPU %.2f s · %d windows, %d apps",
                        PerformanceMonitor.memoryMB(), PerformanceMonitor.cpuSeconds(), engine.windows.count, engine.apps.count))
        r.append("Accessibility: \(permissions.isTrusted ? "allowed" : "NOT allowed")")
        r.append("Login agent: \(Self.loginAgent.status == .enabled ? "on" : "off") · this copy: \(ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == monarchAgentLabel ? "login agent" : "started by hand")")
        r.append("macOS ⌘Tab on: \(SystemSwitcher.systemEnabled ? "yes" : "no")")

        section("Displays")
        for d in displays.displays {
            r.append("\(d.name)\(d.isBuiltin ? " (built-in)" : ""): \(Int(d.frame.width))×\(Int(d.frame.height)) at \(Int(d.frame.minX)),\(Int(d.frame.minY)) · workspace \(workspaces.state.activeWorkspace(d.uuid))")
        }

        section("Configuration")
        r.append("Monarch enabled: \(config.snappingEnabled) · cross-screen focus: \(config.crossScreenFocus) · same-app hover: \(config.sameAppHover) · axTimeout \(config.axTimeout)")
        let problems = configErrors + bindingErrors
        r.append(problems.isEmpty ? "No config problems" : "Problems: " + problems.joined(separator: "; "))
        let failed = hotkeys.registrations.filter { !$0.value.ok }.map { "\($0.key.rawValue) (\($0.value.shortcut))" }.sorted()
        r.append("Shortcuts: \(hotkeys.registrations.count) registered" + (failed.isEmpty ? "" : ", failed: " + failed.joined(separator: ", ")))
        if let g = config.gestures, let data = try? JSONEncoder().encode(g), let s = String(data: data, encoding: .utf8) { r.append("Gestures: \(s)") }

        section("Gestures")
        r.append("Running: \(gestures.isRunning) · trackpads: \(gestures.deviceCount) · scroll guard: \(ScrollBlocker.isInstalled ? "ready" : "off")")
        if !gestures.conflicts.isEmpty { r.append("macOS gesture conflicts: " + gestures.conflicts.joined(separator: "; ")) }

        section("Workspaces")
        r.append("Active: \(workspaces.isActive) · parked windows: \(workspaces.state.hidden.count)")
        for d in displays.displays {
            let n = workspaces.state.hidden.values.filter { $0.scr == d.uuid }.count
            r.append("\(d.name): showing \(workspaces.state.activeWorkspace(d.uuid)), used \(workspaces.state.used(on: d.uuid).sorted()), \(n) parked")
        }

        section("Performance (ms: last, median, worst)")
        r += perf.report()

        section("Recent log (\(Log.fileURL.path))")
        r += Log.recent()
        return r.joined(separator: "\n") + "\n"
    }

    @objc private func copyReport() {
        var lines = [String(format: "Monarch · memory %.1f MB · CPU %.2f s · %d windows, %d apps",
                            PerformanceMonitor.memoryMB(), PerformanceMonitor.cpuSeconds(),
                            engine.windows.count, engine.apps.count)]
        lines += perf.report()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
