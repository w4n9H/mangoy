# P5 库内问答与能力开放：micro rag agent + 本地端口（设计稿）

> 状态：**已交付 · 2026-12-15**（P5.1a/b 库内问答、P5.2a/b 本地只读服务已完成；P5.1c 语义召回冻结；P5.2 不含外部写入）。前置：P4 已交付（tag `0.0.4`，门禁 317 绿，`P4-functional-design.md` §13）。
> 输入：`P0-functional-design.md` §3 的 D5（FTS5 已立；micro rag agent 放 P5.1；**不引外部 embedding、不引本地 Qwen**；原计划试系统内置 `NLEmbedding` 的 P5.1c 已于 2026-12-15 冻结，纯 FTS + LLM 筛选路线够用，见 §11）与 D7（默认关、只听 `127.0.0.1`、每次开启一次性 token、默认只读、写能力单开、调用记录）+ §4 的 P5 / P6 行（P5 = 库内问答 + 能力开放，内部 P5.1 / P5.2 两个出口；P6 = 打磨与指标）。
> 这一页只回答一件事：**库里的东西，除了人翻，能不能直接问；同一套答案，能不能让本机其他应用拿到。**
> P5.1 的检索主路 = **FTS5 OR 召回候选 → LLM 相关性筛选（借鉴 `autocoder-nano` 的 `doc_filter.py`：`yes/no` + 0–10 分、阈值 6）→ 带引用的回答 / 明说拒答**；纯关键词检索，内置语义召回已冻结。
> 不改 D1（事件流是唯一真相）：问答**不写画布事件流、不写 `agent-trace.jsonl`**；P5.2 已拍板**不开放外部写入**（§9 #6），只暴露只读的 `/v1/health`、`/v1/search`、`/v1/ask`；未来若加写入口，再走既有 `CanvasCommand` → `ChangeSet`。

---

## 1. 目标与非目标

**目标剧本**

1. 在「搜索」面切到「提问」，输入一句跨画布的问题（例：「我过去关于证据回链写过哪些原则？」）→ 出来一段结论，每条结论句尾带 `[1][2]`；下方引用列表每条 = 画布名 + 块标题 + 片段；点一条 → 切回那张画布、选中那个块并居中。
2. 问一个库里没写过的（例：「明天上海天气」），或只是关键词沾边、主题并不相关的问题 → 明确说「没有足够依据」，不生成结论；若检索有弱相关片段，只把它们**原样**列在「找到的相近内容（未生成回答）」下。
3. 两张画布对同一问题说法不同 → 回答里并列两边各带引用，并指出「来源之间有冲突，未合并」，不合成一个结论。
4. 设置里新增「开放服务」：默认「已关闭 · 其他应用无法访问」；此时 `lsof -iTCP:8787` 无监听。
5. 打开开关 → 状态变「监听 `127.0.0.1:8787`」，显示本次一次性口令（可复制、可重新生成，不落盘）；在终端 `curl` 带口令调 `/v1/search`、`/v1/ask` 拿到带引用的结果；不带或带错口令 → 401 且响应里没有任何库内容；设置页「最近调用」出现记录（时间 / 来源应用 / 类型 / 读取范围 / 结果：回答或拒答）。
6. 允许读取改成「仅指定标签」→ 该标签之外的问题/检索返回空或拒答；关掉开关 → 端口立刻停止监听；若 8787 被别的进程占着 → 服务不启动、提示换端口，画布 / 搜索 / 图谱照常可用。

**非目标（P5 不做）**

- 多轮追问 / 对话记忆：RAG 是**单轮**问答；不记会话、不落盘，要追问就重新问（见 §9）。
- 把回答自动写成新画布 / 新块 / 自动建 `CanvasLink`：不做。回答是临时只读视图，只提供「复制回答」与「点回来源块」。
- 外部 embedding API（如火山 Ark / Doubao 等）：**不考虑**；外部 embedding 多一个 key、多一份外发数据，P5 不引入（§9 #1）。
- 本地小模型（Qwen 等）部署、完全离线模型：P0 D5 的待拍板项，本轮不引入（§9 #2）。
- 内置语义召回（`NLEmbedding` / 向量表 / 混合召回，原 P5.1c）：**已冻结**（2026-12-15，§11）。纯 FTS OR 召回 + LLM 相关性筛选已够用；不引任何向量依赖、不维护 `block_vectors`。若以后"同义改写搜不到"成为真实痛点，优先评估用同一个 LLM 做查询扩词（仍零本地依赖），而不是重启向量索引。
- 局域网 / 公网 / 远程鉴权 / HTTPS / mDNS 发现：D7 与 PRD 明确不做。
- MCP / 工具协议 / SSE 流式 / 跨域：本轮只 HTTP JSON（§9 #5）。
- 外部写入（追加块 / 修改 / 删除）：**不在 P5.2**（2026-12-15 拍板，§9 #6）；对外只暴露 `health` / `search` / `ask` 三个只读接口，写能力未来另议。
- 检索源扩展到 `agent-trace.jsonl` 对话记录：延续 P4 边界，不纳入。
- 备份与恢复完善：不属于 P5（留给 P6 待办）。
- 应用内提问的调用记录 / 历史：PRD 的调用记录只针对外部调用；应用内提问为内存态（§9 #4）。

---

## 2. 现状盘点：P4 交付后已有 / 缺什么

**已有（直接当 P5 地基）**

| 已有 | 出处 |
|---|---|
| FTS5 跨画布检索：中文 bigram + 单字 LIKE 回退、`SearchScope { includeArchived, tag, canvas }`、`BlockHit { canvas, block, title, body, range }`、`searchCount`、`.broken` 降级与重建 | `SearchIndex.swift`、`CanvasStore.swift:224-252`、`Projection` |
| 搜索面与范围条（含归档 / 标签 chips / 状态行 / 键盘选择） | `SearchPane.swift`、`WorkspaceModel.search*` |
| 跳回来源块：切回 `.canvas` + 选中唯一块 + `centerOn` + `flash` | `WorkspaceModel.swift:580`（`jump(to:on:)`） |
| 三栏 + 模式切换（画布 / 图谱 / 搜索），`.search` 时右栏自动收起 | `RootView.swift`、`WorkspaceModel.swift:46`、`WorkspaceMode` |
| 模型调用：`ChatClient.complete(_:options:)`（`ChatMessage` / `ChatReply` / `ChatUsage` / `ThinkingLevel`；`Options { model, thinking, jsonObject, maxTokens }`）、`DeepSeekClient.Model { flash, pro }`、`DeepSeekPricing.costUSD`、`DeepSeekError` 可读文案 | `ChatClient.swift`、`DeepSeekClient.swift` |
| 来源对象：`Block.sourceID` → `Source { kind, title, url, path, capturedAt }`（引用可显示来源标题/链接/时间） | `Entities.swift:105,187-193` |
| 密钥与偏好：`SecretStore` / `KeychainSecretStore`（`AgentSession.secretsForLaunch()`）；模型 chip 写 `UserDefaults` | `AgentSession.swift:118-127`、`DeepSeekSettingsView.swift` |
| 设置窗：`SettingsView` 分类 `general / model / data / about`，`frame(width: 800, height: 400)`，`SettingsShell` / `SettingsCardHeader` / `SettingsRow` 卡片度量 | `SettingsView.swift:17-90,350-399` |
| 统一写入：`CanvasCommand` → `ChangeSet`、`Origin { .human, .agent(session: UUID) }`、`CanvasStore.addBlock(...)`（`CanvasStore.swift:946-958`）；布局落块有 `CanvasLayoutPacker` | `Origin.swift`、`CanvasStore.swift`、`Agent/CanvasLayoutPacker.swift` |
| 行式日志先例：`AgentTraceStore` 按 `<logRoot>/canvases/<canvasID>/agent-trace.jsonl` 追加、半行容错 | `AgentTraceStore.swift` |
| 纪律：Core 无 SwiftUI，视图只读派生状态、发命令 | P0 D6 |

**缺的六块（后面每节各接一块）**

| 洞 | 事实 | 后果 |
|---|---|---|
| **A. 没有"问题 → 证据 → 回答"链路** | `SearchPane` 只有命中清单；Core 没有 `Retriever` / 回答生成 / prompt / 引用编号 | 只能搜关键字，不能问一句跨画布的话 |
| **B. 没有引用模型** | 没有把「回答里的 `[n]`」映射回 `(CanvasID, BlockID)` 的结构，也没有点引用跳回 | 「每条结论可点回来源块」这条门禁无处落 |
| **C. 没有"无依据就拒答"的硬闸** | 目前只有搜索无结果的文案；没有"调用模型前先判空、调用后校验引用、无有效引用即拒答" | 模型一编就是假答案，违反 PRD「没有足够依据时明确说明」 |
| **D. 没有本地服务** | 没有 HTTP 监听、端口、口令、允许读取范围、调用记录（写能力 P5.2 不做，§9 #6） | M2 能力开放整体缺失 |
| **E. 没有开放服务的配置与记录存储** | `UserDefaults` 只存外观 / 模型 chip；`~/.mangoy` 下没有 `service/` | 端口/范围无处存；调用记录无处写 |
| **F. 没有内置向量召回（已冻结）** | 原计划 P5.1c 试 `NLEmbedding`；2026-12-15 判定纯 LLM 路线够用，冻结为 backlog：不做探测、不建向量表、不维护增量 | 检索 = 纯关键词（FTS OR + bm25）；跨词召回靠 OR 宽召回 + LLM 裁判把关；重启条件见 §11 |
| **G. 没有候选相关性筛选** | P4 搜索命中的块全部平铺给用户；没有"这段到底能不能回答这个问题"的判定 | 关键词重合的无关块会混进回答 prompt，稀释拒答；需要一层 LLM 相关性裁判（借用 `autocoder-nano` 的 `doc_filter.py` 思路，见 §3.2） |

---

## 3. P5.1 · micro rag agent：问题 → 证据 → 带引用的回答 / 拒答

**出口（P5.1 门禁）**：拒答用例必须拒答；每条结论可点回来源块；问答不写画布事件流。

### 3.1 检索：FTS OR 召回候选池（纯关键词；语义召回已冻结）

- Core 新增目录 `MangoYCore/Sources/MangoYCore/RAG/`。检索**读投影**（`CanvasStore.search*` / `SearchIndex`），不读事件流——和 P4 搜索同一条链。
- **范围模型**（应用内与外部共用）：

```swift
public struct AskScope: Hashable, Sendable {
    public var includeArchived: Bool = false
    /// nil = 不限标签；空集 = 什么都不允许（「仅指定标签」但标签全被删光时用）
    public var tags: Set<TagID>? = nil
    /// 限定单张画布（目前 UI 不用，留给外部按画布收窄）
    public var canvas: CanvasID? = nil

    public static func intersect(_ a: AskScope, _ b: AskScope) -> AskScope
}
```

- **召回口径**：与 P4 搜索**同切词、相反组合**——P4 搜索是精准清单用 token **AND**；RAG 召回要宽，用 token **OR** 组 `MATCH`，`bm25` 排序；候选池上限 `recallLimit`（默认 24，可在设置页调，§3.4）、**每张画布最多 `perCanvasLimit` 块**（默认 4，防刷屏）；默认排除归档。范围不足时按排序补齐。不足两字的查询走 P4 既有的 LIKE 回退。候选池全部交给 §3.2 的相关性筛选，**不直接进回答 prompt**。
- **块就是检索单元**：P1 的块天然有界、自足（文本 / 网页摘要 / 文档摘要 / 分组），不再另切段。进 prompt 时超长正文按 ~1200 字窗口截断（边界对齐句号/换行），原文仍留作 UI 片段。
- **范围落地**：先由 `AskScope` 算出允许画布集合（`CanvasStore.canvases` + 标签归属；`canvas` 指定时只取一张），召回后在集合内过滤再截断；集合为空直接短路（见 3.3 拒答闸第 2 闸）。
- **内置语义召回（原 P5.1c，2026-12-15 冻结）**：不再实现 `EmbeddingProvider` / `NLEmbeddingProvider`、`block_vectors` 表、RRF 混合召回与设置页开关。理由：FTS OR 宽召回 + 二次 LLM 相关性裁判已能挡住关键词沾边的噪声，语义向量主要只补"同义改写"这一尚未成为痛点的场景，却要引入一整条同步/版本/重建/降级的派生数据链。保留 `RAGConfig.semanticRecallEnabled` 字段作配置兼容（默认 false，UI 不暴露、引擎不消费）；若将来重启，优先做 LLM 查询扩词而非向量索引（§11）。
- **唯一召回通道 FTS**：召回产物只是候选；**是否相关、是否回答、是否拒答由 3.2 相关性筛选与 3.3 引用校验决定**。

### 3.2 LLM 相关性筛选（RelevanceGate，借鉴 `autocoder-nano` 的 `doc_filter.py`）

**思路来源**：`autocoder-nano/src/autocoder_nano/rag/doc_filter.py` 对每个候选文档问一次「是否与问题相关」，回复 `yes/no + 0–10` 分，`score >= 阈值`（默认 6）才留进回答。这里**改成一次批量判定、独立一步、可单测**，作为 P5.1 的"证据闸"：召回要宽（OR），过闸要严（挡掉关键词沾边的噪声）；不相关的**不进回答模型**。

```swift
public struct GateJudgment: Hashable, Sendable {
    public let candidateIndex: Int   // 对应候选池序号（1 起）
    public let relevant: Bool
    public let score: Int            // 0–10
    public let reason: String?       // 可选，仅诊断 / 单测用，不展示给用户
}

public struct GateResult: Sendable {
    public let kept: [Citation]      // 通过筛选的候选（分数降序）；形状复用 Citation
    public let rejectedCount: Int
    public let judgments: [GateJudgment]
    public let usage: ChatUsage
}

public enum RelevanceGate {
    public static let defaultThreshold = 6    // 0–10 分制；relevant == true 且 score >= 阈值 才通过
    public static let maxCandidates = 24      // 候选池硬上限（设置里的 recallLimit 夹到 8...50，判官单次最多判 24 条）
    public static func judge(question: String, candidates: [Citation],
                             threshold: Int,
                             completer: TextCompleter) async throws -> GateResult
}
```

- **开关**：由 `RAGConfig.gateEnabled` 控制（默认开，§3.4）。关闭时**不调裁判**、候选全部视为 `kept`（仅供调试/高级用法；UI 标注「相关性筛选已关闭」）。
- **调用**：一次 `TextCompleter.complete` 批量判全部候选（**不是 N 次**）：`model = RAGConfig.gateModel`（默认 flash）、`thinking = .off`、`jsonObject = true`、`maxTokens = 800`；候选数 = min(`recallLimit`, 24)，每条给裁判 `[id] 画布标题 · 块标题\n正文前 360 字`，附问题原文（单次输入约 ≤ 10k 字符）。
- **Prompt 规则**（写进 `RAGPrompts.swift`，单测断言 system 含关键约束）：
  1. 只判断「这段内容能否为回答用户问题提供**直接依据**」；同主题、词面重合、泛泛相关 → 不算相关；
  2. 每个候选给 `yes/no` 与 `0–10` 分，二者必须一致：`yes` 对应 6–10，`no` 对应 0–5；
  3. 不回答问题、不补充知识、不评价其他候选；
  4. 只输出 JSON：`{"judgments":[{"id":1,"relevant":true,"score":8}]}`（`reason` 可选，≤ 40 字）。
- **通过条件**：`relevant == true && score >= config.gateThreshold`（默认 6；阈值范围 0–10，可在设置页调，§3.4）。注：`doc_filter.py:143` 原实现只卡 `score >= 阈值`、不看 `yes/no`；这里收紧为两者同时满足——`no/9` 这类自相矛盾的不通过（§9 #1）。
- **校验（Swift）**：
  - 解析 `judgments`；`id` 不在 `1...candidates.count` → 忽略；重复 `id` 取第一条；`score` 非整数或越界（<0 / >10）→ 该条按 0 分；`relevant` 非布尔 → 无效；
  - 候选没有对应判定（模型漏了）→ 按不通过（保守）；
  - `judgments` 不是数组 / 合法条目数为 0 / 非法 JSON → 带错误摘录**修复重试 1 次**，仍失败 → `RAGError.badOutput("相关性筛选没有返回可校验结果")`，**不生成回答**；
  - 裁判调用本身失败（网络 / 402 / 429 / 超时）→ `RAGError.modelFailed`，**不绕过筛选**去回答。
- **结果用途**：
  - `kept` 为空 → `.refused(.noRelevant)`，**不调用回答模型**（裁判 1 次是唯一模型调用）；
  - `kept` 非空 → 按 3.3 证据预算（`evidenceMaxSegments` 默认 12 段 / `evidenceMaxChars` 默认 6000 字，§3.4）装进回答 prompt，编号重排为 `1..m`；`rejected` 不进 prompt；
  - `RAGAnswer` 记录 `gate: GateSummary { judged, kept, threshold }`；UI 底部注明「相关性筛选：24 段候选中保留 5 段 · 阈值 6」；`usage` = 裁判 + 回答两次之和。
- **阈值与成本**：阈值默认 6，由 `RAGConfig` 提供、设置页可调（§3.4）；多一次 flash 短调用（输入约几 k token、输出 < 300 token），成本约为回答调用的零头；进度文案因此分两段：「正在从 N 张画布里找相关段落…」（召回 + 筛选）→「正在整理回答…」（回答）。

### 3.3 回答与引用：模型只选证据编号，引用由 Swift 落成真实块

**数据形状**（`RAG/RAGModels.swift`）

```swift
public struct CitationSource: Hashable, Sendable {
    public let title: String      // Source.title
    public let url: String?
    public let capturedAt: Date
}

public struct Citation: Hashable, Sendable {
    public let index: Int         // 1 起：候选池里是候选项号；回答里是证据编号 [n]
    public let canvas: CanvasID
    public let canvasTitle: String
    public let block: BlockID
    public let blockTitle: String?
    public let snippet: String    // 命中处前后各 ~60 字原文片段
    public let source: CitationSource?
}

public struct RAGConflict: Hashable, Sendable {
    public let summary: String    // 「[1] 说 X，[2] 说 Y」
    public let citations: [Int]
}

public struct GateSummary: Hashable, Sendable {
    public let judged: Int
    public let kept: Int
    public let threshold: Int
}

public enum RAGVerdict: String, Sendable { case answered, refused }
public enum RefusalReason: String, Sendable {
    case noHits              // 范围为空 / FTS 召回零命中 —— 不调模型
    case noRelevant          // 相关性筛选全不通过 —— 只调裁判，不调回答模型
    case insufficient        // 回答模型判定依据不足
    case noValidCitations    // 回答模型给了回答，但没有一条有效引用
}

public struct RAGAnswer: Sendable {
    public let question: String
    public let verdict: RAGVerdict
    public let answer: String             // refused 时为固定拒绝文案
    public let citations: [Citation]      // answered：正文实际引用到的块；refused：空
    public let conflicts: [RAGConflict]
    public let nearby: [Citation]         // refused 时最多 3 条原样命中（未生成回答）
    public let reason: RefusalReason?
    public let gate: GateSummary?         // noHits 时为 nil（没走到裁判）
    public let scopeSummary: String       // 「全部 24 张非归档画布」或「标签：知识管理」
    public let usage: ChatUsage           // 裁判 + 回答之和
    public let model: String?
}

public enum RAGError: Error, Equatable, LocalizedError {
    case emptyQuestion            // 问题空白 / 超 2000 字
    case modelUnavailable(String) // 无 key / 未配置模型
    case modelFailed(String)      // 网络 / 401 / 402 / 429 / 超时（带可读原因）
    case badOutput(String)        // 裁判或回答两次都没给出可校验 JSON
    case cancelled
}
```

**可测的模型缝**：

```swift
public protocol TextCompleter: Sendable {
    func complete(_ messages: [ChatMessage], options: ChatClient.Options) async throws -> ChatReply
}
extension ChatClient: TextCompleter {}
```

- 生产：`ChatClient(key: 取 Keychain)`；回答与裁判默认 `model = DeepSeekClient.Model.flash.rawValue`、`thinking = .off`、`jsonObject = true`（均可在设置页调，§3.4；裁判 maxTokens 固定 800、回答 1200）。无 key → `RAGError.modelUnavailable("还没配置模型密钥")`，UI 引导去设置 → 模型。
- 单测：假 completer 按脚本回 JSON / 抛错 / 计数调用次数——**拒答用例可断言"没调模型""只调了裁判""调了几次"**。

**回答 Prompt 硬规则**（`RAGPrompts.swift`，单测断言 system 文本含关键约束）

1. 只能依据给出的证据片段作答；不得使用证据之外的任何知识；
2. 每条结论句末必须带 `[n]`，`n` 只能是证据编号；可一句多引 `[1][2]`；
3. 证据不足 → `"verdict": "insufficient"`，不写结论；证据互相矛盾 → 并列呈现两边、各带引用，并在 `conflicts` 列出，不得合并成单一结论；
4. 不得写来源标题、网址、画布名、块 id、文件名等任何标识，也不得编造引用编号；
5. 只输出 JSON：`{"verdict":"answered"|"insufficient","answer":"...","conflicts":[{"summary":"...","citations":[1,2]}]}`。

证据以 `[1] 画布：<标题> · 块：<块标题或正文前 20 字>\n<片段>` 排给人看（模型看得见编号，但引用落库不靠它写回的标识）。证据只来自 `GateResult.kept`：按筛选分数降序、同分保持召回序；预算默认 ≤ 12 段、总字符 ≤ 6000（`evidenceMaxSegments` / `evidenceMaxChars`，设置页可调；装满即停，被截的段不编号不进 citations 候选）。`maxTokens` 给 1200 上限。

**校验与落引用（Swift，不交给模型）**

1. 解析 JSON；非法 / 缺字段 / verdict 非枚举 → 带着错误摘录**修复重试 1 次**（只多一次模型调用，不循环）；再失败 → `RAGError.badOutput`。
2. `insufficient` → `.refused(.insufficient)`：答案文本换成**固定文案**（不直接用模型自由文本，避免"半拒答"），`citations = []`，`nearby` 取 `kept` 前 3 条的原样片段。
3. `answered` → 从正文抽 `\[(\d+)\]`：
   - 越界编号（`> 证据段数` 或 `0`）从正文**删除该标记**，不产生引用；
   - 没有任何有效引用 → `.refused(.noValidCitations)`（固定文案注明「生成的内容没有可核对的来源，已丢弃」，不展示那段模型文本）；
   - 有有效引用 → 按正文**首次出现顺序**给有效编号重编为 `1..m`，同步改写正文里的 `[old]→[new]`；`citations` 按新编号 1..m 生成，`canvas / block / canvasTitle / blockTitle / snippet / source` **全部由 Swift 从证据的 `Citation` + `CanvasStore` + `Source` 取值**，模型给不出这些字段。
4. `conflicts`：只保留引用了正文里存在的有效编号且 `citations.count >= 2` 的条目；越界 / 单引用的丢弃；`summary` 里残留的 `[旧编号]` 同步重编。
5. 任何一步涉及 `CanvasStore` 的读取都在 `@MainActor` 上做；模型调用在后台。

**拒答五闸（按序，单测逐闸验）**

| 闸 | 条件 | 结果 | 是否调模型 |
|---|---|---|---|
| 1 | 问题空白 / 超 2000 字 | `RAGError.emptyQuestion`（UI 不发） | 否 |
| 2 | 允许范围为空（0 张可读画布）或 FTS 召回零命中 | `.refused(.noHits)` + 范围说明 + 可操作项（放宽到含归档 / 去掉标签 / 换问法） | **否** |
| 3 | 相关性筛选 `kept` 为空 | `.refused(.noRelevant)` | 仅裁判 1 次；**不调回答模型** |
| 4 | 回答模型返回 `insufficient` | `.refused(.insufficient)` | 裁判 1 次 + 回答 1–2 次 |
| 5 | 回答模型 `answered` 但零有效引用 | `.refused(.noValidCitations)` | 裁判 1 次 + 回答 1–2 次 |

- 模型调用失败（无 key / 网络 / 402 / 429 / 超时，裁判或回答任一）→ 抛 `RAGError`，UI 明说「模型调用失败」+ 可读原因 + 「重试」，**不**退化成搜索清单冒充回答、**不**绕过裁判直接答；范围说明保留。
- 拒答文案固定（写死常量，非模型生成）：
  - `noHits`：「在 <范围> 里没有找到和这个问题相关的内容。」副行给可操作项；
  - `noRelevant`：「库里找到了一些内容，但没有哪一段足以回答这个问题。」副行：「试试换个问法，或放宽读取范围」；
  - `insufficient`：「根据库里的内容，还不足以回答这个问题。」副行：「试试换个问法，或放宽读取范围」；
  - `noValidCitations`：「这次生成的内容没有可核对的来源，已丢弃。」副行同 insufficient。
- `nearby` 取法：`noHits` 无候选 → 空；`noRelevant` → 候选池按 bm25 / 原序前 3 条；`insufficient` → `kept` 前 3 条；`noValidCitations` → `kept` 前 3 条。全部标注「未生成回答」。

### 3.4 RAG 参数与设置页「库内问答」

**思路来源**：`autocoder-nano` 的 RAG 把 `duckdb_query_top_k`、`rag_doc_filter_relevance`、`full_text_ratio / segment_ratio`、`qa_model / recall_model / chunk_model` 等都做成 `AutoCoderArgs`；MangoY 同样把问答的主要旋钮收进设置页，**不写死在代码里**。

**配置与持久化**（Core `RAG/RAGConfig.swift`）：

```swift
public struct RAGConfig: Codable, Hashable, Sendable {
    // 模型（默认 flash + thinking 关）
    public var answerModel: String = DeepSeekClient.Model.flash.rawValue
    public var answerThinking: ThinkingLevel = .off
    public var gateModel: String = DeepSeekClient.Model.flash.rawValue

    // 检索（§3.1）
    public var recallLimit: Int = 24          // 8...50；判官单次最多看 24 条（超出按 bm25 截断送裁）
    public var perCanvasLimit: Int = 4        // 1...10
    public var semanticRecallEnabled: Bool = false   // 预留字段；原 P5.1c 已冻结，UI 不暴露、引擎不消费

    // 相关性筛选（§3.2）
    public var gateEnabled: Bool = true       // 关闭仅调试用：不调裁判，全候选进回答
    public var gateThreshold: Int = 6         // 0...10

    // 证据预算（§3.3）
    public var evidenceMaxSegments: Int = 12  // 1...24（且不超过 recallLimit）
    public var evidenceMaxChars: Int = 6000   // 1000...20000

    public static let `default` = RAGConfig()
    public func clamped() -> RAGConfig        // 越界夹回、未知模型名回 flash；load/save 都过一遍
}

public struct RAGConfigStore: Sendable {      // ~/.mangoy/rag/config.json，原子写
    public static let defaultURL: URL         // ~/.mangoy/rag/config.json
    public func load() -> RAGConfig           // 缺失/坏文件 → 默认值 + 一行日志，不崩
    public func save(_ config: RAGConfig) throws
}
```

- 配置存 `~/.mangoy/rag/config.json`（与 `service/config.json` 同风格；不进事件流、不进 SQLite）；坏文件回默认、越界值 `clamped()` 夹回、未知模型名回 flash。
- **快照语义**：每次提问 / 每次外部 `/v1/ask` 开始时取一份 `RAGConfig` 快照，修改设置只影响**下一次**请求；App 层 `RAGSettingsModel`（`@Published var config`）持有当前值，`didSet` 经 `RAGConfigStore` 写盘并发给 `RAGCoordinator` 与 `LocalService`。
- **作用范围**：同时作用于应用内「提问」与本地服务 `/v1/ask`；`/v1/search` 是纯检索清单，只受请求自带 `limit` 约束，不读这些参数。`ServiceConfig.readScope` 只管外部能读哪些画布，两者独立。

**设置页「库内问答」**（`SettingsCategory` 加 `.rag`，标题「库内问答」，图标 `text.magnifyingglass`，排在「模型」之后「数据」之前；`RAGSettingsPage.swift` 新文件、需登记 pbxproj；窗 800×400、`ScrollView` + 现有卡片度量）：

1. **模型**：`回答模型` Picker（DeepSeek V4.1 Flash / V4 Pro，默认 Flash）；`相关性筛选模型` Picker（默认 Flash）；`回答思考强度` Picker（关 / 低 / 高 / 最高，默认关）；说明「两者共用已配置的 DeepSeek 密钥；修改后下一次提问生效。」
2. **检索**：`召回候选数` Stepper 8–50（默认 24）；`单画布候选上限` Stepper 1–10（默认 4）；说明「纯关键词召回：问题词以 OR 组合后按 bm25 排序，范围随上方搜索面范围条」。不摆语义召回开关（P5.1c 已冻结）。
3. **证据**：`最多证据段数` Stepper 1–24（默认 12）；`证据总字数上限` Stepper 1000–20000、步进 500（默认 6000）；说明「按筛选分数从高到低装满为止，放不下的候选不进回答」。
4. **相关性筛选**：`启用相关性筛选` Toggle（默认开）；`相关性阈值` Stepper 0–10（默认 6；关闭筛选时禁用）；说明「分数 ≥ 阈值且被判相关的候选才进回答；调高更严、更易拒答；关闭后所有候选直接进回答（仅调试用）」；下方一行当前效果「候选池最多 24 段 → 筛选后最多 12 段 / 6000 字进回答」。
5. **底部**：「恢复默认设置」按钮（回 `RAGConfig.default` 并保存）；小字「配置只存在本机 `~/.mangoy/rag/config.json`，不改动画布事件流。」
- 数值输入的校验：失焦/回车时 `clamped()`，越界自动夹回并刷新显示（不给弹窗）；写盘失败在页内显示一行黄字，不丢内存值。
- 不做：RAG 参数的命令行/URL 覆盖（本地服务请求体只允许 `question`/`search` 自带字段，不能临时改阈值或模型——防止外部应用改变本机策略）。

### 3.5 应用内入口：搜索面的「搜索 | 提问」页签

- **不新增第四个一级面、不改三栏**：`SearchPane` 顶部搜索框上方加 segmented「搜索 | 提问」（`@Published var searchTab: SearchTab = .search`，不落盘；`⌘⇧F` 仍进搜索面并聚焦当前 tab 的输入框；切 tab **各自保留输入**，搜索结果不清）。
- **提问框**：`TextField(axis: .vertical)`（1–4 行自适应），占位「问这个库：例如“我写过哪些关于证据回链的原则？”」，`⌘↵` 提交（与 PRD 原型一致）、`Esc` 清空（空时退回画布面，与搜索面现有行为一致）；空白/纯空格禁用提交。
- **范围条**：与搜索面共用同一行（`含归档` 勾选 + 标签 chips），默认不含归档；提问进行中改范围 → 取消当前提问并回到 idle。
- **状态机**（`WorkspaceModel`）：

```swift
enum AskPhase: Equatable {
    case idle
    case retrieving                 // 「正在从 N 张画布里找相关段落…」（召回 + 相关性筛选）
    case answering                  // 「正在整理回答…」
    case done(RAGAnswer)
    case failed(String)             // 可读原因 + 重试
}
@Published var searchTab: SearchTab = .search
@Published var askQuestion = ""
@Published private(set) var askPhase: AskPhase = .idle
func submitAsk()                  // 取消上一次 Task、走 RAGCoordinator
func cancelAsk()
func resetAsk()
```

- **结果版式（`AskResultView.swift`，新文件，需登记 pbxproj）**：
  - 顶部一行小字范围：`在 全部 24 张非归档画布 中检索 · 索引更新于刚刚`（有标签筛选时显示 `标签：…`；固定追加 `· 按关键词检索`；`gateEnabled == false` 时追加 `· 相关性筛选已关闭`）。
  - `answered`：正文（`[n]` 用 `AttributedString` 上色、可点 → `model.jump(to: citation.block, on: citation.canvas)`）；有 `conflicts` 时在正文下加一段淡黄底卡片「来源之间有冲突，未合并」+ 各条引用角标可点；引用列表每条：`[n]` + 画布标题 + 块标题（或正文前 20 字）+ 片段（命中词高亮，复用搜索结果的高亮口径）；有 `source` 时第二行显示「来源：标题 · 域名/路径 · 采集日期」，仅 http(s) 且过 `UrlGuard` 时给「打开来源」按钮（`NSWorkspace.open`）。底部一行 `回答由 <模型显示名> 生成 · 仅依据库内 <m> 段内容 · 相关性筛选 <judged>→<kept> 段` + 「复制回答」（正文 + 引用清单纯文本进 `NSPasteboard`）。
  - `refused`：标题「没有足够依据」+ 固定文案 + 范围与可操作项；有 `nearby` 时显示「找到的相近内容（未生成回答）」最多 3 条（复用搜索结果行样式，可点跳回），并标黄字「以下为原文片段，未生成回答」。
  - `failed`：黄色提示条 + 原因 + 「重试」按钮；输入保留。
  - `retrieving / answering`：单行进度 + 「取消」；不做花哨动画。
  - `idle`（空态）：一行说明「提问会检索全部可读画布的块正文，回答只依据库里的内容，并标出每一条来源 · 回答不会写入画布」+ 一行小字「召回数、阈值、模型可在 设置 → 库内问答 调整」。

- **不落盘**：`RAGAnswer` 只在内存；切面 / 关窗即丢；不写 `events.jsonl`、不写 `agent-trace.jsonl`、不新建画布、不占每画布 Agent 会话的预算与轨迹。提问期间可切回画布（只读，不打断 Task）；若来源块已被删，点引用前先查 `store.block(id)`，已不存在则提示「来源块已不存在」，不跳错位置。
- **右栏**：提问在 `.search` 面，右栏按 P4 行为自动收起；不把问答塞进右栏 Agent 面板（右栏是"当前画布的一个持续 session"，混用会打破每画布会话模型）。

---

## 4. P5.2 · 本地能力开放（设置 → 开放服务）

**出口（P5.2 门禁）**：关闭时零监听；开启后 token 校验、只读默认、记录可查；端口占用与鉴权失败不破坏其他功能。

### 4.1 配置与持久化

```swift
public enum ServiceReadScope: Codable, Hashable, Sendable {
    case allActive              // 全部非归档画布（默认）
    case tags([TagID])          // 仅指定标签；空列表 = 什么都不允许
}

public struct ServiceConfig: Codable, Hashable, Sendable {
    public var port: UInt16 = 8787
    public var readScope: ServiceReadScope = .allActive
}
```

- `ServiceConfigStore`（Core）读写 `~/.mangoy/service/config.json`，原子写；文件坏/缺失 → 回默认值并记一行日志，不崩、不挡启动。
- **开关状态不持久化**：App 启动一律「已关闭」（D7 默认关）；每次开启生成新的一次性 token，仅存内存；退出 App 即失效。端口 / 允许读取持久化，下次开启沿用（§9 #8）。
- 端口校验 1024–65535；超范围拒绝保存并提示。
- 允许读取 → `AskScope`：`.allActive` → `AskScope(includeArchived: false, tags: nil)`；`.tags(ids)` → `AskScope(includeArchived: false, tags: Set(ids))`。`tags([])` 在 3.1 里是空集 → 范围为空 → 一律拒答，**不会**退化成"全部"。
- 配置里被删掉的 tag id：重命名/合并后 tag id 仍有效（P4 合并保 `to` 的 id）；真被删除的 id 在启动/打开设置时清理并提示「部分标签已不存在，请重新选择」，清理后若列表为空则开关禁用。

### 4.2 口令与监听

- **口令**：`SecRandomCopyBytes` 32 字节 → base64url（43 字符）。只存内存（`ServiceToken { value, issuedAt }`）；**不写** 文件 / `UserDefaults` / 日志 / 错误信息 / 画布 / 会话。比较用常量时间实现（先比长度再按位异或累加，不提前返回）。设置页默认遮蔽，点「显示」才明文，点「复制」进剪贴板；「重新生成」立即换新、旧口令失效（进行中的请求仍按旧口令收尾，之后 401）。
- **监听**：只 bind `127.0.0.1:<port>`，绝不 `0.0.0.0` / `::` / 局域网地址。实现分两层：
  - Core `Service/LocalService.swift`：**纯处理器** `handle(_ request: HTTPRequest) async -> HTTPResponse`（鉴权、路由、范围、错误、记录）——无 socket，可在 `swift test` 里直接测；
  - Core `Service/LoopbackServer.swift`（`import Network`，无 SwiftUI）：`NWListener` + `NWParameters.tcp`，`requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)`，只负责 accept / 读请求 / 限制大小与超时 / 写响应 / 回调错误；不承担业务。单测不启监听，真机用 `curl` 验。
  - App `LocalServiceController`（ObservableObject）：持 `NWListener` 生命周期、发布 `ServiceState { off, starting, running(port), failed(message) }`、生成 token、绑定 `ServiceConfig`、退出时停。
- **限制**：仅 `GET` / `POST`；请求体 ≤ 64 KB（超 → 413）；读头超时 5s、整体 30s；同一时刻只处理 1 个 `/v1/ask`（第二个并发 → 429 `busy`）；`/v1/search` 可并发。响应头固定 `Content-Type: application/json; charset=utf-8`、`Cache-Control: no-store`、`X-Content-Type-Options: nosniff`；不下发 CORS 头；不回显请求头。
- **端口被占用**（`EADDRINUSE`）：不启动、`state = .failed("端口 8787 已被占用，换一个端口再试")`、开关弹回关、设置卡片内红字提示并可改端口重试；其他功能不受影响（PRD 异常表）。
- 应用退出 / 进程被杀：监听随进程释放；无守护进程，App 没开就没有服务（说明写进设置页小字）。

### 4.3 HTTP 形状

**鉴权**：`/v1/health` **不需要**口令（2026-12-15 拍板，§9 #5），只返回版本与 capabilities；其余 `/v1/*` 都要 `Authorization: Bearer <token>`；缺/错 → `401 {"error":{"code":"unauthorized","message":"需要有效的访问口令"}}`，不返回任何库信息、不回显 token。错误统一形状 `{"error":{"code":"...","message":"<中文可读>"}}`。

| 端点 | 请求 | 响应 |
|---|---|---|
| `GET /v1/health` | —（无需 token） | `200 {"ok":true,"app":"mangoy","version":"<CFBundleShortVersionString>","capabilities":{"search":true,"ask":true}}` |
| `POST /v1/search` | `{"query":"证据回链","tag":"<tagId>"?,"limit":20}` | `200 {"hits":[{"canvas":{"id":"…","title":"…"},"block":{"id":"…","title":"…"},"snippet":"…","score":10}],"scope":{"canvasCount":24,"description":"全部非归档画布"}}` |
| `POST /v1/ask` | `{"question":"我写过哪些关于证据回链的原则？"}` | `200 {"verdict":"answered","answer":"… [1] …","citations":[{"index":1,"canvas":{"id":"…","title":"…"},"block":{"id":"…","title":"…"},"snippet":"…","source":{"title":"…","url":"…","capturedAt":"…"}?}],"conflicts":[],"gate":{"judged":24,"kept":5,"threshold":6},"scope":{…},"usage":{…},"model":"…"}`；拒答 → `200 {"verdict":"refused","reason":"no_hits|no_relevant|insufficient|no_valid_citations","answer":"<固定文案>","citations":[],"nearby":[…],"gate":{…}?,"scope":{…}}` |

- `/v1/search`：`query` 空/缺 → 400；`limit` 缺省 20、夹到 1–50；`tag` 只能在允许范围内**进一步收窄**——若配置是 `.tags([A])` 而请求 `tag: B` → 超范围 → 403 `scope_denied`；`tag` 为已删除标签 → 400 `unknown_tag`。归档画布永不返回。`score` 为对外可观测的 **1–10 正整数**：在本次命中集合内按 bm25 原始强度相对归一，最强的一条 10，其余按比例缩放并夹在 1–10（全等或无法比较时同分）；`hits` 按 `score` 不增排序，不暴露原始 bm25 小数。
- `/v1/ask`：`question` 空白/超 2000 字 → 400；无 `tag` 收窄参数、无阈值/模型覆盖参数（只按服务配置的范围 + `~/.mangoy/rag/config.json` 的 RAG 参数；要收窄用 `/v1/search` 或改设置）；模型故障（裁判或回答）→ 502 `model_failed`（带可读原因）；拒答是**正常 200 结果**，不是 HTTP 错误；范围为空 / 零命中 → 200 `refused/no_hits`；裁判全不通过 → 200 `refused/no_relevant`（`gate.kept == 0`）。
- 未知路径 → 404 `not_found`；方法不对 → 405 `method_not_allowed`（带 `Allow` 头）；非法 JSON → 400 `bad_json`；超大 body → 413 `payload_too_large`；并发 ask → 429 `busy`。

### 4.4 调用记录

- **放哪**：`~/.mangoy/service/calls.jsonl`（append-only 行式 JSONL；**不进**画布事件流、不参与 D1 重放、不是投影；先例同 `AgentTraceStore`）。`CallLogStore`（Core）`append(_:)` / `recent(limit:)` / `clear()`；读时坏行跳过并计数，不崩；文件超过 1 MB 时保留最近 500 条重写（§9 #7）。写入用串行队列 / actor，失败只记日志不打断响应。
- **形状**：

```swift
public struct ServiceCall: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case search, ask, health, other }
    public enum Outcome: String, Codable, Sendable { case ok, refused, denied, failed }

    public let id: UUID
    public let at: Date
    public let client: String      // X-MangoY-Client 优先 → User-Agent 首个 product token → "未知应用"；截 60 字
    public let kind: Kind
    public let query: String?      // search.query / ask.question 前 200 字；鉴权失败不解析 body → nil
    public let scope: String       // 「全部非归档画布」/「标签：知识管理、Agent」
    public let outcome: Outcome
    public let detail: String?     // 「12 条命中」「回答 · 3 条引用」「拒答 · 无依据」「401 口令无效」「502 模型失败」「403 超出允许范围」
    public let durationMS: Int
}
```

- **记录范围**：每个到达 `/v1/*` 的请求各一条——包括 401（`outcome: .denied`，`detail: "401 口令无效"`，`client` 按头尽力解析、**不解析 body、不记 query**）、403、400、404、413、429、502；`/v1/health` 也记（`kind: .health`，`detail: "OK"`）。
- **绝不记录**：token / `Authorization` 头 / 完整请求头 / `ChatReply.reasoning` / 证据全文 / 模型原文；`query` 只截前 200 字且来源是 body 或 URL 路径参数（canvasId），不含头部。
- **来源应用解析**：`client(from:)` 纯函数：`X-MangoY-Client`（非空，截 60）优先；否则 `User-Agent` 取首个 `product/version` 的 product（`curl/8.4.0` → `curl`、`python-requests/2.32.0` → `python-requests`）；否则「未知应用」。单测覆盖。
- **设置页「最近调用」**：最近 50 条倒序；行 = 相对时间（悬停显示绝对时间）+ 来源应用 + 类型徽标（搜索 / 提问 / 健康检查）+ 读取范围 + 结果徽标（成功 / 已拒答 / 拒绝 / 失败）+ 展开看查询摘要与耗时；顶部「清空记录」（二次确认）；空态「暂无」。列表只在设置页，不打断主工作台（PRD 原型：「最近调用 · 暂无」）。

### 4.5 设置页「开放服务」

- `SettingsCategory` 加 `.service`，标题「开放服务」，图标 `lock.shield`（或 `antenna.radiowaves.left.and.right`）；分类顺序固定为 `通用 / 模型 / 库内问答 / 数据 / 开放服务 / 关于`；设置窗 `frame(width: 800, height: 400)` 与左列宽度不变，页面内 `ScrollView` 装卡片，沿用 `settingsCard()` / `SettingsCardHeader` / `SettingsRow` 度量。
- 卡片顺序（自上而下）：
  1. **本地知识服务**：状态行 `已关闭 · 其他应用无法访问` / `运行中 · 监听 127.0.0.1:8787`（图标 + 颜色 + 文字三重表达，不只靠颜色）；说明「仅本机访问，不开放到局域网或公网。」；`Toggle 开启本地服务`；端口输入（1024–65535，运行中禁用）。
  2. **访问口令**（仅运行中显示）：遮蔽值 +「显示」/「复制」/「重新生成」；说明「每次开启都会生成一个新口令，关闭服务或退出应用后失效。不要把它写进画布、会话或发给别人。」
  3. **允许读取**：单选 `全部非归档画布` / `仅指定标签` + 标签 chips 多选（仅后者显示；至少选 1 个，否则开关禁用并说明「先选至少一个标签」）；文案「应用内搜索和提问读取同一套本地知识；这里只约束外部调用能读哪些画布。」
  4. **最近调用**：列表 + 清空；空态「暂无」；底部小字「调用记录只存在本机 `~/.mangoy/service/calls.jsonl`，不记录访问口令。」
- 不在主工具栏 / 模式切换上加开关入口；设置入口沿用现有 `⌘,` 与菜单项。

---

## 5. 数据流与线程

- **应用内提问**：`SearchPane`「提问」→ `WorkspaceModel.submitAsk()` → `RAGCoordinator`（App 层）：取 Keychain key + `RAGSettingsModel` 的 `RAGConfig` 快照 → Core `Retriever.retrieve(question:scope:config:)`（读投影 FTS，候选池）→ `RelevanceGate.judge(...)`（`gateEnabled` 时，一次 flash 批量判）→ `RAGAnswerEngine.answer(...)`（调 `TextCompleter`，证据来自 `kept`）→ 校验 / 重编号 / 拒答五闸 → 更新 `askPhase` → `AskResultView`；点引用 → `jump(to:on:)`（P4 既有，跳前查块仍在）。
- **外部调用**：`LoopbackServer` 收字节 → 组 `HTTPRequest` → `LocalService.handle` → 鉴权（常量时间比 token；`/v1/health` 免鉴权）→ 解析 / 校验 JSON → 取 `ServiceConfig.readScope` 得 `AskScope`（请求参数只能收窄）+ 当前 `RAGConfig` 快照 → `CanvasStore.search` / `RelevanceGate` / `RAGAnswerEngine` → 写 `CallLogStore` → `HTTPResponse` → 序列化写回。
- **配置流**：设置页「库内问答」改控件 → `RAGSettingsModel`（clamp）→ `RAGConfigStore.save`（`~/.mangoy/rag/config.json`，原子写）→ 下一次应用内提问 / `/v1/ask` 取新快照；进行中的请求不受影响。写盘失败保留内存值并在页面显示黄字。
- **线程纪律**：`CanvasStore`（含投影读）只在 `@MainActor` 上访问；`LocalService` 的异步 handler 用 `await MainActor.run { … }` 包住读写，模型调用（`ChatClient.complete`）与 socket I/O 不占主线程。写画布走既有 `apply` → `revision` 变化 → `WorkspaceModel.didChangeRevision()` 刷新画布库 / 搜索 / 图谱。
- **事件流零污染**：应用内问答、`/v1/search`、`/v1/ask` 都不追写任何 `events.jsonl`（P5.2 不开放外部写入，§9 #6）。
- **范围互不串**：应用内提问用搜索面自己的范围条（含归档 / 标签）；`ServiceConfig.readScope` 只约束外部调用，两者不互相读取。

---

## 6. 责任划分

| 层 | 变化 |
|---|---|
| Core `RAG/`（新） | `AskScope`、`RAGConfig` / `RAGConfigStore`（`~/.mangoy/rag/config.json`、`clamped()`）、`Retriever`（OR 召回 / 范围过滤 / `recallLimit` / `perCanvasLimit`）、`RelevanceGate`（批量裁判 / `gateThreshold` / `gateEnabled` / 解析校验与修复重试）、`RAGModels`（`Citation` / `CitationSource` / `RAGConflict` / `GateSummary` / `RAGVerdict` / `RefusalReason` / `RAGAnswer` / `RAGError` / `RAGPhase`）、`RAGPrompts`（回答 + 裁判两套）、`RAGAnswerEngine`（JSON 解析 / 修复重试 1 次 / 引用抽取与重编号 / 拒答五闸 / 冲突校验 / 证据预算 / `onPhase` 进度回调）、`TextCompleter`（`ChatClient` 适配）；`EmbeddingProvider` + `NLEmbeddingProvider` 随 P5.1c 冻结，不实现 |
| Core `Search/` | 召回扩展：`SearchTokenizer.orMatchExpression`、`SearchIndex.recall`、`Projection.ragRecallBlocks`；原 P5.1c 的 `block_vectors` / 混合召回已冻结，不实现 |
| Core `Service/`（新） | `ServiceConfig` / `ServiceConfigStore` / `ServiceReadScope`、`ServiceToken`（生成、常量时间比较）、`HTTPRequest` / `HTTPResponse` 最小结构、`LocalService`（路由 / 鉴权 / 范围 / 错误 / 记录）、`CallLogStore`、`ServiceCall`（含 `client(from:)`）、`LoopbackServer`（`Network.framework` 薄适配，无 SwiftUI；单测不启监听） |
| App `WorkspaceModel` | `searchTab`、`askQuestion`、`askPhase`、`submitAsk` / `cancelAsk` / `resetAsk`、`askScopeOptions`；引用跳转复用 `jump(to:on:)`（加"块已删"判断） |
| App `RAGCoordinator`（或 `AgentSession` 同层服务对象） | 组装 `CanvasStore` + Keychain key + `ChatClient` + `RAGConfig` 快照 + `RelevanceGate` + `RAGAnswerEngine`；无 key 报 `modelUnavailable`；取消传递到 `Task` |
| App `RAGSettingsModel`（新） | `@Published var config: RAGConfig`（启动从 `RAGConfigStore` 载入）；修改 → clamp → 保存并发布；`LocalService` 每次 `/v1/ask` 从这里取快照 |
| App `SearchPane` | 顶部「搜索 / 提问」segmented；搜索内容沿用；提问分支切到 `AskResultView`；范围条共用；`⌘↵` 提交 |
| App 新视图 | `AskResultView.swift`（回答 / 冲突 / 引用列表 / 拒答 / 相近内容 / 失败 / 进度 / 复制）、`RAGSettingsPage.swift`（四张卡片 + 恢复默认）、`ServiceSettingsPage.swift`（四张卡片 + 最近调用列表）；三文件需登记 `project.pbxproj` |
| App `LocalServiceController` | `NWListener` 生命周期、`ServiceState` 发布、token 生成与内存持有、端口占用 → 失败态、配置绑定、退出停止；App 启动只加载配置不自动开启 |
| App `SettingsView` | `SettingsCategory` 加 `.rag`（库内问答）与 `.service`（开放服务），顺序 `通用 / 模型 / 库内问答 / 数据 / 开放服务 / 关于`；其余分类不变 |
| 菜单 / 状态 | 不加主工具栏入口；`mangoyApp.swift` 退出时停服务；不做「服务运行中」菜单栏常驻图标（§9 可议） |

---

## 7. 验收清单

### 7.1 Core 单测（离线，`swift test`）

**检索与范围**

1. **召回**：3 张画布里各有一个相关块，问题词命中其中 2 块 → 都召回且按 bm25 排序；与问题无关的块不召回；零命中返回 `[]`（不兜底）；`recallLimit` 生效（设 8 时最多 8 条）。
2. **范围**：`AskScope.tags == nil` 含全部非归档；`tags = [t]` 只含带 t 的画布；`tags = []`（空集）零命中；`includeArchived` 默认 false、true 时含归档；`canvas` 限定单张；`intersect` 取交集（nil 与集合、两集合、includeArchived 逻辑与）。
3. **上限与预算**：`perCanvasLimit = 4` 时同画布命中 6 块 → 只取 4；全局候选 ≤ `recallLimit`（默认 24，上限 50 夹到判官单次 24）；证据拼装默认总字符 ≤ 6000、段数 ≤ 12（改配置后随配置变）；超长正文按 1200 字窗口截断且片段边界不切在半个句子里。
4. **切词**：与 P4 同口径（复用 `SearchTokenizer` 断言：中文 bigram、单字回退、中英混排、全半角/大小写归一）；查询用 OR 组合，不因一个词不中而丢整条召回。

**配置（`RAGConfig` / `RAGConfigStore`）**

5. **默认值与夹值**：`RAGConfig.default` 为 `recallLimit 24 / perCanvasLimit 4 / gateEnabled true / gateThreshold 6 / answerModel flash / answerThinking .off / gateModel flash / evidenceMaxSegments 12 / evidenceMaxChars 6000 / semanticRecallEnabled false`；`clamped()` 把 `recallLimit` 8–50、`perCanvasLimit` 1–10、`gateThreshold` 0–10、`evidenceMaxSegments` 1–24（且 ≤ `recallLimit`）、`evidenceMaxChars` 1000–20000 夹回；未知模型名回 flash。
6. **持久化**：`RAGConfigStore` 往返一致（新实例读回）；文件缺失 → 默认；损坏 JSON → 默认 + 不抛；`save` 后文件在 `~/.mangoy/rag/config.json`（临时路径测试）；写盘失败抛错不吞。
7. **生效点**：引擎/裁判读传入的 `RAGConfig` 快照——同一问题在 `gateThreshold 6` 下通过、改 9 后同判定被拒；`evidenceMaxSegments 2` 时证据只装 2 段；`gateEnabled = false` 时**不调裁判**、全候选进回答、`gate.judged == gate.kept`、`gate.threshold` 记账为配置值；回答模型/思考强度改 pro/high 后 `ChatClient.Options` 同步变。

**相关性筛选（裁判，假 completer）**

8. **通过条件与阈值**：候选 3 条，裁判回 `yes/8`、`yes/6`、`yes/5` → 保留前 2（6 过、5 不过）；`no/9` 不通过；`yes/10` 通过；`kept` 按分数降序、同分保持召回序。
9. **零通过即拒答、不调回答**：裁判全部 <6（或全部 `relevant=false`）→ `verdict == .refused`、`reason == .noRelevant`、`citations == []`、`nearby.count <= 3` 且来自候选池；假 completer 调用计数 **1**（只有裁判）；回答 prompt 未构造。
10. **判定解析健壮**：漏 id 的候选不通过；越界 id 忽略；重复 id 取第一条；`score` 非整数 / 越界按 0；`judgments` 为空数组 → 修复重试 1 次后仍无效 → `.badOutput`；非法 JSON → 同上；调用次数 ≤2。
11. **失败不绕过**：裁判 completer 抛 `DeepSeekError.network` / 402 / 429 → 抛 `.modelFailed`，不返回回答也不返回 refused。
12. **只留通过的进回答**：候选 A/B/C 仅 B 通过 → 回答 prompt 的证据只有 B、编号 `[1]`；假回答引用 `[1]` → `citations` 落 B 的真实块；假回答引用 `[2]`（越界）→ 剔除 → 零有效引用 → `.noValidCitations`。
13. **选项与摘要**：裁判 `Options{model: gateModel(默认 flash), thinking: .off, jsonObject: true, maxTokens: 800}`；送裁判候选 ≤24、每条正文截 360 字；`RAGAnswer.gate == GateSummary(judged: 3, kept: 2, threshold: 6)`；`usage == 裁判 usage + 回答 usage`。

**回答、引用、拒答（假 completer）**

14. **拒答不调模型**：零命中问题 → `verdict == .refused`、`reason == .noHits`、`citations == []`、`gate == nil`、假 completer 调用计数 **0**；范围为空（`tags == []`）同样不调模型。
15. **模型判定拒答**：假 completer（通过裁判后）回 `{"verdict":"insufficient","answer":"我觉得可能…"}` → `reason == .insufficient`、`answer` 为固定文案（**不含**模型自由文本）、`citations == []`、`nearby.count <= 3` 且取自 `kept`、能对回真实 `(canvas, block)`。
16. **引用重编号与落库**：假 completer 回 `answered` 正文引用 `[3]` 再 `[1]` → `citations` 为 2 条、`index` 1..2 按首次出现顺序，正文里 `[3]`→`[1]`、`[1]`→`[2]`；每条 `canvas / block` 与 `CanvasStore` 真实块一致，字段用 store 取值（不是模型写的）。
17. **越界与全无效引用**：正文含 `[9]`、`[0]` → 这些标记被删、不产生引用；只有越界引用 → `reason == .noValidCitations`、无模型原文、`citations == []`。
18. **冲突**：`conflicts` 含有效双引用 → 保留且编号同步重编；含越界编号 → 该条丢弃；只引一个编号 → 丢弃。
19. **异常输出**：回答非法 JSON → 恰好再调一次 completer（带错误摘录）；第二次仍坏 → 抛 `.badOutput`；缺字段 / verdict 未知 / `answer` 非字符串 → 同上；回答调用次数有上界（≤2）。
20. **模型失败**：回答 completer 抛 `DeepSeekError.network(...)` / 402 / 429 → 抛 `RAGError.modelFailed`，不返回 `refused` 冒充；无 key 组装 → `.modelUnavailable`。
21. **Prompt 与选项**：发给回答的 system 含「只依据证据」「每条结论带 [n]」「不足返回 insufficient」「不得写来源/网址」「冲突并列”；`Options.jsonObject == true`、`maxTokens == 1200`、`model/thinking` 取自配置（默认 flash/.off）；证据拼接含 `[1]…[n]` 编号且不超过预算。

**内置语义召回（原 P5.1c，2026-12-15 冻结，不验收）**

22. **【已冻结】** 不做 `EmbeddingProvider` / `NLEmbedding` 探测 / `block_vectors` / 混合召回；`semanticRecallEnabled` 仅作配置兼容字段（默认 false，UI 不出现、引擎不消费）。若将来重启，按 §11 的重启条件重新设计并验收。

**RAG 配置服务（纯处理器，不启监听）**

23. **鉴权**：无 `Authorization` / 非 `Bearer` / 错口令 / 旧口令（重新生成后）→ 401，响应体不含任何画布标题、块正文、答案文本；正确口令 → 200；token 不出现在响应任何字段。
24. **范围**：`readScope = .tags([A])`：`/v1/search`、`/v1/ask` 只回带 A 的画布；请求 `tag: B` → 403 `scope_denied`；`tag: <不存在的 id>` → 400 `unknown_tag`；`readScope = .tags([])` → `/v1/search` 空、`/v1/ask` 200 refused（`no_hits`）；归档画布永不出现。
25. **HTTP 形状**：`/v1/search` 缺 `query` / 空 `query` → 400；`limit` 0 / 999 → 夹到 1–50；`/v1/ask` 空白 / 超长 question → 400；请求带 `threshold`/`model` 等多余覆盖字段 → 忽略（不可覆盖本机设置）；`/v1/ask` 响应含 `gate`（answered）或 `refused` 带 `reason ∈ no_hits|no_relevant|insufficient|no_valid_citations`；未知路径 → 404；错方法（`GET /v1/ask`）→ 405 + `Allow`；坏 JSON → 400；body > 64 KB → 413；`/v1/health` 免 token 返回版本与 capabilities（`search` / `ask` 为 true，无 `write`）；响应头含 `Cache-Control: no-store`、无 CORS 头。
26. **调用记录**：成功 search / ask（answered / refused 各一）/ 401 / 403 / 400 / 404 各写一条，字段齐（`at` / `client` / `kind` / `query` / `scope` / `outcome` / `detail` / `durationMS`）；401 记录 `query == nil`、`kind` 按路由；`query` 截 200 字；`client(from:)` 三路（`X-MangoY-Client` 优先、`User-Agent: curl/8.4.0` → `curl`、空 → `未知应用`）；把 token 明文传进请求与配置后，**序列化整条记录并全文件搜索 token 字符串 = 0 命中**；坏行跳过；重启（新 `CallLogStore` 同路径）能读回；`clear()` 后为空。
27. **服务配置与端口**：`ServiceConfigStore` 往返一致；损坏 JSON → 默认值；端口 80 / 70000 被拒；`ServiceConfig` 写后新实例读回；服务开关无持久化字段（重启默认关由控制器单测/断言保证）。
28. **【不在 P5.2】** 写能力（2026-12-15 拍板不做，§9 #6）：不注册 `/v1/canvases/{id}/blocks`、`ServiceConfig` 无 `allowWrite`、`capabilities` 无 `write`；`/v1/canvases/...` → 404。未来若重启，走既有 `CanvasCommand` → `ChangeSet` 并重新列验收。
29. **纪律**：每条新断言先造一次红（改坏实现 → 确认红的恰好是它 → 还原）。

### 7.2 真机手测

| # | 操作 | 通过标准 |
|---|---|---|
| 1 | 提问一个跨 2–3 张画布的已有结论 | 出答案；句尾 `[n]` 与引用列表对应；点 `[2]` 切回对应画布、块被选中居中；「复制回答」进剪贴板；底部显示「相关性筛选 24→N 段」 |
| 2 | 问库里没有的 | 明说「没有足够依据」+ 范围 + 可操作项；有弱相关时只列「找到的相近内容（未生成回答）」；无编造数字/来源 |
| 3 | 问一个关键词沾边但主题无关的（命中词只是同名词） | 相关性筛选留 0 段：明说「库里找到了一些内容，但没有哪一段足以回答」；不出现生成回答；相近内容只列原样片段 |
| 4 | 问一个预设两画布说法相反的问题 | 并列两边各带引用 + 明示「来源之间有冲突，未合并」，不合成单一结论 |
| 5 | 断网或清空模型 key 再问 | 明说模型调用失败与原因（裁判或回答阶段都如此），不显示半截答案，不绕过筛选；输入保留可重试；画布 / 搜索照常 |
| 6 | 提问进行中点「取消」 | 立即回 idle，输入不丢；切回画布面不打断其他功能 |
| 7 | 设置 → 库内问答：看默认值与卡片；阈值 6→10 后再问同一问题；调召回数 / 证据段数；切回答模型；「恢复默认」；破坏 `~/.mangoy/rag/config.json` 后重启 | 默认值正确；调高阈值后更易拒答（`no_relevant`），调低/恢复后恢复；段数上限生效；模型变化在底部文案体现；坏文件启动回默认不崩；恢复默认回 §3.4 默认值 |
| 8 | 设置 → 开放服务 首次打开 | 默认「已关闭」；`lsof -iTCP:8787` 无输出；页面说明与默认值正确 |
| 9 | 开启服务，`curl http://127.0.0.1:8787/v1/health`（不带 token）；再带口令 `curl -H "Authorization: Bearer <token>" http://127.0.0.1:8787/v1/health` | 状态显示 `127.0.0.1:8787`；health 200（免 token，body 只有版本与 capabilities）；带 token 也 200；无 token 调 `/v1/search` / `/v1/ask` 或错 token → 401 且 body 无库内容；口令默认遮蔽，点「显示」才明文 |
| 10 | 带 `X-MangoY-Client: TestApp` 调 `/v1/search` 与 `/v1/ask`（含一个拒答问题） | JSON 形状与 §4.3 一致（含 `gate`）；ask 引用可核对；设置页「最近调用」出现三条记录，来源应用 TestApp，拒答那条标「已拒答」；改「库内问答」阈值后 `/v1/ask` 结果跟着变 |
| 11 | 允许读取改「仅指定标签：X」后再调 | 只返回带 X 的画布；问标签外内容 → 已拒答；请求 `tag: <其他标签>` → 403 |
| 12 | 用 `python3 -m http.server 8787` 占住端口后开服务 | 不启动、提示端口被占用、开关仍为关；改端口可开；画布 / 搜索 / 图谱正常 |
| 13 | 关掉开关 | `curl` 连接被拒；重新开启后是新口令，旧 token → 401；最近调用保留 |
| 14 | 重启 App | 服务默认关闭、不自动监听；端口 / 允许读取记住；库内问答参数记住；界面不显示旧口令 |
| 15 | （§9 #6 已拍板不做）写能力 | 不验收；`POST /v1/canvases/<id>/blocks` → 404，事件流不因外部调用增行 |
| 16 | 文件级检查：`grep` 当前口令字符串于 `~/.mangoy/**/events.jsonl`、`agent-trace.jsonl`、画布正文、`service/calls.jsonl`、窗口错误文案 | 零命中；重启后旧口令也不在磁盘上 |

---

## 8. 风险

| 风险 | 判断 | 处置 |
|---|---|---|
| 模型编造引用 / 结论 | 高 | 引用结构与跳转全由 Swift 从真实命中生成；模型只能给编号；越界编号剔除、零有效引用即拒答；prompt 硬规则 + 假模型单测覆盖异常输出 |
| 相关性裁判误杀（有用证据被打 <6 分） | 中 | 阈值默认 6 且设置页可调；prompt 写明「能提供直接依据即可」；拒答时仍列 `nearby` 原样片段并给可操作项；单测覆盖 5/6 边界；调低阈值即可放宽 |
| 参数被调坏（阈值 0 / 关筛选 / 召回 50 / 证据 2 万字）导致噪声或成本飙升 | 中 | `clamped()` 夹值、恢复默认按钮、关闭筛选时 UI 标黄字「相关性筛选已关闭（仅调试用）」；`evidenceMaxSegments ≤ recallLimit`；单测覆盖夹值与生效点 |
| 同义改写/近义词搜不到（纯关键词召回） | 低（原 P5.1c 已冻结） | 接受：OR 宽召回 + 相关性裁判先挡住噪声；真成痛点时优先用同一个 LLM 做查询扩词（零本地依赖）再评估，不重启向量索引 |
| 问句里的高频词召回一堆无关块 | 中 | OR + bm25 + 每画布上限 4 → **批量 LLM 相关性筛选（阈值 6）**挡掉；仍由回答/引用校验兜底；调高阈值可更严 |
| 提问延迟（裁判 + 回答两次调用，约 4–10s）与 UI 卡顿 | 中 | flash + thinking 关、候选 ≤ 24、每条截 360 字、单次批量裁判；进度分两段 + 可取消；`CanvasStore` 读写限主线程、模型与 socket 在后台 |
| 成本 / 上下文超长 | 低 | 单 ask 至多 1 次裁判 + 1 次回答 + 各自最多 1 次修复重试；证据 ≤ 6000 字；默认 flash；无工具循环；裁判成本约为回答零头 |
| 同机任意进程都能连 `127.0.0.1` | 中（D7 已认） | 默认关 + 一次性口令 + 只读（无写入口，§9 #6）+ 调用记录可见；文档与界面都不宣称"仅本机=安全" |
| 口令泄漏（日志 / 错误 / 画布 / 调用记录） | 高 | token 只存内存；记录、错误、响应均不含口令；单测 #26 全记录搜 token = 0 命中；手测 #16 文件级检查 |
| 服务线程与画布状态竞争 | 中 | `CanvasStore` 只在 `@MainActor` 访问；`LocalService` 异步 handler 用 `await MainActor.run`；`CallLogStore` 串行 actor；不开放外部写入 |
| 端口被占用 / 改端口犯错 | 低 | `EADDRINUSE` 明确失败态 + 可改端口重开 + 不影响其它功能；端口范围校验 |
| 写入能力放大破坏面 | 低（已砍掉） | 2026-12-15 拍板写能力不进 P5.2（§9 #6），对外只读；未来若重启写能力另开设计 |
| 两套范围被误解（以为改「允许读取」会影响应用内搜索/提问） | 低 | 卡片文案写明「只约束外部调用」；应用内提问只读搜索面自己的范围条；两者不共享状态；「库内问答」参数则是两处共用（卡片写明） |
| 应用内提问与右栏 Agent 会话混淆 | 低 | 入口只在搜索面「提问」页签；右栏保持每画布 session 语义；问答不写 trace / 不占预算 |

---

## 9. 待拍板（每条带我的建议）

1. **检索与筛选路线**：建议 **P5.1a = FTS5 OR 召回候选池 → LLM 相关性筛选（批量裁判，`yes/no + 0–10`，阈值 6，`relevant && score >= 阈值`）→ 回答 + 引用 / 拒答硬闸**；**不引外部 embedding、不引本地 Qwen**；原计划的内置 `NLEmbedding` 试用（P5.1c）已于 2026-12-15 冻结，纯 LLM 路线够用（§11）。阈值、召回数、证据预算、模型全部放 设置 → 库内问答（§3.4），默认 24 / 4 / 6 / 12 / 6000 / flash。理由：借鉴 `autocoder-nano` 的 `doc_filter` 已被验证的过滤思路；零外部依赖、零额外费用、零向量索引派生数据。细项保持常量：裁判单条截 360 字、超长块窗口 1200 字、`nearby` 最多 3 条、裁判 maxTokens 800、回答 maxTokens 1200（§9 #13）。
2. **本地小模型（Qwen）**：建议**本轮不引入**，继续 `DeepSeek flash` 默认（`pro` 可在设置页选），用 `TextCompleter` 留缝（`EmbeddingProvider` 随 P5.1c 冻结）；"本地 Qwen / 完全离线"另开评估（体积 / 内存 / 冷启动 / 离线承诺）。若必须完全离线，P5.1 就要改成「FTS + 抽取式回答（无生成）」，需单独立项。
3. **应用内提问入口**：建议**搜索面顶部「搜索 | 提问」页签 + `⌘↵` 提交**（与 PRD 原型一致，不新增一级面、不动三栏与右栏语义）。备选：右栏 Agent 面板加"问全库"模式——会打破"每画布一个 session"的模型，不建议。
4. **回答是否落盘 / 可否转画布**：建议**不落盘、不自动建画布 / 块 / 关联**，内存态 + 可复制，引用跳转走既有 `jump`。理由：回答不是画布状态、没有独立真相源；要留就手动复制到画布，等闭环跑顺再谈"答案变画布"。
5. **对外协议（2026-12-15 已拍板）**：**HTTP JSON + Bearer token，只 bind `127.0.0.1`，端点只有 `/v1/health`、`/v1/search`、`/v1/ask`**；**`/v1/health` 不要 token**（只返回版本与 capabilities，不含任何库内容；拍板优先于原建议的统一鉴权）。不做 MCP / SSE / 流式 / CORS；MCP 适配留到 P6 作薄适配层。
6. **写能力是否进 P5.2（2026-12-15 已拍板）**：**不进 P5.2**。只暴露只读搜索/提问接口（`/v1/health`、`/v1/search`、`/v1/ask`），不做 `/v1/canvases/{id}/blocks`、不设 `allowWrite`、`capabilities` 不含 `write`；写能力未来另议（届时走既有 `CanvasCommand` → `ChangeSet`，`Origin.agent(session:)`，并重新列验收）。
7. **调用记录存放与保留**：建议 `~/.mangoy/service/calls.jsonl`（不混画布事件流、不进 SQLite——它不是投影、不该被 D1 重放）；文件 > 1 MB 时保留最近 500 条重写；设置页展示最近 50；`clear` 清空；401 / 403 也记（不记 query）。
8. **重启行为**：建议**开关不持久化、重启必关**（D7 默认关），端口 / 允许读取持久化、下次开启沿用；每次开启生成新口令。备选：重启自动恢复上次开启状态——违背"默认关闭"字面，不建议。
9. **允许读取粒度**：建议**「全部非归档画布」/「仅指定标签（多选）」**两档，不做目录（产品里没有目录对象，P4 已明确）。标签被删/失效的 id 自动清理并提示重选；清理后为空则开关禁用（绝不退化成"全部"）。
10. **回答模型与思考档**：建议默认 **flash + thinking 关**（回答短、延迟敏感；稳定性靠 JSON + 引用校验 + 拒答闸），并在 设置 → 库内问答 开放：回答模型（flash / pro）、回答思考强度（关/低/高/最高）、相关性筛选模型（flash / pro，默认 flash 固定 thinking 关）；`Options.maxTokens` 回答 1200 / 裁判 800 保持常量。
11. **拒答时是否展示"相近内容"**：建议**最多 3 条原样命中列表**，区域标题写「找到的相近内容（未生成回答）」、可点跳回；不展示模型对这些片段的任何解释。完全空白不利用户改写问题，展示过多又会制造"像是有答案"的错觉。
12. **是否加菜单栏常驻状态**：建议**不做**（本轮无菜单栏图标；服务状态只在设置页可见，避免"后台一直在跑"的暗示）。需要时 P6 再看。
13. **RAG 参数开放范围**：建议 设置 → 库内问答 开放 §3.4 的 9 项（回答模型 / 思考强度 / 裁判模型 / 召回数 / 单画布上限 / 证据段数 / 证据字数 / 相关性筛选开关 / 阈值）＋恢复默认（`semanticRecallEnabled` 随 P5.1c 冻结，不进 UI）；裁判截断字数、块窗口、`nearby` 条数、`maxTokens` 等保持常量。理由：这些是影响"答得准不准、拒答多不多、花多少钱、等多久"的主旋钮；再细就变成调参面板，把界面复杂度留给少数高级用户。若要全开放，请指出还要哪几项。

---

## 10. 开工顺序（内部两个出口，每步门禁绿再下一步）

| 步 | 内容 | 出口 |
|---|---|---|
| **P5.1a** | Core `RAG/`：`AskScope`、`RAGConfig` / `RAGConfigStore`、`Retriever`（OR 召回 / 范围 / `recallLimit` / `perCanvasLimit`）、`RelevanceGate`（批量裁判 / 阈值 / 解析校验与修复重试 / `gateEnabled`）、`TextCompleter` 适配、`RAGAnswerEngine`（回答 prompt、证据预算、拒答五闸、引用抽取与重编号、冲突校验、修复重试）+ 假 completer 单测 | §7.1 #1–#21 绿 |
| **P5.1b** | App：`RAGCoordinator` + `RAGSettingsModel` + `WorkspaceModel.ask*` + `SearchPane`「搜索 / 提问」页签 + `AskResultView`（answered / 冲突 / 引用跳转 / 拒答 / 相近内容 / 失败 / 进行中 / 取消 / 复制）+ `RAGSettingsPage`（设置 → 库内问答）+ 范围条共用 + pbxproj 登记 | 手测 #1–#7 过；提问前后 `events.jsonl` 不增行 |
| **P5.1c** | ~~内置 `NLEmbedding` 试用 + 向量表 + 混合召回 + 开关与降级~~ | **已冻结（2026-12-15）**：不做，不作为出口；纯 FTS + LLM 路线交付（见 §11） |
| **P5.2a** | Core `Service/`：`ServiceConfig(Store)`（无 `allowWrite`）、`ServiceToken`、`HTTPRequest` / `HTTPResponse`、`LocalService`（路由 / 鉴权（health 免 token）/ 范围 / 错误 / 记录；接 `RAGConfig` 快照 + `RelevanceGate` + `RAGAnswerEngine`）、`CallLogStore`、`ServiceCall` + 纯 handler 单测 | §7.1 #23–#27 绿（#28 不在 P5.2） |
| **P5.2b** | App：`LoopbackServer` 接入 + `LocalServiceController`（开关 / 端口占用 / 状态 / 口令生命周期）+ 设置「开放服务」页（四张卡片） + 最近调用面板 + pbxproj 登记 | 手测 #8–#14、#16 过（含 `curl` 与 `lsof`）；#15 不验收 |
| **P5.2c** | 收尾：`docs/P5-functional-design.md` 状态行与落地记录、`CHANGELOG` / `README`、门禁全绿、走查 | §7.2 全表过；门禁绿后停下等拍板 commit |

---

## 11. 落地记录

### P5.1a（Core `RAG/`，已完成，门禁 338 cases 绿）

- 新增 `MangoYCore/Sources/MangoYCore/RAG/`：`RAGModels.swift`（`AskScope` / `CitationSource` / `Citation` / `Passage` / `RAGConflict` / `GateSummary` / `RAGVerdict` / `RefusalReason` / `RAGAnswer` / `RAGError` / `RAGCopy`）、`RAGConfig.swift`（`RAGConfig` + `RAGConfigStore`）、`RAGPrompts.swift`、`TextCompleter.swift`（`ChatClient` 适配）、`RAGJSON.swift`（严格 JSON 值 + 解析错误 + `RAGError.map`）、`RelevanceGate.swift`、`Retriever.swift`、`RAGAnswerEngine.swift`。
- 改动既有文件：`SearchTokenizer.swift` 加 `orMatchExpression(for:)`；`SearchIndex.swift` 加 `SearchIndex.recall` / `SearchRows.recall` / `CanvasStore.recallSearch`；`CanvasStore.swift` 的 `projection` 由 `private` 改为 `private(set)`（供搜索/召回扩展只读）。
- 新增 `MangoYCore/Tests/MangoYCoreTests/RAGTests.swift`：21 个用例覆盖 §7.1 #1–#21，全部用脚本化 `FakeCompleter` 断言调用次数 / prompt / Options；每条均按 D8 先造红再还原（21/21 RED-OK）。
- 与正文的落地口径差异：`GateResult.kept` 实际类型是 `Passage`（带完整正文 + 片段，引用落成 `Citation` 时再取字段），不是直接复用 `Citation`；`scopeSummary` 文案为「全部 N 张非归档画布」「标签筛选（N 张画布）」「所选标签（0 张画布）」「全部 N 张画布（含归档）」；`RAGError.modelUnavailable` 由 P5.1b 组装层抛出，Core 只做透传与映射。
- 未做（留给后续步）：`RAGCoordinator` / `RAGSettingsModel` / 设置页 / 搜索面提问页签（P5.1b 已完成，见下）；`EmbeddingProvider` + `NLEmbeddingProvider` 随 P5.1c 冻结（不再实现）；`Service/` 全部（P5.2）。
- 门禁：`./scripts/gate.sh` → step1 PASS 338 cases、step2 PASS warnings=0。

### P5.1b（App 组装 + 提问页签 + 设置页，已完成，门禁 339 cases 绿）

- Core 小增量：`RAGModels.swift` 加 `RAGPhase { retrieving, answering }`；`RAGAnswerEngine.answer` 加默认参数 `onPhase`（召回开始调 `.retrieving`、进回答前调 `.answering`）；`RAGConfigStore.defaultURL` 改为计算属性并支持 `MANGOY_HOME`（与事件流/投影同一根目录，验证与多套数据不碰真实 `~/.mangoy`）。
- 新增 App 文件（已登记 `project.pbxproj`）：
  - `mangoy/RAGCoordinator.swift`：Keychain key（复用 `AgentSession.secretsForLaunch()`，支持 DEBUG `MANGOY_FAKE_KEY`）→ `ChatClient` → `RAGAnswerEngine`；无 key 抛 `RAGError.modelUnavailable`。
  - `mangoy/RAGSettingsPage.swift`：`RAGSettingsModel`（启动 `RAGConfigStore.load()`；`update` 先 clamp 再发布并原子写盘，写失败只在页面显示黄字不丢内存值；`resetToDefaults`）+ 设置页「库内问答」四张卡片（模型 / 检索 / 证据 / 相关性筛选）+ 恢复默认 + 脚注；检索卡只留召回数与单画布上限，不摆语义召回开关（P5.1c 已冻结）。
  - `mangoy/AskResultView.swift`：空态 / 两段进度 + 取消 / 失败黄条 + 重试 / answered（`[n]` 上色可点跳转、冲突淡黄卡、引用列表 + 来源行 + 打开来源、底部模型与筛选摘要、复制回答）/ refused（固定文案 + 可操作项 + 相近内容 + 阈值摘要）；点引用前查 `store.block`，已删则提示「来源块已不存在」。
- 改动 App 文件：`WorkspaceModel` 加 `ragSettings` / `ragCoordinator` / `searchTab` / `askQuestion` / `askPhase` / `askConfig` 快照 / `askTagName` / `askCanvasCount` / `askScopeOptions()` / `askAllowedCanvasCount(for:)` / `submitAsk()` / `cancelAsk()` / `resetAsk()`；范围变化（含归档 / 标签 / 标签合并）进行中取消回 idle；`SearchPane` 顶部「搜索 | 提问」segmented、提问多行输入（`⌘↵` 提交 / `Esc` 清空 / 空时退画布）、与搜索共用范围条；`SettingsView` 加 `.rag` 分类（通用 / 模型 / 库内问答 / 数据 / 关于）；`RootView` 加 DEBUG 走查口子 `MANGOY_ASK` / `MANGOY_SETTINGS_CATEGORY`。
- 验证：`./scripts/gate.sh` → step1 PASS 339 cases（新增 `testPhaseCallbackReportsRetrievingThenAnswering` 并造红确认）、step2 PASS warnings=0。用本地假 DeepSeek 服务 + `MANGOY_FAKE_KEY` + `MANGOY_ASK` 实跑 App：answered（答案 `[1]` 可点、引用列表与底部「相关性筛选 1→1 段」正常）、零命中拒答（「没有足够依据」+ 固定文案 + 可操作项、fake 服务 0 次调用）、设置 → 库内问答页面渲染正常；提问 / 拒答前后画布 `events.jsonl` 行数不变（14 行）。
- 未做（留给后续步）：开放服务（P5.2）；`EmbeddingProvider` + `NLEmbeddingProvider` 随 P5.1c 冻结；手测 #4/#5/#6（冲突渲染、断网/无 key 失败条、取消与引用跳转的点击交互）留给真机点验。

### P5.1c 冻结记录（2026-12-15）

- **决定**：P5.1c（内置 `NLEmbedding` 语义召回 + `block_vectors` + RRF 混合召回 + 设置页开关）**冻结为 backlog，不在 P5 交付**。
- **理由**：① 纯 FTS OR 宽召回 + 二次 LLM 相关性筛选已是完整链路，裁判只需一次 flash 调用；② 向量召回主要补"同义改写/近义词"，目前不是主要瓶颈，却要维护向量表同步、模型/维度版本、重建、探测降级与 RRF 合并一整条派生数据链；③ 不引外部 embedding、不引本地小模型的前提下，语义收益/成本比不划算。
- **落地清理（随 P5.1b 一起）**：设置页删掉禁用态「启用内置语义召回」开关与不可用状态行；`AskResultView` 范围行固定显示「· 按关键词检索」；`RAGConfig.semanticRecallEnabled` 保留作配置兼容（默认 false、UI 不暴露、引擎不消费）；文档 §3.1 / §3.4 / §7.1 #22 / §8 / §10 同步标记冻结。
- **重启条件**：真实使用中反复出现"明显知道库里有，但换了个说法就零命中/拒答"；届时先评估**LLM 查询扩词**（零本地依赖、可单测）是否能解决，再考虑是否重启向量召回。

### P5.2a（Core `Service/`，已完成，门禁 347 cases 绿）

- 新增 `MangoYCore/Sources/MangoYCore/Service/`：
  - `ServiceConfig.swift`：`ServiceReadScope { allActive, tags }`、`ServiceConfig { port, readScope }`（**无 `allowWrite`、无开关字段**）、`ServiceConfigStore`（`~/.mangoy/service/config.json`，支持 `MANGOY_HOME`；原子写；坏文件/缺字段/越界端口回默认；`1024...65535` 校验抛 `ServiceConfigError.invalidPort`；`pruned(validTagIDs:)` 清已删标签，`tags([])` 保留为空集）。
  - `ServiceModels.swift`：`ServiceToken`（`SecRandomCopyBytes` 32 字节 → 43 字 base64url；常量时间比较）、`HTTPRequest` / `HTTPResponse`（JSON 固定 `Content-Type` / `Cache-Control: no-store` / `X-Content-Type-Options: nosniff`，不设 CORS）、`ServiceCall`（`Kind { search, ask, health, other }`、`Outcome { ok, refused, denied, failed }`、`client(from:)` 三路、`truncatedQuery` 200 字）。
  - `CallLogStore.swift`：actor，`~/.mangoy/service/calls.jsonl` append-only；`append` / `recent(limit:)` 倒序 / `all` / `clear`；坏行跳过并计数；> 1 MB 保留最近 500 条重写；写失败只打日志。
  - `LocalService.swift`：纯处理器 `handle(_:) async -> HTTPResponse`。`GET /v1/health` **免 token**（`capabilities` 只有 `search` / `ask`）；其余 `/v1/*` Bearer 常量时间校验 → 401；body > 64 KB → 413；`POST /v1/search`（`query` 必填、`limit` 夹 1–50、`tag` 只能收窄：越范围 403 `scope_denied`、不存在 400 `unknown_tag`；返回 `hits` 带 `score` + `scope`）；`POST /v1/ask`（`question` 空白/超 2000 字 → 400；多余覆盖字段忽略；按 `ServiceConfig.readScope` + 当前 `RAGConfig` 快照走 `RAGAnswerEngine`；answered 含 `gate` / `citations` / `conflicts` / `usage` / `model`，refused 为 200 + `reason ∈ no_hits|no_relevant|insufficient|no_valid_citations`；模型问题 → 502 `model_failed`；并发 ask → 429 `busy`）；未知路径 404、错方法 405 + `Allow`、坏 JSON 400；每个到达 `/v1/*` 的请求（含 health / 401）各写一条调用记录，401 `query == nil`，记录绝不含 token；`LazyCompleter` 保证零命中/空范围不碰模型（无 key 不误报 502）。`ServiceSearch` 走投影 FTS（AND 语义 + score）并用允许画布集合收窄；归档画布永不出现在结果里。
- 新增 `MangoYCore/Tests/MangoYCoreTests/ServiceTests.swift`：8 个用例覆盖 §7.1 #23–#27（鉴权与 health 免 token / 范围与 403·400·空标签集 / HTTP 形状与 limit 夹值·404·405·413·坏 JSON / ask 各拒答与忽略覆盖字段·502 / 调用记录字段·截断·token 不落盘 / CallLogStore 坏行·重启·清空 / 配置往返·损坏·端口校验·清理标签 / `client(from:)` 与 token 生成），19 条变异造红全部 RED-OK。
- 与正文的口径差异：`/v1/search` 用 `SearchIndex` 的 AND 语义（与 App 内搜索一致），P5.2a 时 `score = -bm25`（短查询 LIKE 记 1），P5.2b 起对外归一为 1–10 正整数（见 P5.2b 记录）；`/v1/ask` 的 `question` 上限 2000 与 P5.1 一致；`/v1/ask` 的 `gate` 在 refused 时若走过裁判仍返回。文档同步：§4 删写能力（无 `allowWrite` / 写入路由 / 写入卡片）、`/v1/health` 改为免 token、§7.1 #28 改为「不在 P5.2」、§7.2 #9/#15 更新、§9 #5/#6 标已拍板、§10 出口改 #23–#27。
- 门禁：`./scripts/gate.sh` → step1 PASS 347 cases、step2 PASS warnings=0。
- 未做（留给后续步）：App 侧 `LoopbackServer`（`NWListener`）/ `LocalServiceController` / 设置「开放服务」页 + 最近调用面板 + pbxproj 登记（P5.2b）；文档收尾 / CHANGELOG / README / 走查（P5.2c）。

### P5.2b（Core `LoopbackServer` + App 控制器与设置「开放服务」页，已完成，门禁 348 cases 绿）

- 新增 Core `MangoYCore/Sources/MangoYCore/Service/LoopbackServer.swift`：`NWListener` / `NWConnection` 仅绑 `127.0.0.1:<port>`；`State { starting, listening(port), failed(message), stopped }`、`StartError { portInUse, badPort }`；`.waiting(.posix(.EADDRINUSE))` 立即报端口占用并停；读头 5 s / 整体 30 s 超时；`Content-Length > 64 KB` 不读完、直接交占位请求给 handler 回 413；响应按 `Content-Length` + `Connection: close` 写回、头按 key 排序；同名头保留第一个。放在 Core（不含 SwiftUI），App 只做控制器与界面。
- 新增 App 文件（已登记 `project.pbxproj` 四处）：
  - `mangoy/LocalServiceController.swift`：`@MainActor ObservableObject`；`ServiceState { off, starting, running(port), failed(message) }`（含 `isOn` / `isRunning`）；发布 `state/config/token/calls/configError/tagCleanupNotice`；默认用 `ServiceConfigStore()` / `CallLogStore()`，密钥复用 `AgentSession.secretsForLaunch()`；`RAGSettingsModel.$config` → 锁保护快照供后台 handler 读；`turnOn()` 生成一次性口令 → 组装 `LocalService` + `LoopbackServer`（失败清口令、回 `.failed`）/ `turnOff()` / `regenerateToken()`；`setPort` 校验并持久化、`setReadScope`、`persist` 同步 `service.update(config:)`；`pruneMissingTags()` 清已删标签并提示（清空则禁用开启，绝不退化成「全部」）；监听 `NSApplication.willTerminateNotification` 停止服务；DEBUG 走查口子 `MANGOY_SERVICE_TOKEN`。
  - `mangoy/ServiceSettingsPage.swift`：四张卡片——①本地知识服务（状态图标/文字、开关、端口 1024–65535 + 保存、配置错误/标签清理提示/空范围禁用提示、失败文案）；②访问口令（仅运行中显示：遮蔽、显示/隐藏、复制「已复制」1.5 s、重新生成）；③允许读取（全部非归档画布 / 仅指定标签多选 chips、空选橙字）；④最近调用（最近 50 条倒序；行 = 相对时间（悬停绝对时间）+ 来源应用 + 类型徽标 + 范围 + 结果徽标，展开看 query / detail / 耗时；「清空记录」二次确认；空态「暂无」；脚注说明不记录口令；每 1.5 s 刷新）。DEBUG `MANGOY_SERVICE_SHOW_TOKEN=1` 直接明文。
- 改动 App 文件：`WorkspaceModel` 加 `serviceController`（与 `ragSettings` 共用同一 `RAGSettingsModel` 实例）；`SettingsView` 加 `.service` 分类（顺序 通用 / 模型 / 库内问答 / 数据 / 开放服务 / 关于，图标 `lock.shield`）；`RootView` 加 DEBUG 走查口子 `MANGOY_SERVICE_AUTO_ON=1`（900 ms 后开启）与 `MANGOY_SERVICE_AUTO_OFF_MS=<ms>`（到点关闭）。
- 走查结果（真机 App + 假 DeepSeek + `curl` + `lsof`，`MANGOY_HOME` 隔离到 `/tmp/mangoy-p52*`）：
  - 默认关闭：启动后无监听；设置 → 开放服务显示「已关闭 · 其他应用无法访问」、开关关、端口 8787。
  - 开启与接口：`lsof` 显示 `TCP 127.0.0.1:8787 (LISTEN)`；`GET /v1/health` 免 token 200（只含 `app/ok/version/capabilities{search,ask}`）；无 token / 错 token `POST /v1/search`、`/v1/ask` → 401 且无库内容；正确口令 + `X-MangoY-Client: TestApp` 时 `/v1/search` 200 命中、`/v1/ask` answered（含 `gate/model/citations/usage/scope/verdict`）与 `no_hits` 拒答；错方法 405 + `Allow: POST`、未知路径 404；响应头含 `Content-Type: application/json; charset=utf-8`、`Cache-Control: no-store`、`X-Content-Type-Options: nosniff`，无 CORS。
  - 配置生效：`rag/config.json` 阈值改 10 后 `/v1/ask` 返回 `refused/no_relevant`（`gate.judged 1, kept 0, threshold 10`）；`service/config.json` 端口改 8788、范围改「仅指定标签：知识管理」后重启：默认仍关闭、端口显示 8788、配置保留；开启后只监听 8788，搜索只命中该标签画布，范围外 `tag` → 403 `scope_denied`、不存在 `tag` → 400 `unknown_tag`。
  - 端口占用：`python3 -m http.server 8787` 占位后开启 → 状态「未运行 · 启动失败」+「端口 8787 已被占用，换一个端口再试」，开关回关、不写调用记录；改成 8788 可正常开启。
  - 关闭与记录：到点关闭后 `curl` 连接被拒、端口释放、最近调用保留；调用记录逐条写入 `calls.jsonl`（health / search / ask answered / refused / 401 / 403 / 400 / 405 / 404 各字段齐全，401 无 query）；对两个走查目录 `grep -r` 当前与旧口令（`test-token-12345` / `thr-token-001`）均 0 命中；画布 `events.jsonl` 始终 14 行不增。
  - #14 / #16：重启后默认关闭、不监听、端口与允许读取记住、界面不显示旧口令卡；旧口令不在磁盘；#15 不验收（写能力不在 P5.2）。
- 口径差异 / 待议：`LoopbackServer` 落在 Core `Service/`（未加 Core 单测，网络层由手测 #8–#14 覆盖，门禁仍 347 cases 绿）；`/v1/search` 的 `score` 实测原始 `round(max(0, -bm25) × 100)` 在短查询下多为 0，已按 2026-12-15 拍板改为**可观测的 1–10 正整数**（本次命中内相对归一：最强 10、其余按比例缩放并夹在 1–10，`hits` 按 score 不增排序；新增 `ServiceTests.testSearchScoreIsObservablePositiveInteger` 断言整数值 / 范围 / 排序 / 强命中 10 与弱命中 <10，先造红后转绿）；真机点击交互（显示/隐藏、复制、重新生成、清空确认、展开调用行）未逐项点，由走查口子 + P5.2a 单测间接覆盖，建议真机点验。
- 门禁：`./scripts/gate.sh` → step1 PASS 348 cases、step2 PASS warnings=0。
- 未做（留给 P5.2c）：设计文档状态行收尾、`CHANGELOG` / `README`（仓库目前无 `CHANGELOG`、`README.md` 为空，是否新建/补写待拍板）、§7.2 全表过与走查；commit 待拍板。

### P5.2c（收尾：CHANGELOG / README / 文档状态 / 走查归档，已完成，门禁 348 cases 绿）

- 新增 `CHANGELOG.md`：按版本/阶段（0.0.0 → 0.1.0）记录 Added / Changed / 冻结 / 验证；0.1.0 覆盖 P5.1a/b + P5.2a/b，注明 `/v1/search` `score` 归一 1–10、P5.1c 冻结、写能力不含。
- 补写 `README.md`（原文件仅 `# mangoy`）：定位、功能概览、环境与构建命令（`./scripts/gate.sh` / `swift test --package-path MangoYCore`）、目录结构、`~/.mangoy/` 数据与隐私口径、文档索引与许可。
- 文档状态行：P5 设计稿顶部由「草案 v1」改为「已交付 · 2026-12-15（P5.1a/b、P5.2a/b 完成；P5.1c 冻结；P5.2 不含外部写入）」；§11 标题去掉「待实现后补」。
- §7.2 验收覆盖情况（如实）：
  - 已走查：P5.2 #8–#14、#16（真机 App + 假 DeepSeek + `curl` + `lsof`，详见 P5.2b 记录；含默认关、端口占用、改端口/标签范围重启记住、关闭后拒绝、口令零落盘）；P5.1 #1/#2/#3/#7 主体（P5.1b 假模型走查 + 本轮阈值 10 → `refused/no_relevant` 复核）。
  - 未做真机点击：本机未授权辅助功能（System Events / 鼠标键盘无法脚本驱动），P5.1 #4（冲突渲染）、#5（断网/无 key 失败条）、#6（提问中取消）与设置页按钮点击（显示/隐藏、复制、重新生成、清空确认、展开调用行）留待人工点验；对应 Core 行为已有单测/走查口子覆盖。#15 不验收（写能力不在 P5.2）。
- 门禁：`./scripts/gate.sh` → step1 PASS 348 cases、step2 PASS warnings=0。
- 提交：P5.2b 已提交 `af755fd`（含 `/v1/search` `score` 1–10 正整数与新增 `testSearchScoreIsObservablePositiveInteger`，先造红后转绿）；P5.2c 收尾单独提交。
