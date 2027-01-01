import SwiftUI

enum MusicChartCategory: String, CaseIterable, Identifiable {
    case hot
    case newSongs
    case soaring
    case western

    var id: String { rawValue }

    var playlistID: Int {
        switch self {
        case .hot: return 3778678
        case .newSongs: return 3779629
        case .soaring: return 19723756
        case .western: return 2809513713
        }
    }

    var title: String {
        switch self {
        case .hot: return "热歌榜"
        case .newSongs: return "新歌榜"
        case .soaring: return "飙升榜"
        case .western: return "欧美热歌榜"
        }
    }

    var subtitle: String {
        switch self {
        case .hot: return "全网高热度单曲"
        case .newSongs: return "近期新发精选"
        case .soaring: return "热度飙升最快"
        case .western: return "全球流行风向"
        }
    }

    var gradientColors: [Color] {
        switch self {
        case .hot:
            return [
                Color(red: 0.91, green: 0.21, blue: 0.34),
                Color(red: 0.64, green: 0.12, blue: 0.27),
                Color(red: 0.29, green: 0.08, blue: 0.17)
            ]
        case .newSongs:
            return [
                Color(red: 0.14, green: 0.55, blue: 0.90),
                Color(red: 0.09, green: 0.32, blue: 0.62),
                Color(red: 0.06, green: 0.16, blue: 0.34)
            ]
        case .soaring:
            return [
                Color(red: 0.54, green: 0.30, blue: 0.91),
                Color(red: 0.33, green: 0.16, blue: 0.65),
                Color(red: 0.15, green: 0.09, blue: 0.34)
            ]
        case .western:
            return [
                Color(red: 0.91, green: 0.48, blue: 0.17),
                Color(red: 0.62, green: 0.27, blue: 0.11),
                Color(red: 0.29, green: 0.12, blue: 0.07)
            ]
        }
    }
}

struct MoodChannel: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let queryKeywords: [String]
    let colors: [Color]

    static let all: [MoodChannel] = [
        MoodChannel(
            id: "mandopop",
            title: "华语流行",
            subtitle: "百听不腻的热门金曲",
            icon: "music.mic",
            queryKeywords: ["周杰伦", "林俊杰", "邓紫棋"],
            colors: [Color(red: 0.84, green: 0.25, blue: 0.42), Color(red: 0.42, green: 0.12, blue: 0.26)]
        ),
        MoodChannel(
            id: "cantopop",
            title: "粤语金曲",
            subtitle: "港乐黄金时代",
            icon: "sparkles",
            queryKeywords: ["陈奕迅", "张学友", "Beyond"],
            colors: [Color(red: 0.78, green: 0.48, blue: 0.16), Color(red: 0.38, green: 0.20, blue: 0.08)]
        ),
        MoodChannel(
            id: "folk",
            title: "民谣治愈",
            subtitle: "温柔木吉他与晚风",
            icon: "leaf.fill",
            queryKeywords: ["房东的猫", "毛不易", "陈粒"],
            colors: [Color(red: 0.16, green: 0.62, blue: 0.46), Color(red: 0.08, green: 0.30, blue: 0.24)]
        ),
        MoodChannel(
            id: "rock",
            title: "摇滚燃曲",
            subtitle: "能量拉满提神必备",
            icon: "bolt.fill",
            queryKeywords: ["五月天", "告五人", "Imagine Dragons"],
            colors: [Color(red: 0.56, green: 0.24, blue: 0.82), Color(red: 0.24, green: 0.10, blue: 0.44)]
        ),
        MoodChannel(
            id: "instrumental",
            title: "轻音专注",
            subtitle: "工作阅读伴随旋律",
            icon: "headphones",
            queryKeywords: ["久石让", "坂本龙一", "林海"],
            colors: [Color(red: 0.14, green: 0.48, blue: 0.74), Color(red: 0.07, green: 0.22, blue: 0.40)]
        ),
        MoodChannel(
            id: "rnb",
            title: "R&B / 都市",
            subtitle: "律动与复古节奏",
            icon: "waveform.path.ecg",
            queryKeywords: ["陶喆", "方大同", "The Weeknd"],
            colors: [Color(red: 0.24, green: 0.34, blue: 0.78), Color(red: 0.12, green: 0.14, blue: 0.38)]
        )
    ]
}

@MainActor
final class DiscoveryStore: ObservableObject {
    @Published private(set) var chartTracks: [MusicChartCategory: [Track]] = [:]
    @Published private(set) var loadingCharts = false
    @Published private(set) var artistCovers: [String: URL] = [:]

    private var hasLoadedCharts = false
    private var loadedArtistCovers = Set<String>()

    func loadChartsIfNeeded() async {
        guard !hasLoadedCharts, !loadingCharts else { return }
        loadingCharts = true
        defer { loadingCharts = false }
        let service = PersonalRadioService(source: AudioSourceManager.shared.domesticSource)
        await withTaskGroup(of: (MusicChartCategory, [Track]).self) { group in
            for category in MusicChartCategory.allCases {
                group.addTask {
                    let songs = await service.chart(category.playlistID)
                    return (category, Array(songs.prefix(40)))
                }
            }
            for await (category, songs) in group {
                if !songs.isEmpty {
                    chartTracks[category] = songs
                }
            }
        }
        if !chartTracks.isEmpty {
            hasLoadedCharts = true
        }
    }

    func loadArtistCoverIfNeeded(_ artist: String) async {
        guard !loadedArtistCovers.contains(artist) else { return }
        loadedArtistCovers.insert(artist)
        let source = AudioSourceManager.shared.domesticSource
        if let tracks = try? await source.search(keyword: artist, page: 1),
           let cover = tracks.first(where: { $0.artist.localizedCaseInsensitiveContains(artist) && $0.coverURL != nil })?.coverURL
            ?? tracks.first(where: { $0.coverURL != nil })?.coverURL {
            artistCovers[artist] = cover
        }
    }
}

struct ChartsShelfView: View {
    @ObservedObject var store: DiscoveryStore
    @Binding var showFullPlayer: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("热门榜单")
                    .font(.title2.bold())
                Spacer()
                Text("实时更新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(MusicChartCategory.allCases) { category in
                        chartCard(category)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .task {
            await store.loadChartsIfNeeded()
        }
    }

    private func chartCard(_ category: MusicChartCategory) -> some View {
        let songs = store.chartTracks[category] ?? []
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let colors = category.gradientColors
        let topColor = colors.first ?? AppTheme.appleMusicRed
        let midColor = colors.count > 1 ? colors[1] : topColor.opacity(0.75)
        let bottomColor = colors.last ?? Color.black.opacity(0.85)

        return NavigationLink {
            ChartDetailView(category: category, initialTracks: songs, showFullPlayer: $showFullPlayer)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                        Text(category.subtitle)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(.white.opacity(0.76))
                    }
                    Spacer()
                    Button {
                        if let first = songs.first {
                            HapticManager.shared.impact(.light)
                            AudioPlayerManager.shared.play(track: first, in: songs)
                            showFullPlayer = true
                        }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.94), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(songs.isEmpty)
                }

                if songs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<3, id: \.self) { idx in
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(.white.opacity(0.16))
                                    .frame(height: 14)
                            }
                        }
                    }
                    .padding(.top, 2)
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(songs.prefix(3).enumerated()), id: \.element.id) { idx, song in
                            HStack(spacing: 9) {
                                ArtworkView(url: song.coverURL, cornerRadius: 6, decodePixelSize: 108)
                                    .frame(width: 36, height: 36)
                                Text("\(idx + 1)")
                                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.88))
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(song.artist)
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(Color.white.opacity(0.70))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .frame(width: 268, alignment: .leading)
            .background(
                LinearGradient(
                    stops: [
                        .init(color: topColor, location: 0.0),
                        .init(color: midColor, location: 0.56),
                        .init(color: bottomColor, location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: cardShape
            )
        }
        .buttonStyle(.plain)
    }
}

struct ArtistsShelfView: View {
    @ObservedObject var store: DiscoveryStore
    let artists: [String]
    @Binding var showFullPlayer: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("热门歌手")
                .font(.title2.bold())
                .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(artists, id: \.self) { artist in
                        NavigationLink {
                            ArtistTracksDetailView(artist: artist, showFullPlayer: $showFullPlayer)
                        } label: {
                            VStack(spacing: 7) {
                                ZStack {
                                    Circle()
                                        .fill(
                                            colorScheme == .dark
                                                ? Color.white.opacity(0.10)
                                                : Color(.secondarySystemGroupedBackground)
                                        )
                                    if let cover = store.artistCovers[artist] {
                                        ArtworkView(url: cover, cornerRadius: 36, decodePixelSize: 160)
                                            .clipShape(Circle())
                                    } else {
                                        Text(String(artist.prefix(1)))
                                            .font(.title2.bold())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 72, height: 72)
                                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))

                                Text(artist)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 74)
                            }
                        }
                        .buttonStyle(.plain)
                        .task {
                            await store.loadArtistCoverIfNeeded(artist)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }
}

struct MoodChannelsGridView: View {
    @Binding var showFullPlayer: Bool
    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("风格与场景")
                .font(.title2.bold())
                .padding(.horizontal, 18)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(MoodChannel.all) { mood in
                    NavigationLink {
                        MoodDetailView(mood: mood, showFullPlayer: $showFullPlayer)
                    } label: {
                        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                        HStack(spacing: 10) {
                            Image(systemName: mood.icon)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(.white.opacity(0.18), in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mood.title)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(mood.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.78))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 13)
                        .background(
                            LinearGradient(
                                colors: mood.colors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: shape
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }
}

struct ChartDetailView: View {
    let category: MusicChartCategory
    let initialTracks: [Track]
    @Binding var showFullPlayer: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var tracks: [Track] = []
    @State private var loading = false
    @State private var selectedForPlaylist: Track?

    var body: some View {
        let dividerColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
        let coverURLs = tracks.compactMap(\.coverURL)

        ZStack(alignment: .bottom) {
            PlaylistAmbientBackdrop(
                coverURL: coverURLs.first,
                fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                tintColors: category.gradientColors
            )

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        ZStack(alignment: .bottomLeading) {
                            if let firstCover = coverURLs.first {
                                ArtworkView(
                                    url: firstCover,
                                    cornerRadius: 14,
                                    fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                                    decodePixelSize: 520,
                                    fixedSize: CGSize(width: 216, height: 216)
                                )
                            } else {
                                LinearGradient(
                                    colors: category.gradientColors,
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                .frame(width: 216, height: 216)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.55)],
                                startPoint: .center,
                                endPoint: .bottom
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Text(category.title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(14)
                        }
                        .frame(width: 216, height: 216)
                        .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 12)
                        .padding(.top, 24)

                        VStack(spacing: 5) {
                            Text(category.title)
                                .font(.system(size: 24, weight: .bold))
                            Text(tracks.isEmpty ? category.subtitle : "\(category.subtitle) · \(tracks.count) 首")
                                .font(.system(size: 13))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary)
                        }
                        .padding(.top, 4)

                        if !tracks.isEmpty {
                            PlaylistActionButtons(
                                onPlayAll: {
                                    if let first = tracks.first {
                                        player.play(track: first, in: tracks)
                                        showFullPlayer = true
                                    }
                                },
                                onShuffle: {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.play(track: first, in: shuffled)
                                        showFullPlayer = true
                                    }
                                }
                            )
                            .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)

                    if loading && tracks.isEmpty {
                        ProgressView().padding(.top, 36)
                    } else if !tracks.isEmpty {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.horizontal, 18)

                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: player.currentTrack?.id == track.id,
                                    showDivider: track.id != tracks.last?.id,
                                    horizontalPadding: 18,
                                    onTap: {
                                        player.play(track: track, in: tracks)
                                    },
                                    onAddToPlaylist: { selectedForPlaylist = $0 }
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 118)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlaylistTopBar()
        }
        .toolbar(.hidden, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
        .sheet(item: $selectedForPlaylist) {
            AddToPlaylistSheet(track: $0).presentationDetents([.medium, .large])
        }
        .task {
            if tracks.isEmpty {
                tracks = initialTracks
            }
            if tracks.isEmpty {
                loading = true
                let service = PersonalRadioService(source: AudioSourceManager.shared.domesticSource)
                tracks = Array(await service.chart(category.playlistID).prefix(50))
                loading = false
            }
        }
    }
}

struct ArtistTracksDetailView: View {
    let artist: String
    @Binding var showFullPlayer: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var selectedForPlaylist: Track?

    var body: some View {
        let dividerColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
        let coverURLs = tracks.compactMap(\.coverURL)

        ZStack(alignment: .bottom) {
            PlaylistAmbientBackdrop(
                coverURL: coverURLs.first,
                fallbackURLs: Array(coverURLs.dropFirst().prefix(3))
            )

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        ArtworkView(
                            url: coverURLs.first,
                            cornerRadius: 108,
                            fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                            decodePixelSize: 520,
                            fixedSize: CGSize(width: 212, height: 212)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 12)
                        .padding(.top, 24)

                        VStack(spacing: 5) {
                            Text(artist)
                                .font(.system(size: 24, weight: .bold))
                            if !tracks.isEmpty {
                                Text("热门单曲 · \(tracks.count) 首")
                                    .font(.system(size: 13))
                                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary)
                            }
                        }
                        .padding(.top, 4)

                        if !tracks.isEmpty {
                            PlaylistActionButtons(
                                onPlayAll: {
                                    if let first = tracks.first {
                                        player.play(track: first, in: tracks)
                                        showFullPlayer = true
                                    }
                                },
                                onShuffle: {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.play(track: first, in: shuffled)
                                        showFullPlayer = true
                                    }
                                }
                            )
                            .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)

                    if loading {
                        ProgressView("正在加载 \(artist) 热门歌曲…").padding(.top, 36)
                    } else if tracks.isEmpty {
                        ContentUnavailableView("暂无 \(artist) 歌曲", systemImage: "music.mic")
                            .padding(.top, 28)
                    } else {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.horizontal, 18)

                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: player.currentTrack?.id == track.id,
                                    showDivider: track.id != tracks.last?.id,
                                    horizontalPadding: 18,
                                    onTap: { player.play(track: track, in: tracks) },
                                    onAddToPlaylist: { selectedForPlaylist = $0 }
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 118)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlaylistTopBar()
        }
        .toolbar(.hidden, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
        .sheet(item: $selectedForPlaylist) {
            AddToPlaylistSheet(track: $0).presentationDetents([.medium, .large])
        }
        .task {
            let source = AudioSourceManager.shared.domesticSource
            let found = (try? await source.search(keyword: artist, page: 1)) ?? []
            let exact = found.filter { $0.artist.localizedCaseInsensitiveContains(artist) }
            tracks = exact.isEmpty ? found : exact
            loading = false
        }
    }
}

struct MoodDetailView: View {
    let mood: MoodChannel
    @Binding var showFullPlayer: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var selectedForPlaylist: Track?

    var body: some View {
        let dividerColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
        let coverURLs = tracks.compactMap(\.coverURL)

        ZStack(alignment: .bottom) {
            PlaylistAmbientBackdrop(
                coverURL: coverURLs.first,
                fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                tintColors: mood.colors
            )

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            if let firstCover = coverURLs.first {
                                ArtworkView(
                                    url: firstCover,
                                    cornerRadius: 14,
                                    fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                                    decodePixelSize: 520,
                                    fixedSize: CGSize(width: 216, height: 216)
                                )
                                .opacity(0.88)
                            }
                            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                            HStack(spacing: 6) {
                                Image(systemName: mood.icon)
                                Text(mood.title)
                            }
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(14)
                        }
                        .frame(width: 216, height: 216)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 12)
                        .padding(.top, 24)

                        VStack(spacing: 5) {
                            Text(mood.title)
                                .font(.system(size: 24, weight: .bold))
                            Text(tracks.isEmpty ? mood.subtitle : "\(mood.subtitle) · \(tracks.count) 首")
                                .font(.system(size: 13))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary)
                        }
                        .padding(.top, 4)

                        if !tracks.isEmpty {
                            PlaylistActionButtons(
                                onPlayAll: {
                                    if let first = tracks.first {
                                        player.play(track: first, in: tracks)
                                        showFullPlayer = true
                                    }
                                },
                                onShuffle: {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.play(track: first, in: shuffled)
                                        showFullPlayer = true
                                    }
                                }
                            )
                            .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)

                    if loading {
                        ProgressView("正在生成「\(mood.title)」精选…").padding(.top, 36)
                    } else if !tracks.isEmpty {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.horizontal, 18)

                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: player.currentTrack?.id == track.id,
                                    showDivider: track.id != tracks.last?.id,
                                    horizontalPadding: 18,
                                    onTap: { player.play(track: track, in: tracks) },
                                    onAddToPlaylist: { selectedForPlaylist = $0 }
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 118)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlaylistTopBar()
        }
        .toolbar(.hidden, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
        .sheet(item: $selectedForPlaylist) {
            AddToPlaylistSheet(track: $0).presentationDetents([.medium, .large])
        }
        .task {
            let source = AudioSourceManager.shared.domesticSource
            var collected: [Track] = []
            var seen = Set<String>()
            await withTaskGroup(of: [Track].self) { group in
                for kw in mood.queryKeywords {
                    group.addTask { (try? await source.search(keyword: kw, page: 1)) ?? [] }
                }
                for await batch in group {
                    for song in batch where seen.insert(song.radioKey).inserted {
                        collected.append(song)
                    }
                }
            }
            tracks = Array(collected.shuffled().prefix(36))
            loading = false
        }
    }
}
