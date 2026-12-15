import CoreFoundation
import Foundation

public enum LocalServiceLimits {
    public static let maxBodyBytes = 64 * 1024
    public static let maxQuestionLength = 2000
    public static let maxRecordedQueryLength = 200
    public static let defaultSearchLimit = 20
    public static let searchLimitRange = 1...50
}

/// P5.2 §4.2：纯 HTTP 处理器（无 socket，可在 `swift test` 里直接测）。
/// 负责鉴权 / 路由 / 读取范围 / 错误形状 / 调用记录；`/v1/ask` 复用 P5.1 的 `RAGAnswerEngine`。
public final class LocalService: @unchecked Sendable {
    public typealias CompleterProvider = @Sendable () throws -> TextCompleter

    private let store: CanvasStore
    private let log: CallLogStore
    private let completerProvider: CompleterProvider
    private let ragConfigProvider: @Sendable () -> RAGConfig
    private let now: @Sendable () -> Date
    public let version: String

    private let lock = NSLock()
    private var token: ServiceToken
    private var config: ServiceConfig
    private var askInFlight = false

    public init(
        store: CanvasStore,
        log: CallLogStore,
        token: ServiceToken,
        config: ServiceConfig = .default,
        version: String = "0.0.0",
        ragConfig: @escaping @Sendable () -> RAGConfig = { .default },
        completerProvider: @escaping CompleterProvider,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.log = log
        self.token = token
        self.config = config
        self.version = version
        self.ragConfigProvider = ragConfig
        self.completerProvider = completerProvider
        self.now = now
    }

    /// 重新生成口令：新请求立即用新口令，进行中的请求仍按旧口令收尾。
    public func update(token newToken: ServiceToken) {
        lock.lock()
        token = newToken
        lock.unlock()
    }

    /// 设置页改端口 / 允许读取后同步给处理器。
    public func update(config newConfig: ServiceConfig) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    // MARK: - 入口

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let start = now()
        let path = Self.normalizedPath(request.path)
        let routeKind = Self.routeKind(path)
        let snapshot = currentSnapshot()
        let scopeText = await MainActor.run { self.configuredScopeText(snapshot.config) }

        // /v1/health 免 token（§9 #5 拍板）：只返回版本与 capabilities，不含任何库内容
        if path == "/v1/health" {
            guard request.method.uppercased() == "GET" else {
                return await respond(
                    .error(status: 405, code: "method_not_allowed", message: "该端点只支持 GET",
                           headers: ["Allow": "GET"]),
                    kind: .health, query: nil, scope: scopeText, outcome: .failed,
                    detail: "405 方法不允许", headers: request.headers, start: start
                )
            }
            let payload: [String: Any] = [
                "ok": true,
                "app": "mangoy",
                "version": version,
                "capabilities": ["search": true, "ask": true]
            ]
            return await respond(
                .json(status: 200, object: payload),
                kind: .health, query: nil, scope: scopeText, outcome: .ok,
                detail: "OK", headers: request.headers, start: start
            )
        }

        // 其余 /v1/* 一律要 Bearer token
        guard let presented = request.bearerToken, snapshot.token.matches(presented) else {
            return await respondError(
                status: 401, code: "unauthorized", message: "需要有效的访问口令",
                kind: routeKind, query: nil, scope: scopeText, outcome: .denied,
                detail: "401 口令无效", headers: request.headers, start: start
            )
        }

        guard request.body.count <= LocalServiceLimits.maxBodyBytes else {
            return await respondError(
                status: 413, code: "payload_too_large", message: "请求体不能超过 64 KB",
                kind: routeKind, query: nil, scope: scopeText, outcome: .failed,
                detail: "413 请求体过大", headers: request.headers, start: start
            )
        }

        switch path {
        case "/v1/search":
            guard request.method.uppercased() == "POST" else {
                return await respondError(
                    status: 405, code: "method_not_allowed", message: "该端点只支持 POST", allow: "POST",
                    kind: .search, query: nil, scope: scopeText, outcome: .failed,
                    detail: "405 方法不允许", headers: request.headers, start: start
                )
            }
            return await handleSearch(request, config: snapshot.config, scopeText: scopeText, start: start)

        case "/v1/ask":
            guard request.method.uppercased() == "POST" else {
                return await respondError(
                    status: 405, code: "method_not_allowed", message: "该端点只支持 POST", allow: "POST",
                    kind: .ask, query: nil, scope: scopeText, outcome: .failed,
                    detail: "405 方法不允许", headers: request.headers, start: start
                )
            }
            return await handleAsk(request, config: snapshot.config, scopeText: scopeText, start: start)

        default:
            return await respondError(
                status: 404, code: "not_found", message: "没有这个端点",
                kind: .other, query: nil, scope: scopeText, outcome: .failed,
                detail: "404 路径不存在", headers: request.headers, start: start
            )
        }
    }

    // MARK: - /v1/search

    private func handleSearch(
        _ request: HTTPRequest,
        config: ServiceConfig,
        scopeText: String,
        start: Date
    ) async -> HTTPResponse {
        guard let object = Self.parseJSONObject(request.body) else {
            return await respondError(
                status: 400, code: "bad_json", message: "请求体不是合法 JSON 对象",
                kind: .search, query: nil, scope: scopeText, outcome: .failed,
                detail: "400 请求体不是合法 JSON", headers: request.headers, start: start
            )
        }
        guard let rawQuery = object["query"] as? String else {
            return await respondError(
                status: 400, code: "invalid_query", message: "query 不能为空",
                kind: .search, query: nil, scope: scopeText, outcome: .failed,
                detail: "400 query 缺失", headers: request.headers, start: start
            )
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return await respondError(
                status: 400, code: "invalid_query", message: "query 不能为空",
                kind: .search, query: nil, scope: scopeText, outcome: .failed,
                detail: "400 query 为空", headers: request.headers, start: start
            )
        }
        let recordedQuery = ServiceCall.truncatedQuery(query)
        let limit = Self.parseLimit(object["limit"])

        var requestedTag: TagID?
        if let rawTag = object["tag"], !(rawTag is NSNull) {
            guard let tagText = rawTag as? String, let uuid = UUID(uuidString: tagText) else {
                return await respondError(
                    status: 400, code: "unknown_tag", message: "标签不存在",
                    kind: .search, query: recordedQuery, scope: scopeText, outcome: .failed,
                    detail: "400 标签不存在", headers: request.headers, start: start
                )
            }
            requestedTag = TagID(raw: uuid)
        }

        let tagForResolve = requestedTag
        let decision = await MainActor.run {
            self.resolve(config: config, requestedTag: tagForResolve)
        }
        switch decision {
        case .unknownTag:
            return await respondError(
                status: 400, code: "unknown_tag", message: "标签不存在",
                kind: .search, query: recordedQuery, scope: scopeText, outcome: .failed,
                detail: "400 标签不存在", headers: request.headers, start: start
            )

        case .scopeDenied:
            return await respondError(
                status: 403, code: "scope_denied", message: "请求的标签超出允许读取的范围",
                kind: .search, query: recordedQuery, scope: scopeText, outcome: .denied,
                detail: "403 超出允许范围", headers: request.headers, start: start
            )

        case .allowed(let scope):
            let hits = await MainActor.run {
                ServiceSearch.run(query: query, allowedCanvasIDs: scope.canvasIDs, limit: limit, in: self.store)
            }
            let payload: [String: Any] = [
                "hits": hits.map(Self.hitJSON),
                "scope": [
                    "canvasCount": scope.canvasCount,
                    "description": scope.scopeText
                ]
            ]
            return await respond(
                .json(status: 200, object: payload),
                kind: .search, query: recordedQuery, scope: scope.scopeText, outcome: .ok,
                detail: "\(hits.count) 条命中", headers: request.headers, start: start
            )
        }
    }

    // MARK: - /v1/ask

    private func handleAsk(
        _ request: HTTPRequest,
        config: ServiceConfig,
        scopeText: String,
        start: Date
    ) async -> HTTPResponse {
        guard let object = Self.parseJSONObject(request.body) else {
            return await respondError(
                status: 400, code: "bad_json", message: "请求体不是合法 JSON 对象",
                kind: .ask, query: nil, scope: scopeText, outcome: .failed,
                detail: "400 请求体不是合法 JSON", headers: request.headers, start: start
            )
        }
        guard let rawQuestion = object["question"] as? String else {
            return await respondError(
                status: 400, code: "invalid_question", message: "question 不能为空，也不超过 2000 字",
                kind: .ask, query: nil, scope: scopeText, outcome: .failed,
                detail: "400 question 缺失", headers: request.headers, start: start
            )
        }
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= LocalServiceLimits.maxQuestionLength else {
            return await respondError(
                status: 400, code: "invalid_question", message: "question 不能为空，也不超过 2000 字",
                kind: .ask, query: ServiceCall.truncatedQuery(question.isEmpty ? nil : question),
                scope: scopeText, outcome: .failed, detail: "400 question 为空或超长",
                headers: request.headers, start: start
            )
        }
        let recordedQuery = ServiceCall.truncatedQuery(question)

        let decision = await MainActor.run {
            self.resolve(config: config, requestedTag: nil)
        }
        guard case .allowed(let scope) = decision else {
            return await respondError(
                status: 403, code: "scope_denied", message: "请求超出允许读取的范围",
                kind: .ask, query: recordedQuery, scope: scopeText, outcome: .denied,
                detail: "403 超出允许范围", headers: request.headers, start: start
            )
        }

        // 同一时刻只处理 1 个 /v1/ask；第二个并发 → 429 busy
        guard tryAcquireAsk() else {
            return await respondError(
                status: 429, code: "busy", message: "正在处理另一个提问，请稍后再试",
                kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                detail: "429 正在处理另一个提问", headers: request.headers, start: start
            )
        }
        defer { releaseAsk() }

        // 模型按需解析：零命中 / 范围为空时根本不该碰模型（不因无 key 变 502）
        let completer = LazyCompleter(provider: completerProvider)
        let engine = RAGAnswerEngine(config: ragConfigProvider())
        do {
            let answer = try await engine.answer(
                question: question,
                scope: scope.askScope,
                in: store,
                completer: completer
            )
            let payload = Self.answerJSON(answer, scope: scope)
            let outcome: ServiceCall.Outcome = answer.verdict == .answered ? .ok : .refused
            let detail: String
            if answer.verdict == .answered {
                detail = "回答 · \(answer.citations.count) 条引用"
            } else {
                detail = "拒答 · \(Self.refusalDetail(answer.reason))"
            }
            return await respond(
                .json(status: 200, object: payload),
                kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: outcome,
                detail: detail, headers: request.headers, start: start
            )
        } catch let error as RAGError {
            switch error {
            case .emptyQuestion:
                return await respondError(
                    status: 400, code: "invalid_question", message: error.errorDescription ?? "question 无效",
                    kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                    detail: "400 question 无效", headers: request.headers, start: start
                )
            case .modelUnavailable(let why):
                return await respondError(
                    status: 502, code: "model_failed", message: why,
                    kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                    detail: "502 模型不可用", headers: request.headers, start: start
                )
            case .modelFailed(let why):
                return await respondError(
                    status: 502, code: "model_failed", message: why,
                    kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                    detail: "502 模型失败", headers: request.headers, start: start
                )
            case .badOutput(let why):
                return await respondError(
                    status: 502, code: "model_failed", message: why,
                    kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                    detail: "502 模型输出无法校验", headers: request.headers, start: start
                )
            case .cancelled:
                return await respondError(
                    status: 502, code: "model_failed", message: "已取消",
                    kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                    detail: "502 模型调用已取消", headers: request.headers, start: start
                )
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return await respondError(
                status: 502, code: "model_failed", message: message,
                kind: .ask, query: recordedQuery, scope: scope.scopeText, outcome: .failed,
                detail: "502 模型失败", headers: request.headers, start: start
            )
        }
    }

    // MARK: - 范围解析（主线程读 store）

    struct ScopeResolution {
        let scopeText: String
        let canvasCount: Int
        /// `nil` 表示全部非归档画布（不带 IN 过滤）
        let canvasIDs: Set<CanvasID>?
        let askScope: AskScope
    }

    enum ScopeDecision {
        case allowed(ScopeResolution)
        case unknownTag
        case scopeDenied
    }

    @MainActor
    func resolve(config: ServiceConfig, requestedTag: TagID?) -> ScopeDecision {
        let allActive = store.canvases(includingArchived: false)
        let tags = store.state.tags

        if let requestedTag, tags[requestedTag] == nil {
            return .unknownTag
        }

        func scopeText(for tagIDs: Set<TagID>) -> String {
            let names = tagIDs.compactMap { tags[$0]?.name }.sorted()
            return names.isEmpty ? "标签：无" : "标签：" + names.joined(separator: "、")
        }

        func canvases(with tag: TagID) -> Set<CanvasID> {
            Set(allActive.filter { canvas in
                store.tags(of: canvas.id).contains { $0.id == tag }
            }.map(\.id))
        }

        switch config.readScope {
        case .allActive:
            if let requestedTag {
                let ids = canvases(with: requestedTag)
                let description = tags[requestedTag].map { "标签：\($0.name)" } ?? "标签：无"
                return .allowed(ScopeResolution(
                    scopeText: description,
                    canvasCount: ids.count,
                    canvasIDs: ids,
                    askScope: AskScope(includeArchived: false, tags: [requestedTag])
                ))
            }
            return .allowed(ScopeResolution(
                scopeText: "全部非归档画布",
                canvasCount: allActive.count,
                canvasIDs: nil,
                askScope: AskScope(includeArchived: false, tags: nil)
            ))

        case .tags(let allowedIDs):
            let allowedSet = Set(allowedIDs)
            if let requestedTag {
                guard allowedSet.contains(requestedTag) else { return .scopeDenied }
                let ids = canvases(with: requestedTag)
                let description = tags[requestedTag].map { "标签：\($0.name)" } ?? "标签：无"
                return .allowed(ScopeResolution(
                    scopeText: description,
                    canvasCount: ids.count,
                    canvasIDs: ids,
                    askScope: AskScope(includeArchived: false, tags: [requestedTag])
                ))
            }
            if allowedSet.isEmpty {
                return .allowed(ScopeResolution(
                    scopeText: "标签：无",
                    canvasCount: 0,
                    canvasIDs: [],
                    askScope: AskScope(includeArchived: false, tags: [])
                ))
            }
            let ids = Set(allActive.filter { canvas in
                store.tags(of: canvas.id).contains { allowedSet.contains($0.id) }
            }.map(\.id))
            return .allowed(ScopeResolution(
                scopeText: scopeText(for: allowedSet),
                canvasCount: ids.count,
                canvasIDs: ids,
                askScope: AskScope(includeArchived: false, tags: allowedSet)
            ))
        }
    }

    /// 仅按配置（不含请求收窄）生成的 scope 描述，用于鉴权失败 / 早期错误的记录。
    @MainActor
    private func configuredScopeText(_ config: ServiceConfig) -> String {
        switch config.readScope {
        case .allActive:
            return "全部非归档画布"
        case .tags(let ids):
            let names = ids.compactMap { store.state.tags[$0]?.name }.sorted()
            return names.isEmpty ? "标签：无" : "标签：" + names.joined(separator: "、")
        }
    }

    // MARK: - 响应与记录

    private func currentSnapshot() -> (token: ServiceToken, config: ServiceConfig) {
        lock.lock()
        defer { lock.unlock() }
        return (token, config)
    }

    private func tryAcquireAsk() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if askInFlight { return false }
        askInFlight = true
        return true
    }

    private func releaseAsk() {
        lock.lock()
        askInFlight = false
        lock.unlock()
    }

    private func respondError(
        status: Int, code: String, message: String, allow: String? = nil,
        kind: ServiceCall.Kind, query: String?, scope: String, outcome: ServiceCall.Outcome,
        detail: String, headers: [String: String], start: Date
    ) async -> HTTPResponse {
        let extra = allow.map { ["Allow": $0] } ?? [:]
        return await respond(
            .error(status: status, code: code, message: message, headers: extra),
            kind: kind, query: query, scope: scope, outcome: outcome,
            detail: detail, headers: headers, start: start
        )
    }

    private func respond(
        _ response: HTTPResponse,
        kind: ServiceCall.Kind,
        query: String?,
        scope: String,
        outcome: ServiceCall.Outcome,
        detail: String?,
        headers: [String: String],
        start: Date
    ) async -> HTTPResponse {
        let finished = now()
        let duration = max(0, Int((finished.timeIntervalSince(start) * 1000).rounded()))
        let call = ServiceCall(
            at: start,
            client: ServiceCall.client(from: headers),
            kind: kind,
            query: query.map { String($0.prefix(LocalServiceLimits.maxRecordedQueryLength)) },
            scope: scope,
            outcome: outcome,
            detail: detail,
            durationMS: duration
        )
        await log.append(call)
        return response
    }

    // MARK: - 解析 / 序列化

    private static func normalizedPath(_ raw: String) -> String {
        var path = raw
        if let queryIndex = path.firstIndex(of: "?") {
            path = String(path[..<queryIndex])
        }
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func routeKind(_ path: String) -> ServiceCall.Kind {
        switch path {
        case "/v1/health": return .health
        case "/v1/search": return .search
        case "/v1/ask": return .ask
        default: return .other
        }
    }

    private static func parseJSONObject(_ data: Data) -> [String: Any]? {
        guard !data.isEmpty,
              let value = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = value as? [String: Any] else { return nil }
        return object
    }

    private static func parseLimit(_ value: Any?) -> Int {
        guard let value, let number = value as? NSNumber else {
            return LocalServiceLimits.defaultSearchLimit
        }
        // JSON 布尔也会桥成 NSNumber，不能当 limit 用
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return LocalServiceLimits.defaultSearchLimit
        }
        let raw = number.intValue
        return min(max(raw, LocalServiceLimits.searchLimitRange.lowerBound),
                   LocalServiceLimits.searchLimitRange.upperBound)
    }

    private static func hitJSON(_ hit: ServiceHit) -> [String: Any] {
        [
            "canvas": ["id": hit.canvas.raw.uuidString, "title": hit.canvasTitle],
            "block": ["id": hit.block.raw.uuidString, "title": hit.blockTitle ?? ""],
            "snippet": hit.snippet,
            "score": hit.score
        ]
    }

    private static func citationJSON(_ citation: Citation) -> [String: Any] {
        var object: [String: Any] = [
            "index": citation.index,
            "canvas": ["id": citation.canvas.raw.uuidString, "title": citation.canvasTitle],
            "block": ["id": citation.block.raw.uuidString, "title": citation.blockTitle ?? ""],
            "snippet": citation.snippet
        ]
        if let source = citation.source {
            var sourceJSON: [String: Any] = [
                "title": source.title,
                "capturedAt": Self.iso8601(source.capturedAt)
            ]
            if let url = source.url { sourceJSON["url"] = url }
            object["source"] = sourceJSON
        }
        return object
    }

    private static func gateJSON(_ gate: GateSummary) -> [String: Any] {
        ["judged": gate.judged, "kept": gate.kept, "threshold": gate.threshold]
    }

    private static func usageJSON(_ usage: ChatUsage) -> [String: Any] {
        [
            "promptTokens": usage.promptTokens,
            "completionTokens": usage.completionTokens,
            "cachedPromptTokens": usage.cachedPromptTokens
        ]
    }

    static func answerJSON(_ answer: RAGAnswer, scope: ScopeResolution) -> [String: Any] {
        var object: [String: Any] = [
            "verdict": answer.verdict.rawValue,
            "answer": answer.answer,
            "citations": answer.citations.map(citationJSON),
            "scope": ["canvasCount": scope.canvasCount, "description": scope.scopeText]
        ]
        switch answer.verdict {
        case .answered:
            object["conflicts"] = answer.conflicts.map {
                ["summary": $0.summary, "citations": $0.citations] as [String: Any]
            }
            if let gate = answer.gate { object["gate"] = gateJSON(gate) }
            object["usage"] = usageJSON(answer.usage)
            if let model = answer.model { object["model"] = model }
        case .refused:
            object["reason"] = apiReason(answer.reason ?? .noHits)
            object["nearby"] = answer.nearby.map(citationJSON)
            if let gate = answer.gate { object["gate"] = gateJSON(gate) }
        }
        return object
    }

    static func apiReason(_ reason: RefusalReason) -> String {
        switch reason {
        case .noHits: return "no_hits"
        case .noRelevant: return "no_relevant"
        case .insufficient: return "insufficient"
        case .noValidCitations: return "no_valid_citations"
        }
    }

    static func refusalDetail(_ reason: RefusalReason?) -> String {
        switch reason {
        case .noHits: return "无命中"
        case .noRelevant: return "无相关内容"
        case .insufficient: return "依据不足"
        case .noValidCitations: return "无可核对引用"
        case nil: return "无依据"
        }
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

/// 按需解析 completer：只有真的调模型时才执行 provider（零命中拒答不碰模型 / 无 key 不误报 502）。
private final class LazyCompleter: TextCompleter, @unchecked Sendable {
    private let provider: LocalService.CompleterProvider
    private let lock = NSLock()
    private var cached: TextCompleter?

    init(provider: @escaping LocalService.CompleterProvider) {
        self.provider = provider
    }

    func complete(_ messages: [ChatMessage], options: ChatClient.Options) async throws -> ChatReply {
        let completer = try resolve()
        return try await completer.complete(messages, options: options)
    }

    private func resolve() throws -> TextCompleter {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let made = try provider()
        cached = made
        return made
    }
}

// MARK: - /v1/search 的读侧实现（投影 FTS，带 score 与允许画布集合）

struct ServiceHit: Hashable, Sendable {
    let canvas: CanvasID
    let canvasTitle: String
    let block: BlockID
    let blockTitle: String?
    let snippet: String
    /// 对外可观测分值：1–10 的正整数（本次命中内按 bm25 相对强度归一，最佳命中 10）
    let score: Int
}

enum ServiceSearch {
    /// bm25 原始分值数量级很小且随查询长度漂移，不适合直接对外展示。
    /// 归一为 1–10 的正整数：本次命中里最强的一条给 10，其余按原始分比例缩放并夹在 1...10；无原始分时给 1。
    static func observableScore(raw: Double, maxRaw: Double) -> Int {
        guard maxRaw > 0, raw > 0 else { return 1 }
        let scaled = (raw / maxRaw * 10).rounded()
        return min(10, max(1, Int(scaled)))
    }

    @MainActor
    static func run(query: String, allowedCanvasIDs: Set<CanvasID>?, limit: Int,
                    in store: CanvasStore) -> [ServiceHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        if let allowedCanvasIDs, allowedCanvasIDs.isEmpty { return [] }
        guard let projection = store.projection else { return [] }

        let rows: [[SQLValue]]
        let terms: [String]
        let isLike: Bool
        if SearchTokenizer.isShortQuery(trimmed) {
            let term = SearchTokenizer.normalize(trimmed).replacingOccurrences(of: " ", with: "")
            guard !term.isEmpty else { return [] }
            terms = [term]
            isLike = true
            rows = (try? projection.serviceSearchBlocks(like: term, allowedCanvasIDs: allowedCanvasIDs, limit: limit)) ?? []
        } else {
            guard let expression = SearchTokenizer.matchExpression(for: trimmed) else { return [] }
            terms = SearchTokenizer.tokens(trimmed)
            isLike = false
            rows = (try? projection.serviceSearchBlocks(match: expression, allowedCanvasIDs: allowedCanvasIDs, limit: limit)) ?? []
        }

        // 先留原始分，整批算完再按相对强度归一成 1–10（不边算边给分，避免排在前面的反而吃亏）
        var pending: [(canvas: CanvasID, canvasTitle: String, block: BlockID, blockTitle: String?,
                       snippet: String, raw: Double)] = []
        pending.reserveCapacity(rows.count)
        for row in rows {
            guard let blockRaw = row.first?.stringValue, let blockUUID = UUID(uuidString: blockRaw),
                  let canvasRaw = row.count > 1 ? row[1].stringValue : nil,
                  let canvasUUID = UUID(uuidString: canvasRaw),
                  let body = row.count > 3 ? row[3].stringValue : nil else { continue }
            let canvasID = CanvasID(raw: canvasUUID)
            guard let canvas = store.canvas(canvasID), !canvas.archived else { continue }
            let title = row.count > 2 ? row[2].stringValue : nil
            let blockID = BlockID(raw: blockUUID)
            guard store.block(blockID) != nil else { continue }
            let range = SearchRows.firstRange(in: body, terms: terms)
            let rawRank = isLike ? -1.0 : (row.count > 4 ? (row[4].doubleValue ?? 0) : 0)
            pending.append((canvasID, canvas.title, blockID,
                            (title?.isEmpty ?? true) ? nil : title,
                            Retriever.snippet(body: body, range: range),
                            max(0, -rawRank)))
        }
        let maxRaw = pending.map(\.raw).max() ?? 0
        return pending.map { item in
            ServiceHit(
                canvas: item.canvas,
                canvasTitle: item.canvasTitle,
                block: item.block,
                blockTitle: item.blockTitle,
                snippet: item.snippet,
                score: observableScore(raw: item.raw, maxRaw: maxRaw)
            )
        }
    }
}

extension Projection {
    func serviceSearchBlocks(match expression: String, allowedCanvasIDs: Set<CanvasID>?,
                             limit: Int) throws -> [[SQLValue]] {
        var sql = """
        SELECT blocks_fts.block_id, blocks_fts.canvas_id, blocks_fts.title, blocks_fts.body,
               bm25(blocks_fts, 0.0, 0.0, 2.0, 1.0, 1.0) AS rank
        FROM blocks_fts
        JOIN blocks b ON b.id = blocks_fts.block_id
        JOIN canvases c ON c.id = blocks_fts.canvas_id
        WHERE blocks_fts MATCH ? AND c.archived = 0
        """
        var binds: [SQLValue] = [.text(expression)]
        if let ids = allowedCanvasIDs {
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND blocks_fts.canvas_id IN (\(marks))"
            for id in ids.sorted(by: { $0.raw.uuidString < $1.raw.uuidString }) {
                binds.append(.text(id.raw.uuidString))
            }
        }
        sql += " ORDER BY rank, c.updated_at DESC LIMIT ?;"
        binds.append(.int(Int64(limit)))
        return try box.rows(sql, binds)
    }

    func serviceSearchBlocks(like term: String, allowedCanvasIDs: Set<CanvasID>?,
                             limit: Int) throws -> [[SQLValue]] {
        let pattern = "%\(serviceLikeEscape(term))%"
        var sql = """
        SELECT b.id, b.canvas_id, b.title, b.text
        FROM blocks b
        JOIN canvases c ON c.id = b.canvas_id
        WHERE (b.title LIKE ? ESCAPE '\\' OR b.text LIKE ? ESCAPE '\\')
          AND c.archived = 0
        """
        var binds: [SQLValue] = [.text(pattern), .text(pattern)]
        if let ids = allowedCanvasIDs {
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND b.canvas_id IN (\(marks))"
            for id in ids.sorted(by: { $0.raw.uuidString < $1.raw.uuidString }) {
                binds.append(.text(id.raw.uuidString))
            }
        }
        sql += " ORDER BY c.updated_at DESC LIMIT ?;"
        binds.append(.int(Int64(limit)))
        return try box.rows(sql, binds)
    }

    private func serviceLikeEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
