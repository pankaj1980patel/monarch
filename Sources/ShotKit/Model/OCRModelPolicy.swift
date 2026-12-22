import MonarchKit
/// Whether to try Vision's newest accurate text model. On some Macs (an M2 on macOS 27.2) it
/// recompiles for a minute or more and then fails on every later run, while revision 2 of the
/// accurate model works fine. One slow run can also be a cold start, so the newest model is only
/// given up after `limit` failures in a row on the same macOS build; a macOS update tries again.
public struct OCRModelPolicy: Codable, Equatable, Sendable {
    public static let limit = 2
    public var osBuild: String
    public var failures: Int

    public init(osBuild: String = "", failures: Int = 0) {
        self.osBuild = osBuild
        self.failures = failures
    }

    public func usesNewest(on build: String) -> Bool { build != osBuild || failures < Self.limit }

    public mutating func record(newestWorked: Bool, on build: String) {
        if build != osBuild { osBuild = build; failures = 0 }
        failures = newestWorked ? 0 : min(failures + 1, Self.limit)
    }
}
