import AppKit
import SwiftUI

/// Estado del teleprompter: guion, tamaño de letra, velocidad y desplazamiento.
@MainActor
final class TeleprompterModel: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Se guarda con un pequeño retraso para no escribir en UserDefaults en cada tecla.
    @Published var script: String { didSet { scheduleScriptSave() } }
    @Published var fontSize: Double { didSet { defaults.set(fontSize, forKey: "teleprompter.tamano") } }
    /// Puntos por segundo.
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "teleprompter.velocidad") } }
    @Published var editing: Bool
    @Published private(set) var isScrolling = false
    @Published private(set) var offset: CGFloat = 0
    var textHeight: CGFloat = 0

    private var timer: Timer?
    private var lastTick: Date?
    private var saveTimer: Timer?

    init() {
        script = defaults.string(forKey: "teleprompter.guion") ?? ""
        fontSize = defaults.object(forKey: "teleprompter.tamano") as? Double ?? 30
        speed = defaults.object(forKey: "teleprompter.velocidad") as? Double ?? 40
        editing = (defaults.string(forKey: "teleprompter.guion") ?? "").isEmpty
        // Al salir, guarda el último texto aunque el retraso no haya vencido.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushScriptSave() }
        }
    }

    private func scheduleScriptSave() {
        saveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushScriptSave() }
        }
        RunLoop.main.add(timer, forMode: .common)
        saveTimer = timer
    }

    /// Escribe ya el guion pendiente (al cerrar el panel o salir de la app).
    func flushScriptSave() {
        guard saveTimer != nil else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        defaults.set(script, forKey: "teleprompter.guion")
    }

    func toggleScrolling() {
        isScrolling ? pauseScrolling() : startScrolling()
    }

    func startScrolling() {
        guard !script.isEmpty else { return }
        editing = false
        if offset >= textHeight, textHeight > 0 { offset = 0 }
        isScrolling = true
        lastTick = Date()
        timer?.invalidate()
        // Modo .common: sigue avanzando con un menú abierto o mientras se arrastra una ventana.
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pauseScrolling() {
        isScrolling = false
        timer?.invalidate()
        timer = nil
    }

    func restart() {
        offset = 0
    }

    func toggleEditing() {
        pauseScrolling()
        editing.toggle()
    }

    private func tick() {
        let now = Date()
        let delta = now.timeIntervalSince(lastTick ?? now)
        lastTick = now
        offset += CGFloat(speed * delta)
        if textHeight > 0, offset >= textHeight {
            offset = textHeight
            pauseScrolling()
        }
    }
}

private struct TextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct TeleprompterView: View {
    @ObservedObject var model: TeleprompterModel
    var placeNearCamera: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if model.editing {
                editor
            } else {
                reader
            }
            controls
        }
        .padding(12)
        .frame(minWidth: 340, minHeight: 240)
        .background(Color.black.opacity(0.88))
        .environment(\.colorScheme, .dark)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.script)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            if model.script.isEmpty {
                Text("Paste or type your script here…")
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    private var reader: some View {
        GeometryReader { geometry in
            Text(model.script)
                .font(.system(size: model.fontSize, weight: .medium))
                .foregroundStyle(.white)
                .lineSpacing(model.fontSize * 0.25)
                .frame(width: geometry.size.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { text in
                    Color.clear.preference(key: TextHeightKey.self, value: text.size.height)
                })
                // La línea de lectura queda a un tercio de la altura.
                .offset(y: geometry.size.height / 3 - model.offset)
        }
        .clipped()
        .overlay(alignment: .top) {
            GeometryReader { geometry in
                Rectangle()
                    .fill(Color.yellow.opacity(0.5))
                    .frame(height: 2)
                    .offset(y: geometry.size.height / 3)
            }
            .allowsHitTesting(false)
        }
        .onPreferenceChange(TextHeightKey.self) { model.textHeight = $0 }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                Button(model.editing ? "Read" : "Edit") { model.toggleEditing() }
                Button {
                    model.toggleScrolling()
                } label: {
                    Label(model.isScrolling ? "Pause" : "Scroll",
                          systemImage: model.isScrolling ? "pause.fill" : "play.fill")
                }
                .disabled(model.script.isEmpty)
                Button {
                    model.restart()
                } label: {
                    Label("Start", systemImage: "backward.end.fill")
                }
                Spacer()
                Button("Next to Camera", action: placeNearCamera)
            }
            HStack {
                Text("Size").frame(width: 70, alignment: .leading)
                Slider(value: $model.fontSize, in: 16...72)
                Text("\(Int(model.fontSize))").monospacedDigit().frame(width: 30)
            }
            HStack {
                Text("Speed").frame(width: 70, alignment: .leading)
                Slider(value: $model.speed, in: 5...200)
                Text("\(Int(model.speed))").monospacedDigit().frame(width: 30)
            }
        }
        .font(.callout)
    }
}

/// Panel flotante, movible y redimensionable. Se excluye de las grabaciones.
final class TeleprompterPanel: NSPanel, NSWindowDelegate {
    var onClose: (() -> Void)?
    private let model: TeleprompterModel

    init(model: TeleprompterModel, placeNearCamera: @escaping () -> Void) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Teleprompter"
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 340, height: 260)
        contentView = NSHostingView(rootView: TeleprompterView(model: model, placeNearCamera: placeNearCamera))
        delegate = self
    }

    /// The panel does not activate the app by itself (so it can be used while another
    /// app is in front). When editing the script, activate the app so ⌘V, ⌘C and
    /// the Edit menu go to the teleprompter instead of the app in front.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !NSApp.isActive, MainActor.assumeIsolated({ model.editing }) {
            NSApp.activate(ignoringOtherApps: true)
            makeKey()
        }
        super.sendEvent(event)
    }

    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { model.flushScriptSave() }
        onClose?()
    }
}
