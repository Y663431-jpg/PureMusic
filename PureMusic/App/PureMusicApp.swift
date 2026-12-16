import SwiftUI

@main
struct PureMusicApp: App {
    @StateObject private var player = AudioPlayerManager.shared
    @StateObject private var library = LibraryStore.shared
    @StateObject private var cacheManager = AudioCacheManager.shared
    @StateObject private var sourceManager = AudioSourceManager.shared
    @StateObject private var biliAuth = BilibiliAuthStore.shared
    @StateObject private var haptics = HapticManager.shared

    @AppStorage("puremusic.appearanceMode") private var appearanceRaw: String = AppAppearanceMode.oledBlack.rawValue

    private var appearanceMode: AppAppearanceMode {
        AppAppearanceMode(rawValue: appearanceRaw) ?? .oledBlack
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(player)
                .environmentObject(library)
                .environmentObject(cacheManager)
                .environmentObject(sourceManager)
                .environmentObject(biliAuth)
                .environmentObject(haptics)
                .preferredColorScheme(appearanceMode.preferredColorScheme)
        }
    }
}
