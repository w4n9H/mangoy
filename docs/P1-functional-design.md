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
    var style: BlockStyle        // P1.7：外观（形状/底色/字号档/对齐），有默认值
}

/// P1.7 加的外观。**只影响绘制，不参与内容语义**——所以不用事件回放去"修"它，
/// 但也必须进事件流，否则换台机器打开就不是同一张画布了。
struct BlockStyle: Hashable, Codable {
    var shape: BlockShape        // .card 卡片（默认）/ .note 便签 / .quote 引述 / .pill 胶囊 / .code 代码
    var tint: BlockTint          // .plain（默认，跟系统）/ .sand / .sage / .rose / .sky / .violet / .graphite
    var fontScale: FontScale     // .small / .medium（默认）/ .large
    var align: BlockAlign        // .leading（默认）/ .center / .trailing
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
- **新增字段必须有默认值**（`style` 走 `decodeIfPresent ?? .default`）。硬编码合成 Codable 会让磁盘上已有的 JSONL 直接解不开——这不是迁移问题，是"打开旧画布就白屏"。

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
| `block.style` | `{id, style:{shape,tint,fontScale,align}}` | P1.7：外观整体覆盖（不是逐字段改，省得一条命令产出 4 条事件） |
| `block.z` | `{zs:[[id, z], …]}` | P1.7：前移/后移。**两块一起写一条事件**，否则一次操作要撤两次 |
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
blocks     (id TEXT PK, canvas_id, kind, x, y, w, h, text, source_id, group_id, z,
            shape, tint, font_scale, align)   -- P1.7 外观四列，默认值给老行兜底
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
| 右 · Agent 对话 | **300，可整体收起**（⌥⌘I / 画布右上角按钮） | P2a 改版后是窄化版对话区：`你`（气泡）+ `MangoY`（可折叠的思考 / 工具调用 + Markdown 正文）；按画布持久化历史，重开可回看。画布信息、选中、外观、标签已撤（外观进块 ⋯ 菜单）。`.ultraThinMaterial` 让画布透出来 |

导航：一级切换 `画布 / 图谱(禁用) / 搜索(禁用)`，禁用项带 tooltip "P4 开放"。**不做假页面**——点不动比假页面诚实。

### 7.2 画布

> 实现现状（P1.6）：空白拖 = 框选；**空格 + 拖** = 平移；滚轮平移，⌘滚轮以鼠标位置为锚缩放。

**画布是平铺的（2026-12-14 boss 定）**：视口底色 = 白板同色，四周不留灰边；白板边界平时不画线，只有块被拖到界边时才亮一次描边提示。"适应内容"按**块的包围盒**算（不是按整张 2400×1600 —— 那样 4 个块会被塞成 41% 的缩略图），所以首屏通常落在 70–100%，块文字可读、可直接编辑。**空画布直接 100%**（没有内容可适应；按整张画布 contain 会得到 33% + "预览态"，新画布一开就只读，很怪），画布中心对准视口中心。默认窗口 1285×781（boss 手调后量出来的值），最小 1100×720。

- **切画布 = 重新适应内容**（P1.7 走查挖出的坑）：`open()` 只把 `needsInitialFit` 置 true，
  而消费它的 `fitIfNeeded()` 只挂在 `onAppear` 与视口尺寸变化上 → 换画布后视口还停在上一张的
  pan 上，新画布的块全在视口外，画面一片白，"点了画布列表像没反应"。现在 `onChange(of: selectedCanvas)`
  直接 `fit()`（2026-12-14 boss 报"左侧画布列表选择不了"）。
- **`.position` 必须在手势链最后**（2026-12-14 boss 报"点空白无反应、加不了新块"）：`.position` 返回的
  视图**撑满父容器**，`.gesture`/`.onTapGesture` 挂在它后面时，命中区就是**整张画布**——点空白等于点那个块，
  画布自己的"双击加块"永远收不到事件。手势挂在前面、`.position` 留在末尾即可（`BlockCardView.body`）。
  顺带：双击空白按**点击处**加块（原来固定加在画布中心，与已有块重叠时也看着像"没反应"）。
- **`.clipped()` 只裁绘制，不裁命中测试**（P1.7 走查挖出的坑，2026-12-14 boss 报"整个左侧什么都点不了"）：
  画布板是 2400×1600 的 `Color.clear + .contentShape(Rectangle())`（空白拖=框选 / 双击加块都挂在它上面），
  外面一层 `.clipped()` 只把**画面**裁到视口，**命中区还是整块 2400×1600**，于是它铺满整个窗口，
  把它左边的 `LibraryPane` 的点击全吃掉（`HStack` 里更靠后的兄弟在命中顺序上更靠前）。
  键盘不受影响（⌘F/⌘C 照样好使），只有鼠标死 —— 看上去像"左栏坏了"。
  修法：在 `.clipped()` 后面补 `.contentShape(Rectangle())`，把命中区一并收回视口。
  60 行最小复现验证过：`.clipped()` 与 `.clipShape(Rectangle())` 都会漏，只有 `contentShape` 收得住。
  `BlockCardView` 的正文层同样补了 `contentShape(Rectangle())`（内容超出行高时会吃掉画布点击）。
- 缩放 25%–400%，`Cmd+0` 适应内容，`Cmd+1` 回 100% 并对准内容中心（否则 ⌘1 落在画布左上空白区，像内容丢了）；双指捏合 / 触控板；滚轮平移，`Cmd+滚轮` 缩放。
- 拖空白处 = 框选；空格 + 拖 = 平移。
- **边界**：块拖到界外时，超出部分被裁并吸附在界内（拖的过程中就受限，不做事后回弹）；整块不能拖出。画布边缘在拖拽期间显示 1px 提示描边。要更大就改画布尺寸（右栏"画布尺寸"）。
- **低缩放编辑**：缩放 < 60% 时块变只读预览，双击自动回 100% 并进入编辑。理由：小尺寸 text view 的光标定位不可用（见 P0 风险表）。

### 7.3 块

- 单击选中（手柄 + 选中描边）；Shift 点选加选；拖框多选。
  **P1.7 起文字块只有左右两个手柄**：高度由内容量出来（§7.8），拉高会被下一次量高弹回去，
  那种"拉不动"比没有手柄更难受；分组块没有内容，仍是 8 个手柄。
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


### 7.8 文字展示块（P1.7 专项）

**问题**（2026-12-14 boss 反馈）：
1. 块是**定死 320×180**，一句话也占那么大一块，大片留白既占地方又不好看；
2. 只有一种**白底圆角矩形**，画布上十个块长一个样，扫一眼分不出"这是结论还是引用还是代码"；
3. 正文是**纯文本**，`#` `-` `*` 全按字面显示，公式更没法看。

**实现状态：✅ 已实现（2026-12-14）**

**四条改动（都只加不改）**

| # | 改动 | 判据 |
|---|---|---|
| 1 | **内容自适应高度** | 新增块按"一行文字 + 内边距"起（minH 44 起）；编辑结束测一次实际高度，变化 > 2pt 才发一条 `setFrames`。宽度仍由用户拖（自动宽度会在调字号/换行时来回抖，不值） |
| 2 | **形状 + 底色 + 字号档 + 对齐** | `BlockStyle`（§4）。形状 5 种：卡片 / 便签（左侧色条 + 微斜角）/ 引述（左侧竖线 + 斜体）/ 胶囊（圆角 22，适合短标签）/ 代码（深底等宽）。底色 7 种柔和色，全部走**语义色**、随浅深色自动反转，不写死 hex。字号档 S/M/L 与画布 zoom 相乘，彼此独立 |
| 3 | **Markdown 渲染** | 块内双击 → 源码；失焦 → 渲染。块级：`#`…`######`、`-`/`*`/`+` 无序、`1.` 有序、`>` 引用、三反引号代码块、`---` 分割线、段落。行内：`**粗**`、`*斜*`、`` `code` ``、`~~删除~~`、`[文字](url)`（P1 只渲染样式，点击不跳转——跳转要处理"打开外部链接"这个对外动作） |
| 4 | **公式先认不渲染** | `$…$` / `$$…$$` 识别为独立节点，等宽 + 淡底原样显示，右上角标 `TeX`。**真渲染要引 SwiftMath 之类的依赖**，与"`MangoYCore` 零外部依赖"冲突，等 boss 点头再做（不点头就不做，别偷偷引） |

**顺手加的几条（都是 P1.7 之内，不加新阶段）**
- **长文折叠**：渲染超过 12 行时折起，底部一行"展开 · 还有 N 行"。折叠是视图态，不进数据。
- **块内排版**：行距 1.35、段间距 0.6em、标题按档缩进；这几项写死，不做可调（可调就是设计器了，P1 不碰）。
- **复制块正文**：选中单块 `⌘C` 复制纯文本（多选时按画布顺序拼接）。只有文本，不做富文本剪贴板（那会导致粘贴进来的东西带一堆外部样式）。
- **z 顺序**：块菜单加"前移 / 后移"，`z` 已是模型字段，命令 `.setZ` 补齐。
- **颜色只在检查器改**，块上不挂取色器：块上已经有一个 `⋯`，再堆一排色点就把画布变成工具栏了。

**实现时定下的几处细节（都与上面的契约不冲突，但先说清）**
- **段落内换行是硬换行**（解析成 `.softBreak`，渲染成换行），不按 CommonMark 折成空格：手写块里的换行是意图，中文段落靠空格合并只会更难读。
- **任务清单 `- [ ]` / `- [x]` 也认**（列表项带 `checked`）：这块画布是用来整理信息的，待办比表格常用得多，代价只有一个可选字段。
- **便签不做倾斜**：改成「左侧色条 + 右上折角」。视觉倾斜会让选框、手柄、命中区和块本体错位，手感比好看重要。
- **折叠条占位**（正文区在上、条在下），不是浮在文字上的浮层：浮层会把被切掉的半行露在条底下。
- **⌘C 复制的是块的 Markdown 源码**，不是渲染后的纯文字——贴回另一个块还能原样渲染，也不丢列表/公式结构。
- **双击进编辑要自己抢焦点**（2026-12-14 boss 报"双击后不能编辑"）：SwiftUI 的 `TextEditor` 不会自动成为
  第一响应者 → 双击后只有个蓝框、打字一个字符都进不去（`AXFocused=0`）。用 `@FocusState` + 下一 runloop 置 true。
  **"出生即编辑"的块**（双击空白新建、⇧⌘T）不会触发 `onChange(of: isEditing)`，还要在 `onAppear` 补一次聚焦，
  否则 Esc 不生效、⌘Z 又被 `editingBlock != nil` 挡住（撤销菜单项禁用），看着像整个应用卡死。
- **pasteboard / 删除菜单项会抢文本编辑的键**：菜单快捷键匹配**先于**第一响应者，且"禁用的菜单项"**不会**
  把键落回 `NSTextView`（实测 ⌘A 不选中、⌘C 不写剪贴板）。所以 ⌘A/⌘C/⌘X/⌘V 一律走 `routeEdit`：
  编辑中把 selector 转发给第一响应者，否则跑画布动作；`删除选中块` 在编辑时直接 disable（否则打字按退格会把块删掉，实测踩过）。
- 代码形状**强制深底等宽**，不受底色影响（那是它的语义）。
- 走查期留了两个 DEBUG 环境变量口子：`MANGOY_DEBUG_SELECT=1`（启动即选中首块，用来看检查器）、`MANGOY_DEBUG_DARK=1`（强制深色）。合成鼠标事件本身是可用的；早期"点窗口没反应"的两个真因是画布板吃掉命中（§7.2）和窗口被最小化，不是注入限制。

**不做**
- 真公式渲染（依赖，见上）、图片、表格、脚注、HTML 内嵌、自定义字体、块级拖拽重排（自动布局）、主题编辑器。
- Markdown 的"所见即所得编辑"：编辑时就是**纯源码**，`TextEditor` 原样。理由是块内自绘富文本编辑器等于自己写一个 NSTextView，P1 的收益配不上这个风险。

**验收（手感项，必须人眼过）**
1. 打一句"结论"，块高度缩到一行；再贴 5 段，块长高到装得下，不留大片白。
2. 五个形状 + 七个底色各切一次，浅深色模式下都看得清（深色不出现"白底黑字刺眼"）。
3. `# 标题`、`- 三项`、`**粗**`、`` `code` ``、围栏代码块各显示一次；公式 `$E=mc^2$` 显示为等宽占位并带 `TeX` 标。
4. 超长文折叠能展开/收起，折叠状态不写进事件流（重开画布恢复默认展开）。
5. 改样式后 `⌘Z` 一步回退（一条 `block.style` = 一条 ChangeSet）。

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
| **P1.7** | 文字展示块专项（§7.8） ✅ 已实现（2026-12-14）：`BlockStyle`（形状/底色/字号档/对齐）进事件流与投影（老库 ALTER 补列、老 JSONL `decodeIfPresent` 兜底）· 手写 Markdown 解析（块级 8 类含任务清单、行内 7 类含公式，永不抛错）· 内容自适应高度（量一次、差 >2pt 才写一条 setFrames）· 12 行折叠（视图态，不落盘）· 检查器外观面板 · z 前后移 · ⌘C 复制源码。**坑两处**：① 合成 Codable 要求 `style` 键存在 → 老事件流直接解不开（"打开旧画布白屏"），改手写 `decodeIfPresent` + 反例验证；② 折叠阈值按"字号×1.45"估会漏算段间距，实际只有 8 行就折了，改 1.85。 | 内容自适应高度 · 5 形状 × 7 底色 × 3 字号档 × 3 对齐 · Markdown 渲染（块级 7 类 / 行内 5 类）· 公式识别为等宽占位（真渲染待依赖点头） · 长文折叠 · ⌘C 复制正文 · z 前移后移 | 手测 5 项见 §7.8 末；`MangoYCore` 仍零外部依赖 |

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
| **P1.4 交互未人手按过** | 走查只覆盖了静态渲染（箭头方向、标签胶囊、库条目、右栏计数）。**拖拽连线、右键菜单、重命名/删除弹窗未按过**。早期把"点 mangoy 窗口没反应"判成注入限制是错的：真因是画布板命中区溢出（§7.2）与窗口被最小化；修好后左栏点击、右栏切换、搜索输入均已用合成点击实测通过。剩下的弹窗与连线仍需人眼过 |
| **拖拽类交互仍未真机验过** | 合成鼠标事件能被 tap/键盘/滚轮识别（左栏按钮已点响、滚轮能滚画布、⌘A/⌘C/⌘V/⌘F 已实测），但 **`leftMouseDragged` 不被 SwiftUI 的 `DragGesture` 接受**（拖块不动、框选不出框、拉线不出预览）。**框选、拖块、缩放手柄、拉关系四条需要人手过** |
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
