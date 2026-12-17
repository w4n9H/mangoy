import AppKit
import Foundation
import MangoYCore

/// 一条输入背后的**单一模型自主 loop**。
///
/// 没有固定流水线、没有本地输入分类：用户原话原样交给模型，先做什么（fetch / search /
/// read / ls / grep）由它自己决定；新建画布用一次 `create_canvas`，改当前画布用 `canvas` 操作。
/// 本地只做三件事：校验（格式 + UrlGuard / PathGate）、排版（DraftComposer + 两趟量高）、
/// 记账（一条 ChangeSet，失败或取消整轮撤回）。
///
/// 右栏只认 `trace`（思考 / 工具调用 / output）。
@MainActor
final class AgentSession: ObservableObject {

    enum Phase: String {
        case idle
        case running
        case done
        case failed
        case cancelled
    }

    /// 单页正文喂给模型的字符上限；用户输入原样传入，只在极端长时截断
    private static let maxPageChars = 6_000
    private static let maxInputChars = 12_000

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
    /// 这一轮（进行中）的轨迹：输入 / 思考 / 工具调用 / output，按发生顺序追加
    @Published private(set) var trace: [TraceEntry] = []
    /// 这张画布以前跑过的轮次（落盘历史，重开画布也能看）
    @Published private(set) var history: [TraceRun] = []
    @Published private(set) var usage = ChatUsage.zero
    @Published private(set) var costYuan: Double = 0
    @Published private(set) var elapsed: TimeInterval = 0
    /// 这一轮是在改已有的画布（不是新建画布）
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
        case .tool: return last.status == .running ? "\(TraceFormatter.displayName(last.title))…" : ""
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

    // MARK: - 控制

    func run(_ raw: String, model workspace: WorkspaceModel) {
        guard task == nil, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        // 当前有画布（有块 = 改它；空画布 = 写进这张）都归它；只有没有画布才让模型新建一张
        let canvas = workspace.selectedCanvas
        let hasBlocks = canvas.map { !workspace.store.blocks(in: $0).isEmpty } ?? false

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
        isEditing = hasBlocks
        activeCanvas = canvas
        if let canvas {
            beginRun(canvas: canvas, input: trimmed)
        }
        task = Task { [weak self] in
            await self?.executeLoop(trimmed, workspace: workspace)
        }
    }

    func cancel() {
        task?.cancel()
    }

    // MARK: - 单一模型自主 loop

    private func executeLoop(_ raw: String, workspace: WorkspaceModel) async {
        defer { task = nil; workspace.agentRunning = false }
        Self.debugLog("run start: \(raw.prefix(40))")
        let run = RunPlan(model: model.rawValue, thinking: thinking, turnID: runID)
        var changeSet: UUID?
        var canvasID: CanvasID? = activeCanvas
        /// 开轮时就有一张选中画布（空画布也一样）：`beginRun` 已在 `run` 里记过，新建分支不重复记账
        let startedWithCanvas = activeCanvas != nil
        do {
            let key = try key()
            let chat = ChatClient(key: key)
            let search = SearchClient(key: key)
            let fetchClient = FetchClient(key: key)

            // 授权根只来自用户原话里真实存在的本机文档路径（读文件的门禁）
            let gate = PathGate(roots: InputParser.localRoots(in: raw))
            let local = LocalTools(gate: gate)
            let aliases = CanvasAliasTable()
            var snapshot: CanvasSnapshot? = canvasID.map {
                makeSnapshot($0, workspace: workspace, aliases: aliases)
            }
            let priorCanvas = canvasID
            let prior = AgentContext.priorBlock(turns: AgentContext.priorTurns(from: history) { cs in
                guard let priorCanvas else { return false }
                return workspace.store.isUndone(cs, canvasID: priorCanvas)
            })
            var messages: [ChatMessage] = [
                ChatMessage(role: .system, content: AgentPrompts.system),
                ChatMessage(role: .user, content: AgentPrompts.user(
                    input: Self.clippedInput(raw),
                    canvas: snapshot.map { CanvasSummary.render($0, aliases: aliases) },
                    canvasIsEmpty: snapshot?.items.isEmpty ?? false,
                    prior: prior)),
            ]

            // 本次真正读到的来源：create_canvas 落块时按正文匹配挂到块上
            var sources: [DraftSource] = []
            var writes = 0
            var lastCode: ToolErrorCode?
            var streak = 0
            var finishSummary: String?
            var askedQuestion: String?
            var createdCanvas: CanvasID?
            var createdTitle = ""
            var createdSections = 0
            var createdRelations = 0
            var createdOverflowed = false

            let origin = Origin.agent(session: run.turnID)

            func noteFailure(_ failure: ToolFailure) throws {
                if lastCode == failure.code { streak += 1 } else { lastCode = failure.code; streak = 1 }
                if streak >= 2 {
                    throw Failure(message: "它连续两次卡在 \(failure.code.rawValue) 上 —— 这条指令它做不出来，本轮改动已撤回。")
                }
            }

            func mutate(_ build: (TurnBuilder) throws -> Void) throws {
                guard let canvas = canvasID else { throw Failure(message: "当前没有画布") }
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
                guard let current = snapshot, let item = current.item(id) else {
                    return "结果：{\"ok\":true}"
                }
                let alias = aliases.alias(for: id) ?? "?"
                let oldHeight = item.frame.height
                let result = IncrementalLayout.settle(block: id, newHeight: heights[id] ?? oldHeight, in: current)
                if let result, !result.updates.isEmpty {
                    try mutate { try $0.setFrames(result.updates) }
                }
                let newHeight = result?.height ?? oldHeight
                let pushed = (result?.pushed ?? []).map { aliases.alias(for: $0) ?? "?" }
                let overflowed = result?.overflowed ?? false
                snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)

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
                guard let current = snapshot else { throw Failure(message: "当前没有画布") }
                switch op {
                case .get:
                    return "结果：{\"ok\":true}"

                case .updateText(let id, let text):
                    try mutate { try $0.updateText(text, for: id) }
                    let heights = await measure([id], in: workspace)
                    return try await settle(id, heights: heights)

                case .renameBlock(let id, let title):
                    try mutate { try $0.renameTitle(title, for: id) }
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    let renamed = aliases.alias(for: id) ?? "?"
                    return "结果：{\"ok\":true,\"block\":\"\(renamed)\"}"

                case .setStyle(let id, let patch):
                    let base = current.item(id)?.style ?? .default
                    let style = patch.applied(to: base)
                    try mutate { try $0.setStyle(style, for: id) }
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    let styled = aliases.alias(for: id) ?? "?"
                    return "结果：{\"ok\":true,\"block\":\"\(styled)\"}"

                case .addBlock(let after, let kind, let title, let text, let source):
                    guard let placement = IncrementalLayout.placeNewBlock(after: after, in: current) else {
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
                        created = try turn.addBlock(canvas: current.canvasID, kind: kind, frame: frame,
                                                    title: title, text: text, source: record)
                    }
                    guard let newID = created else { throw Failure(message: "加块没拿到 id") }
                    // 别名跟着画布级稳定表走（makeSnapshot 里同步）；不再在本轮临时排号
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    let heights = await measure([newID], in: workspace)
                    return try await settle(newID, heights: heights)

                case .deleteBlock(let id):
                    let alias = aliases.alias(for: id) ?? "?"
                    try mutate { try $0.deleteBlocks([id]) }
                    aliases.remove(id)
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"block\":\"\(alias)\",\"deleted\":true}"

                case .addRelation(let from, let to, let label):
                    let a = aliases.alias(for: from) ?? "?"
                    let b = aliases.alias(for: to) ?? "?"
                    try mutate { try $0.addRelation(from: from, to: to, label: label) }
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true,\"from\":\"\(a)\",\"to\":\"\(b)\",\"label\":\"\(label.rawValue)\"}"

                case .removeRelation(let from, let to, let label):
                    guard let relation = current.relations.first(where: {
                        $0.from == from && $0.to == to && $0.label == label
                    }) else {
                        throw Failure(message: "要删的关系已经不存在了")
                    }
                    try mutate { try $0.removeRelation(relation.id) }
                    snapshot = makeSnapshot(current.canvasID, workspace: workspace, aliases: aliases)
                    return "结果：{\"ok\":true}"

                case .done(let text):
                    finishSummary = text
                    return "结果：{\"ok\":true}"
                }
            }

            // 不设次数 / 时长上限：模型自己决定什么时候收尾；嫌久由用户点停止（已做改动整轮撤回）。
            loop: while true {
                try checkCancel()
                run.chats += 1
                let think = startThinking()
                let reply: ChatReply
                do {
                    reply = try await chat.complete(
                        messages,
                        options: ChatClient.Options(model: run.model, thinking: run.thinking,
                                                    jsonObject: false, tools: AgentToolSchemas.all))
                } catch {
                    failThinking(think, error: error)
                    throw error
                }
                account(reply, run: run)
                finishThinking(think, reply: reply)

                // 没有工具调用 = 模型直接回答了（收尾的另一种形态）
                if reply.toolCalls.isEmpty {
                    let answer = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !answer.isEmpty { finishSummary = answer }
                    break loop
                }
                messages.append(ChatMessage(toolCalls: reply.toolCalls, content: reply.content,
                                            reasoning: reply.reasoning))

                for rawCall in reply.toolCalls {
                    try checkCancel()
                    let call: ToolCall
                    do {
                        call = try ToolCallParser.parse(name: rawCall.name, arguments: rawCall.arguments)
                    } catch let failure as ToolFailure {
                        Self.debugLog("parse fail \(failure.code.rawValue): \(rawCall.name) \(rawCall.arguments.prefix(120))")
                        pushTrace(.tool("parse", summary: "工具调用参数不合法", detail: rawCall.arguments, status: .failed))
                        try noteFailure(failure)
                        messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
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
                    case .createCanvas:
                        if let current = snapshot, !current.items.isEmpty {
                            let failure = ToolFailure(code: .canvasExists,
                                                      message: "当前画布已经有块了，只能改它",
                                                      hint: "用 canvas 操作改这张；要新建别的画布请让用户按 ⌘N")
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                            continue
                        }
                        let check = CanvasDraftValidator.validate(ToolCallParser.renderJSON(call.fields))
                        guard check.isReady, let draft = check.draft else {
                            let detail = check.issues.map(\.message).joined(separator: " ")
                            let failure = ToolFailure(code: .canvasInvalid,
                                                      message: "create_canvas 没通过校验：\(detail)",
                                                      hint: "照问题清单改完，重新输出完整的 create_canvas")
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                            continue
                        }
                        let plan = DraftComposer.plan(draft,
                                                      canvasSize: snapshot?.size ?? Size(CanvasSizePreset.current.size),
                                                      sources: sources)
                        guard let installed = AgentInstaller.install(plan, sources: sources,
                                                                      origin: origin,
                                                                      intent: "整理 \(draft.title)",
                                                                      into: snapshot?.canvasID,
                                                                      model: workspace) else {
                            let why = workspace.errorMessage ?? "落块失败"
                            finishTool(false, why)
                            throw Failure(message: why)
                        }
                        canvasID = installed.canvas
                        activeCanvas = installed.canvas
                        changeSet = installed.changeSet
                        runChangeSet = installed.changeSet
                        if !startedWithCanvas {
                            beginRun(canvas: installed.canvas, input: runInput)
                        }
                        workspace.needsInitialFit = true
                        let heights = await measure(installed.blocks, in: workspace)
                        try checkCancel()
                        let second = AgentInstaller.applyMeasured(heights, plan: plan, installed: installed,
                                                                  origin: origin, model: workspace)
                        workspace.fit()
                        createdCanvas = installed.canvas
                        createdTitle = draft.title
                        createdSections = draft.sections.count
                        createdRelations = draft.relations.count
                        createdOverflowed = second.overflowed
                        if second.overflowed {
                            finishTool(false, "版面超出画布，已把块夹进界内（可能互相压住）")
                        } else {
                            finishTool(true, "《\(draft.title)》\(draft.sections.count) 块 · \(draft.relations.count) 条关系")
                        }
                        break loop

                    case .canvas, .done:
                        guard let current = snapshot else {
                            let failure = ToolFailure(code: .noCanvas, message: "当前还没有画布，不能用 canvas 操作",
                                                      hint: "用 create_canvas 新建一张")
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                            continue
                        }
                        let op: CanvasOp
                        do {
                            op = try CanvasOpValidator.validate(call, snapshot: current, aliases: aliases,
                                                                sourceGate: local.gate)
                        } catch let failure as ToolFailure {
                            Self.debugLog("reject \(failure.code.rawValue): \(failure.message)")
                            finishTool(false, failure.message + (failure.hint.map { " · \($0)" } ?? ""))
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                            continue
                        }
                        switch op {
                        case .done(let text):
                            finishTool(true, text)
                            finishSummary = text
                            break loop
                        case .get(let id):
                            let feedback = Self.getFeedback(id, snapshot: current, aliases: aliases)
                            finishTool(true, feedback)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: feedback))
                            continue
                        default:
                            break
                        }
                        do {
                            let feedback = try await apply(op)
                            writes += 1
                            finishTool(true, Self.readable(feedback))
                            Self.debugLog("ok \(op) -> \(feedback.prefix(160))")
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: feedback))
                        } catch let failure as ToolFailure {
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                        } catch {
                            finishTool(false, (error as? LocalizedError)?.errorDescription ?? "\(error)")
                            throw error
                        }

                    case .read:
                        let path = call["path"]?.stringValue ?? ""
                        do {
                            let out = try local.read(path: path,
                                                     offset: call["offset"]?.intValue,
                                                     limit: call["limit"]?.intValue)
                            if let resolved = try? local.gate.resolve(path),
                               !sources.contains(where: { $0.localPath == resolved.path }) {
                                sources.append(DraftSource(kind: .file,
                                                           title: resolved.lastPathComponent,
                                                           localPath: resolved.path))
                            }
                            finishTool(true, String(out.prefix(4000)))
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.okFeedback(out)))
                        } catch let failure as ToolFailure {
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                        }

                    case .ls:
                        do {
                            let out = try local.ls(path: call["path"]?.stringValue ?? "",
                                                   pattern: call["pattern"]?.stringValue)
                            finishTool(true, String(out.prefix(4000)))
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.okFeedback(out)))
                        } catch let failure as ToolFailure {
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                        }

                    case .grep:
                        do {
                            let out = try local.grep(path: call["path"]?.stringValue ?? "",
                                                     pattern: call["pattern"]?.stringValue ?? "",
                                                     ignoreCase: call["ignore_case"]?.boolValue ?? false,
                                                     maxResults: call["max_results"]?.intValue)
                            finishTool(true, String(out.prefix(4000)))
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.okFeedback(out)))
                        } catch let failure as ToolFailure {
                            finishTool(false, failure.message)
                            try noteFailure(failure)
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(failure)))
                        }

                    case .search:
                        let query = call["query"]?.stringValue ?? ""
                        guard !query.isEmpty else {
                            finishTool(false, "缺 `query`")
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(ToolFailure(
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
                            messages.append(ChatMessage(toolCallID: rawCall.id,
                                                        content: Self.okFeedback(lines.isEmpty ? "没有搜到结果" : lines)))
                        } catch is CancellationError {
                            finishTool(false, "已取消")
                            throw CancellationError()
                        } catch {
                            finishTool(false, "搜索失败：\(error.localizedDescription)")
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(ToolFailure(
                                code: .notFound, message: "搜索失败：\(error.localizedDescription)", hint: "换个 query 或直接回答"))))
                        }

                    case .fetch:
                        let rawURL = call["url"]?.stringValue ?? ""
                        guard !rawURL.isEmpty else {
                            finishTool(false, "缺 `url`")
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(ToolFailure(
                                code: .missingField, message: "缺 `url`", hint: nil))))
                            continue
                        }
                        do {
                            let page = try await fetchClient.fetch(rawURL)
                            run.fetches += 1
                            let title = page.title.isEmpty ? rawURL : page.title
                            if !sources.contains(where: { $0.url == rawURL }) {
                                sources.append(DraftSource(kind: .web, title: title, url: rawURL))
                            }
                            let body = String(page.markdown.prefix(Self.maxPageChars))
                            finishTool(true, "\(title) · \(page.markdown.count) 字符")
                            messages.append(ChatMessage(toolCallID: rawCall.id,
                                                        content: Self.okFeedback("标题：\(title)\n\(body)")))
                        } catch is CancellationError {
                            finishTool(false, "已取消")
                            throw CancellationError()
                        } catch {
                            finishTool(false, "读取失败：\(error.localizedDescription)")
                            messages.append(ChatMessage(toolCallID: rawCall.id, content: Self.failFeedback(ToolFailure(
                                code: .notFound, message: "读取失败：\(error.localizedDescription)", hint: nil))))
                        }

                    case .ask:
                        break
                    }
                }
            }

            elapsed = Date().timeIntervalSince(startedAt)
            phase = .done
            if let askedQuestion {
                runOutcome = .asked
                runQuestion = askedQuestion
                pushTrace(.output("它想先确认：\(askedQuestion) —— 回一句就好"))
            } else if let createdCanvas {
                runOutcome = .done
                let suffix = createdOverflowed ? "（版面超出画布，块被夹进界内，可能压住）" : ""
                pushTrace(.output("已生成《\(createdTitle)》：\(createdSections) 块 · \(createdRelations) 条关系\(suffix)"))
                workspace.recordMetric(.canvasGenerated, canvasID: createdCanvas, source: "agent")
                // 写进已有的空画布不算「新建画布」（⌘N 时已记过）
                if !startedWithCanvas {
                    workspace.recordMetric(.canvasCreated, canvasID: createdCanvas, source: "agent")
                }
            } else if let finishSummary, !finishSummary.isEmpty {
                runOutcome = .done
                pushTrace(.output(finishSummary))
            }
            if runOutcome == .done, createdCanvas == nil, writes > 0, let canvasID {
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

    /// 原话太长时只在极端情况截断（正文类输入优先落文件再让模型 read）
    private static func clippedInput(_ raw: String) -> String {
        guard raw.count > maxInputChars else { return raw }
        return String(raw.prefix(maxInputChars)) + "\n…（输入过长，后面省略 \(raw.count - maxInputChars) 字）"
    }

    // MARK: - 各步

    /// 一次运行的计数器与选择：**类**（不是 struct）—— 主流程与调用共享同一份计数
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
