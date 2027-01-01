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

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        HapticManager.shared.impact(.light)
                        onExpand()
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkView(url: track.coverURL, cornerRadius: 10, decodePixelSize: 160)
                                .frame(width: 42, height: 42)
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

                    HStack(spacing: 2) {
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
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.top, 7)
                .padding(.bottom, 5)

                // 底部超细播放进度指示条（独立订阅 PlaybackClock，不触发整个 MiniPlayerBar 重绘）
                MiniPlayerProgressLine()
                    .frame(height: 2.5)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 5)
            }
            // 直接应用原生 iOS 26/27 液态玻璃（外层不套 clipShape，不嵌套双层 GlassEffectContainer，完整保留折射与边缘高光）
            .pureGlassCapsule(tint: nil, interactive: true)
            .matchedGeometryEffect(
                id: PlayerTransitionSpec.containerID,
                in: namespace
            )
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

/// 为子页面底部预留悬浮 MiniPlayerBar 的安全滚动空间（原生 TabView 已自带 TabBar 安全区）。
struct MiniPlayerInsetModifier: ViewModifier {
    @EnvironmentObject private var player: AudioPlayerManager
    @Binding var showFullPlayer: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: player.currentTrack != nil ? 76 : 0)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func withMiniPlayerBar(showFullPlayer: Binding<Bool>) -> some View {
        modifier(MiniPlayerInsetModifier(showFullPlayer: showFullPlayer))
    }
}
