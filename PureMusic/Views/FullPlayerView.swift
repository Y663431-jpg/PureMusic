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

    private enum PlayerDisplayTab: String, CaseIterable, Identifiable {
        case artwork = "封面"
        case lyrics = "歌词"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            // 纯黑主画布 + 极低透明度封面环境光晕
            Color.black.ignoresSafeArea()

            if let track = player.currentTrack {
                ArtworkView(url: track.coverURL, cornerRadius: 0)
                    .ignoresSafeArea()
                    .blur(radius: 72)
                    .opacity(0.24)
                    .allowsHitTesting(false)
            }

            LinearGradient(
                colors: [Color.black.opacity(0.55), Color.black.opacity(0.88), Color.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 18) {
                topBar

                if let error = player.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(10)
                    .pureGlassCard(cornerRadius: 12, tint: .orange)
                }

                // 中央内容区：封面 / 滚动同步歌词
                Group {
                    if displayTab == .artwork {
                        artworkStage
                    } else {
                        lyricsStage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 进度条与控制栏
                VStack(spacing: 18) {
                    progressBarSection
                    mainControlsSection
                    bottomActionBar
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 22)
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
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button {
                HapticManager.shared.impact(.light)
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .pureGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)

            Spacer()

            Picker("视图模式", selection: $displayTab) {
                ForEach(PlayerDisplayTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 150)

            Spacer()

            Button {
                showAddToPlaylist = true
            } label: {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .pureGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
            .disabled(player.currentTrack == nil)
        }
    }

    // MARK: - Artwork Stage

    private var artworkStage: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 4)

            ArtworkView(url: player.currentTrack?.coverURL, cornerRadius: 24)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 310)
                .scaleEffect(player.isPlaying ? 1.0 : 0.92)
                .shadow(color: .black.opacity(0.65), radius: 28, y: 14)
                .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                .onTapGesture {
                    HapticManager.shared.selection()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        displayTab = .lyrics
                    }
                }

            Spacer(minLength: 4)

            if let track = player.currentTrack {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(player.isPlayingFromCache ? "本地离线缓存" : "在线高音质流")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(player.isPlayingFromCache ? .green : .white.opacity(0.75))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(Color.white.opacity(0.1))
                                )

                            if let remaining = player.sleepTimerRemaining {
                                Text("定时 \(Track.formatTime(remaining))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                            } else if player.sleepTimerOption == .endOfTrack {
                                Text("播完暂停")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                            }
                        }

                        Text(track.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer()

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
            }
        }
    }

    // MARK: - Synced Lyrics Stage

    private var lyricsStage: some View {
        VStack(spacing: 12) {
            if let track = player.currentTrack {
                VStack(spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }

            if player.isFetchingLyrics {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在从 LRCLIB 匹配同步歌词...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !player.lyrics.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 18) {
                            Color.clear.frame(height: 60)

                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { index, line in
                                let isCurrent = index == player.currentLyricIndex
                                Text(line.text)
                                    .font(isCurrent ? .title3.weight(.bold) : .body.weight(.medium))
                                    .foregroundStyle(isCurrent ? .white : .white.opacity(0.38))
                                    .multilineTextAlignment(.center)
                                    .scaleEffect(isCurrent ? 1.03 : 1.0)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 8)
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        HapticManager.shared.selection()
                                        player.seek(to: line.time)
                                    }
                                    .animation(.easeInOut(duration: 0.2), value: isCurrent)
                            }

                            Color.clear.frame(height: 80)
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
                    Text(plain)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .lineSpacing(10)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.4))
                    Text("暂未匹配到歌词")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Progress & Controls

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
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var mainControlsSection: some View {
        PureGlassContainer(spacing: 16) {
            HStack {
                Button {
                    player.cyclePlaybackMode()
                } label: {
                    Image(systemName: player.playbackMode.iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(player.playbackMode == .listLoop ? .white.opacity(0.75) : Color.accentColor)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    player.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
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
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: player.isPlaying ? 0 : 2)
                        }
                    }
                    .frame(width: 72, height: 72)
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
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    HapticManager.shared.impact(.light)
                    showQueueSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var bottomActionBar: some View {
        PureGlassContainer(spacing: 12) {
            HStack(spacing: 12) {
                // 一键缓存按钮
                if let track = player.currentTrack {
                    Button {
                        if cacheManager.isCached(track) {
                            HapticManager.shared.selection()
                        } else if cacheManager.isDownloading(track) {
                            cacheManager.cancelDownload(trackID: track.id)
                        } else {
                            HapticManager.shared.impact(.light)
                            cacheManager.download(track: track)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if cacheManager.isCached(track) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text("已缓存")
                            } else if let progress = cacheManager.downloadProgress[track.id] {
                                ProgressView(value: progress)
                                    .progressViewStyle(.circular)
                                    .scaleEffect(0.7)
                                Text("\(Int(progress * 100))%")
                                    .monospacedDigit()
                            } else {
                                Image(systemName: "arrow.down.circle")
                                Text("一键缓存")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .pureGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                // 定时关闭菜单
                Menu {
                    ForEach(SleepTimerOption.allCases) { option in
                        Button {
                            player.setSleepTimer(option)
                        } label: {
                            if player.sleepTimerOption == option {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.zzz.fill")
                            .foregroundStyle(player.sleepTimerOption == .off ? .white : .orange)
                        if let remaining = player.sleepTimerRemaining {
                            Text(Track.formatTime(remaining))
                                .monospacedDigit()
                        } else if player.sleepTimerOption == .endOfTrack {
                            Text("播完暂停")
                        } else {
                            Text("定时关闭")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .pureGlassCapsule(interactive: true)
                }
            }
        }
    }
}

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
                                player.playQueue(player.queue, startAt: index)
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
                        Label(player.playbackMode.title, systemImage: player.playbackMode.iconName)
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
