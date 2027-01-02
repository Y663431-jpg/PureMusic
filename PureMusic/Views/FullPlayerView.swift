import UIKit
import AVKit
import MediaPlayer
import SwiftUI

enum PlayerMotionStrength: String, CaseIterable {
    case gentle = "轻柔", standard = "标准", strong = "明显"
    var amount: Double {
        switch self {
        case .gentle: return 0.45
        case .standard: return 0.75
        case .strong: return 1
        }
    }
}

enum PlayerMenuSurface: String, CaseIterable {
    case glass = "液态玻璃", frosted = "磨砂玻璃", solid = "纯色"
}

struct FullPlayerView: View {
    let isExpanded: Bool
    let onDismiss: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager

    @State private var displayTab: PlayerDisplayTab = .artwork
    @State private var showOptions = false
    @State private var showQueueSheet = false
    @State private var showAddToPlaylist = false
    @State private var showQualitySheet = false
    @State private var showSleepTimerDialog = false

    @State private var lyricsVisible = false
    @State private var auxBadgesVisible = true
    @State private var lyricsTransitionTask: Task<Void, Never>?
    @State private var isScrubbingProgress = false
    @State private var lyricsAtTop = true

    private static let lyricsMorphSpring: Animation = .spring(response: 0.42, dampingFraction: 0.88)

    private enum PlayerDisplayTab: String, CaseIterable, Identifiable {
        case artwork = "封面"
        case lyrics = "歌词"
        var id: String { rawValue }
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showingLyrics: Bool { displayTab == .lyrics }
    private var art: URL? { player.currentTrack?.coverURL }

    private func dismissPlayer() {
        lyricsTransitionTask?.cancel()
        showOptions = false
        onDismiss()
    }

    var body: some View {
        GeometryReader { geo in
            let topInset = geo.safeAreaInsets.top
            let bottomInset = geo.safeAreaInsets.bottom
            let leadingInset = geo.safeAreaInsets.leading
            let trailingInset = geo.safeAreaInsets.trailing
            let fullWidth = geo.size.width + leadingInset + trailingInset
            let fullHeight = geo.size.height + topInset + bottomInset
            let compact = geo.size.height < 675
            let wide = geo.size.width > geo.size.height
            let topDismissZoneMaxY = topInset + (compact ? 28 : 40) + 72

            ZStack {
                // 全屏流光氛围背景
                ZStack {
                    Color.black
                    if let art {
                        AlbumGlow(url: art, active: isExpanded && player.isPlaying && !showOptions && !reduceMotion && scenePhase == .active)
                            .id(art)
                            .transition(.opacity)
                    }
                    LinearGradient(
                        colors: [.black.opacity(0.34), .black.opacity(0.46), .black.opacity(0.76)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                .clipped()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: art)

                VStack(spacing: 0) {
                    // 顶部抓手区：用 onTapGesture 替代 Button，避免点击控件吞掉下拉手势
                    Capsule()
                        .fill(.white.opacity(0.46))
                        .frame(width: 38, height: 5)
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 28 : 40)
                        .contentShape(Rectangle())
                        .onTapGesture { dismissPlayer() }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("收起播放器")

                    if let error = player.errorMessage {
                        errorBanner(error)
                            .lineLimit(2)
                    }

                    if wide {
                        HStack(spacing: 30) {
                            wideStage
                            VStack(spacing: 8) {
                                coreHeaderRow(compactText: false)
                                auxiliaryBadges
                                controls(compact: true)
                            }
                            .frame(width: min(330, geo.size.width * 0.46))
                        }
                    } else {
                        VStack(spacing: compact ? 6 : 10) {
                            portraitStage(compact: compact)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            controls(compact: compact)
                        }
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, min(36, geo.size.width * 0.078))
                .padding(.top, topInset)
                .padding(.bottom, bottomInset + (compact ? 4 : 12))
                .padding(.leading, leadingInset)
                .padding(.trailing, trailingInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }
            .frame(width: fullWidth, height: fullHeight)
            .modifier(PlayerSurface(
                isExpanded: isExpanded, fullHeight: fullHeight,
                topDismissZoneMaxY: topDismissZoneMaxY, showingLyrics: showingLyrics,
                lyricsAtTop: lyricsAtTop, blocked: isScrubbingProgress || showOptions,
                onDismiss: dismissPlayer
            ))
            .position(
                x: (geo.size.width + trailingInset - leadingInset) / 2,
                y: (geo.size.height + bottomInset - topInset) / 2
            )
            .allowsHitTesting(isExpanded)
        }
        .accessibilityHidden(showOptions || !isExpanded)
        .overlayPreferenceValue(OptionsAnchor.self) { anchor in
            if showOptions, let track = player.currentTrack {
                GeometryReader { geo in
                    let button = anchor.map { geo[$0] } ?? .zero
                    let above = button.midY > geo.size.height / 2
                    let inset = max(12, geo.size.width - button.maxX)
                    Color.black.opacity(0.14).ignoresSafeArea()
                        .onTapGesture { showOptions = false }
                        .accessibilityHidden(true)
                    PlayerOptionsMenu(
                        state: .init(
                            trackID: track.id,
                            quality: player.currentQualityLabel,
                            cached: cacheManager.isCached(track),
                            percent: cacheManager.downloadProgress[track.id].map { Int($0 * 100) },
                            timer: player.sleepTimerOption == .off ? "定时关闭" : "定时关闭 · \(player.sleepTimerOption.title)",
                            mode: player.roaming ? "退出私人漫游" : "播放模式 · \(player.playbackMode.title)",
                            modeIcon: player.playbackMode.iconName
                        ),
                        quality: { showOptions = false; showQualitySheet = true },
                        download: { showOptions = false; cacheManager.download(track: track) },
                        cancel: { showOptions = false; cacheManager.cancelDownload(trackID: track.id) },
                        playlist: { showOptions = false; showAddToPlaylist = true },
                        timer: { showOptions = false; showSleepTimerDialog = true },
                        mode: { showOptions = false; player.cyclePlaybackMode() },
                        dismiss: { showOptions = false }
                    ).equatable()
                    .padding(.trailing, inset)
                    .padding(.leading, 12)
                    .padding(.top, above ? 6 : button.maxY + 4)
                    .padding(.bottom, above ? max(0, geo.size.height - button.minY + 4) : 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: above ? .bottomTrailing : .topTrailing)
                }
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                showOptions = false
            }
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            showOptions = false
            player.cancelManualSeek()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                player.cancelManualSeek()
            }
        }
        .onDisappear {
            lyricsTransitionTask?.cancel()
            player.cancelManualSeek()
        }
        .sheet(isPresented: $showQueueSheet) {
            PlaybackQueueSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(28)
                .presentationBackground {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Color(white: 0.08).opacity(0.78)
                    }
                }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $showQualitySheet) {
            QualitySelectorSheet()
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "定时关闭",
            isPresented: $showSleepTimerDialog,
            titleVisibility: .visible
        ) {
            ForEach(SleepTimerOption.allCases) { option in
                Button(
                    player.sleepTimerOption == option ? "✓ \(option.title)" : option.title
                ) {
                    player.setSleepTimer(option)
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func toggleLyrics() {
        HapticManager.shared.selection()
        lyricsTransitionTask?.cancel()
        let toLyrics = !showingLyrics

        if reduceMotion {
            displayTab = toLyrics ? .lyrics : .artwork
            lyricsVisible = toLyrics
            auxBadgesVisible = !toLyrics
            return
        }

        if toLyrics {
            // 1. 附属标签（无损音质 / 漫游标签）先快速淡出（0.13s），严禁压住歌词
            withAnimation(.easeOut(duration: 0.13)) {
                auxBadgesVisible = false
            }
            // 2. 唯一封面实例与唯一核心标题栏使用高阻尼无过冲弹簧平滑位移与缩放
            withAnimation(Self.lyricsMorphSpring) {
                displayTab = .lyrics
            }
            // 先定位到当前句，再淡入歌词。
            lyricsTransitionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, showingLyrics else { return }
                withAnimation(.easeOut(duration: 0.22)) {
                    lyricsVisible = true
                }
            }
        } else {
            // 1. 切回封面页时，先让歌词层快速淡出（0.14s），彻底杜绝透字串层
            withAnimation(.easeOut(duration: 0.14)) {
                lyricsVisible = false
            }
            // 2. 唯一封面与唯一标题栏高阻尼无过冲平滑落位
            withAnimation(Self.lyricsMorphSpring) {
                displayTab = .artwork
            }
            // 3. 封面落位尾声淡入附属标签
            lyricsTransitionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, !showingLyrics else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    auxBadgesVisible = true
                }
            }
        }
    }

    private func singleCover(side: CGFloat, corner: CGFloat, applyPlaybackScale: Bool) -> some View {
        let playbackScale: CGFloat = (applyPlaybackScale && !player.isPlaying && !reduceMotion) ? 0.86 : 1.0

        return ZStack {
            ArtworkView(
                url: art,
                cornerRadius: corner,
                decodePixelSize: 720,
                fixedSize: CGSize(width: side, height: side)
            )
            .id(player.currentTrack?.id)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .scale(scale: 0.92).combined(with: .opacity),
                removal: .scale(scale: 1.04).combined(with: .opacity)))
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: player.currentTrack?.id)
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(
            color: .black.opacity(player.isPlaying ? 0.44 : 0.22),
            radius: side * (player.isPlaying ? 0.08 : 0.028),
            y: side * (player.isPlaying ? 0.05 : 0.015)
        )
        .scaleEffect(playbackScale)
        .animation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.78), value: player.isPlaying)
    }

    private func portraitStage(compact: Bool) -> some View {
        GeometryReader { stageGeo in
            let width = max(1, stageGeo.size.width)
            let height = max(1, stageGeo.size.height)
            let smallCoverSide: CGFloat = 52
            let headerHeight: CGFloat = 54
            let topMargin: CGFloat = 4
            let auxReserved: CGFloat = 44
            let headerToAuxGap: CGFloat = compact ? 0 : 4
            let coverToHeaderGap: CGFloat = compact ? 14 : 24

            let artworkAuxY = max(topMargin, height - auxReserved)
            let artworkHeaderY = max(topMargin, artworkAuxY - headerHeight - headerToAuxGap)
            let availableCoverHeight = max(1, artworkHeaderY - coverToHeaderGap - topMargin)
            let bigCoverSide = min(width, availableCoverHeight)
            let bigCoverX = (width - bigCoverSide) / 2
            let bigCoverY = topMargin + (availableCoverHeight - bigCoverSide) / 2

            let coverSide = showingLyrics ? smallCoverSide : bigCoverSide
            let coverCorner: CGFloat = showingLyrics ? 9 : 14
            let coverX = showingLyrics ? 0 : bigCoverX
            let coverY = showingLyrics ? topMargin : bigCoverY

            let headerLeading: CGFloat = showingLyrics ? (smallCoverSide + 12) : 0
            let headerY: CGFloat = showingLyrics ? topMargin : artworkHeaderY
            let headerWidth: CGFloat = max(1, width - headerLeading)

            let lyricsTop: CGFloat = topMargin + smallCoverSide + 12
            let lyricsHeight: CGFloat = max(1, height - lyricsTop)

            ZStack(alignment: .topLeading) {
                if showingLyrics || !auxBadgesVisible {
                    SyncedLyrics(isVisible: showingLyrics, isAtTop: $lyricsAtTop)
                        .id(player.currentTrack?.id)
                        .frame(width: width, height: lyricsHeight)
                        .clipped()
                        .padding(.top, lyricsTop)
                        .opacity(lyricsVisible ? 1 : 0)
                        .allowsHitTesting(showingLyrics && lyricsVisible)
                        .accessibilityHidden(!showingLyrics)
                        .zIndex(1)
                        .transition(.opacity)
                }

                // 层级 2：单一附属标签层（仅封面页展示，切进歌词 0.13s 内快速淡出）
                auxiliaryBadges
                    .frame(width: width, alignment: .leading)
                    .padding(.top, artworkAuxY)
                    .opacity(auxBadgesVisible ? 1 : 0)
                    .allowsHitTesting(!showingLyrics && auxBadgesVisible)
                    .accessibilityHidden(showingLyrics)
                    .zIndex(2)

                // 层级 3：唯一核心标题 + 操作按钮实例，平滑位移杜绝双影重叠，zIndex 始终高于歌词
                coreHeaderRow(compactText: showingLyrics)
                    .frame(width: headerWidth, height: headerHeight, alignment: .leading)
                    .padding(.leading, headerLeading)
                    .padding(.top, headerY)
                    .zIndex(3)

                // 层级 4（顶层）：唯一封面实例，用 onTapGesture 替代 Button，保证在封面上起手下拉可 1:1 跟手不吞手势
                singleCover(side: coverSide, corner: coverCorner, applyPlaybackScale: !showingLyrics)
                    .contentShape(RoundedRectangle(cornerRadius: coverCorner, style: .continuous))
                    .onTapGesture { toggleLyrics() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(showingLyrics ? "显示封面" : "显示歌词")
                    .padding(.leading, coverX)
                    .padding(.top, coverY)
                    .zIndex(4)
            }
            .frame(width: width, height: height, alignment: .topLeading)
        }
    }

    private var wideStage: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = max(120, min(size.width, size.height - 12))
            ZStack {
                if showingLyrics || !auxBadgesVisible {
                    SyncedLyrics(isVisible: showingLyrics, isAtTop: $lyricsAtTop)
                        .id(player.currentTrack?.id)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(lyricsVisible ? 1 : 0)
                        .allowsHitTesting(showingLyrics && lyricsVisible)
                        .accessibilityHidden(!showingLyrics)
                        .zIndex(1)
                        .transition(.opacity)
                }

                singleCover(side: side, corner: 16, applyPlaybackScale: !showingLyrics)
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { toggleLyrics() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("显示歌词")
                    .opacity(showingLyrics ? 0 : 1)
                    .allowsHitTesting(!showingLyrics)
                    .accessibilityHidden(showingLyrics)
                    .zIndex(4)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func coreHeaderRow(compactText: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.currentTrack?.title ?? "未在播放")
                    .font(.system(size: compactText ? 18 : 23, weight: .semibold))
                Text(player.currentTrack?.artist ?? "Sonir")
                    .font(.system(size: compactText ? 16 : 19))
                    .foregroundStyle(.white.opacity(0.82))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.84)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let track = player.currentTrack {
                PureGlassContainer(spacing: 8) {
                    HStack(spacing: 6) {
                        Button { library.toggleFavorite(track) } label: {
                            Image(systemName: library.isFavorite(track) ? "star.fill" : "star")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(library.isFavorite(track) ? .yellow : .white)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 36, height: 36)
                                .pureGlassCircle(interactive: true)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel(library.isFavorite(track) ? "取消收藏" : "收藏")

                        Button { showOptions = true } label: {
                            Image(systemName: "ellipsis").font(.headline.bold())
                                .frame(width: 36, height: 36)
                                .pureGlassCircle(interactive: true)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("更多")
                        .anchorPreference(key: OptionsAnchor.self, value: .bounds) { $0 }
                    }
                }
            }
        }
    }

    private var auxiliaryBadges: some View {
        HStack(spacing: 8) {
            PlaybackQuality {
                HapticManager.shared.selection()
                showQualitySheet = true
            }
            Spacer(minLength: 0)
            if player.roaming {
                Button(action: player.dislike) {
                    Label("不喜欢", systemImage: "hand.thumbsdown")
                        .font(.system(size: 14, weight: .medium))
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .fixedSize()
            }
        }
        .foregroundStyle(.white.opacity(0.84))
        .frame(height: 44)
    }

    private func controls(compact: Bool) -> some View {
        VStack(spacing: compact ? 3 : 14) {
            progressBarSection
            HStack {
                transport("backward.fill", "上一首") { player.previousTrack() }
                Spacer()
                Button { player.togglePlayPause() } label: {
                    Group {
                        if player.isLoading { ProgressView().tint(.white).controlSize(.large) }
                        else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .contentTransition(.symbolEffect(.replace))
                                .animation(reduceMotion ? nil : .snappy, value: player.isPlaying)
                        }
                    }
                    .font(.system(size: compact ? 38 : 46, weight: .bold))
                    .frame(width: 64, height: compact ? 48 : 64)
                }.accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                Spacer()
                transport("forward.fill", "下一首") { player.nextTrack() }
            }.buttonStyle(TransportPress()).padding(.horizontal, compact ? 12 : 26)

            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                SystemVolume().frame(maxWidth: .infinity).frame(height: 30)
                Image(systemName: "speaker.wave.3.fill")
            }.font(.caption).foregroundStyle(.white.opacity(0.67))

            HStack {
                Button(action: toggleLyrics) {
                    Image(systemName: showingLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .frame(width: 48, height: 46)
                        .background(.white.opacity(showingLyrics ? 0.2 : 0), in: Circle())
                        .contentShape(Rectangle())
                }.accessibilityLabel(showingLyrics ? "返回封面" : "歌词")
                Spacer()
                RoutePicker().frame(width: 48, height: 46)
                Spacer()
                Button { showQueueSheet = true } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 48, height: 46)
                        .contentShape(Rectangle())
                }.accessibilityLabel("播放队列")
            }
            .padding(.horizontal, compact ? 12 : 26)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(.white.opacity(0.92))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func transport(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 29, weight: .bold)).frame(width: 50, height: 48)
        }.accessibilityLabel(title)
    }

    private var progressBarSection: some View {
        FullPlayerProgressBar(
            trackID: player.currentTrack?.id,
            fallbackDuration: player.currentTrack?.duration ?? 0,
            onBeginDrag: {
                isScrubbingProgress = true
                player.beginManualSeek()
            },
            onCancelDrag: {
                isScrubbingProgress = false
                player.cancelManualSeek()
            },
            onCommitSeek: {
                isScrubbingProgress = false
                player.seek(to: $0)
            }
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(3)
            Spacer()
        }
        .padding(10)
        .pureGlassCard(cornerRadius: 12, tint: .orange)
    }
}

// MARK: - 音质轨道详情与切换弹窗

// Keep touch samples local. Neither the tab hierarchy nor the cover and controls
// need a new layout for each change of the finger position.
private struct PlayerSurface: ViewModifier {
    let isExpanded: Bool
    let fullHeight: CGFloat
    let topDismissZoneMaxY: CGFloat
    let showingLyrics: Bool
    let lyricsAtTop: Bool
    let blocked: Bool
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var vertical: Bool?
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        let y = isExpanded ? offset : fullHeight
        content
            .clipShape(RoundedRectangle(cornerRadius: reduceMotion ? 0 : min(34, y * 0.28), style: .continuous))
            .offset(y: reduceMotion ? 0 : y)
            .opacity(reduceMotion && !isExpanded ? 0 : 1)
            .simultaneousGesture(drag)
            .onChange(of: touching) { _, active in
                // A system interruption can cancel a gesture without calling onEnded.
                if !active && vertical != nil { restore() }
            }
            .onChange(of: isExpanded) { _, expanded in
                if !expanded { offset = 0; vertical = nil }
            }
    }

    private func restore() {
        vertical = nil
        withAnimation(reduceMotion ? nil : PlayerTransitionSpec.reboundSpring) { offset = 0 }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                guard isExpanded, !blocked else { return }
                let dy = value.translation.height
                if vertical == nil {
                    let eligible = !showingLyrics || value.startLocation.y <= topDismissZoneMaxY || lyricsAtTop
                    vertical = eligible && dy > abs(value.translation.width)
                }
                guard vertical == true else { return }
                offset = max(0, dy)
            }
            .onEnded { value in
                guard vertical == true, isExpanded, !blocked else { restore(); return }
                vertical = nil
                let dy = value.translation.height
                let predicted = value.predictedEndTranslation.height
                let reversing = predicted < dy - 60
                if !reversing && (dy > min(140, fullHeight * 0.2) || (dy > 20 && predicted > 280)) {
                    HapticManager.shared.impact(.light)
                    onDismiss()
                } else {
                    restore()
                }
            }
    }
}

private struct OptionsAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

// Keep playback clock updates out of the options panel.
private struct PlayerOptionsMenu: View, Equatable {
    struct StateSnapshot: Equatable {
        let trackID: String
        let quality: String
        let cached: Bool
        let percent: Int?
        let timer: String
        let mode: String
        let modeIcon: String
    }

    @AppStorage("player.menuSurface.v2") private var surface: PlayerMenuSurface = .glass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let state: StateSnapshot
    let quality, download, cancel, playlist, timer, mode, dismiss: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state
    }

    var body: some View {
        styledPanel
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { dismiss() }
    }

    @ViewBuilder
    private var styledPanel: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let content = ViewThatFits(in: .vertical) {
            rows.fixedSize(horizontal: false, vertical: true)
            ScrollView { rows }
        }
        .frame(maxWidth: 248)

        if reduceTransparency || surface == .solid {
            content
                .background(Color(white: 0.12), in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .clipShape(shape)
        } else if surface == .glass {
            liquidGlassPanel(content, shape: shape)
        } else {
            content
                .background {
                    shape.fill(.regularMaterial)
                        .overlay(shape.fill(Color.black.opacity(0.35)))
                }
                .overlay {
                    shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .clipShape(shape)
        }
    }

    @ViewBuilder
    private func liquidGlassPanel<Content: View>(
        _ content: Content,
        shape: RoundedRectangle
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer {
                content
                    .glassEffect(
                        .regular.interactive(),
                        in: shape
                    )
            }
            .shadow(color: .black.opacity(0.24), radius: 24, y: 12)
        } else {
            fallbackLiquidGlassPanel(content, shape: shape)
        }
        #else
        fallbackLiquidGlassPanel(content, shape: shape)
        #endif
    }

    private func fallbackLiquidGlassPanel<Content: View>(
        _ content: Content,
        shape: RoundedRectangle
    ) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.16),
                                Color.black.opacity(0.18),
                                Color.black.opacity(0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.45),
                            Color.white.opacity(0.12),
                            Color.white.opacity(0.26)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            HStack {
                Text("更多")
                    .font(.headline.weight(.semibold))
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.14), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭菜单")
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            Divider()
                .overlay(Color.white.opacity(0.16))
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            row(state.mode, state.modeIcon, mode)
            row(state.timer, "moon.zzz", timer)
            row("添加到歌单", "text.badge.plus", playlist)
            if state.cached {
                row("已缓存", "checkmark.circle", {}).disabled(true).opacity(0.65)
            } else if let percent = state.percent {
                row("取消缓存 · \(percent)%", "arrow.down.circle", cancel)
            } else {
                row("离线缓存", "arrow.down.circle", download)
            }
            row(state.quality, "waveform", quality)
        }
        .padding(.vertical, 8)
        .buttonStyle(MenuRowPressStyle())
        .foregroundStyle(.white)
    }

    private func row(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.callout.weight(.medium))
            .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.horizontal, 6)
    }
}

private struct MenuRowPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.16 : 0))
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct AlbumGlow: View {
    let url: URL
    let active: Bool

    @AppStorage("player.motionStrength") private var strength: PlayerMotionStrength = .standard
    @State private var elapsed: TimeInterval = 0
    @State private var started: TimeInterval?

    // Keep the last phase on pause or while the menu is open.
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !active)) { _ in
            let time = elapsed + (started.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
            let amount = strength.amount
            let phase = time * (0.32 + 0.5 * amount)
            let drift = sin(phase) * amount
            let lift = sin(phase * 0.73) * amount
            // Blur a small square first. Only its transform changes with time.
            GeometryReader { proxy in
                let side = max(proxy.size.width, proxy.size.height)
                ArtworkView(url: url, cornerRadius: 0, decodePixelSize: 720)
                    .frame(width: 96, height: 96)
                    .blur(radius: 9, opaque: true)
                    .saturation(1.65)
                    .drawingGroup(opaque: true)
                    .scaleEffect(side * 1.45 / 96)
                    .rotationEffect(.degrees(drift * 10))
                    .position(x: proxy.size.width / 2 + CGFloat(drift) * side * 0.07,
                              y: proxy.size.height / 2 + CGFloat(lift) * side * 0.08)
            }
        }
        .onChange(of: active, initial: true) { _, playing in
            let now = ProcessInfo.processInfo.systemUptime
            if playing {
                started = now
            } else if let start = started {
                elapsed += now - start
                started = nil
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TransportPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.16 : 0)))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.32), value: configuration.isPressed)
    }
}

private struct PlaybackQuality: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var source: AudioSourceManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let open: () -> Void

    private var label: String {
        if player.isLoading { return "解析中…" }
        return player.currentQualityLabel.replacingOccurrences(of: " · 离线", with: "")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: player.isPlayingFromCache ? "arrow.down.circle.fill" : "waveform")
                Text(label)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: label)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("当前音质 \(label)，首选 \(source.preferredQuality.title)")
        .accessibilityHint("查看音源或切换音质")
    }
}

private struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsRouteButton = false
        view.tintColor = .white.withAlphaComponent(0.78)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MPVolumeView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 180, height: 30)
    }
}

struct RoutePicker: UIViewRepresentable {
    var followsTheme = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = followsTheme ? .label : .white.withAlphaComponent(0.9)
        picker.accessibilityLabel = "隔空播放，选择 HomePod 或其他扬声器"
        picker.activeTintColor = followsTheme ? .systemPink : .systemTeal
        picker.prioritizesVideoDevices = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                AudioPlayerManager.shared.refreshNowPlayingInfo()
            }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            Task { @MainActor in
                AudioPlayerManager.shared.refreshNowPlayingInfo()
            }
        }
    }
}

/// Apple Music 风格液态轨道进度条（专为 iOS 26 打造，绕开 SwiftUI Slider 在动态 Binding 下丢失 onEditingChanged(false) 的问题）。
/// 使用 DragGesture(minimumDistance: 0) + @GestureState 双保险：
/// 无论点击跳转、左右拖动、手指滑出边界松手或系统手势打断，均 100% 必然提交 seek 或释放拖拽锁。
private struct PlaybackScrubber: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let trackID: String?
    let onBeginDrag: () -> Void
    let onCancelDrag: () -> Void
    let onCommitSeek: (TimeInterval) -> Void

    @State private var isDragging = false
    @State private var dragTime: TimeInterval = 0
    @State private var hasCommittedCurrentGesture = false
    @GestureState private var gestureActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var safeDuration: TimeInterval { max(duration, 1) }

    private var displayedTime: TimeInterval {
        let raw = isDragging ? dragTime : currentTime
        return min(max(0, raw), safeDuration)
    }

    private var progressRatio: CGFloat {
        CGFloat(min(1, max(0, displayedTime / safeDuration)))
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let trackHeight: CGFloat = isDragging ? 12 : 7

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(isDragging ? 0.30 : 0.22))
                        .frame(height: trackHeight)

                    Capsule()
                        .fill(.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: min(width, max(trackHeight, width * progressRatio)), height: trackHeight)
                        .shadow(color: .white.opacity(isDragging ? 0.35 : 0), radius: 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.18), value: isDragging)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($gestureActive) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            let ratio = min(1, max(0, Double(value.location.x / width)))
                            let target = ratio * safeDuration
                            if !isDragging {
                                isDragging = true
                                hasCommittedCurrentGesture = false
                                HapticManager.shared.impact(.light)
                                onBeginDrag()
                            }
                            dragTime = target
                        }
                        .onEnded { value in
                            let ratio = min(1, max(0, Double(value.location.x / width)))
                            let target = ratio * safeDuration
                            dragTime = target
                            hasCommittedCurrentGesture = true
                            isDragging = false
                            onCommitSeek(target)
                        }
                )
            }
            .frame(height: 36)

            HStack {
                Text(Track.formatTime(displayedTime))
                Spacer()
                Text("−" + Track.formatTime(max(0, safeDuration - displayedTime)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(isDragging ? 0.95 : 0.75))
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Track.formatTime(displayedTime)) / \(Track.formatTime(safeDuration))")
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 15
            switch direction {
            case .increment:
                onCommitSeek(min(safeDuration, currentTime + step))
            case .decrement:
                onCommitSeek(max(0, currentTime - step))
            @unknown default:
                break
            }
        }
        .onChange(of: gestureActive) { wasActive, nowActive in
            // 极端情况下手势被系统中断（未触发 onEnded），@GestureState 自动归 false 时兜底提交或解锁
            if wasActive && !nowActive && isDragging && !hasCommittedCurrentGesture {
                let target = dragTime
                isDragging = false
                hasCommittedCurrentGesture = true
                onCommitSeek(target)
            }
        }
        .onChange(of: trackID) { _, _ in
            if isDragging {
                isDragging = false
                hasCommittedCurrentGesture = true
                onCancelDrag()
            }
        }
    }
}

private struct SingingLine: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: LyricLine
    let active: Bool
    let isPaused: Bool
    let size: CGFloat
    let end: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isPaused || !active || !player.isPlaying)) { _ in
            VocalText(line: line, size: size, cues: player.vocalCues[line.id] ?? [],
                      end: end, position: active ? player.lyricClock : nil, stepped: reduceMotion)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }
}

private struct VocalText: UIViewRepresentable {
    let line: LyricLine
    let size: CGFloat
    let cues: [VocalCue]
    let end: TimeInterval
    let position: TimeInterval?
    let stepped: Bool

    func makeUIView(context: Context) -> VocalCanvas { VocalCanvas() }

    func updateUIView(_ view: VocalCanvas, context: Context) {
        view.configure(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: VocalCanvas, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        uiView.configure(self)
        return CGSize(width: width, height: uiView.measure(width))
    }
}

// TextKit lays out both layers once, so soft wraps, ligatures and UTF-16
// ranges stay identical as the highlight moves from one row to the next.
private final class VocalCanvas: UIView {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private var identity: UUID?
    private var fontSize: CGFloat = 0
    private var endTime: TimeInterval = 0
    private var position: TimeInterval?
    private var stepped = false
    private var spans: [(NSRange, VocalCue)] = []
    private var regions: [(CGRect, VocalCue)] = []
    private var measuredWidth: CGFloat = -1

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ model: VocalText) {
        if identity != model.line.id || fontSize != model.size || endTime != model.end {
            identity = model.line.id
            fontSize = model.size
            endTime = model.end
            measuredWidth = -1
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            storage.setAttributedString(NSAttributedString(string: model.line.text, attributes: [
                .font: UIFont.systemFont(ofSize: model.size, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph
            ]))
            var cues = model.cues
            if cues.isEmpty {
                let characters = Array(model.line.text)
                let count = Double(max(1, characters.count))
                let limit = min(9.0, max(2.4, count * 0.42))
                let duration = min(limit, max(0.1, model.end - model.line.time)) / count
                cues = characters.enumerated().map { index, character in
                    VocalCue(start: model.line.time + Double(index) * duration,
                             duration: duration, text: String(character))
                }
            }
            var offset = 0
            spans = cues.map { cue in
                let length = cue.text.utf16.count
                defer { offset += length }
                return (NSRange(location: offset, length: length), cue)
            }
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
        if position != model.position || stepped != model.stepped {
            position = model.position
            stepped = model.stepped
            setNeedsDisplay()
        }
    }

    @discardableResult
    func measure(_ width: CGFloat) -> CGFloat {
        if measuredWidth != width {
            measuredWidth = width
            container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            regions.removeAll(keepingCapacity: true)
            for (range, cue) in spans where NSMaxRange(range) <= storage.length {
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var index = glyphs.location
                while index < NSMaxRange(glyphs) {
                    var row = NSRange()
                    _ = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: &row)
                    let part = NSIntersectionRange(row, glyphs)
                    guard part.length > 0 else { break }
                    let rect = layout.boundingRect(forGlyphRange: part, in: container)
                    let unit = cue.duration / Double(glyphs.length)
                    let start = cue.start + Double(index - glyphs.location) * unit
                    regions.append((rect, VocalCue(start: start, duration: unit * Double(part.length), text: "")))
                    index = NSMaxRange(part)
                }
            }
        }
        return ceil(layout.usedRect(for: container).height) + 2
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, let context = UIGraphicsGetCurrentContext() else { return }
        measure(bounds.width)
        let all = layout.glyphRange(for: container)
        guard let position else {
            layout.drawGlyphs(forGlyphRange: all, at: .zero)
            return
        }
        context.saveGState()
        context.setAlpha(0.44)
        layout.drawGlyphs(forGlyphRange: all, at: .zero)
        context.restoreGState()
        context.saveGState()
        context.beginPath()
        for (box, cue) in regions where position >= cue.start {
            let fraction = stepped ? 1.0 : min(1.0, (position - cue.start) / cue.duration)
            context.addRect(CGRect(x: box.minX, y: box.minY, width: box.width * CGFloat(fraction), height: box.height))
        }
        context.clip()
        layout.drawGlyphs(forGlyphRange: all, at: .zero)
        context.restoreGState()
    }
}

private struct FullPlayerProgressBar: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let trackID: String?
    let fallbackDuration: TimeInterval
    let onBeginDrag: () -> Void
    let onCancelDrag: () -> Void
    let onCommitSeek: (TimeInterval) -> Void

    var body: some View {
        let maxDuration = max(clock.duration, fallbackDuration, 1)
        PlaybackScrubber(
            currentTime: clock.currentTime,
            duration: maxDuration,
            trackID: trackID,
            onBeginDrag: onBeginDrag,
            onCancelDrag: onCancelDrag,
            onCommitSeek: onCommitSeek
        )
    }
}

private struct LyricsTopOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct SyncedLyrics: View {
    let isVisible: Bool
    @Binding var isAtTop: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var clock = PlaybackClock.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedIndex: Int?
    private var activeIndex: Int { displayedIndex ?? clock.currentLyricIndex }
    @State private var browsing = false
    @State private var resumeTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            if player.isFetchingLyrics {
                ProgressView("正在匹配歌词…").tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { isAtTop = true }
            } else if !player.lyrics.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            // 顶部位置探测器：minY >= -8 表示歌词列表位于顶部
                            Color.clear
                                .frame(height: 1)
                                .background(
                                    GeometryReader { topGeo in
                                        Color.clear.preference(
                                            key: LyricsTopOffsetKey.self,
                                            value: topGeo.frame(in: .named("LyricsScrollSpace")).minY
                                        )
                                    }
                                )

                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(player.lyrics.indices, id: \.self) { i in
                                    lyric(player.lyrics[i], index: i, width: geo.size.width)
                                }
                            }
                            .padding(.top, height * 0.32)
                            .padding(.bottom, height * 0.68)
                        }
                    }
                    .coordinateSpace(name: "LyricsScrollSpace")
                    .onPreferenceChange(LyricsTopOffsetKey.self) { minY in
                        let atTop = minY >= -8
                        if isAtTop != atTop {
                            isAtTop = atTop
                        }
                    }
                    .mask(LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.85), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                    .simultaneousGesture(DragGesture(minimumDistance: 9)
                        .onChanged { _ in
                            guard isVisible else { return }
                            resumeTask?.cancel()
                            browsing = true
                        }
                        .onEnded { _ in
                            guard isVisible else { return }
                            resumeTask = Task { @MainActor in
                                try? await Task.sleep(for: .seconds(4))
                                if !Task.isCancelled { browsing = false }
                            }
                        })
                    .onDisappear { resumeTask?.cancel() }
                    .onAppear { snapToCurrent(proxy) }
                    .onChange(of: player.lyrics.count) { _, _ in
                        snapToCurrent(proxy)
                    }
                    .onChange(of: clock.currentLyricIndex) { _, _ in
                        if !isVisible {
                            snapToCurrent(proxy)
                        }
                    }
                    .onChange(of: isVisible) { _, visible in
                        if visible {
                            resumeTask?.cancel()
                            browsing = false
                            snapToCurrent(proxy)
                        } else {
                            resumeTask?.cancel()
                            browsing = false
                        }
                    }
                    .task(id: "\(player.isPlaying)-\(isVisible)") {
                        guard player.isPlaying, isVisible else {
                            if !player.isPlaying { displayedIndex = nil }
                            return
                        }
                        // Read the audio clock locally while lyrics are visible. Only publish a change at a line boundary.
                        while !Task.isCancelled {
                            let index = lineIndex(at: player.lyricClock + 0.10)
                            if displayedIndex != index { displayedIndex = index }
                            do { try await Task.sleep(for: .milliseconds(40)) }
                            catch { return }
                        }
                    }
                    .onChange(of: activeIndex) { _, _ in
                        if isVisible {
                            follow(proxy)
                        } else {
                            snapToCurrent(proxy)
                        }
                    }
                    .onChange(of: browsing) { _, _ in
                        if isVisible {
                            follow(proxy)
                        }
                    }
                }
            } else if let plain = player.plainLyrics, !plain.isEmpty {
                ScrollView { Text(plain).font(.title2.bold()).lineSpacing(10).frame(maxWidth: .infinity, alignment: .leading) }
                    .onAppear { isAtTop = true }
            } else {
                ContentUnavailableView("暂无歌词", systemImage: "quote.bubble")
                    .onAppear { isAtTop = true }
            }
        }
    }

    private func lineIndex(at time: TimeInterval) -> Int {
        let lines = player.lyrics
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    private func snapToCurrent(_ proxy: ScrollViewProxy) {
        guard !player.lyrics.isEmpty else { return }
        let target = player.isPlaying ? lineIndex(at: player.lyricClock + 0.10) : clock.currentLyricIndex
        let clamped = min(max(0, target), player.lyrics.count - 1)
        displayedIndex = clamped
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(clamped, anchor: UnitPoint(x: 0.5, y: 0.34))
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        let index = activeIndex
        guard !browsing, player.lyrics.indices.contains(index) else { return }
        let next = index + 1
        let gap = next < player.lyrics.count ? player.lyrics[next].time - player.lyrics[index].time : 1
        let duration = min(0.36, max(0.12, gap * 0.65))
        withAnimation(reduceMotion ? nil : .smooth(duration: duration)) {
            proxy.scrollTo(index, anchor: UnitPoint(x: 0.5, y: 0.34))
        }
    }

    private func lyric(_ line: LyricLine, index: Int, width: CGFloat) -> some View {
        let distance = abs(index - activeIndex)
        return Button {
            resumeTask?.cancel()
            HapticManager.shared.selection()
            player.seek(to: line.time)
            browsing = false
        } label: {
            SingingLine(line: line, active: distance == 0,
                        isPaused: !isVisible,
                        size: min(34, max(23, width * 0.09)),
                        end: index + 1 < player.lyrics.count ? player.lyrics[index + 1].time :
                            (clock.duration > line.time ? clock.duration : line.time + 5))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 13)
                .opacity(distance == 0 ? 1 : browsing ? 0.74 : 0.42)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: distance == 0)
                .contentShape(Rectangle())
        }
    }
}

private struct QualitySelectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var sourceManager: AudioSourceManager

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 首选音质偏好切换（无损 FLAC / 320K 极高 / 标准）
                        VStack(alignment: .leading, spacing: 10) {
                            Text("首选音质偏好")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            Picker("首选音质", selection: $sourceManager.preferredQuality) {
                                ForEach(PreferredAudioQuality.allCases) { quality in
                                    Text(quality.title).tag(quality)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: sourceManager.preferredQuality) { _, _ in
                                HapticManager.shared.selection()
                                player.reloadCurrentTrackForPreferredQuality()
                            }
                        }
                        .padding(14)
                        .pureGlassCard(cornerRadius: 16)

                        HStack(spacing: 10) {
                            Image(systemName: "hifispeaker.2.fill")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("当前播放：\(player.currentQualityLabel)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                let srcDesc = player.currentSourceName.isEmpty ? "多平台聚合直连" : "当前线路：\(player.currentSourceName)"
                                Text("\(srcDesc) · 免代理直连，自动故障转移")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .pureGlassCard(cornerRadius: 16)

                        if player.isPlayingFromCache {
                            Text("当前正在播放本地离线缓存文件（Documents/AudioCache），无网络亦可随时畅听。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        } else if player.availableCandidates.isEmpty {
                            Text("当前暂无可切换的其他音质轨道。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        } else {
                            Text("当前曲目实测可用音质轨（点击即时切换）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            ForEach(player.availableCandidates) { candidate in
                                let isSelected = player.activeCandidateID == candidate.id
                                Button {
                                    player.switchQuality(to: candidate)
                                    dismiss()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("\(candidate.qualityLabel)  ·  \(candidate.sourceName)")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            let detail = "\(candidate.fileExtension.uppercased()) · \(candidate.bitrate) kbps · \(candidate.contentType)"
                                            Text(detail)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    .padding(14)
                                    .pureGlassCard(cornerRadius: 14, interactive: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("音质与音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 播放队列弹窗

private struct PlaybackQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager

    private var currentQueueIndex: Int? {
        guard let currentID = player.currentTrack?.id else { return nil }
        return player.queue.firstIndex(where: { $0.id == currentID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // 原生拖拽指示条
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 6)

            // 顶部导航栏：左无描边圆按钮 + 居中标题 + 右胶囊「完成」按钮
            ZStack {
                Text("播放队列 (\(player.queue.count))")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack {
                    Button {
                        HapticManager.shared.selection()
                        player.cyclePlaybackMode()
                    } label: {
                        Image(systemName: player.roaming ? "dot.radiowaves.left.and.right" : player.playbackMode.iconName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(player.roaming ? AppTheme.appleMusicRed : .white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.roaming ? "退出漫游" : player.playbackMode.title)

                    Spacer()

                    Button {
                        HapticManager.shared.impact(.light)
                        dismiss()
                    } label: {
                        Text("完成")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            if player.queue.isEmpty {
                Spacer()
                ContentUnavailableView("播放队列为空", systemImage: "music.note.list")
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
            } else {
                queueList
            }
        }
    }

    @ViewBuilder
    private var queueList: some View {
        let queue = player.queue
        let currentIdx = currentQueueIndex

        List {
            if let currentIdx, queue.indices.contains(currentIdx) {
                let currentTrack = queue[currentIdx]
                let upcoming: [Track] = (currentIdx + 1 < queue.count) ? Array(queue[(currentIdx + 1)...]) : []
                let previous: [Track] = (currentIdx > 0) ? Array(queue[0..<currentIdx]) : []

                // 正在播放
                nowPlayingRow(track: currentTrack, index: currentIdx)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                // 接下来播放
                if !upcoming.isEmpty {
                    sectionHeader("接下来播放", topPadding: 12)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, track in
                        let actualIndex = currentIdx + 1 + offset
                        queueRow(
                            track: track,
                            index: actualIndex,
                            showDivider: offset != upcoming.count - 1
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                HapticManager.shared.impact(.light)
                                player.removeFromQueue(at: IndexSet(integer: actualIndex))
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        let base = currentIdx + 1
                        let mappedSource = IndexSet(source.map { $0 + base })
                        player.moveQueue(from: mappedSource, to: destination + base)
                    }
                }

                // 队列前面（从中间切歌时仍可访问前面的曲目）
                if !previous.isEmpty {
                    sectionHeader("队列前面", topPadding: 16)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(Array(previous.enumerated()), id: \.element.id) { offset, track in
                        queueRow(
                            track: track,
                            index: offset,
                            showDivider: offset != previous.count - 1
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                HapticManager.shared.impact(.light)
                                player.removeFromQueue(at: IndexSet(integer: offset))
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        player.moveQueue(from: source, to: destination)
                    }
                }
            } else {
                ForEach(Array(queue.enumerated()), id: \.element.id) { index, track in
                    queueRow(
                        track: track,
                        index: index,
                        showDivider: index != queue.count - 1
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            HapticManager.shared.impact(.light)
                            player.removeFromQueue(at: IndexSet(integer: index))
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                }
                .onMove { source, destination in
                    player.moveQueue(from: source, to: destination)
                }
            }

            Color.clear
                .frame(height: 24)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
    }

    private func sectionHeader(_ title: String, topPadding: CGFloat) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.45))
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, topPadding)
        .padding(.bottom, 6)
    }

    private func nowPlayingRow(track: Track, index: Int) -> some View {
        Button {
            HapticManager.shared.impact(.light)
            player.playQueue(player.queue, startAt: index, keepingRadio: true)
        } label: {
            HStack(spacing: 12) {
                ArtworkView(url: track.coverURL, cornerRadius: 7, decodePixelSize: 160)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(AppTheme.appleMusicRed)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppTheme.appleMusicRed)
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    .frame(width: 24, height: 24)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func queueRow(track: Track, index: Int, showDivider: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                HapticManager.shared.impact(.light)
                player.playQueue(player.queue, startAt: index, keepingRadio: true)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: track.coverURL, cornerRadius: 7, decodePixelSize: 160)
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.28))
                        .frame(width: 24, height: 24)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, 74)
                    .padding(.trailing, 18)
            }
        }
    }
}
