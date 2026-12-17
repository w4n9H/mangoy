import Foundation

/// P5.1 §3.3：问题 →（召回 → 相关性筛选 →）带引用的回答 / 固定文案拒答。
/// 引用结构与跳转字段全部由 Swift 从真实命中生成；模型只能给编号。
public struct RAGAnswerEngine: Sendable {
    public let config: RAGConfig

    public init(config: RAGConfig = .default) {
        self.config = config.clamped()
    }

    @MainActor
    public func answer(
        question: String,
        scope: AskScope = AskScope(),
        in store: CanvasStore,
        completer: TextCompleter,
        onPhase: (@MainActor (RAGPhase) -> Void)? = nil
    ) async throws -> RAGAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2000 else {
            throw RAGError.emptyQuestion
        }
        onPhase?(.retrieving)

        let retrieval = Retriever.retrieve(question: trimmed, scope: scope, config: config, in: store)
        let scopeSummary = retrieval.scopeSummary
        let passages = retrieval.passages

        // 闸 2：范围为空 / FTS 零命中 → 不调任何模型
        guard !passages.isEmpty else {
            return refused(.noHits, question: trimmed, scopeSummary: scopeSummary,
                           nearby: [], gate: nil, usage: .zero, model: nil)
        }

        // §3.2 相关性筛选
        let gateResult: GateResult
        if config.gateEnabled {
            gateResult = try await RelevanceGate.judge(
                question: trimmed,
                candidates: passages,
                threshold: config.gateThreshold,
                model: config.gateModel,
                completer: completer
            )
        } else {
            gateResult = GateResult.bypass(candidates: passages)
        }
        let gateSummary = GateSummary(
            judged: gateResult.judgedCount,
            kept: gateResult.kept.count,
            threshold: config.gateThreshold
        )

        // 闸 3：筛选全不通过 → 不调回答模型
        guard !gateResult.kept.isEmpty else {
            return refused(.noRelevant, question: trimmed, scopeSummary: scopeSummary,
                           nearby: nearby(from: passages, limit: 3),
                           gate: gateSummary, usage: gateResult.usage, model: nil)
        }

        let evidence = buildEvidence(from: gateResult.kept)
        onPhase?(.answering)
        let messages = [
            ChatMessage(role: .system, content: RAGPrompts.answerSystem),
            ChatMessage(role: .user, content: RAGPrompts.answerUser(
                question: trimmed,
                evidence: evidence.map { RAGPrompts.EvidenceText(header: $0.header, text: $0.text) }
            ))
        ]
        let options = ChatClient.Options(
            model: config.answerModel,
            thinking: config.answerThinking,
            jsonObject: true,
            maxTokens: 1200
        )

        var history = messages
        var totalUsage = gateResult.usage
        var lastProblem = ""

        for attempt in 0..<2 {
            let reply: ChatReply
            do {
                reply = try await completer.complete(history, options: options)
            } catch {
                throw RAGError.map(error)
            }
            totalUsage = totalUsage + reply.usage
            let resolvedModel = reply.model ?? config.answerModel

            switch Self.parseAnswer(reply.content) {
            case .failure(let problem):
                lastProblem = problem.message
                if attempt == 0 {
                    history.append(ChatMessage(role: .assistant, content: reply.content))
                    history.append(ChatMessage(
                        role: .user,
                        content: "上一次输出无法使用：\(problem)。请只返回约定的 JSON，不要解释或附加文字。"
                    ))
                }
            case .success(let payload):
                if payload.verdict == .insufficient {
                    return refused(.insufficient, question: trimmed, scopeSummary: scopeSummary,
                                   nearby: nearby(from: gateResult.kept, limit: 3),
                                   gate: gateSummary, usage: totalUsage, model: resolvedModel)
                }
                guard let finalized = Self.finalize(
                    rawAnswer: payload.answer,
                    rawConflicts: payload.conflicts,
                    evidence: evidence
                ) else {
                    return refused(.noValidCitations, question: trimmed, scopeSummary: scopeSummary,
                                   nearby: nearby(from: gateResult.kept, limit: 3),
                                   gate: gateSummary, usage: totalUsage, model: resolvedModel)
                }
                return RAGAnswer(
                    question: trimmed,
                    verdict: .answered,
                    answer: finalized.answer,
                    citations: finalized.citations,
                    conflicts: finalized.conflicts,
                    nearby: [],
                    reason: nil,
                    gate: gateSummary,
                    scopeSummary: scopeSummary,
                    usage: totalUsage,
                    model: resolvedModel
                )
            }
        }
        throw RAGError.badOutput("回答没有返回可校验结果（\(lastProblem)）")
    }

    // MARK: - 输出组装

    private func refused(
        _ reason: RefusalReason,
        question: String,
        scopeSummary: String,
        nearby: [Citation],
        gate: GateSummary?,
        usage: ChatUsage,
        model: String?
    ) -> RAGAnswer {
        RAGAnswer(
            question: question,
            verdict: .refused,
            answer: RAGCopy.refusalText(reason, scopeSummary: scopeSummary),
            citations: [],
            conflicts: [],
            nearby: nearby,
            reason: reason,
            gate: gate,
            scopeSummary: scopeSummary,
            usage: usage,
            model: model
        )
    }

    private func nearby(from passages: [Passage], limit: Int) -> [Citation] {
        passages.prefix(limit).enumerated().map { offset, passage in
            passage.citation(index: offset + 1)
        }
    }

    // MARK: - 证据预算

    struct Evidence {
        let passage: Passage
        let header: String
        let text: String
    }

    func buildEvidence(from kept: [Passage]) -> [Evidence] {
        var out: [Evidence] = []
        var used = 0
        for passage in kept {
            guard out.count < config.evidenceMaxSegments else { break }
            let header = "画布：\(passage.canvasTitle) · 块：\(RAGPrompts.blockLabel(blockTitle: passage.blockTitle, body: passage.body))"
            let overhead = "[\(out.count + 1)] ".count + header.count + 2
            let remaining = config.evidenceMaxChars - used - overhead
            guard remaining > 0 else { continue }
            let text = Self.windowText(passage.body, maxChars: min(1200, remaining), around: passage.hitRange)
            used += overhead + text.count
            out.append(Evidence(passage: passage, header: header, text: text))
        }
        if out.isEmpty, let first = kept.first {
            let header = "画布：\(first.canvasTitle) · 块：\(RAGPrompts.blockLabel(blockTitle: first.blockTitle, body: first.body))"
            let text = Self.windowText(first.body, maxChars: max(0, min(1200, config.evidenceMaxChars - header.count - 8)),
                                       around: first.hitRange)
            out.append(Evidence(passage: first, header: header, text: text))
        }
        return out
    }

    /// 超长正文按窗口截断。给了命中范围就以命中为中心取窗（证据与引用片段看到的是同一段）；
    /// 没给就退回旧的前缀窗口，尽量切在句界（末尾 80 字内最近的句读）而不切在半个句子里。
    static func windowText(_ body: String, maxChars: Int, around range: Range<Int>? = nil) -> String {
        guard maxChars > 0 else { return "" }
        guard body.count > maxChars else { return body }
        if let range, let centered = centeredWindow(body, maxChars: maxChars, around: range) {
            return centered
        }
        let prefix = String(body.prefix(maxChars))
        let sentenceEnds: Set<Character> = ["。", "！", "？", "；", "\n", ".", "!", "?", ";"]
        if let last = prefix.last, sentenceEnds.contains(last) { return prefix }
        let tail = min(80, prefix.count)
        let searchStart = prefix.index(prefix.endIndex, offsetBy: -tail)
        var cursor = prefix.endIndex
        while cursor > searchStart {
            cursor = prefix.index(before: cursor)
            let ch = prefix[cursor]
            if sentenceEnds.contains(ch) || ch == "，" || ch == "," {
                let cut = prefix.index(after: cursor)
                if cut > prefix.startIndex { return String(prefix[..<cut]) }
                break
            }
        }
        return prefix
    }

    /// 以命中（UTF-16 范围，来自检索的 `firstRange`）为中心取 `maxChars` 字窗口，两端被截掉时加 `…`。
    private static func centeredWindow(_ body: String, maxChars: Int, around range: Range<Int>) -> String? {
        let ns = body as NSString
        let length = ns.length
        let lower = max(0, min(range.lowerBound, length))
        let upper = max(lower, min(range.upperBound, length))
        guard lower < upper, let swiftRange = Range(NSRange(location: lower, length: upper - lower), in: body) else {
            return nil
        }
        let hitStart = body.distance(from: body.startIndex, to: swiftRange.lowerBound)
        let hitEnd = body.distance(from: body.startIndex, to: swiftRange.upperBound)
        let hitCount = hitEnd - hitStart
        let slack = max(0, maxChars - hitCount)
        var start = max(0, hitStart - slack / 2)
        let bodyCount = body.count
        if start + maxChars > bodyCount { start = max(0, bodyCount - maxChars) }
        let end = min(bodyCount, start + maxChars)
        let startIndex = body.index(body.startIndex, offsetBy: start)
        let endIndex = body.index(body.startIndex, offsetBy: end)
        var window = String(body[startIndex..<endIndex])
        if start > 0 { window = "…" + window }
        if end < bodyCount { window += "…" }
        return window
    }

    // MARK: - 回答 JSON 解析

    struct RawConflict {
        let summary: String
        let citations: [Int]
    }

    /// 回答模型自己的裁决（与 `RAGVerdict` 的输出裁决区分：`insufficient` 映射为拒答）
    enum AnswerVerdict: String {
        case answered
        case insufficient
    }

    struct AnswerPayload {
        let verdict: AnswerVerdict
        let answer: String
        let conflicts: [RawConflict]
    }

    static func parseAnswer(_ content: String) -> Result<AnswerPayload, RAGParseError> {
        guard let object = RAGJSON.parseObject(content) else {
            return .failure("不是合法 JSON 对象")
        }
        guard let verdictString = RAGJSON.string(object["verdict"]) else {
            return .failure("缺少 verdict")
        }
        guard let verdict = AnswerVerdict(rawValue: verdictString) else {
            return .failure("verdict 只能是 answered 或 insufficient")
        }
        let answer: String
        if let raw = object["answer"] {
            guard let text = RAGJSON.string(raw) else { return .failure("answer 必须是字符串") }
            answer = text
        } else {
            guard verdict == .insufficient else { return .failure("缺少 answer") }
            answer = ""
        }
        if verdict == .answered, answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure("answer 为空")
        }
        var conflicts: [RawConflict] = []
        if let rawConflicts = object["conflicts"] {
            guard case .array(let entries) = rawConflicts else {
                return .failure("conflicts 必须是数组")
            }
            for entry in entries {
                guard case .object(let dict) = entry,
                      let summary = RAGJSON.string(dict["summary"]),
                      let rawCitations = dict["citations"],
                      case .array(let values) = rawCitations else { continue }
                var citations: [Int] = []
                for value in values {
                    if let index = RAGJSON.int(value) { citations.append(index) }
                }
                if !summary.isEmpty { conflicts.append(RawConflict(summary: summary, citations: citations)) }
            }
        }
        return .success(AnswerPayload(verdict: verdict, answer: answer, conflicts: conflicts))
    }

    // MARK: - 校验、重编号、落引用

    struct Finalized {
        let answer: String
        let citations: [Citation]
        let conflicts: [RAGConflict]
    }

    /// 返回 nil 表示没有任何有效引用 → 拒答 `noValidCitations`（不展示模型原文）。
    static func finalize(rawAnswer: String, rawConflicts: [RawConflict], evidence: [Evidence]) -> Finalized? {
        let pattern = "\\[(\\d+)\\]"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = rawAnswer as NSString
        let matches = regex.matches(in: rawAnswer, options: [], range: NSRange(location: 0, length: ns.length))

        var mapping: [Int: Int] = [:]     // 旧证据编号 → 新编号（按正文首次出现顺序）
        var order: [Int] = []
        for match in matches {
            guard match.numberOfRanges >= 2 else { continue }
            let digits = ns.substring(with: match.range(at: 1))
            guard let old = Int(digits), old >= 1, old <= evidence.count else { continue }
            if mapping[old] == nil {
                mapping[old] = order.count + 1
                order.append(old)
            }
        }
        guard !mapping.isEmpty else { return nil }

        let rewritten = rewriteTokens(rawAnswer, mapping: mapping)
        guard isGrounded(rewritten) else { return nil }
        // 引用片段与送给模型的证据是同一段：点开引用看到的就是模型当时看到的那段窗口
        let citations = order.enumerated().map { offset, old -> Citation in
            let item = evidence[old - 1]
            let passage = item.passage
            return Citation(index: offset + 1, canvas: passage.canvas, canvasTitle: passage.canvasTitle,
                            block: passage.block, blockTitle: passage.blockTitle,
                            snippet: item.text, source: passage.source)
        }

        var conflicts: [RAGConflict] = []
        for raw in rawConflicts {
            var seen = Set<Int>()
            var unique: [Int] = []
            for index in raw.citations where mapping[index] != nil && seen.insert(index).inserted {
                unique.append(index)
            }
            guard unique.count >= 2 else { continue }
            let summary = rewriteTokens(raw.summary, mapping: mapping)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            conflicts.append(RAGConflict(summary: summary, citations: unique.map { mapping[$0]! }))
        }
        return Finalized(answer: rewritten, citations: citations, conflicts: conflicts)
    }

    /// 轻量接地校验：拆句后，每个含实际文字的句子都必须至少带一个有效引用标记。
    /// 不检查语义（不拿词重叠误杀同义转述），只拦"有一句是凭空写的、没有任何证据编号"。
    static func isGrounded(_ answer: String) -> Bool {
        guard let sentenceSplitter = try? NSRegularExpression(pattern: "[。！？；\\n]+|\\.(?=\\s|$)"),
              let marker = try? NSRegularExpression(pattern: "\\[\\d+\\]") else {
            return !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let ns = answer as NSString
        let sentences = sentenceSplitter.matches(in: answer, range: NSRange(location: 0, length: ns.length))
        var boundaries: [Int] = [0]
        for match in sentences { boundaries.append(match.range.upperBound) }
        boundaries.append(ns.length)
        let punctuation = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        var sawSubstance = false
        for index in 0..<(boundaries.count - 1) {
            let start = boundaries[index]
            let end = boundaries[index + 1]
            guard end > start else { continue }
            let sentence = ns.substring(with: NSRange(location: start, length: end - start))
            let stripped = marker.stringByReplacingMatches(in: sentence, range: NSRange(location: 0, length: (sentence as NSString).length), withTemplate: "")
            let hasSubstance = stripped.unicodeScalars.contains { !punctuation.contains($0) }
            guard hasSubstance else { continue }
            sawSubstance = true
            if marker.firstMatch(in: sentence, range: NSRange(location: 0, length: (sentence as NSString).length)) == nil {
                return false
            }
        }
        return sawSubstance
    }

    static func rewriteTokens(_ text: String, mapping: [Int: Int]) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d+)\\]", options: []) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let old = Int(ns.substring(with: match.range(at: 1)))
            let replacement: String
            if let old, let new = mapping[old] {
                replacement = "[\(new)]"
            } else {
                replacement = ""      // 越界编号：删掉标记，不产生引用
            }
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }
}
