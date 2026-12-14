import AppKit
import Foundation
import MangoYCore

/// 一条输入条背后的流水线（P2 §3.2 的 ⓪–⑤）。
///
/// 固定顺序、两次模型调用、N 次 Search、M 次 Fetch，**没有 tool 循环**：
/// 每一步都是"输入 → 请求 → 结构"，所以取消就是在步骤之间看 `Task.isCancelled`。
/// 画布只在 ⑤ 落块那一刻才动 —— 前四步失败或取消，画布一个字都不变（§5.4）。
@MainActor
final class AgentSession: ObservableObject {

    enum Phase: String {
        case idle
        case running
        case done
        case failed
        case cancelled
    }

    struct Step: Identifiable, Hashable {
        enum State: Hashable {
            case pending
            case running
            case done
            case skipped
            case failed(String)
        }

        let id: Int
        var title: String
        var detail: String = ""
        var seconds: TimeInterval?
        var state: State = .pending
    }

    /// 一条输入最多花多少次（§10 风险表：每画布 3 search + 5 fetch + 3 次模型调用含修复）
    private enum Budget {
        static let search = 3
        static let fetch = 5
        static let chat = 3
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    // MARK: - 状态（右栏只读它）

    @Published private(set) var steps: [Step] = AgentSession.titles.enumerated().map {
        Step(id: $0.offset, title: $0.element)
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var inputLabel = ""
    @Published private(set) var failure: String?
    @Published private(set) var usage = ChatUsage.zero
    @Published private(set) var costYuan: Double = 0
    @Published private(set) var elapsed: TimeInterval = 0
    /// 最近一次 thinking 的开头几行（右栏显示"它在想什么"，不落盘）
    @Published private(set) var reasoning: String?
    /// 非致命提示（如版面溢出）：落块成功了，但结果不是想要的样子
    @Published private(set) var notice: String?

    /// 两个 chip 的选择写 UserDefaults（doc 里写 `app_state`，P2 还没有这张表）
    @Published var model: DeepSeekClient.Model {
        didSet { UserDefaults.standard.set(model.rawValue, forKey: Self.modelKey) }
    }
    @Published var thinking: ThinkingLevel {
        didSet { UserDefaults.standard.set(thinking.rawValue, forKey: Self.thinkingKey) }
    }

    static let modelKey = "agent.model"
    static let thinkingKey = "agent.thinking"

    private static let titles = ["识别", "规划查询", "检索", "读取", "成稿", "落块"]

    private var task: Task<Void, Never>?
    private var startedAt = Date()
    private let secrets: SecretStore

    /// 故障注入用（**仅 DEBUG**）：`MANGOY_FAKE_KEY` 走内存 key，不碰钥匙串。
    /// 这是"验 401/402 文案"的入口，不是给正常使用的第二条取 key 路径（§7 仍然只认 Keychain）。
    static func secretsForLaunch() -> SecretStore {
        #if DEBUG
        if let fake = ProcessInfo.processInfo.environment["MANGOY_FAKE_KEY"] {
            return MemorySecretStore([SecretKey.deepSeekAPIKey: fake])
        }
        #endif
        return KeychainSecretStore()
    }

    init(secrets: SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
        let defaults = UserDefaults.standard
        let modelID = defaults.string(forKey: Self.modelKey) ?? DeepSeekClient.Model.flash.rawValue
        model = DeepSeekClient.Model(rawValue: modelID) ?? .flash
        let thinkingID = defaults.string(forKey: Self.thinkingKey) ?? ThinkingLevel.high.rawValue
        thinking = ThinkingLevel(rawValue: thinkingID) ?? .high
    }

    var isRunning: Bool { phase == .running }
    var hasKey: Bool { !(secrets.secret(for: SecretKey.deepSeekAPIKey) ?? "").isEmpty }

    // MARK: - 控制

    func run(_ raw: String, model workspace: WorkspaceModel) {
        guard task == nil, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let input = InputClassifier.classify(raw)
        inputLabel = input.label
        phase = .running
        failure = nil
        notice = nil
        reasoning = nil
        usage = .zero
        costYuan = 0
        elapsed = 0
        startedAt = Date()
        steps = Self.titles.enumerated().map { Step(id: $0.offset, title: $0.element) }
        task = Task { [weak self] in
            await self?.execute(input, workspace: workspace)
        }
    }

    func cancel() {
        task?.cancel()
    }

    // MARK: - 流水线

    private func execute(_ input: AgentInput, workspace: WorkspaceModel) async {
        defer { task = nil }
        let run = RunPlan(model: model.rawValue, thinking: thinking)
        do {
            mark(0, .running)
            mark(0, .done, detail: inputLabel)
            let key = try key()

            let chat = ChatClient(key: key)
            let search = SearchClient(key: key)
            let fetch = FetchClient(key: key)

            var materials: [AgentMaterial] = []
            var sources: [DraftSource] = []

            switch input {
            case .url(let raw):
                skip(1, "网址直接读，不用规划")
                skip(2, "只有 1 页要读")
                let page = try await read(raw, fetch: fetch, run: run)
                materials.append(AgentMaterial(title: page.title.isEmpty ? raw : page.title,
                                               url: raw, text: page.markdown))
                sources.append(DraftSource(kind: .web, title: materials[0].title, url: raw))
                mark(3, .done, detail: "1 页 · \(page.markdown.count) 字符")

            case .file(let url):
                skip(1, "本地文件不联网")
                skip(2, "本地文件不联网")
                mark(3, .running)   // 读文件也要亮这一步：读不了时红灯才有地方落
                let text = try readFile(url)
                materials.append(AgentMaterial(title: url.lastPathComponent, text: text))
                sources.append(DraftSource(kind: .file, title: url.lastPathComponent, localPath: url.path))
                mark(3, .done, detail: "1 份文档 · \(text.count) 字符")

            case .longText(let text):
                skip(1, "粘进来的长文不用查")
                skip(2, "粘进来的长文不用查")
                skip(3, "没有外部来源")
                materials.append(AgentMaterial(title: "粘贴的长文", text: text))

            case .topic(let text):
                mark(1, .running)
                let queries = try await planQueries(text, chat: chat, run: run)
                mark(1, .done, detail: "\(queries.count) 条 query")

                mark(2, .running)
                var hits: [SearchHit] = []
                for query in queries.prefix(Budget.search) {
                    try checkCancel()
                    do {
                        hits += try await search.search(query, count: 6)
                        run.searches += 1
                    } catch is CancellationError {
                        // 取消要立刻停：被这里吞掉的话，循环会继续把这一格标成 ✓（§5.4）
                        throw CancellationError()
                    } catch {
                        Self.debugLog("search「\(query)」失败: \(error)")
                    }
                }
                mark(2, .done, detail: "\(run.searches) 次 · 命中 \(hits.count) 条")
                // 一条都没搜到就停在②：让「读取」亮红是假的 —— 根本没东西可读
                guard !hits.isEmpty else {
                    throw Failure(message: "没搜到能用的结果。换个说法，或直接给一个链接。")
                }

                mark(3, .running)
                // §4.3：取前 3 页，任一页 403/404 就换下一名，总尝试 ≤ 5
                let pages = PagePicker.pick(from: hits, limit: Budget.fetch)
                var lastError: Error?
                for hit in pages {
                    try checkCancel()
                    if materials.count >= 3 { break }
                    do {
                        let page = try await read(hit.url, fetch: fetch, run: run)
                        materials.append(AgentMaterial(title: page.title.isEmpty ? hit.title : page.title,
                                                       url: hit.url, text: page.markdown))
                        sources.append(DraftSource(kind: .web,
                                                   title: page.title.isEmpty ? hit.title : page.title,
                                                   url: hit.url))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                        Self.debugLog("fetch \(URL(string: hit.url)?.host ?? "?") 失败: \(error)")
                    }
                }
                guard !materials.isEmpty else {
                    // 全挂了就把**真实原因**抛出去（403/404 与"没搜到"是两种下一步）
                    if let lastError { throw lastError }
                    throw Failure(message: "没搜到能用的结果。换个说法，或直接给一个链接。")
                }
                mark(3, .done, detail: "\(materials.count) 页 · \(materials.reduce(0) { $0 + $1.text.count }) 字符")
            }

            try checkCancel()

            // ④ 成稿（thinking on + json_object）
            mark(4, .running)
            let assembler = DraftAssembler { [weak self] previous, issues in
                guard let self else { throw CancellationError() }
                return try await self.repair(previous: previous, issues: issues, chat: chat, run: run)
            }

            run.chats += 1
            let reply = try await chat.complete(AgentPrompts.draftMessages(request: input.requestText, materials: materials),
                                                options: ChatClient.Options(model: run.model,
                                                                            thinking: run.thinking,
                                                                            jsonObject: true))
            account(reply, run: run)
            reasoning = reply.reasoning.map { String($0.prefix(400)) }

            let outcome = await assembler.assemble(json: reply.content, materials: materials.map(\.text))
            let draft = outcome.draft
            let notes = outcome.notes.map(\.message)
            mark(4, .done, detail: "\(draft.sections.count) 块 · \(draft.relations.count) 关系"
                  + (outcome.isFallback ? " · 降级" : ""))

            try checkCancel()

            // ⑤ 落块：一条 ChangeSet + 两趟量高
            mark(5, .running)
            let plan = DraftComposer.plan(draft, canvasSize: Size(CanvasSizePreset.current.size), sources: sources)
            guard let installed = AgentInstaller.install(plan, sources: sources,
                                                          origin: .agent(session: run.sessionID),
                                                          intent: "整理 \(draft.title)", model: workspace) else {
                throw Failure(message: workspace.errorMessage ?? "落块失败")
            }
            workspace.needsInitialFit = true
            let heights = await measure(installed.blocks, in: workspace)
            let second = AgentInstaller.applyMeasured(heights, plan: plan, installed: installed,
                                                      origin: .agent(session: run.sessionID), model: workspace)
            workspace.fit()
            // 溢出 = 块被夹进界内、可能互相压住：必须说出来，不能让人以为排版成了
            notice = second.overflowed
                ? "版面超出画布，已把块夹进界内（可能互相压住）—— 删掉几块，或把长块拆短。"
                : nil
            mark(5, .done, detail: "一次提交"
                  + (second.overflowed ? " · 超出画布" : "")
                  + (notes.isEmpty ? "" : " · \(notes.first ?? "")"))

            elapsed = Date().timeIntervalSince(startedAt)
            if case .fallback = outcome {
                failure = "结构没成，已按段落落地（\(draft.sections.count) 块纯文本）"
            }
            phase = outcome.isFallback ? .failed : .done
            task = nil
        } catch is CancellationError {
            finishCancelled(run)
        } catch {
            phase = .failed
            failure = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            // 没有「进行中」的步骤时退到最近一个已完成的：不然红点无处可落，
            // 界面只剩一句提示，看不出是哪一步出的问题（「命中 0 条」就该亮在②上）
            if let index = steps.firstIndex(where: { $0.state == .running })
                ?? steps.lastIndex(where: { $0.state == .done }) {
                steps[index].state = .failed(failure ?? "失败")
            }
            elapsed = Date().timeIntervalSince(startedAt)
            task = nil
        }
    }

    // MARK: - 各步

    /// 一次运行的计数器与选择：**类**（不是 struct）—— 修复闭包要跟主流程共享同一份计数
    private final class RunPlan {
        let model: String
        let thinking: ThinkingLevel
        let sessionID = UUID()
        var searches = 0
        var fetches = 0
        var chats = 0

        init(model: String, thinking: ThinkingLevel) {
            self.model = model
            self.thinking = thinking
        }
    }

    private func key() throws -> String {
        guard let key = secrets.secret(for: SecretKey.deepSeekAPIKey), !key.isEmpty else {
            throw Failure(message: "先去设置里填 DeepSeek API Key（⌘,）")
        }
        return key
    }

    /// 一次修复请求（§4.2）：**只调一次**，由 `DraftAssembler` 保证不循环
    private func repair(previous: String, issues: [DraftIssue],
                        chat: ChatClient, run: RunPlan) async throws -> String {
        try checkCancel()
        guard run.chats < Budget.chat else {
            throw Failure(message: "这次查得太多，先停一下")
        }
        run.chats += 1
        let reply = try await chat.complete(
            AgentPrompts.repairMessages(previousJSON: previous, issues: issues),
            options: ChatClient.Options(model: run.model, thinking: run.thinking, jsonObject: true))
        account(reply, run: run)
        return reply.content
    }

    private func planQueries(_ topic: String, chat: ChatClient, run: RunPlan) async throws -> [String] {
        run.chats += 1
        let reply = try await chat.complete(AgentPrompts.planningMessages(input: topic),
                                            options: ChatClient.Options(model: run.model,
                                                                        thinking: .off, jsonObject: true))
        account(reply, run: run)
        struct Plan: Decodable { let queries: [String] }
        guard let data = reply.content.data(using: .utf8),
              let plan = try? JSONDecoder().decode(Plan.self, from: data) else {
            // 规划只是"省一次搜索"，坏了就退回原文当 query，不打断整条流水线
            return [topic]
        }
        let queries = plan.queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return queries.isEmpty ? [topic] : queries
    }

    private func read(_ raw: String, fetch: FetchClient, run: RunPlan) async throws -> FetchedPage {
        guard run.fetches < Budget.fetch else { throw Failure(message: "这次查得太多，先停一下") }
        run.fetches += 1
        return try await fetch.fetch(raw)
    }

    private func readFile(_ url: URL) throws -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, size > 1_048_576 {
            throw Failure(message: "这个文件读不了（不是 UTF-8 或超过 1MB）。另存成 UTF-8 再试。")
        }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            throw Failure(message: "这个文件读不了（不是 UTF-8 或超过 1MB）。另存成 UTF-8 再试。")
        }
        return text
    }

    /// 两趟量高：收齐（或 1.5s 到期）返回实测高度
    private func measure(_ ids: [BlockID], in workspace: WorkspaceModel) async -> [BlockID: CGFloat] {
        let box = HeightBox()
        workspace.measureSink = { id, height in box.heights[id] = height }
        var waited: TimeInterval = 0
        while box.heights.count < ids.count, waited < 1.5, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 0.05
        }
        workspace.measureSink = nil
        return box.heights
    }

    private func account(_ reply: ChatReply, run: RunPlan) {
        usage = usage + reply.usage
        costYuan += DeepSeekPricing.costYuan(model: run.model, usage: reply.usage)
    }

    /// 日志只记端点/耗时/状态（§7）：不记 prompt、不记 URL 全文，最多记 host
    static func debugLog(_ text: String) {
        #if DEBUG
        print("[agent] \(text)")
        #endif
    }

    private func checkCancel() throws {
        if Task.isCancelled { throw CancellationError() }
    }

    /// §5.4：画布保持空，右栏留一行「已取消 · 本次调用了 3 次检索」——
    /// 不写这一行的话，界面上和"还没跑过"长得一模一样。
    private func finishCancelled(_ run: RunPlan) {
        phase = .cancelled
        elapsed = Date().timeIntervalSince(startedAt)
        if let index = steps.firstIndex(where: { $0.state == .running }) {
            steps[index].state = .skipped
        }
        failure = AgentRunSummary.cancelled(searches: run.searches,
                                            fetches: run.fetches,
                                            chats: run.chats)
        task = nil
    }

    // MARK: - 步骤条

    private func mark(_ index: Int, _ state: Step.State, detail: String? = nil) {
        guard steps.indices.contains(index) else { return }
        if state == .running {
            steps[index].state = .running
            steps[index].seconds = nil
            return
        }
        steps[index].state = state
        steps[index].seconds = Date().timeIntervalSince(startedAt)
        if let detail { steps[index].detail = detail }
    }

    private func skip(_ index: Int, _ why: String) {
        mark(index, .skipped, detail: why)
    }
}

private final class HeightBox {
    var heights: [BlockID: CGFloat] = [:]
}

private extension AgentInput {
    /// 喂给模型的"用户输入"原文
    var requestText: String {
        switch self {
        case .url(let raw): return "整理这个网页：\(raw)"
        case .file(let url): return "整理这份文档：\(url.lastPathComponent)"
        case .longText: return "整理下面这段长文"
        case .topic(let text): return text
        }
    }
}
