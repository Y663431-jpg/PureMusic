import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine
import Network

/// 高频播放进度与当前歌词行独立状态对象，避免每 0.25s 触发整个主页 / 歌单 / 列表重绘导致滑动卡顿。
@MainActor
final class PlaybackClock: ObservableObject {
    static let shared = PlaybackClock()

    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var currentLyricIndex: Int = 0

    private init() {}
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    // MARK: - Published State

    @Published private(set) var currentTrack: Track?
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int = 0

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var isPlayingFromCache: Bool = false

    @Published private(set) var currentQualityLabel: String = "解析中..."
    @Published private(set) var currentShortQualityLabel: String = "音质"
    @Published private(set) var currentSourceName: String = ""
    @Published private(set) var availableCandidates: [AudioStreamCandidate] = []
    @Published private(set) var activeCandidateID: String?

    var currentTime: TimeInterval {
        get { PlaybackClock.shared.currentTime }
        set { PlaybackClock.shared.currentTime = newValue }
    }
    var duration: TimeInterval {
        get { PlaybackClock.shared.duration }
        set { PlaybackClock.shared.duration = newValue }
    }
    @Published var playbackMode: PlaybackMode = .listLoop

    private(set) var vocalCues: [UUID: [VocalCue]] = [:]

    // Read AVPlayer only while drawing the active lyric, without publishing frame updates.
    var lyricClock: TimeInterval {
        if isSeekingManually || isSeekInFlight {
            return currentTime
        }
        let position = player.currentTime().seconds
        guard position.isFinite else { return currentTime }
        if let target = lastSeekTargetTime,
           let completedAt = lastSeekCompletionDate,
           Date().timeIntervalSince(completedAt) < 0.6,
           abs(position - target) > 2.5 {
            return currentTime
        }
        return max(0, position)
    }

    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var plainLyrics: String?
    @Published private(set) var lyricsSourceLabel: String?
    var currentLyricIndex: Int {
        get { PlaybackClock.shared.currentLyricIndex }
        set { PlaybackClock.shared.currentLyricIndex = newValue }
    }
    @Published private(set) var isFetchingLyrics: Bool = false

    @Published var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var sleepTimerRemaining: TimeInterval?

    @Published var errorMessage: String?

    // MARK: - Private AVFoundation & MediaPlayer

    private let player = AVPlayer()
    private var timeObserverToken: Any?
    private var itemEndObserver: NSObjectProtocol?
    private var itemFailedObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var readyItemIdentifier: ObjectIdentifier?
    private var timeControlObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var switchTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var sleepTimer: Timer?

    private var wasPlayingBeforeInterruption = false
    private var cachedArtworkImage: UIImage?
    private var cachedArtworkTrackID: String?
    private var isSeekingManually = false
    private var isSeekInFlight = false
    private var seekRequestID: UInt64 = 0
    private var seekDebounceTask: Task<Void, Never>?
    private var seekTimeoutTask: Task<Void, Never>?
    private var seekPostWatchdogTask: Task<Void, Never>?
    private var pendingSeekTime: TimeInterval?
    private var lastSeekTargetTime: TimeInterval?
    private var lastSeekCompletionDate: Date?

    // 在线流后台临时缓存与本地无缝切换状态（根治 iOS AVPlayer 对 HTTP 流式 FLAC 的 seek 硬伤）
    private var currentCandidate: AudioStreamCandidate?
    private var currentRemainingCandidates: [AudioStreamCandidate] = []
    private var currentTempLocalURL: URL?
    private var isPlayingFromTempLocalFile = false
    private var pendingLocalSwitchSeek: (target: TimeInterval, shouldResume: Bool)?

    @Published private(set) var roaming = false
    @Published private(set) var preparingRadio = false
    @Published private(set) var radioMessage: String?
    private let preferences = UserPreferenceEngine.shared
    private var refill: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var waiting = false
    private var playbackPaused = false
    private var reasons: [String: String] = [:]
    private var listened: Double = 0
    private var lastPosition: Double = 0
    private var rewarded = false
    private var generation = UUID()
    private var backgroundID = UIBackgroundTaskIdentifier.invalid

    var radioReason: String {
        if waiting { return "正在补充新歌…" }
        return currentTrack.flatMap { reasons[$0.id] } ?? "私人漫游"
    }

    func startRadio() {
        guard !preparingRadio else { return }
        if roaming {
            if !isPlaying { resume() }
            return
        }
        preparingRadio = true
        radioMessage = nil
        fillRadio()
    }

    private func endBackgroundTime() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    func leaveRadio() {
        refill?.cancel()
        refill = nil
        watchdog?.cancel()
        endBackgroundTime()
        preparingRadio = false
        roaming = false
        waiting = false
        reasons.removeAll()
        radioMessage = nil
    }

    private func fillRadio() {
        guard refill == nil, preparingRadio || (roaming && queue.count - currentIndex <= 4) else { return }
        refill = Task {
            let service = PersonalRadioService(source: AudioSourceManager.shared.domesticSource)
            var delay = 2
            while !Task.isCancelled {
                let picks = await service.batch(profile: preferences.profile, queued: queue)
                guard !Task.isCancelled else { return }
                let excluded = preferences.profile.excluded.union(queue.map(\.radioKey))
                let valid = picks.filter { !excluded.contains($0.track.radioKey) }
                if !valid.isEmpty {
                    refill = nil
                    let firstBatch = preparingRadio
                    if firstBatch {
                        queue = []
                        currentIndex = 0
                        preparingRadio = false
                        roaming = true
                    }
                    let start = queue.count
                    for pick in valid {
                        queue.append(pick.track)
                        reasons[pick.track.id] = pick.reason
                    }
                    if firstBatch || (waiting && !playbackPaused) {
                        currentIndex = start
                        startPlayingTrack(queue[start])
                    } else if !waiting {
                        fillRadio()
                    }
                    return
                }
                if preparingRadio {
                    preparingRadio = false
                    radioMessage = "暂时无法获取推荐，点按重试"
                    refill = nil
                    return
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(60, delay * 2)
            }
        }
    }

    func dislike() {
        guard roaming, !waiting, let track = currentTrack else { return }
        preferences.dislike(track)
        HapticManager.shared.impact(.light)
        nextTrack(userInitiated: false)
    }

    private func advanceRadio() {
        guard !waiting else { return }
        playbackPaused = false
        if let index = queue.indices.first(where: {
            $0 > currentIndex && preferences.profile.blocked[queue[$0].radioKey] == nil
        }) {
            currentIndex = index
            startPlayingTrack(queue[index])
        } else {
            waiting = true
            loadTask?.cancel()
            switchTask?.cancel()
            generation = UUID()
            clearItemObservers()
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            isLoading = true
            fillRadio()
        }
    }

    private func rewardListen() {
        guard !rewarded, let track = currentTrack else { return }
        rewarded = true
        preferences.score(track, 3)
    }

    private func recordProgress(_ seconds: Double) {
        defer { lastPosition = seconds }
        let delta = seconds - lastPosition
        guard delta > 0, delta < 2, player.timeControlStatus == .playing else { return }
        listened += delta
        endBackgroundTime()
        if duration > 0 && listened > duration * 0.7 { rewardListen() }
    }

    private func monitorRadio() {
        watchdog?.cancel()
        guard roaming else { return }
        if backgroundID == .invalid {
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Radio transition") {
                Task { @MainActor in AudioPlayerManager.shared.endBackgroundTime() }
            }
        }
        watchdog = Task {
            while !Task.isCancelled {
                let position = listened
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled, roaming, !waiting else { return }
                if !playbackPaused && route != .offline && retryCount == 0 && position == listened {
                    advanceRadio()
                    return
                }
            }
        }
    }

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        // 禁止将 127.0.0.1 本地代理地址或需自定义 Header 的直链移交给外部 AirPlay 设备拉取，
        // 确保始终由本机 AVPlayer 解码并通过 AirPlay 2 音频通道高保真投送到 HomePod。
        player.allowsExternalPlayback = false
        configureAudioSession()
        configureRemoteCommands()
        observeAudioSessionNotifications()
        observePlayerTimeControlStatus()
        addPeriodicTimeObserver()
        observeConnectivity()
    }

    // MARK: - Online playback recovery

    private enum Route: Equatable { case offline, wifi, cellular, other }
    private let pathMonitor = NWPathMonitor()
    private var route: Route?
    private var recoveryTimer: Task<Void, Never>?
    private var lastMovement = ProcessInfo.processInfo.systemUptime
    private var lastSample: TimeInterval = 0
    private var retryCount = 0
    private var recoveryPosition: TimeInterval?
    private var streamFailed = false
    private var routeChanged = false

    private func observeConnectivity() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let next: Route
            if path.status != .satisfied { next = .offline }
            else if path.usesInterfaceType(.wifi) { next = .wifi }
            else if path.usesInterfaceType(.cellular) { next = .cellular }
            else { next = .other }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.route
                self.route = next
                guard let previous, previous != next, next != .offline else { return }
                self.routeChanged = true
                self.retryCount = 0
                self.checkPlayback()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.personal.puremusic.path"))
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkPlayback() }
        }
    }

    private var onlinePlayback: Bool {
        currentTrack != nil && !waiting && !isPlayingFromCache && !isPlayingFromTempLocalFile
    }

    private func monitorPlayback() {
        recoveryTimer?.cancel()
        lastMovement = ProcessInfo.processInfo.systemUptime
        lastSample = currentTime
        recoveryTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, !self.playbackPaused else { return }
                guard self.onlinePlayback else { self.recoveryTimer = nil; return }
                self.checkPlayback()
            }
        }
    }

    // Sample actual media time. A healthy buffered stream survives a route change untouched.
    private func checkPlayback() {
        guard onlinePlayback, !playbackPaused, !isSeekingManually, !isSeekInFlight else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let position = player.currentTime().seconds
        if !streamFailed, !isLoading, position.isFinite, position > lastSample + 0.1 {
            lastSample = position
            lastMovement = now
            retryCount = 0
            routeChanged = false
            recoveryPosition = nil
            return
        }
        if position.isFinite && position < lastSample && !isLoading { lastSample = position }
        guard route != .offline else { return }
        let delay: TimeInterval = routeChanged ? 2 : (retryCount == 0 ? 8 : 20)
        guard now - lastMovement >= delay || (routeChanged && streamFailed) else { return }
        if retryCount >= 2 {
            if streamFailed || player.timeControlStatus != .playing || position == lastSample {
                loadTask?.cancel()
                switchTask?.cancel()
                generation = UUID()
                clearItemObservers()
                pause()
                isLoading = false
                streamFailed = true
                errorMessage = "连接未恢复，请检查网络后点播放重试。"
                if roaming { advanceRadio() }
            }
            return
        }
        reconnect()
    }

    private func reconnect() {
        guard let track = currentTrack, onlinePlayback, !playbackPaused else { return }
        let target = pendingSeekTime ?? recoveryPosition ?? currentTime
        let shouldResetProxy = streamFailed || routeChanged
        recoveryPosition = target
        routeChanged = false
        streamFailed = false
        retryCount += 1
        loadTask?.cancel()
        switchTask?.cancel()
        generation = UUID()
        let token = generation
        clearItemObservers()
        cancelPendingSeekState()
        resetTempLocalStreamState(cancelPrefetch: true)
        player.pause()
        player.replaceCurrentItem(with: nil)
        LocalAudioProxyServer.shared.cancelAllActiveConnections()
        if shouldResetProxy {
            LocalAudioProxyServer.shared.invalidateListener()
        }
        isLoading = true
        isPlaying = false
        errorMessage = nil
        currentTime = target
        monitorPlayback()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let source = AudioSourceManager.shared.source(for: track.sourceID)
                let stream = try await source.resolveStream(
                    for: track, preferredQuality: AudioSourceManager.shared.preferredQuality
                )
                guard !Task.isCancelled, self.generation == token else { return }
                guard !stream.candidates.isEmpty else { throw AudioSourceError.streamNotFound }
                self.availableCandidates = stream.candidates
                await self.playCandidates(stream.candidates, seekToAfterReady: target, autoPlay: true)
            } catch {
                guard !Task.isCancelled, self.generation == token else { return }
                self.streamFailed = true
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = Self.formatDetailedError(error: error, item: nil)
            }
        }
    }

    // MARK: - Public Playback Controls

    func playSearchResult(_ track: Track, in results: [Track]) {
        preferences.score(track, 2)
        play(track: track, in: results)
    }

    func play(track: Track, in trackList: [Track]? = nil) {
        leaveRadio()
        preferences.finish(quickSkip: nil)
        if let list = trackList, !list.isEmpty {
            queue = list
            if let found = list.firstIndex(where: { $0.id == track.id }) {
                currentIndex = found
            } else {
                queue.insert(track, at: 0)
                currentIndex = 0
            }
        } else if let found = queue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = found
        } else {
            queue.insert(track, at: 0)
            currentIndex = 0
        }

        startPlayingTrack(track)
    }

    func playQueue(_ tracks: [Track], startAt index: Int = 0, keepingRadio: Bool = false) {
        guard !tracks.isEmpty else { return }
        if !keepingRadio { leaveRadio() }
        let safeIndex = max(0, min(index, tracks.count - 1))
        queue = tracks
        currentIndex = safeIndex
        startPlayingTrack(tracks[safeIndex])
    }

    func switchQuality(to candidate: AudioStreamCandidate) {
        guard currentTrack != nil else { return }
        let resumeTime = currentTime
        let shouldPlay = !playbackPaused
        loadTask?.cancel()
        generation = UUID()
        retryCount = 0
        streamFailed = false
        lastMovement = ProcessInfo.processInfo.systemUptime

        switchTask?.cancel()
        isLoading = true
        isPlayingFromCache = false
        errorMessage = nil

        switchTask = Task { [weak self] in
            guard let self else { return }
            await self.playCandidates([candidate], seekToAfterReady: resumeTime, autoPlay: shouldPlay)
        }
        HapticManager.shared.selection()
    }

    /// 切换全局首选音质后，如当前正在在线播放，立即按新偏好重新解析并无缝续播
    func reloadCurrentTrackForPreferredQuality() {
        guard let track = currentTrack, !isPlayingFromCache else { return }
        let resumeTime = currentTime
        let shouldPlay = !playbackPaused
        loadTask?.cancel()
        generation = UUID()
        retryCount = 0
        streamFailed = false
        lastMovement = ProcessInfo.processInfo.systemUptime

        switchTask?.cancel()
        isLoading = true
        errorMessage = nil

        switchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let source = AudioSourceManager.shared.source(for: track.sourceID)
                let preferred = AudioSourceManager.shared.preferredQuality
                let stream = try await source.resolveStream(for: track, preferredQuality: preferred)
                guard !Task.isCancelled else { return }
                self.availableCandidates = stream.candidates
                await self.playCandidates(stream.candidates, seekToAfterReady: resumeTime, autoPlay: shouldPlay)
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                if self.roaming && !self.playbackPaused { self.advanceRadio(); return }
                self.errorMessage = Self.formatDetailedError(error: error, item: nil)
            }
        }
    }

    func appendToQueue(_ track: Track) {
        if !queue.contains(where: { $0.id == track.id }) {
            queue.append(track)
            HapticManager.shared.impact(.light)
        }
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard !queue.isEmpty else { return }
        let currentID = currentTrack?.id
        queue.remove(atOffsets: offsets)
        if let currentID, let newIndex = queue.firstIndex(where: { $0.id == currentID }) {
            currentIndex = newIndex
            fillRadio()
        } else if queue.isEmpty {
            stop()
        } else {
            currentIndex = min(currentIndex, queue.count - 1)
            startPlayingTrack(queue[currentIndex])
        }
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        guard !queue.isEmpty else { return }
        let currentID = currentTrack?.id
        let validIndices = source.filter { queue.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return }
        let moved = validIndices.map { queue[$0] }
        let removedBeforeDest = validIndices.filter { $0 < destination }.count
        for index in validIndices.reversed() {
            queue.remove(at: index)
        }
        let insertAt = min(max(0, destination - removedBeforeDest), queue.count)
        queue.insert(contentsOf: moved, at: insertAt)
        if let currentID, let newIndex = queue.firstIndex(where: { $0.id == currentID }) {
            currentIndex = newIndex
        }
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        if !playbackPaused && (isPlaying || isLoading) {
            pause()
        } else {
            resume()
        }
        HapticManager.shared.impact(.medium)
    }

    func pause() {
        if preparingRadio { leaveRadio() }
        playbackPaused = true
        wasPlayingBeforeInterruption = false
        recoveryTimer?.cancel()
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard currentTrack != nil else { return }
        playbackPaused = false
        if roaming {
            if waiting {
                waiting = false
                advanceRadio()
                return
            }
        }
        configureAudioSession()
        if onlinePlayback {
            retryCount = 0
            if streamFailed || player.currentItem?.status == .failed || (player.currentItem == nil && !isLoading) {
                reconnect()
                return
            }
            monitorPlayback()
            guard player.currentItem != nil else { return }
        }
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func stop() {
        recoveryTimer?.cancel()
        wasPlayingBeforeInterruption = false
        playbackPaused = true
        leaveRadio()
        clearItemObservers()
        cancelPendingSeekState()
        resetTempLocalStreamState(cancelPrefetch: true)
        LocalAudioProxyServer.shared.cancelAllActiveConnections()
        generation = UUID()
        loadTask?.cancel()
        switchTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentTrack = nil
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        vocalCues.removeAll()
        lyrics = []
        plainLyrics = nil
        lyricsSourceLabel = nil
        availableCandidates = []
        activeCandidateID = nil
        currentQualityLabel = "未播放"
        currentShortQualityLabel = "音质"
        currentSourceName = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }

        guard !waiting else { return }
        preferences.finish(quickSkip: userInitiated && listened < 15 ? currentTrack : nil)
        if roaming {
            if userInitiated { HapticManager.shared.impact(.light) }
            advanceRadio()
            return
        }
        if !userInitiated && playbackMode == .singleLoop {
            rewardListen()
            listened = 0
            rewarded = false
            seek(to: 0)
            resume()
            return
        }

        switch playbackMode {
        case .shuffle where queue.count > 1:
            var randomIndex = Int.random(in: 0..<queue.count)
            if randomIndex == currentIndex {
                randomIndex = (currentIndex + 1) % queue.count
            }
            currentIndex = randomIndex
        default:
            currentIndex = (currentIndex + 1) % queue.count
        }

        if userInitiated {
            HapticManager.shared.impact(.light)
        }
        startPlayingTrack(queue[currentIndex])
    }

    func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 5 {
            seek(to: 0)
            HapticManager.shared.impact(.light)
            return
        }

        if roaming {
            guard let index = queue.indices.last(where: { $0 < currentIndex && preferences.profile.blocked[queue[$0].radioKey] == nil }) else { return }
            currentIndex = index
        } else if playbackMode == .shuffle, queue.count > 1 {
            var randomIndex = Int.random(in: 0..<queue.count)
            if randomIndex == currentIndex {
                randomIndex = (currentIndex - 1 + queue.count) % queue.count
            }
            currentIndex = randomIndex
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
        }

        HapticManager.shared.impact(.light)
        startPlayingTrack(queue[currentIndex])
    }

    func beginManualSeek() {
        isSeekingManually = true
        seekDebounceTask?.cancel()
        seekTimeoutTask?.cancel()
        seekPostWatchdogTask?.cancel()
    }

    func cancelManualSeek() {
        if !isSeekInFlight {
            isSeekingManually = false
            syncTimeFromPlayerNow()
        }
    }

    func seek(to seconds: TimeInterval, debounce: Bool = false) {
        let effectiveDuration = resolveEffectiveDuration()
        let clamped = effectiveDuration > 0 ? max(0, min(seconds, effectiveDuration)) : max(0, seconds)

        isSeekingManually = true
        isSeekInFlight = true
        seekDebounceTask?.cancel()
        seekTimeoutTask?.cancel()
        seekPostWatchdogTask?.cancel()
        pendingLocalSwitchSeek = nil
        seekRequestID &+= 1
        let requestID = seekRequestID
        let shouldResume = isPlaying && !playbackPaused

        lastSample = clamped
        lastMovement = ProcessInfo.processInfo.systemUptime
        if recoveryPosition != nil { recoveryPosition = clamped }
        lastPosition = clamped
        currentTime = clamped
        updateActiveLyricIndex(for: clamped)
        updateNowPlayingInfo()

        guard let item = player.currentItem else {
            pendingSeekTime = currentTrack != nil ? clamped : nil
            isSeekInFlight = false
            isSeekingManually = false
            return
        }

        // 若当前播放在线流且后台临时本地文件已下载完毕（特别是 FLAC 无损），
        // 直接无缝切换为本地 file:// URL 的 AVPlayerItem 并精准 seek，100% 必跳且零卡死。
        if !isPlayingFromCache && !isPlayingFromTempLocalFile,
           let localURL = currentTempLocalURL,
           FileManager.default.fileExists(atPath: localURL.path) {
            switchToLocalTempFileAndSeek(
                localURL: localURL,
                targetTime: clamped,
                shouldResume: shouldResume,
                requestID: requestID
            )
            return
        }

        if item.status != .readyToPlay {
            pendingSeekTime = clamped
            isSeekInFlight = false
            isSeekingManually = false
            return
        }

        pendingSeekTime = nil

        if debounce {
            seekDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, !Task.isCancelled, self.seekRequestID == requestID else { return }
                self.performPlayerSeek(
                    to: clamped,
                    requestID: requestID,
                    shouldResume: shouldResume
                )
            }
        } else {
            performPlayerSeek(
                to: clamped,
                requestID: requestID,
                shouldResume: shouldResume
            )
        }
    }

    private func cancelPendingSeekState() {
        seekRequestID &+= 1
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        seekTimeoutTask?.cancel()
        seekTimeoutTask = nil
        seekPostWatchdogTask?.cancel()
        seekPostWatchdogTask = nil
        pendingSeekTime = nil
        pendingLocalSwitchSeek = nil
        isSeekingManually = false
        isSeekInFlight = false
        lastSeekTargetTime = nil
        lastSeekCompletionDate = nil
    }

    private func resetTempLocalStreamState(cancelPrefetch: Bool) {
        if cancelPrefetch {
            StreamTempCacheManager.shared.cancelActivePrefetch()
        }
        currentCandidate = nil
        currentRemainingCandidates = []
        currentTempLocalURL = nil
        isPlayingFromTempLocalFile = false
        pendingLocalSwitchSeek = nil
    }

    /// 综合 AVPlayerItem.duration、seekableTimeRanges 与 Track 元数据获取有效时长，
    /// 绝不因为流媒体 duration 暂时为 indefinite / NaN 而跳过 seek。
    private func resolveEffectiveDuration() -> TimeInterval {
        var best: TimeInterval = 0
        if let item = player.currentItem {
            let itemSec = item.duration.seconds
            if itemSec.isFinite && itemSec > 0 {
                best = max(best, itemSec)
            }
            if let lastRange = item.seekableTimeRanges.last?.timeRangeValue {
                let endSec = CMTimeRangeGetEnd(lastRange).seconds
                if endSec.isFinite && endSec > 0 {
                    best = max(best, endSec)
                }
            }
        }
        if duration.isFinite && duration > 0 {
            best = max(best, duration)
        }
        if let trackDuration = currentTrack?.duration, trackDuration.isFinite && trackDuration > 0 {
            best = max(best, trackDuration)
        }
        if best > 0 && best > duration {
            duration = best
        }
        return best
    }

    private func syncTimeFromPlayerNow() {
        let actual = player.currentTime().seconds
        guard actual.isFinite && actual >= 0 else { return }
        lastPosition = actual
        currentTime = actual
        updateActiveLyricIndex(for: actual)
        updateNowPlayingInfo()
    }

    private var isAirPlayRouteActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    private var isCurrentStreamFLAC: Bool {
        if let candidate = currentCandidate {
            let ext = candidate.fileExtension.lowercased()
            let mime = candidate.contentType.lowercased()
            if ext == "flac" || mime.contains("flac") {
                return true
            }
        }
        if let activeID = activeCandidateID,
           let candidate = availableCandidates.first(where: { $0.id == activeID }) {
            let ext = candidate.fileExtension.lowercased()
            let mime = candidate.contentType.lowercased()
            if ext == "flac" || mime.contains("flac") {
                return true
            }
        }
        if let urlAsset = player.currentItem?.asset as? AVURLAsset,
           urlAsset.url.pathExtension.lowercased() == "flac" {
            return true
        }
        return currentQualityLabel.localizedCaseInsensitiveContains("FLAC")
            || currentQualityLabel.contains("无损")
            || currentShortQualityLabel.localizedCaseInsensitiveContains("FLAC")
    }

    private func seekToleranceForCurrentItem() -> CMTime {
        let isLocalFile = isPlayingFromCache || isPlayingFromTempLocalFile
        if isLocalFile {
            // 本地 file:// 文件原生随机寻址极快，本机精确到 .zero，AirPlay 给予极小容差保证毫秒切帧
            return isAirPlayRouteActive ? CMTime(seconds: 0.1, preferredTimescale: 600) : .zero
        }
        if isAirPlayRouteActive {
            return CMTime(seconds: 0.25, preferredTimescale: 600)
        }
        return CMTime(seconds: 0.2, preferredTimescale: 600)
    }

    private func performPlayerSeek(
        to targetSeconds: TimeInterval,
        requestID: UInt64,
        shouldResume: Bool
    ) {
        guard seekRequestID == requestID, let item = player.currentItem else {
            if seekRequestID == requestID {
                isSeekInFlight = false
                isSeekingManually = false
                syncTimeFromPlayerNow()
            }
            return
        }

        // 先取消旧的未完成 seek 与预加载
        item.cancelPendingSeeks()
        player.cancelPendingPrerolls()
        player.allowsExternalPlayback = false

        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        let tolerance = seekToleranceForCurrentItem()

        // 绝对超时兜底（1.8 秒）：无论任何格式或 AirPlay 路由，超时必解除锁并同步真实播放位置，
        // 从根源彻底杜绝「滑块停死在目标位置、声音照旧播放」的脱节现象。
        seekTimeoutTask?.cancel()
        seekTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard let self,
                  !Task.isCancelled,
                  self.seekRequestID == requestID,
                  self.isSeekInFlight
            else { return }
            self.handleSeekFailureOrNoOp(
                targetSeconds: targetSeconds,
                shouldResume: shouldResume,
                requestID: requestID
            )
        }

        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekRequestID == requestID else { return }
                self.seekTimeoutTask?.cancel()

                let actual = self.player.currentTime().seconds
                let movedNearTarget = finished
                    && actual.isFinite
                    && actual >= 0
                    && abs(actual - targetSeconds) <= 3.5

                guard movedNearTarget else {
                    // HTTP 流式 seek 未真正跳过去（例如 iOS AVPlayer 对在线 FLAC 的 seek 限制）：
                    // 绝不伪造成功停死滑块，立即回正真实时间并衔接本地临时文件切换跳转。
                    self.handleSeekFailureOrNoOp(
                        targetSeconds: targetSeconds,
                        shouldResume: shouldResume,
                        requestID: requestID
                    )
                    return
                }

                // 实测已真正跳转到目标附近：同步真实位置并解除锁
                self.lastSeekTargetTime = actual
                self.lastSeekCompletionDate = Date()
                self.lastPosition = actual
                self.currentTime = actual
                self.updateActiveLyricIndex(for: actual)
                self.pendingLocalSwitchSeek = nil
                self.isSeekInFlight = false
                self.isSeekingManually = false

                if shouldResume && !self.playbackPaused {
                    if self.player.rate == 0 || self.player.timeControlStatus == .paused {
                        self.player.play()
                    }
                    self.isPlaying = true
                    self.schedulePostSeekRecoveryCheck(requestID: requestID)
                }

                self.updateNowPlayingInfo()
            }
        }
    }

    /// 当在线流 seek 超时、失败或底层 player.currentTime() 实际未移动时：
    /// 1. 立即强制解除 isSeekInFlight / isSeekingManually 锁，把进度条与歌词同步回真实发声位置；
    /// 2. 若本地临时完整文件已下完，立刻切本地文件精准跳过去；若仍在下载中，登记目标秒数待下完即自动跳转。
    private func handleSeekFailureOrNoOp(
        targetSeconds: TimeInterval,
        shouldResume: Bool,
        requestID: UInt64
    ) {
        guard seekRequestID == requestID else { return }
        seekTimeoutTask?.cancel()
        player.currentItem?.cancelPendingSeeks()

        // 在线流未跳成功时，若后台临时文件此刻刚好落盘，立刻无缝切本地文件精准跳转
        if !isPlayingFromCache && !isPlayingFromTempLocalFile,
           let localURL = currentTempLocalURL,
           FileManager.default.fileExists(atPath: localURL.path) {
            seekRequestID &+= 1
            let switchReqID = seekRequestID
            switchToLocalTempFileAndSeek(
                localURL: localURL,
                targetTime: targetSeconds,
                shouldResume: shouldResume,
                requestID: switchReqID
            )
            return
        }

        // 先强制解除锁并同步真实播放位置，确保 UI 永远与实际声音一致
        isSeekInFlight = false
        isSeekingManually = false
        lastSeekTargetTime = nil
        lastSeekCompletionDate = nil
        syncTimeFromPlayerNow()

        if shouldResume && !playbackPaused && (player.rate == 0 || player.timeControlStatus == .paused) {
            player.play()
        }

        // 若后台临时文件仍在高速下载中（酷我直连通常 1~3 秒下完），登记目标时间，下完立即无缝切本地跳过去
        if !isPlayingFromCache && !isPlayingFromTempLocalFile, let candidate = currentCandidate {
            pendingLocalSwitchSeek = (target: targetSeconds, shouldResume: shouldResume)
            let token = generation
            startTempPrefetch(for: candidate, generationToken: token)
        }
    }

    private func startTempPrefetch(for candidate: AudioStreamCandidate, generationToken: UUID) {
        StreamTempCacheManager.shared.prefetch(candidate: candidate) { [weak self] localURL in
            guard let self,
                  self.generation == generationToken,
                  self.activeCandidateID == candidate.id,
                  let localURL,
                  FileManager.default.fileExists(atPath: localURL.path)
            else { return }

            self.currentTempLocalURL = localURL

            // 若下载期间用户拖过进度条且流式 seek 未生效，下载完成瞬间立刻无缝切本地文件精准跳过去
            if !self.isPlayingFromCache && !self.isPlayingFromTempLocalFile,
               let pending = self.pendingLocalSwitchSeek {
                self.pendingLocalSwitchSeek = nil
                self.seekRequestID &+= 1
                let switchReqID = self.seekRequestID
                self.switchToLocalTempFileAndSeek(
                    localURL: localURL,
                    targetTime: pending.target,
                    shouldResume: pending.shouldResume,
                    requestID: switchReqID
                )
            }
        }
    }

    private func switchToLocalTempFileAndSeek(
        localURL: URL,
        targetTime: TimeInterval,
        shouldResume: Bool,
        requestID: UInt64
    ) {
        guard seekRequestID == requestID else { return }

        seekDebounceTask?.cancel()
        seekTimeoutTask?.cancel()
        seekPostWatchdogTask?.cancel()
        pendingLocalSwitchSeek = nil

        isPlayingFromTempLocalFile = true
        isSeekingManually = true
        isSeekInFlight = true
        lastPosition = targetTime
        currentTime = targetTime
        updateActiveLyricIndex(for: targetTime)

        clearItemObservers()
        LocalAudioProxyServer.shared.cancelAllActiveConnections()

        let localItem = AVPlayerItem(url: localURL)
        player.allowsExternalPlayback = false
        player.pause()

        // 兜底超时：防止本地 item 异常未触发 readyToPlay 造成永久锁死
        seekTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard let self,
                  !Task.isCancelled,
                  self.seekRequestID == requestID,
                  self.isSeekInFlight
            else { return }
            self.isSeekInFlight = false
            self.isSeekingManually = false
            if shouldResume && !self.playbackPaused {
                self.player.play()
                self.isPlaying = true
            }
            self.syncTimeFromPlayerNow()
        }

        bindItemLifecycle(
            item: localItem,
            remainingCandidates: currentRemainingCandidates,
            seekToAfterReady: targetTime,
            autoResumeAfterReadySeek: shouldResume,
            readySeekRequestID: requestID
        )

        player.replaceCurrentItem(with: localItem)
        isPlaying = shouldResume && !playbackPaused
        updateNowPlayingInfo()
    }

    private func schedulePostSeekRecoveryCheck(requestID: UInt64) {
        seekPostWatchdogTask?.cancel()
        seekPostWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self,
                  !Task.isCancelled,
                  self.seekRequestID == requestID,
                  self.isPlaying,
                  !self.playbackPaused,
                  let item = self.player.currentItem
            else { return }

            if self.player.timeControlStatus == .paused || self.player.rate == 0 {
                self.player.play()
            } else if self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                      item.isPlaybackLikelyToKeepUp {
                self.player.playImmediately(atRate: 1.0)
            }
            self.updateNowPlayingInfo()
        }
    }

    func cyclePlaybackMode() {
        if roaming { leaveRadio(); return }
        playbackMode = playbackMode.next
        HapticManager.shared.selection()
    }

    // MARK: - Sleep Timer

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemaining = nil
        case .endOfTrack:
            sleepTimerRemaining = nil
        default:
            sleepTimerRemaining = TimeInterval(option.rawValue * 60)
            sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let remaining = self.sleepTimerRemaining else { return }
                    if remaining <= 1 {
                        self.sleepTimer?.invalidate()
                        self.sleepTimer = nil
                        self.sleepTimerRemaining = nil
                        self.sleepTimerOption = .off
                        self.pause()
                        HapticManager.shared.notification(.success)
                    } else {
                        self.sleepTimerRemaining = remaining - 1
                    }
                }
            }
        }
        HapticManager.shared.selection()
    }

    // MARK: - Core Loading Pipeline

    private func startPlayingTrack(_ track: Track) {
        loadTask?.cancel()
        switchTask?.cancel()
        lyricsTask?.cancel()
        artworkTask?.cancel()
        clearItemObservers()
        cancelPendingSeekState()
        resetTempLocalStreamState(cancelPrefetch: true)
        LocalAudioProxyServer.shared.cancelAllActiveConnections()

        generation = UUID()
        waiting = false
        playbackPaused = false
        listened = 0
        lastPosition = 0
        rewarded = false
        player.allowsExternalPlayback = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        if roaming {
            while currentIndex > 20 {
                reasons.removeValue(forKey: queue.removeFirst().id)
                currentIndex -= 1
            }
            fillRadio()
        }
        monitorRadio()
        currentTrack = track
        retryCount = 0
        recoveryPosition = nil
        streamFailed = false
        routeChanged = false
        wasPlayingBeforeInterruption = false
        errorMessage = nil
        isLoading = true
        isPlaying = false
        isPlayingFromCache = false
        currentTime = 0
        monitorPlayback()
        duration = track.duration
        vocalCues.removeAll()
        lyrics = []
        plainLyrics = nil
        lyricsSourceLabel = nil
        currentLyricIndex = 0
        availableCandidates = []
        activeCandidateID = nil
        currentQualityLabel = "探测高音质..."
        currentShortQualityLabel = "探测中"
        currentSourceName = track.platformDisplayName

        preferences.played(track)
        LibraryStore.shared.recordPlayed(track)
        configureAudioSession()
        updateNowPlayingInfo()
        fetchLyrics(for: track)
        fetchArtworkForNowPlaying(track: track)

        loadTask = Task { [weak self] in
            guard let self else { return }

            // 1. 优先读取本地离线缓存（Documents/AudioCache/*.flac / .mp3 / .m4a）
            if let localURL = AudioCacheManager.shared.localFileURL(for: track) {
                guard !Task.isCancelled else { return }
                self.isPlayingFromCache = true
                let cachedQuality = AudioCacheManager.shared.cachedQualityLabel(for: track)
                self.currentQualityLabel = cachedQuality ?? "离线高音质"
                self.currentShortQualityLabel = Self.shortLabel(from: self.currentQualityLabel)
                self.currentSourceName = "本地缓存"
                let item = AVPlayerItem(url: localURL)
                self.attachLocalItem(item)
                return
            }

            // 2. 在线多平台聚合解析（FLAC 无损 > 320K MP3 > 128K + 跨平台故障转移）
            do {
                let source = AudioSourceManager.shared.source(for: track.sourceID)
                let preferred = AudioSourceManager.shared.preferredQuality
                let stream = try await source.resolveStream(for: track, preferredQuality: preferred)
                guard !Task.isCancelled else { return }

                self.availableCandidates = stream.candidates
                guard !stream.candidates.isEmpty else {
                    throw AudioSourceError.streamNotFound
                }

                await self.playCandidates(stream.candidates, seekToAfterReady: nil, autoPlay: true)
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.isPlaying = false
                self.streamFailed = true
                self.currentQualityLabel = "加载失败"
                self.currentShortQualityLabel = "失败"
                self.errorMessage = Self.formatDetailedError(error: error, item: nil)
                HapticManager.shared.notification(.error)
            }
        }
    }

    /// 经由本地 NWListener HTTP 代理转发音频流：
    /// 自动规范 Content-Type（audio/flac、audio/mpeg、audio/mp4）、文件后缀与 Range 透传，并兼容 301/302 重定向与 Referer/UA 注入。
    private func makePlayerItem(
        for candidate: AudioStreamCandidate,
        useDirectConnection: Bool = false
    ) async -> (item: AVPlayerItem, usedLocalProxy: Bool) {
        if !useDirectConnection,
           let localProxyURL = await LocalAudioProxyServer.shared.registerStream(
            remoteURL: candidate.url,
            headers: candidate.headers,
            fileExtension: candidate.fileExtension,
            contentType: candidate.contentType
           ) {
            return (AVPlayerItem(url: localProxyURL), true)
        }

        let options: [String: Any] = candidate.headers.isEmpty
            ? [:]
            : ["AVURLAssetHTTPHeaderFieldsKey": candidate.headers]
        let asset = AVURLAsset(url: candidate.url, options: options)
        return (AVPlayerItem(asset: asset), false)
    }

    private func attachLocalItem(_ item: AVPlayerItem) {
        clearItemObservers()
        bindItemLifecycle(item: item, remainingCandidates: [], seekToAfterReady: nil)
        player.replaceCurrentItem(with: item)
        guard !playbackPaused else { return }
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func playCandidates(
        _ candidates: [AudioStreamCandidate],
        seekToAfterReady: TimeInterval?,
        autoPlay: Bool,
        allowProxyRetry: Bool = true,
        forceDirectFirst: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        guard let current = candidates.first else {
            isLoading = false
            isPlaying = false
            streamFailed = true
            currentQualityLabel = "播放失败"
            currentShortQualityLabel = "失败"
            if errorMessage == nil {
                errorMessage = "所有候选高音质流均播放失败"
            }
            return
        }

        clearItemObservers()
        resetTempLocalStreamState(cancelPrefetch: true)
        streamFailed = false
        activeCandidateID = current.id
        currentCandidate = current
        currentQualityLabel = current.qualityLabel
        currentShortQualityLabel = current.shortQualityLabel
        currentSourceName = current.sourceName

        let token = generation
        let remaining = Array(candidates.dropFirst())
        currentRemainingCandidates = remaining

        // 优先命中临时本地缓存（二次播放或单曲循环零延迟，原生支持本地毫秒 seek）
        let item: AVPlayerItem
        let usedLocalProxy: Bool
        if let cachedTempURL = StreamTempCacheManager.shared.cachedFileURL(for: current) {
            currentTempLocalURL = cachedTempURL
            isPlayingFromTempLocalFile = true
            item = AVPlayerItem(url: cachedTempURL)
            usedLocalProxy = false
        } else {
            let built = await makePlayerItem(for: current, useDirectConnection: forceDirectFirst)
            guard !Task.isCancelled else { return }
            guard generation == token else { return }
            item = built.item
            usedLocalProxy = built.usedLocalProxy
            // 起播同时后台全速下载到本地临时文件，解决在线 FLAC seek 硬伤
            startTempPrefetch(for: current, generationToken: token)
        }

        guard generation == token else { return }
        bindItemLifecycle(
            item: item,
            activeCandidate: current,
            remainingCandidates: remaining,
            usedLocalProxy: usedLocalProxy,
            allowProxyRetry: allowProxyRetry,
            seekToAfterReady: seekToAfterReady,
            autoResumeAfterReadySeek: autoPlay && !playbackPaused,
            readySeekRequestID: nil
        )

        player.allowsExternalPlayback = false
        player.replaceCurrentItem(with: item)
        if onlinePlayback && !playbackPaused && recoveryTimer?.isCancelled != false { monitorPlayback() }
        if autoPlay && !playbackPaused {
            // Wait for the ready callback to seek before making a restored item audible.
            if (recoveryPosition ?? 0) <= 0 { player.play() }
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        updateNowPlayingInfo()
    }

    private func bindItemLifecycle(
        item: AVPlayerItem,
        activeCandidate: AudioStreamCandidate? = nil,
        remainingCandidates: [AudioStreamCandidate],
        usedLocalProxy: Bool = false,
        allowProxyRetry: Bool = false,
        seekToAfterReady: TimeInterval?,
        autoResumeAfterReadySeek: Bool = true,
        readySeekRequestID: UInt64? = nil
    ) {
        let boundGeneration = generation
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                switch observedItem.status {
                case .readyToPlay:
                    let itemID = ObjectIdentifier(observedItem)
                    guard self.readyItemIdentifier != itemID else { return }
                    self.readyItemIdentifier = itemID
                    self.isLoading = false
                    self.errorMessage = nil
                    let itemSeconds = observedItem.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    }
                    let pendingOverride = self.pendingSeekTime
                    self.pendingSeekTime = nil
                    if let overrideTime = pendingOverride {
                        self.seek(to: overrideTime)
                    } else if let targetTime = seekToAfterReady, targetTime >= 0 {
                        if let reqID = readySeekRequestID, self.seekRequestID == reqID {
                            self.performPlayerSeek(
                                to: targetTime,
                                requestID: reqID,
                                shouldResume: autoResumeAfterReadySeek
                            )
                        } else if targetTime > 0 {
                            self.seek(to: targetTime)
                        } else if autoResumeAfterReadySeek && !self.playbackPaused {
                            self.isSeekInFlight = false
                            self.isSeekingManually = false
                            self.player.play()
                            self.isPlaying = true
                        }
                    } else if let reqID = readySeekRequestID, self.seekRequestID == reqID {
                        self.seekTimeoutTask?.cancel()
                        self.isSeekInFlight = false
                        self.isSeekingManually = false
                        if autoResumeAfterReadySeek && !self.playbackPaused {
                            self.player.play()
                            self.isPlaying = true
                        }
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    if let reqID = readySeekRequestID, self.seekRequestID == reqID {
                        self.seekTimeoutTask?.cancel()
                        self.isSeekInFlight = false
                        self.isSeekingManually = false
                    }
                    await self.handleItemPlaybackFailure(
                        error: observedItem.error,
                        item: observedItem,
                        activeCandidate: activeCandidate,
                        remainingCandidates: remainingCandidates,
                        usedLocalProxy: usedLocalProxy,
                        allowProxyRetry: allowProxyRetry,
                        seekToAfterReady: seekToAfterReady,
                        expectedGeneration: boundGeneration
                    )
                default:
                    break
                }
            }
        }

        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                guard !self.playbackPaused else { return }
                if self.sleepTimerOption == .endOfTrack {
                    self.sleepTimerOption = .off
                    self.pause()
                    return
                }
                self.nextTrack(userInitiated: false)
            }
        }

        itemFailedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                await self.handleItemPlaybackFailure(
                    error: err,
                    item: item,
                    activeCandidate: activeCandidate,
                    remainingCandidates: remainingCandidates,
                    usedLocalProxy: usedLocalProxy,
                    allowProxyRetry: allowProxyRetry,
                    seekToAfterReady: self.currentTime > 0 ? self.currentTime : seekToAfterReady,
                    expectedGeneration: boundGeneration
                )
            }
        }
    }

    private func handleItemPlaybackFailure(
        error: Error?,
        item: AVPlayerItem,
        activeCandidate: AudioStreamCandidate?,
        remainingCandidates: [AudioStreamCandidate],
        usedLocalProxy: Bool,
        allowProxyRetry: Bool,
        seekToAfterReady: TimeInterval?,
        expectedGeneration: UUID
    ) async {
        guard generation == expectedGeneration else { return }

        // 本地回环代理（127.0.0.1）触发 -1004/-1005/-1001 时，优先原地重启代理或切直连兜底，不白白降级音质
        if usedLocalProxy,
           let candidate = activeCandidate,
           Self.isLocalProxyConnectionError(error: error, item: item) {
            if allowProxyRetry {
                _ = await LocalAudioProxyServer.shared.restart()
                guard generation == expectedGeneration else { return }
                await playCandidates(
                    [candidate] + remainingCandidates,
                    seekToAfterReady: seekToAfterReady,
                    autoPlay: !playbackPaused,
                    allowProxyRetry: false,
                    forceDirectFirst: false
                )
                return
            } else {
                LocalAudioProxyServer.shared.invalidateListener()
                await playCandidates(
                    [candidate] + remainingCandidates,
                    seekToAfterReady: seekToAfterReady,
                    autoPlay: !playbackPaused,
                    allowProxyRetry: false,
                    forceDirectFirst: true
                )
                return
            }
        }

        let detailedReason = Self.formatDetailedError(error: error, item: item)
        if !remainingCandidates.isEmpty {
            await playCandidates(
                remainingCandidates,
                seekToAfterReady: seekToAfterReady,
                autoPlay: !playbackPaused
            )
        } else {
            isLoading = false
            isPlaying = false
            streamFailed = true
            errorMessage = detailedReason
            HapticManager.shared.notification(.error)
        }
    }

    private static func isLocalProxyConnectionError(error: Error?, item: AVPlayerItem?) -> Bool {
        guard let urlAsset = item?.asset as? AVURLAsset,
              let host = urlAsset.url.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost"
        else { return false }

        guard let nsError = error as NSError? else { return true }
        var current: NSError? = nsError
        var depth = 0
        while let err = current, depth < 5 {
            if err.domain == NSURLErrorDomain,
               err.code == NSURLErrorCannotConnectToHost
                || err.code == NSURLErrorNetworkConnectionLost
                || err.code == NSURLErrorTimedOut {
                return true
            }
            if err.domain == "kCFErrorDomainCFNetwork",
               err.code == NSURLErrorCannotConnectToHost
                || err.code == NSURLErrorNetworkConnectionLost {
                return true
            }
            current = err.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private func clearItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        readyItemIdentifier = nil
        if let observer = itemEndObserver {
            NotificationCenter.default.removeObserver(observer)
            itemEndObserver = nil
        }
        if let observer = itemFailedObserver {
            NotificationCenter.default.removeObserver(observer)
            itemFailedObserver = nil
        }
    }

    // MARK: - Detailed Error Diagnostics

    private static func formatDetailedError(error: Error?, item: AVPlayerItem?) -> String {
        if let lastEvent = item?.errorLog()?.events.last {
            let status = lastEvent.errorStatusCode
            let domain = lastEvent.errorDomain
            let comment = lastEvent.errorComment ?? ""
            if status == 403 || status == -12660 {
                return "HTTP 403 音频流被拦截（\(domain) \(status)）"
            }
            if status >= 400 && status < 600 {
                return "HTTP \(status) 服务器拒绝（\(comment.isEmpty ? domain : comment)）"
            }
            if !comment.isEmpty {
                return "\(domain) (\(status)): \(comment)"
            }
        }

        guard let error else {
            return "播放器未能初始化音频流"
        }

        if let sourceErr = error as? AudioSourceError {
            return sourceErr.localizedDescription
        }

        let nsError = error as NSError
        var parts: [String] = []
        var current: NSError? = nsError
        var depth = 0
        while let err = current, depth < 4 {
            let domain = err.domain
            let code = err.code
            if code == 403 || code == -12660 {
                parts.append("HTTP 403 音频流被拦截（\(domain) \(code)）")
            } else if domain == AVFoundationErrorDomain && (code == -11850 || code == -11828) {
                parts.append("AVError \(code) 音频格式/容器不受支持")
            } else if domain == NSURLErrorDomain && code == -1001 {
                parts.append("网络超时（NSURLError -1001）")
            } else if domain == NSURLErrorDomain && code == -1004 {
                parts.append("无法连接服务器（NSURLError -1004）")
            } else if domain == NSURLErrorDomain && code == -1009 {
                parts.append("无网络连接（NSURLError -1009）")
            } else {
                parts.append("\(domain) \(code): \(err.localizedDescription)")
            }
            current = err.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return parts.joined(separator: " → ")
    }

    private static func shortLabel(from full: String) -> String {
        if full.contains("FLAC") || full.contains("无损") { return "FLAC" }
        if full.contains("320K") { return "320K" }
        if full.contains("192K") { return "192K" }
        if full.contains("128K") { return "128K" }
        return "高音质"
    }

    // MARK: - Periodic Progress & Lyrics Sync

    private func addPeriodicTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isSeekingManually, !self.isSeekInFlight else { return }
                if self.recoveryPosition != nil && (self.isLoading || self.player.currentItem == nil) { return }
                let seconds = time.seconds
                guard seconds.isFinite, seconds >= 0 else { return }

                // AirPlay 2 确认跳转成功后的极短缓冲窗口（0.6s）内，屏蔽单帧抖动；超时立刻交还周期同步
                if let target = self.lastSeekTargetTime,
                   let completedAt = self.lastSeekCompletionDate {
                    let elapsedSinceSeek = Date().timeIntervalSince(completedAt)
                    if elapsedSinceSeek < 0.6 && abs(seconds - target) > 2.5 {
                        return
                    }
                    if elapsedSinceSeek >= 0.6 || abs(seconds - target) <= 2.5 {
                        self.lastSeekTargetTime = nil
                        self.lastSeekCompletionDate = nil
                    }
                }

                self.recordProgress(seconds)
                self.currentTime = seconds
                self.updateActiveLyricIndex(for: seconds)
                let resolvedDuration = self.resolveEffectiveDuration()
                if resolvedDuration > 0 && resolvedDuration != self.duration {
                    self.duration = resolvedDuration
                }
            }
        }
    }

    private func observePlayerTimeControlStatus() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentTrack != nil else { return }
                self.updateNowPlayingInfo()
            }
        }
    }

    private func fetchLyrics(for track: Track) {
        isFetchingLyrics = true
        lyricsTask = Task { [weak self] in
            let result = await LyricsService.shared.fetchLyrics(for: track)
            guard !Task.isCancelled else { return }
            self?.vocalCues = result.timings
            self?.lyrics = result.syncedLines
            self?.plainLyrics = result.plainLyrics
            self?.lyricsSourceLabel = result.sourceLabel
            self?.isFetchingLyrics = false
            self?.updateActiveLyricIndex(for: self?.currentTime ?? 0)
        }
    }

    private func updateActiveLyricIndex(for time: TimeInterval) {
        guard !lyrics.isEmpty else {
            currentLyricIndex = 0
            return
        }
        var active = 0
        for (index, line) in lyrics.enumerated() {
            if line.time <= time + 0.10 {
                active = index
            } else {
                break
            }
        }
        if active != currentLyricIndex {
            currentLyricIndex = active
        }
    }

    // MARK: - Audio Session (AirPlay 2 LongFormAudio + High-Quality A2DP, Never HFP)

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                policy: .longFormAudio,
                options: []
            )
            try session.setActive(true)
            player.allowsExternalPlayback = false
        } catch {
            do {
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setActive(true)
                player.allowsExternalPlayback = false
            } catch {
                errorMessage = "音频会话初始化失败：\(error.localizedDescription)"
            }
        }
    }

    private func observeAudioSessionNotifications() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
            else { return }

            let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)

            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    if !self.playbackPaused && (self.isPlaying || self.isLoading || self.streamFailed) {
                        self.pause()
                        self.wasPlayingBeforeInterruption = true
                    }
                case .ended:
                    if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                        self.configureAudioSession()
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let reasonRaw = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
            else { return }

            let previousRoute = userInfo[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let previousWasHeadphones = previousRoute?.outputs.contains { output in
                switch output.portType {
                case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio:
                    return true
                default:
                    return false
                }
            } ?? false

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.player.allowsExternalPlayback = false

                if reason == .oldDeviceUnavailable && previousWasHeadphones && !self.isAirPlayRouteActive {
                    self.pause()
                    return
                }

                // AirPlay（如 HomePod）连接、切换或断开时，保持播放意图并立即刷新锁屏 / 控制中心 / HomePod 进度与封面信息
                if self.isPlaying && !self.playbackPaused && self.player.timeControlStatus == .paused {
                    self.player.play()
                }
                self.refreshNowPlayingInfo()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    self?.refreshNowPlayingInfo()
                }
            }
        }
    }

    private func configureRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack(userInitiated: true) }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                self?.seek(to: positionEvent.positionTime, debounce: true)
            }
            return .success
        }
    }

    /// 供 AirPlay 路由面板弹出、路由切换或外部状态同步时立即重刷完整 NowPlaying 元数据、高清封面与播放状态。
    func refreshNowPlayingInfo() {
        if let track = currentTrack,
           cachedArtworkTrackID != track.id,
           artworkTask == nil {
            fetchArtworkForNowPlaying(track: track)
        }
        updateNowPlayingInfo()
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = currentTrack else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        // 若内存封面缓存已命中，立刻挂载高清封面避免 AirPlay 卡片封面空白
        if cachedArtworkTrackID != track.id,
           let url = track.coverURL,
           let memCached = ImageMemoryCache.shared.image(forKey: url.absoluteString) {
            cachedArtworkImage = memCached
            cachedArtworkTrackID = track.id
        }

        let effectiveDuration = max(resolveEffectiveDuration(), track.duration)
        let elapsedTime: TimeInterval = {
            if isSeekingManually || isSeekInFlight {
                return currentTime
            }
            let playerSec = player.currentTime().seconds
            if playerSec.isFinite && playerSec >= 0 {
                if let target = lastSeekTargetTime,
                   let completedAt = lastSeekCompletionDate,
                   Date().timeIntervalSince(completedAt) < 0.6,
                   abs(playerSec - target) > 2.5 {
                    return currentTime
                }
                return playerSec
            }
            return currentTime
        }()

        let effectiveRate: Double = isPlaying ? 1.0 : 0.0

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: effectiveDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedTime,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: effectiveRate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]

        if let album = track.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }

        if cachedArtworkTrackID == track.id,
           let image = cachedArtworkImage,
           image.size.width > 0,
           image.size.height > 0 {
            let normalized = Self.normalizeNowPlayingArtwork(image)
            let artwork = MPMediaItemArtwork(boundsSize: normalized.size) { _ in normalized }
            info[MPMediaItemPropertyArtwork] = artwork
        }

        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    private static func normalizeNowPlayingArtwork(_ image: UIImage) -> UIImage {
        let maxSide: CGFloat = 600
        let width = image.size.width
        let height = image.size.height
        guard width > 0, height > 0 else { return image }
        let scale = min(1.0, maxSide / max(width, height))
        let targetSize = CGSize(width: max(1, floor(width * scale)), height: max(1, floor(height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func fetchArtworkForNowPlaying(track: Track) {
        artworkTask?.cancel()
        artworkTask = nil

        guard let url = track.coverURL else {
            cachedArtworkImage = nil
            cachedArtworkTrackID = nil
            updateNowPlayingInfo()
            return
        }

        let cacheKey = url.absoluteString
        if let memCached = ImageMemoryCache.shared.image(forKey: cacheKey) {
            cachedArtworkImage = memCached
            cachedArtworkTrackID = track.id
            updateNowPlayingInfo()
            return
        }

        artworkTask = Task { [weak self] in
            defer { self?.artworkTask = nil }

            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            request.timeoutInterval = 15
            request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")
            if let host = url.host?.lowercased() {
                if host.contains("kuwo.cn") {
                    request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
                } else if host.contains("126.net") || host.contains("163.com") {
                    request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
                }
            }

            var loadedImage: UIImage?
            for attempt in 0..<2 {
                guard !Task.isCancelled else { return }
                if let (data, _) = try? await URLSession.shared.data(for: request),
                   let image = UIImage(data: data),
                   image.size.width > 0,
                   image.size.height > 0 {
                    loadedImage = image
                    break
                }
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }

            guard let self,
                  !Task.isCancelled,
                  self.currentTrack?.id == track.id,
                  let image = loadedImage
            else { return }

            ImageMemoryCache.shared.insert(image, forKey: cacheKey)
            self.cachedArtworkImage = image
            self.cachedArtworkTrackID = track.id
            self.updateNowPlayingInfo()
        }
    }
}
