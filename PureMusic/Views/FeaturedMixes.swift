import SwiftUI

enum FeaturedMix: String, CaseIterable, Identifiable {
    case daily, night, classic, drive, western, love, releases, lossless
    var id: String { rawValue }

    var info: (title: String, subtitle: String, limit: Int, artists: [String]) {
        switch self {
        case .daily: return ("每日推荐", "每天更新", 30, [])
        case .night: return ("深夜独享", "安静治愈", 50, ["陈绮贞","房东的猫","陈粒","久石让","林海","小野丽莎"])
        case .classic: return ("华语经典", "时光留声", 40, ["张学友","王菲","周华健","林忆莲","陈奕迅","孙燕姿","周杰伦"])
        case .drive: return ("开车必听", "一路畅听", 40, ["五月天","Imagine Dragons","逃跑计划","Beyond","OneRepublic","新裤子"])
        case .western: return ("欧美精选", "流行热榜", 40, ["Dua Lipa","Adele","Bruno Mars","Taylor Swift"])
        case .love: return ("伤感情歌", "慢慢释怀", 40, ["梁静茹","薛之谦","林宥嘉","张惠妹","刘若英","张信哲"])
        case .releases: return ("新歌速递", "新歌上榜", 40, [])
        case .lossless: return ("无损精选", "细听原声", 30, ["蔡琴","陈奕迅","邓紫棋","张学友","王菲","赵鹏"])
        }
    }

    func generate(profile: ListeningProfile, source: DomesticMusicAggregatorSource) async -> [Track] {
        let service = PersonalRadioService(source: source)
        var charts: [Track] = []
        if self == .daily {
            async let cn = service.chart(3778678)
            async let us = service.chart(2809513713)
            async let new = service.chart(3779629)
            let lists = await (cn, us, new)
            charts = lists.0 + lists.1 + lists.2
        } else if self == .western || self == .releases {
            charts = await service.chart(self == .western ? 2809513713 : 3779629)
        }
        var artists = self == .daily ? profile.seeds : info.artists.shuffled()
        if self == .western && !charts.isEmpty { artists = [] }
        if self == .daily && artists.isEmpty && charts.isEmpty { artists = ["孙燕姿", "邓紫棋", "Adele"] }
        let related = await withTaskGroup(of: [Track].self) { group in
            for artist in artists.prefix(3) {
                group.addTask {
                    let result = try? await source.search(keyword: artist)
                    return (result ?? []).filter { $0.artist.localizedCaseInsensitiveContains(artist) }
                }
            }
            var results: [Track] = []
            for await list in group { results += list }
            return results
        }
        var excluded = self == .daily ? profile.excluded : Set(profile.blocked.keys)
        var ids = Set<String>()
        var picks: [Track] = []
        func add(_ tracks: [Track], to cap: Int) {
            for t in tracks.shuffled() {
                if picks.count >= cap { break }
                if self == .lossless && t.qualityLabel != "FLAC" { continue }
                if excluded.contains(t.radioKey) || ids.contains(t.id) { continue }
                excluded.insert(t.radioKey)
                ids.insert(t.id)
                picks.append(t)
            }
        }
        add(related, to: self == .daily ? 21 : info.limit)
        add(charts, to: info.limit)
        add(related, to: info.limit)
        return picks.shuffled()
    }
}

// Reading a collection does not mark any of its songs as played.
@MainActor
final class FeaturedStore: ObservableObject {
    @Published private(set) var results: [FeaturedMix: [Track]] = [:]
    @Published private(set) var loading = Set<FeaturedMix>()
    @Published private(set) var day = Calendar.current.startOfDay(for: Date())
    @Published private(set) var caching = false
    @Published private(set) var cacheStatus = ""

    func cache(_ songs: [Track]) {
        guard !caching else { return }
        let manager = AudioCacheManager.shared
        let pending = songs.filter { !manager.isCached($0) && !manager.isDownloading($0) }
        guard !pending.isEmpty else { cacheStatus = "歌曲已缓存或正在下载"; return }
        caching = true
        Task {
            var finished = 0
            for (index, track) in pending.enumerated() {
                cacheStatus = "正在缓存 \(index + 1) / \(pending.count)"
                manager.download(track: track)
                while manager.isDownloading(track) {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                }
                if manager.isCached(track) { finished += 1 }
            }
            cacheStatus = "已缓存 \(finished) / \(pending.count) 首"
            caching = false
        }
    }

    private var revision = 0
    private struct Saved: Codable { let day: Date; let tracks: [Track] }
    private func key(_ mix: FeaturedMix) -> String { "Sonir.mix.1." + mix.rawValue }

    func checkDate() {
        let today = Calendar.current.startOfDay(for: Date())
        if day != today {
            day = today
            revision += 1
            results.removeAll()
            loading.removeAll()
        }
    }

    func load(_ mix: FeaturedMix, retry: Bool = false) {
        checkDate()
        guard !loading.contains(mix), results[mix] == nil || retry else { return }
        if !retry, let data = UserDefaults.standard.data(forKey: key(mix)),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.day == day {
            results[mix] = saved.tracks
            return
        }
        loading.insert(mix)
        let start = revision
        let profile = UserPreferenceEngine.shared.profile
        let source = AudioSourceManager.shared.domesticSource
        Task {
            let tracks = await mix.generate(profile: profile, source: source)
            guard start == revision else { return }
            loading.remove(mix)
            results[mix] = tracks
            if !tracks.isEmpty, let data = try? JSONEncoder().encode(Saved(day: day, tracks: tracks)) {
                UserDefaults.standard.set(data, forKey: key(mix))
            }
        }
    }

    func visible(_ mix: FeaturedMix, _ profile: ListeningProfile) -> [Track] {
        (results[mix] ?? []).filter { profile.blocked[$0.radioKey] == nil &&
            (profile.cooldown[$0.radioKey] ?? .distantPast) <= Date() }
    }
}

private struct MixCover: View {
    let tracks: [Track]
    let daily: Bool
    var cornerRadius: CGFloat = 16
    var decodePixelSize: CGFloat = 280

    private static let monthAbbreviations = [
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN",
        "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"
    ]

    private static var dailyMonthText: String {
        let month = Calendar.current.component(.month, from: Date())
        guard (1...12).contains(month) else { return "日推" }
        return monthAbbreviations[month - 1]
    }

    private static var dailyDayText: String {
        String(format: "%02d", Calendar.current.component(.day, from: Date()))
    }

    static func preferredCoverURLs(from tracks: [Track]) -> [URL] {
        var seen = Set<URL>()
        let urls = tracks.compactMap(\.coverURL).filter { seen.insert($0).inserted }
        let albums = urls.filter { !$0.path.contains("/starheads/") }
        let artists = urls.filter { $0.path.contains("/starheads/") }
        let preferred = Array(albums.prefix(artists.isEmpty ? 5 : 4))
        return preferred + Array(artists.prefix(5 - preferred.count))
    }

    var body: some View {
        let urls = Self.preferredCoverURLs(from: tracks)
        ArtworkView(
            url: urls.first,
            cornerRadius: cornerRadius,
            fallbackURLs: Array(urls.dropFirst()),
            decodePixelSize: decodePixelSize
        )
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
            if daily {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.24),
                        .init(color: .black.opacity(0.80), location: 1.0)
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

                VStack(alignment: .leading, spacing: -2) {
                    Text(Self.dailyMonthText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.84))
                    Text(Self.dailyDayText)
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                .padding(.leading, 11)
                .padding(.bottom, 9)
                .accessibilityHidden(true)
            }
        }
    }
}

struct MixShelf: View {
    @ObservedObject var store: FeaturedStore
    @Binding var showFullPlayer: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var size
    @ObservedObject private var engine = UserPreferenceEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                allMixes
            } label: {
                HStack(spacing: 5) {
                    Text("为你精选")
                        .font(.title2.bold())
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.45) : Color.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(FeaturedMix.allCases) { mix in
                        tile(mix)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                size.isAccessibilitySize ? 210 : min(190, max(144, (width - 42) / 2.24))
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private var allMixes: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 14)], alignment: .leading, spacing: 22) {
                ForEach(FeaturedMix.allCases) { mix in tile(mix) }
            }.padding(18)
        }
        .navigationTitle("为你精选")
        .toolbar(.visible, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
    }

    private func tile(_ mix: FeaturedMix) -> some View {
        let tracks = store.visible(mix, engine.profile)
        return NavigationLink {
            MixDetail(store: store, mix: mix, showFullPlayer: $showFullPlayer)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                MixCover(tracks: tracks, daily: mix == .daily, cornerRadius: 14, decodePixelSize: 480)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .padding(.bottom, 3)
                Text(mix.info.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(tracks.isEmpty ? mix.info.subtitle : "\(mix.info.subtitle) · \(tracks.count) 首")
                    .font(.footnote).foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.70) : Color.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .task(id: store.day) { store.load(mix) }
    }
}

struct MixDetail: View {
    @ObservedObject var store: FeaturedStore
    let mix: FeaturedMix
    @Binding var showFullPlayer: Bool
    @ObservedObject private var engine = UserPreferenceEngine.shared
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var selected: Track?
    @State private var confirmCache = false
    @State private var saved = false

    private var tracks: [Track] { store.visible(mix, engine.profile) }
    private var savedName: String {
        mix.info.title + " · " + store.day.formatted(.dateTime.year().month().day())
    }

    private func subtitleText(count: Int) -> String {
        let base = mix == .lossless ? "优先收录标有 FLAC 的歌曲" : mix.info.subtitle
        return count > 0 ? "\(base) · \(count) 首" : base
    }

    var body: some View {
        let songs = tracks
        let coverURLs = MixCover.preferredCoverURLs(from: songs)
        let dividerColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)

        ZStack(alignment: .bottom) {
            PlaylistAmbientBackdrop(
                coverURL: coverURLs.first,
                fallbackURLs: Array(coverURLs.dropFirst())
            )

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(spacing: 14) {
                        MixCover(tracks: songs, daily: mix == .daily, cornerRadius: 18, decodePixelSize: 800)
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(.white.opacity(0.2), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                            .containerRelativeFrame(.horizontal) { width, _ in min(284, width * 0.57) }
                            .padding(.top, 12)

                        VStack(spacing: 6) {
                            Text(mix.info.title)
                                .font(.title.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text(subtitleText(count: songs.count))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.78) : Color.secondary)
                        }
                        .multilineTextAlignment(.center)
                        .padding(.top, 3)

                        if !songs.isEmpty {
                            PlaylistActionButtons(
                                onPlayAll: { play(songs) },
                                onShuffle: { play(songs.shuffled()) }
                            )
                            .padding(.top, 6)
                        }

                        if !store.cacheStatus.isEmpty {
                            Text(store.cacheStatus)
                                .font(.system(size: 12))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)

                    if store.loading.contains(mix) || store.results[mix] == nil {
                        ProgressView()
                            .padding(.top, 44)
                    } else if songs.isEmpty {
                        ContentUnavailableView("暂无可用歌曲", systemImage: "music.note.list")
                            .padding(.top, 28)
                        Button("重新加载") { store.load(mix, retry: true) }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.appleMusicRed)
                            .padding(.top, 8)
                    } else {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.horizontal, 18)

                        LazyVStack(spacing: 0) {
                            ForEach(songs) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: player.currentTrack?.id == track.id,
                                    showDivider: track.id != songs.last?.id,
                                    horizontalPadding: 18,
                                    onTap: { player.play(track: track, in: songs) },
                                    onAddToPlaylist: { selected = $0 }
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 32)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlaylistTopBar {
                if !songs.isEmpty {
                    PlaylistTopCapsuleGroup {
                        RoutePicker(followsTheme: true)
                            .frame(width: 44, height: 44)
                        NavBarCircleButton(
                            systemImage: saved ? "checkmark" : "plus",
                            isActive: saved,
                            accessibilityLabel: saved ? "已存入音乐库" : "收藏歌单"
                        ) {
                            HapticManager.shared.notification(.success)
                            library.saveMix(name: savedName, tracks: songs)
                            saved = true
                        }
                        .disabled(saved)

                        NavBarCircleButton(
                            systemImage: "arrow.down",
                            isLoading: store.caching,
                            accessibilityLabel: "缓存歌单"
                        ) {
                            confirmCache = true
                        }
                        .disabled(store.caching)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
        .sheet(item: $selected) { AddToPlaylistSheet(track: $0).presentationDetents([.medium, .large]) }
        .task(id: store.day) { saved = false; store.load(mix) }
        .confirmationDialog("缓存本歌单中尚未下载的歌曲？可能消耗较多流量和存储空间。", isPresented: $confirmCache, titleVisibility: .visible) {
            Button("开始缓存") { store.cache(songs) }
        }
    }

    private func play(_ songs: [Track]) {
        guard let first = songs.first else { return }
        player.playbackMode = .listLoop
        player.play(track: first, in: songs)
    }
}
