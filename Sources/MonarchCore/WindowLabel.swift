import Foundation

/// How a window's title is shown in the overview and the ⌘Tab switcher. Editors whose window
/// title ends with the open folder ("file — folder") show the folder first: several windows of
/// one editor then read as their projects, not "Code" × N.
public enum WindowLabel {
    /// Bundle ids (lowercased) of VS Code, its Insiders build, VSCodium and Cursor.
    public static let folderTitled: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92",
    ]
    /// VS Code's title separator (an em dash with spaces).
    static let separator = " — "
    /// Full app names a title may end with ("… — Visual Studio Code"): never a folder.
    static let fullAppNames: Set<String> = ["visual studio code", "visual studio code - insiders", "code - insiders", "vscodium"]
    /// Short app names: a folder could be called that too, so only dropped from "file — folder — Code".
    static let shortAppNames: Set<String> = ["code", "cursor"]

    /// An editor window's folder and the rest of its title; nil for other apps or an empty title.
    /// A title of one part is the folder alone (a window with no file open): rest "".
    public static func folder(bundleID: String?, title: String, appName: String = "") -> (folder: String, rest: String)? {
        guard let b = bundleID?.lowercased(), folderTitled.contains(b) else { return nil }
        var parts = title.components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count > 1, let last = parts.last?.lowercased(),
           fullAppNames.contains(last) || (parts.count > 2 && (shortAppNames.contains(last) || last == appName.lowercased())) {
            parts.removeLast()
        }
        guard let folder = parts.last else { return nil }
        return (folder, parts.dropLast().joined(separator: separator))
    }

    /// The overview's row: bold part (the app's name, or an editor's folder) and the rest.
    public static func label(appName: String, bundleID: String?, title: String) -> (bold: String, rest: String) {
        folder(bundleID: bundleID, title: title, appName: appName).map { ($0.folder, $0.rest) } ?? (appName, title)
    }

    /// The switcher's lines under an icon: an editor's folder, then the rest of its title;
    /// anything else, the title alone.
    public static func lines(_ title: String, bundleID: String?) -> (heading: String, detail: String?) {
        folder(bundleID: bundleID, title: title).map { ($0.folder, $0.rest.isEmpty ? nil : $0.rest) } ?? (title, nil)
    }
}
