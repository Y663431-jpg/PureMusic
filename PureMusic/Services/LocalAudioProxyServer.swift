import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

/// 本地轻量 HTTP 转发代理（127.0.0.1 随机端口）。
/// 专为 AVPlayer + AirPlay 2（HomePod）高码率无损 FLAC / 320K MP3 流式播放与拖拽优化：
/// - 共享上游 URLSession 连接池，复用 TCP/TLS Keep-Alive 连接，降低拖拽 Range 延迟；
/// - 每个客户端连接使用独立串行队列，完整支持 AVPlayer 并发多 Range 分段请求与 HEAD 探测；
/// - 完整规范返回 Accept-Ranges: bytes、Content-Type、Content-Length 与 HTTP 206 Content-Range；
/// - 兼容忽略 Range 返回 200 的上游 CDN（代理层透明切片为标准 206）；
/// - 客户端拖拽中断旧连接（Broken pipe / ECONNRESET / EOF）时毫秒级静默取消旧上游任务，绝不阻塞新请求；
/// - 内置背压流控（suspend / resume 上游 task），避免高速 FLAC 流堆积内存；
/// - 监听 iOS 前后台与 .waiting 状态并做回环端口探活，防止切后台或 Wi-Fi/4G 切网后返回失效端口导致 -1004。
final class LocalAudioProxyServer: @unchecked Sendable {
    static let shared = LocalAudioProxyServer()

    fileprivate struct StreamTarget {
        let remoteURL: URL
        let headers: [String: String]
        let contentType: String
    }

    private let listenerQueue = DispatchQueue(
        label: "com.personal.puremusic.localproxy.listener",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var listener: NWListener?
    private var listeningPort: UInt16?
    private var isListenerReady = false
    private var isStartingListener = false
    private var listenerGeneration: UInt64 = 0
    private var startupContinuations: [CheckedContinuation<UInt16?, Never>] = []
    private var routes: [String: StreamTarget] = [:]
    private var routeOrder: [String] = []
    private var knownTotalLengths: [String: Int64] = [:]
    private var activeHandlers: [ObjectIdentifier: ProxyConnectionHandler] = [:]
    private var connectionSequence: UInt64 = 0

    private let sessionDispatcher: ProxySessionDispatcher
    private let upstreamSession: URLSession

    private init() {
        let dispatcher = ProxySessionDispatcher()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false

        let delegateQueue = OperationQueue()
        delegateQueue.name = "com.personal.puremusic.localproxy.urlsession"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated

        self.sessionDispatcher = dispatcher
        self.upstreamSession = URLSession(
            configuration: config,
            delegate: dispatcher,
            delegateQueue: delegateQueue
        )

        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.verifyOrRestartIfNeeded() }
        }
        #endif
    }

    /// 启动本地代理（幂等 + 自动探活失效端口）并注册一个远程音频流，返回可供 AVPlayer 直接播放的 http://127.0.0.1:<port>/stream/<token>.<ext> 地址。
    func registerStream(
        remoteURL: URL,
        headers: [String: String],
        fileExtension: String = "m4a",
        contentType: String = "audio/mp4"
    ) async -> URL? {
        var port = await ensureStarted()
        if port == nil {
            try? await Task.sleep(for: .milliseconds(150))
            port = await ensureStarted()
        }
        guard let port else { return nil }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let target = StreamTarget(
            remoteURL: remoteURL,
            headers: headers,
            contentType: contentType
        )

        lock.lock()
        routes[token] = target
        routeOrder.append(token)
        if routeOrder.count > 24 {
            let expired = routeOrder.removeFirst()
            routes.removeValue(forKey: expired)
            knownTotalLengths.removeValue(forKey: expired)
        }
        lock.unlock()

        return URL(string: "http://127.0.0.1:\(port)/stream/\(token).\(fileExtension)")
    }

    /// 主动取消某条旧流以外的活跃传输（例如切歌时），确保旧连接立刻释放不占带宽。
    func cancelAllActiveConnections() {
        lock.lock()
        let handlers = Array(activeHandlers.values)
        lock.unlock()
        for handler in handlers {
            handler.cancelSilently()
        }
    }

    /// 主动销毁当前 NWListener（例如遇到 -1004 或系统回收监听端口后强制重建）。
    func invalidateListener() {
        lock.lock()
        let oldListener = tearDownListenerLocked()
        let pending = startupContinuations
        startupContinuations.removeAll()
        lock.unlock()

        oldListener?.stateUpdateHandler = nil
        oldListener?.newConnectionHandler = nil
        oldListener?.cancel()
        for continuation in pending {
            continuation.resume(returning: nil)
        }
    }

    /// 强制重启本地代理监听并返回新端口。
    @discardableResult
    func restart() async -> UInt16? {
        cancelAllActiveConnections()
        invalidateListener()
        return await ensureStarted()
    }

    private func verifyOrRestartIfNeeded() async {
        lock.lock()
        let port = isListenerReady ? listeningPort : nil
        lock.unlock()
        guard let port else { return }
        let alive = await probeLoopbackPort(port)
        if !alive {
            invalidateListener()
            _ = await ensureStarted()
        }
    }

    private func lookupRoute(for token: String) -> StreamTarget? {
        lock.lock()
        defer { lock.unlock() }
        return routes[token]
    }

    private func knownTotalLength(for token: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return knownTotalLengths[token]
    }

    private func recordTotalLength(_ length: Int64, for token: String) {
        guard length > 0 else { return }
        lock.lock()
        knownTotalLengths[token] = length
        lock.unlock()
    }

    private func tearDownListenerLocked() -> NWListener? {
        listenerGeneration &+= 1
        let oldListener = listener
        listener = nil
        listeningPort = nil
        isListenerReady = false
        isStartingListener = false
        return oldListener
    }

    private func ensureStarted() async -> UInt16? {
        lock.lock()
        let existingPort = (isListenerReady && listener != nil) ? listeningPort : nil
        lock.unlock()

        if let existingPort {
            if await probeLoopbackPort(existingPort) {
                return existingPort
            }
            // iOS 挂起或切网可能导致底层回环监听 socket 已失效但尚未触发 failed，立刻销毁并重建。
            invalidateListener()
        }

        return await startListenerSingleFlight()
    }

    private func startListenerSingleFlight() async -> UInt16? {
        await withCheckedContinuation { continuation in
            listenerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }

                self.lock.lock()
                if self.isListenerReady, let port = self.listeningPort, self.listener != nil {
                    self.lock.unlock()
                    continuation.resume(returning: port)
                    return
                }
                self.startupContinuations.append(continuation)
                if self.isStartingListener {
                    self.lock.unlock()
                    return
                }
                self.isStartingListener = true
                self.listenerGeneration &+= 1
                let gen = self.listenerGeneration
                self.lock.unlock()

                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: .ipv4(.loopback),
                    port: .any
                )

                do {
                    let newListener = try NWListener(using: parameters)

                    self.lock.lock()
                    guard self.listenerGeneration == gen else {
                        self.lock.unlock()
                        newListener.cancel()
                        return
                    }
                    self.listener = newListener
                    self.lock.unlock()

                    newListener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard let port = newListener.port?.rawValue else { return }
                            self.lock.lock()
                            guard self.listenerGeneration == gen else {
                                self.lock.unlock()
                                return
                            }
                            self.listeningPort = port
                            self.isListenerReady = true
                            self.isStartingListener = false
                            let pending = self.startupContinuations
                            self.startupContinuations.removeAll()
                            self.lock.unlock()
                            for c in pending {
                                c.resume(returning: port)
                            }

                        case .waiting, .failed, .cancelled:
                            // iOS 后台挂起或 Wi-Fi/4G 切换时 NWListener 常进入 .waiting，必须视作失效并清理，避免缓存死端口。
                            self.lock.lock()
                            guard self.listenerGeneration == gen else {
                                self.lock.unlock()
                                return
                            }
                            let staleListener = self.tearDownListenerLocked()
                            let pending = self.startupContinuations
                            self.startupContinuations.removeAll()
                            self.lock.unlock()

                            staleListener?.stateUpdateHandler = nil
                            staleListener?.newConnectionHandler = nil
                            staleListener?.cancel()
                            for c in pending {
                                c.resume(returning: nil)
                            }

                        default:
                            break
                        }
                    }

                    newListener.newConnectionHandler = { [weak self] connection in
                        self?.accept(connection)
                    }

                    newListener.start(queue: self.listenerQueue)

                    // 启动超时保护：防止极端情况下 NWListener 长时间停留在 setup 导致调用方永久挂起
                    self.listenerQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                        guard let self else { return }
                        self.lock.lock()
                        guard self.listenerGeneration == gen, self.isStartingListener else {
                            self.lock.unlock()
                            return
                        }
                        let timedOutListener = self.tearDownListenerLocked()
                        let pending = self.startupContinuations
                        self.startupContinuations.removeAll()
                        self.lock.unlock()

                        timedOutListener?.stateUpdateHandler = nil
                        timedOutListener?.newConnectionHandler = nil
                        timedOutListener?.cancel()
                        for c in pending {
                            c.resume(returning: nil)
                        }
                    }
                } catch {
                    self.lock.lock()
                    let pending: [CheckedContinuation<UInt16?, Never>]
                    if self.listenerGeneration == gen {
                        _ = self.tearDownListenerLocked()
                        pending = self.startupContinuations
                        self.startupContinuations.removeAll()
                    } else {
                        pending = []
                    }
                    self.lock.unlock()
                    for c in pending {
                        c.resume(returning: nil)
                    }
                }
            }
        }
    }

    /// 毫秒级回环端口探活：验证 127.0.0.1:<port> 当前确实在正常接受 TCP 连接。
    private func probeLoopbackPort(_ port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(
                host: .ipv4(.loopback),
                port: nwPort,
                using: .tcp
            )
            let probeLock = NSLock()
            var completed = false

            let finish: (Bool) -> Void = { isAlive in
                probeLock.lock()
                guard !completed else {
                    probeLock.unlock()
                    return
                }
                completed = true
                probeLock.unlock()

                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: isAlive)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .waiting, .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: self.listenerQueue)
            self.listenerQueue.asyncAfter(deadline: .now() + 0.35) {
                finish(false)
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        connectionSequence &+= 1
        let connID = connectionSequence
        lock.unlock()

        let connectionQueue = DispatchQueue(
            label: "com.personal.puremusic.localproxy.conn.\(connID)",
            qos: .userInitiated
        )

        let handler = ProxyConnectionHandler(
            connection: connection,
            connectionQueue: connectionQueue,
            upstreamSession: upstreamSession,
            dispatcher: sessionDispatcher,
            lookupRoute: { [weak self] token in
                self?.lookupRoute(for: token)
            },
            lookupTotalLength: { [weak self] token in
                self?.knownTotalLength(for: token)
            },
            recordTotalLength: { [weak self] token, length in
                self?.recordTotalLength(length, for: token)
            },
            onClose: { [weak self] finishedHandler in
                guard let self else { return }
                self.lock.lock()
                self.activeHandlers.removeValue(forKey: ObjectIdentifier(finishedHandler))
                self.lock.unlock()
            }
        )

        lock.lock()
        activeHandlers[ObjectIdentifier(handler)] = handler
        lock.unlock()

        handler.start()
    }
}

// MARK: - Byte Range Parsing

private struct ParsedByteRange {
    let start: Int64?
    let end: Int64?

    /// 解析 HTTP Range 头（例如 "bytes=0-1"、"bytes=1048576-"、"bytes=-1024"）。
    static func parse(_ header: String) -> ParsedByteRange? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6))
            .split(separator: ",")
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        guard !spec.isEmpty, let dashIndex = spec.firstIndex(of: "-") else { return nil }

        let startPart = String(spec[..<dashIndex]).trimmingCharacters(in: .whitespaces)
        let endPart = String(spec[spec.index(after: dashIndex)...]).trimmingCharacters(in: .whitespaces)

        if startPart.isEmpty, let suffix = Int64(endPart), suffix > 0 {
            return ParsedByteRange(start: nil, end: suffix)
        }
        guard let startVal = Int64(startPart), startVal >= 0 else { return nil }
        if endPart.isEmpty {
            return ParsedByteRange(start: startVal, end: nil)
        }
        guard let endVal = Int64(endPart), endVal >= startVal else { return nil }
        return ParsedByteRange(start: startVal, end: endVal)
    }

    func resolve(totalLength: Int64) -> (start: Int64, end: Int64)? {
        guard totalLength > 0 else { return nil }
        if let start {
            guard start < totalLength else { return nil }
            let resolvedEnd = min(end ?? (totalLength - 1), totalLength - 1)
            guard resolvedEnd >= start else { return nil }
            return (start, resolvedEnd)
        } else if let suffix = end, suffix > 0 {
            let resolvedStart = max(0, totalLength - suffix)
            return (resolvedStart, totalLength - 1)
        }
        return nil
    }
}

private struct ParsedContentRange {
    let start: Int64
    let end: Int64
    let total: Int64?

    /// 解析 HTTP Content-Range 头（例如 "bytes 0-1023/5242880" 或 "bytes 0-1023/*"）。
    static func parse(_ header: String) -> ParsedContentRange? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let body = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        let slashParts = body.split(separator: "/", maxSplits: 1)
        guard slashParts.count == 2 else { return nil }
        let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1)
        guard rangeParts.count == 2,
              let start = Int64(rangeParts[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(rangeParts[1].trimmingCharacters(in: .whitespaces)),
              end >= start
        else { return nil }

        let totalStr = slashParts[1].trimmingCharacters(in: .whitespaces)
        let total = (totalStr == "*") ? nil : Int64(totalStr)
        return ParsedContentRange(start: start, end: end, total: total)
    }
}

// MARK: - Shared URLSession Delegate Dispatcher

private final class ProxySessionDispatcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [Int: ProxyConnectionHandler] = [:]

    func register(_ handler: ProxyConnectionHandler, for task: URLSessionTask) {
        lock.lock()
        handlers[task.taskIdentifier] = handler
        lock.unlock()
    }

    func unregister(taskIdentifier: Int) {
        lock.lock()
        handlers.removeValue(forKey: taskIdentifier)
        lock.unlock()
    }

    private func handler(for task: URLSessionTask) -> ProxyConnectionHandler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[task.taskIdentifier]
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let handler = handler(for: task) else {
            completionHandler(nil)
            return
        }
        completionHandler(handler.redirectedRequest(from: request, originalTask: task))
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let handler = handler(for: dataTask) else {
            completionHandler(.cancel)
            return
        }
        handler.handleUpstreamResponse(dataTask: dataTask, response: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(for: dataTask)?.handleUpstreamData(dataTask: dataTask, data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let target = handler(for: task)
        unregister(taskIdentifier: task.taskIdentifier)
        target?.handleUpstreamComplete(task: task, error: error)
    }
}

// MARK: - Per-Connection Stream Handler

private final class ProxyConnectionHandler: @unchecked Sendable {
    private static let highWaterMarkBytes = 2_097_152  // 2 MB 背压阈值
    private static let lowWaterMarkBytes = 524_288     // 512 KB 恢复阈值

    private let connection: NWConnection
    private let connectionQueue: DispatchQueue
    private let upstreamSession: URLSession
    private let dispatcher: ProxySessionDispatcher
    private let lookupRoute: (String) -> LocalAudioProxyServer.StreamTarget?
    private let lookupTotalLength: (String) -> Int64?
    private let recordTotalLength: (String, Int64) -> Void
    private let onClose: (ProxyConnectionHandler) -> Void

    private let stateLock = NSLock()
    private var closed = false
    private var activeTask: URLSessionDataTask?
    private var isTaskSuspended = false
    private var pendingSendBytes: Int = 0

    // 请求上下文（在 connectionQueue 中初始化，后续只读或受 stateLock 保护）
    private var requestBuffer = Data()
    private var currentToken: String = ""
    private var currentTarget: LocalAudioProxyServer.StreamTarget?
    private var isHeadRequest = false
    private var isHeadFallbackProbe = false
    private var clientRangeHeader: String?
    private var parsedClientRange: ParsedByteRange?

    // 当上游忽略 Range 返回 200 OK 时，本地按字节切片模拟标准 206 Partial Content
    private var manualSliceEnabled = false
    private var manualSliceStart: Int64 = 0
    private var manualSliceEnd: Int64 = 0
    private var upstreamByteCursor: Int64 = 0
    private var finishedManualSlice = false

    init(
        connection: NWConnection,
        connectionQueue: DispatchQueue,
        upstreamSession: URLSession,
        dispatcher: ProxySessionDispatcher,
        lookupRoute: @escaping (String) -> LocalAudioProxyServer.StreamTarget?,
        lookupTotalLength: @escaping (String) -> Int64?,
        recordTotalLength: @escaping (String, Int64) -> Void,
        onClose: @escaping (ProxyConnectionHandler) -> Void
    ) {
        self.connection = connection
        self.connectionQueue = connectionQueue
        self.upstreamSession = upstreamSession
        self.dispatcher = dispatcher
        self.lookupRoute = lookupRoute
        self.lookupTotalLength = lookupTotalLength
        self.recordTotalLength = recordTotalLength
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.cleanup()
            default:
                break
            }
        }
        connection.start(queue: connectionQueue)
        receiveHTTPHeader()
    }

    func cancelSilently() {
        cleanup()
    }

    // MARK: - Client HTTP Request Parsing

    private func receiveHTTPHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed() else { return }
            if let data, !data.isEmpty {
                self.requestBuffer.append(data)
                if let range = self.requestBuffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headerData = self.requestBuffer.subdata(in: 0..<range.lowerBound)
                    self.requestBuffer.removeAll(keepingCapacity: false)
                    self.handleHTTPHeader(headerData)
                    return
                }
            }
            if isComplete || error != nil || self.requestBuffer.count > 65_536 {
                self.cleanup()
                return
            }
            self.receiveHTTPHeader()
        }
    }

    /// 持续监听客户端连接异常断开（AVPlayer 拖拽中断旧连接时常直接 RST），第一时间静默终止上游请求。
    /// 注意：对端仅半关闭写端（isComplete == true 且 error == nil）时不应误杀正在等待响应的合法连接。
    private func monitorClientDisconnect() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self, !self.isClosed() else { return }
            if error != nil {
                self.cleanup()
                return
            }
            if isComplete {
                return
            }
            self.monitorClientDisconnect()
        }
    }

    private func handleHTTPHeader(_ headerData: Data) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendSimpleError(status: "400 Bad Request")
            return
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleError(status: "400 Bad Request")
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleError(status: "400 Bad Request")
            return
        }

        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            sendSimpleError(status: "405 Method Not Allowed")
            return
        }

        let path = String(parts[1])
        isHeadRequest = (method == "HEAD")

        let cleanPath = path.components(separatedBy: "?").first ?? path
        let lastComponent = (cleanPath as NSString).lastPathComponent
        let token = (lastComponent as NSString).deletingPathExtension

        guard !token.isEmpty, let target = lookupRoute(token) else {
            sendSimpleError(status: "404 Not Found")
            return
        }

        currentToken = token
        currentTarget = target

        // 提取客户端 Range 头
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "range" {
                clientRangeHeader = val
                parsedClientRange = ParsedByteRange.parse(val)
            }
        }

        // 立刻开始监听客户端断连信号（Broken pipe / FIN / RST）
        monitorClientDisconnect()

        // 若是 HEAD 且已缓存该流的准确总长度，直接零延迟响应
        if isHeadRequest, let cachedTotal = lookupTotalLength(token), cachedTotal > 0 {
            sendHeadSuccess(totalLength: cachedTotal, contentType: target.contentType)
            return
        }

        startUpstreamTask(
            for: target,
            method: isHeadRequest ? "HEAD" : "GET",
            rangeHeader: isHeadRequest ? nil : clientRangeHeader,
            isHeadFallback: false
        )
    }

    private func startUpstreamTask(
        for target: LocalAudioProxyServer.StreamTarget,
        method: String,
        rangeHeader: String?,
        isHeadFallback: Bool
    ) {
        var upstreamRequest = URLRequest(url: target.remoteURL)
        upstreamRequest.httpMethod = method
        upstreamRequest.cachePolicy = .reloadIgnoringLocalCacheData
        upstreamRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in target.headers {
            upstreamRequest.setValue(value, forHTTPHeaderField: key)
        }
        if let rangeHeader {
            upstreamRequest.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        let task = upstreamSession.dataTask(with: upstreamRequest)

        stateLock.lock()
        if closed {
            stateLock.unlock()
            task.cancel()
            return
        }
        let previousTask = activeTask
        activeTask = task
        isHeadFallbackProbe = isHeadFallback
        isTaskSuspended = false
        stateLock.unlock()

        if let previousTask {
            dispatcher.unregister(taskIdentifier: previousTask.taskIdentifier)
            previousTask.cancel()
        }

        dispatcher.register(self, for: task)
        task.resume()
    }

    // MARK: - Redirect Preservation

    func redirectedRequest(from newRequest: URLRequest, originalTask: URLSessionTask) -> URLRequest? {
        guard !isClosed() else { return nil }
        var adjusted = newRequest
        adjusted.cachePolicy = .reloadIgnoringLocalCacheData
        adjusted.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        if let originalHeaders = originalTask.originalRequest?.allHTTPHeaderFields {
            if adjusted.value(forHTTPHeaderField: "Range") == nil,
               let range = originalHeaders["Range"] {
                adjusted.setValue(range, forHTTPHeaderField: "Range")
            }
            if adjusted.value(forHTTPHeaderField: "User-Agent") == nil,
               let ua = originalHeaders["User-Agent"] {
                adjusted.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            if adjusted.value(forHTTPHeaderField: "Referer") == nil,
               let referer = originalHeaders["Referer"] {
                adjusted.setValue(referer, forHTTPHeaderField: "Referer")
            }
        }
        return adjusted
    }

    // MARK: - Upstream Callbacks (Called from URLSession Delegate Queue)

    func handleUpstreamResponse(
        dataTask: URLSessionDataTask,
        response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isClosed(), isCurrentTask(dataTask) else {
            completionHandler(.cancel)
            return
        }

        guard let http = response as? HTTPURLResponse, let target = currentTarget else {
            completionHandler(.cancel)
            connectionQueue.async { [weak self] in
                self?.sendSimpleError(status: "502 Bad Gateway")
            }
            return
        }

        let statusCode = http.statusCode
        let upstreamContentRangeRaw = http.value(forHTTPHeaderField: "Content-Range")
        let parsedUpstreamCR = upstreamContentRangeRaw.flatMap { ParsedContentRange.parse($0) }
        let upstreamContentLength = Self.parseContentLength(http: http, response: response)

        // 记录该流的完整总长度，便于后续 HEAD 探测和 Range 校验
        if let total = parsedUpstreamCR?.total, total > 0 {
            recordTotalLength(currentToken, total)
        } else if statusCode == 200, let len = upstreamContentLength, len > 0 {
            recordTotalLength(currentToken, len)
        }

        // 处理 HEAD 请求（包括上游不支持 HEAD 时降级为 GET bytes=0-0 探活）
        if isHeadRequest {
            completionHandler(.cancel)
            let fallbackAlreadyTried = isHeadFallback()
            let knownTotal = parsedUpstreamCR?.total
                ?? (statusCode == 200 ? upstreamContentLength : nil)
                ?? lookupTotalLength(currentToken)

            if (statusCode == 200 || statusCode == 206), let total = knownTotal, total > 0 {
                connectionQueue.async { [weak self] in
                    self?.sendHeadSuccess(totalLength: total, contentType: target.contentType)
                }
                return
            }

            if !fallbackAlreadyTried {
                connectionQueue.async { [weak self] in
                    guard let self, !self.isClosed() else { return }
                    self.startUpstreamTask(
                        for: target,
                        method: "GET",
                        rangeHeader: "bytes=0-0",
                        isHeadFallback: true
                    )
                }
                return
            }

            // 兜底直接返回 HEAD 头（即使未知长度）
            connectionQueue.async { [weak self] in
                self?.sendHeadSuccess(totalLength: knownTotal, contentType: target.contentType)
            }
            return
        }

        // 客户端发送了 Range，但上游忽略 Range 直接返回 200 OK：本地切片为规范 206 Partial Content
        if let requestedRange = parsedClientRange, statusCode == 200 {
            let totalLength = upstreamContentLength ?? lookupTotalLength(currentToken)
            if let totalLength, totalLength > 0 {
                guard let resolved = requestedRange.resolve(totalLength: totalLength) else {
                    completionHandler(.cancel)
                    connectionQueue.async { [weak self] in
                        self?.sendRangeNotSatisfiable(totalLength: totalLength)
                    }
                    return
                }

                let sliceLength = resolved.end - resolved.start + 1
                let headerLines = [
                    "HTTP/1.1 206 Partial Content",
                    "Content-Type: \(target.contentType)",
                    "Accept-Ranges: bytes",
                    "Content-Range: bytes \(resolved.start)-\(resolved.end)/\(totalLength)",
                    "Content-Length: \(sliceLength)",
                    "Connection: close",
                    "",
                    ""
                ]
                let headerData = Data(headerLines.joined(separator: "\r\n").utf8)

                connectionQueue.async { [weak self] in
                    guard let self, !self.isClosed() else { return }
                    self.manualSliceEnabled = true
                    self.manualSliceStart = resolved.start
                    self.manualSliceEnd = resolved.end
                    self.upstreamByteCursor = 0
                    self.finishedManualSlice = false
                    self.enqueueSend(headerData, isComplete: false)
                }
                completionHandler(.allow)
                return
            }
        }

        // 标准透传响应（206 Partial Content / 200 OK / 4xx / 5xx）
        let reasonPhrase = HTTPURLResponse.localizedString(forStatusCode: statusCode)
        var headerLines = [
            "HTTP/1.1 \(statusCode) \(reasonPhrase)",
            "Content-Type: \(target.contentType)",
            "Accept-Ranges: bytes"
        ]

        if let contentRange = upstreamContentRangeRaw {
            headerLines.append("Content-Range: \(contentRange)")
        }

        // 准确计算 Content-Length：优先上游 header，缺失时从 Content-Range 精确推导
        let resolvedContentLength: Int64? = {
            if let len = upstreamContentLength, len >= 0 {
                return len
            }
            if let cr = parsedUpstreamCR {
                return cr.end - cr.start + 1
            }
            return nil
        }()
        if let resolvedContentLength {
            headerLines.append("Content-Length: \(resolvedContentLength)")
        }

        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")

        let headerData = Data(headerLines.joined(separator: "\r\n").utf8)
        connectionQueue.async { [weak self] in
            self?.enqueueSend(headerData, isComplete: false)
        }
        completionHandler(.allow)
    }

    func handleUpstreamData(dataTask: URLSessionDataTask, data: Data) {
        guard !isClosed(), !isHeadRequest, !data.isEmpty, isCurrentTask(dataTask) else { return }

        connectionQueue.async { [weak self] in
            guard let self, !self.isClosed(), self.isCurrentTask(dataTask) else { return }

            if self.manualSliceEnabled {
                self.forwardManuallySlicedData(data, task: dataTask)
            } else {
                self.enqueueSend(data, isComplete: false)
            }
        }
    }

    func handleUpstreamComplete(task: URLSessionTask, error: Error?) {
        guard !isClosed(), isCurrentTask(task) else { return }

        if isHeadRequest {
            // HEAD 正常响应后我们会主动 cancel 上游 task；若是真实网络错误（非取消），则优雅返回错误并关闭。
            if let nsError = error as NSError?,
               !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                connectionQueue.async { [weak self] in
                    guard let self, !self.isClosed(), self.isCurrentTask(task) else { return }
                    self.sendSimpleError(status: "502 Bad Gateway")
                }
            }
            return
        }

        connectionQueue.async { [weak self] in
            guard let self, !self.isClosed(), self.isCurrentTask(task) else { return }
            if self.finishedManualSlice {
                return
            }
            if error != nil {
                // 上游中断或被取消：静默清理连接
                self.cleanup()
                return
            }
            self.enqueueSend(nil, isComplete: true)
        }
    }

    // MARK: - Manual 206 Slicing (Fallback for Non-Range Upstreams)

    private func forwardManuallySlicedData(_ data: Data, task: URLSessionDataTask) {
        guard !finishedManualSlice else { return }

        let chunkStart = upstreamByteCursor
        let chunkEnd = chunkStart + Int64(data.count) - 1
        upstreamByteCursor = chunkEnd + 1

        // 尚未到达目标起始偏移
        if chunkEnd < manualSliceStart {
            return
        }

        let overlapStart = max(chunkStart, manualSliceStart)
        let overlapEnd = min(chunkEnd, manualSliceEnd)

        if overlapStart <= overlapEnd {
            let lower = Int(overlapStart - chunkStart)
            let upper = Int(overlapEnd - chunkStart) + 1
            let slice = data.subdata(in: lower..<upper)
            let reachedEnd = overlapEnd >= manualSliceEnd

            if reachedEnd {
                finishedManualSlice = true
                enqueueSend(slice, isComplete: true)
                // 已发完客户端请求的精确区间，立刻静默取消剩余上游下载
                dispatcher.unregister(taskIdentifier: task.taskIdentifier)
                task.cancel()
            } else {
                enqueueSend(slice, isComplete: false)
            }
        } else if chunkStart > manualSliceEnd {
            finishedManualSlice = true
            enqueueSend(nil, isComplete: true)
            dispatcher.unregister(taskIdentifier: task.taskIdentifier)
            task.cancel()
        }
    }

    // MARK: - Socket Sending with Backpressure & Silent Broken-Pipe Handling

    private func enqueueSend(_ data: Data?, isComplete: Bool) {
        guard !isClosed() else { return }

        let byteCount = data?.count ?? 0
        if byteCount > 0 {
            adjustBackpressure(deltaBytes: byteCount)
        }

        connection.send(
            content: data,
            contentContext: isComplete ? .finalMessage : .defaultMessage,
            isComplete: isComplete,
            completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if byteCount > 0 {
                    self.adjustBackpressure(deltaBytes: -byteCount)
                }
                if error != nil {
                    // 客户端拖拽/关闭连接产生的 EPIPE / ECONNRESET / ECANCELED：静默清理
                    self.cleanup()
                } else if isComplete {
                    self.cleanup()
                }
            }
        )
    }

    private func adjustBackpressure(deltaBytes: Int) {
        var taskToSuspend: URLSessionDataTask?
        var taskToResume: URLSessionDataTask?

        stateLock.lock()
        pendingSendBytes = max(0, pendingSendBytes + deltaBytes)
        if !closed, let task = activeTask {
            if !isTaskSuspended && pendingSendBytes >= Self.highWaterMarkBytes {
                isTaskSuspended = true
                taskToSuspend = task
            } else if isTaskSuspended && pendingSendBytes <= Self.lowWaterMarkBytes {
                isTaskSuspended = false
                taskToResume = task
            }
        }
        stateLock.unlock()

        taskToSuspend?.suspend()
        taskToResume?.resume()
    }

    private func sendHeadSuccess(totalLength: Int64?, contentType: String) {
        guard !isClosed() else { return }
        var lines = [
            "HTTP/1.1 200 OK",
            "Content-Type: \(contentType)",
            "Accept-Ranges: bytes"
        ]
        if let totalLength, totalLength >= 0 {
            lines.append("Content-Length: \(totalLength)")
        }
        lines.append("Connection: close")
        lines.append("")
        lines.append("")
        enqueueSend(Data(lines.joined(separator: "\r\n").utf8), isComplete: true)
    }

    private func sendRangeNotSatisfiable(totalLength: Int64) {
        let response = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalLength)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        enqueueSend(Data(response.utf8), isComplete: true)
    }

    private func sendSimpleError(status: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        enqueueSend(Data(response.utf8), isComplete: true)
    }

    // MARK: - State Helpers & Silent Cleanup

    private static func parseContentLength(http: HTTPURLResponse, response: URLResponse) -> Int64? {
        if let raw = http.value(forHTTPHeaderField: "Content-Length")?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Int64(raw), parsed >= 0 {
            return parsed
        }
        if response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        return nil
    }

    private func isClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private func isHeadFallback() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isHeadFallbackProbe
    }

    private func isCurrentTask(_ task: URLSessionTask) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeTask?.taskIdentifier == task.taskIdentifier
    }

    private func cleanup() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let task = activeTask
        activeTask = nil
        isTaskSuspended = false
        pendingSendBytes = 0
        stateLock.unlock()

        if let task {
            dispatcher.unregister(taskIdentifier: task.taskIdentifier)
            task.cancel()
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(self)
    }
}
