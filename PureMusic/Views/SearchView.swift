import SwiftUI

struct SearchView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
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

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        RadioCard(showFullPlayer: $showFullPlayer)
                        searchBar
                        channelBar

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

    private var channelBar: some View {
        Picker("搜索渠道", selection: $searchChannel) {
            ForEach(SearchChannel.allCases) { channel in
                Text(channel.title).tag(channel)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: searchChannel) { _, _ in
            HapticManager.shared.selection()
            if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !results.isEmpty {
                performSearch(reset: true)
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
                    Text("国内免代理直连 · 首选：\(sourceManager.preferredQuality.title)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("酷我无损 FLAC / 320K 主备双线 + 网易云 320K 自动故障转移")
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
                Text("推荐搜索")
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
                Text("共找到 \(results.count) 首 · \(searchChannel.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if let first = results.first {
                        player.playSearchResult(first, in: results)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 4)

            ForEach(results) { track in
                let suffix = [track.qualityLabel, track.album, track.duration > 0 ? track.formattedDuration : nil]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                TrackRowView(
                    track: track,
                    isActive: player.currentTrack?.id == track.id,
                    subtitleSuffix: suffix,
                    onTap: {
                        HapticManager.shared.impact(.light)
                        player.playSearchResult(track, in: results)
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
        let channel = searchChannel

        Task {
            do {
                let fetched = try await source.search(keyword: trimmed, page: targetPage, channel: channel)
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
        GridItem(.adaptive(minimum: 92), spacing: 8)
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
