# MangoY 功能设计文档 · P5（库内问答与能力开放）

> 状态：已交付（2026-12-15；P5.1a/b 库内问答、P5.2a/b 本地只读服务完成；P5.1c 语义召回冻结；P5.2 不含外部写入）。前置：P4（`0.0.4`，317 绿）。
> 依据 D5（FTS5 + micro rag agent，不引外部 embedding、不引本地 Qwen）、D7（默认关、只听 `127.0.0.1`、每次开启一次性口令、默认只读、调用记录）。
> 主路：**FTS5 OR 召回候选 → LLM 相关性筛选（批量裁判 `yes/no + 0–10`，阈值 6）→ 带引用的回答 / 拒答**。问答不写事件流、不写 `agent-trace.jsonl`；外部只读。

## 1. 目标与验收

1. 搜索面「提问」：跨画布问题 → 结论句尾 `[1][2]`；引用列表 = 画布名 + 块标题 + 片段；点击 → 跳回画布并选中块居中。
2. 库里没有或只关键词沾边 → 明说「没有足够依据」，不生成结论；弱相关只原样列「找到的相近内容（未生成回答）」。
3. 两画布说法冲突 → 并列各带引用并标「来源之间有冲突，未合并」。
4. 设置「开放服务」默认关闭，`lsof -iTCP:8787` 无监听；开启后显示本次一次性口令（仅内存），`curl` 带口令调 `/v1/search`、`/v1/ask` 得带引用结果；无/错口令 401 且无库内容；「最近调用」有记录。
5. 允许读取改「仅指定标签」→ 范围外拒答/空；关开关立即停监听；端口被占 → 不启动并提示，其他功能正常。

**不做**：多轮追问/对话记忆（RAG 单轮）；回答自动写成画布/块/关联；外部 embedding API、本地小模型、内置语义召回（P5.1c 冻结）；局域网/HTTPS/mDNS；MCP/SSE/流式/CORS；外部写入（§9 #6）；检索 `agent-trace.jsonl`；应用内提问历史。

**冻结 P5.1c**（2026-12-15）：不做 `EmbeddingProvider`/`NLEmbedding`/`block_vectors`/RRF。`RAGConfig.semanticRecallEnabled` 仅作配置兼容（默认 false，UI 不暴露、引擎不消费）。重启条件：真实使用中反复「明显库里有但换说法搜不到」；届时优先 LLM 查询扩词，再评估向量召回。

## 2. P5.1 · micro rag agent

**出口**：拒答用例必拒；每条结论可点回真实块；问答不写事件流。Core 新增 `RAG/`，检索读投影。

### 2.1 召回（FTS OR）

```swift
struct AskScope { includeArchived = false; tags: Set<TagID>? = nil /* nil=不限，空集=什么都不允许 */; canvas: CanvasID? = nil
                  static func intersect(_:_:) -> AskScope }
```
- 与 P4 同切词、**OR** 组合 `MATCH`，`bm25` 排序；候选池 `recallLimit`（默认 24，8–50）、每画布最多 `perCanvasLimit`（默认 4，1–10）；默认排除归档；不足两字走 LIKE 回退；范围先算允许画布集合并过滤再截断，空集合直接短路拒答。
- 块即检索单元；进 prompt 超长正文按 ~1200 字窗口截断（对齐句号/换行）。候选池不直接进回答 prompt。

### 2.2 相关性筛选 RelevanceGate

```swift
enum RelevanceGate { static let defaultThreshold = 6; static let maxCandidates = 24
  static func judge(question:candidates:threshold:completer:) async throws -> GateResult } // kept:[Passage], rejectedCount, judgments, usage
```
- 由 `RAGConfig.gateEnabled`（默认开）控制；关闭时不调裁判、全候选进回答（仅调试，UI 标「相关性筛选已关闭」）。
- 一次批量调用（非 N 次）：`gateModel` 默认 flash、`thinking .off`、`jsonObject`、`maxTokens 800`；每条 `[id] 画布标题 · 块标题\n正文前 360 字`，全量 ≤ ~10k 字符。
- Prompt 硬规则：只判能否提供**直接依据**（同主题/词面重合不算）；`yes` 对应 6–10、`no` 对应 0–5；不回答问题；只输出 `{"judgments":[{"id":1,"relevant":true,"score":8}]}`。
- 通过 = `relevant && score >= gateThreshold`（默认 6，0–10；`no/9` 不通过）。
- 校验：越界/重复 id 处理、非整数/越界 score 按 0、缺判定按不通过；空数组/坏 JSON → 修复重试 1 次，仍失败 `RAGError.badOutput`；裁判调用失败 → `modelFailed`，**不绕过筛选**。
- `kept` 为空 → `.refused(.noRelevant)` 不调回答模型；非空按证据预算装 prompt 并重编号 1..m；`RAGAnswer.gate = GateSummary(judged, kept, threshold)`；`usage` = 裁判 + 回答之和。

### 2.3 回答与引用（模型只选编号，引用由 Swift 落块）

```swift
struct Citation { index; canvas; canvasTitle; block; blockTitle; snippet; source: CitationSource? }
struct CitationSource { title; url?; capturedAt }
struct RAGConflict { summary; citations: [Int] }
struct RAGAnswer { question; verdict(.answered/.refused); answer; citations; conflicts; nearby; reason?; gate?; scopeSummary; usage; model? }
enum RefusalReason { noHits, noRelevant, insufficient, noValidCitations }
enum RAGError { emptyQuestion, modelUnavailable, modelFailed, badOutput, cancelled }
protocol TextCompleter { func complete(_:options:) async throws -> ChatReply }  // ChatClient 适配；单测假 completer
```
- 默认回答/裁判 flash + thinking 关 + jsonObject；回答 `maxTokens 1200`；无 key → `modelUnavailable("还没配置模型密钥")`。
- **回答 Prompt 规则**：只依据证据；每条结论带 `[n]`（可 `[1][2]`）；证据不足 `insufficient`；冲突并列写 `conflicts`；不得写来源/网址/画布名/块 id；只输出 `{"verdict":"answered"|"insufficient","answer":"...","conflicts":[...]}`。
- 证据格式 `[1] 画布：<标题> · 块：<块标题或正文前 20 字>\n<片段>`；来自 `kept` 按分降序（同分保序），默认 ≤12 段 / ≤6000 字（`evidenceMaxSegments` / `evidenceMaxChars`），装满即停。
- **校验落引用**：坏 JSON → 修复重试 1 次；`insufficient` → 固定拒答文案、`citations=[]`、`nearby=kept` 前 3；`answered`：越界编号删除，零有效引用 → `.noValidCitations`（丢弃模型文本）；有引用按正文首次出现重编号 1..m 并改正文，`citations` 字段全由 Swift 从证据 + `CanvasStore` + `Source` 取；`conflicts` 仅留有效且 ≥2 引用的条目并重编号。
- **拒答五闸**：

| 闸 | 条件 | 结果 | 调模型 |
|---|---|---|---|
| 1 | 问题空白/超 2000 字 | `emptyQuestion` | 否 |
| 2 | 范围为空或召回零命中 | `noHits` + 范围说明 + 可操作项 | 否 |
| 3 | `kept` 为空 | `noRelevant` | 仅裁判 1 次 |
| 4 | 回答返回 `insufficient` | `insufficient` | 裁判 + 回答 1–2 次 |
| 5 | `answered` 但零有效引用 | `noValidCitations` | 裁判 + 回答 1–2 次 |

- 模型调用失败 → `RAGError.modelFailed`，UI 明说原因 + 重试，不退化成搜索清单、不绕过裁判。拒答文案固定：`noHits`「在 <范围> 里没有找到和这个问题相关的内容。」、`noRelevant`「库里找到了一些内容，但没有哪一段足以回答这个问题。」、`insufficient`「根据库里的内容，还不足以回答这个问题。」、`noValidCitations`「这次生成的内容没有可核对的来源，已丢弃。」各带「换个问法/放宽范围」副行。
- `nearby`：`noHits` 空；`noRelevant` 候选前 3；`insufficient/noValidCitations` `kept` 前 3；全部标「未生成回答」。

### 2.4 RAG 配置与设置页「库内问答」

```swift
struct RAGConfig { answerModel=flash; answerThinking=.off; gateModel=flash;
  recallLimit=24(8...50); perCanvasLimit=4(1...10); semanticRecallEnabled=false;
  gateEnabled=true; gateThreshold=6(0...10);
  evidenceMaxSegments=12(1...24, ≤recallLimit); evidenceMaxChars=6000(1000...20000)
  static let default; func clamped() -> RAGConfig }
struct RAGConfigStore { static let defaultURL /* MANGOY_HOME → <root>/rag/config.json */; load() /* 坏/缺回默认 */; save() }
```
- 每次提问 / `/v1/ask` 取快照，改设置只影响下一次；`RAGSettingsModel` 持有当前值并写盘发给 `RAGCoordinator` 与 `LocalService`。`ServiceConfig.readScope` 只管外部，两者独立；`/v1/search` 不读这些参数。
- 设置页「库内问答」（`.rag`，顺序 通用/模型/库内问答/数据/开放服务/关于）四卡：模型（回答/裁判模型、思考强度）、检索（召回数、单画布上限）、证据（段数、字数）、相关性筛选（开关、阈值、当前效果行）；底部「恢复默认」+ 本机路径说明；越界失焦 `clamped()`，写盘失败页内黄字不丢内存值；不允许命令行/请求体覆盖。

### 2.5 应用内提问（搜索面「搜索 | 提问」）

- 不增一级面：`SearchPane` 顶部 segmented（`searchTab`，不落盘）；切 tab 各自保留输入。
- 提问框多行自适应，`⌘↵` 提交、`Esc` 清空（空时退画布）；范围条与搜索共用（改范围取消进行中提问）。
- 状态：`AskPhase { idle, retrieving, answering, done(RAGAnswer), failed(String) }`；`submitAsk/cancelAsk/resetAsk`。
- 结果（`AskResultView`）：顶部范围行 +「按关键词检索」（关闭筛选时加注）；answered 正文 `[n]` 上色可点跳转、冲突淡黄卡、引用列表（画布/块/片段/来源行，http(s) 过 `UrlGuard` 给「打开来源」）、底部模型与筛选摘要 +「复制回答」；refused 固定文案 + `nearby` 原样列表标「以下为原文片段，未生成回答」；failed 黄条 + 重试；进行中两段进度 + 取消；空态说明。
- 不落盘；点引用前查 `store.block` 已删则提示「来源块已不存在」；不塞右栏。

## 3. P5.2 · 本地能力开放（设置 → 开放服务）

**出口**：关闭零监听；开启后 token 校验、只读、记录可查；端口占用与鉴权失败不破坏其他功能。

### 3.1 配置

```swift
enum ServiceReadScope { allActive /* 默认，全部非归档 */, tags([TagID]) /* 空=什么都不允许 */ }
struct ServiceConfig { port: UInt16 = 8787; readScope = .allActive }
```
- `ServiceConfigStore` 读写 `<root>/service/config.json` 原子写；坏/缺回默认；端口 1024–65535。**开关不持久化**（启动一律关），每次开启新一次性 token 仅存内存。
- `.tags([])` 语义为空集，永不退化成「全部」；已删 tag id 清理并提示「部分标签已不存在，请重新选择」，清空则开关禁用。

### 3.2 口令与监听

- 口令：`SecRandomCopyBytes` 32 字节 → base64url（43 字），仅存内存，不写文件/日志/错误/画布；常量时间比较；设置页默认遮蔽，可显示/复制/重新生成（旧口令失效）。
- 只 bind `127.0.0.1:<port>`。分层：Core `LocalService` 纯处理器 `handle(HTTPRequest) async -> HTTPResponse`（可单测）；Core `LoopbackServer`（`Network.framework`，仅 accept/读/限流/超时/写）；App `LocalServiceController` 管理生命周期与状态 `{ off, starting, running(port), failed(message) }`。
- 限制：仅 GET/POST；body ≤ 64 KB（超 413）；读头 5s / 整体 30s；同时只处理 1 个 `/v1/ask`（并发 429 `busy`）；响应头 `Content-Type: application/json; charset=utf-8`、`Cache-Control: no-store`、`X-Content-Type-Options: nosniff`，无 CORS、不回显请求头。
- 端口占用 `EADDRINUSE` → 不启动、`failed("端口 8787 已被占用，换一个端口再试")`、开关回关；退出即停，无守护进程。

### 3.3 HTTP 形状

鉴权：`/v1/health` 免 token（仅版本与 capabilities）；其余 `/v1/*` 需 `Authorization: Bearer <token>`，否则 401 `{"error":{"code":"unauthorized","message":"需要有效的访问口令"}}`，不返回任何库信息、不回显 token。错误统一 `{"error":{"code","message"}}`。

| 端点 | 请求 | 响应 |
|---|---|---|
| `GET /v1/health` | 免 token | `200 {"ok":true,"app":"mangoy","version":"…","capabilities":{"search":true,"ask":true}}` |
| `POST /v1/search` | `{"query","tag"?,"limit":20}` | `200 {"hits":[{"canvas","block","snippet","score"}],"scope":{canvasCount,description}}` |
| `POST /v1/ask` | `{"question"}` | answered `200 {verdict:"answered",answer,citations,conflicts,gate,scope,usage,model}`； refused `200 {verdict:"refused",reason,answer,citations:[],nearby,gate?,scope}` |

- `/v1/search`：query 空 400；limit 夹 1–50；`tag` 只能收窄（超范围 403 `scope_denied`、不存在 400 `unknown_tag`）；归档永不返回；`score` 归一为 1–10 正整数（本次命中内最强 10，按比例夹 1–10，不暴露 bm25），按 score 不增排序。
- `/v1/ask`：question 空白/超 2000 → 400；无阈值/模型覆盖（多余字段忽略）；模型故障 502 `model_failed`；拒答是正常 200；空范围/零命中 200 `refused/no_hits`；裁判全不过 200 `no_relevant`。
- 未知路径 404；错方法 405 + `Allow`；坏 JSON 400 `bad_json`；超大 413；409/429 见上。

### 3.4 调用记录

- `<root>/service/calls.jsonl`（append-only，不进事件流/投影）；`CallLogStore`（actor）：`append/recent(limit:)/clear()`；坏行跳过计数；> 1 MB 保留最近 500 条重写；失败只记日志。
- `ServiceCall { id, at, client, kind(.search/.ask/.health/.other), query?, scope, outcome(.ok/.refused/.denied/.failed), detail?, durationMS }`。
- 每个到达 `/v1/*` 的请求各一条（含 health、401/403/400/404/413/405/429/502）；401 不解析 body、`query=nil`；**绝不记** token/Authorization/完整头/reasoning/证据全文/模型原文；`query` 截 200 字。
- `client(from:)`：`X-MangoY-Client` 优先 → `User-Agent` product token →「未知应用」，截 60 字。
- 设置页「最近调用」：最近 50 条倒序（相对时间悬停绝对 + 来源 + 类型徽标 + 范围 + 结果徽标，展开看 query/detail/耗时）；「清空记录」二次确认；空态「暂无」。

### 3.5 设置页「开放服务」

四卡：①本地知识服务（状态行、说明「仅本机」、开关、端口输入，配置/标签/空范围提示）；②访问口令（仅运行中显示，遮蔽/显示/复制/重新生成 + 警告文案）；③允许读取（全部非归档 / 仅指定标签 chips 至少 1 个）；④最近调用。卡片文案说明「只约束外部调用」。退出 App 时停服务；不加菜单栏常驻。

## 4. 数据流与线程

- 应用内：`SearchPane` 提问 → `submitAsk` → `RAGCoordinator`（Keychain key + 配置快照）→ `Retriever` → `RelevanceGate` → `RAGAnswerEngine` → `askPhase` → `AskResultView`。
- 外部：`LoopbackServer` → `LocalService.handle` → 鉴权 → 解析 → `readScope` 得 `AskScope`（请求只可收窄）+ 配置快照 → 搜索/裁判/回答 → `CallLogStore` → 响应。
- `CanvasStore`/投影只在 `@MainActor` 访问；模型与 socket I/O 在后台；`CallLogStore` 串行 actor；问答/外部调用零事件流写入。

## 5. 责任划分

| 层 | 变化 |
|---|---|
| Core `RAG/` | `AskScope`/`RAGConfig(Store)`/`Retriever`/`RelevanceGate`/`RAGModels`/`RAGPrompts`/`RAGAnswerEngine`/`RAGJSON`/`TextCompleter`（`kept` 实际为 `Passage`） |
| Core `Search/` | `SearchTokenizer.orMatchExpression`、`SearchIndex.recall`、`Projection.ragRecallBlocks`、`CanvasStore.recallSearch` |
| Core `Service/` | `ServiceConfig(Store)`/`ServiceReadScope`/`ServiceToken`/`HTTPRequest`/`HTTPResponse`/`LocalService`/`CallLogStore`/`ServiceCall`/`LoopbackServer` |
| App | `RAGCoordinator`、`RAGSettingsModel`、`WorkspaceModel.ask*`、`SearchPane` 页签、`AskResultView`、`RAGSettingsPage`、`LocalServiceController`、`ServiceSettingsPage`、`SettingsCategory` 增 `.rag/.service`（顺序 通用/模型/库内问答/数据/开放服务/关于） |

## 6. 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P5.1a | Core `RAG/` 全套 + 假 completer 单测 | ✅ 338 cases |
| P5.1b | App 组装 + 提问页签 + `AskResultView` + 设置页 | ✅ 339 cases |
| P5.1c | 内置语义召回 | 🧊 冻结 |
| P5.2a | Core `Service/` 纯处理器 + 调用记录 + 单测 | ✅ 347 cases |
| P5.2b | `LoopbackServer` + `LocalServiceController` + 设置「开放服务」+ 走查 | ✅ 348 cases（`af755fd`） |
| P5.2c | 文档/`CHANGELOG`/`README`/走查归档 | ✅ |

## 7. 验收

**Core 单测**（先造红）：召回/范围/上限/切词（#1–#4）；`RAGConfig` 默认、夹值、往返、坏文件、生效点（#5–#7）；裁判通过条件、零通过不调回答、解析健壮、失败不绕过、只留通过进回答、选项与摘要、usage 相加（#8–#13）；拒答不调模型（零命中/空范围计数 0）、`insufficient` 固定文案、引用重编号与落库、越界/全无效、冲突、异常输出、模型失败、prompt 与选项（#14–#21）；冻结不验收（#22）；服务鉴权、范围、HTTP 形状与 health 免 token、调用记录与 token 零命中、配置与端口、`client(from:)`（#23–#27，#28 写能力不在范围）。

**手测**：跨画布提问+引用跳转+复制+筛选摘要；库外问题拒答；词面沾边拒答；两画布冲突并列；断网/无 key 失败不绕过；取消；设置页调阈值/召回/段数/模型/恢复默认/坏配置；服务默认关；health 免 token 与鉴权；curl search/ask 与最近调用记录；仅标签范围与 403；端口占用；关开关拒绝连接、重开换口令；重启默认关且配置记住；口令磁盘零命中。

## 8. 风险与已拍板

| 项 | 处置/结论 |
|---|---|
| 模型编造引用 | 引用结构/跳转全由 Swift 生成；越界剔除；零有效引用拒答 |
| 裁判误杀 | 阈值默认 6 可调；prompt 写明「直接依据」；拒答仍列 nearby；单测覆盖 5/6 边界 |
| 参数调坏 | `clamped()` + 恢复默认 + 关闭筛选 UI 标黄；`evidenceMaxSegments ≤ recallLimit` |
| 同义改写召回不到 | P5.1c 冻结接受；真痛点优先 LLM 扩词 |
| 高频词噪声 | OR + bm25 + 每画布上限 4 + 裁判阈值 6 + 引用校验 |
| 延迟/成本 | flash + thinking 关、候选 ≤24、每条 360 字、单次批量裁判；最多 1 裁判 + 1 回答 + 各 1 次修复；进度两段可取消 |
| 本机任意进程可连 | 默认关 + 一次性口令 + 只读 + 记录可见；不宣称「仅本机=安全」 |
| 口令泄漏 | 只存内存；记录/错误/响应不含；单测全记录搜 token = 0；手测文件级检查 |
| 状态竞争 | `CanvasStore` 主线程；`CallLogStore` actor；异步 IO 后台 |
| 拍板结论 | FTS OR + LLM 裁判 + 引用硬闸，无 embedding/本地模型；不落盘不转画布；HTTP JSON + Bearer，health 免 token，仅 search/ask/health；写能力不进 P5.2；记录 `calls.jsonl` >1MB 留 500 条；开关不持久化；范围两档；默认 flash + thinking 关；nearby ≤3；无菜单栏常驻；设置页开放 9 项 + 恢复默认 |

## 9. 落地记录

- **P5.1a**：`RAG/` 新增 `RAGModels/RAGConfig/RAGPrompts/TextCompleter/RAGJSON/RelevanceGate/Retriever/RAGAnswerEngine`；`SearchTokenizer` 加 `orMatchExpression`；`SearchIndex.recall`、`CanvasStore.recallSearch`；`RAGTests` 21 例（21/21 造红）。差异：`GateResult.kept` 为 `Passage`；`modelUnavailable` 由组装层抛；`scopeSummary` 文案四种。
- **P5.1b**：Core 加 `RAGPhase`/`answer(onPhase:)`、`RAGConfigStore.defaultURL` 支持 `MANGOY_HOME`；App 加 `RAGCoordinator`（支持 `MANGOY_FAKE_KEY`）、`RAGSettingsPage`、`AskResultView`；`WorkspaceModel` 加 `ask*`；`SearchPane` 页签；`SettingsView` 加 `.rag`。假 DeepSeek 实跑验证 answered/拒答/设置页，提问前后 `events.jsonl` 行数不变；新增 1 用例。
- **P5.1c 冻结**：设置页删禁用开关与状态行；范围行固定「· 按关键词检索」。
- **P5.2a**：Core `Service/` 增 `ServiceConfig/ServiceModels/CallLogStore/LocalService`；`ServiceTests` 8 例 19 变异造红。差异：`/v1/search` 用 AND 语义，score 后续归一。
- **P5.2b**：Core `LoopbackServer`（`NWListener` 仅 127.0.0.1；`EADDRINUSE` 即报；超时 5s/30s；413 占位）；App `LocalServiceController`、`ServiceSettingsPage` 四卡、`SettingsView` 加 `.service`；DEBUG `MANGOY_SERVICE_TOKEN`/`MANGOY_SERVICE_SHOW_TOKEN`/`MANGOY_SERVICE_AUTO_ON`/`MANGOY_SERVICE_AUTO_OFF_MS`。真机走查：默认关无监听；health 免 token；401 无库内容；search/ask 正常与拒答、405/404；阈值 10 → `no_relevant`；端口/范围重启记住；端口占用失败提示；关闭即拒连；记录字段齐全、token 零命中、事件流行数不变。`score` 改 1–10 正整数（新增用例先造红）。未逐项点击的设置页按钮留人工点验。
- **P5.2c**：新增 `CHANGELOG.md`，补写 `README.md`，状态行同步；手测已走查 #8–#14/#16 与 #1/#2/#3/#7 主体；未点验 #4/#5/#6 与设置页按钮点击（无辅助功能权限）；门禁 348 cases / warnings=0。
