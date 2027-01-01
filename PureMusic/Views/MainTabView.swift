import SwiftUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedTab: Int = 0
    @State private var isPlayerExpanded: Bool = false
    @State private var playerMounted: Bool = false
    @State private var playerDragOffset: CGFloat = 0
    @State private var unmountTask: Task<Void, Never>?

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
        unmountTask?.cancel()
        if expand {
            guard player.currentTrack != nil else { return }
            if !playerMounted {
                playerDragOffset = 0
                playerMounted = true
            }
            // 下一帧启动展开弹簧，保证首次挂载时从底部位置平滑上浮展开，杜绝跳变
            Task { @MainActor in
                withAnimation(reduceMotion ? nil : PlayerTransitionSpec.transitionSpring) {
                    playerDragOffset = 0
                    isPlayerExpanded = true
                }
            }
        } else {
            // 严禁在此处提前将 playerDragOffset 归零：让播放页直接从当前跟手拖到的位置顺滑向下缩进并淡出
            withAnimation(reduceMotion ? nil : PlayerTransitionSpec.transitionSpring) {
                isPlayerExpanded = false
            }
            unmountTask = Task { @MainActor in
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(460))
                }
                guard !Task.isCancelled, !isPlayerExpanded else { return }
                playerMounted = false
                playerDragOffset = 0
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

    /// 连续下拉进度 progress ∈ [0, 1]
    private var dragProgress: CGFloat {
        min(max(playerDragOffset / 350, 0), 1)
    }

    /// 底层页面联动景深因子：全屏展开且未拖拽时为 1，随下拉进度实时恢复至 0
    private var depthFactor: CGFloat {
        isPlayerExpanded ? (1 - dragProgress) : 0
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
            // 1. 底层主页与 TabView：打开播放页时缩至 0.94 + 圆角 24pt + 轻微暗遮罩，下拉时随 progress 实时还原至 1.0 / 0pt / 0
            nativeTabView
                .scaleEffect(reduceMotion ? 1 : 1 - depthFactor * 0.06, anchor: .center)
                .clipShape(RoundedRectangle(cornerRadius: depthFactor * 24, style: .continuous))
                .overlay {
                    if depthFactor > 0.001 {
                        Color.black.opacity(Double(depthFactor) * 0.34)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }
                .allowsHitTesting(!isPlayerExpanded)

            // 2. 底部悬浮迷你播放条：随全屏播放页展开/收起平滑淡出淡入
            if player.currentTrack != nil {
                MiniPlayerBar {
                    setPlayerExpanded(true)
                }
                .padding(.bottom, 64)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .scaleEffect(isPlayerExpanded ? 0.96 : 1.0, anchor: .bottom)
                .opacity(isPlayerExpanded ? 0 : 1)
                .allowsHitTesting(!isPlayerExpanded)
                .zIndex(5)
            }

            // 3. 全屏播放页 Overlay：支持 1:1 全程跟手拖拽、中途反悔回弹、松手从当前 dragOffset 顺滑下沉收起
            if playerMounted {
                FullPlayerView(
                    isExpanded: isPlayerExpanded,
                    dragOffset: $playerDragOffset,
                    onDismiss: {
                        setPlayerExpanded(false)
                    }
                )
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
