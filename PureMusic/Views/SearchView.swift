import SwiftUI

struct SearchView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sourceManager: AudioSourceManager
    @EnvironmentObject private var biliAuth: BilibiliAuthStore

    @State private var keyword = ""
    @State private var searchPreference: SearchPreference = .highQualityMusic
    @State private var results: [Track] = []
    @State private var currentPage = 1
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasMore = false
    @State private var errorMessage: String?
    @State private var trackForPlaylist: Track?
    @FocusState private var isInputFocused: Bool

    private let hotKeywords = [
        "周杰伦 无损", "林俊杰 Hi-Res", "陈奕迅", "邓紫棋",
        "毛不易", "告五人", "纯音乐 钢琴", "City Pop"
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        searchBar
                        preferenceBar

                        if let errorMessage {
                            errorBanner(errorMessage)
                        }

                        if isSearching && results.isEmpty {
                            VStack(spacing: 12) {
                                ProgressView()
                                    .tint(.accentColor)
                                Text("正在从 \(sourceManager.activeSource.name) 检索...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 64)
                        } else if results.isEmpty {
                            discoverySection
                        } else {
                            resultsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
            .sheet(item: $trackForPlaylist) { track in
                AddToPlaylistSheet(track: track)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("搜索歌曲、歌手或关键词", text: $keyword)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .focused($isInputFocused)
                    .onSubmit {
                        performSearch(reset: true)
                    }

                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        results = []
                        errorMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .pureGlassCapsule(interactive: false)

            if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("搜索") {
                    isInputFocused = false
                    performSearch(reset: true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .pureGlassCapsule(tint: .accentColor, interactive: true)
            }
        }
    }

    private var preferenceBar: some View {
        HStack(spacing: 10) {
            Picker("搜索偏好", selection: $searchPreference) {
                ForEach(SearchPreference.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: searchPreference) { _, _ in
                HapticManager.shared.selection()
                if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !results.isEmpty {
                    performSearch(reset: true)
                }
            }
        }
    }

    private var discoverySection: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Image(systemName: biliAuth.isLoggedIn ? "checkmark.seal.fill" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(biliAuth.isLoggedIn ? .green : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前音源：\(sourceManager.activeSource.name)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(biliAuth.isLoggedIn ? "已携登录态 · 优先匹配 Hi-Res / 192K 高码率" : "匿名模式 · 去「设置」登录 B 站可解锁 192K / Hi-Res 无损")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .pureGlassCard(cornerRadius: 14)

            if !library.searchHistory.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("最近搜索")
                            .font(.headline)
                        Spacer()
                        Button("清空") {
                            library.clearSearchHistory()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    FlowTagGrid(items: library.searchHistory) { item in
                        keyword = item
                        isInputFocused = false
                        performSearch(reset: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("推荐关键词")
                    .font(.headline)

                FlowTagGrid(items: hotKeywords) { item in
                    keyword = item
                    isInputFocused = false
                    performSearch(reset: true)
                }
            }
        }
        .padding(.top, 4)
    }

    private var resultsSection: some View {
        LazyVStack(spacing: 10) {
            HStack {
                Text("共找到 \(results.count) 条 · \(searchPreference.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if let first = results.first {
                        player.play(track: first, in: results)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 4)

            ForEach(results) { track in
                let suffix = [track.formattedDuration, track.formattedPlayCount]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                TrackRowView(
                    track: track,
                    isActive: player.currentTrack?.id == track.id,
                    subtitleSuffix: suffix,
                    onTap: {
                        HapticManager.shared.impact(.light)
                        player.play(track: track, in: results)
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
                performSearch(reset: true)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .pureGlassCard(cornerRadius: 14, tint: .orange)
    }

    private func performSearch(reset: Bool) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if reset {
            currentPage = 1
            isSearching = true
            errorMessage = nil
            library.recordSearchKeyword(trimmed)
        } else {
            guard !isLoadingMore else { return }
            isLoadingMore = true
            currentPage += 1
        }

        let targetPage = currentPage
        let source = sourceManager.activeSource
        let pref = searchPreference

        Task {
            do {
                let fetched = try await source.search(keyword: trimmed, page: targetPage, preference: pref)
                if reset {
                    results = fetched
                } else {
                    let existingIDs = Set(results.map(\.id))
                    let unique = fetched.filter { !existingIDs.contains($0.id) }
                    results.append(contentsOf: unique)
                }
                hasMore = fetched.count >= 10
                isSearching = false
                isLoadingMore = false
            } catch {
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

    private let columns = [
        GridItem(.adaptive(minimum: 84), spacing: 8)
    ]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button {
                    HapticManager.shared.selection()
                    onTap(item)
                } label: {
                    Text(item)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .pureGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
