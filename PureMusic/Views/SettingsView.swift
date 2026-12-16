import SwiftUI
import UniformTypeIdentifiers
import UIKit
import CoreImage.CIFilterBuiltins

struct SettingsView: View {
    @Binding var showFullPlayer: Bool

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var sourceManager: AudioSourceManager
    @EnvironmentObject private var biliAuth: BilibiliAuthStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cacheManager: AudioCacheManager
    @EnvironmentObject private var haptics: HapticManager

    @AppStorage("puremusic.appearanceMode") private var appearanceRaw: String = AppAppearanceMode.oledBlack.rawValue

    @State private var biliStatusText = "检测中..."
    @State private var isRefreshingCredentials = false
    @State private var showQRLoginSheet = false
    @State private var showManualCookieSheet = false
    @State private var manualCookieInput = ""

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

                        bilibiliAccountSection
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
            .sheet(isPresented: $showQRLoginSheet) {
                BilibiliQRLoginSheet { message in
                    feedbackMessage = message
                    Task {
                        biliStatusText = await sourceManager.bilibiliSource.credentialStatus()
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showManualCookieSheet) {
                ManualCookieSheet(cookieInput: $manualCookieInput) { message in
                    feedbackMessage = message
                    Task {
                        biliStatusText = await sourceManager.bilibiliSource.credentialStatus()
                    }
                }
                .presentationDetents([.medium])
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

    private var bilibiliAccountSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("B站高音质登录（解锁 192K / Hi-Res）", icon: "person.crop.circle.badge.checkmark")

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: biliAuth.isLoggedIn ? "checkmark.seal.fill" : "person.crop.circle")
                        .font(.title3)
                        .foregroundStyle(biliAuth.isLoggedIn ? .green : .secondary)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(biliAuth.profile?.username ?? (biliAuth.isLoggedIn ? "已保存 B 站登录态" : "未登录 B 站账号"))
                            .font(.subheadline.weight(.semibold))
                        Text(biliAuth.authStatusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                PureGlassContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            HapticManager.shared.impact(.light)
                            showQRLoginSheet = true
                        } label: {
                            Label("B站扫码登录", systemImage: "qrcode.viewfinder")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .pureGlassCapsule(tint: .accentColor, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            HapticManager.shared.impact(.light)
                            manualCookieInput = ""
                            showManualCookieSheet = true
                        } label: {
                            Label("粘贴 SESSDATA", systemImage: "key.fill")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .pureGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if biliAuth.isLoggedIn {
                    Button {
                        biliAuth.logout()
                        feedbackMessage = "已退出 B 站账号并清除本地 Keychain 登录凭证"
                    } label: {
                        Label("退出当前 B 站账号", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .pureGlassCapsule(tint: .red, interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                Text("登录凭证仅保存在本机 iOS Keychain 中，用于请求 B 站 192K AAC、杜比音频与大会员 Hi-Res FLAC 无损流，不会上传任何第三方服务器。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .pureGlassCard(cornerRadius: 20)
        }
    }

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

                Text("关闭时默认使用内置 Bilibili 高码率音源（fnval=4048）。启用自定义源后将依次请求 /search?keyword=&page= 与 /stream?id=。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Bilibili 凭证与 WBI 签名状态")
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
                infoRow(title: "版本", value: "1.1.0 (高码率增强版)")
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
                feedbackMessage = "Bilibili 凭证与 WBI 签名密钥已刷新"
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

// MARK: - B站官方扫码登录弹窗

private struct BilibiliQRLoginSheet: View {
    let onComplete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var biliAuth: BilibiliAuthStore

    @State private var qrSession: BilibiliQRCodeSession?
    @State private var qrImage: UIImage?
    @State private var statusText = "正在生成 B 站登录二维码..."
    @State private var isExpired = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 20) {
                    Text("请使用另一台设备上的哔哩哔哩 App 扫码，或截图保存到相册后在 B 站扫一扫选择相册图片登录")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.70))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)

                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 220, height: 220)

                        if let qrImage {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 192, height: 192)
                                .opacity(isExpired ? 0.2 : 1.0)
                        } else {
                            ProgressView()
                                .tint(.black)
                        }

                        if isExpired {
                            Button("二维码已过期，点击刷新") {
                                startQRFlow()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.85)))
                        }
                    }

                    Text(statusText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Button {
                            startQRFlow()
                        } label: {
                            Label("刷新二维码", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .pureGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        if let url = qrSession?.url {
                            Button {
                                UIPasteboard.general.string = url
                                statusText = "已复制登录链接，可在浏览器或 B 站内打开确认"
                                HapticManager.shared.notification(.success)
                            } label: {
                                Label("复制登录链接", systemImage: "link")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .pureGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()
                }
                .padding(.top, 20)
            }
            .navigationTitle("B站扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        pollTask?.cancel()
                        dismiss()
                    }
                    .foregroundStyle(.white)
                }
            }
            .onAppear {
                startQRFlow()
            }
            .onDisappear {
                pollTask?.cancel()
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private func startQRFlow() {
        pollTask?.cancel()
        isExpired = false
        qrImage = nil
        statusText = "正在生成 B 站登录二维码..."

        pollTask = Task {
            do {
                let session = try await biliAuth.generateQRCode()
                guard !Task.isCancelled else { return }
                qrSession = session
                qrImage = Self.makeQRCodeImage(from: session.url)
                statusText = "等待扫码..."

                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }

                    let state = await biliAuth.pollQRCode(qrcodeKey: session.qrcodeKey)
                    switch state {
                    case .waitingScan:
                        statusText = "等待扫码..."
                    case .scannedPendingConfirm:
                        statusText = "已扫码，请在手机 B 站上点击「确认登录」"
                    case .expired:
                        isExpired = true
                        statusText = "二维码已过期，请点击刷新"
                        return
                    case .success(let cookieHeader):
                        statusText = "登录成功，正在保存并同步账户信息..."
                        await biliAuth.saveLoggedInCookieHeader(cookieHeader)
                        HapticManager.shared.notification(.success)
                        let msg = biliAuth.authStatusText
                        onComplete("B站扫码登录成功：\(msg)")
                        dismiss()
                        return
                    case .failed(let reason):
                        statusText = "轮询异常：\(reason)"
                    }
                }
            } catch {
                statusText = "生成二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private static func makeQRCodeImage(from text: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - 手动粘贴 SESSDATA / Cookie 弹窗

private struct ManualCookieSheet: View {
    @Binding var cookieInput: String
    let onComplete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var biliAuth: BilibiliAuthStore
    @State private var isSaving = false
    @State private var errorHint: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(alignment: .leading, spacing: 14) {
                    Text("可直接粘贴浏览器中的 SESSDATA 值，或整段 Cookie（会自动安全提取 SESSDATA / bili_jct / DedeUserID 存入本机 Keychain）。")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))

                    TextEditor(text: $cookieInput)
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(.white)
                        .font(.caption.monospaced())
                        .padding(10)
                        .frame(height: 130)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if let errorHint {
                        Text(errorHint)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 10) {
                        Button {
                            if let clip = UIPasteboard.general.string {
                                cookieInput = clip
                            }
                        } label: {
                            Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .pureGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            saveCookie()
                        } label: {
                            Group {
                                if isSaving {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Label("保存并验证", systemImage: "checkmark.shield.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .pureGlassCapsule(tint: .accentColor, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                    }

                    Spacer()
                }
                .padding()
            }
            .navigationTitle("粘贴 SESSDATA / Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private func saveCookie() {
        isSaving = true
        errorHint = nil
        Task {
            let result = await biliAuth.saveManualCookieInput(cookieInput)
            isSaving = false
            switch result {
            case .success(let message):
                HapticManager.shared.notification(.success)
                onComplete(message)
                dismiss()
            case .failure(let error):
                errorHint = error.localizedDescription
                HapticManager.shared.notification(.error)
            }
        }
    }
}
