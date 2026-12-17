import AppKit
import Foundation
import MangoYCore

/// 一条输入条背后的流水线（P2 §3.2 的 ⓪–⑤）+ P2a 的有界编辑 loop。
///
/// 右栏展示只认 `trace`（思考 / 工具调用 / output 的轨迹），不再有阶段条：
/// 阶段是流水线的形状，用户要看的是"它想了什么、调了什么、最后说了什么"。
///
/// 新建画布这条：固定顺序、两次模型调用、N 次 Search、M 次 Fetch，**没有 tool 循环**：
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

    /// 一条输入最多花多少次（§10 风险表：每画布 3 search + 5 fetch + 3 次模型调用含修复）
    private enum Budget {
        static let search = 3
        static let fetch = 5
        static let chat = 3
        // P2a 编辑 loop（§8）
        static let editWrites = 8
        static let editGet = 4
        static let editRead = 6
        static let editLs = 3
        static let editGrep = 4
        /// 每出一个 op / 纠错都算一次 chat；8 写 + 4 get + 纠错够用
        static let editChat = 12
        static let editWallClock: TimeInterval = 60
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// 失败/取消后回填输入条的原句（P3 §6.2）：每次一个新 id，视图才能分清"又是一次失败"
    struct RefillRequest: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    // MARK: - 状态（右栏只读它）

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var inputLabel = ""
    /// 这一轮（进行中）的轨迹：输入 / 思考 / 工具调用 / output，按发生顺序追加
    @Published private(set) var trace: [TraceEntry] = []
    /// 这张画布以前跑过的轮次（落盘历史，重开画布也能看）
    @Published private(set) var history: [TraceRun] = []
    @Published private(set) var usage = ChatUsage.zero
    @Published private(set) var costYuan: Double = 0
    @Published private(set) var elapsed: TimeInterval = 0
    /// 这一轮走的是编辑 loop（不是新建画布）
    @Published private(set) var isEditing = false
    /// 对话写盘失败（P3 §6.3）：不丢内存右栏，但要说出来
    @Published private(set) var traceWriteError: String?
    /// 失败/取消的一轮：把原句交回输入条（输入条为空时才用）
    @Published private(set) var refill: RefillRequest?

    /// 两个 chip 的选择写 UserDefaults（doc 里写 `app_state`，P2 还没有这张表）
    @Published var model: DeepSeekClient.Model {
        didSet { UserDefaults.standard.set(model.rawValue, forKey: Self.modelKey) }
    }
    @Published var thinking: ThinkingLevel {
        didSet { UserDefaults.standard.set(thinking.rawValue, forKey: Self.thinkingKey) }
    }

    static let modelKey = "agent.model"
    static let thinkingKey = "agent.thinking"

    private var task: Task<Void, Never>?
    private var startedAt = Date()
    private let secrets: SecretStore
    private let traceStore = AgentTraceStore()
    private var activeCanvas: CanvasID?
    private var historyCanvas: CanvasID?
    private var runID = UUID()
    private var runPersisted = false
    private var runOutcome: TurnOutcome = .done
    private var runQuestion: String?
    private var runChangeSet: UUID?
    private var runInput = ""

    /// 右栏显示的全部轨迹：历史轮次（按时间）+ 进行中的这一轮
    /// 进行中的这一轮只属于它自己的画布（P3 §3）：切到别的画布时右栏不能串出旧画布的活
    private var liveTraceVisible: Bool {
        guard let activeCanvas else { return true } // 新建画布落块前还没有 activeCanvas，挂在当前视图
        return activeCanvas == historyCanvas
    }

    var displayEntries: [TraceEntry] {
        history.flatMap(\.entries) + (liveTraceVisible ? trace : [])
    }

    /// 右栏的对话轮：历史轮带 `outcome` / `changeSetID`，进行中的轮没有结局
    var displayTurns: [AgentTurn] {
        history.map(AgentTurn.from(run:)) + (liveTraceVisible ? AgentTurn.turns(from: trace) : [])
    }

    /// 切画布 / 启动时载入该画布的历史轨迹
    func loadHistory(for canvas: CanvasID?) {
        historyCanvas = canvas
        history = canvas.map { traceStore.runs(for: $0) } ?? []
        if !isRunning { trace = [] }
    }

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

    /// 底部运行条的一行小字：看最后一条正在跑的轨迹在干什么
    var currentActivity: String {
        guard let last = trace.last else { return "" }
        switch last.kind {
        case .thinking: return last.status == .running ? "思考中…" : ""
        case .tool: return last.status == .running ? "\(last.title)…" : ""
        case .output, .input: return ""
        }
    }

    // MARK: - 轨迹写入（trace 追加/回填）

    @discardableResult
    private func pushTrace(_ entry: TraceEntry) -> UUID {
        trace.append(entry)
        return entry.id
    }

    private func updateTrace(_ id: UUID, _ mutate: (inout TraceEntry) -> Void) {
        guard let index = trace.firstIndex(where: { $0.id == id }) else { return }
        mutate(&trace[index])
    }

    private func removeTrace(_ id: UUID) {
        trace.removeAll { $0.id == id }
    }

    /// 一次 chat：先挂一条"思考过程（进行中）"，拿到 reply 用 reasoning 填实；
    /// 没有 reasoning（思考关闭）就把占位删掉。
    private func startThinking() -> (id: UUID, start: Date) {
        let id = pushTrace(.thinking("", status: .running))
        return (id, Date())
    }

    private func finishThinking(_ slot: (id: UUID, start: Date), reply: ChatReply) {
        let seconds = Date().timeIntervalSince(slot.start)
        guard let text = reply.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            removeTrace(slot.id)
            return
        }
        updateTrace(slot.id) {
            $0.detail = text
            $0.status = .ok
            $0.seconds = seconds
        }
    }

    private func failThinking(_ slot: (id: UUID, start: Date), error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        updateTrace(slot.id) {
            $0.status = .failed
            $0.seconds = Date().timeIntervalSince(slot.start)
            $0.detail = error is CancellationError ? "已取消" : message
        }
    }

    /// 同步工具调用（read / ls / grep / 本地读文件）：挂一条工具轨迹，完事回填 ok/failed。
    @discardableResult
    private func tracedTool<T>(_ name: String, _ summary: String, detail: (T) -> String = { _ in "" },
                              _ body: () throws -> T) throws -> T {
        let start = Date()
        let id = pushTrace(.tool(name, summary: summary))
        do {
            let value = try body()
            updateTrace(id) {
                $0.status = .ok
                $0.seconds = Date().timeIntervalSince(start)
                $0.detail = detail(value)
            }
            return value
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            updateTrace(id) {
                $0.status = .failed
                $0.seconds = Date().timeIntervalSince(start)
                $0.detail = error is CancellationError ? "已取消" : message
            }
            throw error
        }
    }

    /// 异步工具调用（web_search / web_fetch）
    private func tracedToolAsync<T>(_ name: String, _ summary: String, detail: (T) -> String = { _ in "" },
                                    _ body: () async throws -> T) async throws -> T {
        let start = Date()
        let id = pushTrace(.tool(name, summary: summary))
        do {
            let value = try await body()
            updateTrace(id) {
                $0.status = .ok
                $0.seconds = Date().timeIntervalSince(start)
                $0.detail = detail(value)
            }
            return value
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            updateTrace(id) {
                $0.status = .failed
                $0.seconds = Date().timeIntervalSince(start)
                $0.detail = error is CancellationError ? "已取消" : message
            }
            throw error
        }
    }

    // MARK: - 控制

    func run(_ raw: String, model workspace: WorkspaceModel) {
        guard task == nil, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        // P2a §2：作用域由本地判 —— 空画布 / 没有画布走新建（DAG），有块才走编辑 loop
        let canvas = workspace.selectedCanvas
        let hasBlocks = canvas.map { !workspace.store.blocks(in: $0).isEmpty } ?? false
        let context = ParseContext(canvas: hasBlocks ? canvas?.raw : nil,
                                   selectedBlock: hasBlocks && workspace.selection.count == 1
                                       ? workspace.selection.first?.raw : nil)
        let parsed = InputParser.parse(raw, context: context)

        phase = .running
        workspace.agentRunning = true
        usage = .zero
        costYuan = 0
        elapsed = 0
        startedAt = Date()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        runInput = trimmed
        trace = [.input(trimmed)]
        runID = UUID()
        runPersisted = false
        runOutcome = .done
        runQuestion = nil
        runChangeSet = nil
        traceWriteError = nil
        activeCanvas = nil

        if case .new = parsed.scope {
            let input = InputClassifier.classify(raw)
            inputLabel = input.label
            isEditing = false
            task = Task { [weak self] in
                await self?.execute(input, workspace: workspace)
            }
        } else {
            inputLabel = Self.editLabel(for: parsed)
            isEditing = true
            activeCanvas = workspace.selectedCanvas
            if let canvas = activeCanvas {
                beginRun(canvas: canvas, input: trimmed)
            }
            task = Task { [weak self] in
                await self?.executeEdit(parsed, workspace: workspace)
            }
        }
    }

    private static func editLabel(for parsed: ParsedInput) -> String {
        let sourcePart = parsed.sources.map(\.label).joined(separator: "+")
        let base: String
        if case .block = parsed.scope { base = "改选中的块" } else { base = "改这张" }
        return sourcePart.isEmpty ? base : "\(base) · \(sourcePart)"
    }

    func cancel() {
        task?.cancel()
    }

    // MARK: - 流水线

    private func execute(_ input: AgentInput, workspace: WorkspaceModel) async {
        defer { task = nil; workspace.agentRunning = false }
        let run = RunPlan(model: model.rawValue, thinking: thinking, turnID: runID)
        do {
            let key = try key()
            let chat = ChatClient(key: key)
            let search = SearchClient(key: key)
            let fetch = FetchClient(key: key)

            var materials: [AgentMaterial] = []
            var sources: [DraftSource] = []

            switch input {
            case .url(let raw):
                let page = try await tracedToolAsync("web_fetch", raw, detail: { "\($0.markdown.count) 字符" }) {
                    try await self.read(raw, fetch: fetch, run: run)
                }
                materials.append(AgentMaterial(title: page.title.isEmpty ? raw : page.title,
                                               url: raw, text: page.markdown))
                sources.append(DraftSource(kind: .web, title: materials[0].title, url: raw))

            case .file(let url):
                let text = try tracedTool("read", url.path, detail: { "\($0.count) 字符" }) {
                    try readFile(url)
                }
                materials.append(AgentMaterial(title: url.lastPathComponent, text: text))
                sources.append(DraftSource(kind: .file, title: url.lastPathComponent, localPath: url.path))

            case .longText(let text):
                materials.append(AgentMaterial(title: "粘贴的长文", text: text))

            case .topic(let text):
                let queries = try await planQueries(text, chat: chat, run: run)
                var hits: [SearchHit] = []
                for query in queries.prefix(Budget.search) {
                    try checkCancel()
                    do {
                        let found = try await tracedToolAsync("web_search", query, detail: { "命中 \($0.count) 条" }) {
                            try await search.search(query, count: 6)
                        }
                        hits += found
                        run.searches += 1
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        Self.debugLog("search「\(query)」失败: \(error)")
                    }
                }
                // 一条都没搜到就停在检索：让「读取」亮红是假的 —— 根本没东西可读
                guard !hits.isEmpty else {
                    throw Failure(message: "没搜到能用的结果。换个说法，或直接给一个链接。")
                }

                // §4.3：取前 3 页，任一页 403/404 就换下一名，总尝试 ≤ 5
                let pages = PagePicker.pick(from: hits, limit: Budget.fetch)
                var lastError: Error?
                for hit in pages {
                    try checkCancel()
                    if materials.count >= 3 { break }
                    do {
                        let page = try await tracedToolAsync("web_fetch", hit.url, detail: { page in
                            "\(page.title.isEmpty ? hit.title : page.title) · \(page.markdown.count) 字符"
                        }) {
                            try await self.read(hit.url, fetch: fetch, run: run)
                        }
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
            }

            try checkCancel()

            // ④ 成稿（thinking on + json_object）
            let assembler = DraftAssembler { [weak self] previous, issues in
                guard let self else { throw CancellationError() }
                return try await self.repair(previous: previous, issues: issues, chat: chat, run: run)
            }

            run.chats += 1
            let think = startThinking()
            let reply: ChatReply
            do {
                reply = try await chat.complete(AgentPrompts.draftMessages(request: input.requestText, materials: materials),
                                                options: ChatClient.Options(model: run.model,
                                                                            thinking: run.thinking,
                                                                            jsonObject: true))
            } catch {
                failThinking(think, error: error)
                throw error
            }
            account(reply, run: run)
            finishThinking(think, reply: reply)

            let outcome = await assembler.assemble(json: reply.content, materials: materials.map(\.text))
            let draft = outcome.draft
            let notes = outcome.notes.map(\.message)

            try checkCancel()

            // ⑤ 落块：一条 ChangeSet + 两趟量高
            let landStart = Date()
            let land = pushTrace(.tool("canvas", summary: "落块 \(draft.sections.count) 块 · \(draft.relations.count) 条关系"))
            let plan = DraftComposer.plan(draft, canvasSize: Size(CanvasSizePreset.current.size), sources: sources)
            guard let installed = AgentInstaller.install(plan, sources: sources,
                                                          origin: .agent(session: run.turnID),
                                                          intent: "整理 \(draft.title)", model: workspace) else {
                let why = workspace.errorMessage ?? "落块失败"
                updateTrace(land) {
                    $0.status = .failed
                    $0.seconds = Date().timeIntervalSince(landStart)
                    $0.detail = why
                }
                throw Failure(message: why)
            }
            // DAG 落块前还不知道画布 id：start 行只能在落块后立刻写（落块是原子的一笔，不会留半张）
            activeCanvas = installed.canvas
            runChangeSet = installed.changeSet
            beginRun(canvas: installed.canvas, input: runInput)
            workspace.needsInitialFit = true
            let heights = await measure(installed.blocks, in: workspace)
            try checkCancel()
            let second = AgentInstaller.applyMeasured(heights, plan: plan, installed: installed,
                                                      origin: .agent(session: run.turnID), model: workspace)
            workspace.fit()
            // 溢出 = 块被夹进界内、可能互相压住：必须说出来，不能让人以为排版成了
            let overflowNote: String? = second.overflowed
                ? "版面超出画布，已把块夹进界内（可能互相压住）—— 删掉几块，或把长块拆短。"
                : nil
            updateTrace(land) {
                $0.status = second.overflowed ? .failed : .ok
                $0.seconds = Date().timeIntervalSince(landStart)
                $0.detail = overflowNote ?? (notes.first ?? "")
            }

            elapsed = Date().timeIntervalSince(startedAt)
            if case .fallback = outcome {
                runOutcome = .failed
                pushTrace(.output("结构没成，已按段落落地（\(draft.sections.count) 块纯文本）", failed: true))
                phase = .failed
            } else {
                runOutcome = .done
                pushTrace(.output("已生成《\(draft.title)》：\(draft.sections.count) 块 · \(draft.relations.count) 条关系"))
                phase = .done
                workspace.recordMetric(.canvasGenerated, canvasID: installed.canvas, source: "agent")
                workspace.recordMetric(.canvasCreated, canvasID: installed.canvas, source: "agent")
            }
            finishRun()
            task = nil
        } catch is CancellationError {
            let rolled = rollback(changeSet: runChangeSet, canvas: activeCanvas, workspace: workspace)
            finishCancelled(run, rollbackNote: rolled ? "已停止，本轮改动已撤回" : "已停止")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            runOutcome = .failed
            pushTrace(.output(message, failed: true))
            phase = .failed
            elapsed = Date().timeIntervalSince(startedAt)
            finishRun()
            task = nil
        }
    }

    // MARK: - P2a 有界编辑 loop（§3）

    /// 画布落块后再来一句：一个 op 一次校验、立刻写进**同一条 ChangeSet**，量高后回喂。
    /// 三类终止：`done` / 超预算（留下已做的）/ 失败或取消（`undo(target:)` 整轮回滚）。
    private func executeEdit(_ parsed: ParsedInput, workspace: WorkspaceModel) async {
        defer { task = nil; workspace.agentRunning = false }
        Self.debugLog("edit start: \(parsed.instruction.prefix(40))")
        let run = RunPlan(model: model.rawValue, thinking: thinking, turnID: runID)
        var changeSet: UUID?
        var canvasID: CanvasID?
        do {
            let key = try key()
            guard let canvas = workspace.selectedCanvas else { throw Failure(message: "当前没有画布可改") }
            canvasID = canvas

            let chat = ChatClient(key: key)
            let search = SearchClient(key: key)
            let fetchClient = FetchClient(key: key)

            // ① 来源 → 文本（给模型看），文件路径同时成为授权根
            var sourceNotes: [String] = []
            var roots: [URL] = []
            for source in parsed.sources {
                switch source {
                case .url(let raw):
                    do {
                        let page = try await tracedToolAsync("web_fetch", raw, detail: { "\($0.markdown.count) 字符" }) {
                            try await self.read(raw, fetch: fetchClient, run: run)
                        }
                        sourceNotes.append("网页 \(raw)\n标题：\(page.title.isEmpty ? raw : page.title)\n"
                                           + String(page.markdown.prefix(AgentMaterial.maxChars)))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        sourceNotes.append("网页 \(raw) 没读到（\(error.localizedDescription)）")
                    }
                case .file(let url):
                    roots.append(url)
                    do {
                        let text = try tracedTool("read", url.path, detail: { "\($0.count) 字符" }) {
                            try readFile(url)
                        }
                        sourceNotes.append("文档 \(url.path)\n" + String(text.prefix(AgentMaterial.maxChars)))
                    } catch {
                        sourceNotes.append("文档 \(url.path) 读不了（不是 UTF-8 或超过 1MB）")
                    }
                case .missingFile(let path):
                    sourceNotes.append("用户提到的 `\(path)` 不存在（读不到）")
                case .longText(let text):
                    sourceNotes.append("用户粘进来的长文\n" + String(text.prefix(AgentMaterial.maxChars)))
                }
            }
            let local = LocalTools(gate: PathGate(roots: roots))

            // ② 摘要 + 别名表（整轮固定：删掉的 bN 不回收，新块往后排）
            let aliases = CanvasAliasTable()
            var snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)

            var messages: [ChatMessage] = [
                ChatMessage(role: .system, content: AgentPrompts.editSystem),
                ChatMessage(role: .user, content: AgentPrompts.editUser(
                    instruction: parsed.instruction,
                    sources: sourceNotes,
                    summary: CanvasSummary.render(snapshot, aliases: aliases),
                    prior: AgentContext.priorBlock(turns: AgentContext.priorTurns(from: history) { cs in
                        workspace.store.isUndone(cs, canvasID: canvas)
                    }))),
            ]

            let origin = Origin.agent(session: run.turnID)
            var writes = 0
            var gets = 0
            var deleted = 0
            var reads = 0
            var lss = 0
            var greps = 0
            var lastCode: ToolErrorCode?
            var streak = 0
            var finishSummary: String?
            var askedQuestion: String?
            var overBudget: String?

            func noteFailure(_ failure: ToolFailure) throws {
                if lastCode == failure.code { streak += 1 } else { lastCode = failure.code; streak = 1 }
                if streak >= 2 {
                    throw Failure(message: "它连续两次卡在 \(failure.code.rawValue) 上 —— 这条指令它做不出来，本轮改动已撤回。")
                }
            }

            func mutate(_ build: (TurnBuilder) throws -> Void) throws {
                if let cs = changeSet {
                    guard workspace.continueTurn(cs, canvas: canvas, origin: origin, intent: "编辑画布", build) else {
                        throw Failure(message: workspace.errorMessage ?? "写画布失败")
                    }
                } else {
                    guard let result = workspace.applyTurn(origin: origin, intent: "编辑画布", build) else {
                        throw Failure(message: workspace.errorMessage ?? "写画布失败")
                    }
                    changeSet = result.changeSet.id
                    runChangeSet = result.changeSet.id
                }
            }

            /// 量到真实高度后：块变长 → 同列下方整体平移；夹进界内并标 overflowed（§7）。
            func settle(_ id: BlockID, heights: [BlockID: CGFloat]) async throws -> String {
                guard let item = snapshot.item(id) else { return "结果：{\"ok\":true}" }
                let alias = aliases.alias(for: id) ?? "?"
                let oldHeight = item.frame.height
                let result = IncrementalLayout.settle(block: id, newHeight: heights[id] ?? oldHeight, in: snapshot)
                if let result, !result.updates.isEmpty {
                    try mutate { try $0.setFrames(result.updates) }
                }
                let newHeight = result?.height ?? oldHeight
                let pushed = (result?.pushed ?? []).map { aliases.alias(for: $0) ?? "?" }
                let overflowed = result?.overflowed ?? false
                snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)

                var obj: [String: JSONValue] = ["ok": .bool(true), "block": .string(alias),
                                                "height": .int(Int(newHeight)),
                                                "pushed": .array(pushed.map { .string($0) }),
                                                "overflowed": .bool(overflowed)]
                let human: String
                if pushed.isEmpty {
                    human = "\(alias) 现在高 \(Int(newHeight))"
                } else {
                    human = "\(alias) 现在高 \(Int(newHeight))，同列下方 \(pushed.joined(separator: "、")) 被推下 \(Int(newHeight - oldHeight))"
                }
                if overflowed { obj["note"] = .string("超出画布，已夹进界内") }
                return "结果：\(ToolCallParser.renderJSON(obj))\n（\(human)）"
            }

            func apply(_ op: CanvasOp) async throws -> String {
                switch op {
                case .get:
                    return "结果：{\"ok\":true}"

                case .updateText(let id, let text):
                    try mutate { try $0.updateText(text, for: id) }
                    let heights = await measure([id], in: workspace)
                    return try await settle(id, heights: heights)

                case .renameBlock(let id, let title):
                    try mutate { try $0.renameTitle(title, for: id) }
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"block\":\"\(aliases.alias(for: id) ?? "?")\"}"

                case .setStyle(let id, let patch):
                    let base = snapshot.item(id)?.style ?? .default
                    let style = patch.applied(to: base)
                    try mutate { try $0.setStyle(style, for: id) }
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"block\":\"\(aliases.alias(for: id) ?? "?")\"}"

                case .addBlock(let after, let kind, let title, let text, let source):
                    guard let placement = IncrementalLayout.placeNewBlock(after: after, in: snapshot) else {
                        throw ToolFailure(code: .outsideCanvas, message: "该列已到底，右边也放不下新块了",
                                          hint: "先删一块或缩短别的块，再 add_block")
                    }
                    let frame = placement.frame
                    let record: Source?
                    switch source {
                    case .url(let url): record = Source(kind: .web, title: title ?? url, url: url)
                    case .path(let path):
                        record = Source(kind: .file, title: title ?? URL(fileURLWithPath: path).lastPathComponent, path: path)
                    case nil: record = nil
                    }
                    var created: BlockID?
                    try mutate { turn in
                        if !placement.shifts.isEmpty { try turn.setFrames(placement.shifts) }
                        created = try turn.addBlock(canvas: canvas, kind: kind, frame: frame,
                                                    title: title, text: text, source: record)
                    }
                    guard let newID = created else { throw Failure(message: "加块没拿到 id") }
                    // 别名跟着画布级稳定表走（makeSnapshot 里同步）；不再在本轮临时排号
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    let heights = await measure([newID], in: workspace)
                    return try await settle(newID, heights: heights)

                case .deleteBlock(let id):
                    let alias = aliases.alias(for: id) ?? "?"
                    try mutate { try $0.deleteBlocks([id]) }
                    aliases.remove(id)
                    deleted += 1
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"block\":\"\(alias)\",\"deleted\":true}"

                case .addRelation(let from, let to, let label):
                    let a = aliases.alias(for: from) ?? "?"
                    let b = aliases.alias(for: to) ?? "?"
                    try mutate { try $0.addRelation(from: from, to: to, label: label) }
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"from\":\"\(a)\",\"to\":\"\(b)\",\"label\":\"\(label.rawValue)\"}"

                case .removeRelation(let from, let to, let label):
                    guard let relation = snapshot.relations.first(where: {
                        $0.from == from && $0.to == to && $0.label == label
                    }) else {
                        throw Failure(message: "要删的关系已经不存在了")
                    }
                    try mutate { try $0.removeRelation(relation.id) }
                    snapshot = makeSnapshot(canvas, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true}"

                case .done(let text):
                    finishSummary = text
                    return "结果：{\"ok\":true}"
                }
            }

            loop: while true {
                try checkCancel()
                if Date().timeIntervalSince(startedAt) > Budget.editWallClock {
                    overBudget = "到 \(Int(Budget.editWallClock)) 秒上限了"
                    break
                }
                guard run.chats < Budget.editChat else {
                    overBudget = "这轮模型调用到上限了"
                    break
                }
                run.chats += 1
                let think = startThinking()
                let reply: ChatReply
                do {
                    reply = try await chat.complete(
                        messages,
                        options: ChatClient.Options(model: run.model, thinking: run.thinking, jsonObject: true))
                } catch {
                    failThinking(think, error: error)
                    throw error
                }
                account(reply, run: run)
                finishThinking(think, reply: reply)
                messages.append(ChatMessage(role: .assistant, content: reply.content))

                let call: ToolCall
                do {
                    call = try ToolCallParser.parse(reply.content)
                } catch let failure as ToolFailure {
                    Self.debugLog("parse fail \(failure.code.rawValue): \(reply.content.prefix(120))")
                    pushTrace(.tool("parse", summary: "返回的不是合法 JSON", detail: reply.content, status: .failed))
                    try noteFailure(failure)
                    messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                    continue
                }
                Self.debugLog("call \(call.tool.rawValue) \(ToolCallParser.renderJSON(call.fields).prefix(260))")

                // 每条工具调用先在右栏挂一条"进行中"，干活后回填耗时与结果
                let toolStart = Date()
                let toolID = pushTrace(.tool(TraceFormatter.callName(call),
                                             summary: TraceFormatter.callSummary(call)))
                func finishTool(_ ok: Bool, _ detail: String = "") {
                    updateTrace(toolID) {
                        $0.status = ok ? .ok : .failed
                        $0.seconds = Date().timeIntervalSince(toolStart)
                        if !detail.isEmpty { $0.detail = detail }
                    }
                }

                if call.tool == .ask {
                    let question = call["question"]?.stringValue ?? "想先确认一件事"
                    let candidates = (call["candidates"]?.arrayValue ?? []).compactMap(\.stringValue)
                    askedQuestion = candidates.isEmpty ? question
                        : "\(question)（候选：\(candidates.joined(separator: "、"))）"
                    finishTool(true, candidates.isEmpty ? "" : "候选：\(candidates.joined(separator: "、"))")
                    break loop
                }

                switch call.tool {
                case .canvas, .done:
                    let op: CanvasOp
                    do {
                        op = try CanvasOpValidator.validate(call, snapshot: snapshot, aliases: aliases,
                                                            deletedSoFar: deleted, sourceGate: local.gate)
                    } catch let failure as ToolFailure {
                        Self.debugLog("reject \(failure.code.rawValue): \(failure.message)")
                        finishTool(false, failure.message + (failure.hint.map { " · \($0)" } ?? ""))
                        try noteFailure(failure)
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                        continue
                    }
                    switch op {
                    case .done(let text):
                        finishTool(true, text)
                        finishSummary = text
                        break loop
                    case .get(let id):
                        guard gets < Budget.editGet else {
                            finishTool(false, "get 到 \(Budget.editGet) 次上限了")
                            messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                                code: .budgetExceeded, message: "get 到 \(Budget.editGet) 次上限了",
                                hint: "别再看全文，直接改或 done"))))
                            continue
                        }
                        gets += 1
                        let feedback = Self.getFeedback(id, snapshot: snapshot, aliases: aliases)
                        finishTool(true, feedback)
                        messages.append(ChatMessage(role: .user, content: feedback))
                        continue
                    default:
                        break
                    }
                    guard writes < Budget.editWrites else {
                        overBudget = "写动作到 \(Budget.editWrites) 个上限了"
                        finishTool(false, "写动作到 \(Budget.editWrites) 个上限了")
                        break loop
                    }
                    do {
                        let feedback = try await apply(op)
                        writes += 1
                        finishTool(true, Self.readable(feedback))
                        Self.debugLog("ok \(op) -> \(feedback.prefix(160))")
                        messages.append(ChatMessage(role: .user, content: feedback))
                    } catch let failure as ToolFailure {
                        finishTool(false, failure.message)
                        try noteFailure(failure)
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                    } catch {
                        finishTool(false, (error as? LocalizedError)?.errorDescription ?? "\(error)")
                        throw error
                    }

                case .read:
                    guard reads < Budget.editRead else {
                        finishTool(false, "read 到 \(Budget.editRead) 次上限了")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .budgetExceeded, message: "read 到 \(Budget.editRead) 次上限了", hint: "别再读，够用就改"))))
                        continue
                    }
                    reads += 1
                    do {
                        let out = try local.read(path: call["path"]?.stringValue ?? "",
                                                 offset: call["offset"]?.intValue,
                                                 limit: call["limit"]?.intValue)
                        finishTool(true, String(out.prefix(4000)))
                        messages.append(ChatMessage(role: .user, content: Self.okFeedback(out)))
                    } catch let failure as ToolFailure {
                        finishTool(false, failure.message)
                        try noteFailure(failure)
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                    }

                case .ls:
                    guard lss < Budget.editLs else {
                        finishTool(false, "ls 到 \(Budget.editLs) 次上限了")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .budgetExceeded, message: "ls 到 \(Budget.editLs) 次上限了", hint: nil))))
                        continue
                    }
                    lss += 1
                    do {
                        let out = try local.ls(path: call["path"]?.stringValue ?? "",
                                               pattern: call["pattern"]?.stringValue)
                        finishTool(true, String(out.prefix(4000)))
                        messages.append(ChatMessage(role: .user, content: Self.okFeedback(out)))
                    } catch let failure as ToolFailure {
                        finishTool(false, failure.message)
                        try noteFailure(failure)
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                    }

                case .grep:
                    guard greps < Budget.editGrep else {
                        finishTool(false, "grep 到 \(Budget.editGrep) 次上限了")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .budgetExceeded, message: "grep 到 \(Budget.editGrep) 次上限了", hint: nil))))
                        continue
                    }
                    greps += 1
                    do {
                        let out = try local.grep(path: call["path"]?.stringValue ?? "",
                                                 pattern: call["pattern"]?.stringValue ?? "",
                                                 ignoreCase: call["ignore_case"]?.boolValue ?? false,
                                                 maxResults: call["max_results"]?.intValue)
                        finishTool(true, String(out.prefix(4000)))
                        messages.append(ChatMessage(role: .user, content: Self.okFeedback(out)))
                    } catch let failure as ToolFailure {
                        finishTool(false, failure.message)
                        try noteFailure(failure)
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(failure)))
                    }

                case .search:
                    guard run.searches < Budget.search else {
                        finishTool(false, "search 到 \(Budget.search) 次上限了")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .budgetExceeded, message: "search 到 \(Budget.search) 次上限了", hint: nil))))
                        continue
                    }
                    let query = call["query"]?.stringValue ?? ""
                    guard !query.isEmpty else {
                        finishTool(false, "缺 `query`")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .missingField, message: "缺 `query`", hint: nil))))
                        continue
                    }
                    let count = min(max(call["count"]?.intValue ?? 5, 1), 8)
                    do {
                        let hits = try await search.search(query, count: count)
                        run.searches += 1
                        let lines = hits.prefix(8).map { hit -> String in
                            "- \(hit.title) | \(hit.url)" + (hit.date.map { " | \($0)" } ?? "")
                                + "\n  " + String(hit.summary.prefix(160))
                        }.joined(separator: "\n")
                        finishTool(true, lines.isEmpty ? "没有搜到结果" : String(lines.prefix(4000)))
                        messages.append(ChatMessage(role: .user,
                                                    content: Self.okFeedback(lines.isEmpty ? "没有搜到结果" : lines)))
                    } catch is CancellationError {
                        finishTool(false, "已取消")
                        throw CancellationError()
                    } catch {
                        finishTool(false, "搜索失败：\(error.localizedDescription)")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .notFound, message: "搜索失败：\(error.localizedDescription)", hint: "换个 query 或直接回答"))))
                    }

                case .fetch:
                    guard run.fetches < Budget.fetch else {
                        finishTool(false, "fetch 到 \(Budget.fetch) 次上限了")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .budgetExceeded, message: "fetch 到 \(Budget.fetch) 次上限了", hint: nil))))
                        continue
                    }
                    let rawURL = call["url"]?.stringValue ?? ""
                    guard !rawURL.isEmpty else {
                        finishTool(false, "缺 `url`")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .missingField, message: "缺 `url`", hint: nil))))
                        continue
                    }
                    do {
                        let page = try await fetchClient.fetch(rawURL)
                        run.fetches += 1
                        let body = String(page.markdown.prefix(AgentMaterial.maxChars))
                        finishTool(true, "\(page.title.isEmpty ? rawURL : page.title) · \(page.markdown.count) 字符")
                        messages.append(ChatMessage(role: .user,
                                                    content: Self.okFeedback("标题：\(page.title)\n\(body)")))
                    } catch is CancellationError {
                        finishTool(false, "已取消")
                        throw CancellationError()
                    } catch {
                        finishTool(false, "读取失败：\(error.localizedDescription)")
                        messages.append(ChatMessage(role: .user, content: Self.failFeedback(ToolFailure(
                            code: .notFound, message: "读取失败：\(error.localizedDescription)", hint: nil))))
                    }

                case .ask:
                    break
                }
            }

            elapsed = Date().timeIntervalSince(startedAt)
            phase = .done
            if let askedQuestion {
                runOutcome = .asked
                runQuestion = askedQuestion
                pushTrace(.output("它想先确认：\(askedQuestion) —— 回一句就好"))
            } else if let overBudget {
                runOutcome = .overBudget
                pushTrace(.output("\(overBudget)：已完成 \(writes) 个动作。还可以再说一句接着改。"))
            } else if let finishSummary, !finishSummary.isEmpty {
                runOutcome = .done
                pushTrace(.output(finishSummary))
            }
            if runOutcome == .done, writes > 0, let canvasID {
                workspace.recordMetric(.canvasGenerated, canvasID: canvasID, source: "agent")
            }
            finishRun()
            task = nil
        } catch is CancellationError {
            let rolled = rollback(changeSet: changeSet, canvas: canvasID, workspace: workspace)
            finishCancelled(run, rollbackNote: rolled ? "已停止，本轮改动已撤回" : "已停止")
        } catch {
            let rolled = rollback(changeSet: changeSet, canvas: canvasID, workspace: workspace)
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            runOutcome = .failed
            pushTrace(.output(rolled && !message.contains("撤回") ? "\(message)（本轮改动已撤回）" : message,
                              failed: true))
            phase = .failed
            elapsed = Date().timeIntervalSince(startedAt)
            finishRun()
            task = nil
        }
    }

    /// 编辑 loop 失败/取消 → 整轮撤回（只有它在撤销栈顶才生效）
    @discardableResult
    private func rollback(changeSet: UUID?, canvas: CanvasID?, workspace: WorkspaceModel) -> Bool {
        guard let changeSet, let canvas else { return false }
        return workspace.undo(changeSet: changeSet, canvas: canvas)
    }

    /// 回喂 JSON 里那句人话（"\n（b2 现在高 75…）"）给右栏当工具结果
    private static func readable(_ feedback: String) -> String {
        guard let range = feedback.range(of: "\n（") else { return feedback }
        var text = String(feedback[range.upperBound...])
        if text.hasSuffix("）") { text.removeLast() }
        return text
    }

    private func makeSnapshot(_ canvas: CanvasID, workspace: WorkspaceModel,
                              aliases: CanvasAliasTable) -> CanvasSnapshot {
        let blocks = workspace.store.blocks(in: canvas).sorted { lhs, rhs in
            if abs(lhs.frame.y - rhs.frame.y) > 0.5 { return lhs.frame.y < rhs.frame.y }
            return lhs.frame.x < rhs.frame.x
        }
        // P3 §4.2：别名用画布级稳定表（bN 跨轮不变），删掉的块在本轮表里消失但号不回收
        aliases.sync(from: workspace.store.aliasBook(canvas), present: Set(blocks.map(\.id)))
        let items = blocks.map { block in
            CanvasSnapshot.Item(id: block.id, kind: block.kind, title: block.title, text: block.text,
                                frame: block.frame, style: block.style)
        }
        let model = workspace.store.canvas(canvas)
        return CanvasSnapshot(canvasID: canvas,
                              title: model?.title ?? "未命名",
                              size: model?.size ?? Size(CanvasDefaults.size),
                              items: items,
                              relations: workspace.store.relations(in: canvas))
    }

    // MARK: - 回喂格式（§6：一行 JSON + 一句人话）

    private static func failFeedback(_ failure: ToolFailure) -> String {
        var obj: [String: JSONValue] = ["ok": .bool(false),
                                        "code": .string(failure.code.rawValue),
                                        "message": .string(failure.message)]
        if let hint = failure.hint { obj["hint"] = .string(hint) }
        return "结果：\(ToolCallParser.renderJSON(obj))"
    }

    private static func okFeedback(_ text: String) -> String {
        "结果：\(ToolCallParser.renderJSON(["ok": .bool(true), "content": .string(text)]))"
    }

    private static func getFeedback(_ id: BlockID, snapshot: CanvasSnapshot,
                                    aliases: CanvasAliasTable) -> String {
        guard let item = snapshot.item(id) else {
            return failFeedback(ToolFailure(code: .unknownBlock, message: "块不在画布上", hint: nil))
        }
        let alias = aliases.alias(for: id) ?? "?"
        var obj: [String: JSONValue] = [
            "ok": .bool(true),
            "block": .string(alias),
            "title": item.title.map { .string($0) } ?? .null,
            "text": .string(item.text),
            "height": .int(Int(item.frame.height)),
        ]
        let relations = snapshot.relations
            .filter { $0.from == id || $0.to == id }
            .map { relation -> JSONValue in
                let a = aliases.alias(for: relation.from) ?? "?"
                let b = aliases.alias(for: relation.to) ?? "?"
                return .string("\(a)→\(b) \(relation.label.chineseName)")
            }
        obj["relations"] = .array(relations)
        let column = snapshot.items
            .filter { $0.id != id && abs($0.frame.x - item.frame.x) < 1 }
            .sorted { $0.frame.y < $1.frame.y }
            .map { other -> JSONValue in
                let name = aliases.alias(for: other.id) ?? "?"
                return .string(other.frame.y > item.frame.y ? "\(name) 在下" : "\(name) 在上")
            }
        obj["column"] = .array(column)
        return "结果：\(ToolCallParser.renderJSON(obj))"
    }

    // MARK: - 各步

    /// 一次运行的计数器与选择：**类**（不是 struct）—— 修复闭包要跟主流程共享同一份计数
    private final class RunPlan {
        let model: String
        let thinking: ThinkingLevel
        /// = TurnID = runID（P3：事件流 origin 与对话记录同一个 UUID）
        let turnID: UUID
        var searches = 0
        var fetches = 0
        var chats = 0

        init(model: String, thinking: ThinkingLevel, turnID: UUID) {
            self.model = model
            self.thinking = thinking
            self.turnID = turnID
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
        let think = startThinking()
        let reply: ChatReply
        do {
            reply = try await chat.complete(
                AgentPrompts.repairMessages(previousJSON: previous, issues: issues),
                options: ChatClient.Options(model: run.model, thinking: run.thinking, jsonObject: true))
        } catch {
            failThinking(think, error: error)
            throw error
        }
        account(reply, run: run)
        finishThinking(think, reply: reply)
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
        // 写 stderr：stdout 重定向到文件时是全缓冲，进程被 kill 会丢掉最后几行（走查踩过）
        let stamp = String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        FileHandle.standardError.write(Data("[agent \(ProcessInfo.processInfo.processIdentifier) \(stamp)] \(text)\n".utf8))
        #endif
    }

    private func checkCancel() throws {
        if Task.isCancelled { throw CancellationError() }
    }

    /// 开轮记号（P3 §3）：第一次写画布之前落 `start` 行 —— 只有它能在崩溃后说出"这一轮开过"。
    private func beginRun(canvas: CanvasID, input: String) {
        do {
            try traceStore.appendStart(TraceStart(runID: runID, startedAt: startedAt, input: input),
                                       canvas: canvas)
        } catch {
            Self.debugLog("trace start 落盘失败: \(error)")
            traceWriteError = "对话没存下来：\(error)"
        }
    }

    /// 一轮结束（成功 / 失败 / 取消都走）：把这一轮落进画布历史，重开画布还能回看。
    /// 落盘失败就把 trace 留在内存里，不丢用户在眼前看到的东西。
    private func finishRun() {
        guard let canvas = activeCanvas, !runPersisted else { return }
        runPersisted = true
        let run = TraceRun(id: runID, startedAt: startedAt,
                           seconds: Date().timeIntervalSince(startedAt), entries: trace,
                           changeSetID: runChangeSet, outcome: runOutcome,
                           question: runQuestion, model: model.rawValue)
        // P3 §6.2：失败/取消 → 原句交回输入条（用户不必重打）；成功类收掉旧回填
        if (runOutcome == .failed || runOutcome == .cancelled), !runInput.isEmpty {
            refill = RefillRequest(text: runInput)
        } else if runOutcome == .done || runOutcome == .asked || runOutcome == .overBudget {
            refill = nil
        }
        do {
            try traceStore.append(run, canvas: canvas)
            // 跑一半切去别的画布：这一轮属于 activeCanvas，不能塞进当前显示画布的历史
            if historyCanvas == canvas { history.append(run) }
            trace = []
            traceWriteError = nil
        } catch {
            Self.debugLog("trace 落盘失败: \(error)")
            traceWriteError = "对话没存下来：\(error)"
        }
    }

    /// §5.4：画布保持原样，右栏也必须在轨迹里留一行「已取消 · 本次调用了 3 次检索」——
    /// 不写这一行的话，界面上和"还没跑过"长得一模一样。
    private func finishCancelled(_ run: RunPlan, rollbackNote: String?) {
        phase = .cancelled
        runOutcome = .cancelled
        elapsed = Date().timeIntervalSince(startedAt)
        let summary = AgentRunSummary.cancelled(searches: run.searches,
                                                fetches: run.fetches,
                                                chats: run.chats)
        pushTrace(.output(rollbackNote.map { "\($0)（\(summary)）" } ?? summary))
        finishRun()
        task = nil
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
