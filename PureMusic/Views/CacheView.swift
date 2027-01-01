import SwiftUI

struct CacheView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var cacheManager: AudioCacheManager
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var showClearConfirm = false
    @State private var trackForPlaylist: Track?

    var body: some View {
        Group {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        summaryCard

                        if let error = cacheManager.lastErrorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(error)
                                    .font(.caption)
                                Spacer()
                                Button {
                                    cacheManager.lastErrorMessage = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                }
                            }
                            .padding(12)
                            .pureGlassCard(cornerRadius: 14, tint: .orange)
                        }

                        if !cacheManager.downloadProgress.isEmpty {
                            activeDownloadsSection
                        }

                        if cacheManager.cachedTracks.isEmpty {
                            ContentUnavailableView(
                                "暂无本地缓存",
                                systemImage: "arrow.down.circle",
                                description: Text("缓存后的音频保存在 Documents/AudioCache，播放时将自动优先读取本地文件，无需流量。")
                            )
                            .padding(.top, 44)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(cacheManager.cachedTracks) { track in
                                    TrackRowView(
                                        track: track,
                                        isActive: player.currentTrack?.id == track.id,
                                        subtitleSuffix: cacheManager.formattedFileSize(for: track),
                                        showDivider: track.id != cacheManager.cachedTracks.last?.id,
                                        horizontalPadding: 0,
                                        onTap: {
                                            HapticManager.shared.impact(.light)
                                            player.play(track: track, in: cacheManager.cachedTracks)
                                        },
                                        onAddToPlaylist: { selected in
                                            trackForPlaylist = selected
                                        }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 108)
                }
            }
            .navigationTitle("离线缓存")
            .navigationBarTitleDisplayMode(.large)
            .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
            .confirmationDialog(
                "确认清空全部本地缓存？",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("清空全部缓存", role: .destructive) {
                    cacheManager.clearAllCache()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会删除 Documents/AudioCache 中的所有本地音频文件，歌单与收藏记录不会受影响。")
            }
            .sheet(item: $trackForPlaylist) { track in
                AddToPlaylistSheet(track: track)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("离线音频空间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(cacheManager.formattedTotalSize)
                        .font(.title2.weight(.bold))
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text("已缓存曲目")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(cacheManager.cachedTracks.count) 首")
                        .font(.title3.weight(.semibold))
                }
            }

            PureGlassContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        if !cacheManager.cachedTracks.isEmpty {
                            HapticManager.shared.impact(.medium)
                            player.playQueue(cacheManager.cachedTracks)
                        }
                    } label: {
                        Label("离线播放全部", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .pureGlassCapsule(tint: .accentColor, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(cacheManager.cachedTracks.isEmpty)
                    .opacity(cacheManager.cachedTracks.isEmpty ? 0.45 : 1)

                    Button {
                        showClearConfirm = true
                    } label: {
                        Label("清空", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .pureGlassCapsule(tint: .red, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(cacheManager.cachedTracks.isEmpty && cacheManager.downloadProgress.isEmpty)
                    .opacity((cacheManager.cachedTracks.isEmpty && cacheManager.downloadProgress.isEmpty) ? 0.45 : 1)
                }
            }
        }
        .padding(16)
        .pureGlassCard(cornerRadius: 22)
    }

    private var activeDownloadsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("正在下载")
                .font(.headline)

            ForEach(Array(cacheManager.downloadProgress.keys.sorted()), id: \.self) { trackID in
                let progress = cacheManager.downloadProgress[trackID] ?? 0
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(trackID)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(progress * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: progress)
                            .tint(.accentColor)
                    }

                    Button {
                        cacheManager.cancelDownload(trackID: trackID)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .pureGlassCard(cornerRadius: 14)
            }
        }
    }
}
