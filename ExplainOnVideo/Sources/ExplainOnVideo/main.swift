import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = RecorderModel()
    private var window: NSWindow?
    private lazy var menu = AppMenu(model: model)
    private let permissions = PermissionsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.install()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 480),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ExplainOnVideo"
        window.contentView = NSHostingView(rootView: ControlView(model: model, permissions: permissions.model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        model.controlWindow = window
        NSApp.activate(ignoringOtherApps: true)
        model.onShowPermissions = { [weak self] in self?.permissions.show() }
        permissions.model.onDevicesGranted = { [weak self] in self?.model.devicesGranted() }
        Task {
            await model.prepare()
            // First open, or something was turned off: show the permission check.
            if !permissions.model.allGranted {
                permissions.show()
            }
            #if SELFTEST
            if let index = CommandLine.arguments.firstIndex(of: "--autoprueba-ui"),
               CommandLine.arguments.count > index + 1 {
                let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1])
                // The in-app system check as the real, signed app sees it.
                permissions.model.refresh()
                let lines = permissions.model.checks.map { "\($0.level) | \($0.title) | \($0.detail)" }
                    + ["overall: \(permissions.model.overall) - \(permissions.model.summary)",
                       "camera=\(permissions.model.camera) microphone=\(permissions.model.microphone) screen=\(permissions.model.screen)"]
                try? lines.joined(separator: "\n").write(to: directory.appendingPathComponent("checks.txt"), atomically: true, encoding: .utf8)
                await runUITest(model: model, directory: directory)
            }
            #endif
        }
    }

    /// Al volver de Ajustes del Sistema, vuelve a comprobar el permiso de pantalla.
    func applicationDidBecomeActive(_ notification: Notification) {
        permissions.model.refresh()   // the user may have changed something in System Settings
        guard model.screenAccessMissing, !model.isBusy else { return }
        Task { await model.refreshSources() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: - Closing during a recording

    /// Closing the main window quits the app, so route it through the same check.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch model.phase {
        case .grabando, .enPausa, .guardando:
            NSApp.terminate(nil)
            return false
        default:
            return true
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch model.phase {
        case .listo:
            return .terminateNow
        case .cuentaAtras:
            model.cancelCountdown()   // nothing has been recorded yet
            return .terminateNow
        case .guardando:
            finishSavingThenQuit()
            return .terminateLater
        case .grabando, .enPausa:
            // Pause first so the alert itself is not captured in the video.
            let wasRecording = model.phase == .grabando
            if wasRecording { model.togglePause() }
            guard confirmStopAndQuit() else {
                if wasRecording { model.togglePause() }
                return .terminateCancel
            }
            Task {
                let destination = model.currentOutputURL
                await model.stop()
                if let destination, !FileManager.default.fileExists(atPath: destination.path) {
                    showSaveFailedAlert()
                }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    private func confirmStopAndQuit() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "A recording is in progress"
        var details = "If you quit now, the recording will stop and the video will be saved."
        if let url = model.currentOutputURL {
            let path = url.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
            details += "\n\nIt will be saved to:\n\(path)"
        }
        alert.informativeText = details
        alert.addButton(withTitle: "Stop, Save and Quit")
        alert.addButton(withTitle: "Keep Recording")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func finishSavingThenQuit() {
        Task {
            while model.phase == .guardando { try? await Task.sleep(for: .milliseconds(100)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func showSaveFailedAlert() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "The video could not be saved"
        alert.informativeText = model.message ?? "Unknown error."
        alert.runModal()
    }
}

// Self-test entry points are compiled only with `-DSELFTEST` (SELFTEST=1 ./build.sh).
// Release builds must not expose hidden flags that record screen/mic or write files.
#if SELFTEST
/// Prueba de extremo a extremo con la interfaz real: graba pantalla completa y
/// ventana con burbuja (borde animado) y teleprompter visible, pausa y reanuda,
/// mueve los vídeos a `directory` y escribe `resultado.txt`. Restaura los ajustes.
/// Uso: open ExplainOnVideo.app --args --autoprueba-ui <carpeta>
@MainActor
func runUITest(model: RecorderModel, directory: URL) async {
    var log: [String] = []
    let savedScript = model.teleprompter.script
    let savedBorder = model.animatedBorder
    let savedResolution = model.resolution
    let savedSeparateAudio = model.separateAudio
    let savedBubbleMeter = model.bubbleMicMeter
    let savedCamera = model.cameraEnabled
    let savedMicrophone = model.microphoneEnabled
    model.separateAudio = true
    func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    func pf(_ ok: Bool) -> String { ok ? "PASS" : "FAIL" }
    func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
    func rates(_ seconds: Double) -> (body: Double, meter: Double, clock: Double) {
        (Double(PanelMetrics.panelBodyEvaluations) / seconds,
         Double(PanelMetrics.micMeterEvaluations) / seconds,
         Double(PanelMetrics.clockEvaluations) / seconds)
    }
    func fmt(_ value: Double) -> String { String(format: "%.2f", value) }

    model.cameraEnabled = true
    model.microphoneEnabled = true

    // Screenshots of the real main panel: collapsed, fully expanded.
    let savedExpanded = model.expanded
    model.expanded = []
    await wait(0.6)
    await snapshotPanel(model.controlWindow, to: directory.appendingPathComponent("panel-setup.png"))
    let collapsedHeight = model.controlWindow?.frame.height ?? -1
    model.expanded = [.camera, .microphone, .teleprompter]
    await wait(0.8)
    await snapshotPanel(model.controlWindow, to: directory.appendingPathComponent("panel-expanded.png"))

    // B. Each expanded row on its own, and all three together.
    var allExpandedHeight: CGFloat = -1
    for (name, sections) in [("camera", Set<PanelSection>([.camera])),
                             ("microphone", [.microphone]),
                             ("teleprompter", [.teleprompter]),
                             ("all", [.camera, .microphone, .teleprompter])] {
        model.expanded = sections
        await wait(0.8)
        let file = directory.appendingPathComponent("panel-exp-\(name).png")
        try? FileManager.default.removeItem(at: file)
        await snapshotPanel(model.controlWindow, to: file)
        let height = model.controlWindow?.frame.height ?? -1
        if name == "all" { allExpandedHeight = height }
        log.append("\(pf(FileManager.default.fileExists(atPath: file.path))) B expanded \(name): snapshot \(file.lastPathComponent) exists=\(FileManager.default.fileExists(atPath: file.path)) windowHeight=\(height)")
    }
    log.append("\(pf(collapsedHeight != allExpandedHeight && collapsedHeight > 0)) B window height collapsed=\(collapsedHeight) allExpanded=\(allExpandedHeight)")
    model.expanded = savedExpanded
    await wait(0.6)

    // A. Idle redraw rate: panel visible, mic on.
    PanelMetrics.reset()
    await wait(5)
    let idle = rates(5)
    log.append("\(pf(idle.body < 1)) A idle (5 s): panelBody/s=\(fmt(idle.body)) micMeter/s=\(fmt(idle.meter)) clock/s=\(fmt(idle.clock)) (PASS if panelBody/s < 1)")
    model.animatedBorder = true
    model.teleprompter.script = (1...60)
        .map { "Line \($0): TELEPROMPTER TEXT THAT MUST NOT APPEAR IN THE VIDEO." }
        .joined(separator: "\n")
    model.teleprompter.editing = false
    model.teleprompter.restart()

    for mode in [CaptureMode.pantalla, .ventana] {
        model.mode = mode
        await model.refreshSources()
        if mode == .ventana {
            guard let target = model.windows.first(where: { $0.name.hasPrefix("Finder") }) ?? model.windows.first else {
                log.append("window: no windows available")
                continue
            }
            model.selectedWindow = target.id
            log.append("target window: \(target.name)")
        }
        model.teleprompterVisible = true
        model.resolution = mode == .pantalla ? .p720 : .native
        log.append("\(mode.rawValue): estimate \(model.label(for: model.resolution))")
        model.recordingName = mode == .pantalla ? "Screen Test Ñandú #1" : "  Demo: Window/Finder  "
        model.startWithCountdown()
        await wait(1.2)
        model.placeTeleprompterNearBubble()   // tras recolocar la burbuja en modo ventana
        model.teleprompter.startScrolling()
        var waited = 0.0
        while model.phase != .grabando, waited < 12 { await wait(0.2); waited += 0.2 }
        guard model.phase == .grabando else {
            log.append("\(mode.rawValue): did not start recording. Message: \(model.message ?? "-")")
            continue
        }
        if mode == .pantalla { PanelMetrics.reset() }
        await wait(3)
        if mode == .pantalla {
            let recording = rates(3)
            log.append("\(pf(recording.body < 2)) A recording (3 s): panelBody/s=\(fmt(recording.body)) micMeter/s=\(fmt(recording.meter)) clock/s=\(fmt(recording.clock)) (PASS if panelBody/s < 2)")
            await snapshotPanel(model.controlWindow, to: directory.appendingPathComponent("panel-recording.png"))
        }
        model.togglePause()
        await wait(2)
        model.togglePause()
        await wait(2)
        await model.stop()
        if let audio = model.lastSavedAudioURL {
            let audioDestination = directory.appendingPathComponent(mode == .pantalla ? "pantalla.m4a" : "ventana.m4a")
            try? FileManager.default.removeItem(at: audioDestination)
            try? FileManager.default.moveItem(at: audio, to: audioDestination)
            log.append("\(mode.rawValue): separate audio \(audio.lastPathComponent)")
        } else {
            log.append("\(mode.rawValue): no separate audio. Message: \(model.message ?? "-")")
        }
        if mode == .pantalla, let source = model.lastSavedURL {
            // C. Save Copy As, before the original is moved.
            let fm = FileManager.default
            let sourceSize = fileSize(source)
            let copy = directory.appendingPathComponent("copy-new.mov")
            try? fm.removeItem(at: copy)
            let r1 = model.saveCopy(of: source, to: copy)
            let ok1 = r1 && fm.fileExists(atPath: copy.path) && fileSize(copy) == sourceSize && sourceSize != nil
            log.append("\(pf(ok1)) C1 new copy: returned=\(r1) exists=\(fm.fileExists(atPath: copy.path)) size=\(fileSize(copy) ?? -1) source=\(sourceSize ?? -1) message=\(model.message ?? "-")")
            let r2 = model.saveCopy(of: source, to: copy)
            let ok2 = r2 && fileSize(copy) == sourceSize
            log.append("\(pf(ok2)) C2 replace copy: returned=\(r2) size=\(fileSize(copy) ?? -1) source=\(sourceSize ?? -1) message=\(model.message ?? "-")")
            let r3 = model.saveCopy(of: source, to: source)
            let ok3 = !r3 && fm.fileExists(atPath: source.path) && fileSize(source) == sourceSize
            log.append("\(pf(ok3)) C3 destination == source: returned=\(r3) sourceExists=\(fm.fileExists(atPath: source.path)) size=\(fileSize(source) ?? -1) message=\(model.message ?? "-")")
            let link = directory.appendingPathComponent("source-link.mov")
            try? fm.removeItem(at: link)
            do {
                try fm.createSymbolicLink(at: link, withDestinationURL: source)
                let r4 = model.saveCopy(of: source, to: link)
                let ok4 = !r4 && fm.fileExists(atPath: source.path) && fileSize(source) == sourceSize
                let linkTarget = (try? fm.destinationOfSymbolicLink(atPath: link.path)) ?? "-"
                log.append("\(pf(ok4)) C4 destination == symlink to source: returned=\(r4) sourceExists=\(fm.fileExists(atPath: source.path)) size=\(fileSize(source) ?? -1) linkTarget=\(linkTarget) message=\(model.message ?? "-")")
            } catch {
                log.append("FAIL C4 could not create symlink: \(error.localizedDescription)")
            }
            try? fm.removeItem(at: link)
        } else if mode == .pantalla {
            log.append("FAIL C no lastSavedURL after the first recording")
        }
        if let url = model.lastSavedURL {
            log.append("\(mode.rawValue): generated file \(url.lastPathComponent)")
            let destination = directory.appendingPathComponent(mode == .pantalla ? "pantalla.mov" : "ventana.mov")
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: url, to: destination)
                log.append("\(mode.rawValue): OK \(destination.path) timer=\(String(format: "%.1f", model.elapsed))s")
            } catch {
                log.append("\(mode.rawValue): could not move: \(error.localizedDescription)")
            }
        } else {
            log.append("\(mode.rawValue): no file. Message: \(model.message ?? "-")")
        }
        await wait(1)
    }

    // D. Short native-resolution full-screen recording to check the dropped-frames report.
    model.mode = .pantalla
    await model.refreshSources()
    model.resolution = .native
    model.recordingName = "Dropped Frames Test"
    model.startWithCountdown()
    var waitedD = 0.0
    while model.phase != .grabando, waitedD < 12 { await wait(0.2); waitedD += 0.2 }
    if model.phase == .grabando {
        await wait(4)
        await model.stop()
        let message = model.message ?? ""
        let mentions = message.contains("dropped because the encoder fell behind")
        log.append("\(pf(mentions == (model.lastDroppedFrames > 0))) D native: lastDroppedFrames=\(model.lastDroppedFrames) message=\(message)")
        if let audio = model.lastSavedAudioURL {
            let dest = directory.appendingPathComponent("native.m4a")
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: audio, to: dest)
        }
        if let url = model.lastSavedURL {
            let dest = directory.appendingPathComponent("native.mov")
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: url, to: dest)
            log.append("D native: file \(dest.lastPathComponent) size=\(fileSize(dest) ?? -1)")
        }
    } else {
        log.append("FAIL D native: did not start recording. Message: \(model.message ?? "-")")
    }
    model.resolution = savedResolution
    await wait(1)

    // E. Bubble mic meter keeps the monitor alive while the panel is covered.
    model.cameraEnabled = true
    model.microphoneEnabled = true
    model.bubbleMicMeter = true
    model.selftestSetControlWindowHidden(true)
    await wait(1)
    let e1 = model.selftestMicMonitorRunning()
    log.append("\(pf(e1)) E1 panel hidden, camera on, bubble meter on: monitorRunning=\(e1) (expect true)")
    model.bubbleMicMeter = false
    await wait(0.5)
    let e2 = model.selftestMicMonitorRunning()
    log.append("\(pf(!e2)) E2 panel hidden, bubble meter off: monitorRunning=\(e2) (expect false)")
    model.bubbleMicMeter = true
    await wait(0.5)
    model.cameraEnabled = false
    await wait(0.5)
    let e3 = model.selftestMicMonitorRunning()
    log.append("\(pf(!e3)) E3 panel hidden, camera off, bubble meter on: monitorRunning=\(e3) (expect false)")
    model.cameraEnabled = true
    await wait(0.5)
    model.selftestSetControlWindowHidden(false)
    await wait(0.5)
    let e4 = model.selftestMicMonitorRunning()
    log.append("\(pf(e4)) E4 panel visible again: monitorRunning=\(e4) (expect true)")
    model.bubbleMicMeter = savedBubbleMeter

    // Dropped-frame wording (the real recordings rarely drop frames).
    let cases: [(Int, String)] = [
        (0, "Video saved to the recordings folder."),
        (1, "Video saved to the recordings folder. 1 video frame was dropped because the encoder fell behind."),
        (12, "Video saved to the recordings folder. 12 video frames were dropped because the encoder fell behind."),
    ]
    for (dropped, expected) in cases {
        let text = RecorderModel.savedMessage(hasSeparateAudio: false, audioError: nil, droppedFrames: dropped)
        log.append("\(text == expected ? "PASS" : "FAIL") F dropped=\(dropped): \(text)")
    }
    let withAudio = RecorderModel.savedMessage(hasSeparateAudio: true, audioError: "disk full", droppedFrames: 3)
    let expectedAudio = "Video saved, but the separate audio file failed: disk full. 3 video frames were dropped because the encoder fell behind."
    log.append("\(withAudio == expectedAudio ? "PASS" : "FAIL") F audio error + dropped: \(withAudio)")
    log.append("microphone: peak \(String(format: "%.1f", model.micPeakDB)) dB, current level \(String(format: "%.2f", model.micLevel)), listening=\(model.micHearing)")
    model.teleprompterVisible = false
    await wait(0.6)
    await snapshotPanel(model.controlWindow, to: directory.appendingPathComponent("panel-after.png"))
    model.teleprompter.pauseScrolling()
    model.teleprompter.script = savedScript
    model.teleprompter.editing = savedScript.isEmpty
    model.animatedBorder = savedBorder
    model.resolution = savedResolution
    model.separateAudio = savedSeparateAudio
    model.bubbleMicMeter = savedBubbleMeter
    model.cameraEnabled = savedCamera
    model.microphoneEnabled = savedMicrophone
    model.expanded = savedExpanded
    try? log.joined(separator: "\n").write(to: directory.appendingPathComponent("resultado.txt"), atomically: true, encoding: .utf8)
    NSApp.terminate(nil)
}

/// Saves an image of one of the app's own windows (used by the self-test).
@MainActor
func snapshotPanel(_ window: NSWindow?, to url: URL) async {
    guard let window,
          let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
          let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
    else { return }
    let filter = SCContentFilter(desktopIndependentWindow: target)
    let config = SCStreamConfiguration()
    let scale = CGFloat(filter.pointPixelScale)
    config.width = Int(target.frame.width * scale)
    config.height = Int(target.frame.height * scale)
    config.showsCursor = false
    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return }
    try? png.write(to: url)
}

/// Prueba sin interfaz: graba la pantalla principal y el micrófono, con una pausa en medio.
/// Uso: ExplainOnVideo --autoprueba <ruta.mov>
func runSelfTest(output: URL) async -> Int32 {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { print("no displays"); return 1 }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let size = CGSize(width: floor(display.frame.width * scale / 4) * 2, height: floor(display.frame.height * scale / 4) * 2)
        let recorder = ScreenRecorder()
        try await recorder.start(.init(filter: filter, sourceRect: nil, pixelSize: size, videoBitrate: VideoResolution.videoBitrate(for: size),
                                       microphoneID: AVCaptureDevice.default(for: .audio)?.uniqueID,
                                       outputURL: output))
        try await Task.sleep(for: .seconds(2)); recorder.pause()
        try await Task.sleep(for: .seconds(2)); recorder.resume()
        try await Task.sleep(for: .seconds(2))
        let result = try await recorder.stop()
        print("OK \(result.videoURL.path)")
        return 0
    } catch {
        print("ERROR \(error.localizedDescription)")
        return 1
    }
}

let arguments = CommandLine.arguments
if let flag = arguments.firstIndex(of: "--autoprueba"), arguments.count > flag + 1 {
    let output = URL(fileURLWithPath: arguments[flag + 1])
    Task {
        let code = await runSelfTest(output: output)
        exit(code)
    }
    dispatchMain()   // never returns
}
#endif

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
