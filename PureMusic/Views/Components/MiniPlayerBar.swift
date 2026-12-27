import SwiftUI

enum PlayerTransitionSpec {
    static let spring: Animation = .spring(response: 0.42, dampingFraction: 0.86)
    static let artworkID = "artwork"
    static let containerID = "container"
}

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    let namespace: Namespace.ID
    let onExpand: () -> Void

    private let barShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        HapticManager.shared.impact(.light)
                        onExpand()
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkView(url: track.coverURL, cornerRadius: 10, decodePixelSize: 160)
                                .frame(width: 44, height: 44)
                                .matchedGeometryEffect(
                                    id: PlayerTransitionSpec.artworkID,
                                    in: namespace,
                                    properties: .frame
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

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
                                            .lineLimit(1)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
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
                        HStack(spacing: 4) {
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
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                }
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                            Button {
                                player.nextTrack(userInitiated: true)
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 40, height: 40)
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
            .background {
                Color.clear
                    .pureGlassCard(cornerRadius: 24, tint: Color.pink.opacity(0.14), interactive: true)
                    .matchedGeometryEffect(
                        id: PlayerTransitionSpec.containerID,
                        in: namespace
                    )
            }
            .clipShape(barShape)
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            .padding(.horizontal, 14)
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

/// 为子页面底部预留悬浮 MiniPlayerBar + TabBar 的安全滚动空间，避免重复渲染多份 MiniPlayerBar 破坏 matchedGeometryEffect。
struct MiniPlayerInsetModifier: ViewModifier {
    @EnvironmentObject private var player: AudioPlayerManager
    @Binding var showFullPlayer: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: player.currentTrack != nil ? 148 : 78)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func withMiniPlayerBar(showFullPlayer: Binding<Bool>) -> some View {
        modifier(MiniPlayerInsetModifier(showFullPlayer: showFullPlayer))
    }
}
