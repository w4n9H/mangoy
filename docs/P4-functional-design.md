# P4 网络化：标签 / Graph / FTS 检索（设计稿）

> 状态：**已实现（P4.1–P4.5，门禁绿，317 用例）· 2026-12-15**。前置：P3 已交付（tag `0.0.3`，门禁 300 绿，`P3-functional-design.md` §13）。
> 输入：`P0-functional-design.md` §3 的 D5（P4 先做 SQLite FTS5，中文按字符 bigram，不碰 embedding）+ §4 的 P4 行（产出：画布关联视图 + 全局搜索 + 跳回来源块；门禁：20 张画布下 Graph 可读；搜索命中能跳转；无结果不做假答案）。
> 这一页只回答一件事：**画布多起来以后，人怎么重新找到某一句话、怎么看出几张画布为什么相关、怎么从图谱/搜索结果一步跳回那个块。**
> 不改 D1（JSONL 是唯一真相，SQLite 只是投影）；不做微语义回答（那是 P5 的 micro rag agent）。

---

## 1. 目标与非目标

**目标剧本**

1. 库里攒了 20 张画布，标签有 8–12 个。切到「图谱」：每张画布是一个节点，共享标签的连虚线、明确建立的关联连实线；点一张画布看摘要，再点「打开这张画布」跳进去。
2. 在「搜索」打「证据回链」：命中的是块正文/标题，按相关度列出来，带画布名和上下文片段；点一条 → 回到那张画布、那个块被选中并摆到视口中心。
3. 打一个库里没有的词：明说「没有找到」，给出当前范围和去掉筛选的办法，**不编答案、不给"猜你想搜"**。
4. 在图谱里把两张画布连起来（支持/引用/对比/延伸，可双向）；这条关联进事件流、能 ⌘Z 撤；删掉其中一张画布时关联跟着消失。
5. 标签太多看不清时，点一个标签 → 图谱/搜索/画布库只看带它的；再点取消。

**非目标（P4 不做）**

- 跨画布问答 / 摘出结论 / 引用编号 / 拒答策略：P5 micro rag agent；P4 的搜索是**检索清单**，不是回答。
- 向量检索 / embedding / 本地小模型（D5 已排到 P5）。
- 目录（文件夹）树：PRD 提到"目录 · 标签"，但当前产品模型里画布只有标题+标签，没有目录对象；P4 不做目录层。
- 块级跨画布关系：P4 的显式关联加在**画布↔画布**；块关系仍是画布内（`CommandError.relationCrossCanvas` 不变）。
- 对话记录检索（`agent-trace.jsonl`）：搜索范围只到画布标题/标签/块；对话全文检索留给 P5 的检索源扩展。
- 外部端口/开放服务：P5.2（能力开放）。

---

## 2. 现状盘点：P3 交付后已有 / 缺什么

**已有（直接当 P4 地基）**

| 已有 | 出处 |
|---|---|
| 标签是跨画布对象：同名复用、`setCanvasTags` 覆盖式打标签 | `CanvasCommand.swift:74-76`、`CanvasStore.swift:714-733` |
| 标签投影：`tags` / `canvas_tags` 表 | `Projection.swift:63-71`、`:393-404` |
| 块关系：画布内、带语义标签、单向/双向 | `Entities.swift:212-242`、`CanvasCommand.swift:71-72` |
| 左栏库搜索：只按画布标题 + 标签名过滤；底部占位写着"图谱 · P4 开放 / 全局搜索 · P4" | `LibraryPane.swift:109-146`、`:63-70` |
| 画布内查找（⌘F）：标题/正文纯字符串匹配 + 选中 + 居中 | `WorkspaceModel.swift:337-391` |
| 跳转到块的能力：`open` + `centerOn` + `selection` | `WorkspaceModel.swift:293-301`、`:384-391` |
| SQLite 投影（系统 `libsqlite3`，零外部依赖）与整画布重建 | `Projection.swift:20-86`、`:219-237`、`SQLiteBox.swift:1-9` |
| 三栏工作台；无一级导航 | `RootView.swift:21-35` |

**缺的四块（后面每节各接一块）**

| 洞 | 事实 | 后果 |
|---|---|---|
| **A. 没有全文索引** | 投影只有 `blocks`/`tags`/`relations` 普通表（`Projection.swift:32-71`），没有 FTS 表；左栏只滤标题/标签（`LibraryPane.swift:134-146`），画布内查找是逐块 `localizedCaseInsensitiveContains`（`WorkspaceModel.swift:359-362`） | 库到 20 张画布就不记得哪句话在哪；中文子串逐块扫还能忍一时，量再大就卡输入 |
| **B. 画布之间没有"显式关系"** | `Relation` 两端强制同画布（`CommandError.relationCrossCanvas`，`CanvasCommand.swift:15,36`）；`CanvasCommand` 没有画布级连接命令（`:47-77`） | Graph 的"实线"无源可画，PRD 的「多个画布通过标签和显式关系连接」只落地了一半（标签） |
| **C. 没有图谱视图** | `RootView` 只有三栏（`RootView.swift:21-35`）；左栏图谱位是占位文字（`LibraryPane.swift:65-66`） | 标签共现只能靠人在列表里看名字，看不出"中心节点"和聚类 |
| **D. 没有一级切换与全局搜索面** | 没有 画布/图谱/搜索 导航态；左栏搜索框是过滤不是检索，不显示片段、不跨块 | 搜索结果无处放；跳回块只有画布内的 ⌘F 路径 |
| 附带 | 标签只能加/删，不能重命名/合并（`CanvasCommand.swift:74-76`；`duplicateTagName` 只防重） | 标签打错字只能逐张画布删了重加；PRD "建议支持重命名与合并" 没落地 |

---

## 3. 导航：画布 / 图谱 / 搜索 三个面

`WorkspaceModel` 新增 `@Published var mode: WorkspaceMode`（`.canvas` / `.graph` / `.search`），**不落盘**：启动仍默认进 `.canvas` + 最近编辑的画布（PRD 03 既有规则，`WorkspaceModel.swift:47-48`）。

- **切换控件**：中栏顶部居中悬浮胶囊（与现有 `inspectorToggle` 同款材质，`RootView.swift:125-137`），三段：画布 · 图谱 · 搜索。切面**不新建窗口、不丢选中**：`selectedCanvas`、`selection`、缩放平移都保留。
- **三个面各占什么**：左栏画布库常驻；中栏在 `.canvas` 是 `CanvasPane`，在 `.graph` 是 `GraphPane`，在 `.search` 是 `SearchPane`；右栏 Agent 栏在 `.graph`/`.search` 自动收起（给图/结果让宽度），切回 `.canvas` 恢复展开前的状态。
- **快捷键**：`⌃1` 画布 / `⌃2` 图谱 / `⌃3` 搜索（避开 `⌘1` 回到 100%、`⌘F` 画布内查找）；`⌘⇧F` = 切到搜索面并把光标放进搜索框。「画布」菜单加三项。
- **跳转协议**：`WorkspaceModel.jump(to block: BlockID, on canvas: CanvasID)`：`mode = .canvas` → `open(canvas)` 若不同 → 选中唯一块 → `centerOn(block)`（<60% 时先把 zoom 提到 1，否则跳过去还是只读预览态）→ `flash`。
- **运行中**：Agent 正在跑时允许切到图谱/搜索（它们是只读面，不写画布）；从结果跳回块只是选中+平移，不算编辑，不违反 P3 §4.4 的冻结。

---

## 4. 数据基础

### 4.1 FTS5 全文索引（投影的一部分，不是新真相）

**放哪**：同一份 `~/.mangoy/mangoy.db`（`PersistenceConfig.standard.databaseURL`），由 `Projection` 的事务统一维护 —— 索引是**派生数据**，随时可重建（D1 不变）。

```sql
CREATE VIRTUAL TABLE IF NOT EXISTS blocks_fts USING fts5(
    block_id UNINDEXED,
    canvas_id UNINDEXED,
    title,          -- 块标题（网页/文档摘要的标题行，纯文本块为空）
    body,           -- 块正文
    tokens,         -- Swift 侧预切好的检索串（见下）
    tokenize = 'unicode61'
);
CREATE TABLE IF NOT EXISTS search_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL); -- index_version 等
```

- **为什么自己切 bigram**：D5 定的是"中文按字符 bigram 分词"。FTS5 自带的 `unicode61` 把一整段中文当一个 token（「证据回链必须可追溯」不会因为查「回链」命中），`trigram` 又要求 ≥3 字且无法按 D5 的口径控制。所以索引写入时在 Swift 里把 `title + "\n" + text` 归一化后切成检索串放进 `tokens`（原文仍留在 `title`/`body` 两列，建 `snippet` 不靠 SQLite）：
  - 归一化：全角→半角、英文小写、空白合并；
  - 连续中文（含日韩汉字的 CJK 段）切成**相邻二字 bigram**（"证据回链" → `证据 据回 回链`），孤立单字保留单字 token；
  - 拉丁/数字段按单词切，保留原词与词前缀无关（不做 stemming）；
  - 不同 token 之间空格分隔。
- **查询同口径切**：用户输入做同样的归一化与切词；N 个 token 用 `MATCH 'tok1 AND tok2 AND …'`（短语命中即原文里两 token 相邻出现，因为 bigram 是重叠切出来的）。**单个中文字/不足两字**的查询不走 FTS，回退到对当前范围画布的 `title/body LIKE '%x%'`（结果少且明确，不假装）。
- **片段与高亮**：命中行的片段在 Swift 里从原文截（第一个命中 token 位置前后各 ~30 字，窗口对齐到空白/标点），高亮用 `AttributedString` 标出所有命中范围；**不命中就不画高亮**。
- **范围与排序**：默认只搜非归档画布（`canvases(includingArchived:)` 的 `archived == false`）；可按标签过滤（`canvas_tags` join）；可按 `canvas_id = ?` 复用给画布内查找（P4 是否替换 ⌘F 见 §11 待拍板）。排序 `ORDER BY bm25(blocks_fts)`，同分按画布 `updated_at DESC`，上限 50 条，多出的显示「还有 N 条，加个词缩小范围」。

**索引怎么跟上写**（全部在 `Projection` 现有事务里，和 `blocks` 表同生共死）：

| 事件 | 对 `blocks_fts` 的动作 |
|---|---|
| `blockAdd` | 插入一行（`title`/`body`/`tokens` 都从 block 取） |
| `blockTitle` / `blockText` | 按 `block_id` 删旧行再插新行（FTS5 不支持 UPDATE，统一 delete+insert） |
| `blockDelete` / `canvasDelete` | 删对应 `block_id` 行 / 删 `canvas_id` 全部行 |
| `canvasRename` | 画布标题不进 `blocks_fts`（结果里画布名直接读 `canvases` 表） |
| `rebuild`（撤销/重做后整画布重建） | 先删 `canvas_id` 全部 FTS 行，再对重建后的 `blocks` 重插 |
| 标签变更 | 不进 `blocks_fts`；按标签过滤走 `canvas_tags` 实时 join |

- **版本与损坏**：`search_meta.index_version` 记切词口径版本（常量 `SearchIndex.version`，现在是 1）。启动时 `SearchIndex.prepare()`：版本不符 → 从 `blocks` 表全量重建（一个事务）；虚拟表缺失/损坏（`SQLITE_CORRUPT`/"no such module"）→ **不挡启动**，`searchStatus = .broken(原因)`，搜索面显示一行「本地索引坏了，画布都还能开」+ 按钮「重建索引」（`drop + create + 全量回填`）。重建后版本写回。
- **FTS5 可用性探测**：`SearchIndex.isAvailable` 试建一张 `temp` 虚拟表；不可用（极老系统库）同样走 `.broken`，不崩、不静默。
- **重建时机**：不需要每次启动全扫 —— 投影是增量写且和 FTS 同事务；只有版本变/探测失败/用户点重建才全量。

### 4.2 跨画布显式关联（Graph 的 "实线"）

新增画布级对象，和块关系同族但**不混用**（块关系仍画在画布内）：

```swift
// Entities.swift
public struct CanvasLink: Hashable, Sendable, Codable, Identifiable {
    public var id: CanvasLinkID
    public var from: CanvasID
    public var to: CanvasID
    public var label: RelationLabel      // 复用 supports / cites / contrasts / extends
    public var bidirectional: Bool
    public var createdAt: Date
}

// Event.swift
case canvasLink(CanvasLink)
case canvasUnlink(CanvasLinkID)

// CanvasCommand.swift
case linkCanvases(from: CanvasID, to: CanvasID, label: RelationLabel, bidirectional: Bool)
case unlinkCanvases(CanvasLinkID)
```

- **校验（在命令层，和块关系对齐）**：两端存在且不同、不能连自己（`canvasLinkSameCanvas`）、同一对画布同标签不重复（`canvasLinkDuplicate`）、任一端归档拒绝（`canvasLinkArchived`，归档画布不出现在 Graph，别留看不见的边）。
- **事件落哪条流**：D1 是每画布一条 `events.jsonl`，跨两张画布的事件**记在 `from` 画布的事件流里**（`CanvasLink` 自带两端，投影层 upsert 进全局表）。撤销只从 `from` 画布的撤销栈走（⌘Z 语义不变）；Graph 上删一条边 → 追加 `canvasUnlink` 到它的 `from` 画布流。
- **删除画布**：`canvasDelete` 的投影处理里连带删掉 `from_id = ? OR to_id = ?` 的 `canvas_links` 行；`state.apply(.canvasDelete)` 同样清内存里的关联。不另发事件。
- **投影**：`canvas_links(id PK, from_id, to_id, label, bidirectional, created_at)`；`loadState` 读回 `CanvasState.canvasLinks: [CanvasLinkID: CanvasLink]`；`CanvasState.apply` 处理 `canvasLink`/`canvasUnlink`。
- **旧数据**：没有 `canvasLink` 事件的老事件流照开（新事件类型只在出现时解码；`Event` 的 op 解码按既有未知 op 规则）——旧库天然零连线。
- **撤销/重做**：走既有 ChangeSet 粒度（一条命令=一个 cs（含 1 条事件）= 一步撤销），`Projection.rebuild` 跳过已撤 cs 时 `canvasLink` 行随之消失/恢复，无需特殊分支。

### 4.3 共享标签是弱关联（派生，不落事件）

两张画布至少共享 1 个标签 → Graph 上一条**虚线**边。不建表、不写事件，全是读时派生：`CanvasGraph.snapshot(store:scope:)` 在 Core 里算好节点/边/标签共现，UI 只画。

---

## 5. 图谱面（GraphPane）

**一个 Core 纯函数算图，UI 只画**：

```swift
// Core/Agent 同级的 Search/ 目录下新增 GraphModel.swift（或 Core/Search/）
public struct GraphNode: Hashable, Sendable { let canvas: CanvasID; let blockCount: Int; let tags: [String] }
public struct GraphEdge: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case explicit(CanvasLink); case shared(tags: [String]) }
}
public struct GraphSnapshot: Sendable { let nodes: [GraphNode]; let edges: [GraphEdge] }
public enum CanvasGraph {
    public static func snapshot(store: CanvasStore, scope: GraphScope) -> GraphSnapshot
    public static func layout(_ snapshot: GraphSnapshot, pinned: [CanvasID: CGPoint]) -> [CanvasID: CGPoint]
}
```

- **节点**：每张非归档画布一个（可按标签/搜索词过滤，加 `GraphScope { tag: TagID?, archived: Bool = false }`）。节点显示：标题（单行截断）、`N 块 · M 关联`；不带块内容缩略。
- **边**：
  - **实线 = 显式关联**（`canvasLink`）：带语义标签小字（支持/引用/对比/延伸），双向画双箭头，单向画单箭头。
  - **虚线 = 共享标签**：两端只要共享 ≥1 个标签就一条；多个共享标签合并成一条，标签文字取排序后的第一个 + 「+N」；选中/悬停时才显示小字。
  - 同一对画布可以同时有实线和虚线（实线浮在上层，虚线贴底）。
- **布局**：**确定性力导向**（不引第三方库）：初始位置按画布 id 排序放在一个圆上，跑固定 200 轮 Fruchterman-Reingold（斥力 + 边引力 + 向心弱力 + 冷却），节点间加最小间距；同输入必然同输出（可单测）。用户拖过的节点进 `pinned`（只在内存，不落盘），「重新排布」清空 pinned。16–30 张画布视口内节点文字仍可读（节点直径 ≈ 128×44pt，20 张在 ~900×650 里不叠字）。
- **缩放/平移**：与 `CanvasPane` 同一套（`scaleEffect` + pan + 适应内容）；默认进图谱面自动 fit 一次。
- **交互**：
  - 点节点 = 选中：节点描边高亮，和它相连的边加粗，其余节点/边降透明度到 0.25；右侧浮出**摘要卡**（标题 / 块数 / 标签 / 关联画布数 / 最近编辑 / 按钮「打开这张画布 →」）。点空白取消选中。
  - 摘要卡的「打开这张画布」/ 双击节点 → `open(canvas)` + `mode = .canvas` + `needsInitialFit = true`。
  - 选中节点后「关联到…」：弹出可搜索的画布下拉 + 语义标签/双向选择 → `apply(.linkCanvases(...))`；边右键/选中后 Delete → `unlinkCanvases`；错误（自己/重复/归档）走现有 `errorMessage` 弹窗。
  - 顶部一行过滤：标签 chips（点一个 → 只显示带该标签的节点和它们之间的边，跨过滤外的边不画；再点取消）；搜索框（按标题即时过滤节点）。
- **空态/少态**：0 张画布 →「还没有画布」；1 张 → 正常显示单节点 + 提示「再建一张画布，或用标签把它和其他画布连起来」；没有任何边 → 节点照常排开，底部一行「还没有关联：给画布打上相同标签，或选中节点点「关联到…」」。
- **不改画布内 `RelationLayer`**：块关系仍只在画布面画。

---

## 6. 搜索面（SearchPane）

**入口**：`mode = .search` + `⌘⇧F`；左栏现有过滤框保留原语义（只筛画布列表：标题/标签名），不强行合成两套东西 —— 一个管"我从列表里找画布"，一个管"我找某句话"。

**界面**：

- 顶部搜索框（自动聚焦，输入防抖 ~150ms 发起查询）+ 范围条：`全部（非归档）` / `含归档` 切换 + 标签筛选 chips（可多选？**单选**，与图谱一致）。
- 结果列表（上限 50）：每行 = 画布标题（小字）+ 块标题/类型徽标 + 两行片段（命中词高亮）；行点击 → `jump(to: block, on: canvas)`。键盘 ↑↓ 选行、↩ 跳转、Esc 清空/退出到画布面。
- 底部/顶部状态行：`在 N 张画布中找到 M 条`；索引坏了显示 `.broken` 那一行 + 「重建索引」按钮（重建中显示进度/「正在重建…」）。

**无结果（硬要求）**：

- 文案固定两句：「没有找到与「关键词」相关的内容」（第二行给可操作项：「试试更短的词」/「去掉标签筛选」/ 若没含归档则加一句「归档画布未参与搜索」），**不显示推荐、不调用模型编答案**。
- 搜索框为空时不显示"推荐搜索"，显示范围与索引状态说明（「搜索画布标题、标签和块正文 · 索引更新于刚刚」+ 索引块数），不做花哨空态。
- 单字/两字查询走 LIKE 回退时，状态行写明「短词按字面匹配」；仍无结果就是无结果。

**搜索数据流**：

```swift
// Core 新增 SearchIndex.swift
public struct BlockHit: Hashable, Sendable {
    public let canvas: CanvasID
    public let block: BlockID
    public let title: String?      // 块标题
    public let body: String        // 原文（UI 自己截片段/高亮，或由 Core 给 snippet 范围）
    public let range: Range<Int>?  // 首个命中在 body 的字符偏移（UTF-16 口径）
}
public struct SearchScope: Hashable, Sendable {
    public var includeArchived: Bool = false
    public var tag: TagID?
    public var canvas: CanvasID?   // 画布内查找复用
}
public enum SearchIndex {
    public static let version = 1
    public static func prepare(projection: Projection) throws -> SearchStatus
    public static func rebuild(projection: Projection) throws
    public static func search(_ query: String, scope: SearchScope, limit: Int = 50,
                              in projection: Projection) -> [BlockHit]
    public static func isAvailable() -> Bool
}
```

- **搜索读投影，不读事件流**（投影落后时启动已补齐，`CanvasStore.restore` 既有逻辑）；`WorkspaceModel.refreshSearch()` 在每次 `revision` 变化、`scope` 变化、防抖到点时调用 Core，结果存 `@Published var searchResults: [BlockHit]`。
- **画布内查找（⌘F）**：保留现状（逐块字符串匹配，即时、零延迟），P4 不改它；是否切到 FTS 见 §11。
- **搜索不缓存**：20 张画布 × 几十块量级，直接查；不加防抖以外的节流。

---

## 7. 标签：筛选、重命名与合并

- **左栏补「标签」段**（画布列表下方或列表上方折叠区）：列出非归档画布用到的标签 + 数量（`CanvasStore.tags()` 派生），点一个 → 画布列表只显示带该标签的画布（再点/「全部」取消）。纯 UI 态，不写事件。
- **重命名 / 合并（最小版，建议放 P4.5 并看拍板）**：
  - 新增命令 `renameTag(TagID, String)` / `mergeTags(from: TagID, into: TagID)`；事件 `.tagRename(TagID, String)` / `.tagMerge(from: TagID, to: TagID)`。
  - 校验：新名为空/重名（`duplicateTagName`）/合并自身或不存在（`tagNotFound`）。
  - 投影：`tagRename` UPDATE `tags`；`tagMerge` 把 `canvas_tags` 里 `from` 的行改写成 `to`（已同时有的按主键去重）再删 `from` 行与 `tags` 行。撤销/重做由 `rebuild`跳过已撤 cs 自然还原。
  - UI：左栏标签右键「重命名…」「合并到…」，入口只在标签段；不做批量管理页。
  - 如果拍板不做：删掉本节 P4.5 的这两条命令与测试，其余不变。

---

## 8. 责任划分

| 层 | 变化 |
|---|---|
| Core `Entities` / `Event` / `CanvasCommand` | 新增 `CanvasLink`、`canvasLink`/`canvasUnlink` 事件、`linkCanvases`/`unlinkCanvases` 命令（+ 可选 `tagRename`/`tagMerge`） |
| Core `CanvasState` / `CanvasStore` | `canvasLinks` 内存表、`apply` 新事件、`canvasLinks()` 读接口；命令校验；`deleteCanvas` 清关联；undo/redo 语义复用 |
| Core `Projection` + `SQLiteBox` | `blocks_fts` 虚拟表、`search_meta`、`canvas_links` 表；事件增量同步 FTS；rebuild 重灌；启动版本/损坏探测走 `SearchIndex` |
| Core 新增 `SearchIndex` | bigram 切词（`SearchTokenizer` 纯函数）、查询、LIKE 短词回退、重建、可用性探测、`BlockHit` |
| Core 新增 `CanvasGraph` | `snapshot`（节点/实线/虚线，按 scope 过滤）、`layout`（确定性力导向，可测） |
| `WorkspaceModel` | `mode`、`SearchScope`、搜索结果/状态、索引重建、`jump(to:on:)`、图谱选中/拖拽/建边删边/摘要卡所需状态 |
| 视图 | `GraphPane.swift`、`SearchPane.swift`（新文件，需登记 pbxproj）、中栏顶部模式切换胶囊、左栏标签段、`mangoyApp.swift` 菜单与快捷键 |

---

## 9. 验收清单

### 9.1 Core 单测（离线，`swift test`）

1. **索引建/增量**：建画布加块 → 重建索引 → 搜词命中；`updateBlockText` 后旧词搜不到、新词搜到；`deleteBlocks` 后无命中；撤销删除后又能搜到；`rebuild`（撤销后）后结果集与画布现状一致。
2. **切词口径**：中文二字 bigram、单字回退、中英混排、大小写/全半角不敏感、标点分隔；`SearchTokenizer.tokens("证据回链")` 精确断言。
3. **范围与无结果**：默认排除归档、`includeArchived: true` 能搜到；标签过滤只回带该标签的画布；无命中返回 `[]`（Case 级断言，不做任何兜底结果）；`limit` 截断且返回的可统计总数由单独 count 查询给出。
4. **显式关联**：`linkCanvases` 事件落 `from` 画布流；投影 `canvas_links` 往返；重复/自连/归档拒绝；`unlinkCanvases` 后消失；撤销 link 后消失、重做回来；删除任一端画布后关联被清。
5. **Graph 派生**：2 张画布共享 2 个标签 → 1 条虚线（`tags` 含两个）；显式关联同时存在 → 实线+虚线两条；scope 过滤后节点和跨边界边都消失；归档画布不出现。
6. **Graph 布局**：同输入两次 `layout` 结果逐点相等；20 节点无 NaN/无穷、坐标有界、两两距离 ≥ 最小值；单节点/无边也能出坐标。
7. **索引异常**：`search_meta` 版本改旧 → `prepare` 触发全量重建且结果正确；手动删 `blocks_fts` 表 → 搜索面拿到 `.broken` 且 `rebuild` 可恢复。
8. **纪律**：每条新断言先造一次红（改坏实现 → 确认红的恰好是它 → 还原）。

### 9.2 真机手测

| # | 操作 | 通过标准 |
|---|---|---|
| 1 | 造 20 张画布、8 个标签、若干关联 | Graph 面 20 个节点不叠字可读；实线/虚线分辨得出；选中节点摘要卡正确 |
| 2 | 搜索一个只出现在某块正文里的中文词 | 命中带画布名+片段+高亮；点结果 → 切回画布、块被选中且居中 |
| 3 | 搜索库里不存在的词 | 明说没有找到 + 可操作建议；无推荐、无模型生成 |
| 4 | 关闭"含归档"搜归档画布里才有的词；再打开 | 前者无结果、后者命中 |
| 5 | 左栏点某个标签筛选；图谱/搜索按标签过滤 | 三处范围一致且可清除 |
| 6 | 图谱里连两张画布 → ⌘Z → ⌘⇧Z | 边出现/消失/回来；切到 `from` 画布 ⌘Z 同样能撤；删一张画布边跟着消失 |
| 7 | 把 `mangoy.db` 里 `blocks_fts` 弄坏/删掉后启动 | 画布照常打开；搜索面提示索引坏了 +「重建索引」可修好 |
| 8 | 切面往返（画布→图谱→搜索→画布） | 画布选中/缩放/平移保留；右栏恢复；Agent 在跑时切面不中断，跳回块不触发写入 |
| 9 | 标签重命名/合并（若做） | 画布标签跟着变；同名冲突有提示；可撤销 |

---

## 10. 风险

| 风险 | 判断 | 处置 |
|---|---|---|
| 中文 bigram 查询召回/精确度 | 中：二字词准，长词按 AND 可能过严（中间换行/标点会断开 bigram 链） | 切词时把换行/标点压成单个分隔符，不产生跨段 bigram；查询按 AND 失败时降级 OR 重查一次并标「宽松匹配」或直接不做（拍板项） |
| FTS5 在目标系统不可用 | 低（macOS 14 系统 SQLite 3.43+ 带 FTS5） | 启动探测 → `.broken` 降级到标题/标签过滤 + 明说，不崩 |
| 索引与投影漂移 | 中 | 同一事务写、版本号校验、重建按钮兜底；单测覆盖撤销/重做重建 |
| Graph 20+ 节点可读性 | 中 | 确定性力导向 + 最小间距 + 选中聚焦/降噪 + 标签过滤；太少边时提示；不追求 100 节点优美 |
| 跨画布关联落 from 流的语义 | 低 | 文档写明；删除画布清理；后续跨画布"从目标撤销"不做（线性撤销按 from 画布） |
| 搜索输入卡顿 | 低 | 防抖 150ms + 50 条上限；查询下推到 SQLite，不在 Swift 里扫全库 |
| 标签合并进 P4 的范围膨胀 | 中 | 放在 P4.5 且由拍板决定；不做则砍掉命令与 UI，不影响主线 |

---

## 11. 待拍板（每条带我的建议）

1. **Graph 的实线数据源**：建议**新增画布级 `CanvasLink` 事件**（P4.3 做，可撤销、可删画布清理）；另一条路是 P4 只画共享标签虚线、显式关联推到 P5 —— 但 PRD 明确"实线表示用户明确建立的关系、虚线表示共享标签"，缺实线 Graph 就缺一半。
2. **Graph 布局**：建议**确定性力导向 + 可拖拽钉住**；圆形布局实现最快但 20 节点连线会跨成一团，按标签分组又要求先做聚类。
3. **中文检索口径**：建议按 D5 做 **bigram 预切词 + 单字 LIKE 回退**；`trigram` 分词器代码更少但要求 ≥3 字且偏离 D5。
4. **搜索覆盖范围**：建议 P4 只搜**画布标题 / 标签 / 块标题正文**；来源标题 URL 和对话 trace（`agent-trace.jsonl`）留给 P5 的检索源扩展，避免 P4 就把索引结构绑死。
5. **一级切换放哪**：建议**中栏顶部居中悬浮胶囊**（画布/图谱/搜索）+ `⌃1/2/3`，图谱/搜索时自动收起右栏；不改三栏骨架、不新增顶部工具栏。
6. **标签重命名/合并**：建议**做最小版**（`renameTag` / `mergeTags` 两条命令 + 左栏标签右键入口，P4.5）；PRD 是"建议支持"，但标签一多不改不合并会迅速变脏。
7. **⌘F 画布内查找是否改走 FTS**：建议**P4 不改**（即时纯字符串匹配够用，且不依赖索引状态）；全局搜索独立一条链。

---

## 12. 开工顺序（每步门禁绿再下一步）

| 步 | 内容 | 出口 |
|---|---|---|
| P4.1 | `SearchIndex` + `Projection` FTS 表与增量/重建 + `SearchTokenizer` | 9.1 #1–#3、#7 绿 |
| P4.2 | `WorkspaceModel` 搜索状态 + 模式切换 + `SearchPane` + `jump(to:on:)` + ⌘⇧F | 手测 #2/#3/#4 过 |
| P4.3 | `CanvasLink` 模型/事件/命令/投影 + 撤销/删画布清理 | 9.1 #4 绿 |
| P4.4 | `CanvasGraph` 快照/布局 + `GraphPane` + 建边删边 + 摘要卡 + 标签过滤 + 左栏标签段 | 9.1 #5–#6 绿；手测 #1/#5/#6/#8 过 |
| P4.5 | 标签重命名/合并（若拍板）+ 菜单快捷键 + `docs/P4-functional-design.md` 状态同步 + 收尾走查 | 9.2 全表过；门禁绿后等拍板 commit |

---

## 13. 落地记录（2026-12-15）

- 提交：`f2f4b50` P4.1 全文索引与切词；`4cfd9ee` / `ab1cce6` / `040a04f` P4.2 模式切换、搜索面与紧凑工具栏；`fccb280` P4.3 跨画布显式关联；`990d647` P4.4 图谱快照/布局与 `GraphPane`；本提交 P4.5 标签最小版收尾 + 文档同步。
- §11 待拍板按建议全部落地：Graph 实线走 `CanvasLink` 事件；确定性力导向 + 可拖拽钉住；FTS5 中文 bigram；搜索只覆盖标题/标签/块正文；模式切换放窗口工具栏；标签重命名/合并做最小版；⌘F 画布内查找保持纯字符串。
- 与设计稿的差异：
  - `GraphModel.swift` 放在 `MangoYCore/Sources/MangoYCore/Search/`；`GraphScope` 额外带 `titleQuery`（图谱标题即时过滤）；`GraphNode` 额外带 `title`/`updatedAt`/`archived`；`GraphEdge` 带 `from`/`to`/`id`。
  - 布局常量：最小节点间距 `minNodeDistance = 140`、坐标限幅 `layoutLimit = 1600`；`pinned` 节点只受力不移动；最小间距分离固定 40 轮、无随机，保证同输入同输出。
  - 标签重命名/合并（P4.5 拍板做最小版）：`renameTag` / `mergeTags` 事件记在「首个使用该标签的画布（按画布 id 确定）」流里，撤销/重做也从这张画布走；合并是跨画布全局事件，撤销/重做触发整库重放（`CanvasStore.rebuildAll` / `Projection.rebuildAll`，全局标签事件放最后按时间顺序重放），否则只重建单画布会留下其它画布的旧标签引用；投影 `tagCreate` 改为 `INSERT OR IGNORE` 以兼容整库重放。左栏标签胶囊右键「重命名… / 合并到…」，冲突走现有 `errorMessage` 弹窗。
  - 图谱建边用 `CanvasLinkSheet`（可搜索画布下拉 + 语义分段 + 双向勾选）；删边支持右键与选中后 Delete；未新增菜单快捷键（沿用 ⌃1/2/3、⌘⇧F）。
  - 走查口子（DEBUG）：`MANGOY_GRAPH_DEMO=1` 铺 20 张画布/8 标签/若干关联，`MANGOY_MODE=graph` 启动进图谱，`MANGOY_GRAPH_SELECT=1` 选中首节点。
- 验证：
  - Core 单测 9.1 #1–#7 全绿（317 cases）：`SearchIndexTests`、`CanvasLinkTests`（6）、`GraphTests`（3）、`TagEditTests`（3，含投影整库重建还原）、`PersistenceTests` 新增标签合并撤销重启回放、`EventCodecTests` 覆盖 `canvas.link/unlink`、`tag.rename/merge`。
  - 实机截图已验证：20 节点图谱排布可读、实线/虚线可辨、选中节点高亮降噪与摘要卡、左栏标签段与筛选胶囊、模式切换与工具栏。
  - 真机未验（本机未授权辅助功能，鼠标/键盘交互无法脚本驱动，需手点）：9.2 #1 拖节点/建边交互、#2/#3/#4 搜索 UI 点击、#5 三处标签筛选联动、#6 图谱里建边删边与 ⌘Z/⌘⇧Z 的完整鼠标剧本、#8 切面往返、#9 左栏标签右键重命名/合并的弹窗与撤销（对应 Core 行为已由单测覆盖）。
