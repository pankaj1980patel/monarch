import CoreGraphics
import Foundation
import Synchronization
import MonarchKit

/// An event tap that runs on a thread of its own, so a busy main thread never delays the events
/// it filters. One place for what every tap here needs: creating it on that thread and waiting
/// until it exists (or failed), switching it on and off, turning it back on when macOS disables
/// it after a timeout, and tearing it down.
///
/// The tap is created switched off; `setEnabled` turns it on.
final class EventTapThread: @unchecked Sendable {
    /// Sees one event on the tap thread. Return the event to pass it on (it may have been
    /// changed), nil to drop it (default taps only).
    typealias Handler = @Sendable (CGEventType, CGEvent) -> CGEvent?

    /// CF objects aren't Sendable; the port and its run loop are only used through this box.
    private struct Port: @unchecked Sendable { let port: CFMachPort; let loop: CFRunLoop }

    private let name: String
    private let mask: CGEventMask
    private let place: CGEventTapPlacement
    private let options: CGEventTapOptions
    private let keepEnabled: @Sendable () -> Bool
    private let handler: Handler
    private let state = Mutex<Port?>(nil)

    /// `keepEnabled` says whether a tap macOS just disabled (it was too slow, or the user did
    /// something) should be switched on again.
    init(name: String, events: [CGEventType], place: CGEventTapPlacement = .tailAppendEventTap,
         options: CGEventTapOptions = .listenOnly, keepEnabled: @escaping @Sendable () -> Bool, handler: @escaping Handler) {
        self.name = name
        self.mask = events.reduce(0) { $0 | CGEventMask(1) << $1.rawValue }
        self.place = place
        self.options = options
        self.keepEnabled = keepEnabled
        self.handler = handler
    }

    /// The port is copied out of the lock before any call into CoreGraphics: those can wait on
    /// the tap thread, which may itself be waiting for this lock.
    private var port: Port? { state.withLock { $0 } }

    /// True once `start` has made the tap (until `stop`).
    var isRunning: Bool { port != nil }
    var isEnabled: Bool { port.map { CGEvent.tapIsEnabled(tap: $0.port) } ?? false }

    /// Creates the tap and its thread, and returns once the tap exists. False if macOS refused
    /// it (Accessibility / Input Monitoring not allowed yet): calling again tries again.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [self] in
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: place, options: options, eventsOfInterest: mask,
                                              callback: Self.callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                ready.signal()
                return
            }
            guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
                CFMachPortInvalidate(tap)
                ready.signal()
                return
            }
            CGEvent.tapEnable(tap: tap, enable: false)
            let loop = CFRunLoopGetCurrent()!
            CFRunLoopAddSource(loop, source, .commonModes)
            state.withLock { $0 = Port(port: tap, loop: loop) }
            ready.signal()
            CFRunLoopRun()
        }
        t.name = name
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        return isRunning
    }

    func setEnabled(_ on: Bool) {
        guard let p = port else { return }
        CGEvent.tapEnable(tap: p.port, enable: on)
    }

    /// For callers that must never wait (the touch thread): the switch happens on the tap
    /// thread, in order with earlier calls.
    func setEnabledAsync(_ on: Bool) {
        guard let p = port else { return }
        CFRunLoopPerformBlock(p.loop, CFRunLoopMode.commonModes.rawValue) { CGEvent.tapEnable(tap: p.port, enable: on) }
        CFRunLoopWakeUp(p.loop)
    }

    /// Switches the tap off, invalidates the port and ends the thread's run loop.
    func stop() {
        let p = state.withLock { p -> Port? in defer { p = nil }; return p }
        guard let p else { return }
        CGEvent.tapEnable(tap: p.port, enable: false)
        CFMachPortInvalidate(p.port)
        // Queued on the loop as well: a stop between start's signal and CFRunLoopRun would
        // otherwise hit a loop not yet running and be lost, leaving the thread up for good.
        let loop = p.loop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
        CFRunLoopStop(loop)
        CFRunLoopWakeUp(loop)
    }

    private static let callback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let me = Unmanaged<EventTapThread>.fromOpaque(refcon).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if me.keepEnabled(), let p = me.port { CGEvent.tapEnable(tap: p.port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        return me.handler(type, event).map { Unmanaged.passUnretained($0) }
    }
}
