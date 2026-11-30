import SwiftUI

@main
struct FamilyTVAssistantApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .task {
                    #if DEBUG
                    // Opt-in wired diagnostics: never starts playback or speech.
                    if ProcessInfo.processInfo.arguments.contains("--tv-read-only-check") {
                        await model.checkTelevision()
                        return
                    }
                    #endif
                    await model.prepare()
                }
        }
    }
}
