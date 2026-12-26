import SwiftUI

@main
struct EncoreApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player
    @Environment(\.scenePhase) private var phase

    init() {
        let l = Library()
        _library = StateObject(wrappedValue: l)
        _player = StateObject(wrappedValue: Player(library: l))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .tint(.pink)
                .onOpenURL { url in Task { await library.importFiles([url]) } }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await library.scan() } } else { library.saveNow(); player.saveState() }
        }
    }
}
