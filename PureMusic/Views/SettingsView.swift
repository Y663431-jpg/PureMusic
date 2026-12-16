import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct SettingsView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var sourceManager: AudioSourceManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager
    @EnvironmentObject private var haptics: HapticManager

    @AppStorage("puremusic.appearanceMode") private var appearanceRaw: String = AppAppearanceMode.oledBlack.rawValue

    @State private var biliStatusText = "检测中..."
    @State private var isRefreshingCredentials = false
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: LibraryBackupDocument?
    @State private var feedbackMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.canvasBackground(for: colorScheme).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        if let feedbackMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(feedbackMessage)
                                    .font(.caption)
                                Spacer()
                                Button {
                                    self.feedbackMessage = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(12)
                            .pureGlassCard(cornerRadius: 14)
                        }

                        audioSourceSection
                        backupSection
                        experienceSection
                        aboutSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .withMiniPlayerBar(showFullPlayer: $showFullPlayer)
            .task {
                biliStatusText = await sourceManager.bilibiliSource.credentialStatus()
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "PureMusic-Backup"
            ) { result in
                switch result {
                case .success:
                    feedbackMessage = "已导出歌单备份文件 PureMusic-Backup.json"
                    HapticManager.shared.notification(.success)
                case .failure(let error):
                    feedbackMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
        }
    }

    // MARK: - Sections

    private var audioSourceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("音源与接口扩展", icon: "waveform.path.ecg")

            VStack(alignment: .leading, spacing: 12) {
                Toggle("启用自定义音源 API", isOn: $sourceManager.useCustomAPI)
                    .tint(.accentColor)

                VStack(alignment: .leading, spacing: 6) {
                    Text("自定义音源 API 地址")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("https://your-music-api.example.com", text: $sourceManager.customAPIBaseURL)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Text("关闭时默认使用内置 Bilibili 公开音频流源。启用自定义源后将依次请求 /search?keyword=&page= 与 /stream?id=。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Bilibili 匿名 Cookie 与 WBI 签名")
                            .font(.subheadline.weight(.medium))
                        Text(biliStatusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        refreshBilibiliCredentials()
                    } label: {
                        if isRefreshingCredentials {
                            ProgressView()
                                .scaleEffect(0.8)
                                .frame(width: 64, height: 30)
                        } else {
                            Text("刷新凭证")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .pureGlassCapsule(interactive: true)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isRefreshingCredentials)
                }
            }
            .padding(14)
            .pureGlassCard(cornerRadius: 20)
        }
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("歌单备份与恢复 (JSON)", icon: "externaldrive.badge.icloud")

            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        exportJSONFile()
                    } label: {
                        Label("导出 JSON 文件", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .pureGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showImporter = true
                    } label: {
                        Label("导入 JSON 文件", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .pureGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    Button {
                        copyJSONToClipboard()
                    } label: {
                        Label("复制备份到剪贴板", systemImage: "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .pureGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)

                    Button {
                        importJSONFromClipboard()
                    } label: {
                        Label("从剪贴板导入", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .pureGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                Text("当前包含 \(library.favorites.count) 首收藏、\(library.playlists.count) 个自建歌单；导入时自动合并去重。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .pureGlassCard(cornerRadius: 20)
        }
    }

    private var experienceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("外观与交互", icon: "sparkles")

            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("界面外观")
                        .font(.subheadline.weight(.medium))

                    Picker("界面外观", selection: $appearanceRaw) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Divider()

                Toggle("触感反馈（Taptic Engine）", isOn: $haptics.isEnabled)
                    .tint(.accentColor)
            }
            .padding(14)
            .pureGlassCard(cornerRadius: 20)
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("关于 PureMusic", icon: "music.quarternote.3")

            VStack(spacing: 10) {
                infoRow(title: "本地音频缓存", value: "\(cacheManager.cachedTracks.count) 首 · \(cacheManager.formattedTotalSize)")
                Divider()
                infoRow(title: "歌词匹配引擎", value: "LRCLIB (lrclib.net)")
                Divider()
                infoRow(title: "版本", value: "1.0.0 (个人私用版)")
            }
            .padding(14)
            .pureGlassCard(cornerRadius: 20)
        }
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions

    private func refreshBilibiliCredentials() {
        isRefreshingCredentials = true
        Task {
            do {
                try await sourceManager.bilibiliSource.refreshCredentials()
                biliStatusText = await sourceManager.bilibiliSource.credentialStatus()
                feedbackMessage = "Bilibili 匿名 Cookie 与 WBI 签名密钥已刷新"
                HapticManager.shared.notification(.success)
            } catch {
                feedbackMessage = "刷新凭证失败：\(error.localizedDescription)"
                HapticManager.shared.notification(.error)
            }
            isRefreshingCredentials = false
        }
    }

    private func exportJSONFile() {
        do {
            exportDocument = try library.makeBackupDocument()
            showExporter = true
        } catch {
            feedbackMessage = "生成备份失败：\(error.localizedDescription)"
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                feedbackMessage = try library.importBackupJSON(from: data, replaceExisting: false)
            } catch {
                feedbackMessage = "导入失败：\(error.localizedDescription)"
                HapticManager.shared.notification(.error)
            }
        case .failure(let error):
            feedbackMessage = "文件读取失败：\(error.localizedDescription)"
        }
    }

    private func copyJSONToClipboard() {
        do {
            let json = try library.exportBackupJSONString()
            UIPasteboard.general.string = json
            feedbackMessage = "已将歌单备份 JSON 复制到剪贴板"
            HapticManager.shared.notification(.success)
        } catch {
            feedbackMessage = "复制失败：\(error.localizedDescription)"
        }
    }

    private func importJSONFromClipboard() {
        guard let text = UIPasteboard.general.string,
              let data = text.data(using: .utf8)
        else {
            feedbackMessage = "剪贴板中未找到有效的 JSON 内容"
            return
        }
        do {
            feedbackMessage = try library.importBackupJSON(from: data, replaceExisting: false)
        } catch {
            feedbackMessage = "剪贴板 JSON 解析失败：\(error.localizedDescription)"
            HapticManager.shared.notification(.error)
        }
    }
}
