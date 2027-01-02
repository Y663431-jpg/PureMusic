import SwiftUI

struct HomeView: View {
    @Binding var showFullPlayer: Bool

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sourceManager: AudioSourceManager

    @State private var keyword = ""
    @State private var searchChannel: SearchChannel = .aggregated
    @State private var results: [Track] = []
    @State private var currentPage = 1
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasMore = false
    @State private var errorMessage: String?
    @State private var trackForPlaylist: Track?
    @FocusState private var isInputFocused: Bool

    private let hotKeywords = [
        "雨爱 杨丞琳", "晴天 周杰伦", "林俊杰", "陈奕迅",
        "邓紫棋", "毛不易", "告五人", "Taylor Swift"
    ]

    @StateObject private var mixes = FeaturedStore()
    @StateObject private var discovery = DiscoveryStore()
    @Environment(\.scenePhase) private var phase
    @State private var searching = false
    @State private var request: Task<Void, Never>?
    @State private var picks: [Track] = []
    @State private var loadingPicks = false
    @State private var refreshID = 0
    @State private var loadedID: Int?
    @ObservedObject private var engine = UserPreferenceEngine.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var featured: [Track] {
        picks.filter { engine.profile.blocked[$0.radioKey] == nil }
    }

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "深夜好"
        }
    }

    private var recommendedArtists: [String] {
        let defaults = ["周杰伦", "陈奕迅", "王心凌", "林俊杰", "邓紫棋", "薛之谦", "孙燕姿", "王菲", "告五人", "Taylor Swift"]
        var seen = Set<String>()
        var combined: [String] = []
        for name in engine.profile.seeds + defaults {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                combined.append(trimmed)
            }
            if combined.count >= 12 { break }
        }
        return combined
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if searching {
                    searchContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).transition(.opacity)
                } else {
                    homeContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).transition(.opacity)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                searchBar
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
            .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $trackForPlaylist) { track in
                AddToPlaylistSheet(track: track).presentationDetents([.medium, .large])
            }
            .task(id: refreshID) {
                if loadedID != refreshID { await loadPicks() }
            }
            .onChange(of: phase) { _, value in if value == .active { mixes.checkDate() } }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in mixes.checkDate() }
            .onChange(of: keyword) { _, _ in performSearch(reset: true, delayed: true) }
            .onChange(of: searchChannel) { _, _ in performSearch(reset: true) }
        }
    }

    private var searchBar: some View {
        let fillColor = colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
        let hintColor = colorScheme == .dark ? Color.white.opacity(0.72) : Color.secondary

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(hintColor)
                if searching {
                    TextField("搜索歌曲、歌手…", text: $keyword)
                        .font(.system(size: 15, weight: .regular))
                        .textFieldStyle(.plain)
                        .focused($isInputFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onAppear { isInputFocused = true }
                        .onSubmit {
                            isInputFocused = false
                            library.recordSearchKeyword(keyword)
                            performSearch(reset: true)
                        }
                    if !keyword.isEmpty {
                        Button { keyword = ""; isInputFocused = true } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(hintColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空关键词")
                    }
                } else {
                    Text("搜索歌曲、歌手…")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(hintColor)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(fillColor, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                if searching { isInputFocused = true }
                else { setSearch(true) }
            }
            .accessibilityAddTraits(searching ? [] : .isButton)

            if searching {
                Button("取消") { setSearch(false) }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppTheme.appleMusicRed)
                    .padding(.horizontal, 4)
                    .frame(height: 41)
                    .buttonStyle(.plain)
                    .fixedSize()
            } else {
                RoutePicker(followsTheme: true)
                    .frame(width: 46, height: 46)
                    .background(fillColor, in: Circle())
            }
        }
        .padding(.top, searching ? 8 : 4)
    }

    private func setSearch(_ active: Bool) {
        if !active {
            isInputFocused = false
            request?.cancel()
            keyword = ""
            results = []
            errorMessage = nil
            isLoadingMore = false
            isSearching = false
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { searching = active }
    }

    private var quickAccessChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                NavigationLink {
                    MixDetail(store: mixes, mix: .daily, showFullPlayer: $showFullPlayer)
                } label: {
                    quickChipLabel("每日推荐", icon: "calendar", tint: .pink)
                }
                NavigationLink {
                    ChartDetailView(category: .hot, initialTracks: discovery.chartTracks[.hot] ?? [], showFullPlayer: $showFullPlayer)
                } label: {
                    quickChipLabel("热歌榜", icon: "flame.fill", tint: .orange)
                }
                NavigationLink {
                    ChartDetailView(category: .soaring, initialTracks: discovery.chartTracks[.soaring] ?? [], showFullPlayer: $showFullPlayer)
                } label: {
                    quickChipLabel("飙升榜", icon: "chart.line.uptrend.xyaxis", tint: .purple)
                }
                NavigationLink {
                    MixDetail(store: mixes, mix: .lossless, showFullPlayer: $showFullPlayer)
                } label: {
                    quickChipLabel("无损音质", icon: "hifispeaker.2.fill", tint: .blue)
                }
                NavigationLink {
                    MixDetail(store: mixes, mix: .releases, showFullPlayer: $showFullPlayer)
                } label: {
                    quickChipLabel("新歌速递", icon: "sparkles", tint: .teal)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
        }
    }

    private func quickChipLabel(_ title: String, icon: String, tint: Color) -> some View {
        let chipFill = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
        let textColor = colorScheme == .dark ? Color.white.opacity(0.90) : Color.primary

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(chipFill, in: Capsule())
    }

    private var recentShelf: some View {
        let recent = Array(library.recentTracks.prefix(18))
        return VStack(alignment: .leading, spacing: 10) {
            Text("最近播放").font(.title2.bold()).padding(.horizontal, 18)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(0..<((recent.count + 2) / 3), id: \.self) { page in
                        VStack(spacing: 0) {
                            ForEach(Array(recent.dropFirst(page * 3).prefix(3))) { track in
                                recentRow(track)
                            }
                        }
                        .containerRelativeFrame(.horizontal) { width, _ in
                            min(420, max(1, width - 24))
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func recentRow(_ track: Track) -> some View {
        let active = player.currentTrack?.id == track.id
        return Button {
            HapticManager.shared.impact(.light)
            if active { showFullPlayer = true }
            else { player.play(track: track, in: library.recentTracks) }
        } label: {
            HStack(spacing: 13) {
                ArtworkView(url: track.coverURL, cornerRadius: 10, decodePixelSize: 180)
                    .frame(width: 54, height: 54)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.body.weight(.medium))
                            .foregroundStyle(active ? AppTheme.appleMusicRed : Color.primary)
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if active {
                        Image(systemName: "waveform").foregroundStyle(AppTheme.appleMusicRed)
                            .accessibilityLabel("当前歌曲")
                    } else if track.duration > 0 {
                        Text(track.formattedDuration).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 72)
                .overlay(alignment: .bottom) { Divider() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var homeContent: some View {
        let currentFeatured = featured
        return ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(greetingText)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    RadioCard(showFullPlayer: $showFullPlayer, preview: currentFeatured.first)
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)

                MixShelf(store: mixes, showFullPlayer: $showFullPlayer)

                if !library.recentTracks.isEmpty {
                    recentShelf
                }

                quickAccessChips

                ChartsShelfView(store: discovery, showFullPlayer: $showFullPlayer)

                ArtistsShelfView(store: discovery, artists: recommendedArtists, showFullPlayer: $showFullPlayer)

                MoodChannelsGridView(showFullPlayer: $showFullPlayer)

                HStack {
                    Text("热门精选").font(.title2.bold())
                    Spacer()
                    Button { refreshID += 1 } label: {
                        Label("换一批", systemImage: "arrow.clockwise")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.85) : Color.primary)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(
                                colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingPicks)
                }
                .padding(.horizontal, 18)

                if loadingPicks {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if currentFeatured.isEmpty {
                    Text("暂时没有可用歌曲，点「换一批」重试。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.horizontal, 18)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(currentFeatured) { track in
                            TrackRowView(
                                track: track,
                                isActive: player.currentTrack?.id == track.id,
                                showDivider: track.id != currentFeatured.last?.id,
                                horizontalPadding: 18,
                                onTap: { player.play(track: track, in: currentFeatured) },
                                onAddToPlaylist: { trackForPlaylist = $0 }
                            )
                        }
                    }
                }
            }
            .padding(.bottom, 124)
        }
    }

    private func loadPicks() async {
        loadingPicks = true
        defer { loadingPicks = false }
        var profile = ListeningProfile()
        profile.blocked = engine.profile.blocked
        profile.cooldown = engine.profile.cooldown
        let service = PersonalRadioService(source: sourceManager.domesticSource)
        let batch = await service.batch(profile: profile, queued: picks + library.recentTracks)
        guard !Task.isCancelled else { return }
        loadedID = refreshID
        if !batch.isEmpty { picks = batch.map(\.track) }
    }

    private var searchContent: some View {
        VStack(spacing: 12) {
            Picker("搜索渠道", selection: $searchChannel) {
                ForEach(SearchChannel.allCases) { channel in Text(channel.title).tag(channel) }
            }.pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !library.searchHistory.isEmpty {
                            HStack {
                                Text("最近搜索").font(.headline)
                                Spacer()
                                Button("清空") { library.clearSearchHistory() }.font(.subheadline)
                            }
                            FlowTagGrid(items: library.searchHistory, onTap: chooseKeyword)
                        }
                        Text("推荐搜索").font(.headline)
                        FlowTagGrid(items: hotKeywords, onTap: chooseKeyword)
                    } else if isSearching {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else {
                        if let errorMessage { errorBanner(errorMessage) }
                        if !results.isEmpty { resultsSection }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 124)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, 18)
    }

    private func chooseKeyword(_ text: String) {
        keyword = text
        library.recordSearchKeyword(text)
        isInputFocused = false
    }

    private func playResult(_ track: Track) {
        library.recordSearchKeyword(keyword)
        isInputFocused = false
        player.playSearchResult(track, in: results)
    }

    private var resultsSection: some View {
        LazyVStack(spacing: 0) {
            HStack {
                Text("共找到 \(results.count) 首 · \(searchChannel.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if let first = results.first {
                        playResult(first)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.appleMusicRed)
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 8)

            ForEach(results) { track in
                let suffix = [track.qualityLabel, track.album, track.duration > 0 ? track.formattedDuration : nil]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                TrackRowView(
                    track: track,
                    isActive: player.currentTrack?.id == track.id,
                    subtitleSuffix: suffix,
                    showDivider: track.id != results.last?.id,
                    horizontalPadding: 0,
                    onTap: {
                        HapticManager.shared.impact(.light)
                        playResult(track)
                    },
                    onAddToPlaylist: { selected in
                        trackForPlaylist = selected
                    }
                )
            }

            if hasMore {
                Button {
                    performSearch(reset: false)
                } label: {
                    HStack(spacing: 8) {
                        if isLoadingMore {
                            ProgressView()
                                .scaleEffect(0.85)
                        }
                        Text(isLoadingMore ? "加载中..." : "加载更多结果")
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .pureGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(isLoadingMore)
                .padding(.top, 6)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("重试") {
                performSearch(reset: results.isEmpty)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .pureGlassCard(cornerRadius: 14, tint: .orange)
    }

    private func performSearch(reset: Bool, delayed: Bool = false) {
        guard reset || !isLoadingMore else { return }
        request?.cancel()
        if reset {
            results = []
            hasMore = false
            isLoadingMore = false
            isSearching = false
            errorMessage = nil
        }
        guard searching else { return }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if reset {
            currentPage = 1
            isSearching = true
        } else {
            errorMessage = nil
            isLoadingMore = true
            currentPage += 1
        }

        let targetPage = currentPage
        let source = sourceManager.activeSource
        let channel = searchChannel

        request = Task {
            do {
                if delayed { try await Task.sleep(for: .milliseconds(320)) }
                try Task.checkCancellation()
                let fetched = try await source.search(keyword: trimmed, page: targetPage, channel: channel)
                try Task.checkCancellation()
                guard searching, channel == searchChannel,
                      trimmed == keyword.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                if reset {
                    results = fetched
                } else {
                    let existingIDs = Set(results.map(\.id))
                    let unique = fetched.filter { !existingIDs.contains($0.id) }
                    results.append(contentsOf: unique)
                }
                hasMore = fetched.count >= 15
                isSearching = false
                isLoadingMore = false
                if reset && fetched.isEmpty {
                    errorMessage = "未搜索到匹配歌曲，请更换关键词重试"
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !reset {
                    currentPage = max(1, currentPage - 1)
                }
                errorMessage = error.localizedDescription
                isSearching = false
                isLoadingMore = false
                HapticManager.shared.notification(.error)
            }
        }
    }
}

private struct FlowTagGrid: View {
    let items: [String]
    let onTap: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private let columns = [
        GridItem(.adaptive(minimum: 92), spacing: 8)
    ]

    var body: some View {
        let chipFill = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)

        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button {
                    HapticManager.shared.selection()
                    onTap(item)
                } label: {
                    Text(item)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.90) : Color.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(chipFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
