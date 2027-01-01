import SwiftUI
import UIKit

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
    static let appleMusicRed = Color(red: 250.0 / 255.0, green: 45.0 / 255.0, blue: 72.0 / 255.0)
    static let deepSurfaceDark = Color(red: 11.0 / 255.0, green: 11.0 / 255.0, blue: 13.0 / 255.0)

    static func canvasBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.black : Color(.systemGroupedBackground)
    }

    static func detailBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? deepSurfaceDark : Color(.systemBackground)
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

/// Apple Music 风格顶部封面高斯模糊氛围渐变背景（无缝延伸覆盖状态栏与灵动岛，无纯黑硬切线）
struct PlaylistAmbientBackdrop: View {
    let coverURL: URL?
    var fallbackURLs: [URL] = []
    var tintColors: [Color]? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let base = AppTheme.detailBackground(for: colorScheme)
        GeometryReader { geo in
            let headerHeight: CGFloat = 480
            ZStack(alignment: .top) {
                base

                ZStack {
                    if let coverURL {
                        ArtworkView(
                            url: coverURL,
                            cornerRadius: 0,
                            fallbackURLs: fallbackURLs,
                            decodePixelSize: 320,
                            fixedSize: CGSize(width: max(1, geo.size.width), height: headerHeight)
                        )
                        .scaleEffect(1.38)
                        .blur(radius: 62, opaque: false)
                        .saturation(1.35)
                        .opacity(colorScheme == .dark ? 0.44 : 0.28)
                    } else if let tintColors, !tintColors.isEmpty {
                        LinearGradient(
                            colors: tintColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .blur(radius: 56, opaque: false)
                        .opacity(colorScheme == .dark ? 0.44 : 0.26)
                    }

                    LinearGradient(
                        stops: [
                            .init(color: base.opacity(0.14), location: 0.0),
                            .init(color: base.opacity(0.54), location: 0.54),
                            .init(color: base, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(width: geo.size.width, height: headerHeight)
                .clipped()
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Apple Music 风格等宽圆角矩形主操作栏（播放全部 + 随机播放）
struct PlaylistActionButtons: View {
    let onPlayAll: () -> Void
    let onShuffle: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fillColor = colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        HStack(spacing: 12) {
            Button {
                HapticManager.shared.impact(.medium)
                onPlayAll()
            } label: {
                Label("播放全部", systemImage: "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.appleMusicRed)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(fillColor, in: shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)

            Button {
                HapticManager.shared.impact(.light)
                onShuffle()
            } label: {
                Label("随机播放", systemImage: "shuffle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.appleMusicRed)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(fillColor, in: shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
        }
    }
}

/// 隐藏系统大导航栏后保持左侧边缘右滑返回手势生效
private struct InteractivePopEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = nil
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }
    }
}

/// 歌单详情页顶部精致浮层导航栏（左 36×36 返回圆钮 + 右可选 36pt 高度紧凑胶囊操作组，图标 16pt semibold）
struct PlaylistTopBar<Trailing: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let trailing: Trailing

    init(@ViewBuilder trailing: () -> Trailing) {
        self.trailing = trailing()
    }

    var body: some View {
        let surfaceFill = colorScheme == .dark ? Color(white: 0.14).opacity(0.76) : Color(.systemBackground).opacity(0.78)
        let borderColor = colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)

        HStack {
            Button {
                HapticManager.shared.selection()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 36, height: 36)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(surfaceFill)
                        }
                    }
                    .overlay(Circle().strokeBorder(borderColor, lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer()

            trailing
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(InteractivePopEnabler().frame(width: 0, height: 0))
    }
}

extension PlaylistTopBar where Trailing == EmptyView {
    init() {
        self.trailing = EmptyView()
    }
}

/// 顶部右侧 36pt 高度精致胶囊操作组（如「+」收藏与「↓」缓存）
struct PlaylistTopCapsuleGroup<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let surfaceFill = colorScheme == .dark ? Color(white: 0.14).opacity(0.76) : Color(.systemBackground).opacity(0.78)
        let borderColor = colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)

        HStack(spacing: 4) {
            content
        }
        .padding(.horizontal, 5)
        .frame(height: 36)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(surfaceFill)
            }
        }
        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.5))
    }
}

/// 顶部胶囊内单个 16pt semibold 精致图标按钮
struct NavBarCircleButton: View {
    let systemImage: String
    var isActive: Bool = false
    var isLoading: Bool = false
    var accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.72)
                        .tint(.primary)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isActive ? AppTheme.appleMusicRed : Color.primary)
                }
            }
            .frame(width: 34, height: 34)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 屏幕底部柔和渐隐遮罩：覆盖迷你播放条与底部 TabBar 区域及两者缝隙，避免歌曲列表露头或透字发花
struct BottomScrollFadeMask: View {
    var hasMiniPlayer: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let bottomColor = colorScheme == .dark ? Color.black : Color(.systemBackground)
        let maskHeight: CGFloat = hasMiniPlayer ? 188 : 118

        LinearGradient(
            stops: hasMiniPlayer
                ? [
                    .init(color: bottomColor.opacity(0.0), location: 0.0),
                    .init(color: bottomColor.opacity(0.68), location: 0.36),
                    .init(color: bottomColor.opacity(0.95), location: 0.62),
                    .init(color: bottomColor, location: 0.80),
                    .init(color: bottomColor, location: 1.0)
                ]
                : [
                    .init(color: bottomColor.opacity(0.0), location: 0.0),
                    .init(color: bottomColor.opacity(0.78), location: 0.50),
                    .init(color: bottomColor, location: 0.82),
                    .init(color: bottomColor, location: 1.0)
                ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: maskHeight)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

struct TrackRowView: View {
    let track: Track
    let isActive: Bool
    let subtitleSuffix: String?
    let showDivider: Bool
    let horizontalPadding: CGFloat
    let onTap: () -> Void
    let onAddToPlaylist: (Track) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager

    init(
        track: Track,
        isActive: Bool = false,
        subtitleSuffix: String? = nil,
        showDivider: Bool = true,
        horizontalPadding: CGFloat = 18,
        onTap: @escaping () -> Void,
        onAddToPlaylist: @escaping (Track) -> Void
    ) {
        self.track = track
        self.isActive = isActive
        self.subtitleSuffix = subtitleSuffix
        self.showDivider = showDivider
        self.horizontalPadding = horizontalPadding
        self.onTap = onTap
        self.onAddToPlaylist = onAddToPlaylist
    }

    var body: some View {
        let coverSide: CGFloat = 48
        let coverSpacing: CGFloat = 12
        let subtitleColor = colorScheme == .dark ? Color.white.opacity(0.55) : Color.secondary
        let dividerColor = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)

        VStack(spacing: 0) {
            HStack(spacing: coverSpacing) {
                ZStack {
                    ArtworkView(url: track.coverURL, cornerRadius: 7, decodePixelSize: 160)
                        .frame(width: coverSide, height: coverSide)

                    if isActive {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.black.opacity(0.45))
                            .frame(width: coverSide, height: coverSide)
                        Image(systemName: "waveform")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(AppTheme.appleMusicRed)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isActive ? AppTheme.appleMusicRed : Color.primary)
                        .lineLimit(1)

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if cacheManager.isCached(track) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.green)
                        }
                        let detail = subtitleSuffix?.isEmpty == false ? subtitleSuffix : (track.duration > 0 ? track.formattedDuration : nil)
                        Text([track.artist, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(subtitleColor)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let progress = cacheManager.downloadProgress[track.id] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .tint(AppTheme.appleMusicRed)
                        .scaleEffect(0.72)
                        .frame(width: 24, height: 24)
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
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(subtitleColor)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多歌曲操作")
            }
            .padding(.leading, horizontalPadding)
            .padding(.trailing, max(0, horizontalPadding - 10))
            .frame(minHeight: 64)
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }

            if showDivider {
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 0.5)
                    .padding(.leading, horizontalPadding + coverSide + coverSpacing)
                    .padding(.trailing, horizontalPadding)
            }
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
