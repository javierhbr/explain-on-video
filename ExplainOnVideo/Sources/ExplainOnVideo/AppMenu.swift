import AppKit

/// Barra de menús de la app. Las acciones delegan en `RecorderModel`, y
/// `validateMenuItem` actualiza habilitado, marcas y títulos según el estado.
@MainActor
final class AppMenu: NSObject, NSMenuItemValidation {
    private let model: RecorderModel

    init(model: RecorderModel) {
        self.model = model
    }

    func install() {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(recordingMenu()))
        main.addItem(submenu(cameraMenu()))
        main.addItem(submenu(teleprompterMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    // MARK: - Menús

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: "ExplainOnVideo")
        menu.addItem(withTitle: "About ExplainOnVideo",
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide ExplainOnVideo", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = menu.addItem(withTitle: "Hide Others",
                                  action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ExplainOnVideo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    /// Standard Edit menu. ⌘V, ⌘C, ⌘A, etc. reach text fields through these items,
    /// so without it nothing can be pasted into the teleprompter or the name field.
    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let plain = menu.addItem(withTitle: "Paste and Match Style",
                                 action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
        plain.keyEquivalentModifierMask = [.command, .option, .shift]
        menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        add(menu, "Open Recordings Folder", #selector(openFolder), "o", [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Open Last Video", #selector(openLast), "")
        add(menu, "Show Last Video in Finder", #selector(revealLast), "")
        add(menu, "Save Copy of Last Video…", #selector(saveLastAs), "s")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }

    private func recordingMenu() -> NSMenu {
        let menu = NSMenu(title: "Recording")
        add(menu, "Record", #selector(record), "r", [.command, .shift])
        add(menu, "Pause", #selector(togglePause), "p", [.command, .shift])
        add(menu, "Stop and Save", #selector(stop), "s", [.command, .shift])
        add(menu, "Cancel Countdown", #selector(cancelCountdown), "\u{1b}", [])
        menu.addItem(.separator())
        add(menu, "Full Screen", #selector(modeScreen), "1")
        add(menu, "Window", #selector(modeWindow), "2")
        add(menu, "Area", #selector(modeArea), "3")
        add(menu, "Select Area…", #selector(selectArea), "")
        add(menu, "Refresh Displays and Windows", #selector(refresh), "r")
        menu.addItem(.separator())
        add(menu, "Record Microphone", #selector(toggleMicrophone), "m", [.command, .shift])
        add(menu, "Save Audio as Separate File", #selector(toggleSeparateAudio), "")
        return menu
    }

    private func cameraMenu() -> NSMenu {
        let menu = NSMenu(title: "Camera")
        add(menu, "Show Camera", #selector(toggleCamera), "c", [.command, .shift])
        let shapeItem = NSMenuItem(title: "Shape", action: nil, keyEquivalent: "")
        let shapes = NSMenu(title: "Shape")
        for (index, shape) in BubbleShape.allCases.enumerated() {
            let item = add(shapes, shape.rawValue, #selector(chooseShape(_:)), "")
            item.tag = index
        }
        shapeItem.submenu = shapes
        menu.addItem(shapeItem)
        add(menu, "Animated color border", #selector(toggleAnimatedBorder), "")
        add(menu, "Microphone meter in bubble", #selector(toggleBubbleMeter), "")
        add(menu, "Reset Bubble Position", #selector(resetBubble), "")
        return menu
    }

    private func teleprompterMenu() -> NSMenu {
        let menu = NSMenu(title: "Teleprompter")
        add(menu, "Show Teleprompter", #selector(toggleTeleprompter), "t", [.command, .shift])
        add(menu, "Scroll Text", #selector(toggleScrolling), "p", [.command, .option])
        add(menu, "Back to Start of Text", #selector(restartScript), "")
        add(menu, "Edit Script", #selector(editScript), "")
        menu.addItem(.separator())
        add(menu, "Larger Text", #selector(biggerText), "+", [.command, .option])
        add(menu, "Smaller Text", #selector(smallerText), "-", [.command, .option])
        add(menu, "Faster", #selector(faster), "]", [.command, .option])
        add(menu, "Slower", #selector(slower), "[", [.command, .option])
        menu.addItem(.separator())
        add(menu, "Place Next to Camera", #selector(placeTeleprompter), "")
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        return menu
    }

    private func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        add(menu, "Permissions & System Check…", #selector(checkPermissions), "d", [.command, .option])
        menu.addItem(.separator())
        add(menu, "Screen Recording Settings…", #selector(screenSettings), "")
        add(menu, "Camera Settings…", #selector(cameraSettings), "")
        add(menu, "Microphone Settings…", #selector(microphoneSettings), "")
        menu.addItem(.separator())
        add(menu, "Restart ExplainOnVideo", #selector(relaunch), "")
        return menu
    }

    // MARK: - Acciones

    @objc private func openFolder() { model.openRecordingsFolder() }
    @objc private func openLast() { model.openLastVideo() }
    @objc private func revealLast() { model.revealLastVideo() }
    @objc private func saveLastAs() { model.saveLastVideoAs() }
    @objc private func record() { model.startWithCountdown() }
    @objc private func togglePause() { model.togglePause() }
    @objc private func stop() { Task { await model.stop() } }
    @objc private func cancelCountdown() { model.cancelCountdown() }
    @objc private func modeScreen() { model.mode = .pantalla }
    @objc private func modeWindow() { model.mode = .ventana }
    @objc private func modeArea() {
        model.mode = .area
        if model.selectedArea == nil { model.selectArea() }
    }
    @objc private func selectArea() { model.selectArea() }
    @objc private func refresh() { Task { await model.refreshSources() } }
    @objc private func toggleSeparateAudio() { model.separateAudio.toggle() }
    @objc private func toggleMicrophone() { model.microphoneEnabled.toggle() }
    @objc private func toggleCamera() { model.cameraEnabled.toggle() }
    @objc private func chooseShape(_ sender: NSMenuItem) { model.shape = BubbleShape.allCases[sender.tag] }
    @objc private func resetBubble() { model.resetBubblePosition() }
    @objc private func toggleAnimatedBorder() { model.animatedBorder.toggle() }
    @objc private func toggleBubbleMeter() { model.bubbleMicMeter.toggle() }
    @objc private func toggleTeleprompter() { model.teleprompterVisible.toggle() }
    @objc private func toggleScrolling() { model.teleprompter.toggleScrolling() }
    @objc private func restartScript() { model.teleprompter.restart() }
    @objc private func editScript() {
        model.teleprompterVisible = true
        if !model.teleprompter.editing { model.teleprompter.toggleEditing() }
    }
    @objc private func biggerText() { model.teleprompter.fontSize = min(72, model.teleprompter.fontSize + 2) }
    @objc private func smallerText() { model.teleprompter.fontSize = max(16, model.teleprompter.fontSize - 2) }
    @objc private func faster() { model.teleprompter.speed = min(200, model.teleprompter.speed + 10) }
    @objc private func slower() { model.teleprompter.speed = max(5, model.teleprompter.speed - 10) }
    @objc private func placeTeleprompter() { model.placeTeleprompterNearBubble() }
    @objc private func screenSettings() { model.openPrivacySettings(.pantalla) }
    @objc private func cameraSettings() { model.openPrivacySettings(.camara) }
    @objc private func microphoneSettings() { model.openPrivacySettings(.microfono) }
    @objc private func relaunch() { model.relaunch() }
    @objc private func checkPermissions() { model.showPermissions() }

    // MARK: - Estado

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let idle = model.phase == .listo
        let recording = model.phase == .grabando || model.phase == .enPausa
        switch item.action {
        case #selector(openLast), #selector(revealLast), #selector(saveLastAs):
            return model.lastSavedURL != nil && idle
        case #selector(record):
            return idle && !model.screenAccessMissing
        case #selector(togglePause):
            item.title = model.phase == .enPausa ? "Resume" : "Pause"
            return recording
        case #selector(stop):
            return recording
        case #selector(cancelCountdown):
            if case .cuentaAtras = model.phase { return true }
            return false
        case #selector(modeScreen):
            item.state = model.mode == .pantalla ? .on : .off
            return idle
        case #selector(modeWindow):
            item.state = model.mode == .ventana ? .on : .off
            return idle
        case #selector(modeArea):
            item.state = model.mode == .area ? .on : .off
            return idle
        case #selector(selectArea):
            return idle
        case #selector(refresh):
            return idle
        case #selector(toggleSeparateAudio):
            item.state = model.separateAudio ? .on : .off
            return idle && model.microphoneEnabled
        case #selector(toggleMicrophone):
            item.state = model.microphoneEnabled ? .on : .off
            return idle
        case #selector(toggleCamera):
            item.state = model.cameraEnabled ? .on : .off
            return idle
        case #selector(chooseShape(_:)):
            item.state = BubbleShape.allCases[item.tag] == model.shape ? .on : .off
            return model.cameraEnabled
        case #selector(resetBubble):
            return model.cameraEnabled
        case #selector(toggleBubbleMeter):
            item.state = model.bubbleMicMeter ? .on : .off
            return model.cameraEnabled && model.microphoneEnabled
        case #selector(toggleAnimatedBorder):
            item.state = model.animatedBorder ? .on : .off
            return model.cameraEnabled
        case #selector(toggleTeleprompter):
            item.state = model.teleprompterVisible ? .on : .off
            return true
        case #selector(toggleScrolling):
            item.title = model.teleprompter.isScrolling ? "Pause Text" : "Scroll Text"
            return model.teleprompterVisible && !model.teleprompter.script.isEmpty
        case #selector(restartScript), #selector(editScript), #selector(biggerText), #selector(smallerText),
             #selector(faster), #selector(slower):
            return model.teleprompterVisible || item.action == #selector(editScript)
        case #selector(placeTeleprompter):
            return model.teleprompterVisible
        default:
            return true
        }
    }

    // MARK: - Utilidades

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                     _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }
}
