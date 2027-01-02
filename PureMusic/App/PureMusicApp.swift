import Intents
import SwiftUI
import UIKit

@MainActor
final class PureMusicAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        guard intent is INPlayMediaIntent else { return nil }
        return VoicePlaybackHandler()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.beginReceivingRemoteControlEvents()
        return true
    }
}

@main
struct PureMusicApp: App {
    @UIApplicationDelegateAdaptor(PureMusicAppDelegate.self) private var appDelegate

    @StateObject private var player = AudioPlayerManager.shared
    @StateObject private var library = LibraryStore.shared
    @StateObject private var cacheManager = AudioCacheManager.shared
    @StateObject private var sourceManager = AudioSourceManager.shared
    @StateObject private var haptics = HapticManager.shared

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(player)
                .environmentObject(library)
                .environmentObject(cacheManager)
                .environmentObject(sourceManager)
                .environmentObject(haptics)
        }
    }
}
