import SwiftUI
import UIKit

@MainActor
final class PureMusicAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UIWindow.appearance().overrideUserInterfaceStyle = .dark
        application.beginReceivingRemoteControlEvents()
        Self.enforceDarkModeOnAllWindows()
        return true
    }

    @MainActor
    static func enforceDarkModeOnAllWindows() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != .dark {
                    window.overrideUserInterfaceStyle = .dark
                }
            }
        }
    }
}

/// 在任意 Window 挂载瞬间强制锁死深色外观，防止系统弹窗（如 AirPlay 路由菜单）退回浅色或状态栏变黑字。
private struct DarkWindowEnforcer: UIViewRepresentable {
    func makeUIView(context: Context) -> EnforcerView {
        EnforcerView()
    }

    func updateUIView(_ uiView: EnforcerView, context: Context) {
        uiView.enforceDark()
    }

    final class EnforcerView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            enforceDark()
        }

        func enforceDark() {
            window?.overrideUserInterfaceStyle = .dark
            PureMusicAppDelegate.enforceDarkModeOnAllWindows()
        }
    }
}

@main
struct PureMusicApp: App {
    @UIApplicationDelegateAdaptor(PureMusicAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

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
                .background(DarkWindowEnforcer().allowsHitTesting(false))
                .preferredColorScheme(.dark)
                .onAppear {
                    PureMusicAppDelegate.enforceDarkModeOnAllWindows()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        PureMusicAppDelegate.enforceDarkModeOnAllWindows()
                    }
                }
        }
    }
}
