import Foundation

// Minimal check harness: Swift Testing in the Command Line Tools can't load tests built by
// this compiler, so these run as a plain executable: `swift run MonarchChecks`.
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func expect(_ ok: @autoclosure () -> Bool, file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !ok() { failures += 1; print("  ✕ \(file):\(line)") }
}

struct RequireFailed: Error {}

func require<T>(_ v: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    checks += 1
    guard let v else { failures += 1; print("  ✕ \(file):\(line) (required value was nil)"); throw RequireFailed() }
    return v
}

func run(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("  ✕ \(name) threw \(error)") }
    print(failures == before ? "✓ \(name)" : "✕ \(name)")
}

/// One check: its name and the method that runs it (`Suite.method`, possibly throwing).
typealias Test<S> = (name: String, body: (S) -> () throws -> Void)

/// A group of checks. Each suite lists its tests in `tests`, right below its struct, and is
/// registered once in `Suites.swift`. A test method missing from `tests` never runs.
protocol Suite {
    init()
    static var tests: [Test<Self>] { get }
}

/// Runs every test of `suite` under the name "SuiteName.testName". Returns how many ran.
func runSuite<S: Suite>(_ suite: S.Type) -> Int {
    for t in S.tests { run("\(S.self).\(t.name)") { try t.body(S())() } }
    return S.tests.count
}
