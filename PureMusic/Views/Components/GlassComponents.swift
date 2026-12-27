import SwiftUI

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case oledBlack
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oledBlack: return "纯黑 OLED"
        case .system: return "跟随系统"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .oledBlack: return .dark
        case .system: return nil
        }
    }
}

enum AppTheme {
    static func canvasBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.black : Color(.systemGroupedBackground)
    }

    static func subtleBorder(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }
}

struct PureGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                content
                    .glassEffect(
                        interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                        in: shape
                    )
            } else {
                content
                    .glassEffect(
                        interactive ? .regular.interactive() : .regular,
                        in: shape
                    )
            }
        } else {
            fallbackSurface(content)
        }
        #else
        fallbackSurface(content)
        #endif
    }

    @ViewBuilder
    private func fallbackSurface(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(0.22))
                    } else if colorScheme == .dark {
                        shape.fill(Color.white.opacity(0.04))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(AppTheme.subtleBorder(for: colorScheme), lineWidth: 0.7)
            }
            .clipShape(shape)
    }
}

extension View {
    func pureGlassCard(
        cornerRadius: CGFloat = 18,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(
            PureGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tint: tint,
                interactive: interactive
            )
        )
    }

    func pureGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(
            PureGlassSurfaceModifier(
                shape: Capsule(),
                tint: tint,
                interactive: interactive
            )
        )
    }

    func pureGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(
            PureGlassSurfaceModifier(
                shape: Circle(),
                tint: tint,
                interactive: interactive
            )
        )
    }
}

struct PureGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

struct TrackRowView: View {
    let track: Track
    let isActive: Bool
    let subtitleSuffix: String?
    let onTap: () -> Void
    let onAddToPlaylist: (Track) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager

    init(
        track: Track,
        isActive: Bool = false,
        subtitleSuffix: String? = nil,
        onTap: @escaping () -> Void,
        onAddToPlaylist: @escaping (Track) -> Void
    ) {
        self.track = track
        self.isActive = isActive
        self.subtitleSuffix = subtitleSuffix
        self.onTap = onTap
        self.onAddToPlaylist = onAddToPlaylist
    }

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 12) {
            ZStack {
                ArtworkView(url: track.coverURL, cornerRadius: 10, decodePixelSize: 160)
                    .frame(width: 50, height: 50)

                if isActive {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 50, height: 50)
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                    .lineLimit(1)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if cacheManager.isCached(track) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    let detail = subtitleSuffix?.isEmpty == false ? subtitleSuffix : (track.duration > 0 ? track.formattedDuration : nil)
                    Text([track.artist, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let progress = cacheManager.downloadProgress[track.id] {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .tint(.accentColor)
                    .scaleEffect(0.75)
                    .frame(width: 28, height: 28)
            }

            Menu {
                Button {
                    library.toggleFavorite(track)
                } label: {
                    Label(
                        library.isFavorite(track) ? "取消收藏" : "添加到我喜欢",
                        systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
                    )
                }

                Button {
                    onAddToPlaylist(track)
                } label: {
                    Label("添加到歌单", systemImage: "text.badge.plus")
                }

                Button {
                    AudioPlayerManager.shared.appendToQueue(track)
                } label: {
                    Label("加入播放队列", systemImage: "list.bullet.indent")
                }

                Divider()

                if cacheManager.isCached(track) {
                    Button(role: .destructive) {
                        cacheManager.deleteCache(for: track)
                    } label: {
                        Label("删除本地缓存", systemImage: "trash")
                    }
                } else if cacheManager.isDownloading(track) {
                    Button(role: .destructive) {
                        cacheManager.cancelDownload(trackID: track.id)
                    } label: {
                        Label("取消缓存", systemImage: "xmark.circle")
                    }
                } else {
                    Button {
                        cacheManager.download(track: track)
                    } label: {
                        Label("一键下载缓存", systemImage: "arrow.down.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多歌曲操作")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color(.secondarySystemGroupedBackground),
            in: rowShape
        )
        .overlay {
            rowShape.strokeBorder(AppTheme.subtleBorder(for: colorScheme), lineWidth: 0.5)
        }
        .contentShape(rowShape)
        .onTapGesture {
            onTap()
        }
    }
}

struct AddToPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: LibraryStore
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 10) {
                            TextField("输入新歌单名称", text: $newPlaylistName)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .pureGlassCard(cornerRadius: 12)

                            Button("新建并加入") {
                                let created = library.createPlaylist(name: newPlaylistName)
                                library.addTrack(track, to: created.id)
                                dismiss()
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .pureGlassCapsule(tint: .accentColor, interactive: true)
                            .foregroundStyle(.white)
                        }

                        if library.playlists.isEmpty {
                            ContentUnavailableView(
                                "暂无自建歌单",
                                systemImage: "music.note.list",
                                description: Text("在上方输入名称即可创建一个新歌单")
                            )
                            .padding(.top, 32)
                        } else {
                            VStack(spacing: 10) {
                                ForEach(library.playlists) { playlist in
                                    Button {
                                        library.addTrack(track, to: playlist.id)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkView(url: playlist.tracks.first?.coverURL, cornerRadius: 10)
                                                .frame(width: 44, height: 44)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(playlist.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text("\(playlist.tracks.count) 首歌曲")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if playlist.tracks.contains(where: { $0.id == track.id }) {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.green)
                                            } else {
                                                Image(systemName: "plus.circle")
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(12)
                                        .pureGlassCard(cornerRadius: 14, interactive: true)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
