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
        Button {
            HapticManager.shared.impact(.light)
            if player.roaming && player.isPlaying {
                player.pause()
            } else {
                player.startRadio()
                if player.roaming { showFullPlayer = true }
            }
        } label: {
            HStack(spacing: 12) {
                let cover = player.currentTrack ?? library.favorites.first ?? library.recentTracks.first ?? preview
                ZStack {
                    ArtworkView(url: preview?.coverURL ?? cover?.coverURL, cornerRadius: 11)
                        .frame(width: 61, height: 61)
                        .rotationEffect(.degrees(-10)).offset(x: -8, y: -4)
                    ArtworkView(url: cover?.coverURL, cornerRadius: 12)
                        .id(cover?.coverURL).frame(width: 64, height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.25)))
                        .offset(x: 5, y: 4)
                }
                .frame(width: 78, height: 78)
                .animation(.easeInOut(duration: 0.4), value: cover?.id)
                VStack(alignment: .leading, spacing: 6) {
                    Text("猜你喜欢 · 私人漫游").font(.headline).minimumScaleFactor(0.8)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(2)
                Spacer(minLength: 0)
                Group {
                    if player.preparingRadio { ProgressView() }
                    else { Image(systemName: player.roaming && player.isPlaying ? "pause.fill" : "play.fill") }
                }
                .font(.title2).frame(width: 48, height: 48)
                .foregroundStyle(.black)
                .background(.white.opacity(0.93), in: Circle())
            }
            .padding(.horizontal, 14).padding(.vertical, 12).pureGlassCard(cornerRadius: 24, tint: Color.pink.opacity(0.38), interactive: true)
        }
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
