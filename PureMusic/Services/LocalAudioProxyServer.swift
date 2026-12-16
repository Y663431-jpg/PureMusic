import Foundation
import Network

/// 本地轻量 HTTP 转发代理（127.0.0.1 随机端口）。
/// 将 AVPlayer 的 Range 请求连同上游所需 User-Agent 等 Header 实时流式转发给 googlevideo.com，
/// 彻底规避 iOS AVPlayer 对 AVURLAssetHTTPHeaderFieldsKey 的兼容性限制及 -11800 报错。
final class LocalAudioProxyServer: @unchecked Sendable {
    static let shared = LocalAudioProxyServer()

    fileprivate struct StreamTarget {
        let remoteURL: URL
        let headers: [String: String]
        let contentType: String
    }

    private let queue = DispatchQueue(label: "com.personal.puremusic.localproxy", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var listeningPort: UInt16?
    private var routes: [String: StreamTarget] = [:]
    private var routeOrder: [String] = []
    private var activeHandlers: [ObjectIdentifier: ProxyConnectionHandler] = [:]

    private init() {}

    /// 启动本地代理（幂等）并注册一个远程音频流，返回可供 AVPlayer 直接播放的 http://127.0.0.1:<port>/stream/<token>.m4a 地址。
    func registerStream(
        remoteURL: URL,
        headers: [String: String],
        fileExtension: String = "m4a",
        contentType: String = "audio/mp4"
    ) async -> URL? {
        guard let port = await ensureStarted() else { return nil }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let target = StreamTarget(
            remoteURL: remoteURL,
            headers: headers,
            contentType: contentType
        )

        lock.lock()
        routes[token] = target
        routeOrder.append(token)
        // 仅保留最近 20 条路由避免内存增长
        if routeOrder.count > 20 {
            let expired = routeOrder.removeFirst()
            routes.removeValue(forKey: expired)
        }
        lock.unlock()

        return URL(string: "http://127.0.0.1:\(port)/stream/\(token).\(fileExtension)")
    }

    private func ensureStarted() async -> UInt16? {
        lock.lock()
        if let port = listeningPort, listener != nil {
            lock.unlock()
            return port
        }
        lock.unlock()

        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }

                self.lock.lock()
                if let port = self.listeningPort, self.listener != nil {
                    self.lock.unlock()
                    continuation.resume(returning: port)
                    return
                }
                self.lock.unlock()

                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: .ipv4(.loopback),
                    port: .any
                )

                do {
                    let newListener = try NWListener(using: parameters)
                    var resumed = false

                    newListener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            if let port = newListener.port?.rawValue {
                                self.lock.lock()
                                self.listener = newListener
                                self.listeningPort = port
                                self.lock.unlock()
                                if !resumed {
                                    resumed = true
                                    continuation.resume(returning: port)
                                }
                            }
                        case .failed, .cancelled:
                            self.lock.lock()
                            if self.listener === newListener {
                                self.listener = nil
                                self.listeningPort = nil
                            }
                            self.lock.unlock()
                            if !resumed {
                                resumed = true
                                continuation.resume(returning: nil)
                            }
                        default:
                            break
                        }
                    }

                    newListener.newConnectionHandler = { [weak self] connection in
                        self?.accept(connection)
                    }

                    newListener.start(queue: self.queue)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let handler = ProxyConnectionHandler(
            connection: connection,
            queue: queue,
            lookupRoute: { [weak self] token in
                guard let self else { return nil }
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.routes[token]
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

private final class ProxyConnectionHandler: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lookupRoute: (String) -> LocalAudioProxyServer.StreamTarget?
    private let onClose: (ProxyConnectionHandler) -> Void

    private var requestBuffer = Data()
    private var upstreamSession: URLSession?
    private var upstreamTask: URLSessionDataTask?
    private var isHeadRequest = false
    private var closed = false
    private var targetContentType = "audio/mp4"
    private let stateLock = NSLock()

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        lookupRoute: @escaping (String) -> LocalAudioProxyServer.StreamTarget?,
        onClose: @escaping (ProxyConnectionHandler) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.lookupRoute = lookupRoute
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
        connection.start(queue: queue)
        receiveHTTPHeader()
    }

    private func receiveHTTPHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.requestBuffer.append(data)
                if let range = self.requestBuffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headerData = self.requestBuffer.subdata(in: 0..<range.lowerBound)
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
        let path = String(parts[1])
        isHeadRequest = (method == "HEAD")

        // 解析 /stream/<token>.m4a
        let cleanPath = path.components(separatedBy: "?").first ?? path
        let lastComponent = (cleanPath as NSString).lastPathComponent
        let token = (lastComponent as NSString).deletingPathExtension

        guard !token.isEmpty, let target = lookupRoute(token) else {
            sendSimpleError(status: "404 Not Found")
            return
        }
        targetContentType = target.contentType

        // 提取 AVPlayer 的 Range 请求头
        var clientRange: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "range" {
                clientRange = val
            }
        }

        var upstreamRequest = URLRequest(url: target.remoteURL)
        upstreamRequest.httpMethod = isHeadRequest ? "HEAD" : "GET"
        upstreamRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in target.headers {
            upstreamRequest.setValue(value, forHTTPHeaderField: key)
        }
        if let clientRange {
            upstreamRequest.setValue(clientRange, forHTTPHeaderField: "Range")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1

        let session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        let task = session.dataTask(with: upstreamRequest)

        stateLock.lock()
        if closed {
            stateLock.unlock()
            session.invalidateAndCancel()
            return
        }
        self.upstreamSession = session
        self.upstreamTask = task
        stateLock.unlock()

        task.resume()
    }

    // MARK: - URLSessionDataDelegate (Stream Forward)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isClosed() else {
            completionHandler(.cancel)
            return
        }

        guard let http = response as? HTTPURLResponse else {
            sendSimpleError(status: "502 Bad Gateway")
            completionHandler(.cancel)
            return
        }

        let statusCode = http.statusCode
        let reasonPhrase = HTTPURLResponse.localizedString(forStatusCode: statusCode)
        var headerLines = ["HTTP/1.1 \(statusCode) \(reasonPhrase)"]

        let contentType: String = {
            if let ct = http.value(forHTTPHeaderField: "Content-Type"),
               ct.lowercased().contains("audio") || ct.lowercased().contains("mp4") {
                return ct
            }
            return targetContentType
        }()
        headerLines.append("Content-Type: \(contentType)")
        headerLines.append("Accept-Ranges: bytes")

        if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
            headerLines.append("Content-Range: \(contentRange)")
        }
        if let contentLength = http.value(forHTTPHeaderField: "Content-Length") {
            headerLines.append("Content-Length: \(contentLength)")
        } else if response.expectedContentLength > 0 {
            headerLines.append("Content-Length: \(response.expectedContentLength)")
        }
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")

        let headerData = Data(headerLines.joined(separator: "\r\n").utf8)
        connection.send(content: headerData, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.cleanup()
            } else if self?.isHeadRequest == true {
                self?.cleanup()
            }
        })

        completionHandler(isHeadRequest ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isClosed(), !isHeadRequest, !data.isEmpty else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.cleanup()
            }
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // 给最后一个 send 留出刷新时机后关闭连接
        connection.send(content: nil, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.cleanup()
        })
    }

    private func sendSimpleError(status: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.cleanup()
        })
    }

    private func isClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private func cleanup() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let task = upstreamTask
        let session = upstreamSession
        upstreamTask = nil
        upstreamSession = nil
        stateLock.unlock()

        task?.cancel()
        session?.invalidateAndCancel()
        connection.cancel()
        onClose(self)
    }
}
