import OCRKit
import AppKit
import CoreGraphics
import MonarchCore
import MonarchKit

// The seams between the screenshot parts. Each part is built on its own and meets the others
// only through these types:
//
//   ScreenshotController (capture, overlay, copy/save, thumbnail)   Capture/
//     ├─ AnnotationSessionMaking   (tools on the selection)          Annotate/
//     ├─ ImagePinning              (shot floating above windows)     Pin/
//     ├─ TextRecognizing           (OCR → clipboard)                 Text/
//     └─ ScrollCapturing           (stitched scrolling capture)      Scroll/
//
// Coordinates: "global" rects are Cocoa global points (origin bottom-left of the primary
// display, y up), as NSScreen.frame uses. Images are CGImages in pixels; `scale` is pixels per
// point (2 on Retina).

/// What a screenshot shortcut or menu item starts.
public enum CaptureMode: String, CaseIterable, Sendable {
    /// Drag a region (or click a window, or press Space for windows only) → annotate → copy/save.
    case region
    /// Click a window: captured on its own, with its shadow-free bounds.
    case window
    /// The whole display under the mouse, straight to copy/save (no overlay).
    case screen
    /// Drag a region → its text goes to the clipboard.
    case text
    /// Drag a region → scroll it (or let it auto-scroll) → one stitched tall image.
    case scroll
    /// Drag a region → it floats above all windows.
    case pin
}

/// What the user picked on the annotation toolbar (or with its keys).
enum ScreenshotAction: Sendable {
    case copy               // ⌘C / ↩
    case save               // ⌘S
    case pin                // ⌘P
    case copyAllText      // O (or ⌘T): all the text to the clipboard
    case selectText     // T (or ⌘⇧T): select the text on the shot itself (Live Text style)
    case scrollCapture      // start a scrolling capture of this selection
    case cancel             // Esc
}

extension CaptureMode {
    /// The mode a screenshot shortcut starts (nil for any other action).
    public init?(action: Action) {
        switch action {
        case .screenshotRegion: self = .region
        case .screenshotWindow: self = .window
        case .screenshotScreen: self = .screen
        case .screenshotText: self = .text
        case .screenshotScroll: self = .scroll
        case .screenshotPin: self = .pin
        default: return nil
        }
    }
}

/// A CGImage that may cross to a background queue. CGImages are immutable, so this is safe.
struct ImageBox: @unchecked Sendable {
    let image: CGImage
    init(image: CGImage) { self.image = image }
    init(_ image: CGImage) { self.image = image }
}

/// The user's screenshot settings, handed in by the app (Monarch: from config.jsonc).
public struct ScreenshotSettings: Sendable, Equatable {
    /// Where ⌘S saves. Created if missing.
    public var folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Screenshots", isDirectory: true)
    public var format: ScreenshotFileFormat = .png
    /// After a capture, a small preview in the corner (click: open, drag: drop it into an app).
    public var showThumbnail = true
    /// Region mode: mouse-up copies at once instead of showing the annotation toolbar.
    public var copyOnSelect = false

    public init(folder: URL? = nil, format: ScreenshotFileFormat = .png, showThumbnail: Bool = true, copyOnSelect: Bool = false) {
        if let folder { self.folder = folder }
        self.format = format
        self.showThumbnail = showThumbnail
        self.copyOnSelect = copyOnSelect
    }
}

/// One annotation session: lives while a selection is on screen.
///
/// The overlay places `canvas` exactly over the selection (same size, in points) and `toolbar`
/// next to it. While no drawing tool is chosen, `canvas.hitTest` returns nil, so the overlay
/// keeps getting the mouse to move or resize the selection; with a tool chosen, the canvas takes
/// the mouse inside the selection.
@MainActor
protocol AnnotationSession: AnyObject {
    var canvas: NSView { get }
    var toolbar: NSView { get }
    /// True once anything is drawn (↩ then needs `render`; Esc still cancels at once).
    var hasAnnotations: Bool { get }
    /// True while a text box is being typed in: the overlay then leaves every key to it.
    var isEditing: Bool { get }
    /// A toolbar button or one of the session's keys picked an action.
    var onAction: ((ScreenshotAction) -> Void)? { get set }
    /// The selection was moved or resized: `size` is its new size in points. Annotations keep
    /// their place relative to the selection's top-left corner.
    func selectionResized(to size: CGSize)
    /// The frozen pixels under the selection (at the session's scale), for a live blur /
    /// pixelate preview. Nil until the frozen capture arrives; sent again after every move or
    /// resize of the selection.
    func setBackdrop(_ image: CGImage?)
    /// Keys while the session is up (tool letters, ⌘Z, ⌘⇧Z, ⌫). True when it used the key.
    func handleKey(_ event: NSEvent) -> Bool
    /// The final picture: `base` (the selection, in pixels, at `scale`) with every annotation
    /// drawn on it. Blur and pixelate read `base`. Returns `base` untouched when nothing is drawn.
    func render(base: CGImage, scale: CGFloat) -> CGImage
}

@MainActor
protocol AnnotationSessionMaking {
    /// A session for a selection of `pointSize` points on a display with `scale` pixels per point.
    func makeSession(pointSize: CGSize, scale: CGFloat) -> AnnotationSession
}

@MainActor
protocol ImagePinning {
    /// Floats `image` above all windows at `frame` (global points), until closed.
    func pin(_ image: CGImage, scale: CGFloat, frame: CGRect)
    /// Closes every pinned shot.
    func closeAll()
}

@MainActor
protocol TextRecognizing {
    /// Recognizes the text in `image` and puts it on the clipboard; `notice` reports the result
    /// ("Copied 12 lines" / "No text found").
    func recognizeAndCopy(_ image: CGImage, notice: @escaping (String) -> Void)
    /// Recognizes the text in `image` with where each word sits, for selecting it on the shot
    /// itself. `done` runs on the main actor, and not at all if a newer request replaced this
    /// one: first with a quick read (`isFinal` false) when the accurate read is slow, then once
    /// with the final reading.
    func readInPlace(_ image: CGImage, done: @escaping @MainActor (_ result: ShotText, _ isFinal: Bool) -> Void)
    /// Stops a reading still under way (its `done` never runs).
    func cancelReading()
}

/// What `readInPlace` found.
enum ShotText: Sendable {
    /// Vision's pieces (about one per line) with their words; `plain` is all of it in reading order.
    case text(pieces: [[RecognizedWord]], plain: String)
    /// A QR or other code with next to no text around it.
    case code(String)
    case empty
    case failed

}

@MainActor
protocol ScrollCapturing {
    /// Captures `rect` (global points) on `displayID` while it scrolls, until the user ends it.
    /// `done` gets the stitched picture (nil if cancelled), and its scale.
    func start(rect: CGRect, displayID: CGDirectDisplayID, done: @escaping @MainActor (CGImage?, CGFloat) -> Void)
    var isRunning: Bool { get }
}
