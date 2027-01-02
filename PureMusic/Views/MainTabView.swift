import SwiftUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedTab: Int = 0
    @State private var isPlayerExpanded: Bool = false
    @State private var playerMounted: Bool = false

    init() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.12, alpha: 0.92)
                : UIColor.systemBackground.withAlphaComponent(0.92)
        }
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    private func setPlayerExpanded(_ expand: Bool) {
        guard expand != isPlayerExpanded else { return }
        if expand {
            guard player.currentTrack != nil else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : PlayerTransitionSpec.transitionSpring) {
                playerMounted = true
                isPlayerExpanded = true
            }
        } else {
            // Only remove the surface once it has actually left the screen.
            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .smooth(duration: 0.34),
                          completionCriteria: .removed) {
                isPlayerExpanded = false
            } completion: {
                guard !isPlayerExpanded else { return }
                playerMounted = false
            }
        }
    }

    private var animatedShowFullPlayer: Binding<Bool> {
        Binding(
            get: { isPlayerExpanded },
            set: { newValue in
                guard newValue != isPlayerExpanded else { return }
                setPlayerExpanded(newValue)
            }
        )
    }

    @ViewBuilder
    private var nativeTabView: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab) {
                Tab("主页", systemImage: "house.fill", value: 0) {
                    HomeView(showFullPlayer: animatedShowFullPlayer)
                }

                Tab("音乐库", systemImage: "rectangle.stack.fill", value: 1) {
                    PlaylistsView(showFullPlayer: animatedShowFullPlayer)
                }

                Tab("设置", systemImage: "gearshape.fill", value: 2) {
                    SettingsView(showFullPlayer: animatedShowFullPlayer)
                }
            }
            .tint(AppTheme.appleMusicRed)
        } else {
            TabView(selection: $selectedTab) {
                HomeView(showFullPlayer: animatedShowFullPlayer)
                    .tabItem {
                        Label("主页", systemImage: "house.fill")
                    }
                    .tag(0)

                PlaylistsView(showFullPlayer: animatedShowFullPlayer)
                    .tabItem {
                        Label("音乐库", systemImage: "rectangle.stack.fill")
                    }
                    .tag(1)

                SettingsView(showFullPlayer: animatedShowFullPlayer)
                    .tabItem {
                        Label("设置", systemImage: "gearshape.fill")
                    }
                    .tag(2)
            }
            .tint(AppTheme.appleMusicRed)
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // The tab and mini player stay in place behind the moving sheet.
            nativeTabView
                .allowsHitTesting(!isPlayerExpanded)
                .accessibilityHidden(isPlayerExpanded)

            if player.currentTrack != nil {
                MiniPlayerBar {
                    setPlayerExpanded(true)
                }
                .padding(.bottom, 64)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .accessibilityHidden(isPlayerExpanded)
                .allowsHitTesting(!isPlayerExpanded)
                .zIndex(5)
            }

            if playerMounted {
                FullPlayerView(isExpanded: isPlayerExpanded) { setPlayerExpanded(false) }
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .move(edge: .bottom),
                        removal: .identity
                    ))
                    .zIndex(10)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onChange(of: player.currentTrack?.id) { _, newID in
            if newID == nil && (isPlayerExpanded || playerMounted) {
                setPlayerExpanded(false)
            }
        }
    }
}
