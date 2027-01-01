import SwiftUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var playerNamespace
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false
    @State private var dismissDragProgress: CGFloat = 0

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

    private var animatedShowFullPlayer: Binding<Bool> {
        Binding(
            get: { showFullPlayer },
            set: { newValue in
                guard newValue != showFullPlayer else { return }
                if newValue {
                    dismissDragProgress = 0
                }
                withAnimation(reduceMotion ? nil : PlayerTransitionSpec.spring) {
                    showFullPlayer = newValue
                }
            }
        )
    }

    private var expandedFactor: CGFloat {
        guard showFullPlayer else { return 0 }
        return max(0, min(1, 1 - dismissDragProgress))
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
            // 1. 原生系统 TabView：配合高不透明度深色背景与底部渐变遮罩，杜绝底层歌名透字发花
            nativeTabView
                .scaleEffect(reduceMotion ? 1 : 1 - expandedFactor * 0.045)
                .clipShape(RoundedRectangle(cornerRadius: expandedFactor * 28, style: .continuous))
                .overlay {
                    if expandedFactor > 0.001 {
                        Color.black.opacity(Double(expandedFactor) * 0.36)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }
                .allowsHitTesting(!showFullPlayer)

            // 2. 悬浮液态玻璃 MiniPlayerBar（全局唯一实例，浮于原生液态玻璃 TabBar 之上，支持 matchedGeometryEffect 无缝展开）
            if !showFullPlayer, player.currentTrack != nil {
                MiniPlayerBar(namespace: playerNamespace) {
                    dismissDragProgress = 0
                    withAnimation(reduceMotion ? nil : PlayerTransitionSpec.spring) {
                        showFullPlayer = true
                    }
                }
                .padding(.bottom, 64)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .zIndex(5)
                .transition(.opacity)
            }

            // 3. 全屏播放页 Overlay（matchedGeometryEffect 无缝形变展开 + 跟手下拉收起）
            if showFullPlayer {
                FullPlayerView(
                    namespace: playerNamespace,
                    dismissDragProgress: $dismissDragProgress,
                    onDismiss: {
                        withAnimation(reduceMotion ? nil : PlayerTransitionSpec.spring) {
                            dismissDragProgress = 0
                            showFullPlayer = false
                        }
                    }
                )
                .zIndex(10)
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onChange(of: player.currentTrack?.id) { _, newID in
            if newID == nil && showFullPlayer {
                withAnimation(reduceMotion ? nil : PlayerTransitionSpec.spring) {
                    dismissDragProgress = 0
                    showFullPlayer = false
                }
            }
        }
    }
}
