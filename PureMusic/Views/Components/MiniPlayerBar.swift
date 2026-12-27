import SwiftUI

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    let onExpand: () -> Void

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        HapticManager.shared.impact(.light)
                        onExpand()
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkView(url: track.coverURL, cornerRadius: 10)
                                .frame(width: 44, height: 44)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)

                                HStack(spacing: 5) {
                                    if player.isPlayingFromCache {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                    Text(player.isLoading ? "正在缓冲音频流..." : track.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !player.isLoading && player.currentShortQualityLabel != "音质" {
                                        Text(player.currentShortQualityLabel)
                                            .font(.caption2.weight(.medium))
                                            .lineLimit(1).padding(.horizontal, 4).padding(.vertical, 1)
                                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary, lineWidth: 0.7))
                                            .layoutPriority(1)
                                    }
                                }
                            }

                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("打开完整播放器")

                    PureGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                player.togglePlayPause()
                            } label: {
                                Group {
                                    if player.isLoading {
                                        ProgressView()
                                            .scaleEffect(0.8)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 18, weight: .semibold))
                                    }
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                            Button {
                                player.nextTrack(userInitiated: true)
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("下一首")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                // 底部超细播放进度指示条（独立订阅 PlaybackClock，不触发整个 MiniPlayerBar 重绘）
                MiniPlayerProgressLine()
                    .frame(height: 2.5)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
            .pureGlassCard(cornerRadius: 24, tint: Color.pink.opacity(0.14), interactive: true)
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

private struct MiniPlayerProgressLine: View {
    @ObservedObject private var clock = PlaybackClock.shared

    var body: some View {
        GeometryReader { proxy in
            let ratio = clock.duration > 0 ? min(1, max(0, clock.currentTime / clock.duration)) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: proxy.size.width * ratio)
            }
        }
    }
}

struct MiniPlayerInsetModifier: ViewModifier {
    @Binding var showFullPlayer: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayerBar {
                    showFullPlayer = true
                }
            }
    }
}

extension View {
    func withMiniPlayerBar(showFullPlayer: Binding<Bool>) -> some View {
        modifier(MiniPlayerInsetModifier(showFullPlayer: showFullPlayer))
    }
}
