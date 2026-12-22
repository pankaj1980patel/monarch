import AppKit
import MonarchCore
import MonarchKit

/// Brightness on the Touch Bar: a ☀ button in the Control Strip (the right end, always shown,
/// whatever app is in front) opens a slider per display and the Auto toggle, the same as the
/// menu's.
///
/// An app's own Touch Bar shows only while it's frontmost, which a menu-bar app never is. The
/// Control Strip button and the "system modal" bar it opens are private macOS calls (DFRFoundation
/// and NSTouchBar's system-modal methods), looked up at run time: if one is missing, this simply
/// stays off. Nothing runs while the bar is closed; the sliders follow the levels only while open.
@MainActor
public final class BrightnessTouchBar: NSObject, NSTouchBarDelegate {
    private let brightness: BrightnessController
    private static let trayID = NSTouchBarItem.Identifier("dev.monarch.brightness.tray")
    private static let autoID = NSTouchBarItem.Identifier("dev.monarch.brightness.auto")
    private static let sliderPrefix = "dev.monarch.brightness.slider."

    private var trayItem: NSCustomTouchBarItem?
    private var bar: NSTouchBar?
    private var sliders: [String: NSSliderTouchBarItem] = [:]      // by display UUID
    private var autoButton: NSButton?
    /// The UUIDs the open bar was built for: a display change rebuilds it.
    private var builtFor: [String] = []
    /// A slider the finger is on: it isn't moved back by `refresh` meanwhile.
    private var touching: (uuid: String, until: Date)?
    public private(set) var isInstalled = false

    // Private entry points.
    private typealias SetPresence = @convention(c) (CFString, Bool) -> Void
    private typealias ShowsCloseBox = @convention(c) (Bool) -> Void
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)
    private static let setPresence = dfr.flatMap { dlsym($0, "DFRElementSetControlStripPresenceForIdentifier") }.map { unsafeBitCast($0, to: SetPresence.self) }
    private static let showsCloseBox = dfr.flatMap { dlsym($0, "DFRSystemModalShowsCloseBoxWhenFrontMost") }.map { unsafeBitCast($0, to: ShowsCloseBox.self) }
    private static let addTray = NSSelectorFromString("addSystemTrayItem:")
    private static let removeTray = NSSelectorFromString("removeSystemTrayItem:")
    private static let present = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
    private static let dismiss = NSSelectorFromString("dismissSystemModalTouchBar:")

    static var isAvailable: Bool {
        let bar: AnyObject = NSTouchBar.self, item: AnyObject = NSTouchBarItem.self
        return setPresence != nil && bar.responds(to: present) && bar.responds(to: dismiss)
            && item.responds(to: addTray) && item.responds(to: removeTray)
    }

    public init(brightness: BrightnessController) {
        self.brightness = brightness
        super.init()
    }

    /// Puts the ☀ button in the Control Strip.
    public func install() {
        guard !isInstalled, Self.isAvailable, let setPresence = Self.setPresence else { return }
        let item = NSCustomTouchBarItem(identifier: Self.trayID)
        let button = NSButton(image: Self.symbol("sun.max.fill"), target: self, action: #selector(openBar))
        button.setAccessibilityLabel("Display brightness")
        item.view = button
        trayItem = item
        _ = (NSTouchBarItem.self as AnyObject).perform(Self.addTray, with: item)
        setPresence(Self.trayID.rawValue as CFString, true)
        isInstalled = true
        Log.info(.displays, "brightness: Touch Bar button added")
    }

    /// Takes the button (and an open bar) away: Monarch quitting, or the setting turned off.
    public func uninstall() {
        guard isInstalled else { return }
        closeBar()
        Self.setPresence?(Self.trayID.rawValue as CFString, false)
        if let trayItem { _ = (NSTouchBarItem.self as AnyObject).perform(Self.removeTray, with: trayItem) }
        trayItem = nil
        isInstalled = false
    }

    /// Levels or displays changed: an open bar follows (a display change rebuilds it).
    public func refresh() {
        guard let bar else { return }
        let uuids = brightness.screens.map(\.uuid)
        if uuids != builtFor {
            builtFor = uuids
            sliders = [:]
            bar.defaultItemIdentifiers = identifiers()
            return
        }
        for s in brightness.screens {
            if let t = touching, t.uuid == s.uuid, t.until > Date() { continue }
            sliders[s.uuid]?.slider.doubleValue = s.level
        }
        autoButton?.state = brightness.isAuto ? .on : .off
    }

    // MARK: The bar

    @objc private func openBar() {
        closeBar()                                  // never two bars on top of each other
        brightness.refreshNativeLevels()
        let b = NSTouchBar()
        b.delegate = self
        builtFor = brightness.screens.map(\.uuid)
        sliders = [:]
        b.defaultItemIdentifiers = identifiers()
        bar = b
        Self.showsCloseBox?(true)
        _ = (NSTouchBar.self as AnyObject).perform(Self.present, with: b, with: Self.trayID.rawValue as NSString)
    }

    private func closeBar() {
        if let bar { _ = (NSTouchBar.self as AnyObject).perform(Self.dismiss, with: bar) }
        bar = nil
        sliders = [:]
        autoButton = nil
    }

    private func identifiers() -> [NSTouchBarItem.Identifier] {
        brightness.screens.map { NSTouchBarItem.Identifier(Self.sliderPrefix + $0.uuid) } + [.fixedSpaceSmall, Self.autoID]
    }

    public func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if id == Self.autoID {
            let item = NSCustomTouchBarItem(identifier: id)
            let b = NSButton(title: "Auto", target: self, action: #selector(toggleAuto(_:)))
            b.setButtonType(.pushOnPushOff)
            b.bezelColor = .systemBlue
            b.state = brightness.isAuto ? .on : .off
            b.isEnabled = brightness.autoSource != nil
            b.setAccessibilityLabel("Auto brightness: follow the Mac")
            autoButton = b
            item.view = b
            return item
        }
        guard id.rawValue.hasPrefix(Self.sliderPrefix) else { return nil }
        let uuid = String(id.rawValue.dropFirst(Self.sliderPrefix.count))
        guard let s = brightness.screens.first(where: { $0.uuid == uuid }) else { return nil }
        let item = NSSliderTouchBarItem(identifier: id)
        item.label = Self.label(for: s, among: brightness.screens)
        item.slider.minValue = 0
        item.slider.maxValue = 1
        item.slider.doubleValue = s.level
        item.slider.isContinuous = true
        item.minimumValueAccessory = NSSliderAccessory(image: Self.symbol("sun.min"))
        item.maximumValueAccessory = NSSliderAccessory(image: Self.symbol("sun.max"))
        item.minimumSliderWidth = 120
        item.maximumSliderWidth = 260
        item.target = self
        item.action = #selector(slid(_:))
        item.customizationLabel = "\(s.name) brightness"
        sliders[uuid] = item
        return item
    }

    @objc private func slid(_ sender: NSSliderTouchBarItem) {
        let uuid = String(sender.identifier.rawValue.dropFirst(Self.sliderPrefix.count))
        touching = (uuid, Date().addingTimeInterval(0.6))
        brightness.setLevel(sender.slider.doubleValue, for: uuid)
    }

    @objc private func toggleAuto(_ sender: NSButton) {
        brightness.setAuto(sender.state == .on)
    }

    /// "Mac" for the built-in screen, else the display's name, short enough for the bar.
    /// Two monitors of the same model get "LG ULTRAGEAR 1" and "… 2".
    static func label(for s: BrightnessController.Screen, among all: [BrightnessController.Screen]) -> String {
        let same = all.filter { shortName($0) == shortName(s) }
        guard same.count > 1, let i = same.firstIndex(where: { $0.uuid == s.uuid }) else { return shortName(s) }
        return shortName(s) + " \(i + 1)"
    }

    static func shortName(_ s: BrightnessController.Screen) -> String {
        if s.isBuiltin { return "Mac" }
        return s.name.count > 14 ? String(s.name.prefix(13)) + "…" : s.name
    }

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    }
}
