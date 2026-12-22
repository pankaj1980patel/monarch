// swift-tools-version: 6.0
import PackageDescription

let release: [SwiftSetting] = [
    .unsafeFlags(["-Osize", "-wmo"], .when(configuration: .release)),
]

let package = Package(
    name: "Monarch",
    platforms: [.macOS(.v15)],
    products: [
        // Monarch: the window manager, with screenshots and display brightness built in.
        .executable(name: "Monarch", targets: ["Monarch"]),
        // The same screenshot and brightness features as apps of their own.
        .executable(name: "MonarchShot", targets: ["MonarchShot"]),
        .executable(name: "MonarchDisplays", targets: ["MonarchDisplays"]),
        // The text reader Monarch and Monarch Shot share (Monarch OCR.app inside each of them).
        .executable(name: "MonarchOCR", targets: ["MonarchOCR"]),
    ],
    targets: [
        // Pure logic: geometry, layouts, undo history, config, stats. No AppKit, fully testable.
        .target(name: "MonarchCore", swiftSettings: release),
        // What every Monarch app shares: the log, global shortcuts, the display list, notices.
        .target(
            name: "MonarchKit",
            dependencies: ["MonarchCore"],
            swiftSettings: release,
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Carbon"), .linkedFramework("ServiceManagement")]
        ),
        // Reading text with Vision: the engine, the shared worker and its socket protocol.
        .target(name: "OCRKit", dependencies: ["MonarchKit"], swiftSettings: release),
        // Screenshots: capture, annotate, copy/save, pin, OCR, scrolling capture.
        .target(name: "ShotKit", dependencies: ["MonarchCore", "MonarchKit", "OCRKit"], swiftSettings: release),
        // Display brightness: macOS, DDC and software dimming, Auto Brightness, the Touch Bar.
        .target(name: "DisplaysKit", dependencies: ["MonarchCore", "MonarchKit"], swiftSettings: release),
        // The window manager app: Accessibility, workspaces, gestures, UI.
        .executableTarget(
            name: "Monarch",
            dependencies: ["MonarchCore", "MonarchKit", "OCRKit", "ShotKit", "DisplaysKit"],
            swiftSettings: release,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        // Monarch Shot: the screenshot tool on its own (menu bar app, Screen Recording only).
        .executableTarget(
            name: "MonarchShot",
            dependencies: ["MonarchCore", "MonarchKit", "OCRKit", "ShotKit"],
            swiftSettings: release,
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ServiceManagement")]
        ),
        // Monarch Displays: display brightness on its own (menu bar app, no permissions).
        .executableTarget(
            name: "MonarchDisplays",
            dependencies: ["MonarchCore", "MonarchKit", "DisplaysKit"],
            swiftSettings: release,
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ServiceManagement")]
        ),
        // Monarch OCR: one background process per user that reads text for Monarch and Monarch
        // Shot, so macOS compiles and keeps its text model once, not once per app.
        .executableTarget(name: "MonarchOCR", dependencies: ["OCRKit"], swiftSettings: release),
        // Unit checks. A plain executable: the Command Line Tools' Swift Testing can't load tests
        // from this compiler and XCTest needs Xcode. Run: swift run MonarchChecks
        .executableTarget(name: "MonarchChecks", dependencies: ["MonarchCore", "OCRKit", "ShotKit", "DisplaysKit"],
                          path: "Tests/MonarchChecks"),
    ]
)
