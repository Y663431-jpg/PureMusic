import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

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

    @Published var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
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
           Date().timeIntervalSince(completedAt) < 1.5,
           abs(position - target) > 2.5 {
            return currentTime
        }
        return max(0, position)
    }

    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var plainLyrics: String?
    @Published private(set) var lyricsSourceLabel: String?
    @Published private(set) var currentLyricIndex: Int = 0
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
    private var seekPostWatchdogTask: Task<Void, Never>?
    private var pendingSeekTime: TimeInterval?
    private var lastSeekTargetTime: TimeInterval?
    private var lastSeekCompletionDate: Date?

    @Published private(set) var roaming = false
    @Published private(set) var preparingRadio = false
    @Published private(set) var radioMessage: String?
    private let preferences = UserPreferenceEngine.shared
    private var refill: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var waiting = false
    private var radioPaused = false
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
        radioPaused = false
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
                    if firstBatch || (waiting && !radioPaused) {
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
        radioPaused = false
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
                if !radioPaused && position == listened {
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
        let shouldPlay = isPlaying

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
        let shouldPlay = isPlaying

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
                if self.roaming { self.advanceRadio(); return }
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

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        if isPlaying {
            pause()
        } else {
            resume()
        }
        HapticManager.shared.impact(.medium)
    }

    func pause() {
        if roaming { radioPaused = true }
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        if roaming {
            radioPaused = false
            if waiting {
                waiting = false
                advanceRadio()
                return
            }
        }
        configureAudioSession()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func stop() {
        leaveRadio()
        clearItemObservers()
        cancelPendingSeekState()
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
        seekPostWatchdogTask?.cancel()
    }

    func cancelManualSeek() {
        if !isSeekInFlight {
            isSeekingManually = false
        }
    }

    func seek(to seconds: TimeInterval, debounce: Bool = false) {
        let maxBound = max(duration, currentTrack?.duration ?? 0)
        let clamped = maxBound > 0 ? max(0, min(seconds, maxBound)) : max(0, seconds)

        isSeekingManually = true
        isSeekInFlight = true
        seekDebounceTask?.cancel()
        seekPostWatchdogTask?.cancel()
        seekRequestID &+= 1
        let requestID = seekRequestID
        let shouldResume = isPlaying && !radioPaused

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
                    shouldResume: shouldResume,
                    allowRelaxedRetry: true
                )
            }
        } else {
            performPlayerSeek(
                to: clamped,
                requestID: requestID,
                shouldResume: shouldResume,
                allowRelaxedRetry: true
            )
        }
    }

    private func cancelPendingSeekState() {
        seekRequestID &+= 1
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        seekPostWatchdogTask?.cancel()
        seekPostWatchdogTask = nil
        pendingSeekTime = nil
        isSeekingManually = false
        isSeekInFlight = false
        lastSeekTargetTime = nil
        lastSeekCompletionDate = nil
    }

    private var isAirPlayRouteActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    private var isCurrentStreamFLAC: Bool {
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

    private func seekTolerance(relaxed: Bool) -> CMTime {
        if relaxed {
            return CMTime(seconds: 1.0, preferredTimescale: 600)
        }
        let airPlay = isAirPlayRouteActive
        let flac = isCurrentStreamFLAC
        if airPlay && flac {
            // FLAC 流在 AirPlay 2 路由下若用 .zero 精确帧定位容易长时间解码卡死，使用 0.5s 容差可快速切帧出声
            return CMTime(seconds: 0.5, preferredTimescale: 600)
        }
        if airPlay {
            return CMTime(seconds: 0.25, preferredTimescale: 600)
        }
        if flac && !isPlayingFromCache {
            return CMTime(seconds: 0.2, preferredTimescale: 600)
        }
        return .zero
    }

    private func performPlayerSeek(
        to targetSeconds: TimeInterval,
        requestID: UInt64,
        shouldResume: Bool,
        allowRelaxedRetry: Bool
    ) {
        guard seekRequestID == requestID, let item = player.currentItem else { return }

        // 先取消未完成的旧 seek 与预加载，防止在 AirPlay 缓冲链路中排队阻塞
        item.cancelPendingSeeks()
        player.cancelPendingPrerolls()
        player.allowsExternalPlayback = false

        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        let tolerance = seekTolerance(relaxed: !allowRelaxedRetry)

        // 若 FLAC / AirPlay seek 长时间未回调，自动用宽松容差重试，彻底避免假死
        seekPostWatchdogTask?.cancel()
        if allowRelaxedRetry && (isAirPlayRouteActive || isCurrentStreamFLAC) {
            seekPostWatchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(3200))
                guard let self,
                      !Task.isCancelled,
                      self.seekRequestID == requestID,
                      self.isSeekInFlight
                else { return }
                self.performPlayerSeek(
                    to: targetSeconds,
                    requestID: requestID,
                    shouldResume: shouldResume,
                    allowRelaxedRetry: false
                )
            }
        }

        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekRequestID == requestID else { return }
                self.seekPostWatchdogTask?.cancel()

                if !finished {
                    // 若本次 seek 未正常完成且仍是最新的用户目标，尝试宽松容差补救一次
                    if allowRelaxedRetry, self.player.currentItem != nil {
                        self.performPlayerSeek(
                            to: targetSeconds,
                            requestID: requestID,
                            shouldResume: shouldResume,
                            allowRelaxedRetry: false
                        )
                        return
                    }
                    self.isSeekInFlight = false
                    self.isSeekingManually = false
                    self.updateNowPlayingInfo()
                    return
                }

                // 仅在最新一次 seek 彻底完成后再解除锁，防止 AirPlay 1~2 秒缓冲期间滑块弹回原位置
                self.lastSeekTargetTime = targetSeconds
                self.lastSeekCompletionDate = Date()

                let settled = self.player.currentTime().seconds
                let finalTime: TimeInterval
                if settled.isFinite && settled >= 0 && abs(settled - targetSeconds) <= 2.5 {
                    finalTime = settled
                } else {
                    finalTime = targetSeconds
                }

                self.lastPosition = finalTime
                self.currentTime = finalTime
                self.updateActiveLyricIndex(for: finalTime)
                self.isSeekInFlight = false
                self.isSeekingManually = false

                // 拖拽后检查播放状态并恢复播放，确保 AirPlay 1~2 秒内出声
                if shouldResume && !self.radioPaused {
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

    private func schedulePostSeekRecoveryCheck(requestID: UInt64) {
        seekPostWatchdogTask?.cancel()
        seekPostWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self,
                  !Task.isCancelled,
                  self.seekRequestID == requestID,
                  self.isPlaying,
                  !self.radioPaused,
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
        LocalAudioProxyServer.shared.cancelAllActiveConnections()

        generation = UUID()
        waiting = false
        radioPaused = false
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
        errorMessage = nil
        isLoading = true
        isPlaying = false
        isPlayingFromCache = false
        currentTime = 0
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
                self.currentQualityLabel = "加载失败"
                self.currentShortQualityLabel = "失败"
                if self.roaming { self.advanceRadio(); return }
                self.errorMessage = Self.formatDetailedError(error: error, item: nil)
                HapticManager.shared.notification(.error)
            }
        }
    }

    /// 经由本地 NWListener HTTP 代理转发音频流：
    /// 自动规范 Content-Type（audio/flac、audio/mpeg、audio/mp4）、文件后缀与 Range 透传，并兼容 301/302 重定向与 Referer/UA 注入。
    private func makePlayerItem(for candidate: AudioStreamCandidate) async -> AVPlayerItem {
        if let localProxyURL = await LocalAudioProxyServer.shared.registerStream(
            remoteURL: candidate.url,
            headers: candidate.headers,
            fileExtension: candidate.fileExtension,
            contentType: candidate.contentType
        ) {
            return AVPlayerItem(url: localProxyURL)
        }

        let options: [String: Any] = candidate.headers.isEmpty
            ? [:]
            : ["AVURLAssetHTTPHeaderFieldsKey": candidate.headers]
        let asset = AVURLAsset(url: candidate.url, options: options)
        return AVPlayerItem(asset: asset)
    }

    private func attachLocalItem(_ item: AVPlayerItem) {
        clearItemObservers()
        bindItemLifecycle(item: item, remainingCandidates: [], seekToAfterReady: nil)
        player.replaceCurrentItem(with: item)
        guard !radioPaused else { return }
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func playCandidates(
        _ candidates: [AudioStreamCandidate],
        seekToAfterReady: TimeInterval?,
        autoPlay: Bool
    ) async {
        guard let current = candidates.first else {
            isLoading = false
            isPlaying = false
            if roaming { advanceRadio(); return }
            currentQualityLabel = "播放失败"
            currentShortQualityLabel = "失败"
            if errorMessage == nil {
                errorMessage = "所有候选高音质流均播放失败"
            }
            return
        }

        clearItemObservers()
        activeCandidateID = current.id
        currentQualityLabel = current.qualityLabel
        currentShortQualityLabel = current.shortQualityLabel
        currentSourceName = current.sourceName

        let token = generation
        let item = await makePlayerItem(for: current)
        guard !Task.isCancelled else { return }

        guard generation == token else { return }
        let remaining = Array(candidates.dropFirst())
        bindItemLifecycle(
            item: item,
            remainingCandidates: remaining,
            seekToAfterReady: seekToAfterReady
        )

        player.replaceCurrentItem(with: item)
        if autoPlay && !radioPaused {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        updateNowPlayingInfo()
    }

    private func bindItemLifecycle(
        item: AVPlayerItem,
        remainingCandidates: [AudioStreamCandidate],
        seekToAfterReady: TimeInterval?
    ) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.errorMessage = nil
                    let itemSeconds = observedItem.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    }
                    let targetSeek = self.pendingSeekTime ?? seekToAfterReady
                    self.pendingSeekTime = nil
                    if let targetTime = targetSeek, targetTime > 0 {
                        self.seek(to: targetTime)
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    let detailedReason = Self.formatDetailedError(error: observedItem.error, item: observedItem)
                    if !remainingCandidates.isEmpty {
                        await self.playCandidates(
                            remainingCandidates,
                            seekToAfterReady: seekToAfterReady,
                            autoPlay: true
                        )
                    } else {
                        self.isLoading = false
                        self.isPlaying = false
                        if self.roaming { self.advanceRadio(); return }
                        self.errorMessage = detailedReason
                        HapticManager.shared.notification(.error)
                    }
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
                let detailedReason = Self.formatDetailedError(error: err, item: item)
                if !remainingCandidates.isEmpty {
                    await self.playCandidates(
                        remainingCandidates,
                        seekToAfterReady: self.currentTime,
                        autoPlay: true
                    )
                } else {
                    self.isLoading = false
                    self.isPlaying = false
                    if self.roaming { self.advanceRadio(); return }
                    self.errorMessage = detailedReason
                    HapticManager.shared.notification(.error)
                }
            }
        }
    }

    private func clearItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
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
                let seconds = time.seconds
                guard seconds.isFinite, seconds >= 0 else { return }

                // AirPlay 2 完成 seek 后的短缓冲窗口内，屏蔽尚未刷新到新偏移的陈旧回调，避免滑块与歌词弹回
                if let target = self.lastSeekTargetTime,
                   let completedAt = self.lastSeekCompletionDate {
                    let elapsedSinceSeek = Date().timeIntervalSince(completedAt)
                    if elapsedSinceSeek < 1.5 && abs(seconds - target) > 2.5 {
                        return
                    }
                    if elapsedSinceSeek >= 1.5 || abs(seconds - target) <= 2.5 {
                        self.lastSeekTargetTime = nil
                        self.lastSeekCompletionDate = nil
                    }
                }

                self.recordProgress(seconds)
                self.currentTime = seconds
                self.updateActiveLyricIndex(for: seconds)
                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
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
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying {
                        self.pause()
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

                // AirPlay（如 HomePod）连接、切换或断开时，保持播放意图并立即刷新锁屏 / 控制中心 / HomePod 进度信息
                if self.isPlaying && !self.radioPaused && self.player.timeControlStatus == .paused {
                    self.player.play()
                }
                self.updateNowPlayingInfo()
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

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        let effectiveDuration = duration > 0 ? duration : track.duration
        let elapsedTime: TimeInterval = {
            if isSeekingManually || isSeekInFlight {
                return currentTime
            }
            let playerSec = player.currentTime().seconds
            if playerSec.isFinite && playerSec >= 0 {
                if let target = lastSeekTargetTime,
                   let completedAt = lastSeekCompletionDate,
                   Date().timeIntervalSince(completedAt) < 1.5,
                   abs(playerSec - target) > 2.5 {
                    return currentTime
                }
                return playerSec
            }
            return currentTime
        }()

        let effectiveRate: Double = {
            guard isPlaying, !isSeekingManually, !isSeekInFlight else { return 0.0 }
            if player.timeControlStatus == .playing {
                return player.rate > 0 ? Double(player.rate) : 1.0
            }
            return 0.0
        }()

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

        if cachedArtworkTrackID == track.id, let image = cachedArtworkImage {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func fetchArtworkForNowPlaying(track: Track) {
        guard let url = track.coverURL else {
            cachedArtworkImage = nil
            cachedArtworkTrackID = nil
            return
        }

        artworkTask = Task { [weak self] in
            var request = URLRequest(url: url)
            request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")

            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let image = UIImage(data: data),
                  !Task.isCancelled
            else { return }

            self?.cachedArtworkImage = image
            self?.cachedArtworkTrackID = track.id
            self?.updateNowPlayingInfo()
        }
    }
}
