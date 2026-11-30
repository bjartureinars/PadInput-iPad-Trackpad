import SwiftUI
import PadInputKit

struct ContentView: View {
    let server: PadServer
    let settings: Settings
    let dictation: Dictation
    @State private var showSettings = false
    @State private var showKeyboard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.dsBoard.ignoresSafeArea()
            switch settings.mode {
            case .trackpad:
                TrackpadFirstView(server: server, settings: settings, showKeyboard: showKeyboard, reduceMotion: reduceMotion)
            case .split:
                SplitView(server: server, settings: settings)
            }
            if server.status != .connected && settings.mode == .trackpad && !showKeyboard {
                Text(server.status == .waiting ? "Waiting for Your Mac\nConnect the USB-C cable and open PadInput on the Mac,\nor pair over Wi-Fi in Settings."
                                               : "Starting…")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
            ChromeLayer(server: server, dictation: dictation, showSettings: { showSettings = true },
                        showsToggle: settings.mode == .trackpad, keyboardShown: showKeyboard, toggle: toggleKeyboard, mic: micTap)
        }
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .statusBarHidden(true)
        .sheet(isPresented: $showSettings) { SettingsSheet(settings: settings, server: server, dictation: dictation) }
        .onChange(of: settings.mode) { _, m in if m != .trackpad { showKeyboard = false } }
        .onChange(of: settings.physical, initial: true) { _, p in server.keyboardIso = (p == .iso) }
        .onChange(of: settings.tuning, initial: true) { _, t in server.tuning = t }
        .onChange(of: settings.wifiEnabled, initial: true) { _, on in server.wifiEnabled = on }
    }

    /// Dictation: tap to start, tap again to stop; the transcript is typed on the Mac as Unicode text.
    private func micTap() {
        dictation.toggle(language: settings.dictationCode) { text in
            guard server.status == .connected else { return false }
            server.send(.text(text + " "))
            return true
        }
    }

    /// The only place `showKeyboard` changes, so one animation drives the whole transition.
    private func toggleKeyboard() {
        if reduceMotion { showKeyboard.toggle() }            // Reduce Motion: state change with no travelling animation
        else { withAnimation(DS.Motion.panel) { showKeyboard.toggle() } }
    }
}

/// Whole display is the trackpad. The keyboard grows out of the corner button and takes over the display;
/// the same button (now top-right) puts it away again.
struct TrackpadFirstView: View {
    let server: PadServer
    let settings: Settings
    let showKeyboard: Bool
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            // The panel opens from the button's corner.
            let anchor = UnitPoint(x: 1 - 46 / max(geo.size.width, 1), y: 1 - 46 / max(geo.size.height, 1))
            ZStack {
                ZStack {
                    Color.dsTrackpad
                    TouchSurface(onSamples: { server.sendTouches($0) }, onLayout: { server.updateSurface($0) }, grabbed: server.grabbed, clickSound: settings.grabSound)
                }
                .allowsHitTesting(!showKeyboard)
                .ignoresSafeArea()

                // Keyboard panel: the surface grows from the corner (transform + corner radius, never a frame change),
                // and the keys arrive a beat later. Reduce Motion swaps scale/offset for a plain crossfade.
                ZStack {
                    Color.dsBoard
                    KeyboardSurface(settings: settings, generation: server.generation, active: showKeyboard, aspectCap: 1.4, send: { server.send($0) })
                        .offset(y: showKeyboard || reduceMotion ? 0 : 24)
                        .opacity(showKeyboard ? 1 : 0)
                        .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.content, value: showKeyboard)
                }
                .clipShape(RoundedRectangle(cornerRadius: showKeyboard ? 0 : 44, style: .continuous))
                .scaleEffect(showKeyboard || reduceMotion ? 1 : 0.04, anchor: anchor)
                .opacity(showKeyboard ? 1 : 0)
                .allowsHitTesting(showKeyboard)
                .ignoresSafeArea()
            }
        }
    }
}

/// Floating controls (the only Liquid Glass in the app): status, dictation, keyboard toggle, settings.
struct ChromeLayer: View {
    let server: PadServer
    let dictation: Dictation
    let showSettings: () -> Void
    let showsToggle: Bool
    let keyboardShown: Bool
    let toggle: () -> Void
    let mic: () -> Void

    private var controlsAtBottom: Bool { showsToggle && !keyboardShown }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ZStack {
                VStack {
                    HStack(spacing: 12) {
                        StatusPill(server: server)
                        Spacer(minLength: 0)
                        MenuButton(action: showSettings)
                    }
                    Spacer()
                }
                // Dictation + keyboard toggle travel together: bottom-right over the trackpad, top bar once the keyboard is open.
                HStack(spacing: 12) {
                    MicButton(state: dictation.state, modelLoaded: dictation.modelLoaded, action: mic)
                    if showsToggle { KeyboardToggle(shown: keyboardShown, action: toggle) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: controlsAtBottom ? .bottomTrailing : .topTrailing)
                .padding(.trailing, controlsAtBottom ? 22 : 12 + 42 + 10)
                .padding(.top, controlsAtBottom ? 0 : 3)
                .padding(.bottom, controlsAtBottom ? 22 : 0)

                if dictation.state != .idle {
                    DictationHUD(dictation: dictation)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 4)
                }
            }
            .padding(10)
        }
    }
}

struct MicButton: View {
    let state: Dictation.State
    let modelLoaded: Bool
    let action: () -> Void

    private var busy: Bool {
        switch state { case .preparing, .transcribing, .downloading: true; default: false }
    }
    private var recording: Bool { state == .recording }

    var body: some View {
        let glass: Glass = recording ? .regular.tint(.red).interactive() : .regular.interactive()
        Button(action: action) {
            Group {
                if busy { ProgressView() }
                else { Image(systemName: recording ? "waveform" : "mic").font(.system(size: 20, weight: .medium)) }
            }
            .foregroundStyle(recording ? Color.white : Color.primary)
            .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .glassEffect(glass, in: .circle)
        .contentShape(Circle())
        .accessibilityLabel(recording ? "Stop Dictating" : "Dictate")
        .accessibilityHint("Speak, and the text is typed on your Mac")
    }
}

/// Status of dictation: listening level, progress, the typed text, or what went wrong. A floating glass capsule.
struct DictationHUD: View {
    let dictation: Dictation

    var body: some View {
        HStack(spacing: 12) { content }
            .font(.callout)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
            .frame(maxWidth: 560)
            .onTapGesture { dictation.dismiss() }
    }

    @ViewBuilder private var content: some View {
        switch dictation.state {
        case .recording: recordingRow
        case .transcribing: statusRow("Transcribing…", spinner: true)
        case .preparing: statusRow("Preparing dictation. The first time takes a few minutes.", spinner: true)
        case .downloading(let p): downloadingRow(p)
        case .needsModel: needsModelRow
        case .result(let t): resultRow(t)
        case .failed(let m): failedRow(m)
        case .idle: EmptyView()
        }
    }

    private func linkButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .fontWeight(prominent ? .semibold : .regular)
            .foregroundColor(prominent ? Color.dsAccent : Color.secondary)
    }

    private var recordingRow: some View {
        HStack(spacing: 12) {
            LevelBars(level: dictation.level)
            Text("Listening… tap the microphone when you're done")
            linkButton("Cancel") { dictation.cancelRecording() }
        }
    }

    private func statusRow(_ text: String, spinner: Bool) -> some View {
        HStack(spacing: 12) { if spinner { ProgressView() }; Text(text) }
    }

    private func downloadingRow(_ p: Double) -> some View {
        HStack(spacing: 12) {
            ProgressView(value: p).frame(width: 90)
            Text("Downloading dictation model \(Int(p * 100))%")
            linkButton("Cancel") { dictation.cancelDownload() }
        }
    }

    private var needsModelRow: some View {
        HStack(spacing: 12) {
            Text("Dictation needs a one-time \(Dictation.modelSizeText) download. It works offline afterwards.")
            linkButton("Download", prominent: true) { dictation.download() }
            linkButton("Not Now") { dictation.dismiss() }
        }
    }

    private func resultRow(_ t: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            Text(t.count > 90 ? String(t.prefix(90)) + "…" : t).lineLimit(2)
        }
    }

    private func failedRow(_ m: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
            Text(m)
        }
    }
}

/// Live input level as five bars (a meter, not decoration: it shows the microphone is hearing you).
struct LevelBars: View {
    let level: Float
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                let shape = [0.55, 0.85, 1.0, 0.8, 0.5][i]
                Capsule().fill(Color.red)
                    .frame(width: 4, height: 6 + 20 * CGFloat(level) * shape)
            }
        }
        .frame(width: 34, height: 26)
        .accessibilityHidden(true)
    }
}

/// One persistent glass button that travels from the bottom-right to the top bar as the keyboard opens.
struct KeyboardToggle: View {
    let shown: Bool
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        Button(action: action) {
            Image(systemName: shown ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 20, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(.primary)
                .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .contentShape(Circle())
        .accessibilityLabel(shown ? "Hide Keyboard" : "Show Keyboard")
    }
}

/// Keyboard on top, trackpad below. The two are independent UIKit views, so fingers on each work at the same time.
struct SplitView: View {
    let server: PadServer
    @Bindable var settings: Settings
    private let handleHeight: CGFloat = 18

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            let kbH = total * settings.splitFraction
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    KeyboardSurface(settings: settings, generation: server.generation, send: { server.send($0) })
                        .frame(height: kbH)
                    ZStack {
                        RoundedRectangle(cornerRadius: 16).fill(Color.dsTrackpad)
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.dsTrackpadEdge, lineWidth: 1))
                            .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, handleHeight / 2 - 2)
                        TouchSurface(onSamples: { server.sendTouches($0) }, onLayout: { server.updateSurface($0) }, grabbed: server.grabbed, clickSound: settings.grabSound)
                            .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, handleHeight / 2 - 2)
                    }
                }
                // Divider handle: dragging it resizes the split. Touches on it never reach the keyboard or the trackpad.
                Capsule().fill(Color.secondary.opacity(0.7)).frame(width: 64, height: 4)
                    .frame(maxWidth: .infinity).frame(height: handleHeight)
                    .contentShape(Rectangle())
                    .offset(y: kbH - handleHeight / 2)
                    .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { v in
                        settings.splitFraction = min(max((v.location.y) / total, 0.3), 0.8)
                    })
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }
}

struct SettingsSheet: View {
    @Bindable var settings: Settings
    let server: PadServer
    let dictation: Dictation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Mode") {
                    Picker("Mode", selection: $settings.mode) {
                        ForEach(PadMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    Text("Trackpad uses the whole display; the keyboard button in the corner shows and hides the keyboard. Split puts the keyboard on top and the trackpad below.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Pointer") {
                    slider("Speed", $settings.pointerSpeed, 0.3...3, "%.1f×")
                    slider("Acceleration", $settings.acceleration, 0...2, "%.1f")
                    Text("Acceleration 0 = constant speed, 1 = default curve, 2 = strong.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Scrolling & Gestures") {
                    slider("Scroll Speed", $settings.scrollSpeed, 0.3...3, "%.1f×")
                    Picker("Scroll Direction", selection: $settings.scrollDirection) {
                        Text("Follow Mac").tag(0); Text("Natural").tag(1); Text("Traditional").tag(2)
                    }
                    Toggle("Hold to Grab", isOn: $settings.holdToGrab)
                    if settings.holdToGrab {
                        slider("Hold Time", $settings.holdDelay, 0.25...1.0, "%.2f s")
                    }
                    Toggle("Grab Sound", isOn: $settings.grabSound)
                    if settings.grabSound || settings.clickSound {
                        Picker("Sound Style", selection: $settings.soundStyle) {
                            ForEach(Sounds.Style.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: settings.soundStyle) { _, _ in Sounds.shared.preview() }
                    }
                    Text("Rest a finger on something to pick it up, then move to drag. Lift to drop. A ring and a soft sound show when it has grabbed; the sound uses the iPad's media volume.").font(.footnote).foregroundStyle(.secondary)
                    Toggle("Press Harder to Grab (Experimental)", isOn: $settings.pressToGrab)
                    Text("Pressing harder flattens your fingertip; if the Mac sees the contact grow, it grabs without waiting. iPads can't measure force, so this may need tuning.").font(.footnote).foregroundStyle(.secondary)
                    Toggle("Three-Finger Swipes", isOn: $settings.swipes)
                    Text("Up: Mission Control. Down: App Exposé. Left or right: switch Spaces.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Appearance") {
                    Picker("Appearance", selection: $settings.appearance) {
                        Text("Automatic").tag(0); Text("Light").tag(1); Text("Dark").tag(2)
                    }.pickerStyle(.segmented)
                    Text("Automatic follows the iPad's Light or Dark setting.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Keyboard") {
                    Picker("Legends", selection: $settings.legends) {
                        Text("Icelandic").tag(LegendSet.icelandic); Text("US").tag(LegendSet.us)
                    }
                    Picker("Physical Layout", selection: $settings.physical) {
                        Text("ISO (extra key, tall Return)").tag(PhysicalLayout.iso); Text("ANSI").tag(PhysicalLayout.ansi)
                    }
                    Toggle("Key Click Sound", isOn: $settings.clickSound)
                    Text("Legends are only labels. The Mac's selected input source decides which character each key types.").font(.footnote).foregroundStyle(.secondary)
                }
                DictationSection(settings: settings, dictation: dictation)
                WirelessSection(settings: settings, server: server)
            }
            .navigationTitle("PadInput")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: String) -> some View {
        HStack {
            Text(title).frame(width: 120, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: fmt, value.wrappedValue)).monospacedDigit().frame(width: 52, alignment: .trailing)
        }
    }
}

struct DictationSection: View {
    @Bindable var settings: Settings
    let dictation: Dictation

    var body: some View {
        Section("Dictation") {
            Picker("Language", selection: $settings.dictationLanguage) {
                Text("Automatic").tag(0); Text("Icelandic").tag(1); Text("English").tag(2)
            }
            HStack {
                Text("Speech Model")
                Spacer()
                Text(statusText).foregroundStyle(.secondary)
            }
            switch dictation.state {
            case .downloading(let p):
                ProgressView(value: p)
                Button("Cancel Download", role: .cancel) { dictation.cancelDownload() }
            default:
                if dictation.modelOnDisk {
                    Button("Delete Model", role: .destructive) { dictation.deleteModel() }
                } else {
                    Button("Download Model (\(Dictation.modelSizeText))") { dictation.download() }
                }
            }
            Text("Tap the microphone, speak, tap again: the text is typed on your Mac. Speech is transcribed on this iPad with Whisper; audio never leaves it. Automatic detects the language for each phrase; choose Icelandic or English if it guesses wrong.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch dictation.state {
        case .downloading(let p): "Downloading \(Int(p * 100))%"
        case .preparing: "Preparing…"
        default: dictation.modelLoaded ? "Ready" : (dictation.modelOnDisk ? "Downloaded" : "Not Downloaded")
        }
    }
}

struct WirelessSection: View {
    @Bindable var settings: Settings
    let server: PadServer

    var body: some View {
        Section("Wireless") {
            Toggle("Allow Wi-Fi Connection", isOn: $settings.wifiEnabled)
            if settings.wifiEnabled {
                switch server.pairingState {
                case .off:
                    Button("Pair with a Mac…") { server.startPairing() }
                case .waiting:
                    HStack { ProgressView(); Text("Waiting for Your Mac. On the Mac, choose Pair iPad over Wi-Fi from the PadInput menu.") }
                    Button("Cancel", role: .cancel) { server.cancelPairing() }
                case .confirm(let code):
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Does Your Mac Show This Code?").font(.subheadline)
                        Text(code.prefix(3) + " " + code.suffix(3)).font(.system(size: 40, weight: .semibold, design: .monospaced))
                        HStack { Button("Codes Match") { server.confirmPairing(true) }.buttonStyle(.borderedProminent)
                                 Button("Don't Match", role: .destructive) { server.confirmPairing(false) } }
                    }
                case .paired(let name):
                    Label("Paired with \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Done") { server.cancelPairing() }
                case .failed(let why):
                    Label(why, systemImage: "xmark.circle").foregroundStyle(.red)
                    Button("Try Again") { server.startPairing() }
                }
                ForEach(server.pairings, id: \.id) { r in
                    HStack { Image(systemName: "laptopcomputer"); Text(r.peerName.isEmpty ? "Mac" : r.peerName); Spacer()
                             Button("Forget", role: .destructive) { server.forget(r) }.buttonStyle(.borderless) }
                }
                Text("USB is always used when the cable is connected. Wi-Fi works on the same network or directly (peer-to-peer) and is encrypted and authenticated after one-time pairing.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Hard to hit by accident: needs a deliberate press-and-hold. Shrinks on touch-down for immediate feedback.
struct MenuButton: View {
    let action: () -> Void
    @State private var pressing = false
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 42, height: 42)
            .glassEffect(.regular.interactive(), in: .circle)
            .scaleEffect(pressing ? 0.92 : 1)
            .animation(DS.Motion.animation(DS.Motion.snap), value: pressing)
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0.7, perform: action, onPressingChanged: { pressing = $0 })
            .accessibilityLabel("Settings")
            .accessibilityHint("Press and hold, or double-tap with VoiceOver")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

struct StatusPill: View {
    let server: PadServer
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(server.status == .connected ? Color.green : Color.orange).frame(width: 9, height: 9)
            Text(label).font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }
    private var label: String {
        switch server.status {
        case .starting: return "Starting"
        case .waiting: return "Waiting for Mac"
        case .connected:
            if let l = server.latency { return String(format: "%@ · %.1f ms (med %.1f)", server.link.rawValue, l.lastMs, l.medianMs) }
            return "\(server.link.rawValue) · connected"
        }
    }
}
