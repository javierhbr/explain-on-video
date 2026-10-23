import AppKit

/// Panel semitransparente que muestra la cuenta atrás en el centro de una pantalla.
final class CountdownOverlay {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let background = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        background.layer?.cornerRadius = 110

        label.font = .systemFont(ofSize: 120, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])
        panel.contentView = background
    }

    func show(_ value: Int, on screen: NSScreen?) {
        label.stringValue = "\(value)"
        let area = (screen ?? NSScreen.main)?.frame ?? .zero
        panel.setFrameOrigin(NSPoint(x: area.midX - 110, y: area.midY - 110))
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}
