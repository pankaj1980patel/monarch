import CoreGraphics
import Foundation
import MonarchCore

// Your real arrangement: LG (2560×1440, primary) with the MacBook (1440×900) below it.
let lg = Display(id: 1, name: "LG", isBuiltin: false,
                 frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                 visibleFrame: CGRect(x: 0, y: 25, width: 2560, height: 1415))
let mac = Display(id: 2, name: "Built-in", isBuiltin: true,
                  frame: CGRect(x: 560, y: 1440, width: 1440, height: 900),
                  visibleFrame: CGRect(x: 560, y: 1465, width: 1440, height: 875))

func close(_ a: Double, _ b: Double, _ eps: Double = 1e-4) -> Bool { abs(a - b) <= eps }

/// A written config file, decoded the way Monarch reads it.
func configFrom(_ d: Data) throws -> AppConfiguration {
    guard case let .loaded(c) = ConfigFile.interpret(exists: true, data: d) else { throw CocoaError(.fileReadCorruptFile) }
    return c
}
