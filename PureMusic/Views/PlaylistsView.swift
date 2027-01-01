import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    @EnvironmentObject private var cache: AudioCacheManager

    @State private var showCreateAlert = false
    @State private var newPlaylistName = ""
    @State private var renamingPlaylist: Playlist?
    @State private var renameText = ""

    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: LibraryBackupDocument?
    @State private var toastMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let toastMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text(toastMessage)
                                    .font(.caption)
                                Spacer()
                                Button {
                                    self.toastMessage = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(12)
                            .pureGlassCard(cornerRadius: 14)
                        }

                        // 顶部双快捷卡片：我喜欢的音乐 & 最近播放
                        HStack(spacing: 12) {
                            NavigationLink {
                                CollectionDetailView(
                                    title: "我喜欢的音乐",
                                    icon: "heart.fill",
                                    tracks: library.favorites,
                                    onRemove: { track in
                                        library.toggleFavorite(track)
                                    },
                                    showFullPlayer: $showFullPlayer
                                )
                            } label: {
                                quickCard(
                                    title: "我喜欢的音乐",
                                    count: library.favorites.count,
                                    icon: "heart.fill",
                                    tint: .pink
                                )
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                CollectionDetailView(
                                    title: "最近播放",
                                    icon: "clock.fill",
                                    tracks: library.recentTracks,
                                    onRemove: nil,
                                    showFullPlayer: $showFullPlayer
                                )
                            } label: {
                                quickCard(
                                    title: "最近播放",
                                    count: library.recentTracks.count,
                                    icon: "clock.arrow.circlepath",
                                    tint: .blue
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        NavigationLink {
                            CacheView(showFullPlayer: $showFullPlayer)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.title2).foregroundStyle(.green)
                                Text("离线缓存").font(.headline)
                                Spacer()
                                Text("\(cache.cachedTracks.count) 首 · \(cache.formattedTotalSize)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(16)
                            .pureGlassCard(cornerRadius: 18, interactive: true)
                        }
                        .buttonStyle(.plain)

                        // 自建歌单区块
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("自建歌单")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    newPlaylistName = ""
                                    showCreateAlert = true
                                } label: {
                                    Label("新建", systemImage: "plus")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .pureGlassCapsule(interactive: true)
                                }
                                .buttonStyle(.plain)
                            }

                            if library.playlists.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 30))
                                        .foregroundStyle(.secondary)
                                    Text("还没有自建歌单")
                                        .font(.subheadline.weight(.medium))
                                    Text("点击右上角「新建」创建歌单，或导入 JSON 备份恢复歌单。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 36)
                                .padding(.horizontal, 16)
                                .pureGlassCard(cornerRadius: 20)
                            } else {
                                LazyVStack(spacing: 10) {
                                    ForEach(library.playlists) { playlist in
                                        NavigationLink {
                                            CollectionDetailView(
                                                title: playlist.name,
                                                icon: "music.note.list",
                                                tracks: currentTracks(for: playlist.id),
                                                onRemove: { track in
                                                    library.removeTrack(track.id, from: playlist.id)
                                                },
                                                showFullPlayer: $showFullPlayer
                                            )
                                        } label: {
                                            playlistRow(playlist)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
            }
            .navigationTitle("音乐库")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            newPlaylistName = ""
                            showCreateAlert = true
                        } label: {
                            Label("新建歌单", systemImage: "plus.circle")
                        }

                        Divider()

                        Button {
                            prepareExport()
                        } label: {
                            Label("导出歌单备份 (JSON)", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            showImporter = true
                        } label: {
                            Label("导入歌单备份 (JSON)", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
            .alert("新建歌单", isPresented: $showCreateAlert) {
                TextField("请输入歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    library.createPlaylist(name: newPlaylistName)
                }
            }
            .alert("重命名歌单", isPresented: Binding(
                get: { renamingPlaylist != nil },
                set: { if !$0 { renamingPlaylist = nil } }
            )) {
                TextField("新名称", text: $renameText)
                Button("取消", role: .cancel) { renamingPlaylist = nil }
                Button("保存") {
                    if let target = renamingPlaylist {
                        library.renamePlaylist(target.id, newName: renameText)
                    }
                    renamingPlaylist = nil
                }
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "PureMusic-Backup"
            ) { result in
                switch result {
                case .success:
                    toastMessage = "歌单 JSON 备份导出成功"
                    HapticManager.shared.notification(.success)
                case .failure(let error):
                    toastMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
        }
    }

    private func currentTracks(for playlistID: UUID) -> [Track] {
        library.playlists.first(where: { $0.id == playlistID })?.tracks ?? []
    }

    private func quickCard(title: String, count: Int, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .pureGlassCircle(tint: tint, interactive: false)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(count) 首歌曲")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .pureGlassCard(cornerRadius: 20, interactive: true)
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: playlist.tracks.first?.coverURL, cornerRadius: 12)
                .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(playlist.tracks.count) 首歌曲")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Menu {
                if !playlist.tracks.isEmpty {
                    Button {
                        player.playQueue(playlist.tracks)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                    }
                }
                Button {
                    renamingPlaylist = playlist
                    renameText = playlist.name
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    library.deletePlaylist(playlist.id)
                } label: {
                    Label("删除歌单", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(12)
        .pureGlassCard(cornerRadius: 16, interactive: false)
    }

    private func prepareExport() {
        do {
            exportDocument = try library.makeBackupDocument()
            showExporter = true
        } catch {
            toastMessage = "生成备份失败：\(error.localizedDescription)"
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                toastMessage = try library.importBackupJSON(from: data, replaceExisting: false)
            } catch {
                toastMessage = "导入失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            toastMessage = "选择文件失败：\(error.localizedDescription)"
        }
    }
}

struct CollectionDetailView: View {
    let title: String
    let icon: String
    let tracks: [Track]
    let onRemove: ((Track) -> Void)?
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var trackForPlaylist: Track?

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
                            cornerRadius: 14,
                            fallbackURLs: Array(coverURLs.dropFirst().prefix(3)),
                            decodePixelSize: 520,
                            fixedSize: CGSize(width: 216, height: 216)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 12)
                        .padding(.top, 14)

                        VStack(spacing: 5) {
                            Text(title)
                                .font(.system(size: 24, weight: .bold))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                            Text("共 \(tracks.count) 首曲目")
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary)
                        }
                        .padding(.top, 4)

                        if !tracks.isEmpty {
                            PlaylistActionButtons(
                                onPlayAll: {
                                    player.playQueue(tracks)
                                },
                                onShuffle: {
                                    let shuffled = tracks.shuffled()
                                    if let first = shuffled.first {
                                        player.play(track: first, in: shuffled)
                                    }
                                }
                            )
                            .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)

                    if tracks.isEmpty {
                        ContentUnavailableView(
                            "暂无歌曲",
                            systemImage: icon,
                            description: Text("去「主页」发现音乐并添加到这里吧")
                        )
                        .padding(.top, 40)
                    } else {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 0.5)
                            .padding(.horizontal, 18)

                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                HStack(spacing: 0) {
                                    TrackRowView(
                                        track: track,
                                        isActive: player.currentTrack?.id == track.id,
                                        showDivider: track.id != tracks.last?.id,
                                        horizontalPadding: 18,
                                        onTap: {
                                            HapticManager.shared.impact(.light)
                                            player.play(track: track, in: tracks)
                                        },
                                        onAddToPlaylist: { selected in
                                            trackForPlaylist = selected
                                        }
                                    )

                                    if let onRemove {
                                        Button(role: .destructive) {
                                            onRemove(track)
                                        } label: {
                                            Image(systemName: "minus.circle.fill")
                                                .font(.system(size: 19))
                                                .foregroundStyle(AppTheme.appleMusicRed.opacity(0.9))
                                                .frame(width: 40, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.trailing, 8)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 112)
            }

            BottomScrollFadeMask()
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
        .sheet(item: $trackForPlaylist) { track in
            AddToPlaylistSheet(track: track)
                .presentationDetents([.medium, .large])
        }
    }
}
