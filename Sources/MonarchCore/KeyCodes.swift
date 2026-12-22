/// macOS virtual key codes the overlays (overview, App Exposé, switcher) react to. Key codes,
/// not characters, so ⇧ doesn't turn "1" into "!" and any keyboard layout's top row works.
public enum KeyCodes {
    public static let a = 0, s = 1, w = 13, q = 12, m = 46
    public static let returnKey = 36, keypadEnter = 76, tab = 48, space = 49, delete = 51, escape = 53
    public static let left = 123, right = 124, down = 125, up = 126

    /// Workspace for a digit key: 1–9, 0 = 10; the keypad too. Nil for other keys.
    public static func workspace(forKeyCode code: Int) -> Int? {
        switch code {
        case 18, 83: 1
        case 19, 84: 2
        case 20, 85: 3
        case 21, 86: 4
        case 23, 87: 5
        case 22, 88: 6
        case 26, 89: 7
        case 28, 91: 8
        case 25, 92: 9
        case 29, 82: 10
        default: nil
        }
    }
}
