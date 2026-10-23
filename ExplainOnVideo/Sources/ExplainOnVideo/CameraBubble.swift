import AppKit
import AVFoundation

enum BubbleShape: String, CaseIterable, Identifiable {
    case burbuja = "Bubble"
    case redondeado = "Rounded square"
    case rectangulo = "Rectangle"

    var id: Self { self }

    /// Proporción ancho/alto que se mantiene al redimensionar.
    var aspect: CGFloat {
        switch self {
        case .burbuja: return 1.1
        case .redondeado: return 1.0
        case .rectangulo: return 1.4
        }
    }

    func path(in rect: CGRect) -> CGPath {
        switch self {
        case .burbuja:
            return Self.superellipse(in: rect, exponent: 2.7)
        case .redondeado:
            let r = min(rect.width, rect.height) * 0.22
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .rectangulo:
            return CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        }
    }

    /// Superelipse |x/a|^n + |y/b|^n = 1: lados abombados y esquinas suaves.
    private static func superellipse(in rect: CGRect, exponent n: CGFloat) -> CGPath {
        let a = rect.width / 2, b = rect.height / 2
        let steps = 180
        let path = CGMutablePath()
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
            let c = cos(t), s = sin(t)
            let x = rect.midX + a * copysign(pow(abs(c), 2 / n), c)
            let y = rect.midY + b * copysign(pow(abs(s), 2 / n), s)
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        path.closeSubpath()
        return path
    }
}

/// Sesión de cámara para la vista previa de la burbuja.
final class CameraController {
    let session = AVCaptureSession()
    private var currentInput: AVCaptureDeviceInput?
    private let queue = DispatchQueue(label: "explainonvideo.camara")

    func use(deviceID: String?) {
        queue.async {
            let device = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) }
                ?? AVCaptureDevice.default(for: .video)
            guard let device, let input = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            if let old = self.currentInput { self.session.removeInput(old) }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.currentInput = input
            }
            // La burbuja mide ~250 pt: 720p basta y evita capturar a la resolución máxima.
            if self.session.canSetSessionPreset(.hd1280x720) { self.session.sessionPreset = .hd1280x720 }
            self.session.commitConfiguration()
        }
    }

    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
}

/// Vista con la imagen de la cámara recortada según la forma elegida.
final class BubbleView: NSView {
    let previewLayer: AVCaptureVideoPreviewLayer
    var shape: BubbleShape = .burbuja { didSet { needsLayout = true } }
    private let handle = ResizeHandle()
    private let pauseButton = BubblePauseButton()
    private var hovering = false
    private var recordingState: BubbleRecordingState = .inactive
    /// Se llama al pulsar el botón de pausa/reanudar de la burbuja.
    var onTogglePause: (() -> Void)? {
        get { pauseButton.onPress }
        set { pauseButton.onPress = newValue }
    }
    /// Capa que recorta la imagen a la forma; fuera de ella todo es transparente.
    private let clipLayer = CALayer()
    private let clipMask = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let micMeter = BubbleMicMeterLayer()
    private let timerPill = BubbleTimerLayer()
    private var animatedBorderEnabled = true
    private var tracking: NSTrackingArea?

    static let borderWidth: CGFloat = 3
    private static let staticBorderColor = NSColor(red: 0.36, green: 0.35, blue: 0.92, alpha: 1).cgColor
    private static let animationKey = "colorCycle"
    private static let pausedBorderColor = NSColor(red: 1.0, green: 0.82, blue: 0.2, alpha: 1).cgColor

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor.clear.cgColor
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        clipLayer.mask = clipMask
        clipLayer.addSublayer(previewLayer)

        borderLayer.fillColor = nil
        borderLayer.lineWidth = Self.borderWidth
        borderLayer.strokeColor = Self.staticBorderColor

        layer?.addSublayer(clipLayer)
        layer?.addSublayer(borderLayer)
        layer?.addSublayer(micMeter)
        timerPill.isHidden = true
        layer?.addSublayer(timerPill)
        handle.isHidden = true
        addSubview(handle)
        pauseButton.isHidden = true
        addSubview(pauseButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not available") }

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { true }

    func setMicMeterVisible(_ visible: Bool) { micMeter.isHidden = !visible }
    func setMicLevel(_ level: Double, hearing: Bool) { micMeter.update(level: level, hearing: hearing) }

    /// Activa o desactiva el ciclo suave de colores del borde.
    func setAnimatedBorder(_ enabled: Bool) {
        animatedBorderEnabled = enabled
        updateBorder()
    }

    func setElapsed(_ elapsed: TimeInterval) { timerPill.setText(formatElapsed(elapsed)) }

    /// Colors only move while actively recording; pause is solid yellow; idle is static.
    private func updateBorder() {
        borderLayer.removeAnimation(forKey: Self.animationKey)
        switch recordingState {
        case .paused:
            borderLayer.strokeColor = Self.pausedBorderColor
            return
        case .recording where animatedBorderEnabled:
            break
        default:
            borderLayer.strokeColor = Self.staticBorderColor
            return
        }
        let hues: [CGFloat] = [0.70, 0.83, 0.95, 0.08, 0.16, 0.45, 0.58, 0.70]
        let animation = CAKeyframeAnimation(keyPath: "strokeColor")
        animation.values = hues.map { NSColor(hue: $0, saturation: 0.75, brightness: 0.95, alpha: 1).cgColor }
        animation.duration = 8
        animation.calculationMode = .linear
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        borderLayer.add(animation, forKey: Self.animationKey)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // La imagen ocupa la forma completa; el borde fino se dibuja justo por dentro.
        let half = Self.borderWidth / 2
        let outline = shape.path(in: bounds.insetBy(dx: half, dy: half))
        clipLayer.frame = bounds
        previewLayer.frame = bounds
        clipMask.frame = bounds
        clipMask.path = shape.path(in: bounds.insetBy(dx: 1, dy: 1))
        borderLayer.frame = bounds
        borderLayer.path = outline
        // Medidor discreto centrado abajo, dentro de la forma.
        let scale = min(max(min(bounds.width, bounds.height) / 230, 0.7), 1.6)
        let meterSize = CGSize(width: 46 * scale, height: 20 * scale)
        let bottomInset = (shape == .burbuja ? 0.09 : 0.06) * bounds.height
        micMeter.frame = CGRect(x: bounds.midX - meterSize.width / 2, y: bounds.minY + bottomInset,
                                width: meterSize.width, height: meterSize.height)
        micMeter.layoutBars()
        // Gentle timer centered at the top, inside the shape.
        let timerSize = CGSize(width: 64 * scale, height: 20 * scale)
        let topInset = (shape == .burbuja ? 0.08 : 0.05) * bounds.height
        timerPill.frame = CGRect(x: bounds.midX - timerSize.width / 2, y: bounds.maxY - topInset - timerSize.height,
                                 width: timerSize.width, height: timerSize.height)
        timerPill.layout(scale: scale, contentsScale: window?.backingScaleFactor ?? 2)
        CATransaction.commit()
        // El asa queda dentro de la forma.
        let size: CGFloat = 22
        let inset = shape == .burbuja ? bounds.width * 0.11 : 10
        handle.frame = NSRect(x: bounds.maxX - inset - size, y: bounds.minY + inset, width: size, height: size)
        // Botón de pausa en la esquina opuesta al asa.
        let buttonSize: CGFloat = 28
        pauseButton.frame = NSRect(x: bounds.minX + inset - 3, y: bounds.minY + inset - 3,
                                   width: buttonSize, height: buttonSize)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        handle.isHidden = false
        updatePauseButton()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        handle.isHidden = true
        updatePauseButton()
    }

    func setRecordingState(_ state: BubbleRecordingState) {
        recordingState = state
        updatePauseButton()
        updateBorder()
        timerPill.isHidden = state == .inactive
        timerPill.setPaused(state == .paused)
        if state == .inactive { timerPill.setText(formatElapsed(0)) }
    }

    /// Solo existe durante la grabación: aparece al pasar el ratón y queda fijo en pausa.
    private func updatePauseButton() {
        pauseButton.paused = recordingState == .paused
        let visible = recordingState == .paused || (recordingState == .recording && hovering)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            if visible, pauseButton.isHidden {
                pauseButton.alphaValue = 0
                pauseButton.isHidden = false
            }
            pauseButton.animator().alphaValue = visible ? 1 : 0
        } completionHandler: { [weak self] in
            guard let self else { return }
            if !visible, self.pauseButton.alphaValue == 0 { self.pauseButton.isHidden = true }
        }
    }
}

/// Asa de la esquina inferior derecha para redimensionar la burbuja.
final class ResizeHandle: NSView {
    private var startMouse: NSPoint = .zero
    private var startFrame: NSRect = .zero

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.move(to: NSPoint(x: 7, y: 6)); path.line(to: NSPoint(x: 16, y: 15))
        path.move(to: NSPoint(x: 11, y: 6)); path.line(to: NSPoint(x: 16, y: 11))
        path.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startFrame = window?.frame ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let bubble = superview as? BubbleView else { return }
        let now = NSEvent.mouseLocation
        // Usa el desplazamiento mayor y conserva la proporción de la forma.
        let aspect = bubble.shape.aspect
        let dx = now.x - startMouse.x
        let dy = (startMouse.y - now.y) * aspect
        let width = min(max(startFrame.width + (abs(dx) > abs(dy) ? dx : dy), 120), 900)
        let height = width / aspect
        // Mantiene fija la esquina superior izquierda.
        let frame = NSRect(x: startFrame.minX, y: startFrame.maxY - height, width: width, height: height)
        window.setFrame(frame, display: true)
    }
}

/// Ventana flotante y arrastrable que contiene la burbuja de cámara.
final class CameraBubblePanel: NSPanel {
    let bubbleView: BubbleView

    init(session: AVCaptureSession) {
        bubbleView = BubbleView(session: session)
        super.init(
            contentRect: NSRect(x: 80, y: 80, width: 250, height: 250 / BubbleShape.burbuja.aspect),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // la sombra de ventana es rectangular en las capturas
        level = .floating
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = bubbleView
    }

    override var canBecomeKey: Bool { true }

    func apply(shape: BubbleShape) {
        bubbleView.shape = shape
        var frame = self.frame
        let top = frame.maxY
        frame.size = NSSize(width: frame.width, height: frame.width / shape.aspect)
        frame.origin.y = top - frame.height
        setFrame(frame, display: true)
    }
}

/// Pequeño medidor del micrófono dentro de la burbuja: cinco barras suaves
/// sobre una píldora translúcida. Se atenúa cuando no hay sonido.
final class BubbleMicMeterLayer: CALayer {
    private let bars: [CALayer] = (0..<5).map { _ in CALayer() }
    /// Las barras centrales reaccionan más que las de los extremos.
    private let weights: [CGFloat] = [0.55, 0.8, 1.0, 0.8, 0.55]
    private var level: CGFloat = 0

    override init() {
        super.init()
        backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        opacity = 0.55
        for bar in bars {
            bar.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
            addSublayer(bar)
        }
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not available") }

    func update(level: Double, hearing: Bool) {
        self.level = CGFloat(level)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        opacity = hearing ? 0.95 : 0.55
        layoutBars()
        CATransaction.commit()
    }

    func layoutBars() {
        cornerRadius = bounds.height / 2
        let barWidth = bounds.width * 0.09
        let gap = bounds.width * 0.06
        let total = CGFloat(bars.count) * barWidth + CGFloat(bars.count - 1) * gap
        let maxHeight = bounds.height * 0.62
        let minHeight = barWidth
        var x = (bounds.width - total) / 2
        for (bar, weight) in zip(bars, weights) {
            let height = max(minHeight, maxHeight * min(1, level * weight * 1.3))
            bar.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: barWidth, height: height)
            bar.cornerRadius = barWidth / 2
            x += barWidth + gap
        }
    }
}

enum BubbleRecordingState {
    case inactive, recording, paused
}

/// Botón circular translúcido de pausa/reanudar dentro de la burbuja.
final class BubblePauseButton: NSView {
    var onPress: (() -> Void)?
    var paused = false { didSet { if oldValue != paused { needsDisplay = true; updateTooltip() } } }
    private var pressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateTooltip()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not available") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func updateTooltip() {
        toolTip = paused ? "Resume recording" : "Pause recording"
        setAccessibilityLabel(toolTip)
        setAccessibilityRole(.button)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(pressed ? 0.6 : 0.42).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
        ring.lineWidth = 1
        ring.stroke()

        let symbol = paused ? "play.fill" : "pause.fill"
        let config = NSImage.SymbolConfiguration(pointSize: bounds.height * 0.38, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config) else { return }
        // El triángulo de "play" se desplaza un poco para verse centrado.
        let offset: CGFloat = paused ? 1.5 : 0
        let rect = NSRect(x: bounds.midX - image.size.width / 2 + offset, y: bounds.midY - image.size.height / 2,
                          width: image.size.width, height: image.size.height)
        image.draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
}

/// 00:00 below an hour, 0:00:00 from an hour on.
func formatElapsed(_ interval: TimeInterval) -> String {
    let total = Int(interval)
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
        : String(format: "%02d:%02d", minutes, seconds)
}

/// Discreet timer inside the bubble: a translucent pill with a softly pulsing
/// red dot while recording, a solid yellow dot while paused.
final class BubbleTimerLayer: CALayer {
    private let dot = CALayer()
    private let text = CATextLayer()
    private static let pulseKey = "pulse"

    override init() {
        super.init()
        backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        text.foregroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        text.alignmentMode = .center
        text.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        text.string = formatElapsed(0)
        addSublayer(dot)
        addSublayer(text)
        // The pulse is added by setPaused(_:) only once the pill is shown.
        dot.backgroundColor = NSColor.systemRed.cgColor
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not available") }

    func setText(_ value: String) {
        guard (text.string as? String) != value else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        text.string = value
        CATransaction.commit()
    }

    func setPaused(_ paused: Bool) {
        dot.removeAnimation(forKey: Self.pulseKey)
        dot.backgroundColor = (paused ? NSColor.systemYellow : NSColor.systemRed).cgColor
        // No pulse while paused or while the pill is hidden.
        guard !paused, !isHidden else { dot.opacity = 1; return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse, forKey: Self.pulseKey)
    }

    func layout(scale: CGFloat, contentsScale: CGFloat) {
        cornerRadius = bounds.height / 2
        let fontSize = 11 * scale
        text.fontSize = fontSize
        text.contentsScale = contentsScale
        let dotSize = 7 * scale
        let padding = 8 * scale
        dot.frame = CGRect(x: padding, y: (bounds.height - dotSize) / 2, width: dotSize, height: dotSize)
        dot.cornerRadius = dotSize / 2
        let textX = dot.frame.maxX + 3 * scale
        let lineHeight = fontSize * 1.25
        text.frame = CGRect(x: textX, y: (bounds.height - lineHeight) / 2,
                            width: bounds.width - textX - padding * 0.6, height: lineHeight)
    }
}
