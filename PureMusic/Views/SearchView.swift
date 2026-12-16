import SwiftUI

struct SearchView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sourceManager: AudioSourceManager

    @State private var keyword = ""
    @State private var searchScope: SearchScope = .songs
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var trackForPlaylist: Track?
    @FocusState private var isInputFocused: Bool

    private let hotKeywords = [
        "周杰伦", "林俊杰", "陈奕迅", "邓紫棋",
        "Taylor Swift", "The Weeknd", "YOASOBI", "City Pop"
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        searchBar
                        scopeBar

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

                TextField("搜索歌曲、歌手或专辑", text: $keyword)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .focused($isInputFocused)
                    .onSubmit {
                        performSearch()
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
                    performSearch()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .pureGlassCapsule(tint: .accentColor, interactive: true)
            }
        }
    }

    private var scopeBar: some View {
        Picker("搜索范围", selection: $searchScope) {
            ForEach(SearchScope.allCases) { scope in
                Text(scope.title).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: searchScope) { _, _ in
            HapticManager.shared.selection()
            if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !results.isEmpty {
                performSearch()
            }
        }
    }

    private var discoverySection: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前音源：\(sourceManager.activeSource.name)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("直连官方纯音轨与 1080px 专辑封面 · 自动优选 256K / 128K M4A 母带")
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
                        performSearch()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("推荐搜索")
                    .font(.headline)

                FlowTagGrid(items: hotKeywords) { item in
                    keyword = item
                    isInputFocused = false
                    performSearch()
                }
            }
        }
        .padding(.top, 4)
    }

    private var resultsSection: some View {
        LazyVStack(spacing: 10) {
            HStack {
                Text("共找到 \(results.count) 首 · \(searchScope.title)")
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
                let suffix = [track.album, track.duration > 0 ? track.formattedDuration : nil]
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
                performSearch()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .pureGlassCard(cornerRadius: 14, tint: .orange)
    }

    private func performSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isSearching = true
        errorMessage = nil
        library.recordSearchKeyword(trimmed)

        let source = sourceManager.activeSource
        let scope = searchScope

        Task {
            do {
                let fetched = try await source.search(keyword: trimmed, page: 1, scope: scope)
                results = fetched
                isSearching = false
                if fetched.isEmpty {
                    errorMessage = "未搜索到匹配歌曲，请更换关键词或检查网络代理"
                }
            } catch {
                errorMessage = error.localizedDescription
                isSearching = false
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
