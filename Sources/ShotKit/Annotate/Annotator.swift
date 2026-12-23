import AppKit
import MonarchCore
import MonarchKit

/// Makes annotation sessions for the screenshot overlay: drawing tools on the selection.
@MainActor
final class Annotator: AnnotationSessionMaking {
    init() {}

    func makeSession(pointSize: CGSize, scale: CGFloat) -> AnnotationSession {
        DrawingSession(pointSize: pointSize, scale: scale)
    }
}

/// One selection's tools. Colour and size are remembered for the next one.
@MainActor
final class DrawingSession: AnnotationSession {
    private static let defaultsKey = "screenshot.annotation"

    private let drawing: AnnotationCanvas
    private let bar = AnnotationToolbar()
    var canvas: NSView { drawing }
    var toolbar: NSView { bar }
    var onAction: ((ScreenshotAction) -> Void)?
    var hasAnnotations: Bool { drawing.hasAnnotations }
    var isEditing: Bool { drawing.isEditing }

    init(pointSize: CGSize, scale: CGFloat) {
        drawing = AnnotationCanvas(frame: CGRect(origin: .zero, size: pointSize), scale: scale)
        drawing.style = Self.loadStyle()
        bar.setStyle(drawing.style)
        bar.setTool(nil)

        bar.onTool = { [weak self] in self?.pick($0) }
        bar.onColor = { [weak self] i in self?.setStyle { $0.colorIndex = i } }
        bar.onSize = { [weak self] i in self?.setStyle { $0.sizeIndex = i } }
        bar.onUndo = { [weak self] in self?.drawing.undo() }
        bar.onAction = { [weak self] a in
            guard let self else { return }
            self.drawing.endEditing()
            self.onAction?(a)
        }
        drawing.onChange = { [weak self] in
            guard let self else { return }
            self.bar.setCanUndo(self.drawing.canUndo)
        }
    }

    func selectionResized(to size: CGSize) {
        // The overlay sizes the canvas; annotations stay put relative to its top-left corner.
        if drawing.frame.size != size { drawing.setFrameSize(size) }
    }

    func setBackdrop(_ image: CGImage?) { drawing.backdrop = image }

    func render(base: CGImage, scale: CGFloat) -> CGImage {
        let out = drawing.render(base: base, scale: scale)
        if drawing.hasAnnotations { Log.info(.app, "screenshot annotations rendered (\(drawing.doc.items.count) items)") }
        drawing.trim()
        return out
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) -> Bool {
        let f = event.modifierFlags
        guard let intent = AnnotationKeyIntent.resolve(
            chars: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode,
            command: f.contains(.command), shift: f.contains(.shift),
            option: f.contains(.option), control: f.contains(.control)) else { return false }

        // While typing, the text box owns the keys; only Esc is ours (it ends the edit).
        if drawing.isEditing {
            guard intent == .escape else { return false }
            drawing.endEditing()
            return true
        }
        switch intent {
        case .tool(let kind):
            if event.isARepeat { return true }            // holding the key must not toggle the tool on and off
            pick(kind)
        case .undo: drawing.undo()
        case .redo: drawing.redo()
        case .delete: return drawing.deleteSelected()
        case .copy, .returnCopy: onAction?(.copy)
        case .save: onAction?(.save)
        case .pin: onAction?(.pin)
        case .copyAllText: onAction?(.copyAllText)
        case .selectText: onAction?(.selectText)
        case .scrollCapture: onAction?(.scrollCapture)
        case .escape:
            if drawing.selectedID != nil { drawing.select(nil) }
            else if drawing.tool != nil { pick(nil) }
            else { return false }
        }
        return true
    }

    // MARK: State

    /// The same tool again drops it.
    private func pick(_ kind: AnnotationKind?) {
        drawing.tool = (kind == drawing.tool) ? nil : kind
        bar.setTool(drawing.tool)
    }

    private func setStyle(_ change: (inout AnnotationStyle) -> Void) {
        change(&drawing.style)
        drawing.style = drawing.style.clamped()
        bar.setStyle(drawing.style)
        drawing.restyleSelected()
        if let data = try? JSONEncoder().encode(drawing.style) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func loadStyle() -> AnnotationStyle {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(AnnotationStyle.self, from: data) else { return AnnotationStyle() }
        return s.clamped()
    }
}
