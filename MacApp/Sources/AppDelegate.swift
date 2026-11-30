import AppKit
import ApplicationServices
import ServiceManagement
import PadInputKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coordinator = Coordinator()
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let latencyLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let permLine = NSMenuItem(title: "", action: #selector(openAccessibility), keyEquivalent: "")
    private let recordItem = NSMenuItem(title: "Record Touch Trace", action: #selector(toggleRecord), keyEquivalent: "r")
    private let wifiItem = NSMenuItem(title: "Wi-Fi Fallback", action: #selector(toggleWifi), keyEquivalent: "")
    private let pairItem = NSMenuItem(title: "Pair iPad over Wi-Fi…", action: #selector(pairIPad), keyEquivalent: "")
    private let forgetItem = NSMenuItem(title: "Forget Wi-Fi Pairings", action: #selector(forgetPairings), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var pairingBusy = false
    private let pauseItem = NSMenuItem(title: "Pause Input", action: #selector(togglePause), keyEquivalent: "p")

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        [permLine, pauseItem, recordItem, wifiItem, pairItem, forgetItem, loginItem].forEach { $0.target = self }
        let quit = NSMenuItem(title: "Quit PadInput", action: #selector(quit), keyEquivalent: "q"); quit.target = self
        [statusLine, latencyLine, .separator(), permLine, pauseItem, recordItem, .separator(), wifiItem, pairItem, forgetItem, .separator(), loginItem, .separator(), quit].forEach(menu.addItem)
        item.menu = menu

        coordinator.onChange = { [weak self] in DispatchQueue.main.async { self?.refresh() } }
        coordinator.start()

        if !AXIsProcessTrusted() {
            // Shows the system prompt once; the menu item keeps guiding afterwards.
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.coordinator.kick()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.coordinator.injector.releaseAll(); self?.coordinator.kick()
        }
        // Debug hook:  notification "com.padinput.PadInput.debug" with userInfo ["shortcut": mission|expose|left|right]
        DistributedNotificationCenter.default().addObserver(forName: .init("com.padinput.PadInput.debug"), object: nil, queue: .main) { [weak self] n in
            if let s = n.userInfo?["shortcut"] as? String { self?.coordinator.injector.debugShortcut(s) }
            if n.userInfo?["selftest"] != nil { self?.runKeyboardSelfTest() }
            if n.userInfo?["pair"] != nil { self?.pairIPad() }
            if n.userInfo?["login"] != nil {
                self?.toggleLogin()
                try? "login status: \(SMAppService.mainApp.status.rawValue)".write(toFile: NSTemporaryDirectory() + "padinput-login.txt", atomically: true, encoding: .utf8)
            }
            if let count = n.userInfo?["bench"] as? Int {
                self?.coordinator.bench(count: count, interval: Double((n.userInfo?["interval"] as? Int) ?? 5) / 1000) { text in
                    try? text.write(toFile: NSTemporaryDirectory() + "padinput-bench.txt", atomically: true, encoding: .utf8)
                }
            }
        }
        refresh()
    }

    /// Opening the app again (Finder, Spotlight, Dock) opens its menu, so a menu-bar-only app never looks "dead".
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        refresh(); item.button?.performClick(nil); return false
    }

    func applicationWillTerminate(_ n: Notification) { coordinator.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }

    private func refresh() {
        let st = coordinator.status
        let symbol: String
        switch st {
        case .connected: symbol = "ipad.badge.checkmark"
        case .waitingForApp: symbol = "ipad.landscape"
        case .noDevice: symbol = "ipad.slash"
        }
        item.button?.image = NSImage(systemSymbolName: coordinator.injector.paused ? "pause.circle" : symbol, accessibilityDescription: "PadInput")
        statusLine.title = {
            switch st {
            case .connected: return "iPad connected (\(coordinator.link.rawValue))"
            case .waitingForApp: return coordinator.link == .wifi ? "iPad found on Wi-Fi — connecting…" : "iPad found — open PadInput on the iPad"
            case .noDevice: return coordinator.wifiEnabled && !coordinator.store.all().isEmpty ? "No iPad on USB — looking on Wi-Fi…" : "No iPad on USB"
            }
        }()
        if let l = coordinator.latency, st == .connected {
            latencyLine.title = String(format: "Round trip: %.1f ms  (median %.1f, p95 %.1f)", l.lastMs, l.medianMs, l.p95Ms)
        } else { latencyLine.title = "Round trip: —" }
        let trusted = AXIsProcessTrusted()
        permLine.title = trusted ? "Accessibility: granted ✓" : "Accessibility NOT granted — click to open Settings…"
        permLine.action = trusted ? nil : #selector(openAccessibility)
        recordItem.title = coordinator.isRecording ? "Stop Recording Trace" : "Record Touch Trace"
        wifiItem.state = coordinator.wifiEnabled ? .on : .off
        forgetItem.isEnabled = !coordinator.store.all().isEmpty
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        pauseItem.state = coordinator.injector.paused ? .on : .off
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func togglePause() { coordinator.injector.paused.toggle(); refresh() }
    @objc private func toggleRecord() {
        if coordinator.isRecording {
            if let url = coordinator.stopRecording() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } else { coordinator.startRecording() }
        refresh()
    }
    /// Injects keys into a scratch text view and writes what actually arrived to $TMPDIR/padinput-selftest.txt.
    private func runKeyboardSelfTest() {
        let win = NSWindow(contentRect: NSRect(x: 200, y: 400, width: 500, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        let tv = NSTextView(frame: win.contentView!.bounds); tv.autoresizingMask = [.width, .height]
        win.contentView?.addSubview(tv); win.title = "PadInput self-test"; win.isReleasedWhenClosed = false
        NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil); win.makeFirstResponder(tv)
        let k = coordinator.injector.keys
        func tap(_ c: UInt16) { k.key(c, down: true); usleep(15_000); k.key(c, down: false); usleep(15_000) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            // Never type into another app: only run if our scratch window really has keyboard focus.
            let focused = DispatchQueue.main.sync { NSApp.isActive && win.isKeyWindow && win.firstResponder === tv }
            guard focused else {
                try? "ABORTED: scratch window not focused".write(toFile: NSTemporaryDirectory() + "padinput-selftest.txt", atomically: true, encoding: .utf8)
                DispatchQueue.main.async { win.close() }; return
            }
            for c: UInt16 in [4, 14, 37, 37, 31] { tap(c) }                         // h e l l o
            k.key(56, down: true); tap(4); k.key(56, down: false)                    // shift+h
            k.key(49, down: true); k.key(49, down: false)                            // space
            k.key(7, down: true); Thread.sleep(forTimeInterval: 0.9); k.key(7, down: false)   // hold x: repeats
            for c: UInt16 in [10, 50] { tap(c) }                                     // the two ISO/ANSI-sensitive keys
            k.setKeyboardType(iso: true); for c: UInt16 in [10, 50] { tap(c) }
            k.setKeyboardType(iso: false); for c: UInt16 in [10, 50] { tap(c) }
            k.typeText(" Þetta er próf: æ ö ð é — ok 🙂")
            k.key(56, down: true); usleep(30_000)
            let shiftInSource = CGEventSource.flagsState(.hidSystemState).contains(.maskShift)
            k.key(56, down: false)
            Thread.sleep(forTimeInterval: 0.3)
            DispatchQueue.main.async {
                let out = tv.string + "|sourceTracksShift=\(shiftInSource)|fires=\(k.repeatFires)|timing=\(KeyInjector.repeatTiming())"
                try? out.write(toFile: NSTemporaryDirectory() + "padinput-selftest.txt", atomically: true, encoding: .utf8)
                win.close()
            }
        }
    }

    @objc private func toggleWifi() { coordinator.wifiEnabled.toggle(); refresh() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change Launch at Login"; a.informativeText = error.localizedDescription; a.runModal()
        }
        refresh()
    }

    @objc private func forgetPairings() {
        let a = NSAlert(); a.messageText = "Forget all Wi-Fi pairings?"
        a.informativeText = "Your iPad will need to be paired again before it can connect over Wi-Fi. USB is not affected."
        a.addButton(withTitle: "Forget"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        coordinator.store.removeAll(); coordinator.kick(); refresh()
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; NSApp.activate(ignoringOtherApps: true); a.runModal()
    }

    /// Pair with an iPad that is in pairing mode: both devices show a 6-digit code; you confirm they match.
    @objc private func pairIPad() {
        guard !pairingBusy else { return }
        pairingBusy = true
        let browser = WifiBrowser(); browser.start()
        DispatchQueue.global().async { [weak self] in
            var peers = [WifiPeer]()
            for _ in 0..<20 { Thread.sleep(forTimeInterval: 0.25); peers = browser.peers.filter(\.pairingMode); if !peers.isEmpty { Thread.sleep(forTimeInterval: 0.5); peers = browser.peers.filter(\.pairingMode); break } }
            browser.stop()
            DispatchQueue.main.async { self?.pickAndPair(peers) }
        }
    }

    private func pickAndPair(_ peers: [WifiPeer]) {
        guard let first = peers.first else {
            pairingBusy = false
            alert("No iPad in pairing mode found", "On the iPad: press and hold ⋯ → Wireless → turn on “Allow Wi-Fi connection” → “Pair with a Mac…”, then choose this menu item again. Both devices must be on the same Wi-Fi network (or have Wi-Fi on for direct connection). If macOS asked for Local Network access, allow it.")
            return
        }
        var peer = first
        if peers.count > 1 {
            let a = NSAlert(); a.messageText = "Which iPad?"
            let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26)); pop.addItems(withTitles: peers.map(\.name)); a.accessoryView = pop
            a.addButton(withTitle: "Pair"); a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { pairingBusy = false; return }
            peer = peers[pop.indexOfSelectedItem]
        }
        let target = peer
        DispatchQueue.global().async { [weak self] in
            guard let self, let t = WifiBrowser.connect(to: target) else {
                DispatchQueue.main.async { self?.pairingBusy = false; self?.alert("Couldn't reach the iPad", "Make sure the iPad app is open with pairing mode on.") }
                return
            }
            let sec = SecureTransport(inner: t, role: .client(credential: nil), deviceName: Coordinator.deviceName)
            sec.onPairingCode = { [weak self] code in
                DispatchQueue.main.async {
                    let a = NSAlert(); a.messageText = "Pairing code: \(code.prefix(3)) \(code.suffix(3))"
                    a.informativeText = "Does “\(target.name)” show the same code? Only continue if the codes are identical."
                    a.addButton(withTitle: "Codes match"); a.addButton(withTitle: "Cancel")
                    NSApp.activate(ignoringOtherApps: true)
                    sec.confirmPairing(a.runModal() == .alertFirstButtonReturn)
                    _ = self
                }
            }
            sec.onPaired = { [weak self] rec in
                self?.coordinator.store.save(rec)
                DispatchQueue.main.async { self?.pairingBusy = false; self?.refresh(); self?.alert("Paired with \(rec.peerName)", "The iPad will now connect over Wi-Fi whenever the USB cable isn't attached.") }
            }
            sec.onFailure = { [weak self] f in DispatchQueue.main.async {
                guard let self, self.pairingBusy else { return }
                let why: String
                switch f {
                case .rejected: why = "The iPad refused (pairing mode is off or it was cancelled)."
                case .closed: why = "The iPad closed the connection."
                case .timeout: why = "No answer from the iPad in time."
                case .badProof, .mismatch: why = "The security check failed."
                }
                self.pairingBusy = false; self.alert("Pairing didn't complete", "\(why) Try again from the iPad's Wireless settings.")
            } }
            sec.start()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
