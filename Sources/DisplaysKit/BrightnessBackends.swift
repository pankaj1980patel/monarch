import CoreGraphics
import Foundation
import IOKit
import MonarchCore
import Synchronization
import MonarchKit

// The three ways to change a display's brightness (see BrightnessMethod). All private macOS
// entry points are looked up at run time: missing ones (another macOS, an Intel Mac) turn the
// method off instead of stopping Monarch from starting.

/// macOS's own brightness: the built-in screen and Apple displays (DisplayServices).
enum NativeBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool

    private nonisolated(unsafe) static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getFn = lib.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setFn = lib.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }
    private static let canFn = lib.flatMap { dlsym($0, "DisplayServicesCanChangeBrightness") }.map { unsafeBitCast($0, to: Can.self) }

    /// True when macOS itself can change this display's brightness.
    static func supports(_ id: CGDirectDisplayID) -> Bool {
        guard setFn != nil, get(id) != nil else { return false }
        return canFn?(id) ?? true
    }

    static func get(_ id: CGDirectDisplayID) -> Double? {
        guard let getFn else { return nil }
        var v: Float = -1
        guard getFn(id, &v) == 0, v.isFinite, v >= 0 else { return nil }
        return Double(min(v, 1))
    }

    @discardableResult
    static func set(_ id: CGDirectDisplayID, _ level: Double) -> Bool {
        setFn?(id, Float(Brightness.clamp(level))) == 0
    }
}

/// One external monitor's DDC/CI channel (Apple silicon: IOAVService on its DCPAVServiceProxy).
final class DDCChannel: @unchecked Sendable {     // the service is used on DDCBus.queue only
    let service: CFTypeRef
    /// The framebuffer's IORegistry path: what CoreDisplay calls the display's IODisplayLocation.
    let location: String
    init(service: CFTypeRef, location: String) { self.service = service; self.location = location }
}

enum DDCBus {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IO = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias Info = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private nonisolated(unsafe) static let me = dlopen(nil, RTLD_LAZY)
    private static let create = dlsym(me, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: Create.self) }
    private static let write = dlsym(me, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: IO.self) }
    private static let read = dlsym(me, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: IO.self) }
    private nonisolated(unsafe) static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
    private static let info = coreDisplay.flatMap { dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary") }.map { unsafeBitCast($0, to: Info.self) }

    /// Every DDC transfer goes through this one queue: the bus is slow (tens of ms a packet) and
    /// two transfers at once garble each other.
    static let queue = DispatchQueue(label: "dev.monarch.ddc", qos: .userInitiated)

    static var isAvailable: Bool { create != nil && write != nil && read != nil && info != nil }

    /// The DDC channels of the external displays, by display id. Walks the IORegistry the way
    /// MonitorControl does: each external DCPAVServiceProxy comes right after its framebuffer
    /// (AppleCLCD2 / IOMobileFramebufferShim), whose path is the display's IODisplayLocation.
    static func channels(for ids: [CGDirectDisplayID]) -> [CGDirectDisplayID: DDCChannel] {
        guard isAvailable, let create, let info else { return [:] }
        var found: [DDCChannel] = []
        var it: io_iterator_t = 0
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(it) }
        var framebuffer = ""
        var name = [CChar](repeating: 0, count: 128)
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            guard IORegistryEntryGetName(e, &name) == KERN_SUCCESS else { continue }
            let n = String(cBuffer: name)
            if n == "AppleCLCD2" || n == "IOMobileFramebufferShim" {
                var path = [CChar](repeating: 0, count: 1024)
                framebuffer = IORegistryEntryGetPath(e, kIOServicePlane, &path) == KERN_SUCCESS ? String(cBuffer: path) : ""
            } else if n == "DCPAVServiceProxy", !framebuffer.isEmpty {
                let loc = IORegistryEntryCreateCFProperty(e, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                if loc == "External", let s = create(kCFAllocatorDefault, e)?.takeRetainedValue() {
                    found.append(DDCChannel(service: s, location: framebuffer))
                }
                framebuffer = ""
            }
        }
        var out: [CGDirectDisplayID: DDCChannel] = [:]
        for id in ids {
            guard let d = info(id)?.takeRetainedValue() as NSDictionary?,
                  let loc = d["IODisplayLocation"] as? String,
                  let ch = found.first(where: { $0.location == loc }) else { continue }
            out[id] = ch
        }
        return out
    }

    /// Reads VCP `code`: nil when the monitor doesn't answer (DDC off in its menu, an adapter or
    /// dock that doesn't pass DDC through). Call on `queue`. A bus that doesn't answer makes the
    /// read wait ~6 s before failing (measured on an M2), so a failed read ends it: only a reply
    /// that came back garbled is asked again.
    static func get(_ ch: DDCChannel, code: UInt8 = DDC.brightness) -> (current: UInt16, max: UInt16)? {
        guard let write, let read else { return nil }
        var packet = DDC.getPacket(code: code)
        for _ in 0..<4 {
            for _ in 0..<2 {
                usleep(10_000)
                _ = packet.withUnsafeMutableBytes { write(ch.service, UInt32(DDC.chipAddress), UInt32(DDC.dataAddress), $0.baseAddress!, UInt32($0.count)) }
            }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            let r = reply.withUnsafeMutableBytes { read(ch.service, UInt32(DDC.chipAddress), 0, $0.baseAddress!, UInt32($0.count)) }
            guard r == kIOReturnSuccess else { return nil }
            if let v = DDC.parseReply(reply, code: code) { return v }
            usleep(20_000)
        }
        return nil
    }

    /// Sets VCP `code`. Call on `queue`.
    @discardableResult
    static func set(_ ch: DDCChannel, value: UInt16, code: UInt8 = DDC.brightness) -> Bool {
        guard let write else { return false }
        var packet = DDC.setPacket(code: code, value: value)
        var ok = false
        for _ in 0..<2 {            // twice, as MonitorControl does: some monitors miss the first
            usleep(10_000)
            ok = packet.withUnsafeMutableBytes { write(ch.service, UInt32(DDC.chipAddress), UInt32(DDC.dataAddress), $0.baseAddress!, UInt32($0.count)) } == kIOReturnSuccess || ok
        }
        return ok
    }
}

/// Sends DDC values without queueing them up: while a slider moves, only the newest value per
/// display is waiting, so the monitor catches up at once instead of replaying every step.
final class DDCWriter: Sendable {
    private let pending = Mutex<[CGDirectDisplayID: (DDCChannel, UInt16)]>([:])

    func send(_ value: UInt16, to ch: DDCChannel, display id: CGDirectDisplayID) {
        let first = pending.withLock { p in
            let wasEmpty = p[id] == nil
            p[id] = (ch, value)
            return wasEmpty
        }
        guard first else { return }                 // a drain for this display is already queued
        DDCBus.queue.async { [self] in
            guard let (ch, v) = pending.withLock({ $0.removeValue(forKey: id) }) else { return }
            if !DDCBus.set(ch, value: v) { Log.info(.displays, "brightness: DDC write to display \(id) failed") }
        }
    }
}

/// Software dimming: scales the display's gamma table. macOS puts every table back when Monarch
/// quits (or crashes), so a dimmed screen never stays dimmed without Monarch running.
@MainActor
final class GammaDimmer {
    private struct Table: Equatable { var r: [CGGammaValue], g: [CGGammaValue], b: [CGGammaValue] }
    /// The table each display had before Monarch dimmed it.
    private var original: [CGDirectDisplayID: Table] = [:]
    /// What Monarch last set, to notice when macOS (wake, a color profile change) or another app
    /// replaced it.
    private var applied: [CGDirectDisplayID: Table] = [:]

    private static func read(_ id: CGDirectDisplayID) -> Table? {
        let cap: UInt32 = 1024
        var r = [CGGammaValue](repeating: 0, count: Int(cap)), g = r, b = r
        var n: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, cap, &r, &g, &b, &n) == .success, n > 1 else { return nil }
        return Table(r: Array(r.prefix(Int(n))), g: Array(g.prefix(Int(n))), b: Array(b.prefix(Int(n))))
    }

    /// Dims `id` to `scale` (1 = as it was). The display's own table is read the first time, and
    /// again whenever the table isn't the one Monarch set any more (macOS puts it back on wake,
    /// on a display change, on a color profile change), so dimming never compounds.
    func apply(_ id: CGDirectDisplayID, scale: Double) {
        guard let now = Self.read(id) else { return }
        if original[id] == nil || applied[id].map({ !Self.same($0, now) }) ?? true { original[id] = now }
        guard let o = original[id] else { return }
        let s = CGGammaValue(min(max(scale, 0), 1))
        if s >= 1 {
            if applied[id] != nil { var t = o; _ = CGSetDisplayTransferByTable(id, UInt32(t.r.count), &t.r, &t.g, &t.b) }
            forget(id)
            return
        }
        var t = Table(r: o.r.map { $0 * s }, g: o.g.map { $0 * s }, b: o.b.map { $0 * s })
        guard CGSetDisplayTransferByTable(id, UInt32(t.r.count), &t.r, &t.g, &t.b) == .success else { return }
        applied[id] = Self.read(id) ?? t          // as macOS stores it (it may round)
    }

    /// True if something replaced the table Monarch set on `id`.
    func wasReplaced(_ id: CGDirectDisplayID) -> Bool {
        guard let mine = applied[id], let now = Self.read(id) else { return false }
        return !Self.same(mine, now)
    }

    private static func same(_ a: Table, _ b: Table) -> Bool {
        guard a.r.count == b.r.count else { return false }
        let near = { (x: [CGGammaValue], y: [CGGammaValue]) in zip(x, y).allSatisfy { abs($0 - $1) < 0.002 } }
        return near(a.r, b.r) && near(a.g, b.g) && near(a.b, b.b)
    }

    var dimmed: [CGDirectDisplayID] { Array(applied.keys) }

    /// Puts `id`'s own table back.
    func restore(_ id: CGDirectDisplayID) {
        if applied[id] != nil, var o = original[id] {
            _ = CGSetDisplayTransferByTable(id, UInt32(o.r.count), &o.r, &o.g, &o.b)
        }
        forget(id)
    }

    /// Forgets displays that are gone.
    func keep(_ ids: Set<CGDirectDisplayID>) {
        original = original.filter { ids.contains($0.key) }
        applied = applied.filter { ids.contains($0.key) }
    }

    private func forget(_ id: CGDirectDisplayID) { applied[id] = nil; original[id] = nil }
}
