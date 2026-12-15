# MangoY 功能设计文档 · P6（打磨与指标：视觉重做 · 性能与审查 · 快捷键/空态/本地指标）

> 状态：已完成（2026-12-15，P6.1a–e / P6.2 / P6.3 门禁绿 358 用例、warnings=0）。前置：P5（`0.0.5`，348 绿）。
> 顺序固定：**① UI/UX 重做（最高优先）→ ② 性能与代码审查 → ③ 快捷键、空态、本地指标**。配色参考 DeepSeek「小肥鱼 / 鲸蓝」，token 分层与组件度量参考 MangoX。最终出口对齐 P0：200 块拖动 ≥30fps；五项行为信号可读。
> 不改地基：D1 / D2 / D6 / D8。非目标：新功能（多轮记忆、写能力、MCP/SSE/CORS、备份产品化、同步）；多语言/主题编辑器/第三方 UI 库；吉祥物插画；像素级截图 diff 门禁；架构重写；P5.1c 重启。

## 1. P6.1 UI/UX 重做

### 1.1 主题系统与设计原则

- 新增 `mangoy/Theme/`：`MangoTheme.swift`（色板/间距/圆角/阴影/动效/度量唯一入口，浅深成对动态色）、`MangoType.swift`（字阶）、`MangoComponents.swift`（`MangoCard/MangoSectionHeader/MangoIconButton/MangoPill/MangoField/MangoBadge/MangoDivider/EmptyStateView` 等）。`BlockAppearance` 保留形状语义，色值改读 `MangoTheme.Block`；`SettingsView.settingsCard` 移入组件。
- 迁移口径（`scripts/theme_guard.py` 固化检查）：`mangoy/` 除 `Theme/` 与 `BlockAppearance.swift` 外无裸 hex、无 `Color.accentColor`、无 `Color(nsColor:)`、无手写材质；字号集合 ⊆ {9,10,11,12,13,14,15,22}（仅 `BlockCardView` zoom 派生白名单 9 处）。外观保留 `跟随系统/浅色/深色` 三档（`ui.appearance` 兼容）。
- 原则：一张安静的纸 + 一个鲸蓝（强调色只做动作/选中/链接）；色块保留语义但降饱和；深色用深海墨蓝非纯黑；层级靠形状/间距/字重，浮层一律「面+1px 边+单层弱阴影」，不用材质补丁；正文最小 12、`micro 10` 只给徽标；状态三重表达（图标+文字+颜色）；hover/selected 用叠加层；可点区域 ≥24×24、纯图标必带 `.help`、聚焦 2px accent ring；动效 0.15/0.25s `easeInOut` 并尊重 Reduce Motion。

### 1.2 配色（核心 token）

| Token | 浅色 | 深色 | 用途 |
|---|---|---|---|
| `bgBase` | `#F6F7FB` | `#0B0D14` | 窗口/内容底 |
| `bgSidebar` | `#EEF1F8` | `#0E111B` | 左右栏 |
| `canvasPaper` | `#F8FAFE` | `#10131D` | 画布/图谱纸面 |
| `surface` / `surfaceRaised` | `#FFFFFF` / `#F1F4FA` | `#151A26` / `#1B2130` | 卡/浮层；次级面 |
| `inputWell` | `#EEF2FA` | `#121725` | 搜索框/字段井 |
| `border` / `divider` | rgba(19,23,34,.10/.07) | rgba(255,255,255,.10/.07) | 1px 线 |
| `hover` / `selected` | rgba(19,23,34,.05) / rgba(77,107,254,.10) | rgba(255,255,255,.07) / rgba(109,139,255,.16) | 叠加层 |
| `accent` | `#4D6BFE` | `#6D8BFF` | 图标/选中/链接 |
| `accentAction` / `onAccent` | `#3056F5` / `#FFFFFF` | `#6D8BFF` / `#0B0D14` | 主按钮（深色用深字） |
| `accentSoft` / `userBubble` | `#E9EEFF` / `#EAF0FF` | `#1B2440` / `#18233D` | 选中底/气泡 |
| `textPrimary/Secondary/Tertiary/Muted` | `#131722` `#4E586B` `#616B7F` `#7F889B` | `#EEF1F8` `#A8B1C4` `#8590A5` `#6B768B` | 正文 ≥4.5；Muted 仅非正文 ≥3 |
| `success/warning/danger` | `#16794F` `#A25F0E` `#C43D4A` | `#3ECF8E` `#F0B35C` `#F07A8A` | 状态（配 12% soft 底） |
| 块 tint | plain/sand/sage/rose/sky/violet 往纸白降饱和 | 以 `surface` 为底加 6–10% 色相 | 7 tint 语义不变；选中 2px accent 环 + accentSoft 晕 |

对比度复核：硬编码 0、zoom 白名单 9、浅/深各 40 token 全达标；`accentAction` 压深为 `#3056F5`（小字 on accentSoft 4.80:1）；`sandAccent` 调 `#A98240`（3.14:1）。

### 1.3 字体、间距、圆角、阴影、动效

- 字体：系统 SF Pro + PingFang SC（不用私有字体名，不打包商业字体）；等宽系统等宽/`monospacedDigit`。字阶：`display 22 semibold / title 15 semibold / section 13 semibold / body 13 / reading 14（行高 1.62，长回答）/ ui 12 medium / meta 11 / micro 10 medium（仅徽标/快捷键）/ mono 12·11`；一屏不超过 regular/medium/semibold 三档。
- 间距 4pt 栅格（4/8/12/16/20/24）；圆角 `sm 6 / md 8 / lg 12 / xl 16 / pill`；线统一 1px hairline（选中/告警 1.5–2px）；阴影 `shadowFloat`（黑 8% r16 y4；深色 35%）一档，卡片靠边+灰阶；动效 `fast 0.15s / med 0.25s`，Reduce Motion 即时切换（`Motion.run`）。

### 1.4 逐面重排要点

- **外壳**：左 244 / 右 304；三栏底 `bgSidebar` / `canvasPaper` / `bgSidebar`；顶部统一 40pt；右栏开关从画布浮层移入窗口工具栏 trailing；左栏搜索框 `inputWell`、列表行 34 高选中 `selected`+3pt accent 竖条、底部双 tab；右栏去材质实底、用户句 `userBubble`、步骤折叠卡+状态色竖条；持久化警告/底部提示改 token 胶囊。
- **画布**：`canvasPaper`；块卡重画 tint、1px 边、悬停 accent 40% 描边 + 连线/缩放手柄 28×28 命中区、选中 2px accent 环；标题胶囊可双击改名；缩放条 32 高胶囊；查找条 `surface` 浮层；输入条宽 `min(720, 可用宽-48)`、圆角 16、聚焦 ring、识别/模型/思考 chip、发送 28 圆形、运行态同卡形；关系线默认 `textMuted` 1.2px、选中 `accent` 1.8px、标签 `surface` 胶囊；框选 `selected` 10% + accent 边。
- **搜索/提问**：居中阅读列 720；搜索框 40 高 `surface`；结果行 `surface` 卡 + 选中柔底竖条 + 命中 `accentSoft` 底；回答正文 `reading`、`[n]` 引用胶囊、冲突 `warningSoft`、拒答 `surfaceRaised` 中性卡（不用红）、复制按钮常显（点击变「已复制」1.5s）。
- **图谱**：`canvasPaper` + 节点 `surface` 圆角 12（hover/选中 accent 边、归档弱化 0.40）+ 实/虚线 accent 选中加粗；顶部筛选收成一行（输入+范围 chips+计数/排序）+ 右上摘要卡。
- **设置窗**：`900×680`（最小 `780×520`，每次打开按内容尺寸居中主屏）；左列 188 自绘选中行（偏离原 `List(.sidebar)`，因系统蓝高亮与工作台不一致）；卡片 `surface` 圆角 12 + 1px 边，行标题 13/说明 11；按钮/输入 28 高；分类顺序 通用/模型/库内问答/数据/开放服务/关于；服务页字 11/12、口令 mono、调用记录行高 30。
- **块外观弹层**：`surface` + 边 + shadowFloat，色块读新 tint，选中 2px accent 环。

### 1.5 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P6.1a | 主题基座 + 块色板迁移 + 设置窗 900×680 + 守卫 | ✅ |
| P6.1b | 工作台外壳（三栏/提示/右栏开关入工具栏） | ✅ |
| P6.1c | 画布面（浮层/块卡悬停手柄/关系线/输入条） | ✅ `1b6870c` 后精修 |
| P6.1d | 搜索/提问/图谱阅读列与卡片化 | ✅ |
| P6.1e | 走查收口：`theme_guard.py`、对比度微调、最小窗 1100×720、浅/深 23 张截图存档 | ✅ |

## 2. P6.2 性能与代码审查

**基准**：DEBUG `MANGOY_PERF_LIB=1` 铺 20 画布（首张 200 块 10×20 + 40 关系，其余各 5 块）；`PerfProbe.swift`（`#if DEBUG`）帧间隔统计；`MANGOY_PERF_LOG/MODE=pan|pan100|zoom|graphpan/SEARCH`；`KeychainSecretStore` 在 DEBUG + `MANGOY_PERF_LOG != nil` 时返回 nil 避开钥匙串弹框。本机 idle 基线仅 30fps，以 maxGap 与 idle 对比判断收益。

| 场景 | 优化前 | 优化后 |
|---|---|---|
| 平移 pan（总览 ~25%） | 9.2–10.9fps，maxGap 133–337ms | **30.0fps**，maxGap 36–38ms（≈idle） |
| 交互缩放预览 zoom | 4.7fps | **30.1fps**，maxGap 33.4ms；提交重排 173–195ms（<200ms 阈值） |
| 细节态平移 pan100（100%） | ≈10fps | **28.7–28.9fps**，maxGap 72–76ms |
| 图谱平移 graphpan（20 节点 79 边） | — | **30.0fps**，maxGap 56ms |
| 启动（200 块） | model-ready 0.32–0.44s | +1.3–1.5s（debug 壳）；无 >200ms 卡顿 |
| 搜索（5 词） | — | 0.33–1.79ms/词；prepare 0.35–0.63ms |
| 图谱快照/布局 | — | 10.5ms / 42.4ms（仅查询变化触发） |
| 服务页调用记录（50 条） | — | 1.5–6.1ms / 1.5s 轮询 |

**热点与处理**（`sample` 定位在 SwiftUI 布局/AttributeGraph 重算，非业务计算）：
1. `WorkspaceModel.pan` 委托 `CanvasViewportState`（`@Published pan/liveZoomScale/liveZoomAnchor/liveZoomTarget` + `CanvasCullState`）；`CanvasViewportTransform` 只做 `scaleEffect + offset`，平移不重跑 `CanvasPane.body`。
2. 总览态（`zoom < 0.6`）：`CanvasBoardContent(...).equatable().drawingGroup()` 栅格缓存；原生 `Menu` 不能进栅格 → 卡片 `showsMenu`（总览关），总览选中块由外部 `BlockMenuOverlay` 叠加。
3. 细节态：`CulledBoardLayer` 只实例化视口 + `cullMargin 96` 内块（锚点阈值 48pt），关系只留两端可见。
4. 缩放预览 API：`beginZoomPreview / setZoomPreview / zoomByPreview / scheduleZoomPreviewCommit / commitZoomPreview`；⌘滚轮、magnify、缩放条按钮只做预览，停手 140–180ms 写回。
5. 块卡 `.position` → topLeading + `.offset`；`BlockCardView`/`CanvasBoardContent`/`RelationLayer` Equatable + 预建 `blockIndex`；`markdownBlocks` 缓存；`commitDraft()` 移入 `!editing` 分支。
- 回滚记录：试过「总览固定 60% 排版 + `scaleEffect(zoom/0.6)`」压低提交重排（hold 54–113ms），但总览点击选中失效，已整体回滚。

**代码审查（App 24 文件 + Core 关键路径）**

| 位置 | 问题 | 级别 | 处理 / 验证 |
|---|---|---|---|
| `UrlGuard.looksInternal` | 非规范内网写法（`127.1`、`2130706433`、`0x7f.0.0.1`、`0177.0.0.1`、`[::ffff:127.0.0.1]`、`[::]`、`[fe80::1]` 等）判为外部，可能外发 | **P0** | 重写：去尾点、`::`/`0.0.0.0` 判内网、IPv6 仅 2/3 全球单播开头放行、非规范 IPv4 判内网；新增先红测试后转绿 |
| `WorkspaceModel.undo()/redo()` | `try?` 吞错仍推进 revision | **P1** | 改 do/catch 写 `errorMessage` 并提前 return |
| `CallLogStore.append` catch | release 打 `print` | **P1** | 包 `#if DEBUG` |
| `InputParser` 两处 `try!` 正则 | 常量字面量理论不可达 | P2 | 记录 |
| `zoomBy/zoomIn/zoomOut` | 无调用方 | P2 | 记录 |
| `setGraphQuery` | 每键同步 snapshot+layout ≈53ms | P2 | 记录（20 节点无感） |
| `ServiceSettingsPage` 1.5s 轮询 | 视图消失即取消 | P2 | 接受 |
| `WorkspaceModel/GraphPane/AgentSession` 体积 | 单文件 2k+ 行 | P2 | 记录，不重构 |
| Core `try?` 约 110 处 | 多为可接受恢复路径 | P2 | 记录 |
| 缩放条提示「双击块自动回到 100% 编辑」 | 与 `BlockCardView` 总览态 `guard canEdit` 不一致（双击只选中不编辑），来自旧提交 `de6fe17` | P2 | **记录未改，待拍板**（补行为或改文案） |

其余清单无 P0/P1：Core 无 SwiftUI/AppKit；写路径只经 `CanvasCommand`；`LoopbackServer` 仅 127.0.0.1、Bearer、64KB/413；全仓无 TODO/FIXME；`theme_guard.py` PASS。

**分步与状态**：P6.2a 基线 ✅ → P6.2b 审查 ✅ → P6.2c 修复 ✅ → P6.2d 复核 ✅（门禁 349 cases、warnings=0、`theme_guard` PASS、真机截图确认总览/细节交互）。

## 3. P6.3 快捷键、空态、本地指标

### 3.1 快捷键

- 审计：21 个菜单项 + 局部键（输入条 ↩/Esc、提问 ⌘↵、搜索 ↑↓/↩/Esc、空格平移、滚轮、双击、Esc 分层）；⌘1 vs ⌃1、⌘F vs ⌘⇧F、⌘G/⌘⇧G 无冲突；文本焦点下 ⌘A/⌘C/⌘X/⌘V 经 `routeEdit` 转发第一响应者。
- `ShortcutCatalog.swift`（`ShortcutID/ShortcutItem`，分组 通用/画布/块/输入条/搜索与提问）为菜单与展示单一来源；菜单统一 `.catalogShortcut(.id)`；`verifyUniqueBindings()` DEBUG 启动断言无重复键位；`ShortcutCheatSheet` 浮层（520×580，Esc 关闭），入口 帮助 → 快捷键一览 / `⌘/`。
- 已知限制（P2）：设置窗字段焦点下 ⌘Z 仍可能落到画布撤销（未改 undo/redo 菜单 always-enabled 语义）。

### 3.2 空态

`EmptyStateView(symbol,title,detail,primaryTitle?,primaryAction?,secondaryTitle?,secondaryAction?,hint?,compact)`（线性 SF Symbol、标题 15、说明 12 两行、主按钮 accentAction）接入：左栏无画布/无匹配；画布未选/0 块；搜索初始/无结果/索引损坏（重建）；提问未提问；图谱无画布/筛选为空；右栏无对话；服务最近调用「暂无」。业务空态逻辑不动，只换表现。

### 3.3 本地指标（五项行为信号，不联网）

- **原则**：只存本机；只记事件与 ID，不记 query/正文/URL/口令/Key；不写画布事件流；写失败静默；可查看/清空；无网络上报。
- **存储**：`<root>/metrics/events.jsonl`（支持 `MANGOY_HOME`）；`MetricsStore`（actor，坏行跳过计数，>1MB 且 >2000 条保留最近 2000，`clear()`）；`MetricEvent { id, at, kind(inputSubmitted/canvasGenerated/searchSubmitted/resultOpened/canvasOpened/canvasCreated), canvasID?, sessionID?, tab?, source? }`，显式 `CodingKeys`。
- **口径**（`MetricsCalculator` 纯函数）：
  1. 输入转画布 = `canvasGenerated` / `inputSubmitted`（取消/失败计入分母不计分子）。
  2. 生成后继续编辑 = 生成后 7 天内有人类编辑的生成画布数 / 生成画布总数（由 `canvasGenerated.canvasID` + 事件流派生）。
  3. 多轮完成率 = 同画布连续 ≥2 轮 Agent 修改中，末轮 `outcome=done` 且 24h 内未被 `.undo` 撤的任务数 / 全部多轮任务。
  4. 检索跳来源 = 有 `resultOpened` 的 `searchSubmitted` 会话数 / `searchSubmitted` 会话数（`sessionID` 关联；搜索与提问共用）。
  5. 每周重开画布 = 每个 ISO 周内被 `canvasOpened` 且创建早于该周的 distinct canvasID 数。
- **记录点**（`WorkspaceModel.recordMetric` fire-and-forget）：启动/左栏/图谱/跳转的 `canvasOpened`；`newCanvas` 的 `canvasCreated`；搜索关键词变化与 `submitAsk` 的 `searchSubmitted`；`jump` 的 `resultOpened`；输入条提交 `inputSubmitted`；Agent 成功生成 `canvasGenerated`（DAG 成功非 fallback / 编辑 loop `done && writes>0`）。
- **展示**：设置 → 数据「使用情况（仅本机）」卡：近 7 天五项（无样本显示「暂无样本」）、口径说明、隐私说明、「复制摘要」、「清空统计」（二次确认）；数据来源 events.jsonl + 各画布事件流（human 编辑 / undo）+ `AgentTraceStore`（done）+ `canvas.createdAt`。
- DEBUG `MANGOY_METRICS_DEMO=1` 写演示事件。

### 3.4 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P6.3a | 快捷键审计 + `ShortcutCatalog` + 快捷键一览 + 冲突修复 | ✅ |
| P6.3b | `EmptyStateView` + 逐面接入 | ✅ |
| P6.3c | Core `Metrics/`（含 `MetricsTests` 9 条，先造红 15 处失败）+ App 记录点 + 设置数据页使用情况卡 | ✅ |

## 4. 责任划分

| 模块 | 归属 | 新增/改动 |
|---|---|---|
| 主题/组件/字体 | App `mangoy/Theme/` | `MangoTheme.swift`、`MangoType.swift`、`MangoComponents.swift` |
| 块色板 / 各面视图 | App `BlockAppearance.swift`、`mangoy/*.swift` | 改读 token |
| 性能口子 | App `PerfProbe.swift`、`CanvasViewportState`（WorkspaceModel/CanvasPane 内） | DEBUG `MANGOY_PERF_*` |
| 快捷键 / 空态 | App `ShortcutCatalog.swift`、`Theme/MangoComponents.swift` | 菜单与一览同源 |
| 本地指标 | Core `Metrics/`（`MetricEvent/MetricsStore/MetricsCalculator`）+ `MetricsTests` + App 记录点 + 设置数据页 | JSONL + 展示卡 |
| pbxproj | `project.pbxproj` | 新文件四处登记 |

## 5. 验收

**自动/静态**：`gate.sh` 全绿（358 cases，warnings=0）；`theme_guard.py` PASS（硬编码 0、zoom 白名单、浅深各 40 token 对比度）；200 块拖动 ≥30fps 无 >200ms 卡顿，其余场景记录基线不回归；P0 清零、P1 处理完毕；`ShortcutCatalog` 无重复键、文本焦点不误抢 `⌘A/C/V/Z`；`MetricsTests` 覆盖五公式、7 天/ISO 周、撤销扣减、坏行、清空、序列化无敏感键；`metrics/events.jsonl` 无正文/query/token/key，无网络上报代码。

**手测**（无辅助功能权限部分需人工点验）：浅/深/跟随系统即时切换；三栏与画布交互（拖拽/缩放/框选/连线/标题改名/查找/输入条）；搜索/提问/图谱浅深可读；设置六分类 900×680 不拥挤；快捷键一览打开/分组/Esc；各面空态有下一步；指标五信号变化与清空；最小窗 1100×720 不裁切。截图存档 `/tmp/mangoy-p61e-shots/`（浅深 23 张 + p62-* + p63-data/shortcuts）。

## 6. 风险与已拍板

| 项 | 结论 |
|---|---|
| UI 大改回归 | 分步迁移 + 每步门禁 + 浅深截图 + 最小窗检查；Core 不动 |
| 迁移遗漏 | `theme_guard.py` 固化进验收 |
| 深色刺眼/对比度 | token 已算 WCAG，复核达标（accentAction 压深、sandAccent 调深） |
| 性能无热点/修过头 | 先量后改、按证据排序、一次一热点复测；不做大重构 |
| 审查范围蔓延 | P0/P1/P2 分级；P0 必修复+测试，P2 只记录 |
| 指标隐私 | 只记 ID/枚举/时间，不记原文，不联网，可清空，序列化测试断言 |
| 拍板结论 | 鲸蓝主色；三档外观；系统字体不打包；设置窗 900×680；画布纸 `#F8FAFE`；右栏 304 实底；快捷键入口 帮助+`⌘/`；空态简短有温度不卖萌；指标放设置→数据、默认记录、可清空；口径按 7 天/24h；允许修 P0/P1 不做架构重写；`MANGOY_THEME_SHOWCASE` 未加 |

**用户反馈（行为准则）**：不为看不到体感收益的毫秒级优化反复试验/重建复测；一次没压下去就记录遗留交用户决定；性能只做必要基线。

## 7. 落地记录

- **P6.1a**：新增 `Theme/` 三文件 + pbxproj；`BlockAppearance` 改读动态色对；设置窗四页迁移、900×680 居中主屏、自绘左列选中行（偏离原 `List(.sidebar)`）；范围内 grep 守卫通过。
- **P6.1b–d**：外壳/三栏/提示/输入条/画布浮层/搜索/提问/图谱迁到 token；后续精修：块 hover accent 40% + 连线/缩放手柄 28×28、标题双击改名、搜索 720 阅读列与结果卡、`[n]` 胶囊、拒答中性卡、图谱节点 hover/弱化、Reduce Motion 三处过渡。
- **P6.1e**：新增 `scripts/theme_guard.py`（硬编码 0、zoom 白名单 9、浅深各 40 token 达标）；修正 accentAction/sandAccent；`MANGOY_WINDOW_SIZE=1100x720` 最小窗验证；浅/深 23 张截图存档。
- **P6.2**：`PerfProbe`/`DebugSeed` 基准；视口隔离 + 总览栅格 + 细节裁切 + 缩放预览 + 卡片 Equatable 等优化后各项达标（见 §2 表）；审查修 P0 1 项、P1 2 项并补测；P2 10 项记录（含缩放条文案不一致待拍板）；回滚「固定 60% 排版」方案；门禁 349 cases。
- **P6.3**：新增 `ShortcutCatalog.swift`（菜单单一来源 + 一览 + DEBUG 重复键断言）、`EmptyStateView` 接入 8 面、Core `Metrics/` 三文件 + `MetricsTests` 9 条（造红 15 处 → 绿）、App 六类记录点、设置数据页「使用情况（仅本机）」卡、DEBUG `MANGOY_SHORTCUT_SHEET/MANGOY_METRICS_DEMO`。截图确认数据页五项读数与快捷键一览；`MetricsStore` 裁剪加 `guard all.count > trimKeepCount`；门禁 358 cases、warnings=0、`theme_guard` PASS。
- **未做/遗留**：§7.2 人文交互点验未全量；设置窗 ⌘Z 限制、缩放条提示与总览双击不一致待拍板；`MANGOY_THEME_SHOWCASE` 未加；缩放提交瞬间重排 175–195ms 已接受。
