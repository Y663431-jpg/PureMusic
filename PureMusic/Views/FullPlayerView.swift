import SwiftUI

struct FullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager

    @State private var displayTab: PlayerDisplayTab = .artwork
    @State private var isDraggingSlider = false
    @State private var dragSliderTime: TimeInterval = 0
    @State private var showQueueSheet = false
    @State private var showAddToPlaylist = false
    @State private var showQualitySheet = false
    @State private var showSleepTimerDialog = false

    private enum PlayerDisplayTab: String, CaseIterable, Identifiable {
        case artwork = "封面"
        case lyrics = "歌词"
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { geo in
            let horizontalPadding: CGFloat = 24
            let coverSide = max(
                180,
                min(geo.size.width - horizontalPadding * 2, geo.size.height * (player.roaming ? 0.33 : 0.39))
            )

            ZStack {
                // 纯黑底色 #000000 + 极低透明度封面模糊微光（完全锁定在背景层，不影响前景布局）
                Color.black.ignoresSafeArea()

                if let track = player.currentTrack {
                    ArtworkView(url: track.coverURL, cornerRadius: 0)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 76)
                        .opacity(0.16)
                        .clipped()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                LinearGradient(
                    colors: [Color.black.opacity(0.52), Color.black.opacity(0.88), Color.black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)

                // 主前景内容容器
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, 8)
                        .padding(.bottom, 12)

                    if player.roaming {
                        HStack {
                            Label(player.radioReason, systemImage: "waveform")
                                .font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                            Spacer()
                            Button(action: player.dislike) {
                                Label("不喜欢", systemImage: "hand.thumbsdown")
                                    .font(.subheadline).padding(.horizontal, 12).frame(height: 40)
                                    .pureGlassCapsule()
                            }
                            .foregroundStyle(.white)
                        }
                        .padding(.horizontal, horizontalPadding)
                    }

                    if let error = player.errorMessage {
                        errorBanner(error)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.bottom, 8)
                    }

                    // 中央展示区：1:1 官方专辑封面 / 同步与静态歌词
                    Group {
                        if displayTab == .artwork {
                            artworkStage(coverSide: coverSide, horizontalPadding: horizontalPadding)
                        } else {
                            lyricsStage(horizontalPadding: horizontalPadding)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // 下半区控制模块（进度条 + 5键主控 + 4键工整底部工具栏）
                    VStack(spacing: 18) {
                        progressBarSection
                        mainControlsSection
                        bottomFourButtonBar
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, max(16, geo.safeAreaInsets.bottom > 0 ? 12 : 20))
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .sheet(isPresented: $showQueueSheet) {
            PlaybackQueueSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $showQualitySheet) {
            QualitySelectorSheet()
                .presentationDetents([.medium])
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

    // MARK: - 1. 顶部栏（左下拉收起 / 中「封面 | 歌词」液态玻璃胶囊 / 右定时与更多）

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                HapticManager.shared.impact(.light)
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .pureGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                ForEach(PlayerDisplayTab.allCases) { tab in
                    let isSelected = displayTab == tab
                    Button {
                        HapticManager.shared.selection()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            displayTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.60))
                            .frame(width: 68, height: 32)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.white.opacity(0.20))
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .pureGlassCapsule(interactive: false)

            Spacer(minLength: 8)

            Menu {
                Button {
                    showSleepTimerDialog = true
                } label: {
                    Label("定时关闭", systemImage: "moon.zzz")
                }

                Button {
                    showQualitySheet = true
                } label: {
                    Label("音质信息（\(player.currentQualityLabel)）", systemImage: "hifispeaker")
                }

                Button {
                    showAddToPlaylist = true
                } label: {
                    Label("添加到歌单", systemImage: "text.badge.plus")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .pureGlassCircle(interactive: true)
            }
            .tint(.white)
            .disabled(player.currentTrack == nil)
        }
        .frame(height: 44)
    }

    // MARK: - 2 & 3. 1:1 官方圆角大封面 + 歌曲信息栏与红心

    private func artworkStage(coverSide: CGFloat, horizontalPadding: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 6)

            ArtworkView(url: player.currentTrack?.coverURL, cornerRadius: 20)
                .frame(width: coverSide, height: coverSide)
                .scaleEffect(player.isPlaying ? 1.0 : 0.94)
                .shadow(color: .black.opacity(0.58), radius: 24, y: 12)
                .animation(.spring(response: 0.42, dampingFraction: 0.8), value: player.isPlaying)
                .onTapGesture {
                    HapticManager.shared.selection()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        displayTab = .lyrics
                    }
                }

            Spacer(minLength: 14)

            if let track = player.currentTrack {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(track.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 8) {
                            let artistSubtitle = [track.artist, track.album]
                                .compactMap { $0 }
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")

                            Text(artistSubtitle)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)

                            Button {
                                HapticManager.shared.selection()
                                showQualitySheet = true
                            } label: {
                                qualityBadge(label: player.currentQualityLabel)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer(minLength: 6)

                    Button {
                        library.toggleFavorite(track)
                    } label: {
                        Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(library.isFavorite(track) ? .pink : .white)
                            .frame(width: 44, height: 44)
                            .pureGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, horizontalPadding)
            }
        }
    }

    private func qualityBadge(label: String) -> some View {
        let accent: Color = {
            if label.contains("FLAC") || label.contains("无损") {
                return Color(red: 1.0, green: 0.82, blue: 0.36)
            } else if label.contains("320K") || label.contains("离线") {
                return Color(red: 0.42, green: 0.90, blue: 0.62)
            } else if label.contains("192K") || label.contains("128K") {
                return Color(red: 0.45, green: 0.78, blue: 1.0)
            }
            return Color.white.opacity(0.85)
        }()

        return HStack(spacing: 4) {
            if player.isPlayingFromCache {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 9))
            }
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(accent.opacity(0.14))
        )
        .overlay(
            Capsule()
                .strokeBorder(accent.opacity(0.35), lineWidth: 0.6)
        )
    }

    // MARK: - Synced & Static Lyrics Stage

    private func lyricsStage(horizontalPadding: CGFloat) -> some View {
        VStack(spacing: 10) {
            if let track = player.currentTrack {
                VStack(spacing: 4) {
                    Text(track.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        qualityBadge(label: player.currentQualityLabel)
                    }
                }
                .padding(.horizontal, horizontalPadding)
            }

            if player.isFetchingLyrics {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在匹配同步歌词...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !player.lyrics.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 18) {
                            Color.clear.frame(height: 52)

                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { index, line in
                                let isCurrent = index == player.currentLyricIndex
                                Text(line.text)
                                    .font(isCurrent ? .title3.weight(.bold) : .body.weight(.medium))
                                    .foregroundStyle(isCurrent ? .white : .white.opacity(0.38))
                                    .multilineTextAlignment(.center)
                                    .scaleEffect(isCurrent ? 1.03 : 1.0)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, horizontalPadding)
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        HapticManager.shared.selection()
                                        player.seek(to: line.time)
                                    }
                                    .animation(.easeInOut(duration: 0.2), value: isCurrent)
                            }

                            if let src = player.lyricsSourceLabel {
                                Text("歌词来源：\(src)")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.35))
                                    .padding(.top, 12)
                            }

                            Color.clear.frame(height: 68)
                        }
                    }
                    .onChange(of: player.currentLyricIndex) { _, newIndex in
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(newIndex, anchor: .center)
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(player.currentLyricIndex, anchor: .center)
                    }
                }
            } else if let plain = player.plainLyrics, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        if let src = player.lyricsSourceLabel {
                            Text(src)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.45))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }

                        Text(plain)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.82))
                            .multilineTextAlignment(.center)
                            .lineSpacing(10)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, horizontalPadding)
                    }
                    .padding(.vertical, 20)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.4))
                    Text("暂未匹配到歌词")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 4. 进度条区域

    private var progressBarSection: some View {
        let maxDuration = max(player.duration, 1)
        let displayedTime = isDraggingSlider ? dragSliderTime : player.currentTime

        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { min(displayedTime, maxDuration) },
                    set: { newValue in
                        dragSliderTime = newValue
                    }
                ),
                in: 0...maxDuration,
                onEditingChanged: { editing in
                    isDraggingSlider = editing
                    if editing {
                        player.beginManualSeek()
                    } else {
                        player.seek(to: dragSliderTime)
                    }
                }
            )
            .tint(.white)

            HStack {
                Text(Track.formatTime(displayedTime))
                Spacer()
                Text(Track.formatTime(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 2)
        }
    }

    // MARK: - 5. 5键对称横排主控制栏

    private var mainControlsSection: some View {
        PureGlassContainer(spacing: 14) {
            HStack(spacing: 0) {
                Button {
                    player.cyclePlaybackMode()
                } label: {
                    Image(systemName: player.roaming ? "dot.radiowaves.left.and.right" : player.playbackMode.iconName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(player.playbackMode == .listLoop ? .white.opacity(0.88) : Color.accentColor)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    player.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isLoading {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: player.isPlaying ? 0 : 2)
                        }
                    }
                    .frame(width: 68, height: 68)
                    .pureGlassCircle(tint: .accentColor, interactive: true)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    player.nextTrack(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    HapticManager.shared.impact(.light)
                    showQueueSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 6. 底部 4 键工整液态玻璃工具栏（缓存 / 音质信息 / 歌单添加 / 定时关闭）

    private var bottomFourButtonBar: some View {
        PureGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                cacheActionButton
                qualityActionButton
                addToPlaylistButton
                sleepTimerButton
            }
        }
    }

    private var cacheActionButton: some View {
        let track = player.currentTrack
        let isCached = track.map { cacheManager.isCached($0) } ?? false
        let progress = track.flatMap { cacheManager.downloadProgress[$0.id] }

        let iconName: String = {
            if isCached { return "checkmark.circle.fill" }
            if progress != nil { return "arrow.down.circle.dotted" }
            return "arrow.down.circle"
        }()

        let titleText: String = {
            if isCached { return "已缓存" }
            if let p = progress { return "\(Int(p * 100))%" }
            return "缓存"
        }()

        return glassToolButton(
            icon: iconName,
            iconColor: isCached ? .green : .white,
            title: titleText
        ) {
            guard let track else { return }
            if isCached {
                HapticManager.shared.selection()
            } else if progress != nil {
                cacheManager.cancelDownload(trackID: track.id)
            } else {
                HapticManager.shared.impact(.light)
                cacheManager.download(track: track)
            }
        }
    }

    private var qualityActionButton: some View {
        glassToolButton(
            icon: "hifispeaker.fill",
            iconColor: .white,
            title: player.currentShortQualityLabel
        ) {
            HapticManager.shared.selection()
            showQualitySheet = true
        }
    }

    private var addToPlaylistButton: some View {
        glassToolButton(
            icon: "text.badge.plus",
            iconColor: .white,
            title: "加歌单"
        ) {
            guard player.currentTrack != nil else { return }
            HapticManager.shared.impact(.light)
            showAddToPlaylist = true
        }
    }

    private var sleepTimerButton: some View {
        let isActive = player.sleepTimerOption != .off
        let label: String = {
            if let remaining = player.sleepTimerRemaining {
                return Track.formatTime(remaining)
            }
            if player.sleepTimerOption == .endOfTrack {
                return "播完停"
            }
            return "定时关闭"
        }()

        return glassToolButton(
            icon: "moon.zzz.fill",
            iconColor: isActive ? .orange : .white,
            title: label
        ) {
            HapticManager.shared.selection()
            showSleepTimerDialog = true
        }
    }

    private func glassToolButton(
        icon: String,
        iconColor: Color,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .pureGlassCard(cornerRadius: 16, interactive: true)
        }
        .buttonStyle(.plain)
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

private struct QualitySelectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var sourceManager: AudioSourceManager

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 首选音质偏好切换（无损 FLAC / 320K 极高 / 标准）
                        VStack(alignment: .leading, spacing: 10) {
                            Text("首选音质偏好")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.70))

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
                                    .foregroundStyle(.white)
                                let srcDesc = player.currentSourceName.isEmpty ? "多平台聚合直连" : "当前线路：\(player.currentSourceName)"
                                Text("\(srcDesc) · 免代理直连，自动故障转移")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .pureGlassCard(cornerRadius: 16)

                        if player.isPlayingFromCache {
                            Text("当前正在播放本地离线缓存文件（Documents/AudioCache），无网络亦可随时畅听。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.68))
                                .padding(.horizontal, 4)
                        } else if player.availableCandidates.isEmpty {
                            Text("当前暂无可切换的其他音质轨道。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.horizontal, 4)
                        } else {
                            Text("当前曲目实测可用音质轨（点击即时切换）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.65))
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
                                                .foregroundStyle(.white)
                                            let detail = "\(candidate.fileExtension.uppercased()) · \(candidate.bitrate) kbps · \(candidate.contentType)"
                                            Text(detail)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.60))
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
                        .foregroundStyle(.white)
                }
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

// MARK: - 播放队列弹窗

private struct PlaybackQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if player.queue.isEmpty {
                    ContentUnavailableView("播放队列为空", systemImage: "music.note.list")
                } else {
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                            let isCurrent = player.currentTrack?.id == track.id
                            Button {
                                player.playQueue(player.queue, startAt: index, keepingRadio: true)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(url: track.coverURL, cornerRadius: 8)
                                        .frame(width: 42, height: 42)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                            .foregroundStyle(isCurrent ? Color.accentColor : .white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .listRowBackground(Color.white.opacity(0.05))
                        }
                        .onDelete { offsets in
                            player.removeFromQueue(at: offsets)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("播放队列 (\(player.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        player.cyclePlaybackMode()
                    } label: {
                        Label(player.roaming ? "退出漫游" : player.playbackMode.title, systemImage: player.roaming ? "dot.radiowaves.left.and.right" : player.playbackMode.iconName)
                            .font(.caption)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}
