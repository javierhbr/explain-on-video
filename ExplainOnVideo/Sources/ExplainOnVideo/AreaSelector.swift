import AppKit

/// Part of one display chosen by the user. `rect` is in that display's points with a
/// top-left origin, the convention `SCStreamConfiguration.sourceRect` uses.
struct CaptureArea: Equatable {
    var displayID: CGDirectDisplayID
    var rect: CGRect
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// Edge or corner of the selection being dragged. View coordinates: top is maxY.
enum AreaHandle: CaseIterable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight

    var movesLeft: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var movesRight: Bool { self == .right || self == .topRight || self == .bottomRight }
    var movesTop: Bool { self == .top || self == .topLeft || self == .topRight }
    var movesBottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
}

/// Covers every connected display with a dimmed layer. With no area yet, drawing one and
/// releasing the mouse selects it and closes the layer. With an existing area (Adjust…), it
/// can be resized from its edges and corners and moved by dragging inside, then
/// "Use This Area" (or Enter, or a double-click) confirms; "Cancel" or Esc cancels.
@MainActor
final class AreaSelector {
    nonisolated static let minimumSide: CGFloat = 64

    private struct Overlay {
        let panel: NSWindow
        let view: SelectionView
        let screen: NSScreen
        let displayID: CGDirectDisplayID
    }

    private var overlays: [Overlay] = []
    private var completion: ((CaptureArea?) -> Void)?

    var isActive: Bool { !overlays.isEmpty }

    /// `initial` (the current area, if any) is shown ready to adjust.
    func begin(initial: CaptureArea?, completion: @escaping (CaptureArea?) -> Void) {
        finish(nil)
        self.completion = completion
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let panel = SelectionPanel(screen: screen)
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            if let initial, initial.displayID == displayID {
                // The conversion is its own inverse (it flips y within the same screen height).
                let rect = Self.displayRect(fromViewRect: initial.rect, screenHeight: screen.frame.height)
                    .intersection(view.bounds)
                if rect.width >= Self.minimumSide, rect.height >= Self.minimumSide { view.selection = rect }
            }
            view.onBeginNewSelection = { [weak self, weak view] in
                // Only one area at a time: drawing on one display clears the others.
                self?.overlays.filter { $0.view !== view }.forEach { $0.view.selection = nil }
            }
            view.confirmsWhenDrawn = initial == nil
            view.onConfirm = { [weak self] in self?.confirm() }
            view.onCancel = { [weak self] in self?.finish(nil) }
            panel.contentView = view
            panel.orderFrontRegardless()
            overlays.append(Overlay(panel: panel, view: view, screen: screen, displayID: displayID))
        }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let start = overlays.first { $0.panel.frame.contains(mouse) } ?? overlays.first
        if let start {
            start.panel.makeKey()
            start.panel.makeFirstResponder(start.view)
        }
    }

    /// Finishes with the area drawn on whichever display has one; does nothing if none does.
    private func confirm() {
        guard let overlay = overlays.first(where: { $0.view.selection != nil }),
              let viewRect = overlay.view.selection else { return }
        let rect = Self.displayRect(fromViewRect: viewRect, screenHeight: overlay.screen.frame.height)
        finish(CaptureArea(displayID: overlay.displayID, rect: rect))
    }

    private func finish(_ area: CaptureArea?) {
        overlays.forEach { $0.panel.orderOut(nil) }
        overlays = []
        let completion = self.completion
        self.completion = nil
        completion?(area)
    }

    /// Converts a rect in a screen-sized view (bottom-left origin) to display points with a
    /// top-left origin. Uses only screen-local values, so displays placed above or to the
    /// left of the main one (negative global coordinates) need no special handling.
    nonisolated static func displayRect(fromViewRect rect: CGRect, screenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height).integral
    }

    /// `rect` with the edges of `handle` moved to `point`, kept inside `bounds` and at
    /// least `minimumSide` on each side. The opposite edges stay where they are.
    nonisolated static func resized(_ rect: CGRect, handle: AreaHandle, to point: CGPoint, in bounds: CGRect) -> CGRect {
        let x = min(max(point.x, bounds.minX), bounds.maxX)
        let y = min(max(point.y, bounds.minY), bounds.maxY)
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if handle.movesLeft { minX = max(bounds.minX, min(x, maxX - minimumSide)) }
        if handle.movesRight { maxX = min(bounds.maxX, max(x, minX + minimumSide)) }
        if handle.movesBottom { minY = max(bounds.minY, min(y, maxY - minimumSide)) }
        if handle.movesTop { maxY = min(bounds.maxY, max(y, minY + minimumSide)) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Where the "Use This Area" / "Cancel" row goes so it is always fully on screen: below the
    /// area if it fits, else above it, else inside the area near its bottom edge. Always at
    /// least `margin` from the screen edges. View coordinates (bottom-left origin).
    nonisolated static func buttonRowOrigin(area: CGRect, row: CGSize, in bounds: CGRect,
                                            margin: CGFloat = 8, gap: CGFloat = 14) -> CGPoint {
        let x = min(max(area.midX - row.width / 2, bounds.minX + margin), bounds.maxX - row.width - margin)
        let below = area.minY - gap - row.height
        let above = area.maxY + gap
        let y: CGFloat
        if below >= bounds.minY + margin {
            y = below
        } else if above + row.height <= bounds.maxY - margin {
            y = above
        } else {
            y = min(max(area.minY + gap, bounds.minY + margin), bounds.maxY - row.height - margin)
        }
        return CGPoint(x: x, y: y)
    }

    /// `rect` moved by `delta`, without leaving `bounds`.
    nonisolated static func moved(_ rect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        var moved = rect.offsetBy(dx: delta.width, dy: delta.height)
        moved.origin.x = min(max(moved.minX, bounds.minX), bounds.maxX - rect.width)
        moved.origin.y = min(max(moved.minY, bounds.minY), bounds.maxY - rect.height)
        return moved
    }
}

private final class SelectionPanel: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }

    /// Esc is also the "Cancel Countdown" menu shortcut; catch Esc and Enter here before the menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let view = contentView as? SelectionView, view.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Keeps the panel over the menu bar instead of being pushed below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class SelectionView: NSView {
    /// Called when a newly drawn area is accepted, so the other displays drop theirs.
    var onBeginNewSelection: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    /// When true, releasing the mouse after drawing a new area confirms it right away.
    var confirmsWhenDrawn = false

    /// Current area in view coordinates (bottom-left origin), nil when none is drawn here.
    var selection: CGRect? {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private enum Drag {
        case drawing(from: CGPoint)
        case resizing(AreaHandle)
        /// Cursor position relative to the area's origin when it was grabbed.
        case moving(grab: CGSize)
    }

    private var drag: Drag?
    private var isDrawing: Bool {
        if case .drawing = drag { return true }
        return false
    }
    /// Area before the current drag, restored when a new drawing ends up too small.
    private var previous: CGRect?

    private static let edgeTolerance: CGFloat = 8
    private static let cornerTolerance: CGFloat = 14
    private static let handleSize: CGFloat = 8

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Keys

    /// Esc cancels, Enter confirms. Returns true when the key was used.
    func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: onCancel?(); return true
        case 36, 76: onConfirm?(); return true
        default: return false
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = clamped(convert(event.locationInWindow, from: nil))
        if let rect = selection {
            let buttons = buttonRects(for: rect)
            if buttons.use.contains(point) {
                onConfirm?()
                return
            }
            if buttons.cancel.contains(point) {
                onCancel?()
                return
            }
            if let handle = handle(at: point, in: rect) {
                drag = .resizing(handle)
                return
            }
            if rect.contains(point) {
                if event.clickCount == 2 {
                    onConfirm?()
                    return
                }
                drag = .moving(grab: CGSize(width: point.x - rect.minX, height: point.y - rect.minY))
                NSCursor.closedHand.set()
                return
            }
        }
        previous = selection
        drag = .drawing(from: point)
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch drag {
        case .drawing(let start):
            selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                               width: abs(point.x - start.x), height: abs(point.y - start.y))
        case .resizing(let handle):
            if let rect = selection {
                selection = AreaSelector.resized(rect, handle: handle, to: point, in: bounds)
            }
        case .moving(let grab):
            // Follows the grab point, so after pushing against an edge the area comes back with the cursor.
            if let rect = selection {
                let delta = CGSize(width: point.x - grab.width - rect.minX, height: point.y - grab.height - rect.minY)
                selection = AreaSelector.moved(rect, by: delta, in: bounds)
            }
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDrawing {
            if let rect = selection, rect.width >= AreaSelector.minimumSide, rect.height >= AreaSelector.minimumSide {
                selection = rect.integral
                onBeginNewSelection?()
                if confirmsWhenDrawn {
                    drag = nil
                    onConfirm?()
                    return
                }
            } else {
                // Too small: most likely a stray click. Keep the area there was before, if any.
                selection = previous
            }
        }
        drag = nil
        previous = nil
        window?.invalidateCursorRects(for: self)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    /// Corner within `cornerTolerance`, else an edge within `edgeTolerance`, else nil.
    private func handle(at point: CGPoint, in rect: CGRect) -> AreaHandle? {
        let corners: [(AreaHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: rect.minX, y: rect.maxY)), (.topRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.minY)), (.bottomRight, CGPoint(x: rect.maxX, y: rect.minY)),
        ]
        for (handle, corner) in corners where hypot(point.x - corner.x, point.y - corner.y) <= Self.cornerTolerance {
            return handle
        }
        let t = Self.edgeTolerance
        let withinX = point.x >= rect.minX - t && point.x <= rect.maxX + t
        let withinY = point.y >= rect.minY - t && point.y <= rect.maxY + t
        if withinY, abs(point.x - rect.minX) <= t { return .left }
        if withinY, abs(point.x - rect.maxX) <= t { return .right }
        if withinX, abs(point.y - rect.maxY) <= t { return .top }
        if withinX, abs(point.y - rect.minY) <= t { return .bottom }
        return nil
    }

    // MARK: Cursors

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        // While drawing, the area starts at 0×0: no edge or move zones until it is finished.
        guard let rect = selection, !isDrawing else { return }
        let t = Self.edgeTolerance
        addSafeCursorRect(rect.insetBy(dx: t, dy: t), .openHand)
        addSafeCursorRect(CGRect(x: rect.minX - t, y: rect.minY + t, width: 2 * t, height: rect.height - 2 * t), .resizeLeftRight)
        addSafeCursorRect(CGRect(x: rect.maxX - t, y: rect.minY + t, width: 2 * t, height: rect.height - 2 * t), .resizeLeftRight)
        addSafeCursorRect(CGRect(x: rect.minX + t, y: rect.maxY - t, width: rect.width - 2 * t, height: 2 * t), .resizeUpDown)
        addSafeCursorRect(CGRect(x: rect.minX + t, y: rect.minY - t, width: rect.width - 2 * t, height: 2 * t), .resizeUpDown)
        let buttons = buttonRects(for: rect)
        addSafeCursorRect(buttons.use, .pointingHand)
        addSafeCursorRect(buttons.cancel, .pointingHand)
    }

    /// AppKit throws (and the app aborts) on an empty, negative or null cursor rect, so
    /// only rects with a real size inside the view are added.
    private func addSafeCursorRect(_ rect: CGRect, _ cursor: NSCursor) {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return }
        let visible = rect.intersection(bounds)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return }
        addCursorRect(visible, cursor: cursor)
    }

    // MARK: Drawing

    private static let useTitle = "Use This Area  ⏎"
    private static let cancelTitle = "Cancel  esc"
    private static let buttonFontSize: CGFloat = 16

    private static func attributes(size: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white]
    }

    /// "Use This Area" and "Cancel" side by side, centered below the area, or inside its
    /// bottom edge when there is no room below.
    private func buttonRects(for rect: CGRect) -> (use: CGRect, cancel: CGRect) {
        func size(_ title: String) -> CGSize {
            let text = NSAttributedString(string: title, attributes: Self.attributes(size: Self.buttonFontSize)).size()
            return CGSize(width: text.width + 36, height: text.height + 18)
        }
        let use = size(Self.useTitle), cancel = size(Self.cancelTitle)
        let gap: CGFloat = 12
        let row = CGSize(width: use.width + gap + cancel.width, height: use.height)
        let origin = AreaSelector.buttonRowOrigin(area: rect, row: row, in: bounds)
        let x = origin.x, y = origin.y
        return (CGRect(origin: CGPoint(x: x, y: y), size: use),
                CGRect(origin: CGPoint(x: x + use.width + gap, y: y), size: cancel))
    }

    private func drawButton(_ title: String, in rect: CGRect, color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        let text = NSAttributedString(string: title, attributes: Self.attributes(size: Self.buttonFontSize))
        let size = text.size()
        text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()

        guard let rect = selection else {
            drawLabel("Drag to select the area to record · Esc to cancel",
                      at: CGPoint(x: bounds.midX, y: bounds.midY), size: 22, centered: true)
            return
        }
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        border.stroke()

        if !isDrawing {
            let s = Self.handleSize
            let points = [
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
            ]
            for point in points {
                let handle = NSBezierPath(ovalIn: CGRect(x: point.x - s / 2, y: point.y - s / 2, width: s, height: s))
                NSColor.white.setFill()
                handle.fill()
                NSColor.black.withAlphaComponent(0.5).setStroke()
                handle.lineWidth = 1
                handle.stroke()
            }
        }

        let size = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
        // Above the area, unless there is no room or the buttons went above it: then inside.
        let buttonsAbove = buttonRects(for: rect).use.minY >= rect.maxY
        let labelY = !buttonsAbove && rect.maxY + 10 <= bounds.height - 24 ? rect.maxY + 10 : rect.maxY - 28
        drawLabel(size, at: CGPoint(x: rect.minX + 4, y: labelY), size: 12, centered: false)

        if drag == nil {
            let buttons = buttonRects(for: rect)
            drawButton(Self.useTitle, in: buttons.use, color: .systemBlue)
            drawButton(Self.cancelTitle, in: buttons.cancel, color: NSColor.darkGray)
            // At the top of the screen; if the area reaches up there, next to the buttons
            // (below them if there is room, else above them) so it never covers them.
            let row = buttons.use.union(buttons.cancel)
            let hintY: CGFloat
            if rect.maxY < bounds.height - 100 {
                hintY = bounds.height - 60
            } else if row.minY - 30 >= 12 {
                hintY = row.minY - 24
            } else {
                hintY = row.maxY + 26
            }
            drawLabel("Drag the edges or corners to resize · drag inside to move",
                      at: CGPoint(x: bounds.midX, y: hintY), size: 16, centered: true)
        }
    }

    private func drawLabel(_ text: String, at point: CGPoint, size: CGFloat, centered: Bool) {
        let string = NSAttributedString(string: text, attributes: Self.attributes(size: size))
        let textSize = string.size()
        let origin = centered ? CGPoint(x: point.x - textSize.width / 2, y: point.y - textSize.height / 2) : point
        let background = CGRect(origin: origin, size: textSize).insetBy(dx: -8, dy: -4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: background, xRadius: 6, yRadius: 6).fill()
        string.draw(at: origin)
    }
}

/// Thin frame drawn just outside the chosen area so you can see what is being recorded.
/// It sits outside the captured rect and is also excluded from the capture filter.
final class AreaFramePanel: NSPanel {
    private static let inset: CGFloat = 4

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false   // must stay visible while you work in the app being recorded
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        contentView = FrameView()
    }

    /// Shows the frame around `area`; hides it when the area's display is gone.
    func show(_ area: CaptureArea, recording: Bool) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == area.displayID }) else {
            orderOut(nil)
            return
        }
        let cocoa = CGRect(x: screen.frame.minX + area.rect.minX,
                           y: screen.frame.maxY - area.rect.maxY,
                           width: area.rect.width, height: area.rect.height)
        setFrame(cocoa.insetBy(dx: -Self.inset, dy: -Self.inset), display: true)
        (contentView as? FrameView)?.recording = recording
        orderFrontRegardless()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private final class FrameView: NSView {
        var recording = false { didSet { needsDisplay = true } }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            path.lineWidth = 3
            if !recording { path.setLineDash([8, 5], count: 2, phase: 0) }
            (recording ? NSColor.systemRed : NSColor.systemBlue).setStroke()
            path.stroke()
        }
    }
}
