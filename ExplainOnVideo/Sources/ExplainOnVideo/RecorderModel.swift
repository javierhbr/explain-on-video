import AppKit
import AVFoundation
import ScreenCaptureKit

enum CaptureMode: String, CaseIterable, Identifiable {
    case pantalla = "Full Screen"
    case ventana = "Window"
    case area = "Area"
    var id: Self { self }
}

enum Phase: Equatable {
    case listo
    case cuentaAtras(Int)
    case grabando
    case enPausa
    case guardando
}

struct SourceOption: Identifiable, Hashable {
    let id: UInt32
    let name: String
}

struct DeviceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

/// Nivel del micrófono para los medidores del panel. Va aparte de `RecorderModel`
/// para que sus cambios frecuentes solo redibujen los medidores, no todo el panel.
@MainActor
final class MicMeterModel: ObservableObject {
    /// Nivel de 0 a 1, cuantizado para publicar solo cambios visibles.
    @Published private(set) var level: Double = 0
    /// Verdadero mientras el micrófono capta sonido por encima del ruido de fondo.
    @Published private(set) var hearing = false

    /// Devuelve true si algo cambió.
    @discardableResult
    func update(level: Double, hearing: Bool) -> Bool {
        guard level != self.level || hearing != self.hearing else { return false }
        if level != self.level { self.level = level }
        if hearing != self.hearing { self.hearing = hearing }
        return true
    }
}

/// Tiempo grabado para el cronómetro del panel; solo publica cuando cambia el segundo mostrado.
@MainActor
final class RecordingClock: ObservableObject {
    @Published private(set) var elapsed: TimeInterval = 0

    func update(_ value: TimeInterval) {
        if Int(value) != Int(elapsed) { elapsed = value }
    }
}

@MainActor
final class RecorderModel: ObservableObject {
    @Published var mode: CaptureMode = .pantalla { didSet { invalidateLabels(); updateAreaFrame() } }
    @Published var displays: [SourceOption] = [] { didSet { invalidateLabels() } }
    @Published var windows: [SourceOption] = [] { didSet { invalidateLabels() } }
    @Published var selectedDisplay: UInt32? { didSet { invalidateLabels() } }
    @Published var selectedWindow: UInt32? { didSet { invalidateLabels() } }
    /// Part of a display to record in `.area` mode (nil until the user selects one).
    @Published var selectedArea: CaptureArea? { didSet { invalidateLabels(); updateAreaFrame() } }

    @Published var cameras: [DeviceOption] = []
    @Published var microphones: [DeviceOption] = []
    @Published var selectedCamera: String? { didSet { if oldValue != selectedCamera { camera.use(deviceID: selectedCamera) } } }
    @Published var selectedMicrophone: String? { didSet { if oldValue != selectedMicrophone { micMonitor.use(deviceID: selectedMicrophone) } } }
    @Published var cameraEnabled = true { didSet { updateBubbleVisibility(); updateMicMonitor() } }
    @Published var microphoneEnabled = true { didSet { invalidateLabels(); updateMicMonitor(); updateBubbleMeterVisibility() } }
    /// Medidor del micrófono, observado solo por las vistas que lo muestran.
    let micMeter = MicMeterModel()
    /// Cronómetro de la grabación, observado solo por el texto del tiempo.
    let clock = RecordingClock()
    /// Nivel del micrófono de 0 a 1 para el medidor.
    var micLevel: Double { micMeter.level }
    /// Verdadero mientras el micrófono capta sonido por encima del ruido de fondo.
    var micHearing: Bool { micMeter.hearing }
    /// Pico de nivel observado (dB), útil para diagnóstico.
    private(set) var micPeakDB: Float = -160
    @Published var shape: BubbleShape = .burbuja { didSet { bubble.apply(shape: shape) } }
    @Published var animatedBorder = UserDefaults.standard.object(forKey: "burbuja.bordeAnimado") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(animatedBorder, forKey: "burbuja.bordeAnimado")
            bubble.bubbleView.setAnimatedBorder(animatedBorder)
        }
    }
    @Published var bubbleMicMeter = UserDefaults.standard.object(forKey: "burbuja.medidorMic") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(bubbleMicMeter, forKey: "burbuja.medidorMic")
            updateBubbleMeterVisibility()
            updateMicMonitor()
        }
    }
    @Published var resolution = VideoResolution(rawValue: UserDefaults.standard.string(forKey: "video.resolution") ?? "") ?? .p1080 {
        didSet { UserDefaults.standard.set(resolution.rawValue, forKey: "video.resolution") }
    }
    /// Option rows currently expanded in the main panel.
    @Published var expanded: Set<PanelSection> = []
    /// Nombre que el usuario da a la próxima grabación (se guarda en kebab-case).
    @Published var recordingName = ""
    @Published var teleprompterVisible = false { didSet { updateTeleprompterVisibility() } }
    let teleprompter = TeleprompterModel()

    @Published private(set) var phase: Phase = .listo {
        didSet {
            switch phase {
            case .grabando: bubble.bubbleView.setRecordingState(.recording)
            case .enPausa: bubble.bubbleView.setRecordingState(.paused)
            default: bubble.bubbleView.setRecordingState(.inactive)
            }
            // La cámara y el micrófono nunca se detienen durante cuenta atrás o grabación.
            if (oldValue == .listo) != (phase == .listo) { updateCaptureActivity() }
            updateAreaFrame()
        }
    }
    /// Tiempo exacto; la burbuja lo recibe directamente y el panel a través de `clock`.
    private var rawElapsed: TimeInterval = 0 {
        didSet {
            bubble.bubbleView.setElapsed(rawElapsed)
            clock.update(rawElapsed)
        }
    }
    var elapsed: TimeInterval { rawElapsed }
    @Published private(set) var lastSavedURL: URL?
    /// Audio-only .m4a saved next to the last video, when that option was on.
    @Published private(set) var lastSavedAudioURL: URL?
    /// Video frames the encoder dropped in the last recording (0 at the start of each one).
    @Published private(set) var lastDroppedFrames = 0
    @Published var separateAudio = UserDefaults.standard.bool(forKey: "audio.separateFile") {
        didSet { UserDefaults.standard.set(separateAudio, forKey: "audio.separateFile") }
    }
    /// Archivo que se está grabando ahora mismo (nil si no hay grabación).
    @Published private(set) var currentOutputURL: URL?
    @Published var message: String?
    @Published private(set) var screenAccessMissing = false

    weak var controlWindow: NSWindow?

    private let camera = CameraController()
    private let micMonitor = MicLevelMonitor()
    private var micTimer: Timer?
    private var lastHeardAt = Date.distantPast
    /// Nivel suavizado sin cuantizar.
    private var smoothedMicLevel: Double = 0
    /// App oculta (⌘H) o ventana principal minimizada/tapada: sin grabación en curso,
    /// la cámara y el medidor se pausan para no mantener los indicadores de privacidad.
    private var appHidden = false
    private var controlWindowHidden = false
    private var visibilityObservers: [NSObjectProtocol] = []
    /// Etiquetas de resolución ya calculadas para la fuente actual.
    private var labelCache: [VideoResolution: String] = [:]
    private lazy var bubble = CameraBubblePanel(session: camera.session)
    private lazy var teleprompterPanel: TeleprompterPanel = {
        let panel = TeleprompterPanel(model: teleprompter) { [weak self] in self?.placeTeleprompterNearBubble() }
        panel.onClose = { [weak self] in
            guard let self, self.teleprompterVisible else { return }
            self.teleprompter.pauseScrolling()
            self.teleprompterVisible = false
        }
        return panel
    }()
    private let countdown = CountdownOverlay()
    private let areaSelector = AreaSelector()
    private lazy var areaFrame = AreaFramePanel()
    private var recorder: ScreenRecorder?
    private var countdownTask: Task<Void, Never>?
    private var ticker: Timer?
    private var accumulated: TimeInterval = 0
    private var segmentStart: Date?
    private var scContent: SCShareableContent? { didSet { invalidateLabels() } }

    var isBusy: Bool { phase != .listo }

    // MARK: - Arranque

    /// Opens the permission check window (set by the app delegate).
    var onShowPermissions: (() -> Void)?
    func showPermissions() { onShowPermissions?() }

    /// Permissions are requested from the permission check window, not here.
    func prepare() async {
        observeVisibility()
        loadDevices()
        camera.use(deviceID: selectedCamera)
        bubble.bubbleView.setAnimatedBorder(animatedBorder)
        bubble.bubbleView.onTogglePause = { [weak self] in self?.togglePause() }
        updateBubbleVisibility()
        micMonitor.use(deviceID: selectedMicrophone)
        updateMicMonitor()
        updateBubbleMeterVisibility()
        screenAccessMissing = !CGPreflightScreenCaptureAccess()
        await refreshSources()
    }

    /// Camera or microphone access was just granted: start the devices without a restart.
    func devicesGranted() {
        loadDevices()
        camera.use(deviceID: selectedCamera)
        micMonitor.use(deviceID: selectedMicrophone)
        updateCaptureActivity()
    }

    func loadDevices() {
        let videoDevices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
        let audioDevices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio, position: .unspecified
        ).devices
        cameras = videoDevices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
        microphones = audioDevices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
        if selectedCamera == nil || !cameras.contains(where: { $0.id == selectedCamera }) {
            selectedCamera = AVCaptureDevice.default(for: .video)?.uniqueID ?? cameras.first?.id
        }
        if selectedMicrophone == nil || !microphones.contains(where: { $0.id == selectedMicrophone }) {
            selectedMicrophone = AVCaptureDevice.default(for: .audio)?.uniqueID ?? microphones.first?.id
        }
    }

    func refreshSources() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            scContent = content
            displays = content.displays.enumerated().map { index, display in
                SourceOption(id: display.displayID, name: "Display \(index + 1) (\(display.width)×\(display.height))")
            }
            let ownBundle = Bundle.main.bundleIdentifier
            windows = content.windows
                .filter { window in
                    window.windowLayer == 0
                        && window.frame.width > 80 && window.frame.height > 60
                        && !(window.title ?? "").isEmpty
                        && window.owningApplication?.bundleIdentifier != ownBundle
                }
                .map { window in
                    let app = window.owningApplication?.applicationName ?? "App"
                    return SourceOption(id: window.windowID, name: "\(app) — \(window.title ?? "")")
                }
            screenAccessMissing = displays.isEmpty
            if selectedDisplay == nil || !displays.contains(where: { $0.id == selectedDisplay }) {
                selectedDisplay = displays.first?.id
            }
            if selectedWindow == nil || !windows.contains(where: { $0.id == selectedWindow }) {
                selectedWindow = windows.first?.id
            }
            if let area = selectedArea {
                // Drop the area if its display is gone or no longer fits it (resolution change).
                let display = content.displays.first { $0.displayID == area.displayID }
                let fitted = display.map { area.rect.intersection(CGRect(origin: .zero, size: $0.frame.size)) }
                if let fitted, fitted.width >= AreaSelector.minimumSide, fitted.height >= AreaSelector.minimumSide {
                    if fitted != area.rect { selectedArea = CaptureArea(displayID: area.displayID, rect: fitted) }
                } else {
                    selectedArea = nil
                }
            }
        } catch {
            displays = []
            windows = []
            screenAccessMissing = true
        }
    }

    // MARK: - Visibilidad

    private func observeVisibility() {
        guard visibilityObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let appEvents: [(Notification.Name, Bool)] = [
            (NSApplication.didHideNotification, true), (NSApplication.didUnhideNotification, false),
        ]
        for (name, hidden) in appEvents {
            visibilityObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.appHidden = hidden
                    self?.updateCaptureActivity()
                }
            })
        }
        let windowEvents: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ]
        for name in windowEvents {
            visibilityObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow, window === self.controlWindow else { return }
                    self.controlWindowHidden = window.isMiniaturized || !window.occlusionState.contains(.visible)
                    self.updateCaptureActivity()
                }
            })
        }
        visibilityObservers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateLabels()
                self?.objectWillChange.send()
            }
        })
    }

    /// Arranca o pausa la cámara y el medidor según la visibilidad y la fase.
    private func updateCaptureActivity() {
        updateCameraSession()
        updateMicMonitor()
    }

    // MARK: - Burbuja

    private func updateBubbleVisibility() {
        if cameraEnabled {
            bubble.orderFrontRegardless()
        } else {
            bubble.orderOut(nil)
        }
        updateCameraSession()
    }

    private func updateCameraSession() {
        if cameraEnabled && (isBusy || !appHidden) {
            camera.start()
        } else {
            camera.stop()
        }
    }

    // MARK: - Medidor del micrófono

    private func updateMicMonitor() {
        // Durante cuenta atrás o grabación sigue siempre activo (lo usa el medidor de la burbuja).
        // Sin grabar, sigue mientras se vea el panel o el medidor de la burbuja.
        let bubbleMeterVisible = cameraEnabled && bubbleMicMeter
        guard microphoneEnabled, isBusy || (!appHidden && (!controlWindowHidden || bubbleMeterVisible)) else {
            micTimer?.invalidate()
            micTimer = nil
            micMonitor.stop()
            smoothedMicLevel = 0
            micMeter.update(level: 0, hearing: false)
            bubble.bubbleView.setMicLevel(0, hearing: false)
            return
        }
        micMonitor.start()
        guard micTimer == nil else { return }
        // Modo .common: el medidor sigue vivo con un menú abierto o al arrastrar una ventana.
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleMicLevel() }
        }
        RunLoop.main.add(timer, forMode: .common)
        micTimer = timer
    }

    private func sampleMicLevel() {
        let db = micMonitor.averagePowerDB
        micPeakDB = max(micPeakDB, db)
        // -50 dB (silencio de sala) … -5 dB (voz fuerte) → 0 … 1
        let target = Double(min(max((db + 50) / 45, 0), 1))
        // Sube rápido y baja suave para que el medidor sea legible.
        var smoothed = target > smoothedMicLevel ? target : smoothedMicLevel * 0.8 + target * 0.2
        if smoothed < 0.01 { smoothed = 0 }   // la caída exponencial nunca llega sola a cero
        smoothedMicLevel = smoothed
        if db > -40 { lastHeardAt = Date() }
        let hearing = Date().timeIntervalSince(lastHeardAt) < 0.6
        // Pasos de 1/32: solo se publica cuando el medidor cambiaría de verdad.
        let level = (smoothed * 32).rounded() / 32
        guard micMeter.update(level: level, hearing: hearing) else { return }
        if bubbleMicMeter, cameraEnabled, bubble.isVisible { bubble.bubbleView.setMicLevel(level, hearing: hearing) }
    }

    private func updateBubbleMeterVisibility() {
        bubble.bubbleView.setMicMeterVisible(bubbleMicMeter && microphoneEnabled)
    }

    // MARK: - Teleprompter

    private func updateTeleprompterVisibility() {
        if teleprompterVisible {
            if !teleprompterPanel.isVisible { placeTeleprompterNearBubble() }
            teleprompterPanel.orderFrontRegardless()
        } else if teleprompterPanel.isVisible {
            teleprompter.flushScriptSave()
            teleprompter.pauseScrolling()
            teleprompterPanel.orderOut(nil)
        }
    }

    /// Sitúa el teleprompter encima de la burbuja (o a su lado si no cabe),
    /// para leer mirando cerca de la cámara.
    func placeTeleprompterNearBubble() {
        let anchor = bubble.frame
        let area = (bubble.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = teleprompterPanel.frame.size
        var origin = NSPoint(x: anchor.minX, y: anchor.maxY + 12)
        if origin.y + size.height > area.maxY {
            origin = NSPoint(x: anchor.maxX + 12, y: anchor.maxY - size.height)
        }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        teleprompterPanel.setFrameOrigin(origin)
        if teleprompterVisible { teleprompterPanel.orderFrontRegardless() }
    }

    /// Coloca la burbuja en la esquina inferior izquierda de la ventana a grabar.
    private func placeBubble(inside windowFrame: CGRect) {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        // SCWindow.frame usa origen arriba-izquierda; AppKit usa abajo-izquierda.
        let cocoaMinY = primaryHeight - windowFrame.maxY
        var frame = bubble.frame
        let side = min(frame.width, windowFrame.width * 0.4, windowFrame.height * 0.5)
        frame.size = NSSize(width: side, height: side / bubble.bubbleView.shape.aspect)
        frame.origin = NSPoint(x: windowFrame.minX + 24, y: cocoaMinY + 24)
        bubble.setFrame(frame, display: true)
    }

    // MARK: - Area

    /// Covers every display so the user can draw the part to record, or resize and move the
    /// current one. Only before recording: from the countdown on, the area is locked.
    /// Switches to `.area` on success.
    func selectArea() {
        guard phase == .listo, !areaSelector.isActive else { return }
        areaFrame.orderOut(nil)
        areaSelector.begin(initial: selectedArea) { [weak self] area in
            guard let self else { return }
            if let area {
                self.selectedArea = area
                self.mode = .area
            }
            self.updateAreaFrame()
            self.controlWindow?.makeKeyAndOrderFront(nil)
            Task { await self.refreshSources() }
        }
    }

    /// e.g. "1280×720 on Display 2", or nil when no area is selected.
    var areaDescription: String? {
        guard let area = selectedArea else { return nil }
        let index = displays.firstIndex { $0.id == area.displayID }
        let display = index.map { "Display \($0 + 1)" } ?? "a disconnected display"
        return "\(Int(area.rect.width))×\(Int(area.rect.height)) on \(display)"
    }

    /// The dashed frame (red while recording) shows the selected area in `.area` mode.
    private func updateAreaFrame() {
        guard mode == .area, let area = selectedArea, !areaSelector.isActive else {
            areaFrame.orderOut(nil)
            return
        }
        areaFrame.show(area, recording: phase == .grabando || phase == .enPausa)
    }

    // MARK: - Grabación

    func startWithCountdown() {
        // Not while the area is being adjusted: the area is fixed once the countdown starts.
        guard phase == .listo, !areaSelector.isActive else { return }
        if mode == .area, selectedArea == nil {
            selectArea()
            return
        }
        if recordingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let name = askForRecordingName() else { return }
            recordingName = name
        }
        message = nil
        if mode == .area, cameraEnabled, let area = selectedArea,
           let display = scContent?.displays.first(where: { $0.displayID == area.displayID }) {
            placeBubble(inside: area.rect.offsetBy(dx: display.frame.minX, dy: display.frame.minY))
        }
        if mode == .ventana, cameraEnabled, let target = scContent?.windows.first(where: { $0.windowID == selectedWindow }) {
            placeBubble(inside: target.frame)
        }
        let screen = targetScreen()
        countdownTask = Task { [weak self] in
            guard let self else { return }
            for value in stride(from: 3, through: 1, by: -1) {
                self.phase = .cuentaAtras(value)
                self.countdown.show(value, on: screen)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
            }
            self.countdown.hide()
            if Task.isCancelled {
                self.phase = .listo
                return
            }
            await self.beginRecording()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown.hide()
        phase = .listo
    }

    private func beginRecording() async {
        lastDroppedFrames = 0
        do {
            // Contenido fresco: incluye la burbuja y la ventana de control ya visibles.
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            scContent = content
            let options = try makeOptions(content: content)
            currentOutputURL = options.outputURL
            let recorder = ScreenRecorder()
            recorder.onStreamError = { [weak self] error in
                Task { @MainActor in
                    self?.message = "Capture stopped: \(error.localizedDescription)"
                    await self?.stop()
                }
            }
            try await recorder.start(options)
            self.recorder = recorder
            accumulated = 0
            segmentStart = Date()
            rawElapsed = 0
            phase = .grabando
            startTicker()
        } catch {
            currentOutputURL = nil
            phase = .listo
            message = "Could not start recording: \(error.localizedDescription)"
        }
    }

    private func makeOptions(content: SCShareableContent) throws -> ScreenRecorder.Options {
        // Ventanas propias que nunca deben salir en el vídeo.
        let hidden: [NSWindow?] = [controlWindow, teleprompterVisible ? teleprompterPanel : nil,
                                   mode == .area ? areaFrame : nil]
        let ownWindows = hidden.compactMap { $0 }.compactMap { window in
            content.windows.first { $0.windowID == CGWindowID(window.windowNumber) }
        }
        let bubbleWindow = cameraEnabled
            ? content.windows.first { $0.windowID == CGWindowID(bubble.windowNumber) }
            : nil

        // Every window of this app stays out of the video, including ones opened after the
        // capture starts (the teleprompter, for example), except the camera bubble. The list of
        // visible windows above is only a fallback if the app is missing from `content`.
        let ownApp = content.applications.first { $0.processID == ProcessInfo.processInfo.processIdentifier }
        func displayFilter(_ display: SCDisplay) -> SCContentFilter {
            guard let ownApp else { return SCContentFilter(display: display, excludingWindows: ownWindows) }
            return SCContentFilter(display: display, excludingApplications: [ownApp],
                                   exceptingWindows: [bubbleWindow].compactMap { $0 })
        }

        let filter: SCContentFilter
        var sourceRect: CGRect?
        var pointSize: CGSize

        switch mode {
        case .pantalla:
            guard let display = content.displays.first(where: { $0.displayID == selectedDisplay }) ?? content.displays.first else {
                throw NSError(domain: "ExplainOnVideo", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display is available."])
            }
            filter = displayFilter(display)
            pointSize = display.frame.size
        case .ventana:
            guard let window = content.windows.first(where: { $0.windowID == selectedWindow }) else {
                throw NSError(domain: "ExplainOnVideo", code: 2, userInfo: [NSLocalizedDescriptionKey: "The selected window is no longer available. Click “Refresh”."])
            }
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            guard let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else {
                throw NSError(domain: "ExplainOnVideo", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not find the window's display."])
            }
            // Solo la ventana elegida y la burbuja, recortado al tamaño de la ventana.
            filter = SCContentFilter(display: display, including: [window] + [bubbleWindow].compactMap { $0 })
            let rect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                .intersection(CGRect(origin: .zero, size: display.frame.size))
            sourceRect = rect
            pointSize = rect.size
        case .area:
            guard let area = selectedArea,
                  let display = content.displays.first(where: { $0.displayID == area.displayID }) else {
                throw NSError(domain: "ExplainOnVideo", code: 4, userInfo: [NSLocalizedDescriptionKey: "Select an area to record first."])
            }
            // Whole display minus our own windows (the bubble stays), cropped to the area.
            filter = displayFilter(display)
            let rect = area.rect.intersection(CGRect(origin: .zero, size: display.frame.size))
            guard !rect.isNull, rect.width >= 2, rect.height >= 2 else {
                throw NSError(domain: "ExplainOnVideo", code: 5, userInfo: [NSLocalizedDescriptionKey: "The selected area is outside its display. Select it again."])
            }
            sourceRect = rect
            pointSize = rect.size
        }

        let scale = CGFloat(filter.pointPixelScale)
        let pixelSize = resolution.outputSize(for: CGSize(width: pointSize.width * scale, height: pointSize.height * scale))

        let outputURL = try Self.newOutputURL(name: recordingName)
        return ScreenRecorder.Options(
            filter: filter,
            sourceRect: sourceRect,
            pixelSize: pixelSize,
            videoBitrate: VideoResolution.videoBitrate(for: pixelSize),
            microphoneID: microphoneEnabled ? (selectedMicrophone ?? AVCaptureDevice.default(for: .audio)?.uniqueID) : nil,
            outputURL: outputURL,
            separateAudioURL: microphoneEnabled && separateAudio
                ? outputURL.deletingPathExtension().appendingPathExtension("m4a") : nil
        )
    }

    // MARK: - Resolution and size estimate

    /// Pixel size of the currently selected display or window (nil until sources load).
    func currentSourcePixelSize() -> CGSize? {
        guard let content = scContent else { return nil }
        switch mode {
        case .pantalla:
            guard let display = content.displays.first(where: { $0.displayID == selectedDisplay }) ?? content.displays.first
            else { return nil }
            let scale = backingScale(for: display.displayID)
            return CGSize(width: display.frame.width * scale, height: display.frame.height * scale)
        case .ventana:
            guard let window = content.windows.first(where: { $0.windowID == selectedWindow }) else { return nil }
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            let displayID = content.displays.first(where: { $0.frame.contains(center) })?.displayID
            let scale = displayID.map(backingScale(for:)) ?? 2
            return CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
        case .area:
            guard let area = selectedArea else { return nil }
            let scale = backingScale(for: area.displayID)
            return CGSize(width: area.rect.width * scale, height: area.rect.height * scale)
        }
    }

    private func backingScale(for displayID: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        }?.backingScaleFactor ?? 2
    }

    /// e.g. "1080p — 1662×1080 · up to ~38 MB/min"
    /// Se calcula una vez por fuente; cambiar modo, fuente, micrófono o pantallas lo invalida.
    func label(for option: VideoResolution) -> String {
        if let cached = labelCache[option] { return cached }
        let label: String
        if let source = currentSourcePixelSize() {
            let size = option.outputSize(for: source)
            let mb = VideoResolution.megabytesPerMinute(for: size, withAudio: microphoneEnabled)
            label = "\(option.rawValue) — \(Int(size.width))×\(Int(size.height)) · up to ~\(Self.formatMB(mb))/min"
        } else {
            label = option.rawValue
        }
        labelCache[option] = label
        return label
    }

    private func invalidateLabels() { labelCache.removeAll() }

    static func formatMB(_ mb: Double) -> String {
        mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : String(format: "%.0f MB", mb)
    }

    func togglePause() {
        guard let recorder else { return }
        switch phase {
        case .grabando:
            recorder.pause()
            if let segmentStart { accumulated += Date().timeIntervalSince(segmentStart) }
            segmentStart = nil
            phase = .enPausa
        case .enPausa:
            recorder.resume()
            segmentStart = Date()
            phase = .grabando
        default:
            break
        }
    }

    func stop() async {
        guard let recorder, phase == .grabando || phase == .enPausa else { return }
        self.recorder = nil
        if let segmentStart { accumulated += Date().timeIntervalSince(segmentStart) }
        segmentStart = nil
        rawElapsed = accumulated
        stopTicker()
        phase = .guardando
        do {
            let result = try await recorder.stop()
            lastSavedURL = result.videoURL
            lastSavedAudioURL = result.audioURL
            lastDroppedFrames = result.droppedVideoFrames
            message = Self.savedMessage(hasSeparateAudio: result.audioURL != nil,
                                        audioError: result.audioError,
                                        droppedFrames: result.droppedVideoFrames)
            recordingName = ""   // la próxima grabación pedirá un nombre nuevo
        } catch {
            message = error.localizedDescription
        }
        currentOutputURL = nil
        phase = .listo
    }

    /// Message shown after a recording is saved.
    static func savedMessage(hasSeparateAudio: Bool, audioError: String?, droppedFrames: Int) -> String {
        var text: String
        if let audioError {
            let detail = audioError.trimmingCharacters(in: .whitespacesAndNewlines)
            text = "Video saved, but the separate audio file failed: \(detail)"
            if let last = detail.last, !".!?".contains(last) { text += "." }
        } else {
            text = hasSeparateAudio
                ? "Video and separate audio saved to the recordings folder."
                : "Video saved to the recordings folder."
        }
        if droppedFrames > 0 {
            let frames = droppedFrames == 1 ? "1 video frame was" : "\(droppedFrames) video frames were"
            text += " \(frames) dropped because the encoder fell behind."
        }
        return text
    }

    // MARK: - Archivo

    /// Ruta de la carpeta de grabaciones, calculada una sola vez (sin tocar el disco).
    static let recordingsFolderURL: URL = {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return movies.appendingPathComponent("ExplainOnVideo", isDirectory: true)
    }()

    /// Crea la carpeta si hace falta. Solo se llama antes de grabar o al abrirla.
    static func recordingsFolder() throws -> URL {
        try FileManager.default.createDirectory(at: recordingsFolderURL, withIntermediateDirectories: true)
        return recordingsFolderURL
    }

    static func newOutputURL(name: String, date: Date = Date()) throws -> URL {
        try recordingsFolder().appendingPathComponent(fileName(for: name, date: date))
    }

    /// "Demo del Producto Ñ" → "demo-del-producto-n-2026-10-23-093012.mov"
    static func fileName(for name: String, date: Date = Date()) -> String {
        let base = kebabCase(name)
        return "\(base.isEmpty ? "recording" : base)-\(fileDateFormatter.string(from: date)).mov"
    }

    private static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    /// Minúsculas, sin acentos, y cualquier separador convertido en un solo guion.
    static func kebabCase(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "es"))
            .lowercased()
        var result = ""
        var needsDash = false
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if needsDash, !result.isEmpty { result += "-" }
                result.unicodeScalars.append(scalar)
                needsDash = false
            } else {
                needsDash = true
            }
        }
        return String(result.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    var recordingsFolderPath: String { Self.recordingsFolderDisplayPath }

    static let recordingsFolderDisplayPath = recordingsFolderURL.path
        .replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")

    /// Pide el nombre de la grabación. Devuelve nil si el usuario cancela.
    private func askForRecordingName() -> String? {
        let alert = NSAlert()
        alert.messageText = "What is this recording called?"
        alert.informativeText = "It will be used in the file name, in lowercase with hyphens."
        alert.addButton(withTitle: "Record")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "e.g. Product demo"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "recording" : name
    }

    func openRecordingsFolder() {
        guard let folder = try? Self.recordingsFolder() else { return }
        NSWorkspace.shared.open(folder)
    }

    /// Lleva la burbuja a la esquina inferior izquierda de la pantalla principal.
    func resetBubblePosition() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        bubble.setFrameOrigin(NSPoint(x: area.minX + 40, y: area.minY + 40))
        if cameraEnabled { bubble.orderFrontRegardless() }
    }

    enum PrivacyPane: String {
        case pantalla = "Privacy_ScreenCapture"
        case camara = "Privacy_Camera"
        case microfono = "Privacy_Microphone"
    }

    func openPrivacySettings(_ pane: PrivacyPane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// macOS solo aplica el permiso de pantalla al abrir de nuevo la app.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func revealLastVideo() {
        guard let lastSavedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastSavedURL])
    }

    func openLastVideo() {
        guard let lastSavedURL else { return }
        NSWorkspace.shared.open(lastSavedURL)
    }

    func saveLastVideoAs() {
        guard let source = lastSavedURL else { return }
        let panel = NSSavePanel()
        panel.title = "Save Video As"
        panel.prompt = "Save"
        panel.nameFieldStringValue = source.lastPathComponent
        panel.allowedContentTypes = [.quickTimeMovie]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        saveCopy(of: source, to: destination)
    }

    /// Copia `source` en `destination` (reemplazándolo de forma atómica si existe).
    /// Deja el resultado en `message` y devuelve true si la copia se guardó.
    @discardableResult
    func saveCopy(of source: URL, to destination: URL) -> Bool {
        // Elegir el propio original lo borraría al "reemplazarlo": no se hace nada.
        guard destination.standardizedFileURL.resolvingSymlinksInPath()
                != source.standardizedFileURL.resolvingSymlinksInPath() else {
            message = "That is the original video; choose another name or folder for the copy."
            return false
        }
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: destination.path) {
                // El panel ya pidió confirmación. Se copia primero a un temporal en la misma
                // carpeta y luego se reemplaza: si algo falla, el destino anterior sigue intacto.
                let temp = destination.deletingLastPathComponent()
                    .appendingPathComponent(".\(UUID().uuidString)-\(destination.lastPathComponent)")
                try fileManager.copyItem(at: source, to: temp)
                do {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: temp)
                } catch {
                    try? fileManager.removeItem(at: temp)
                    throw error
                }
            } else {
                try fileManager.copyItem(at: source, to: destination)
            }
            message = "Copy saved to \(destination.path)"
            return true
        } catch {
            message = "Could not save the copy: \(error.localizedDescription)"
            return false
        }
    }

    #if SELFTEST
    /// Verdadero si el temporizador del medidor del micrófono está activo.
    func selftestMicMonitorRunning() -> Bool {
        micTimer?.isValid ?? false
    }

    /// Simula que la ventana de control queda tapada/minimizada (o vuelve a verse),
    /// igual que el observador de oclusión.
    func selftestSetControlWindowHidden(_ hidden: Bool) {
        controlWindowHidden = hidden
        updateCaptureActivity()
    }
    #endif

    // MARK: - Temporizador

    private func startTicker() {
        stopTicker()
        // Modo .common: el cronómetro no se congela con un menú abierto o al arrastrar.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let running = self.segmentStart.map { Date().timeIntervalSince($0) } ?? 0
                self.rawElapsed = self.accumulated + running
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func targetScreen() -> NSScreen? {
        let displayID: CGDirectDisplayID?
        if mode == .ventana, let window = scContent?.windows.first(where: { $0.windowID == selectedWindow }) {
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            displayID = scContent?.displays.first(where: { $0.frame.contains(center) })?.displayID
        } else if mode == .area, let area = selectedArea {
            displayID = area.displayID
        } else {
            displayID = selectedDisplay
        }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        } ?? NSScreen.main
    }
}
