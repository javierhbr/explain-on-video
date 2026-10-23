import AppKit
import AVFoundation
import Security
import SwiftUI

/// One line of the in-app system check.
struct SystemCheck: Identifiable, Equatable {
    enum Level { case ok, warning, problem }
    let id: String
    let title: String
    let detail: String
    let level: Level
}

/// Status of one permission the app needs.
enum PermissionStatus: Equatable {
    case granted
    case notAsked          // macOS has not asked yet; the button shows the system prompt
    case denied            // turned off; must be switched on in System Settings
    case restartRequired   // switched on, but macOS applies it only after a restart
}

/// Checks Camera, Microphone and Screen Recording and requests each one.
/// The app does not use Accessibility, so it never asks for it.
@MainActor
final class PermissionsModel: ObservableObject {
    @Published private(set) var camera: PermissionStatus = .notAsked
    @Published private(set) var microphone: PermissionStatus = .notAsked
    @Published private(set) var screen: PermissionStatus = .notAsked
    @Published private(set) var checks: [SystemCheck] = []

    /// Called when camera or microphone access is newly granted, so devices can start.
    var onDevicesGranted: (() -> Void)?

    /// Screen Recording state when the app started; ScreenCaptureKit only sees a
    /// change after a restart.
    private let screenGrantedAtLaunch = CGPreflightScreenCaptureAccess()
    private static let screenAskedKey = "permissions.screenAsked"

    var allGranted: Bool { camera == .granted && microphone == .granted && screen == .granted }

    /// Overall state for the status indicator in the main panel.
    var overall: SystemCheck.Level {
        if !allGranted || checks.contains(where: { $0.level == .problem }) { return .problem }
        return checks.contains(where: { $0.level == .warning }) ? .warning : .ok
    }

    var summary: String {
        switch overall {
        case .ok: return "Everything is set up"
        case .warning: return "Set up, with warnings"
        case .problem: return allGranted ? "A problem needs attention" : "Permissions needed"
        }
    }

    /// The signature does not change while the app runs, so read it once.
    private let signatureChecks = PermissionsModel.makeSignatureChecks()
    var needsRestart: Bool { screen == .restartRequired }

    init() { refresh() }

    func refresh() {
        let oldCamera = camera, oldMicrophone = microphone
        let newScreen: PermissionStatus
        if CGPreflightScreenCaptureAccess() {
            newScreen = screenGrantedAtLaunch ? .granted : .restartRequired
        } else {
            newScreen = UserDefaults.standard.bool(forKey: Self.screenAskedKey) ? .denied : .notAsked
        }
        assign(&camera, Self.deviceStatus(.video))
        assign(&microphone, Self.deviceStatus(.audio))
        assign(&screen, newScreen)
        assign(&checks, signatureChecks + Self.environmentChecks())
        if (camera == .granted && oldCamera != .granted) || (microphone == .granted && oldMicrophone != .granted) {
            onDevicesGranted?()
        }
    }

    private func assign<T: Equatable>(_ property: inout T, _ value: T) {
        if property != value { property = value }
    }

    // MARK: - System checks

    private static func makeSignatureChecks() -> [SystemCheck] {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            return [SystemCheck(id: "signature", title: "Code signature", detail: "Could not read the signature.", level: .problem)]
        }
        let valid = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let dict = info as? [String: Any] ?? [:]
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let hardened = flags & 0x10000 != 0   // CS_RUNTIME
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        return [
            SystemCheck(id: "signature", title: "Code signature",
                        detail: valid ? (team.map { "Valid, signed by team \($0)." } ?? "Valid, signed locally (ad-hoc).")
                                      : "Invalid. Rebuild or reinstall the app.",
                        level: valid ? (team == nil ? .warning : .ok) : .problem),
            SystemCheck(id: "runtime", title: "Hardened runtime",
                        detail: hardened ? "On. Other code cannot borrow the app's permissions."
                                         : "Off. Rebuild with build.sh.",
                        level: hardened ? .ok : .warning),
        ]
    }

    private static func environmentChecks() -> [SystemCheck] {
        var result: [SystemCheck] = []

        let folder = RecorderModel.recordingsFolderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writable = FileManager.default.isWritableFile(atPath: folder.path)
        result.append(SystemCheck(id: "folder", title: "Recordings folder",
                                  detail: writable ? RecorderModel.recordingsFolderDisplayPath : "Cannot write to \(RecorderModel.recordingsFolderDisplayPath).",
                                  level: writable ? .ok : .problem))

        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let gb = Double(free) / 1_000_000_000
        result.append(SystemCheck(id: "disk", title: "Free disk space",
                                  detail: String(format: "%.1f GB free", gb) + (gb < 2 ? ". Long recordings may fail." : ""),
                                  level: gb < 0.5 ? .problem : (gb < 2 ? .warning : .ok)))

        let cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                       mediaType: .video, position: .unspecified).devices.count
        result.append(SystemCheck(id: "cameras", title: "Camera",
                                  detail: cameras == 0 ? "No camera found." : "\(cameras) found.",
                                  level: cameras == 0 ? .warning : .ok))
        let mics = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                    mediaType: .audio, position: .unspecified).devices.count
        result.append(SystemCheck(id: "mics", title: "Microphone",
                                  detail: mics == 0 ? "No microphone found." : "\(mics) found.",
                                  level: mics == 0 ? .warning : .ok))
        result.append(SystemCheck(id: "displays", title: "Displays", detail: "\(NSScreen.screens.count) found.", level: .ok))

        let path = Bundle.main.bundleURL.path
        let installed = path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
        result.append(SystemCheck(id: "location", title: "App location",
                                  detail: installed ? "Installed in Applications."
                                                    : "Running from the build folder. Run 'make install' to keep a stable copy.",
                                  level: installed ? .ok : .warning))
        return result
    }

    private static func deviceStatus(_ type: AVMediaType) -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    // MARK: - Requests

    func requestCamera() { requestDevice(.video, pane: "Privacy_Camera") }
    func requestMicrophone() { requestDevice(.audio, pane: "Privacy_Microphone") }

    /// First time: the system prompt. After a denial macOS no longer prompts,
    /// so open the matching Settings page instead.
    private func requestDevice(_ type: AVMediaType, pane: String) {
        if AVCaptureDevice.authorizationStatus(for: type) == .notDetermined {
            AVCaptureDevice.requestAccess(for: type) { _ in
                DispatchQueue.main.async { self.refresh() }
            }
        } else {
            Self.openSettings(pane)
        }
    }

    /// Adds ExplainOnVideo to the Screen Recording list (macOS shows its prompt the
    /// first time) and opens that Settings page, where the user flips the switch.
    func requestScreen() {
        UserDefaults.standard.set(true, forKey: Self.screenAskedKey)
        if !CGRequestScreenCaptureAccess() {
            Self.openSettings("Privacy_ScreenCapture")
        }
        refresh()
    }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

// MARK: - View

struct PermissionsView: View {
    @ObservedObject var model: PermissionsModel
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Permissions & System Check").font(.title2.bold())
                    Text("ExplainOnVideo needs these to record your screen, camera and voice.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 0) {
                PermissionRow(icon: "video", title: "Camera",
                              detail: "Shows you in the floating bubble.",
                              status: model.camera, action: model.requestCamera)
                Divider()
                PermissionRow(icon: "mic", title: "Microphone",
                              detail: "Records your voice.",
                              status: model.microphone, action: model.requestMicrophone)
                Divider()
                PermissionRow(icon: "rectangle.dashed.badge.record", title: "Screen Recording",
                              detail: "Records your screen or a window.",
                              status: model.screen, action: model.requestScreen)
            }
            .padding(.horizontal, 12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                Text("System Check").font(.headline)
                VStack(spacing: 0) {
                    ForEach(model.checks) { check in
                        SystemCheckRow(check: check)
                        if check.id != model.checks.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }

            footer
        }
        .padding(24)
        .frame(width: 440)
    }

    @ViewBuilder
    private var footer: some View {
        if model.needsRestart {
            VStack(spacing: 8) {
                Text("Screen Recording is on. Restart ExplainOnVideo so macOS applies it.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button("Restart App", action: model.relaunch)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else if model.screen == .denied {
            Text("In Settings, turn on ExplainOnVideo under Screen & System Audio Recording, then come back here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button(model.allGranted ? "Done" : "Continue Without All") { onDone() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.needsRestart)
        }
    }
}

private struct SystemCheckRow: View {
    let check: SystemCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 18)
            Text(check.title).font(.callout.weight(.medium))
            Spacer(minLength: 12)
            Text(check.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.vertical, 7)
    }

    private var icon: String {
        switch check.level {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch check.level {
        case .ok: return .green
        case .warning: return .orange
        case .problem: return .red
        }
    }
}

private struct PermissionRow: View {
    let icon: String
    let title: String
    let detail: String
    let status: PermissionStatus
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .granted:
                Label("Enabled", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            case .restartRequired:
                Label("Restart needed", systemImage: "arrow.clockwise.circle.fill")
                    .foregroundStyle(.orange)
            case .notAsked:
                Button("Allow", action: action).buttonStyle(.borderedProminent)
            case .denied:
                Button("Open Settings", action: action)
            }
        }
        .padding(.vertical, 12)
    }
}

/// Window hosting the permission check. Refreshes while open, since the user
/// changes permissions in System Settings.
@MainActor
final class PermissionsWindowController: NSObject, NSWindowDelegate {
    let model = PermissionsModel()
    private var window: NSWindow?
    private var timer: Timer?

    func show() {
        model.refresh()
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 640),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Permissions & System Check"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: PermissionsView(model: model) { [weak self] in
                self?.close()
            })
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startRefreshing()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    private func startRefreshing() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
