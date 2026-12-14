# MangoY 功能设计文档（P1：地基 · 画布能被人独立建、改、存、还原）

> 状态：草案 v1 · 2026-12-14
> 前置：`docs/P0-functional-design.md` 决策 D1–D8 定稿；本阶段**不接任何 Agent**。
> 通过后进入 P2（三种入口接 Agent）。本阶段一切设计以 P0 的 D2（人机同一套语义）为准绳——**Agent 不在场，但 Agent 的接口就位**。

---

## 1. 目标与验收（一句话）

**用户不调用任何 Agent，从空状态手工做出一张有块、有关系、有标签的有限画布，关掉 App 再打开，一切原样回来；每一步都可整组撤销。**

必须同时成立的三条：
1. 关 App / `kill -9` / 断电（模拟）后重开，最后一批已落盘的 ChangeSet 之后的内容缺，之前的一条不少。
2. 撤销的粒度是"一次操作组"（拖 3 个块一次 = 一步撤掉），不是逐块。
3. 块拖到画布边界外不可能成功——吸附在界内，且不出现"拖动时跑出去、松手才弹回来"的跳变。

---

## 2. 范围

**做**
- 三栏工作台外壳（画布库 / 画布 / 右栏占位）
- 有限画布：缩放、平移、边界、块增删改移缩、编组
- 块类型：文本、网页摘要、文档摘要、分组（只有文本类真正可编辑，另三类是"带来源的文本"，P2 才由 Agent 填充）
- 来源对象（`Source`）：手工登记 URL / 文件路径 / 无来源；块可挂一个来源
- 关系：单向 / 双向 + 语义标签（支持 / 引用 / 对比 / 延伸）
- 标签 + 画布打标签
- 画布库：新建、重命名、复制、归档、删除（带确认 + 恢复路径）、按标题搜索
- 持久化：JSONL 事件流（真相）+ SQLite 投影（可重建）+ 崩溃恢复
- 撤销：整组撤销 / 重做，每画布 50 组环形

**不做（明确挡住，别偷偷加）**
- 任何 Agent、任何联网、任何生成能力（按钮存在但标注"P2 开放"且禁用）
- Graph 视图、全局检索、RAG、端口服务（P4–P6）
- 富文本（加粗/图片/链接预览）、块内 Markdown 渲染（P2 起，等 Agent 产出真实内容再定）
- 多窗口、多 tab、拖拽导入外部文件（P2 的 Markdown 入口再做）
- 无限画布、自动布局、模板

---

## 3. 工程骨架

```
mangoy.xcodeproj                 App target：Views / AppDelegate / 生命周期
MangoYCore/                      Package.swift (platforms: .macOS(.v14))
  Sources/MangoYCore/
    Model/      Canvas.swift Block.swift Relation.swift Tag.swift Source.swift Frame.swift
    Command/    CanvasCommand.swift ChangeSet.swift
    Store/      CanvasStore.swift (@MainActor final class) · CanvasState.swift
    Journal/    EventLog.swift (JSONL 追加/读取/重放) · Event.swift
    Projection/ Projection.swift (SQLite 投影 + 重建) · SQLiteBox.swift (~150 行薄封装)
  Tests/MangoYCoreTests/
scripts/gate.sh
```

**依赖立场**：`MangoYCore` 零外部依赖；SQLite 直接用系统 `libsqlite3`（`import SQLite3`），自写薄封装，**不引 GRDB/SQLite.swift**（沿用 mangox 的判据：SPM 依赖会破坏零配置编译）。
**MangoYCore 不许 import SwiftUI / AppKit**（D2/D6）。测试因此在无 GUI 环境可跑。

---

## 4. 数据模型（P1 定稿，后续阶段只许加不许改语义）

```swift
struct CanvasID: Hashable { let raw: UUID }
struct Canvas {
    let id: CanvasID
    var title: String
    var size: CGSize              // 默认 2400×1600，限 1024×768…4096×3072
    var createdAt: Date
    var updatedAt: Date
    var archived: Bool
}

enum BlockKind: String { case text, webSummary, docSummary, group }

struct Block {
    let id: UUID
    var canvasID: CanvasID
    var kind: BlockKind
    var frame: CGRect            // 画布坐标系，pt；必须完整落在 [0,size] 内
    var text: String             // ≤ 16_000 chars（超出截断并入原文存储，见 §5.3）
    var sourceID: UUID?          // 通常 webSummary/docSummary 必有，text 可无
    var groupID: UUID?           // 指向 kind == .group 的块
    var z: Int
}

enum SourceKind: String { case web, file, manual }
struct Source {
    let id: UUID
    var kind: SourceKind
    var title: String
    var url: String?             // web
    var path: String?            // file
    var capturedAt: Date         // 必须显示：用户要能判断"这是什么时候的"
}

enum RelationLabel: String { case supports, cites, contrasts, extends } // 支持/引用/对比/延伸
struct Relation {
    let id: UUID
    var canvasID: CanvasID
    var from: UUID               // BlockID
    var to: UUID
    var label: RelationLabel
    var bidirectional: Bool
}

struct Tag { let id: UUID; var name: String }   // canvas ↔ tag 多对多
```

**约束（在 `CanvasCommand` 校验，不靠 UI 拦）**
- `frame` 全量在 `[0,0,size]` 内；`minW = 120`、`minH = 44`。
- 块 < 200；达到 180 起 UI 提示，200 硬拒（返回 `CommandError.blockLimit`）。
- 关系两端同画布、不重复（同 from/to/label 只一条）；`from != to`。
- 删块 → 连带删其关系；删分组 → 子块 `groupID = nil`（**不删子块**，避免"主人不知道丢了什么"）。

---

## 5. 命令、事件与撤销（D1/D2 的落地）

### 5.1 唯一入口

```swift
enum CanvasCommand {
    case createCanvas(title: String, size: CGSize)
    case renameCanvas(String), resizeCanvas(CGSize), archiveCanvas(Bool), deleteCanvas
    case addBlock(kind: BlockKind, frame: CGRect, text: String, source: Source?)
    case updateBlockText(id: UUID, text: String)
    case setFrames([(UUID, CGRect)])          // 批量移动/缩放 → 一次 ChangeSet
    case deleteBlocks([UUID])
    case setGroup(blocks: [UUID], groupID: UUID?)
    case groupBlocks([BlockID])               // 框住所选建组+归组，一个 ChangeSet（⌘G 一次撤销）
    case addRelation(from: UUID, to: UUID, label: RelationLabel, bidirectional: Bool)
    case deleteRelation(UUID)
    case setCanvasTags(CanvasID, [String])     // 覆盖式；传名字，同名标签全局复用
    case renameBlockTitle(BlockID, String?)    // webSummary/docSummary 的标题行
}
```

UI 只发命令；`CanvasStore`（@MainActor final class）校验 → 生成 `ChangeSet` → 追加事件 → 折叠进内存状态 → 通知投影。

> 为什么不是 actor：状态要被 SwiftUI 直接读来渲染，actor 会把每次读都变成 async 跳转。单窗口 App 的写入本来就在主线程，`@MainActor` 已经给足保证；撤销时的重建也用同步代码，省掉一层 async 传染。

```swift
struct ChangeSet {
    let id: UUID
    let canvasID: CanvasID
    let origin: Origin          // .human | .agent(sessionID:) ← P2 只加不改
    let intent: String?         // 人没填就 nil；Agent 必填（右栏显示用）
    let events: [Event]
    let ts: Date
}
```

### 5.2 事件（JSONL 一行一个）

```jsonc
{"seq":42,"ts":"2026-12-14T10:02:11.312Z","cs":"7A1E…","origin":"human",
 "op":"setFrames","payload":{"blocks":[["B1",[100,200,320,180]],["B2",[500,200,280,160]]]}}
```

| op | payload | 说明 |
|---|---|---|
| `canvas.create` / `rename` / `resize` / `archive` / `delete` | 字段 | `delete` 是软删（归档），硬删要第二命令 `canvas.purge` |
| `block.add` | 完整 Block + Source（可选内联） | Source 同时进 sources |
| `block.text` | `{id, text}` | |
| `block.frames` | `{blocks:[[id,x,y,w,h]]}` | 批量 |
| `block.delete` | `{ids:[…]}` | 连带关系在投影层处理 |
| `block.group` | `{ids, groupID?}` | |
| `relation.add` / `relation.delete` | 字段 / `{id}` | |
| `tags.set` | `{ids:[tagId]}` | |
| `undo` / `redo` | `{target:"<csId>"}` | **撤销也是一条事件**，不是删行 |

**append-only 硬约束**：JSONL 永不改写、永不删行。撤销 = 追加一条 `undo` 事件指向目标 ChangeSet，重放时按"末态覆盖"规则算出状态：某 ChangeSet 被 `undo` 且未被后续 `redo` → 其效果跳过。这样"整组撤销"和"崩溃恢复"是同一套逻辑，也能事后审"到底撤了什么"。

路径：`~/.mangoy/canvases/<canvasID>/events.jsonl`。

### 5.3 大文本

块 `text` > 16k → 截断进库，全文落 `~/.mangoy/canvases/<id>/blobs/<blockID>.txt`，块上标"已截断 · 查看全文"。P1 手写块基本触不到，但模型先留位，免得 P2 灌网页正文时改结构。

> P1.5 实现现状：**blob 还没做**。`Block.clampText` 只做截断，投影把截断后的文本原样存进 `blocks.text`。原因是"查看全文"要有 UI（弹出面板/独立窗口），P1 手写块触不到 16k，现在做就是猜。P2 灌网页正文前必须补上，否则前端原文会静默丢——已写进 §10。

### 5.4 撤销

- 粒度 = ChangeSet；`UndoStack` 每画布保留最近 **50** 组（内存环形，落盘靠 JSONL 重放）。
- 一次拖 3 块 = 一个 ChangeSet（UI 松手才提交，不是每帧）。
- 撤销本身也进事件流（§5.2），所以"撤销后重启"结果一致。
- 重做仅在同一会话内有效（重启后清空），立场：**多天之后的重做没有意义，留着只会误触**。

---

## 6. SQLite 投影

`~/.mangoy/mangoy.db`，WAL：

```sql
canvases   (id TEXT PK, title, w, h, created_at, updated_at, archived, last_seq INT)
blocks     (id TEXT PK, canvas_id, kind, x, y, w, h, text, source_id, group_id, z)
sources    (id TEXT PK, kind, title, url, path, captured_at)
relations  (id TEXT PK, canvas_id, from_id, to_id, label, bidirectional)
tags       (id TEXT PK, name UNIQUE)
canvas_tags(canvas_id, tag_id, PRIMARY KEY(canvas_id, tag_id))
app_state  (key TEXT PK, value TEXT)      -- 最近打开画布、窗口尺寸、缩放
```

**启动一致性检查（必做，每画布）**
1. `last_seq` == JSONL 末行 `seq` → 直接用投影。
2. `last_seq` < 末行 `seq` → 重放差额事件覆盖该画布（事务内）。
3. JSONL 存在但 SQLite 无该画布 → 全量重放。
4. **SQLite 有、JSONL 无/为空** → 用投影反向生成 JSONL（每条块/关系写成 `recovered` 事件），记 `app_state` 里 `recoveredCanvases` 并在 UI 提示一次"这张画布从索引恢复"。**绝不静默丢数据。**

重建幂等：所有 op 都是 upsert，重放同一批事件结果不变（单测必覆盖）。

---

## 7. 交互规格

### 7.1 三栏

| 区域 | 宽度 | 内容 |
|---|---|---|
| 左 · 画布库 | 240（可拖 200–320） | 搜索框（标题）、`+ 新建画布`、最近编辑列表（标题 · 相对时间 · 块数）、归档入口、标签区 |
| 中 · 画布 | 自适应 | 画布容器 + 右下角缩放控件（当前 % / 适应内容 / 100%）+ 左下角"块数 12/200" |
| 右 · 检查器 | **248，可整体收起**（⌥⌘I / 画布右上角按钮） | 画布信息、选中、标签；Agent 区**默认折叠成一行**，`.ultraThinMaterial` 让画布透出来（2026-12-14 boss 反馈：右栏原 300 太宽、Agent 位占版面） |

导航：一级切换 `画布 / 图谱(禁用) / 搜索(禁用)`，禁用项带 tooltip "P4 开放"。**不做假页面**——点不动比假页面诚实。

### 7.2 画布

> 实现现状（P1.6）：空白拖 = 框选；**空格 + 拖** = 平移；滚轮平移，⌘滚轮以鼠标位置为锚缩放。

**画布是平铺的（2026-12-14 boss 定）**：视口底色 = 白板同色，四周不留灰边；白板边界平时不画线，只有块被拖到界边时才亮一次描边提示。"适应内容"按**块的包围盒**算（不是按整张 2400×1600 —— 那样 4 个块会被塞成 41% 的缩略图），所以首屏通常落在 70–100%，块文字可读、可直接编辑。**空画布直接 100%**（没有内容可适应；按整张画布 contain 会得到 33% + "预览态"，新画布一开就只读，很怪），画布中心对准视口中心。默认窗口 1285×781（boss 手调后量出来的值），最小 1100×720。

- 缩放 25%–400%，`Cmd+0` 适应内容，`Cmd+1` 回 100% 并对准内容中心（否则 ⌘1 落在画布左上空白区，像内容丢了）；双指捏合 / 触控板；滚轮平移，`Cmd+滚轮` 缩放。
- 拖空白处 = 框选；空格 + 拖 = 平移。
- **边界**：块拖到界外时，超出部分被裁并吸附在界内（拖的过程中就受限，不做事后回弹）；整块不能拖出。画布边缘在拖拽期间显示 1px 提示描边。要更大就改画布尺寸（右栏"画布尺寸"）。
- **低缩放编辑**：缩放 < 60% 时块变只读预览，双击自动回 100% 并进入编辑。理由：小尺寸 text view 的光标定位不可用（见 P0 风险表）。

### 7.3 块

- 单击选中（8 手柄 + 选中描边）；Shift 点选加选；拖框多选。
- 双击进编辑（文本框内原生光标/选区/输入法/右键菜单全用系统能力，不自己画）。
- 拖动 4px 内视为点击（防误拖）。
- `Cmd+G` 编组（自动在所选块外框生成 `group` 块，子块移动时整组跟动）；`Cmd+Shift+G` 解组。
- `Delete` 删块（可 `Cmd+Z` 撤回，**不弹确认**——已有撤销就不该拿弹窗换手速）；分组删除连带子块解组。
- 新增块：画布双击空白 = 建文本块；顶部工具条 `+` 给 4 类块。
- 块右上角：`⋯` 菜单（来源 / 移到未分组 / 删除）。

### 7.4 关系

- 悬停块右侧出现连接点，拖到目标块 → 松手弹标签选择（支持/引用/对比/延伸）+ "双向"开关（默认单向）。
- 线为直线（P1 不做曲线、不做自动避让），中点显示标签胶囊，点击选中线，`Delete` 删除。
- 双向用两端箭头区分；虚线留给 P4 的"共享标签"，P1 不出现虚线。

### 7.5 标签与库

- 画布右上角标签条：已有标签胶囊 + "＋"选择器（可新建）。
- 左栏标签区点击 = 过滤画布列表（P1 只过滤，Graph 在 P4）。
- 删除画布：确认弹窗给两个动作——"移到归档（可恢复）" / "永久删除"，永久删除要二次确认并显示块数。归档的画布在"归档"分组里可恢复。

### 7.6 快捷键（P1 全部可用）

`Cmd+N` 新画布 · `Cmd+Z` / `Cmd+Shift+Z` 撤销/重做 · `Cmd+A` 全选块 · `Cmd+G` / `Cmd+Shift+G` 编组/解组 · `Delete` 删选中 · `Cmd+0` / `Cmd+1` 适应/100% · `Cmd+F` 画布内查找（P1 只查标题与文本，命中画布内滚动定位） · `Esc` 退出编辑/取消选择

### 7.7 空态

新画布显示三个入口卡：**"粘贴网页 URL""选择 Markdown""输入研究主题"**——全部置灰并标注 `P2 开放`；下方一行："也可以直接双击画布，手动加一个块"。**不放假按钮、不假装能跑。**

---

## 8. 分步计划（每步独立可验，门禁全绿再进下一步）

| 步骤 | 内容 | 独立验收 |
|---|---|---|
| **P1.1** | Xcode 工程 + `MangoYCore` 空包 + `scripts/gate.sh` + 一条必然失败的占位断言 | `gate.sh` 能跑、能红、还原后能绿（先造反例） |
| **P1.2** | 数据模型（data model，§4 的 struct；**不是 LLM 模型**，本阶段零网络零 Agent）+ `CanvasCommand` 校验 + `ChangeSet` + 内存 `CanvasStore` + 事件 encode/decode | `swift test`：边界/上限/关系去重/分组解组的正反用例各一条；事件编解码往返一致 |
| **P1.3** | 三栏壳 + 有限画布渲染 + 块增删改移缩 + 缩放平移 + 边界 + 编组 ✅ 已实现（2026-12-14）：三栏（240 / 自适应 / 300）+ 8 手柄缩放 + 双击原地编辑 + 「<60% 只读预览」+ 捏合缩放 + ⌘0/⌘1 + `groupBlocks` 复合命令（⌘G 一次撤销）+ 默认打开最近画布并自动适应内容。**框选（marquee）与滚轮缩放未做**，挪到 P1.6 | 手测：拖 3 块不越界、60% 以下只读、`Cmd+Z` 一次撤掉整组 |
| **P1.4** | 关系 + 标签 + 画布库（新建/重命名/复制/归档/删除/标题搜索） ✅ 已实现（2026-12-14）：悬停右边缘连接点拖拽建关系（虚线预览 → 松手弹 4 选项语义标签 + 双向勾选）、`RelationLayer` 画线与箭头、标签胶囊可点选/右键删、画布标签 popover 编辑、库搜索（标题 + 标签名）、重命名 alert、复制一份、归档/恢复、永久删除确认（文案带块数）、`⌘D` 复制画布。**走查修两处**：① 线端点裁到块边框外，否则箭头画在块中心被块整块盖住、单向/双向看不出区别；② 库的相对时间改用中文短格式（系统 `RelativeDateTimeFormatter` 会输出 `in 0 sec.`） | 手测：建关系双向/单向显示正确（箭头方向已核）；复制画布内容独立（改一个不影响另一个，`DuplicateTests` 覆盖） |
| **P1.5** | JSONL 写入与重放 + SQLite 投影 + 启动一致性检查 + 崩溃恢复 ✅ 已实现（2026-12-14）：`EventLog`（O_APPEND 整批一次 write；**末尾没换行就先补一个**，否则崩溃的半行会把后一条事件一起带坏）· `SQLiteBox`（libsqlite3 薄封装）· `Projection`（七张表 + WAL；撤销走整画布 rebuild 而不是增量）· `CanvasStore.open()` 按 §6 四条路径启动。**真机验过两条**：① 演示数据落 `~/.mangoy` → 进程异常退出 → 重开：4 块 / 2 关系 / 2 标签 / 74% 缩放原样回来；② 删掉 `events.jsonl` → 重开：内容从库恢复、事件流被写回、弹窗明说"事件流缺失，已从索引恢复"。数据目录可用 `MANGOY_HOME` 覆盖 | `kill -9` 后重开不丢已落盘内容；删 JSONL 能从库恢复并提示；`last_seq` 落后自动重放（三条路径各验一次；后两条单测覆盖：`PersistenceTests` 7 例，含"半行截断只丢那一条") |
| **P1.6** | 快捷键、缩放下限编辑态、块数提示、空态、错误文案收口 ✅ 已实现（2026-12-14）：框选 marquee（空白拖=框选、空格+拖=平移）· 滚轮平移 / ⌘滚轮以鼠标为锚缩放 · `⌘A` 全选 · `⌘F` 画布内查找（标题+正文子串、上下切换、命中居中）· `⌘N` 新建画布 · 块右上角 `⋯`（来源 P2 灰 / 移到未分组 / 删除）· 空画布引导卡 · 块数 180 一次性提示 · `Notice` 中文化 + 底部 3 秒 toast。**走查挖出的两个真 bug**：① 画布空白处的点击/拖拽**全都被吃掉**——`RelationLayer` 的 `Canvas` 和白色底 `Rectangle` 参与命中测试，框选/双击加块/平移三个手势一个都收不到（改为 `allowsHitTesting(false)` + 手势移到 ZStack 内的透明层）；② `⌘A`/`⌘N` 被系统「Select All」「New」抢占，必须 `CommandGroup(replacing: .pasteboard / .newItem)` 整组替换。 | 手测清单 10 项：**能自动验的已验**（新建/⌘A/⌘F/滚轮/空态），拖拽类 4 项见 §10 |

**关键纪律**：P1.3 起视图直接读 `CanvasStore` 派生状态。**任何 `@State` 里出现块的坐标/文本 = 犯规**，写进自审清单——这是 P2 接入 Agent 时不返工的唯一保险。

---

## 9. 门禁与手测清单

`scripts/gate.sh` 三步：
1. `swift test --package-path MangoYCore`（纯逻辑）
2. `xcodebuild -scheme mangoy -configuration Debug build`（零 error，warning 逐条看）
3. 打印手测清单（人工过，不自动跑）

**手测清单（10 项，缺一不算过）**
1. 新建画布 → 3 个文本块 → 2 条关系 → 2 个标签 → 关 App → 重开：块位置/尺寸/文本/关系/标签/缩放全对。
2. 拖 3 个块一次 → `Cmd+Z` 一步全回原位 → `Cmd+Shift+Z` 一步全回。
3. 块拖到右边界 → 拖不出，贴在界内；松手无回弹。
4. 缩放 40% → 双击块 → 自动 100% 且光标在点击处附近。
5. 中文输入法在块内连续输入、退格、撤销（系统级 undo 不抢 `Cmd+Z` 全局快捷键——块内编辑时 `Cmd+Z` 归文本框）。
6. 画布 195 块时出现提示；第 201 个块被拒并说明原因。
7. 删分组 → 子块变成独立块（不消失）。
8. 删画布 → 归档 → 从归档恢复 → 内容完整。
9. 活动监视器 `kill -9` → 重开：最后一次已落盘 ChangeSet 之前全在。
10. 手动删掉某个 `events.jsonl` → 重开：该画布从索引恢复并给出一次提示，不丢块。

**反例要求**：§9.1 的每条断言在写的时候就配一次"改坏→确认红"。特别是第 10 项——它守的是"数据自愈不变成数据静默丢失"，只验正例等于没验。

---

## 10. 已知风险 / 明确留待后置

| 项 | 判断 |
|---|---|
| **P1.4 交互未人手按过** | 走查只覆盖了静态渲染（箭头方向、标签胶囊、库条目、右栏计数）。**拖拽连线、右键菜单、重命名/删除弹窗、搜索输入未按过**——本轮环境合成不出 UI 事件：CGEvent 能点开系统菜单，点 mangoy 窗口却不响应（`AXIsProcessTrusted()` 为 true，无 Secure Input，单实例单窗口）。判定为注入限制，不是 App 缺陷；需要人眼过一遍 |
| **拖拽类交互仍未真机验过** | 合成鼠标事件能被 tap/键盘/滚轮识别，但 **`leftMouseDragged` 不被 SwiftUI 的 `DragGesture` 接受**（拖块不动、框选不出框、拉线不出预览）。判定为注入限制：同一支探针能把左栏按钮点响、能把滚轮滚动画布、能触发 ⌘A/⌘F。**框选、拖块、缩放手柄、拉关系四条需要人手过** |
| **16k 以上的正文会被静默截断** | `blobs/` 全文落盘未做（§5.3）。P1 手写碰不到，**P2 灌网页正文前必须先补**，否则用户以为存了、实际丢了 |
| 关系线是直线 | 不做曲线/避让/自环处理；两框间距 < 34pt 时标签胶囊沿法线偏移，避免吃掉两端箭头 |
| 画布内 `⌘F` 查找 | P1 未做（PRD 的 7.6 列了），挪 P1.6 与快捷键收口一起 |
| 缩放手势下 text view 光标精度 | 最大的手感风险；已用"<60% 只读"规避，若 60–100% 仍不准，降到"编辑时画布锁 100%"（更丑但确定可用） |
| 200 块渲染帧率 | P1 末实测一次（清单第 6 项只验上限逻辑，不验帧率）；<30fps 才启用"视口外快照" |
| 中文 `Cmd+F` 画布内查找 | 先做纯子串匹配；分词/模糊留 P4 与 FTS5 一起 |
| 块内富文本、链接可点 | P2 等 Agent 产出真实内容再决定，现在做就是猜 |
| 缩放手柄的 1px 精度 / Retina 对齐 | 走查时看，必要时手柄加 2pt 命中区 |
| Memory 泄漏（视图重绘时创建 text view） | 用 `LazyVStack` + 视口裁剪，关闭远程块；Instruments 在 P1.6 扫一次 |

**未核实**：本机 Xcode 16.2 + macOS 26 SDK 下 `xcodebuild -scheme` 是否需要先手建 scheme 文件；`swift test` 首次运行会拉 XCTest 运行时（离线是否可用待实测）。
