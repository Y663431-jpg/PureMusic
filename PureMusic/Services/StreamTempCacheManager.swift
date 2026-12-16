import Foundation
import CryptoKit

/// 在线音频流临时文件预缓存器（Library/Caches/PureMusicStreamTemp）。
/// 专为解决 iOS AVPlayer 对 HTTP 流式 FLAC（酷我 2000kflac 等）seek 兼容性硬伤而设计：
/// - 在线流起播的同时，后台以满速将完整音频下载到本地临时文件（国内酷我直连通常 1~3 秒下完）；
/// - 拖动进度条时，若本地临时文件已就绪则无缝切换为 file:// URL 的 AVPlayerItem 并精准 seek；
/// - 自动执行 LRU 磁盘清理（上限 350 MB / 最多保留 12 首），不占用或干扰用户的离线收藏缓存。
final class StreamTempCacheManager: @unchecked Sendable {
    static let shared = StreamTempCacheManager()

    private static let maxCacheBytes: Int64 = 350 * 1024 * 1024 // 350 MB
    private static let maxCacheFiles: Int = 12
    private static let minValidFileBytes: Int64 = 100 * 1024    // 100 KB

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private let downloadSession: URLSession

    private var activeTask: URLSessionDownloadTask?
    private var activeKey: String?
    private var protectedFileName: String?
    private var pendingCallbacks: [String: [@MainActor (URL?) -> Void]] = [:]

    private var cacheDirectory: URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("PureMusicStreamTemp", isDirectory: true)
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 180
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        self.downloadSession = URLSession(configuration: config)
        ensureDirectory()
    }

    /// 同步查询当前候选流是否已有完整可用的本地临时缓存文件。
    func cachedFileURL(for candidate: AudioStreamCandidate) -> URL? {
        let destination = fileURL(for: candidate)
        guard isValidCachedFile(at: destination, expectedExtension: candidate.fileExtension) else {
            return nil
        }
        touchFile(destination)
        return destination
    }

    /// 后台预缓存指定候选音频流；若已有完整缓存则立即回调，若正在下载同一文件则复用下载任务。
    func prefetch(
        candidate: AudioStreamCandidate,
        onComplete: @escaping @MainActor (URL?) -> Void
    ) {
        ensureDirectory()

        let destination = fileURL(for: candidate)
        let key = cacheKey(for: candidate)

        if isValidCachedFile(at: destination, expectedExtension: candidate.fileExtension) {
            touchFile(destination)
            lock.lock()
            protectedFileName = destination.lastPathComponent
            lock.unlock()
            Task { @MainActor in
                onComplete(destination)
            }
            return
        }

        lock.lock()
        protectedFileName = destination.lastPathComponent

        if activeKey == key, activeTask != nil {
            pendingCallbacks[key, default: []].append(onComplete)
            lock.unlock()
            return
        }

        // 取消上一首尚未完成的预缓存任务，集中带宽给当前正在播放的歌曲
        let oldTask = activeTask
        let oldKey = activeKey
        let oldCallbacks = oldKey.flatMap { pendingCallbacks.removeValue(forKey: $0) } ?? []
        activeTask = nil
        activeKey = key
        pendingCallbacks[key] = [onComplete]
        lock.unlock()

        oldTask?.cancel()
        if !oldCallbacks.isEmpty {
            Task { @MainActor in
                for cb in oldCallbacks { cb(nil) }
            }
        }

        var request = URLRequest(url: candidate.url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (headerKey, headerValue) in candidate.headers {
            request.setValue(headerValue, forHTTPHeaderField: headerKey)
        }

        let expectedExt = candidate.fileExtension.lowercased()
        let task = downloadSession.downloadTask(with: request) { [weak self] tempLocation, response, error in
            guard let self else { return }

            var savedURL: URL?
            if error == nil,
               let tempLocation,
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                let isHTMLOrJSON = contentType.contains("text/html")
                    || contentType.contains("application/json")
                    || contentType.contains("text/plain")

                if !isHTMLOrJSON, self.isValidCachedFile(at: tempLocation, expectedExtension: expectedExt) {
                    let stagingURL = destination.appendingPathExtension("part.\(UUID().uuidString)")
                    do {
                        if self.fileManager.fileExists(atPath: stagingURL.path) {
                            try? self.fileManager.removeItem(at: stagingURL)
                        }
                        try self.fileManager.moveItem(at: tempLocation, to: stagingURL)
                        if self.fileManager.fileExists(atPath: destination.path) {
                            try? self.fileManager.removeItem(at: destination)
                        }
                        try self.fileManager.moveItem(at: stagingURL, to: destination)
                        self.touchFile(destination)
                        savedURL = destination
                        self.enforceLRULimit()
                    } catch {
                        try? self.fileManager.removeItem(at: stagingURL)
                    }
                }
            }

            self.lock.lock()
            let callbacks = self.pendingCallbacks.removeValue(forKey: key) ?? []
            if self.activeKey == key {
                self.activeTask = nil
                self.activeKey = nil
            }
            self.lock.unlock()

            Task { @MainActor in
                for cb in callbacks {
                    cb(savedURL)
                }
            }
        }

        lock.lock()
        if activeKey == key {
            activeTask = task
            lock.unlock()
            task.resume()
        } else {
            lock.unlock()
            task.cancel()
        }
    }

    /// 切歌或停止播放时取消当前正在进行的临时预缓存下载。
    func cancelActivePrefetch() {
        lock.lock()
        let task = activeTask
        let key = activeKey
        activeTask = nil
        activeKey = nil
        let callbacks = key.flatMap { pendingCallbacks.removeValue(forKey: $0) } ?? []
        lock.unlock()

        task?.cancel()
        if !callbacks.isEmpty {
            Task { @MainActor in
                for cb in callbacks { cb(nil) }
            }
        }
    }

    // MARK: - Private Helpers

    private func ensureDirectory() {
        if !fileManager.fileExists(atPath: cacheDirectory.path) {
            try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        }
    }

    private func cacheKey(for candidate: AudioStreamCandidate) -> String {
        let ext = sanitizedExtension(candidate.fileExtension)
        let digest = SHA256.hash(data: Data(candidate.url.absoluteString.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(hex).\(ext)"
    }

    private func fileURL(for candidate: AudioStreamCandidate) -> URL {
        cacheDirectory.appendingPathComponent(cacheKey(for: candidate))
    }

    private func sanitizedExtension(_ raw: String) -> String {
        let lower = raw.lowercased()
        switch lower {
        case "flac", "mp3", "m4a", "wav", "aac":
            return lower
        default:
            return "mp3"
        }
    }

    private func isValidCachedFile(at url: URL, expectedExtension: String) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value >= Self.minValidFileBytes
        else {
            return false
        }

        if expectedExtension.lowercased() == "flac" {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            let header = (try? handle.read(upToCount: 4)) ?? Data()
            guard header.count == 4, String(data: header, encoding: .ascii) == "fLaC" else {
                return false
            }
        }
        return true
    }

    private func touchFile(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func enforceLRULimit() {
        lock.lock()
        let keepName = protectedFileName
        lock.unlock()

        guard let files = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let modified: Date
            let size: Int64
        }

        var entries: [Entry] = []
        var totalBytes: Int64 = 0
        for file in files {
            // 清理意外遗留的 .part 碎片
            if file.lastPathComponent.contains(".part.") {
                try? fileManager.removeItem(at: file)
                continue
            }
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            totalBytes += size
            entries.append(Entry(url: file, modified: modified, size: size))
        }

        // 按修改时间从旧到新排序，优先淘汰最久未用的文件
        entries.sort { $0.modified < $1.modified }

        var remainingCount = entries.count
        for entry in entries {
            guard totalBytes > Self.maxCacheBytes || remainingCount > Self.maxCacheFiles else {
                break
            }
            if entry.url.lastPathComponent == keepName {
                continue
            }
            try? fileManager.removeItem(at: entry.url)
            totalBytes -= entry.size
            remainingCount -= 1
        }
    }
}
