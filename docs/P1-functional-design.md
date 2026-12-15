# MangoY 功能设计文档 · P1（地基：画布独立可用）

> 状态：已完成（2026-12-14）。前置决策见 `P0`（D1–D8）；本阶段不接 Agent。

## 1. 目标与验收

用户不调用 Agent，从空状态手工做出有块、有关系、有标签的有限画布；关掉重开一切原样回来；每一步可整组撤销。

必须同时成立：
1. 关 App / `kill -9` / 断电后重开：已落盘的 ChangeSet 之前一条不少。
2. 撤销粒度 = 一次操作组（拖 3 块 = 一步撤掉）。
3. 块不能拖出画布边界，拖拽过程中即受限，无“松手回弹”。

## 2. 范围

**做**：三栏工作台（库 / 画布 / 右栏）；有限画布缩放平移、块增删改移缩、编组；块类型 text / webSummary / docSummary / group（后三类为带来源文本，P2 由 Agent 填充）；Source 对象；单向/双向关系 + 语义标签（支持/引用/对比/延伸）；标签与画布打标签；画布库（新建/重命名/复制/归档/删除/标题搜索）；JSONL 事件流 + SQLite 投影 + 崩溃恢复；每画布 50 组撤销/重做。

**不做**：任何 Agent / 联网 / 生成；Graph / 全局检索 / RAG / 端口服务（P4–P5）；富文本、图片、表格、真公式渲染；多窗口、无限画布、自动布局。

## 3. 工程骨架

```
mangoy.xcodeproj          App target（SwiftUI）
MangoYCore/               SPM，macOS 14+
  Sources/MangoYCore/     Model · Command · Store(@MainActor CanvasStore) · Journal(EventLog/Event) · Projection(SQLite)
  Tests/MangoYCoreTests/
scripts/gate.sh
```

- `MangoYCore` 零外部依赖；SQLite 直连系统 `libsqlite3`，不引 GRDB / SQLite.swift。
- `MangoYCore` 禁止 import SwiftUI / AppKit，保证无 GUI 环境可测。

## 4. 数据模型（后续只加不改语义）

```swift
struct Canvas { id, title, size(CGSize, 默认 2400×1600, 限 1024×768…4096×3072), createdAt, updatedAt, archived }
enum BlockKind { text, webSummary, docSummary, group }
struct Block { id, canvasID, kind, frame(CGRect), text, sourceID?, groupID?, z, style }
struct BlockStyle { shape(.card/.note/.quote/.pill/.code), tint(plain/…7 色), fontScale(S/M/L), align }
struct Source { id, kind(web/file/manual), title, url?, path?, capturedAt }
enum RelationLabel { supports, cites, contrasts, extends }
struct Relation { id, canvasID, from, to, label, bidirectional }
struct Tag { id, name }   // 画布多对多
```

**约束（在 `CanvasCommand` 校验）**
- `frame` 完整落在 `[0,size]`；`minW 120`、`minH 44`。
- 块 < 200；180 起提示，200 硬拒（`blockLimit`）。
- 关系两端同画布、不重复、`from != to`；删块连带删关系；删分组只解组不删子块。
- 新增字段必须有默认值（`decodeIfPresent` 兜底老事件流）。

## 5. 命令、事件与撤销

- 唯一写入口：`CanvasCommand`（create/rename/resize/archive/deleteCanvas、addBlock、updateBlockText、setFrames、deleteBlocks、setGroup、groupBlocks、addRelation、deleteRelation、setCanvasTags、renameBlockTitle、setStyle、setZ）。
- `CanvasStore`（`@MainActor`）：校验 → 生成 `ChangeSet`（含 `origin: .human | .agent(session:)`、`intent`）→ 追加事件 → 折状态 → 通知投影。UI 只发命令，视图直接读 store 派生状态（`@State` 存块坐标/正文 = 犯规）。
- 事件：`~/.mangoy/canvases/<id>/events.jsonl`，JSONL append-only，永不改写/删行。
  - op：`canvas.*`、`block.add/text/frames/delete/group/style/z`、`relation.add/delete`、`tags.set`、`undo/redo {target}`。
  - `undo/redo` 也是事件：重放时跳过被 undo 且未 redo 的 ChangeSet，整组撤销与崩溃恢复共用同一逻辑。
- 撤销：粒度 = ChangeSet，每画布保留最近 50 组（内存环形，重启靠重放）；拖拽松手才提交；重做仅同会话有效。
- 大文本：>16k 截断进库，原计划全文落 `blobs/<blockID>.txt`（P1 未做，P2 前需补，见 §10）。

## 6. SQLite 投影

`~/.mangoy/mangoy.db`（WAL）七张表：`canvases`（含 `last_seq`）、`blocks`（含样式四列）、`sources`、`relations`、`tags`、`canvas_tags`、`app_state`。

启动一致性（每画布）：投影最新直接用；落后按 `last_seq` 重放差额；无投影全量重放；SQLite 有而 JSONL 缺失则反向生成 `recovered` 事件并 UI 提示一次。所有 op 为 upsert，重建幂等。

## 7. 交互规格

**外壳**：左栏库 244（搜索、新建、最近编辑、归档、标签）；中画布自适应；右栏 304 可收起（⌥⌘I）。导航一级切换，未开放项禁用并标注，不做假页面。

**画布**
- 平铺白板：视口与画布同色、无灰边；边框平时不画，碰界才亮 2px 提示。
- 缩放 25%–400%；`⌘0` 按内容包围盒适应（空画布直接 100% 居中）；`⌘1` 回 100%；⌘滚轮以鼠标为锚；捏合缩放。
- 空白拖 = 框选；空格 + 拖 / 滚轮 = 平移；双击空白在点击处新建文本块。
- `zoom < 60%` 块只读预览（规避小字号 text view 光标精度），双击回 100% 编辑。
- 切画布、窗口尺寸变化、打开画布时重新适应内容。

**块**
- 单击选中（Shift 加选），框选多选；文字块仅左右手柄（高度随内容），分组块 8 手柄；拖动 4px 内视为点击。
- 双击编辑，用原生 TextEditor（光标、选区、输入法、右键菜单走系统）。
- `⌘G` / `⇧⌘G` 编组/解组（生成 group 块包住所选，子块随组移动）；`Delete` 删块不弹确认（可撤销）；`⋯` 菜单：来源（P2 开放）/ 外观 / 移到未分组 / 前移后移 / 删除。
- 外观：5 形状 × 7 tint × 3 字号档 × 3 对齐；颜色按语义色随浅深切换；代码形状强制深底等宽。
- 正文 Markdown：块级标题/列表/引用/围栏代码/分割线/段落/任务清单；行内粗斜/代码/删除线/链接样式；段落内换行按硬换行；`$…$` 识别为等宽 TeX 占位（不渲染）。
- 内容自适应高度（编辑结束量一次，差 >2pt 才写 `setFrames`）；渲染超 12 行折叠（视图态不落盘）；`⌘C` 复制 Markdown 源码。
- `⌘A` 全选、`⌘F` 画布内查找（标题+正文子串，上下切换居中）、`⌘N` 新画布、`⌘Z/⇧⌘Z` 撤销重做、`Esc` 退出编辑。
- 文本焦点下 `⌘A/⌘C/⌘X/⌘V` 经 `routeEdit` 转发第一响应者；编辑时 `Delete` 禁用。

**关系**：悬停块右边缘拖连接点到目标块 → 弹标签 + 双向开关；直线、中点标签胶囊；选中线 `Delete` 删除；双向双箭头；虚线留给 P4 共享标签。

**标签与库**：画布标签胶囊 + 新建/删除；左栏标签过滤（也匹配标签名）；新建/重命名/复制/归档/恢复/永久删除（确认显示块数）。

**空态**：新画布三个入口（URL / Markdown / 主题）置灰标「P2 开放」，提示可双击空白手动加块。

## 8. 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P1.1 | 工程 + Core 空包 + `gate.sh` + 占位断言可红可绿 | ✅ |
| P1.2 | 数据模型 + 命令校验 + ChangeSet + 内存 store + 事件编解码 | ✅ |
| P1.3 | 三栏壳 + 画布渲染 + 块操作 + 缩放平移 + 编组（框选/滚轮缩放挪 P1.6） | ✅ |
| P1.4 | 关系 + 标签 + 画布库 | ✅ |
| P1.5 | JSONL 写入重放 + SQLite 投影 + 启动一致性 + 崩溃恢复 | ✅ |
| P1.6 | 框选/平移/滚轮缩放、快捷键、查找、块数提示、空态、通知 toast | ✅ |
| P1.7 | 文字展示块专项：BlockStyle、Markdown、自适应高度、折叠、外观面板、z、复制 | ✅ |

## 9. 门禁与手测

`scripts/gate.sh`：`swift test`（Core）→ `xcodebuild build`（0 error，warnings 逐条看）→ 打印手测清单。

手测 10 项：手动建画布/块/关系/标签后重启全对；拖 3 块一次撤销/重做；拖到边界不越界无回弹；40% 双击块回 100% 可编辑；中文输入法/退格/块内 `⌘Z` 正常；195 块提示、201 拒绝；删分组子块留存；归档→恢复完整；`kill -9` 不丢已落盘；删 `events.jsonl` 后从索引恢复并提示一次。

反例要求：关键断言与恢复路径必须“改坏→确认红”。

## 10. 已知风险 / 遗留

- **大文本全文未落盘**：>16k 仅截断进库，`blobs/` 与“查看全文”UI 未做；P2 灌网页正文前须补。
- 关系线为直线，不做曲线/避让。
- 低缩放编辑精度风险：已用 `<60% 只读` 兜底；若 60–100% 仍不准再降到编辑锁 100%。
- 块数上限 200 的渲染性能：P1 只验限制逻辑，性能在 P6 处理。
- 图片/表格/脚注/HTML/真公式渲染、富文本编辑不在 P1。
