import AppKit
import MonarchCore
import MonarchKit

/// One display's brightness slider in the menu bar menu:
///
///     LG ULTRAGEAR  · software
///     [──────●─────────]  46%
@MainActor
final class BrightnessRow: NSView {
    let uuid: String
    private let slider = NSSlider()
    private let value = NSTextField(labelWithString: "")
    private let onChange: (String, Double) -> Void

    init(uuid: String, name: String, note: String, level: Double, onChange: @escaping (String, Double) -> Void) {
        self.uuid = uuid
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 46))

        let title = NSTextField(labelWithString: "")
        let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
        if !note.isEmpty {
            text.append(NSAttributedString(string: "  · " + note, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        title.attributedStringValue = text
        title.lineBreakMode = .byTruncatingTail

        slider.minValue = 0
        slider.maxValue = 1
        slider.doubleValue = level
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(moved)
        slider.setAccessibilityLabel("\(name) brightness")

        value.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        show(level)

        for v in [title, slider, value] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 21),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 21),
            slider.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            value.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 8),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            value.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
            value.widthAnchor.constraint(equalToConstant: 38),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The controller moved the level (auto mode): follow, unless the user is dragging this one.
    func update(_ level: Double) {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        slider.doubleValue = level
        show(level)
    }

    @objc private func moved() {
        show(slider.doubleValue)
        onChange(uuid, slider.doubleValue)
    }

    private func show(_ level: Double) { value.stringValue = Brightness.percent(level) }
}
