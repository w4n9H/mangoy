# MangoY 功能设计文档 · P4（网络化：标签 / Graph / FTS 检索）

> 状态：已完成（2026-12-15，P4.1–P4.5，门禁绿 317 用例）。前置：P3（`0.0.3`）。依据 D1（JSONL 唯一真相，SQLite 只是投影）、D5（先 FTS5，中文 bigram，不碰 embedding）。

## 1. 目标与验收

画布多起来后能重新找到某句话、看出几张画布为何相关、从图谱/搜索一步跳回块。

1. 20 张画布、8–12 个标签：图谱每画布一节点，共享标签连虚线、显式关联连实线；点节点看摘要 →「打开这张画布」。
2. 搜索命中块正文/标题，按相关度列出（画布名 + 片段 + 高亮）；点结果 → 回画布并选中、居中该块。
3. 搜库里没有的词：明说「没有找到」+ 当前范围与去筛选办法；不编答案、不推荐、不调模型。
4. 图谱连两张画布（支持/引用/对比/延伸，可双向）：进事件流、可 `⌘Z` 撤；删任一端画布关联消失。
5. 点标签 → 图谱/搜索/画布库只看带它的画布；再点取消。

**不做**：跨画布问答/引用编号（P5）；向量检索/embedding（P5）；目录树；块级跨画布关系；对话 trace 检索；外部端口服务（P5.2）。

## 2. 三面导航

- `WorkspaceModel.mode: WorkspaceMode`（`.canvas/.graph/.search`），**不落盘**，启动仍默认 `.canvas` + 最近编辑画布。
- 窗口工具栏三段切换（原设计为居中悬浮胶囊，实现改为紧凑工具栏）；左栏画布库常驻；中栏随模式切 `CanvasPane/GraphPane/SearchPane`；右栏 Agent 在 `.graph/.search` 自动收起，切回恢复。
- 快捷键：`⌃1/⌃2/⌃3`；`⌘⇧F` 切搜索面并聚焦搜索框。
- `jump(to block:, on canvas:)`：`mode = .canvas` → 需要时 `open(canvas)` → 选中唯一块 → `centerOn(block)`（`zoom < 0.6` 先提到 1）→ `flash`。
- 运行中可切图谱/搜索（只读面）；从结果跳回只做选中+平移，不算编辑，不违反 P3 冻结。

## 3. 数据基础

### 3.1 FTS5 全文索引（投影的一部分）

同一份 `mangoy.db`，`Projection` 事务统一维护，索引可随时重建。

```sql
CREATE VIRTUAL TABLE blocks_fts USING fts5(
  block_id UNINDEXED, canvas_id UNINDEXED,
  title, body, tokens, tokenize = 'unicode61');
CREATE TABLE search_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
```

- **中文 bigram 预切词**（Swift 侧）：归一化（全角→半角、英文小写、空白合并）；CJK 连续段切相邻二字 bigram（孤立单字保留单字）；拉丁/数字按单词原样；`tokens` 空格分隔，原文留 `title/body` 列。
- **查询同口径**：token 用 `MATCH 'tok1 AND tok2 …'`；不足两字的中文查询回退当前范围 `title/body LIKE '%x%'`。片段与高亮在 Swift 侧从原文截（首个命中前后 ~30 字），用 `AttributedString` 标命中。
- **范围与排序**：默认非归档画布；可按标签过滤（`canvas_tags` join）；可限定 `canvas_id` 复用；`ORDER BY bm25`，同分按 `updated_at DESC`，上限 50 条，超出提示缩小范围。
- **同步**：`blockAdd` 插入；`blockTitle/blockText` 先删后插；`blockDelete` 删块；`canvasDelete` 删画布全部；`canvasRename`/标签变更不进 FTS；`rebuild` 删画布行后重灌。与 `blocks` 表同事务同生共死。
- **版本与损坏**：`search_meta.index_version`（`SearchIndex.version = 1`）；`SearchIndex.prepare()` 版本不符则单事务全量重建；虚拟表缺失/损坏或 FTS5 不可用 → 不挡启动，`searchStatus = .broken(原因)`，搜索面给「本地索引坏了，画布都还能开」+「重建索引」。

### 3.2 跨画布显式关联（Graph 实线）

```swift
struct CanvasLink { id: CanvasLinkID, from: CanvasID, to: CanvasID, label: RelationLabel, bidirectional: Bool, createdAt: Date }
// Event: canvasLink(CanvasLink) / canvasUnlink(CanvasLinkID)
// Command: linkCanvases(from:to:label:bidirectional:) / unlinkCanvases(CanvasLinkID)
```

- 校验：两端存在且不同、不可自连、同对同标签不重复、任一端归档拒绝。
- **事件记在 `from` 画布的事件流**；撤销/重做走 `from` 画布的 ChangeSet 栈（⌘Z 语义不变）；删边追加 `canvasUnlink` 到 `from` 流。
- 删画布：投影与 `state.apply(.canvasDelete)` 连带清两端关联，不另发事件。
- 投影 `canvas_links(id, from_id, to_id, label, bidirectional, created_at)`；旧事件流零连线照开。

### 3.3 共享标签弱关联

两张画布共享 ≥1 标签 → Graph 虚线；不建表、不写事件，读时由 `CanvasGraph.snapshot` 派生。

## 4. 图谱面（GraphPane）

Core 纯函数算图，UI 只画：

```swift
struct GraphNode { canvas; blockCount; tags; title; updatedAt; archived }
struct GraphEdge { from; to; id; kind: .explicit(CanvasLink) | .shared(tags: [String]) }
enum CanvasGraph {
  static func snapshot(store:, scope: GraphScope) -> GraphSnapshot   // GraphScope{tag?, titleQuery?, includeArchived}
  static func layout(_ snapshot:, pinned: [CanvasID: CGPoint]) -> [CanvasID: CGPoint]
}
```

- **节点**：每张非归档画布；显示标题（单行截断）+ `N 块 · M 关联`。
- **边**：实线 = `CanvasLink`（语义标签小字、双/单箭头）；虚线 = 共享标签（多标签合并为排序首个 + 「+N」，悬停/选中显字）；同对可同时有实线与虚线。
- **布局**：确定性力导向（无第三方库）：按 id 排序置圆，固定 200 轮 Fruchterman-Reingold（斥力+引力+向心+冷却）；最小节点间距 140，坐标限幅 1600，最小间距分离 40 轮无随机；`pinned` 节点受力不动（内存态，不落盘），「重新排布」清空。同输入必同输出。
- **缩放平移**：同 `CanvasPane`（`scaleEffect` + pan），进面自动 fit 一次。
- **交互**：点节点选中（描边高亮、邻边加粗、其余降透明度 0.25）+ 摘要卡（标题/块数/标签/关联数/最近编辑/「打开这张画布 →」）；双击节点或按钮打开；选中后「关联到…」→ `CanvasLinkSheet`（可搜索画布下拉 + 语义分段 + 双向）→ `linkCanvases`；边右键/选中 `Delete` → `unlinkCanvases`；错误走 `errorMessage`。顶部过滤：标签 chips（单选）+ 标题搜索框。
- **空态**：无画布 / 单节点提示 / 无边提示（共享标签或「关联到…」）。
- 画布内 `RelationLayer` 不改。

## 5. 搜索面（SearchPane）

- 左栏过滤框保留原语义（只筛画布列表），不与全局搜索合并。
- 顶部搜索框（自动聚焦，输入防抖 ~150ms）+ 范围（`全部（非归档）/含归档`）+ 标签筛选 chips（单选）。
- 结果列表（≤50）：画布标题 + 块标题/类型 + 两行片段高亮；点击 `jump`；`↑↓` 选行、`↩` 跳转、`Esc` 清空/退出。状态行「在 N 张画布中找到 M 条」；`.broken` 时显示重建入口与进度。
- **无结果**：固定文案「没有找到与「关键词」相关的内容」+ 可操作项（试试更短的词 / 去掉标签筛选 / 归档未参与）；无推荐、不调模型。空搜索框显示范围与索引状态说明。短词 LIKE 回退时状态行标「短词按字面匹配」。

```swift
struct BlockHit { canvas; block; title: String?; body: String; range: Range<Int>? }
struct SearchScope { includeArchived = false; tag: TagID?; canvas: CanvasID? }
enum SearchIndex { static let version = 1; prepare; rebuild; search(_:scope:limit:in:); isAvailable() }
```

- 搜索读投影不读事件流；`WorkspaceModel.refreshSearch()` 在 `revision`/scope 变化或防抖到点时调用；不缓存。
- 画布内 `⌘F` 保留逐块字符串匹配，不接 FTS。

## 6. 标签筛选、重命名与合并

- 左栏新增「标签」段（标签 + 画布数，`CanvasStore.tags()` 派生）；点标签过滤画布列表，再点取消（纯 UI 态）。
- 最小版命令：`renameTag(TagID, String)` / `mergeTags(from:into:)`，事件 `.tagRename` / `.tagMerge`；校验空名/重名/合并自身/不存在。
- 事件记在「首个使用该标签的画布（按 id）」流；合并为跨画布全局事件，撤销/重做触发整库重放（`CanvasStore.rebuildAll` / `Projection.rebuildAll`，全局标签事件按时间放最后），投影 `tagCreate` 用 `INSERT OR IGNORE`。
- UI：左栏标签胶囊右键「重命名… / 合并到…」，冲突走 `errorMessage`。

## 7. 责任划分

| 层 | 变化 |
|---|---|
| Core Entities/Event/CanvasCommand | `CanvasLink`、link/unlink 事件与命令；`renameTag/mergeTags` |
| Core CanvasState/CanvasStore | `canvasLinks` 表、新事件 apply、校验、删画布清关联、`rebuildAll` |
| Core Projection + SQLiteBox | `blocks_fts`、`search_meta`、`canvas_links`；增量同步/整画布与整库重建 |
| Core 新增 SearchIndex | `SearchTokenizer` bigram、查询、LIKE 回退、重建、可用性探测 |
| Core 新增 CanvasGraph（`Search/GraphModel.swift`） | `snapshot`、`layout` |
| WorkspaceModel | `mode`、`SearchScope`、结果/状态、重建、`jump`、图谱选中/拖拽/建删边 |
| 视图 | `GraphPane.swift`、`SearchPane.swift`、工具栏模式切换、左栏标签段、快捷键 |

## 8. 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P4.1 | `SearchIndex` + FTS 表与增量/重建 + `SearchTokenizer` | ✅ `f2f4b50` |
| P4.2 | 搜索状态 + 模式切换 + `SearchPane` + `jump` + `⌘⇧F` | ✅ `4cfd9ee` `ab1cce6` `040a04f` |
| P4.3 | `CanvasLink` 模型/事件/命令/投影 + 撤销/删画布清理 | ✅ `fccb280` |
| P4.4 | `CanvasGraph` + `GraphPane` + 建删边 + 摘要卡 + 标签过滤 + 左栏标签段 | ✅ `990d647` |
| P4.5 | 标签重命名/合并 + 菜单快捷键 + 文档同步 | ✅ |

## 9. 验收

**单测**（先造红再绿）：索引建/增量/撤销后重建；切词口径（bigram/单字/中英/大小写全半角/标点）；范围与无结果（排除归档、标签过滤、`limit` 截断）；显式关联（落 from 流、往返、重复/自连/归档拒绝、撤销/重做、删画布清边）；Graph 派生（多共享标签合一边、实+虚、scope 过滤）；布局（同输入逐点相等、20 节点无 NaN 有界、单节点/无边）；索引异常（版本旧重建、删表 `.broken` 可修）。单测 317 cases 全绿（`SearchIndexTests`、`CanvasLinkTests`、`GraphTests`、`TagEditTests`、`PersistenceTests`、`EventCodecTests` 等）。

**手测**：20 节点图谱可读与摘要卡；中文词命中+跳转居中；无结果文案；归档开关；三处标签筛选联动；图谱建/删边与 `⌘Z/⌘⇧Z`；索引损坏可恢复；切面往返保留状态且不触发写入；标签重命名/合并可撤销。

## 10. 风险与已拍板

| 项 | 处置/结论 |
|---|---|
| bigram 长词 AND 过严 | 换行/标点压成单分隔符不跨段切；拍板不做 OR 降级 |
| FTS5 不可用 | 启动探测 → `.broken` 降级并明说 |
| 索引与投影漂移 | 同事务写 + 版本校验 + 重建兜底 |
| 20+ 节点可读性 | 力导向 + 最小间距 + 选中降噪 + 标签过滤 |
| 跨画布关联语义 | 记 from 流，撤销按 from 画布；删画布清理 |
| 搜索卡顿 | 防抖 150ms + 50 条上限 + 查询下推 SQLite |
| 拍板结论 | 实线走 `CanvasLink` 事件；确定性力导向可钉住；bigram + 单字回退；只搜标题/标签/块正文；切换控件落工具栏；标签重命名/合并做最小版；`⌘F` 不接 FTS |

## 11. 落地记录（2026-12-15）

- 与设计差异：`GraphScope` 带 `titleQuery`；`GraphNode` 带 `title/updatedAt/archived`；`GraphEdge` 带 `from/to/id`。标签全局事件撤销触发整库重放；`tagCreate` 改 `INSERT OR IGNORE`。图谱建边用 `CanvasLinkSheet`；删边右键与 `Delete`；未加菜单快捷键（沿用 `⌃1/2/3`、`⌘⇧F`）。
- 走查口子（DEBUG）：`MANGOY_GRAPH_DEMO=1`（20 画布/8 标签/关联）、`MANGOY_MODE=graph`、`MANGOY_GRAPH_SELECT=1`。
- 已验证：Core 用例全绿；实机截图验证 20 节点排布、实/虚线、选中高亮与摘要卡、左栏标签段、模式切换。
- 未验：手测 #1 拖节点/建边、#2–#4 搜索 UI 点击、#5 筛选联动、#6 建删边+撤销脚本、#8 切面往返、#9 标签右键弹窗（Core 行为已单测覆盖；无辅助功能权限需手点）。
