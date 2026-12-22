/// The modifier mask of a symbolic hotkey in `com.apple.symbolichotkeys` (AppleSymbolicHotKeys):
/// the same bits as CGEventFlags.
public struct SymbolicHotKeyModifiers: Sendable, Equatable {
    public var shift = false, control = false, option = false, command = false, function = false

    public init() {}

    public init(mask: UInt64) {
        shift = mask & 0x20000 != 0
        control = mask & 0x40000 != 0
        option = mask & 0x80000 != 0
        command = mask & 0x100000 != 0
        function = mask & 0x800000 != 0
    }
}
