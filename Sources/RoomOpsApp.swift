import SwiftUI

@main
struct RoomOpsApp: App {
    @StateObject private var store = GameStore()

    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.phase == .playing || store.phase == .victory || store.phase == .defeat {
                    ARFPSView(store: store)
                        .ignoresSafeArea()
                }

                switch store.phase {
                case .menu:
                    LobbyView(store: store)
                case .playing:
                    GameHUDView(store: store)
                case .victory, .defeat:
                    MatchResultView(store: store)
                }
            }
            .preferredColorScheme(.dark)
            .statusBarHidden(true)
            .onOpenURL { url in
                if url.scheme == "roomops", url.host == "play" {
                    store.startMatch()
                }
            }
        }
    }
}
