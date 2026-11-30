import SwiftUI

@main
struct PadInputApp: App {
    @State private var server = PadServer()
    @State private var settings = Settings()
    @State private var dictation = Dictation()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView(server: server, settings: settings, dictation: dictation)
                .preferredColorScheme(settings.colorScheme)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true; UIApplication.shared.applicationSupportsShakeToEdit = false; server.start(); if settings.grabSound || settings.clickSound { Sounds.shared.warmUp() }
                    Task { await dictation.load() }                       // no-op until the model has been downloaded
                    if let wav = ProcessInfo.processInfo.environment["PADINPUT_DICTATION_WAV"] {      // test hook
                        Task { await dictation.selfTest(path: wav, language: ProcessInfo.processInfo.environment["PADINPUT_DICTATION_LANG"]) }
                    }
                }
                .onChange(of: phase) { _, p in
                    if p == .active { UIApplication.shared.isIdleTimerDisabled = true; server.start() }
                }
        }
    }
}
