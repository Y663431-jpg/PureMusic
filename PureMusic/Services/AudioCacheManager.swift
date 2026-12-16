import Foundation
import Combine

@MainActor
final class AudioCacheManager: ObservableObject {
    static let shared = AudioCacheManager()

    @Published private(set) var cachedTracks: [Track] = []
    @Published private(set) var downloadProgress: [String: Double] = [:]
    @Published private(set) var totalCacheSizeBytes: Int64 = 0
    @Published var lastErrorMessage: String?

    private let fileManager = FileManager.default
    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var taskDelegates: [String: DownloadProgressRelay] = [:]
    private var cachedIndex: [String: Track] = [:]

    private static let supportedExtensions = ["flac", "mp3", "m4a", "wav"]

    var cacheDirectoryURL: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("AudioCache", isDirectory: true)
    }

    private var indexFileURL: URL {
        cacheDirectoryURL.appendingPathComponent("cache_index.json")
    }

    private init() {
        ensureCacheDirectory()
        loadCacheIndex()
        recalculateCacheSize()
    }

    func localFileURL(for track: Track) -> URL? {
        for ext in Self.supportedExtensions {
            let target = fileURL(forTrackID: track.id, ext: ext)
            if fileManager.fileExists(atPath: target.path) {
                return target
            }
        }
        return nil
    }

    func cachedQualityLabel(for track: Track) -> String? {
        cachedIndex[track.id]?.qualityLabel
    }

    func isCached(_ track: Track) -> Bool {
        localFileURL(for: track) != nil
    }

    func isDownloading(_ track: Track) -> Bool {
        downloadProgress[track.id] != nil
    }

    func download(track: Track) {
        guard !isCached(track), !isDownloading(track) else { return }
        downloadProgress[track.id] = 0.01
        lastErrorMessage = nil

        Task {
            do {
                let source = AudioSourceManager.shared.source(for: track.sourceID)
                let preferred = AudioSourceManager.shared.preferredQuality
                let stream = try await source.resolveStream(for: track, preferredQuality: preferred)
                try await performDownload(track: track, stream: stream)
            } catch {
                downloadProgress.removeValue(forKey: track.id)
                activeTasks.removeValue(forKey: track.id)
                taskDelegates.removeValue(forKey: track.id)
                lastErrorMessage = "缓存《\(track.title)》失败：\(error.localizedDescription)"
                HapticManager.shared.notification(.error)
            }
        }
    }

    func cancelDownload(trackID: String) {
        activeTasks[trackID]?.cancel()
        activeTasks.removeValue(forKey: trackID)
        taskDelegates.removeValue(forKey: trackID)
        downloadProgress.removeValue(forKey: trackID)
    }

    func deleteCache(for track: Track) {
        for ext in Self.supportedExtensions {
            let target = fileURL(forTrackID: track.id, ext: ext)
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: target)
            }
        }
        cachedIndex.removeValue(forKey: track.id)
        persistCacheIndex()
        rebuildCachedTrackList()
        recalculateCacheSize()
        HapticManager.shared.impact(.light)
    }

    func clearAllCache() {
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks.removeAll()
        taskDelegates.removeAll()
        downloadProgress.removeAll()

        if let files = try? fileManager.contentsOfDirectory(at: cacheDirectoryURL, includingPropertiesForKeys: nil) {
            for file in files {
                try? fileManager.removeItem(at: file)
            }
        }
        cachedIndex.removeAll()
        persistCacheIndex()
        rebuildCachedTrackList()
        recalculateCacheSize()
        HapticManager.shared.notification(.success)
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalCacheSizeBytes, countStyle: .file)
    }

    func formattedFileSize(for track: Track) -> String {
        guard let url = localFileURL(for: track),
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber
        else {
            return ""
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
        if let quality = cachedIndex[track.id]?.qualityLabel, !quality.isEmpty {
            return "\(quality) · \(sizeText)"
        }
        return sizeText
    }

    // MARK: - Private

    private func fileURL(forTrackID trackID: String, ext: String) -> URL {
        let safeName = trackID.replacingOccurrences(
            of: "[^A-Za-z0-9_-]",
            with: "_",
            options: .regularExpression
        )
        return cacheDirectoryURL.appendingPathComponent("\(safeName).\(ext)")
    }

    private func ensureCacheDirectory() {
        if !fileManager.fileExists(atPath: cacheDirectoryURL.path) {
            try? fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        }
    }

    private func performDownload(track: Track, stream: ResolvedAudioStream) async throws {
        ensureCacheDirectory()

        var lastError: Error = AudioSourceError.streamNotFound
        for candidate in stream.candidates {
            let ext = Self.supportedExtensions.contains(candidate.fileExtension) ? candidate.fileExtension : "mp3"
            let destination = fileURL(forTrackID: track.id, ext: ext)
            do {
                let headers = candidate.headers.isEmpty ? stream.headers : candidate.headers
                try await downloadSingleURL(
                    candidate.url,
                    headers: headers,
                    trackID: track.id,
                    destination: destination
                )
                var savedTrack = track
                savedTrack.qualityLabel = "\(candidate.qualityLabel) · 离线"
                UserPreferenceEngine.shared.score(track, 4)
                cachedIndex[track.id] = savedTrack
                persistCacheIndex()
                rebuildCachedTrackList()
                recalculateCacheSize()
                downloadProgress.removeValue(forKey: track.id)
                activeTasks.removeValue(forKey: track.id)
                taskDelegates.removeValue(forKey: track.id)
                HapticManager.shared.notification(.success)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func downloadSingleURL(
        _ url: URL,
        headers: [String: String],
        trackID: String,
        destination: URL
    ) async throws {
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let relay = DownloadProgressRelay(
                destination: destination,
                onProgress: { [weak self] fraction in
                    Task { @MainActor in
                        self?.downloadProgress[trackID] = max(0.01, min(0.99, fraction))
                    }
                },
                onFinish: { result in
                    continuation.resume(with: result)
                }
            )
            let session = URLSession(configuration: .default, delegate: relay, delegateQueue: nil)
            relay.session = session
            let task = session.downloadTask(with: request)
            self.taskDelegates[trackID] = relay
            self.activeTasks[trackID] = task
            task.resume()
        }
    }

    private func loadCacheIndex() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode([String: Track].self, from: data)
        else {
            cachedIndex = [:]
            cachedTracks = []
            return
        }

        var validIndex: [String: Track] = [:]
        for (id, track) in decoded {
            if localFileURL(for: track) != nil {
                validIndex[id] = track
            }
        }
        cachedIndex = validIndex
        rebuildCachedTrackList()
    }

    private func persistCacheIndex() {
        ensureCacheDirectory()
        if let data = try? JSONEncoder().encode(cachedIndex) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func rebuildCachedTrackList() {
        cachedTracks = cachedIndex.values.sorted { lhs, rhs in
            fileModificationDate(for: lhs) > fileModificationDate(for: rhs)
        }
    }

    private func fileModificationDate(for track: Track) -> Date {
        guard let url = localFileURL(for: track) else { return .distantPast }
        let attrs = try? fileManager.attributesOfItem(atPath: url.path)
        return (attrs?[.modificationDate] as? Date) ?? .distantPast
    }

    private func recalculateCacheSize() {
        var total: Int64 = 0
        if let files = try? fileManager.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey]
        ) {
            for file in files where Self.supportedExtensions.contains(file.pathExtension.lowercased()) {
                let values = try? file.resourceValues(forKeys: [.fileSizeKey])
                total += Int64(values?.fileSize ?? 0)
            }
        }
        totalCacheSizeBytes = total
    }
}

private final class DownloadProgressRelay: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Double) -> Void
    private let onFinish: (Result<Void, Error>) -> Void
    private var completed = false
    weak var session: URLSession?

    init(
        destination: URL,
        onProgress: @escaping (Double) -> Void,
        onFinish: @escaping (Result<Void, Error>) -> Void
    ) {
        self.destination = destination
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        onProgress(fraction)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard !completed else { return }
        completed = true

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(AudioSourceError.httpError(http.statusCode)))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard !completed else { return }
        if let error {
            completed = true
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<Void, Error>) {
        onFinish(result)
        session?.finishTasksAndInvalidate()
    }
}
