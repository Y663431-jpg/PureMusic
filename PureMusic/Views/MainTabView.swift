import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var playerNamespace
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false
    @State private var dismissDragProgress: CGFloat = 0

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

    var body: some View {
        ZStack(alignment: .bottom) {
            // 1. 底层三标签内容区（保持各 Tab 的 NavigationStack 状态不丢失）
            ZStack {
                HomeView(showFullPlayer: animatedShowFullPlayer)
                    .opacity(selectedTab == 0 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 0 && !showFullPlayer)
                    .accessibilityHidden(selectedTab != 0 || showFullPlayer)

                PlaylistsView(showFullPlayer: animatedShowFullPlayer)
                    .opacity(selectedTab == 1 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 1 && !showFullPlayer)
                    .accessibilityHidden(selectedTab != 1 || showFullPlayer)

                SettingsView(showFullPlayer: animatedShowFullPlayer)
                    .opacity(selectedTab == 2 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 2 && !showFullPlayer)
                    .accessibilityHidden(selectedTab != 2 || showFullPlayer)
            }
            .scaleEffect(reduceMotion ? 1 : 1 - expandedFactor * 0.045)
            .clipShape(RoundedRectangle(cornerRadius: expandedFactor * 28, style: .continuous))
            .overlay {
                if expandedFactor > 0.001 {
                    Color.black.opacity(Double(expandedFactor) * 0.36)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)

            // 2. 底部悬浮区：唯一全局 MiniPlayerBar + 同步下移淡出的液态玻璃 TabBar
            VStack(spacing: 8) {
                if !showFullPlayer, player.currentTrack != nil {
                    MiniPlayerBar(namespace: playerNamespace) {
                        dismissDragProgress = 0
                        withAnimation(reduceMotion ? nil : PlayerTransitionSpec.spring) {
                            showFullPlayer = true
                        }
                    }
                    .transition(.opacity)
                }

                floatingTabBar
                    .offset(y: expandedFactor * 120)
                    .opacity(Double(1 - expandedFactor))
                    .allowsHitTesting(!showFullPlayer)
            }
            .padding(.bottom, 6)
            .zIndex(5)

            // 3. 全屏播放页 Overlay（matchedGeometryEffect 无缝形变展开）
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

    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            tabItem(title: "主页", icon: "house.fill", tag: 0)
            tabItem(title: "音乐库", icon: "music.note.house.fill", tag: 1)
            tabItem(title: "设置", icon: "gearshape.fill", tag: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .pureGlassCapsule(interactive: true)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.12), radius: 14, y: 6)
        .padding(.horizontal, 22)
    }

    private func tabItem(title: String, icon: String, tag: Int) -> some View {
        let active = selectedTab == tag
        return Button {
            guard selectedTab != tag else { return }
            HapticManager.shared.selection()
            selectedTab = tag
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: active ? .semibold : .medium))
                Text(title)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background {
                if active {
                    Capsule()
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
