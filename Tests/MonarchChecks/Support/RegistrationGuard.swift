import Foundation

/// Fails the run when a test method exists in the sources but is missing from a suite's `tests`
/// list (or its suite from `allSuites`). Heuristic: every no-argument method declared at struct
/// level (`    func name() {` / `    func name() throws {`) is a test; helpers take arguments.
/// Skipped when the sources aren't on disk (e.g. a binary copied elsewhere).
func checkRegistration(registered: Int, root: String = #filePath) {
    let dir = URL(fileURLWithPath: root).deletingLastPathComponent().deletingLastPathComponent()
    guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return }
    let pattern = try! NSRegularExpression(pattern: #"^    func \w+\(\)( throws)? \{"#, options: .anchorsMatchLines)
    var declared = 0
    for case let url as URL in files where url.pathExtension == "swift" {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        declared += pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }
    if declared != registered {
        failures += 1
        print("✕ registration: \(declared) test methods in the sources but \(registered) registered — add the missing ones to their suite's `tests` (or Support/Suites.swift)")
    }
}
