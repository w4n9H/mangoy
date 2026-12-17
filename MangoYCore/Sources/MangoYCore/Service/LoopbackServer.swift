import Foundation
import Network

/// P5.2 §4.2：`Network.framework` 薄适配层（无 SwiftUI）：只 bind `127.0.0.1:<port>`，
/// 负责 accept / 读请求 / 限制大小与超时 / 写响应 / 回调错误；业务全在 `LocalService.handle`。
/// 单测不启监听（用 `LocalService` 纯处理器）；真机用 `curl` 验。
public final class LoopbackServer: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case starting
        case listening(port: UInt16)
        case failed(message: String)
        case stopped
    }

    public enum StartError: Error, Equatable, LocalizedError {
        case portInUse(UInt16)
        case badPort(UInt16)

        public var errorDescription: String? {
            switch self {
            case .portInUse(let port):
                return "端口 \(port) 已被占用，换一个端口再试"
            case .badPort(let port):
                return "端口 \(port) 不合法（需 1024–65535）"
            }
        }
    }

    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public let port: UInt16
    private let handler: Handler
    /// 读头超时 / 读完整个请求超时 / 交给 handler 之后的推理预算（三段分开，推理不再被 30s 掐断）
    private let headerTimeout: TimeInterval
    private let requestTimeout: TimeInterval
    private let handlerTimeout: TimeInterval
    private let queue = DispatchQueue(label: "cn.mangoy.service.loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [UUID: ConnectionContext] = [:]
    private var stateHandler: (@Sendable (State) -> Void)?
    private var stopped = false

    public init(port: UInt16,
                headerTimeout: TimeInterval = 5,
                requestTimeout: TimeInterval = 30,
                handlerTimeout: TimeInterval = 120,
                handler: @escaping Handler) {
        self.port = port
        self.headerTimeout = headerTimeout
        self.requestTimeout = requestTimeout
        self.handlerTimeout = handlerTimeout
        self.handler = handler
    }

    /// 开始监听；状态经 `onState` 回调（`.listening` / `.failed` / `.stopped`）。
    public func start(onState: @escaping @Sendable (State) -> Void) {
        lock.lock()
        stateHandler = onState
        let wasStopped = stopped
        stopped = false
        lock.unlock()
        guard !wasStopped || listener == nil else { return }
        queue.async { [weak self] in
            self?.emit(.starting)
            self?.beginListening()
        }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let activeListener = listener
        listener = nil
        let activeConnections = Array(connections.values)
        connections.removeAll()
        let handler = stateHandler
        stateHandler = nil
        lock.unlock()
        activeListener?.cancel()
        for context in activeConnections {
            context.connection.cancel()
            _ = context.markFinished()
            context.cancelTask()
        }
        handler?(.stopped)
    }

    // MARK: - 监听

    private func beginListening() {
        guard ServiceConfig.isValidPort(Int(port)) else {
            emit(.failed(message: StartError.badPort(port).errorDescription ?? "端口不合法"))
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            emit(.failed(message: StartError.badPort(port).errorDescription ?? "端口不合法"))
            return
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: nwPort)

        let nwListener: NWListener
        do {
            nwListener = try NWListener(using: parameters)
        } catch {
            emit(.failed(message: Self.message(for: error, port: port)))
            return
        }

        nwListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.emit(.listening(port: self.port))
            case .failed(let error):
                self.detach(nwListener)
                nwListener.cancel()
                self.emit(.failed(message: Self.message(for: error, port: self.port)))
            case .waiting(let error):
                // 端口被占用时 Network 常先给 `.waiting(.posix(.EADDRINUSE))`，不等它自己重试
                if Self.isAddressInUse(error) {
                    self.detach(nwListener)
                    nwListener.cancel()
                    self.emit(.failed(message: StartError.portInUse(self.port).errorDescription ?? "端口 \(self.port) 已被占用"))
                }
            default:
                break
            }
        }
        nwListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        lock.lock()
        if stopped {
            lock.unlock()
            nwListener.cancel()
            return
        }
        listener = nwListener
        lock.unlock()
        nwListener.start(queue: queue)
    }

    private func detach(_ nwListener: NWListener) {
        lock.lock()
        if listener === nwListener { listener = nil }
        lock.unlock()
    }

    private func emit(_ state: State) {
        lock.lock()
        let handler = stateHandler
        lock.unlock()
        handler?(state)
    }

    private static func isAddressInUse(_ error: NWError) -> Bool {
        if case .posix(let code) = error, code == .EADDRINUSE { return true }
        return false
    }

    private static func message(for error: Error, port: UInt16) -> String {
        if let nwError = error as? NWError, isAddressInUse(nwError) {
            return StartError.portInUse(port).errorDescription ?? "端口 \(port) 已被占用，换一个端口再试"
        }
        if let start = error as? StartError, let text = start.errorDescription { return text }
        return "端口 \(port) 启动失败：\(error.localizedDescription)"
    }

    // MARK: - 连接

    private final class ConnectionContext: @unchecked Sendable {
        let id = UUID()
        let connection: NWConnection
        private let lock = NSLock()
        private var headerDone = false
        private var dispatched = false
        private var finished = false
        private var task: Task<Void, Never>?

        init(connection: NWConnection) {
            self.connection = connection
        }

        func markHeaderDone() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished || headerDone { return false }
            headerDone = true
            return true
        }

        var isHeaderDone: Bool {
            lock.lock()
            defer { lock.unlock() }
            return headerDone
        }

        /// 请求已完整读进内存、准备交给 handler：读超时看门狗从此不再管它
        func markDispatched() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished || dispatched { return false }
            dispatched = true
            return true
        }

        var isDispatched: Bool {
            lock.lock()
            defer { lock.unlock() }
            return dispatched
        }

        func attachTask(_ task: Task<Void, Never>) {
            lock.lock()
            if finished {
                lock.unlock()
                task.cancel()
                return
            }
            self.task = task
            lock.unlock()
        }

        func cancelTask() {
            lock.lock()
            let running = task
            task = nil
            lock.unlock()
            running?.cancel()
        }

        func markFinished() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished { return false }
            finished = true
            return true
        }

        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }
    }

    private struct ParsedHead {
        let method: String
        let path: String
        let headers: [String: String]
        let contentLength: Int
    }

    private func accept(_ connection: NWConnection) {
        let context = ConnectionContext(connection: connection)
        lock.lock()
        if stopped {
            lock.unlock()
            connection.cancel()
            return
        }
        connections[context.id] = context
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.remove(context)
            default:
                break
            }
        }
        connection.start(queue: queue)

        // 三段看门狗：读头 5s；读整个请求 30s；推理交给 handlerTimeout（另给预算）
        queue.asyncAfter(deadline: .now() + headerTimeout) { [weak self, weak context] in
            guard let self, let context, !context.isHeaderDone, !context.isFinished else { return }
            self.fail(context, message: "读取请求头超时")
        }
        queue.asyncAfter(deadline: .now() + requestTimeout) { [weak self, weak context] in
            guard let self, let context, !context.isFinished, !context.isDispatched else { return }
            self.fail(context, message: "读取请求超时")
        }

        receiveHead(context, buffer: Data())
    }

    private func receiveHead(_ context: ConnectionContext, buffer: Data) {
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !context.isFinished else { return }
            if error != nil {
                self.abort(context)
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty { accumulated.append(data) }

            if let separator = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                guard context.markHeaderDone() else { return }
                let headData = accumulated.subdata(in: 0..<separator.lowerBound)
                let rest = accumulated.subdata(in: separator.upperBound..<accumulated.count)
                guard let head = Self.parseHead(headData) else {
                    self.abort(context)
                    return
                }
                if head.contentLength > LocalServiceLimits.maxBodyBytes {
                    // 超大 body 不整段读：把超限长度的占位 body 交给 handler 判 413（先过鉴权）
                    let request = HTTPRequest(
                        method: head.method,
                        path: head.path,
                        headers: head.headers,
                        body: Data(count: LocalServiceLimits.maxBodyBytes + 1)
                    )
                    self.dispatch(context, request: request)
                    return
                }
                self.receiveBody(context, head: head, body: rest, needed: head.contentLength)
                return
            }

            if accumulated.count > 16 * 1024 || isComplete {
                self.abort(context)
                return
            }
            self.receiveHead(context, buffer: accumulated)
        }
    }

    private func receiveBody(_ context: ConnectionContext, head: ParsedHead, body: Data, needed: Int) {
        if body.count >= needed {
            let payload = needed > 0 ? body.prefix(needed) : Data()
            let request = HTTPRequest(
                method: head.method,
                path: head.path,
                headers: head.headers,
                body: Data(payload)
            )
            dispatch(context, request: request)
            return
        }
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !context.isFinished else { return }
            if error != nil {
                self.abort(context)
                return
            }
            var accumulated = body
            if let data, !data.isEmpty { accumulated.append(data) }
            if accumulated.count >= needed {
                self.receiveBody(context, head: head, body: accumulated, needed: needed)
            } else if isComplete {
                self.abort(context)
            } else {
                self.receiveBody(context, head: head, body: accumulated, needed: needed)
            }
        }
    }

    private func dispatch(_ context: ConnectionContext, request: HTTPRequest) {
        guard context.markDispatched() else { return }
        let handler = self.handler
        let task = Task { [weak self] in
            let response = await handler(request)
            guard let self, !Task.isCancelled, context.markFinished() else { return }
            self.write(context, response: response)
        }
        context.attachTask(task)
        // 客户端在推理期间断开：保持一个读挂起才能收到 EOF，随之取消 handler 任务
        watchDisconnect(context)
        queue.asyncAfter(deadline: .now() + handlerTimeout) { [weak self, weak context] in
            guard let self, let context, !context.isFinished else { return }
            self.fail(context, message: "处理超时（超过 \(Int(self.handlerTimeout)) 秒）")
        }
    }

    private func watchDisconnect(_ context: ConnectionContext) {
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, isComplete, error in
            guard let self, !context.isFinished else { return }
            if let data, !data.isEmpty, !isComplete, error == nil {
                self.watchDisconnect(context)
                return
            }
            if isComplete || error != nil {
                self.fail(context, message: "客户端连接已断开")
            }
        }
    }

    /// 超时不再静默掐线：回一份 503 JSON（客户端拿到的是可读错误），并取消 handler 任务释放并发占用
    private func fail(_ context: ConnectionContext, message: String) {
        guard context.markFinished() else { return }
        context.cancelTask()
        write(context, response: .error(status: 503, code: "timeout", message: message))
    }

    private func write(_ context: ConnectionContext, response: HTTPResponse) {
        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        context.connection.send(content: payload, completion: .contentProcessed { [weak self, weak context] _ in
            guard let self, let context else { return }
            context.connection.cancel()
            self.remove(context)
        })
    }

    private func abort(_ context: ConnectionContext) {
        guard context.markFinished() else { return }
        context.cancelTask()
        context.connection.cancel()
        remove(context)
    }

    private func remove(_ context: ConnectionContext) {
        lock.lock()
        connections.removeValue(forKey: context.id)
        lock.unlock()
        // 客户端断开 / 连接失败：把 handler 任务一起取消（否则 /v1/ask 占着并发位直到模型自己超时）
        context.cancelTask()
    }

    // MARK: - HTTP 解析

    private static func parseHead(_ data: Data) -> ParsedHead? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                // 同名头保留第一个（不拼接、不回显）
                if headers[key] == nil { headers[key] = value }
            }
        }
        var contentLength = 0
        if let raw = headers.first(where: { $0.key.lowercased() == "content-length" })?.value {
            guard let parsed = Int(raw), parsed >= 0 else { return nil }
            contentLength = parsed
        }
        return ParsedHead(method: method, path: path, headers: headers, contentLength: contentLength)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }
}
