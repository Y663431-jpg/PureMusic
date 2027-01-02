import SwiftUI

struct RadioCard: View {
    @Binding var showFullPlayer: Bool
    var preview: Track? = nil
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var engine = UserPreferenceEngine.shared

    private var subtitle: String {
        if let message = player.radioMessage { return message }
        if player.preparingRadio { return "正在挑选歌曲…" }
        if player.roaming { return player.radioReason }
        return engine.profile.seeds.isEmpty ? "华语与欧美流行精选" : "根据你常听的歌手推荐"
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let cover = player.currentTrack ?? library.favorites.first ?? library.recentTracks.first ?? preview
        let playing = player.roaming && player.isPlaying
        Button {
            HapticManager.shared.impact(.light)
            if player.roaming && player.isPlaying {
                player.pause()
            } else {
                player.startRadio()
                if player.roaming { showFullPlayer = true }
            }
        } label: {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .accessibilityHidden(true)
                        .padding(.bottom, 14)
                    Text("私人漫游")
                        .font(.title.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(subtitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Group {
                    if player.preparingRadio {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .offset(x: playing ? 0 : 1)
                    }
                }
                .font(.system(size: 21, weight: .semibold))
                .frame(width: 52, height: 52)
                .foregroundStyle(.black)
                .background(.white, in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 158, alignment: .bottomLeading)
            .background {
                ZStack(alignment: .trailing) {
                    LinearGradient(colors: [Color(red: 0.37, green: 0.08, blue: 0.24),
                                             Color(red: 0.13, green: 0.10, blue: 0.23)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let url = cover?.coverURL {
                        ArtworkView(url: url, cornerRadius: 0, decodePixelSize: 540)
                            .mask(LinearGradient(colors: [.clear, .white, .white],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: 236)
                    }
                    LinearGradient(colors: [.black.opacity(0.58), .black.opacity(0.06)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black.opacity(0.57)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .clipShape(cardShape)
            .overlay(cardShape.strokeBorder(.white.opacity(0.13), lineWidth: 0.7))
            .contentShape(cardShape)
        }
        .accessibilityLabel(playing ? "暂停私人漫游" : "播放私人漫游")
        .accessibilityValue(subtitle)
        .buttonStyle(.plain)
        .disabled(player.preparingRadio)
        .onChange(of: player.roaming) { _, active in
            if active { showFullPlayer = true }
        }
    }
}

struct RadioSettings: View {
    @ObservedObject private var engine = UserPreferenceEngine.shared
    @State private var confirmingReset = false
    @State private var confirmingClear = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("私人漫游", systemImage: "waveform").font(.headline)
            VStack(spacing: 14) {
                NavigationLink {
                    List {
                        ForEach(engine.profile.blocked.values.sorted { $0.title < $1.title }, id: \.radioKey) { song in
                            VStack(alignment: .leading) {
                                Text(song.title)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(AppTheme.canvasBackground(for: scheme))
                    .overlay {
                        if engine.profile.blocked.isEmpty {
                            ContentUnavailableView("暂无屏蔽歌曲", systemImage: "hand.thumbsdown")
                        }
                    }
                    .navigationTitle("不喜欢黑名单")
                    .toolbar {
                        Button("清空", role: .destructive) { confirmingClear = true }
                            .disabled(engine.profile.blocked.isEmpty)
                    }
                    .confirmationDialog("清空后这些歌曲可以再次被推荐", isPresented: $confirmingClear, titleVisibility: .visible) {
                        Button("清空黑名单", role: .destructive) { engine.clearBlocked() }
                    }
                } label: {
                    HStack {
                        Text("不喜欢黑名单")
                        Spacer()
                        Text("\(engine.profile.blocked.count) 首")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                Divider()
                Button("重置推荐画像", role: .destructive) { confirmingReset = true }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .confirmationDialog("清除推荐权重、冷却和推荐历史，保留黑名单、收藏、歌单与缓存。",
                                        isPresented: $confirmingReset, titleVisibility: .visible) {
                        Button("重置推荐画像", role: .destructive) { engine.reset() }
                    }
            }
            .padding().pureGlassCard(cornerRadius: 20)
        }
    }
}
