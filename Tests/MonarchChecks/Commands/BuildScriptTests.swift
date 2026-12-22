import CoreGraphics
import Foundation
import MonarchCore

struct BuildScriptTests {
    func testFailedBuildStopsTheScript() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/build-app.sh")
        let script = try String(contentsOf: url, encoding: .utf8)
        // Every line that runs the build (not `--show-bin-path` lookups, echoes or comments) must
        // test its exit status and must not swallow it (`… | grep … || true` did).
        let lines = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let buildLines = lines.filter {
            $0.contains("swift build") && !$0.contains("--show-bin-path") && !$0.hasPrefix("echo") && !$0.hasPrefix("#")
        }
        expect(!buildLines.isEmpty)
        expect(buildLines.allSatisfy { $0.hasPrefix("if ! swift build") && !$0.contains("|| true") && !$0.contains("| grep") })
        // It builds the app product, and a failure ends the script before anything is installed.
        expect(script.contains("--product \"$1\"") && script.contains("binary \"$PRODUCT\""))
        if let fail = lines.firstIndex(of: "echo \"build failed: nothing installed\"") {
            expect(lines[fail...].prefix(4).contains("exit 1"))
        } else { expect(false) }
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension BuildScriptTests: Suite {
    static var tests: [Test<BuildScriptTests>] { [
        ("testFailedBuildStopsTheScript", BuildScriptTests.testFailedBuildStopsTheScript),
    ] }
}
