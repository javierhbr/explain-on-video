import SwiftUI

/// Main panel. Before recording it shows a compact setup; while recording it switches
/// to a focused view with the timer and controls. Rarely used options live inside
/// expandable rows so nothing is removed but the panel stays small.
struct ControlView: View {
    @ObservedObject var model: RecorderModel
    /// Only the small status indicator in the footer observes this.
    let permissions: PermissionsModel

    var body: some View {
        #if SELFTEST
        let _ = PanelMetrics.panelBodyEvaluations += 1
        #endif
        VStack(spacing: 0) {
            Group {
                switch model.phase {
                case .listo:
                    setupView
                case .cuentaAtras(let value):
                    countdownView(value)
                case .grabando, .enPausa, .guardando:
                    recordingView
                }
            }
            .padding(16)
            Divider()
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 360)
        .animation(.easeInOut(duration: 0.18), value: model.expanded)
    }

    // MARK: - Setup

    private var setupView: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.screenAccessMissing {
                permissionBanner
            }
            sourceCard
            optionsCard
            nameAndRecord
            if let message = model.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Screen Recording permission is missing", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text("Turn on ExplainOnVideo in System Settings › Privacy & Security › Screen & System Audio Recording, then restart the app.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Fix Permissions…") { model.showPermissions() }
                Button("Retry") { Task { await model.refreshSources() } }
                Button("Restart App") { model.relaunch() }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $model.mode) {
                ForEach(CaptureMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                Group {
                    switch model.mode {
                    case .pantalla:
                        Picker("Display", selection: $model.selectedDisplay) {
                            ForEach(model.displays) { Text($0.name).tag(Optional($0.id)) }
                        }
                    case .ventana:
                        Picker("Window", selection: $model.selectedWindow) {
                            ForEach(model.windows) { Text($0.name).lineLimit(1).tag(Optional($0.id)) }
                        }
                    case .area:
                        Text(model.areaDescription ?? "No area selected")
                            .foregroundStyle(model.selectedArea == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(model.selectedArea == nil ? "Select Area…" : "Adjust…") { model.selectArea() }
                            .help("Draw the area on any display, then drag its edges to resize it or drag inside to move it. Enter confirms, Esc cancels. The area is locked once recording starts.")
                    }
                }
                .labelsHidden()
                Button {
                    Task { await model.refreshSources() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh displays and windows")
            }

            Picker("Resolution", selection: $model.resolution) {
                ForEach(VideoResolution.allCases) { Text(model.label(for: $0)).tag($0) }
            }
            .labelsHidden()
            .help("Estimated file size per minute. Screens with little motion usually produce smaller files.")
        }
        .card()
    }

    private var optionsCard: some View {
        VStack(spacing: 0) {
            FeatureRow(icon: "video.fill", tint: .blue, title: "Camera",
                       subtitle: cameraSubtitle, isOn: $model.cameraEnabled,
                       expanded: expandedBinding(.camera)) {
                Picker("Device", selection: $model.selectedCamera) {
                    ForEach(model.cameras) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Shape", selection: $model.shape) {
                    ForEach(BubbleShape.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Animated color border", isOn: $model.animatedBorder)
                Toggle("Microphone meter in bubble", isOn: $model.bubbleMicMeter)
                    .disabled(!model.microphoneEnabled)
                hint("Drag the bubble to move it. Use its corner handle to resize it.")
            }
            Divider().padding(.leading, 44)
            FeatureRow(icon: "mic.fill", tint: .green, title: "Microphone",
                       subtitle: microphoneSubtitle, isOn: $model.microphoneEnabled,
                       expanded: expandedBinding(.microphone)) {
                Picker("Device", selection: $model.selectedMicrophone) {
                    ForEach(model.microphones) { Text($0.name).tag(Optional($0.id)) }
                }
                LiveMicLevelMeter(meter: model.micMeter)
                Toggle("Also save audio as a separate file (.m4a)", isOn: $model.separateAudio)
            } accessory: {
                if model.microphoneEnabled {
                    LiveMicLevelMeter(meter: model.micMeter, compact: true)
                        .frame(width: 54)
                }
            }
            Divider().padding(.leading, 44)
            FeatureRow(icon: "text.alignleft", tint: .purple, title: "Teleprompter",
                       subtitle: "Only visible to you, never recorded", isOn: $model.teleprompterVisible,
                       expanded: expandedBinding(.teleprompter)) {
                HStack {
                    Button("Edit Script") {
                        if !model.teleprompter.editing { model.teleprompter.toggleEditing() }
                    }
                    Button("Place Next to Camera") { model.placeTeleprompterNearBubble() }
                }
                .controlSize(.small)
            }
        }
        .card(padding: 0)
    }

    private var nameAndRecord: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Recording name", text: $model.recordingName, prompt: Text("Recording name (e.g. Product demo)"))
                .textFieldStyle(.roundedBorder)
            Text(savedAsPreview)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                model.startWithCountdown()
            } label: {
                Label("Record", systemImage: "record.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(model.screenAccessMissing)
            .help("Start recording after a 3-second countdown (⇧⌘R)")
        }
    }

    // MARK: - Countdown

    private func countdownView(_ value: Int) -> some View {
        VStack(spacing: 10) {
            Text("\(value)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .contentTransition(.numericText())
            Text("Recording starts soon…")
                .foregroundStyle(.secondary)
            Button("Cancel") { model.cancelCountdown() }
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    // MARK: - Recording

    private var recordingView: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(statusTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .textCase(.uppercase)
                }
                ElapsedText(clock: model.clock)
                Text(sourceSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)

            if model.microphoneEnabled {
                LiveMicLevelMeter(meter: model.micMeter)
            }

            if model.phase == .guardando {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Saving video…")
                }
            } else {
                HStack {
                    Button {
                        model.togglePause()
                    } label: {
                        Label(model.phase == .enPausa ? "Resume" : "Pause",
                              systemImage: model.phase == .enPausa ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .help("⇧⌘P")

                    Button {
                        Task { await model.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .help("Stop and save (⇧⌘S)")
                }
            }

            // Usable during the recording; never appears in the video.
            HStack {
                Toggle("Teleprompter", isOn: $model.teleprompterVisible)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                if model.teleprompterVisible {
                    TeleprompterScrollButton(teleprompter: model.teleprompter)
                }
            }
            .font(.callout)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            SetupStatusButton(permissions: permissions, action: model.showPermissions)
            if let url = model.lastSavedURL {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(model.lastSavedAudioURL == nil ? "Last video" : "Last video + separate audio (.m4a)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Open Video") { model.openLastVideo() }
                    Button("Show in Finder") { model.revealLastVideo() }
                    Button("Save Copy As…") { model.saveLastVideoAs() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(model.isBusy)
                .help("Last video actions")
                folderButton { Image(systemName: "folder") }
            } else {
                folderButton {
                    Label(model.recordingsFolderPath, systemImage: "folder")
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    private func folderButton<Content: View>(@ViewBuilder label: () -> Content) -> some View {
        Button(action: model.openRecordingsFolder, label: label)
            .buttonStyle(.borderless)
            .help("Open Recordings Folder (\(model.recordingsFolderPath))")
    }

    // MARK: - Helpers

    private func expandedBinding(_ section: PanelSection) -> Binding<Bool> {
        Binding(
            get: { model.expanded.contains(section) },
            set: { if $0 { model.expanded.insert(section) } else { model.expanded.remove(section) } }
        )
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cameraSubtitle: String {
        guard model.cameraEnabled else { return "Off" }
        let device = model.cameras.first { $0.id == model.selectedCamera }?.name ?? "Default camera"
        return "\(device) · \(model.shape.rawValue)"
    }

    private var microphoneSubtitle: String {
        guard model.microphoneEnabled else { return "Off" }
        let device = model.microphones.first { $0.id == model.selectedMicrophone }?.name ?? "Default microphone"
        return model.separateAudio ? "\(device) · + .m4a" : device
    }

    private var savedAsPreview: String {
        let video = RecorderModel.fileName(for: model.recordingName)
        guard model.microphoneEnabled, model.separateAudio else { return video }
        return "\(video) + .m4a"
    }

    private var sourceSummary: String {
        switch model.mode {
        case .pantalla:
            let name = model.displays.first { $0.id == model.selectedDisplay }?.name ?? "Display"
            return "Full Screen · \(name) · \(model.resolution.rawValue)"
        case .ventana:
            let name = model.windows.first { $0.id == model.selectedWindow }?.name ?? "Window"
            return "\(name) · \(model.resolution.rawValue)"
        case .area:
            return "Area · \(model.areaDescription ?? "-") · \(model.resolution.rawValue)"
        }
    }

    private var statusTitle: String {
        switch model.phase {
        case .enPausa: return "Paused"
        case .guardando: return "Saving"
        default: return "Recording"
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .grabando: return .red
        case .enPausa: return .yellow
        default: return .secondary
        }
    }
}

#if SELFTEST
/// Self-test counters: how many times each panel view's `body` was evaluated.
@MainActor
enum PanelMetrics {
    /// Evaluations of `ControlView.body` (the whole panel).
    static var panelBodyEvaluations = 0
    /// Evaluations of the live mic meter subviews.
    static var micMeterEvaluations = 0
    /// Evaluations of the elapsed timer text subview.
    static var clockEvaluations = 0

    static func reset() {
        panelBodyEvaluations = 0
        micMeterEvaluations = 0
        clockEvaluations = 0
    }
}
#endif

enum PanelSection: Hashable {
    case camera, microphone, teleprompter
}

/// One option: icon, title, one-line summary and an on/off switch.
/// Its extra settings appear below when expanded.
struct FeatureRow<Details: View, Accessory: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    @Binding var expanded: Bool
    @ViewBuilder var details: Details
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background((isOn ? tint : Color.gray).gradient, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.medium))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                accessory
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded && isOn ? 90 : 0))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.3)
                .help(expanded ? "Hide options" : "Show options")
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture { if isOn { expanded.toggle() } }

            if expanded && isOn {
                VStack(alignment: .leading, spacing: 8) {
                    details
                }
                .padding(.leading, 44)
                .padding(.trailing, 10)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

extension FeatureRow where Accessory == EmptyView {
    init(icon: String, tint: Color, title: String, subtitle: String,
         isOn: Binding<Bool>, expanded: Binding<Bool>, @ViewBuilder details: () -> Details) {
        self.init(icon: icon, tint: tint, title: title, subtitle: subtitle,
                  isOn: isOn, expanded: expanded, details: details, accessory: { EmptyView() })
    }
}

private extension View {
    /// Soft rounded container used to group related controls.
    func card(padding: CGFloat = 12) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// Mic meter fed by `MicMeterModel`: only this view redraws on each level change,
/// not the whole panel.
private struct LiveMicLevelMeter: View {
    @ObservedObject var meter: MicMeterModel
    var compact = false

    var body: some View {
        #if SELFTEST
        let _ = PanelMetrics.micMeterEvaluations += 1
        #endif
        MicLevelMeter(level: meter.level, hearing: meter.hearing, compact: compact)
            .frame(height: compact ? 8 : 18)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Recording timer; observes only the clock, which publishes once per second.
private struct ElapsedText: View {
    @ObservedObject var clock: RecordingClock

    var body: some View {
        #if SELFTEST
        let _ = PanelMetrics.clockEvaluations += 1
        #endif
        Text(formatElapsed(clock.elapsed))
            .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
    }
}

/// Observes the teleprompter so the title follows its scrolling state.
private struct TeleprompterScrollButton: View {
    @ObservedObject var teleprompter: TeleprompterModel

    var body: some View {
        Button(teleprompter.isScrolling ? "Pause Text" : "Scroll Text") {
            teleprompter.toggleScrolling()
        }
        .controlSize(.small)
    }
}

/// Microphone level meter: bars light up with the volume, plus a hint
/// showing whether sound is being picked up. `compact` drops the icon and text.
struct MicLevelMeter: View {
    var level: Double
    var hearing: Bool
    var compact = false

    private var segments: Int { compact ? 8 : 16 }

    var body: some View {
        HStack(spacing: 8) {
            if !compact {
                Image(systemName: hearing ? "waveform" : "mic")
                    .foregroundStyle(hearing ? .green : .secondary)
                    .frame(width: 18)
            }
            HStack(spacing: compact ? 1.5 : 2) {
                ForEach(0..<segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color(for: index))
                        .frame(height: compact ? 8 : 10)
                }
            }
            if !compact {
                Text(hearing ? "Listening" : "No sound")
                    .font(.caption)
                    .foregroundStyle(hearing ? .green : .secondary)
                    .frame(width: 64, alignment: .leading)
            }
        }
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hearing ? "The microphone is picking up sound" : "The microphone is not picking up sound")
    }

    private func color(for index: Int) -> Color {
        let threshold = Double(index + 1) / Double(segments)
        guard level >= threshold - 0.0001 else { return Color.secondary.opacity(0.2) }
        if threshold > 0.85 { return .red }
        if threshold > 0.65 { return .yellow }
        return .green
    }
}

/// Shield in the footer: green when permissions and the system check are fine,
/// orange or red otherwise. Opens Permissions & System Check.
private struct SetupStatusButton: View {
    @ObservedObject var permissions: PermissionsModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(color)
        }
        .buttonStyle(.borderless)
        .help("\(permissions.summary). Click for Permissions & System Check (⌥⌘D)")
        .accessibilityLabel(permissions.summary)
    }

    private var icon: String {
        switch permissions.overall {
        case .ok: return "checkmark.shield.fill"
        case .warning: return "exclamationmark.shield.fill"
        case .problem: return "xmark.shield.fill"
        }
    }

    private var color: Color {
        switch permissions.overall {
        case .ok: return .green
        case .warning: return .orange
        case .problem: return .red
        }
    }
}
