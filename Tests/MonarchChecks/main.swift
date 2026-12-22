import Foundation
// Runs every suite listed in Support/Suites.swift: `swift run MonarchChecks`.
// Harness (expect/require/run) is in Support/Harness.swift.
var ran = 0
print("\(allSuites.count) suites")
for suite in allSuites { ran += runSuite(suite) }
checkRegistration(registered: ran)
print("\n\(ran) tests in \(allSuites.count) suites")
print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
