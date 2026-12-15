# P6 打磨与指标：视觉重做 · 性能与代码审查 · 快捷键 / 空态 / 本地指标（设计稿）

> 状态：**草案 v1 · 2026-12-15**。前置：P5 已交付（tag `0.0.5`，门禁 348 绿，`P5-functional-design.md` §11）。
> 输入：`P0-functional-design.md` §4 的 P6 行（打磨与指标；出口「200 块画布拖动 ≥30fps；五项行为信号可读」）+ PRD 09 成功指标（五个行为信号）+ 2026-12-15 需求补充：
> **P6 内部重排为三段，且按此顺序做**：**① UI 调整与使用体验优化（最高优先）→ ② 性能与代码审查（一起做）→ ③ 快捷键、空态、本地指标埋点**。
> 这一页只回答一件事：**功能已经齐了（P5 收口），怎样把它做成"每天愿意打开"的产品——先像样，再稳，最后顺。**
> 配色参考：**DeepSeek「小肥鱼 / 鲸蓝」风格**（网页端与流行二创的共同底色：鲸蓝 `#4D6BFE`、主操作 `#3056F5`、纸白 / 冰蓝浅底、深海墨蓝暗色；单一强调色 + 克制纸面 + 阅读友好行高；不搬吉祥物 / 贴纸 / 二次元元素）。交互与 token 分层参考 **MangoX**（已调教成熟的那套：集中 token、叠加态 hover/selected、单一强调色、卡片度量、对比度守卫、设置窗版式）。

---

## 1. 目标与非目标

**目标**

1. **先像样（P6.1，最高优先）**：把散落的颜色 / 字号 / 圆角 / 间距 / 材质收进一份主题 token；浅色「鲸白纸 + 鲸蓝」、深色「深海墨蓝 + 亮鲸蓝」；三栏、画布、输入条、搜索 / 提问、图谱、右栏、设置窗逐面重排；文字可读、层级清楚、操作有反馈。
2. **再稳（P6.2）**：性能与代码审查同步做。先量基线，再修热点；系统审一遍 App + Core 的架构纪律、并发、错误处理、死代码与测试缺口，修 P0 / P1 问题并补测试。性能出口对齐 P0：**200 块画布拖动 ≥30fps**。
3. **最后顺（P6.3）**：快捷键盘点与「快捷键一览」；各面空态统一；本地五项行为信号可读（不联网、不上传、不记原文）。
4. **不动地基**：D1（JSONL 唯一真相）、D2（`CanvasCommand` → `ChangeSet` 唯一写入口）、D6（Core 无 SwiftUI）、D8（门禁绿 → 拍板）不变；P6 只打磨表现层与工程质量，不加新功能面。

**非目标（P6 不做）**

- 新功能：多轮对话记忆、写能力、MCP / SSE / CORS、备份恢复产品化、同步 / 账号 / 云——都不在 P6。
- 多语言 / 主题编辑器 / 自定义皮肤 / 第三方 UI 组件库：只做浅色 / 深色 / 跟随系统三档，一套品牌色。
- 吉祥物、贴纸、插画墙、EVA 式第四档皮肤：MangoY 是知识工作台，不靠角色卖萌；「小肥鱼」只取**配色、纸感、圆润与语气**。
- 像素级 UI 截图文案 / diff 门禁：用手工走查 + 固定场景截图存档（浅 / 深各一套）代替。
- 性能以外的架构重写（例如换渲染框架、拆数据库）：先优化瓶颈与清理，不推倒重来。
- P5.1c 语义召回重启：保持冻结。

---

## 2. 现状盘点（2026-12-15，基于当前代码）

### 2.1 视觉与主题：碎片化，没有单一入口

| 事实 | 出处 / 统计 | 影响 |
|---|---|---|
| 没有主题文件；颜色来自 `.accentColor`（53 处）、系统语义色（`Color(nsColor: .textBackgroundColor)` 等）、少量 hex（仅 `BlockAppearance.swift`） | `mangoy/*.swift` | 换不了品牌色；强调色是系统蓝，页面底 / 面板底 / 卡片底各写各的，层级不稳 |
| 字号 14 个具体数值（7–22，另有 10 处变量字号），共 237 处 `.font(.system(size: …))`：11 号 98、10 号 50、12 号 29、13 号 19、9 号 9、8 号 4，7 / 9.5 / 10.5 / 11.5 等零碎档并存 | `mangoy/*.swift` | 信息层级靠缩小字号堆出来；7–9 号中文几乎不可读；界面显得「紧、碎」 |
| 圆角 3 / 4 / 5 / 6 / 7 / 8 / 10 / 12 混用；无间距 token | `mangoy/*.swift` | 卡片、按钮、弹层像不同人拼的 |
| 材质 16 处（`.regularMaterial` / `.ultraThinMaterial` / `.thickMaterial` 等），覆盖在纸面 / 白底 / 顶栏上 | `RootView`、`InspectorPane`、`CanvasPane`、`AgentInputBar` 等 | 出现「灰补丁」与硬边；与白卡、浅灰输入井叠在一起显脏 |
| 块色板只在 `BlockAppearance.swift`（7 个 tint × 形状），块以外的界面没有统一纸 / 卡 / 边 / 字色 | `BlockAppearance.swift` | 块显得有设计，周围 chrome 是系统默认，割裂 |
| 设置窗固定 `800×400`，六类内容挤在 400 高里滚动；卡片圆角 10、1px `separatorColor` 描边 | `SettingsView.swift` | 服务页 / 库内问答页文字小、行距紧，需要频繁滚 |
| 外观仅系统三档（`ui.appearance`），浅色 = 系统白 / 灰，深色 = 系统深灰，无品牌色 | `SettingsView.swift:161-194` | 与任一竞品摆一起没有辨识度；系统灰蓝也偏「工程工具」而非「知识现场」 |

### 2.2 操作与信息架构：入口多、层级靠猜

| 事实 | 影响 |
|---|---|
| 左栏 240、右栏 300、最小窗 1100×720；右栏收起 / 展开按钮浮在画布右上（盖内容，且和输入条、缩放条三个浮层各自为政） | 画布四角都有浮层，主次不分；右上按钮容易压块 |
| 模式切换是工具栏居中的 11 号字胶囊（画布 / 图谱 / 搜索），搜索面顶部又有一套「搜索 / 提问」胶囊 | 两级切换长得像但尺寸 / 位置不同；新用户不易分辨「我在哪一层」 |
| 图标按钮不少只有图标（左栏 `+`、缩放条、清空、分割线等），`.help` 覆盖不全；命中区 24pt 上下 | 鼠标依赖高；可发现性弱 |
| 输入条：白底 / 材质混用，模型 / 思考 chip 与识别结果标签都挤在一行，占位文字 13、标签 10 | 画布底部最核心的入口视觉权重不够，小字标签挤 |
| 搜索 / 提问：从顶到底占满宽度，结果列表与回答没有阅读栏宽约束；被选中的模式仍是系统蓝 0.16 | 长答案一行过长（>1200px），阅读疲劳；强调色不统一 |
| 色块与选中：块选中描边 `Color.accentColor`；关系线、框选、光标高亮各自用色 | 新主色上线后要一起换；目前没有统一「选中 / 悬停 / 聚焦」语义 |
| 右栏用 `.ultraThinMaterial`，左栏用默认 `List` / 手写标题；搜索面背景 `textBackgroundColor` | 三栏底色不统一，左右割裂 |

### 2.3 性能与代码：没有基线，没有系统审查

- App 23 个文件 8,984 行；Core 59 个文件 11,443 行；测试 7,192 行。`AgentSession.swift` 1,222 行、`WorkspaceModel.swift` 1,177 行、`GraphPane.swift` 789 行——单体偏大，改一处容易波及。
- **没有任何性能基线**：200 块目标只写在 P0，没量过；搜索每次按键是否实时全量跑、画布缩放是否全量重排块、图谱布局耗时、启动耗时都未知。
- **热点假设（先测再改，不凭感觉）**：
  - `CanvasPane` / `BlockCardView` 在平移、缩放、选择变化时可能重算全部块（200 块场景）；
  - 搜索输入是否每键同步查 FTS + 重建结果列表（`WorkspaceModel.scheduleSearch` 需确认是否去抖 / 可取消）；
  - `Projection` 查询在主线程同步调用；
  - 图谱 20–50 节点布局与 `CanvasLink` 重算在主线程；
  - 服务页 1.5s 轮询读 `calls.jsonl` 整文件；
  - `AgentSession` 大对象频繁 `@Published` 触发整棵右栏重绘。
- **代码审查欠账**：无系统 review 记录；错误处理、并发 / `Sendable`、视图状态归属、死代码、重复逻辑与测试缺口待盘。
- **五项行为信号**：PRD 已列方向（输入转画布比例 / 生成后继续编辑比例 / 多轮修改完成率 / 检索后跳来源比例 / 每周被重开画布数），代码里**完全没有**本地记录与展示。

---

## 3. P6.1 UI / UX 重做（最高优先）

### 3.0 设计原则（从 MangoX 与 DeepSeek 小肥鱼提炼）

1. **一张安静的纸 + 一个鲸蓝**：大面是带一点冷调的纸（浅）或深海墨蓝（深），饱和度只留给主色与语义状态；强调色只做「动作 / 选中 / 链接 / 标识」，不当墙纸。
2. **色彩是积木，不是背景**：块 tint 保留语义（沙 / 苔 / 玫 / 天 / 紫 / 石墨 / 素），但整体降饱和；纸与卡靠灰阶差（约 Δ7–Δ12）分组，不靠一圈圈阴影。
3. **深色不是反色**：深海墨蓝底（`#0B0D14` 一带）而不是纯黑；面比底亮一档、字比面亮一档，正文不刺眼。
4. **层级靠形状、间距、字重**：不用多层投影、渐变、玻璃；浮层（输入条、标题胶囊、缩放条）一律用「面 + 1px 边 + 单层弱阴影」，不用材质补丁。
5. **可读优先**：正文 13（长阅读 14 / 1.6 行高）；最小字号 10 只给徽标 / 快捷键；消灭 7–9 号字；数字用等宽数字；中文字重只用 regular / medium / semibold。
6. **状态三重表达**：图标 + 文字 + 颜色（PRD）：成功 / 警示 / 危险 / 离线 / 空态都不只靠色。
7. **悬停 / 选中用叠加层**：黑 / 白低透明度 overlay，落在任何纸 / 卡 / 井上都成立，不做固定实色（MangoX P10.8 的教训）。
8. **先敢点再学会**：可点区域 ≥24×24（小图标 28 高），悬停有底色、按下有反馈、聚焦有 2px 鲸蓝 ring、禁用带说明；纯图标按钮一律有 `.help`。
9. **动效少而快**：0.15s（状态）/ 0.25s（面板进出）`easeInOut`；尊重「减弱动态效果」。
10. **小肥鱼的温度只在细节**：圆润的 12–16 圆角、淡蓝的用户气泡、柔和的空态文案与图标；不做角色贴纸、不做卖萌大插画。

### 3.1 主题系统（新增 `mangoy/Theme/`）

**文件与边界**

- `mangoy/Theme/MangoTheme.swift`：所有颜色、间距、圆角、阴影、动效、窗口度量的**唯一入口**；浅 / 深成对定义，读 `NSApp.effectiveAppearance` 或 SwiftUI `colorScheme` 动态解析；提供角色化 token（`bgBase` / `bgSidebar` / `surface` / `surfaceRaised` / `inputWell` / `canvasPaper` / `border` / `divider` / `hover` / `selected` / `accent` / `accentAction` / `accentSoft` / `textPrimary/Secondary/Tertiary/Muted` / `success/warning/danger` / `onAccent` / `userBubble` 等）。
- `mangoy/Theme/MangoType.swift`：字号 / 字重 / 行距 / 等宽语义 token（见 3.2）。
- `mangoy/Theme/MangoComponents.swift`：共用小件——`MangoCard`、`MangoSectionHeader`、`MangoIconButton`、`MangoPill`、`MangoField`、`MangoEmpty`（P6.3 接内容）、`MangoBadge`。
- `BlockAppearance.swift` 保留（块形状语义属于画布模型），但色值改为引用 `MangoTheme` 的块 tint token；`SettingsView` 的 `settingsCard` 移到组件并改读 token。
- **迁移口径**：视图里不再出现裸 `.font(.system(size: …))`（除画布块正文档位按 zoom 计算）、不再出现 `Color.accentColor`、不再出现 `Color(nsColor: …)`、不再出现 `.regularMaterial` / `.ultraThinMaterial` 等（工具条系统材质保留由系统决定，不手写）。迁移完成后用 grep 检查，只允许 `Theme/` 与 `BlockAppearance.swift` 出现 hex。
- **外观**：保留三档 `跟随系统 / 浅色 / 深色`（`ui.appearance` 原值兼容）；不加第四档皮肤。浅 ↔ 深由 `NSApp.appearance` 切换、动态色自动重解析；`DEBUG MANGOY_DEBUG_DARK=1` 保留。

### 3.2 配色（DeepSeek 小肥鱼 / 鲸蓝）

**浅色（鲸白纸）**

| Token | 值 | 用途 | 对比度 / 备注 |
|---|---|---|---|
| `bgBase` | `#F6F7FB` | 窗口 / 内容页底（冷纸白，不是纯白） | 文字 `#131722` on 底 16.7:1 |
| `bgSidebar` | `#EEF1F8` | 左栏 / 右栏 | 冷灰蓝，比纸底深一档 |
| `canvasPaper` | `#F8FAFE` | 画布纸面 | 与左栏 Δ 可见、块卡 `#FFFFFF` 才跳得出来 |
| `surface` | `#FFFFFF` | 卡片 / 浮层 / 输入条 / 设置卡 | 与纸底 Δ≈7 灰阶，白卡不靠重阴影 |
| `surfaceRaised` | `#F1F4FA` | 卡内次级面 / 表头 / 步进条 / 工具条 | |
| `inputWell` | `#EEF2FA` | 搜索框 / 字段井 / 胶囊控件底 | 比卡面凹一档 |
| `border` | `rgba(19,23,34,0.10)` | 描边（1px） | 不用系统 `separatorColor` |
| `divider` | `rgba(19,23,34,0.07)` | 分隔线 | |
| `hover` | `rgba(19,23,34,0.05)` | 悬停叠加层 | overlay，不固定实色 |
| `selected` | `rgba(77,107,254,0.10)` | 选中行 / 选中块的柔底 | 与 `accentSoft` 同族 |
| `accent` | `#4D6BFE` | 鲸蓝：图标 / 选中描边 / 链接 / 品牌标识 | on `#FFFFFF` 4.33:1（仅图标 / 大号 / 非正文） |
| `accentAction` | `#3056F5` | 主按钮填充 / 小号链接文字 | 白字 on `#3056F5` 5.56:1；文字 on 白 5.56:1 / on `accentSoft` 4.80:1 / on `bgBase` 5.20:1 |
| `accentSoft` | `#E9EEFF` | 胶囊选中底 / 徽标底 / 淡蓝气泡 | 文字 `#131722` on 它 15.5:1 |
| `onAccent` | `#FFFFFF` | 主按钮上的字 / 图标 | 配 `accentAction` 用 |
| `userBubble` | `#EAF0FF` | 用户输入 / 提问气泡 | 对 DeepSeek「人靠气泡、模型靠排版」的直接借鉴 |
| `textPrimary` | `#131722` | 正文 / 标题 | 15.8–17.9:1 |
| `textSecondary` | `#4E586B` | 说明 / 次级 | 6.3–7.2:1 |
| `textTertiary` | `#616B7F` | 元信息 / 时间 / 计数 | 4.74–5.36:1（全底 ≥4.5） |
| `textMuted` | `#7F889B` | 占位符 / 装饰性图标 / 禁用字 | 3.15–3.56:1（仅非正文） |
| `success` / `warning` / `danger` | `#16794F` / `#A25F0E` / `#C43D4A` | 状态字与图标 | 白底均 ≥4.5:1；配套 12% tint 底 |
| `codeSurface` / `codeText` | `#1F2430` / `#EDEFF5` | 代码块 / 引述块（两套外观都深底） | 沿用块形状语义 |

**深色（深海墨蓝）**

| Token | 值 | 用途 | 对比度 / 备注 |
|---|---|---|---|
| `bgBase` | `#0B0D14` | 窗口底（带靛调墨蓝，非纯黑） | 文字 `#EEF1F8` on 底 17.2:1 |
| `bgSidebar` | `#0E111B` | 左栏 / 右栏 | |
| `canvasPaper` | `#10131D` | 画布纸面 | 比底亮一档、比卡暗一档，块卡 `#151A26` 立得住 |
| `surface` | `#151A26` | 卡片 / 输入条 / 设置卡 | |
| `surfaceRaised` | `#1B2130` | 卡内次级面 / 步进条 | |
| `inputWell` | `#121725` | 搜索框 / 字段井 | 比卡面暗一档「凹」下去 |
| `border` | `rgba(255,255,255,0.10)` | 描边 | |
| `divider` | `rgba(255,255,255,0.07)` | 分隔线 | |
| `hover` | `rgba(255,255,255,0.07)` | 悬停叠加层 | |
| `selected` | `rgba(109,139,255,0.16)` | 选中柔底 | |
| `accent` | `#6D8BFF` | 亮鲸蓝：图标 / 选中 / 链接 | on `#151A26` 5.62:1 |
| `accentAction` | `#6D8BFF` | 主按钮填充 | onAccent 用深字 `#0B0D14`（6.27:1），不用白字（白只有 3.1:1） |
| `accentSoft` | `#1B2440` | 选中底 / 徽标底 / 淡蓝气泡 | 文字 13.5:1；accent on 它 4.94:1 |
| `onAccent` | `#0B0D14` | 深色主按钮上的字 / 图标 | |
| `userBubble` | `#18233D` | 用户气泡 | |
| `textPrimary` | `#EEF1F8` | 正文 / 标题 | 14.2–17.2:1 |
| `textSecondary` | `#A8B1C4` | 说明 / 次级 | 7.5–9.0:1 |
| `textTertiary` | `#8590A5` | 元信息 | 5.0–6.0:1 |
| `textMuted` | `#6B768B` | 占位符 / 装饰 | 3.5–4.24:1（仅非正文） |
| `success` / `warning` / `danger` | `#3ECF8E` / `#F0B35C` / `#F07A8A` | 状态字与图标 | on 面 6.5–9.4:1 |

**块 tint 重画**：保留 7 个 tint × 形状的语义；浅色统一往纸白里退、降饱和（例：plain `#FFFFFF` / border `#DFE4F0`；sand `#F7F1E6`；sage `#EDF3EC`；rose `#F9EEF2`；sky `#EAF2FC`；violet `#F1EEFB`；graphite 不变仍深底）；深色以 `surface` 为底各加 6–10% 色相（例：plain `#171C29`、border `#2A3142`；sand `#2A261D`；sage `#1C2A24`；rose `#2C1F28`；sky `#18263A`；violet `#221E36`）。块选中：2px `accent` 外环 + `accentSoft` 淡晕；悬停：1px `border` 提到 `accent` 30% 柔和描边，不改变块尺寸。

**对比度守卫**：每个 token 的对比关系写进 §7.1 的静态检查表（不改运行时代码）；迁移完在浅 / 深两套上跑一遍（正文 ≥4.5、非正文 ≥3、主按钮字 ≥4.5）。

### 3.3 字体与字阶

- **UI 字体**：系统 SF Pro Text + 中文 PingFang SC（`.system(size:weight:design:)`，不 `Font.custom` 私有名，避免发虚）；不打包商业字体。
- **等宽**：代码块 / 路径 / 口令 / 数字摘要用系统等宽（`.monospaced` 或 SF Mono 经 `Layout` 解析）；等宽数字用 `.monospacedDigit()`。是否打包 JetBrains Mono 列为 §9 #3 待拍板（建议先不打包）。
- **字阶表**（替换现有 16 种写法，只保留 7 档）：

| 角色 | 字号 / 字重 | 行距 | 用在哪 |
|---|---|---|---|
| `display` | 22 semibold | 1.3 | 空态大标题（P6.3）、设置关于标题 |
| `title` | 15 semibold | 1.35 | 页面 / 面板标题、画布标题胶囊 |
| `section` | 13 semibold | 1.4 | 卡头、答案小标题、选中行主标题 |
| `body` | 13 regular | 1.5 | 界面正文、块正文基准（实际由 zoom 算）、输入框 |
| `reading` | 14 regular | 1.62 | 提问回答正文、长说明（对齐 DeepSeek 中文 1.6 行高） |
| `ui` | 12 medium | 1.45 | 按钮、标签页、行内次级、chip 文案 |
| `meta` | 11 regular | 1.45 | 说明文字、表头、辅助信息 |
| `micro` | 10 medium | 1.35 | 仅徽标 / 计数 / 快捷键（禁止成段文案） |
| `mono` | 12 / 11 | 1.5 | 代码、路径、口令、调用记录 |

- 规则：一屏内字重不超过 regular / medium / semibold 三档；不用 italic 做强调（引述块除外）；`≥14` 的字不用于次级信息；`10` 号字不承担主操作或成段说明。

### 3.4 间距、圆角、边框、阴影、动效

- **间距**（4pt 栅格）：`space1=4`、`space2=8`、`space3=12`、`space4=16`、`space5=20`、`space6=24`；页边距：设置 24、面板横向 12–16、列表行高 34–36。
- **圆角**：`sm=6`（徽标 / 小 chip）、`md=8`（按钮 / 字段 / 小卡）、`lg=12`（卡片 / 浮层 / 输入条）、`xl=16`（画布底部输入条 / 大浮层）、`pill`（胶囊）。
- **边框**：统一 1px hairline（告警 / 选中可 1.5–2px 语义色）；不再用 0.5 / 1.0 / 1.5 混写之外的随机值。
- **阴影**：只保留两档——`shadowFloat`（浮层：黑 8% / 半径 16 / y 4，深色黑 35%）、`shadowCard`（基本无；卡片靠 1px 边 + 灰阶差）。
- **动效**：`fast=0.15s easeInOut`（hover / 按钮 / 展开）、`med=0.25s easeInOut`（面板滑入滑出）；不弹跳、不缩放整页；`accessibilityReduceMotion` 开启时直接切状态。

### 3.5 逐面重排

**A. 窗口与三栏（`RootView` / `LibraryPane` / `InspectorPane`）**

- 左栏 240 → 244（视觉呼吸），右栏 300 → 304；最小窗口 1100×720 不变；三栏统一底：左 / 右 `bgSidebar`，中 `canvasPaper` / `bgBase`；分隔线用 `divider` 1px，不使用系统 `Divider()` 默认亮线。
- **顶部统一 40pt 行高**：左栏标题「画布」+ 画布数量（`meta` tertiary）+ 新建按钮（28×28，hover 圆角 8，`help` 补全）；中栏模式切换胶囊（12pt 字、6×10 padding、选中 `accentSoft` + `accentAction` 文字、悬停 `hover`、未选 `textSecondary`）；右栏标题「对话」+ 清空/折叠。三处基线对齐。
- **右栏开关从画布右上浮层移到工具栏 trailing**（`ToolbarItem(placement: .primaryAction)` 或 `.navigation`）：图标按钮 28×28，带 `help`；画布面不再被浮层盖住。
- **左栏**：搜索框改为 `inputWell` + 1px 边 + 10 圆角、13 字、放大镜 12、清除按钮 hover；全部 / 归档改为 24 高的小分段（`surfaceRaised` 底、选中 `surface` + 轻阴影）；标签区标签头 11 medium tertiary，chips 22 高、选中 `accentSoft` + `accent` 边；列表行 34 高、圆角 8、选中 `selected` 左侧 3pt `accent` 竖条、悬停 `hover`；右键菜单保留；底栏「图谱 / 全局搜索」改为等宽两个 tab（icon+label，12pt），悬停有底、当前面 `accentAction`。
- **右栏**：去掉 `.ultraThinMaterial`，改 `bgSidebar` 实底；标题行 40 高；用户句 `userBubble` 圆角 12（不再灰色气泡）；Agent 回复直接排在面上（DeepSeek 式），步骤 / 思考用 `surfaceRaised` 折叠卡 + 左侧 2px 状态色竖条；底部用量摘要 `micro` mono 数字 + 分隔点；滚动到底部按钮（内容超出且有滚动位时出现，28×28 圆形）。
- **全局提示**：顶部持久化警告条 = `warning` 12% 底 + `warning` 字 + 图标（不用 `.regularMaterial`）；底部一次性提示 = `surface` 胶囊 + 1px 边 + `shadowFloat`（不用 `.thickMaterial`）；错误 alert 保留系统，但文案与 `errorMessage` 统一用 `body` / `reading`。

**B. 画布面（`CanvasPane` / `BlockCardView` / `RelationLayer` / 浮层）**

- 背景 `canvasPaper`；点阵 / 网格若保留则用 `border` 5% 极淡点（可关，列 §9 #5）。
- **块卡**：重画 tint（3.2）；圆角沿用形状语义（card 8 / note 6 / quote 6 / pill 22 / code 8）；卡片 1px 边（不用 0.5）、阴影仅在有 zoom 变化时保留极弱一档或全去掉；悬停：边缘描边变 `accent` 40% + 显示右边缘连线手柄 / 右下缩放手柄（28×28 命中区）；选中：2px `accent` 环 + 外扩 3px `accentSoft` 晕；文本选中高亮用 `accent` 25%；块内 markdown 标题 / 加粗 / 链接换 `accentAction`。
- **画布标题胶囊**（左上）：`surface` 92% 不透明 + 1px 边 + `shadowFloat`，13 semibold 标题 + 标签 / 归档徽标；提供「双击改标题」（走既有 `renameCanvas` 命令，不新增写路径）。
- **缩放条**（右下）：一个 32 高胶囊，`surface` + 1px 边 + `shadowFloat`；按钮 28×28（− / 百分比 / + / 适应 / 1:1），百分比 12 mono 数字、悬停 `hover`、全部 `.help`；与 Agent 输入条留 12 间距，不重叠。
- **查找条**（右上，`⌘F` 时出现）：`surface` 浮层，字段 + 匹配数（mono）+ 上下箭头 + 关闭，样式与输入井一致。
- **Agent 输入条**（底部居中，唯一入口）：宽 `min(720, 可用宽 - 48)`；`surface` + 1px 边 + `shadowFloat` + 圆角 16；聚焦时 2px `accent` 30% 外环；左：附件 28×28（`paperclip`，hover）；中：多行输入 13（`body`）、占位 `textMuted`；右：识别结果 chip（`micro` / `accentSoft` 或 `warning` 10% 底）、模型 / 思考 chip（24 高，`surfaceRaised` 底、hover）、发送按钮 28 圆形（可发 `accentAction` + `onAccent` 箭头；不可发 `inputWell` + `textMuted`）；无 key 时发送位换成 `key.fill` 按钮（保持既有行为）；运行态 = 同样的卡形 + 进度文案 + 停止按钮，不再跳成另一套样式。
- **关系线**：默认 `textMuted` 55% 1.2px，悬停 / 选中 `accent` 1.8px；箭头与端点用小圆点；标签用 `surface` 小胶囊 + `meta`。
- **框选**：`selection` 10% 填充 + 1px `accent` 描边；光标 / 悬停提示用系统指针 + 统一 tooltip。

**C. 搜索面 / 提问面（`SearchPane` / `AskResultView`）**

- 背景改 `bgBase`；新增**居中阅读列**（`maxWidth: 720`，水平居中；窄窗时贴边留 20 padding）；顶部内容从「全宽堆叠」变成一列。
- 顶部页签「搜索 | 提问」：与全局模式切换同款胶囊但尺寸小一档（12pt），放在阅读列左上；搜索框：40 高 `surface` 卡片 + 1px 边 + 圆角 12，聚焦 `accent` 环，左侧放大镜、右侧清除；提问输入：多行 `surface` 卡 + 圆角 14、右下发送按钮；范围条：chips（canvas / 标签 / 归档）22 高，`meta` 字，选中 `accentSoft`，与结果区有清晰的 12pt 间距。
- **搜索结果**：行 = `surface` 卡（或列表行 + hover），`md` 圆角，1px 边；选中 / 当前行 `selected` + 左侧 3pt accent 条；标题 13 semibold、画布与标签 meta 11 tertiary、片段 12 regular（命中词 `accentAction` 半粗 + `accentSoft` 底）；键盘光标同步 visible；空态 / 索引损坏按 P6.3 统一。
- **提问结果**：回答正文 `reading`（14 / 1.62）直接在面上；`[n]` 引用 = `accentAction` 半粗 + `accentSoft` 胶囊；引用列表 = `surface` 卡，每行左序号（mono `accent`）、标题 13 semibold、来源 11 tertiary、hover 整行 `hover`；冲突警告 = `warning` 10% 底 + 图标 + 文案（不是纯黄条）；拒答 = `surfaceRaised` 卡 + 中性图标 + 固定文案 + 可操作项，**不用红色**（拒答是正常结果，不是错误）；底部模型 / 筛选摘要 = `meta` mono 数字 + dot 分隔；「复制回答」按钮放到回答底部右侧（hover 显现，复制成功变「已复制」1.5s）。

**D. 图谱面（`GraphPane`）**

- 背景 `canvasPaper`（与画布面同纸）；节点 = `surface` 卡 + 1px 边 + 圆角 12，标题 12 medium；选中 = 2px `accent` 环 + `accentSoft` 晕；悬停 = `hover` + 边 40% accent；归档 / 筛选弱化 40% 不透明；边默认 `textMuted` 50% 1.2px，选中关联 `accent` 1.8px；标签文本 `micro` `surface` 胶囊；摘要卡 `surface` + 1px 边 + `shadowFloat`；顶部筛选条改 chip 样式；图例（若加）用 `meta`。
- 收敛：把现在「工具栏 + 顶部筛选 + 浮动卡」叠在一起的注意力，统一为「顶部一行筛选 + 右上摘要卡 + 其余留给图」。

**E. 设置窗（`SettingsView` 及各设置页）**

- 窗口 `800×400` → **`900×680`（最小 780×520）**；左列 176 → 188，`List(.sidebar)` 保留系统行为但背景用 `bgSidebar`；右列 `bgBase`、padding 24、卡间距 16。
- 卡片：`surface`、圆角 12、1px `border`、无重阴影；卡头 `section`（13 semibold）+ `meta`（11 tertiary，行高 1.5）；行 = 左标题 13 semibold + 3pt + 说明 11 secondary，右控件；段间 `divider`。
- 控件统一高度：按钮 28、TextField 28、Segmented 26、Toggle 系统；所有破坏性操作（清空记录、重新生成等）保持二次确认。
- 各页重点：
  - 通用：外观三档分段；新建画布尺寸、打开自动适应沿用；
  - 模型：key 输入框 / 状态行按 `inputWell` + 成功 / 失败徽标；
  - 库内问答：四张卡标题层级统一，说明字号 11（不再 10 以下），恢复默认按钮放页尾右对齐；
  - 数据：路径 mono 12、统计只读数字 mono；P6.3 加「使用情况（本机）」卡；
  - 开放服务：`ServiceSettingsPage` 小字 10/11 统一提到 11/12；状态行图标 + 文字 + 颜色（`success` / `textSecondary` / `danger`）；口令 `mono` 12、遮蔽用 16 个 `•`；调用记录行高 30、来源应用 12 medium、徽标 10、展开区 12 reading；清空按钮 destructive 色；
  - 关于：标题 / 版本 mono / 仓库按钮；说明 11 secondary。
- 设置窗标题「设置」修正逻辑保留。

**F. 块外观弹层（`BlockAppearancePopover`）**

- 用 `surface` + 1px 边 + `shadowFloat` + 圆角 12；形状 / 底色 / 字号 / 对齐各段与设置卡一致；色块预览用新块 tint；当前选中 2px `accent` 环；键盘可点。

### 3.6 操作与体验细则

- **可发现性**：每个图标按钮 `.help`（含快捷键提示）；主要按钮 hover 变深一档、按下 opacity 0.85；禁用按钮保持可见但降对比 + 附近有原因说明（如无 key 的占位就带「去设置」）。
- **焦点**：文本框 / 列表 / 胶囊全部有 2px `accent` 30% 焦点环；Tab 顺序按视觉顺序；Esc 层级关闭保持既有行为（清空 / 退回画布）。
- **鼠标操作**：双击空白加块、缩放手柄、连线手柄、块菜单 `⋯` 悬停才显现；拖拽中光标切换（手形 / 十字）；终止拖拽阈值 4pt，避免误触。
- **动效**：hover 0.12s、面板 0.25s、提示 0.18s；列表 / 结果刷新不整体闪；`Reduce Motion` 时全部即时。
- **文案**：错误与限制统一「发生了什么 + 下一步」；不在 P6.1 重写空态与快捷键说明（留给 P6.3），但迁移时不得破坏现有空态逻辑与入口。
- **可访问性**：所有状态不只靠颜色（3.2 的语义色均配图标 + 文案）；图片 / 图标按钮有 accessibilityLabel；正文对比度 ≥4.5；支持系统字号不崩（布局允许换行）。

### 3.7 实施拆分（每步门禁绿、截图走查后再下一步）

| 步 | 内容 | 出口 |
|---|---|---|
| **P6.1a 主题基座** | 新增 `Theme/`（MangoTheme / MangoType / MangoComponents）；`BlockAppearance` 改读 token；设置窗改尺寸 / 卡片 / 字体迁移；外观三档保持 | 浅 / 深设置窗截图；grep 无裸 hex / 裸字号（设置范围内） |
| **P6.1b 工作台外壳** | `RootView` 三栏底 / 顶栏统一；左栏 `LibraryPane`；右栏 `InspectorPane`；顶部 / 底部提示；右栏开关移到工具栏 | 主窗口浅 / 深截图；最小窗不裁切 |
| **P6.1c 画布面** | `CanvasPane` 浮层（标题 / 缩放 / 查找）；`AgentInputBar`；块卡 / 选中 / 悬停 / 关系线 / 框选 | 画布场景截图；hover / 选中 / 拖拽手测 |
| **P6.1d 搜索 / 提问 / 图谱** | `SearchPane`、`AskResultView`、`GraphPane` 阅读列与卡片化 | answered / refused / 搜索 / 图谱截图 |
| **P6.1e 走查收口** | 全界面浅 / 深对照截图存档（`/tmp` 或 `docs` 附件）；对比度表复核；残余硬编码清理；`MANGOY_THEME_SHOWCASE` 走查口子（可选） | §7.1 视觉静态检查全过；§7.2 UI 手测清单过 |

---

## 4. P6.2 性能与代码审查（一起做）

### 4.1 性能：先测基线，再优化

**场景与测量**

| 场景 | 环境 / 输入 | 指标 | 出口 |
|---|---|---|---|
| 200 块画布拖拽 / 平移 / 缩放 / 框选 | 20 画布 / 200 块的固定基准库（新增 `MANGOY_PERF_LIB=1` 生成或脚本铺场），连续操作 5s | 平均帧率、>33ms 帧占比、最长卡顿 | **平均 ≥30fps**（P0 目标）；无 >200ms 卡顿 |
| 冷启动到首个画布可操作 | 同一基准库，清系统缓存后连开 3 次取中位 | 启动耗时 | 记录基线；优化后不回归（建议目标 ≤1.5s，基线后冻结） |
| 搜索输入 → 结果刷新 | 200 块 / 20 画布，连续输入 5 个中文词 | 按键到结果刷新耗时（p50 / p95） | 基线后定目标；不得整屏卡顿；输入不丢字 |
| 提问进度 / 取消 | 假 completer 或真模型 | 主线程是否可交互、取消是否即时 | 取消 200ms 内回 idle；进度不阻塞画布 |
| 图谱 20 / 50 节点布局与切换 | 基准库 | 布局耗时、切面帧率 | 基线后定目标 |
| 开放服务设置页 50 条调用刷新 | `calls.jsonl` 50 条，页停留 10s | 主线程占用 / 是否掉帧 | 不动主工作台；轮询可暂停于页面不可见 |
| 大画布导入 / 打开 | 已有 200 块场景 | 首帧 / 适应内容时间 | 基线记录 |

- 测量工具：Instruments（Time Profiler / Points of Interest + os_signpost）、Core Animation FPS、`CFAbsoluteTime` 打点（DEBUG 走查口子把耗时写 `AgentSession.debugLog` 或独立 `perf.log`，不写画布事件流）；结果记入 §11 的基线表（优化前 / 后各一列）。
- 先建基准，再动手；每次优化只动一个热点并复测，防止「体感变好但数据没变」。

**热点假设与对应手段（按 profiling 结果取舍）**

| 假设 | 检查点 | 可能手段 |
|---|---|---|
| 平移 / 缩放导致所有块重算 body | `CanvasPane` / `BlockCardView` | 视口裁切（只渲染视口内 + 缓冲区的块）、把 zoom / pan 放在轻量 transform 层、`Equatable` 子视图、避免父状态变化触发全量 `ForEach` |
| 搜索每键全量查询 + 重建 UI | `WorkspaceModel.scheduleSearch` / `SearchPane` | 去抖（约 120ms）+ Task 取消 / generation 校验；结果差量更新；FTS 查询可放后台，主线程只回填结果 |
| 主线程同步 SQLite / 文件 IO | `Projection`、`CallLogStore`、`CanvasStore` | 只读查询脱离主线程（actor / Task.detached），写仍回 `@MainActor`；调用记录读取改增量 / 分页 |
| 图谱布局 / 关系层重算 | `GraphPane`、`GraphModel`、`RelationLayer` | 缓存布局结果按 revision 失效；关系线只画可见边；暂缓非可见节点 |
| 右栏大对象频繁发布 | `AgentSession` 1,222 行 | 拆分 `@Published` 粒度（步骤变化不重绘整个历史）；大列表 `LazyVStack` 保持 |
| 启动同步做索引 / 统计 | `mangoyApp` / `CanvasStore` | 统计延后到用到时；启动仅加载首屏所需；投影损坏时仍走既有重建 |

### 4.2 代码审查：范围、清单、处理

**范围**：`mangoy/` 全部 23 个文件（约 9k 行）+ `MangoYCore/Sources/` 关键路径（`Store` / `Projection` / `Search` / `RAG` / `Service` / `Agent`，约 11k 行）+ 测试覆盖缺口。测试本身也审（是否存在只测 happy path / 断言过弱）。

**审查清单（逐项过，结论记入 §11）**

1. **架构纪律**：Core 无 SwiftUI / AppKit 依赖；视图不私藏块状态；写路径只走 `CanvasCommand` → `ChangeSet`；问答 / 服务不写画布事件流；`@MainActor` 边界清晰；服务 / RAG 的并发（actor / Sendable / 锁）无数据竞争。
2. **正确性与错误路径**：失败是否保留用户成果；try/catch 是否吞错；强解包 / 强制 cast（`!` / `try!` / `as!`）清单；边界值（空集合、超长文本、坏 JSON、端口、标签已删）；读盘损坏降级。
3. **状态与并发**：`@Published` 风暴 / 依赖环；`Task` 泄漏 / 取消；通知 / monitor 是否成对移除；退出清理；切换外观 / 窗口不丢 `@State` 之外的模型状态。
4. **性能可维护性**：重复计算、N+1 查询、每次 body 重建重对象、大文件职责过载（`AgentSession`、`WorkspaceModel`、`GraphPane` 是否可拆）。
5. **死代码与一致性**：未用函数 / 常量 / 开关；重复 helper；命名与文件组织；注释与实现漂移（尤其 P5 文档口径）。
6. **测试缺口**：P5.2 关键路径有没有回归盲区（例如 `LocalService` 并发 busy、`LoopbackServer` 解析边界——可纯函数拆出测试）；每个修掉的 P0/P1 bug 先补一条会红的测试。
7. **隐私与安全**：token / key / 查询不进日志、错误、调用记录；服务默认关闭、仅 127.0.0.1、只读；指标埋点不记原文、不联网。
8. **构建健康**：warnings=0；无新增 suppression；门禁两步全绿。

**分级与处理**

- **P0（会坏数据 / 崩 / 泄露 / 明显错误）**：P6.2 内必须修 + 补测试 + 造红验证。
- **P1（可维护性 / 明显体验或性能缺陷 / 测试盲区）**：P6.2 内修；确实不修的写明理由与后续步。
- **P2（风格 / 命名 / 小重构）**：只记录，不阻塞；可顺手修，不扩大范围。
- 产出：审查发现表（文件 / 位置 / 问题 / 级别 / 处理 / 验证）写入 §11；修改前后都跑门禁；性能敏感修改复测基线。

### 4.3 实施拆分

| 步 | 内容 | 出口 |
|---|---|---|
| **P6.2a 基线** | 建 200 块基准场景；记录启动 / 搜索 / 拖拽 / 图谱 / 设置页基线；出热点名单 | 基线表入 §11；热点按证据排序 |
| **P6.2b 代码审查** | 按清单过 App + Core；列 P0/P1/P2；先修 P0 并补测试 | 审查发现表；P0 清零；warnings=0 |
| **P6.2c 性能修复** | 只修 profiling 证明的热点；每项前后复测 | 200 块 ≥30fps；其余不回归；全门禁绿 |
| **P6.2d 复核** | 全量门禁 + 截图回归（UI 未被性能改动破坏）+ 文档记录 | §7.1 性能与审查项全过；§11 落地记录 |

---

## 5. P6.3 快捷键、空态、本地指标埋点（最后做）

### 5.1 快捷键：先盘点，再补发现入口

**现状**：已有 ⌘Z / ⇧⌘Z（撤销 / 重做）、⌘N（新建画布）、⇧⌘T（新建文本块）、⌘D（复制）、⌘A（全选）、⌘F（画布查找）、⌘C/X/V、⌃1/2/3（画布 / 图谱 / 搜索）、⇧⌘F（全局搜索）、⌘0 / ⌘1（缩放相关，需核对与 ⌃1 冲突）、⌥⌘I（右栏）、⌘G / ⇧⌘G（查找下一个 / 上一个）、Delete；输入条 ↔ 提交 / Esc 取消；`⌘,` 设置；提问 `⌘↵`。

**要做**

1. **审计**：列出全部菜单命令与局部快捷键，核对重复 / 冲突（尤其 `⌘1` 缩放与 `⌃1` 模式、`⌘F` 画布查找与 `⇧⌘F` 全局搜索、Esc 在不同覆盖层的层级）；局部 `keyMonitor` 与菜单快捷键是否重复触发（空格平移等）。
2. **单一来源**：App 层加 `ShortcutCatalog`（分组 + 动作 + 键位 + 说明），菜单 `.keyboardShortcut` 与展示的快捷键一览都从这里取，避免文案与实现漂移。
3. **发现入口**：菜单栏「帮助 → 快捷键一览」+ 主窗 `⌘/`（或帮助菜单）打开一个右侧浮层 / sheet，按「通用 / 画布 / 块 / 输入条 / 搜索与提问」分组列出；图标按钮的 `.help` 继续显示各自快捷键。
4. **补齐一致行为**：中心焦点在文本输入时快捷键不误触（如 ⌘A 优先选字）；不可用命令禁用而非静默失败；面板打开时 Esc 关闭面板而不是清空内容。
5. 不强行增加新快捷键；只补明显缺口（例如如果能不冲突，「适应内容」给 `⌘9` 之类，列 §9 拍板）。

### 5.2 空态：一套组件，逐面补齐

- 新增 `EmptyStateView`（`Theme/MangoComponents.swift`）：`symbol`（线性 SF Symbol，30pt，`accent` 55% 或 `textMuted`）+ `title`（15 semibold）+ `detail`（12 secondary，最多两行）+ 一个主按钮（`accentAction`，无则省略）+ 可选次级动作 / 小提示。背景不铺插画；居中偏上，不压住主要导航。
- 覆盖场景：
  - 左栏：还没有画布（主按钮「新建画布」）、没有匹配的画布（清空搜索）；
  - 画布：未选画布 / 没有画布；画布有但 0 块（主操作「新建文本块 ⇧⌘T」+ 提示双击空白 / 粘贴 URL / 拖入 md）；
  - 搜索：初始（提示关键词 / 范围）、无结果（换词 / 范围）、索引损坏（重建索引按钮，沿用既有重建命令）；
  - 提问：未提问（提示示例问题）；拒答 / 失败沿用 P5 结果卡（不算空态）；
  - 图谱：没有画布、没有关联（去画布建边）、筛选后为空（清空筛选）；
  - 右栏：还没有对话（现有文案升级，说明会按轮保留）；
  - 设置：数据页使用情况暂无（等 P6.3 指标一起）、开放服务最近调用「暂无」（升级为小号空态行）。
- 文案口径：**简短、直白、给下一步；一点温度但不卖萌**（例：「这里还空着——先建一张画布，或把一段话贴进底部输入条」）。不动既有业务空态逻辑（搜索范围 / 禁用解释等），只换表现。

### 5.3 本地指标埋点：五项行为信号（不联网）

**原则**：只在本机；只记事件与 ID，不记 query / 正文 / 来源 URL / 口令 / Key；不写画布事件流（不是真相、不参与 D1 重放）；写失败静默不打断主流程；用户可查看、清空；没有任何网络上报。

**存储**：`~/.mangoy/metrics/events.jsonl`（append-only，支持 `MANGOY_HOME`），`MetricsStore`（actor，坏行跳过，>1MB 保留最近 2000 条，`clear()`）。事件形状（最小字段）：

```swift
struct MetricEvent: Codable, Sendable {
    let id: UUID
    let at: Date
    let kind: Kind      // inputSubmitted / canvasGenerated / searchSubmitted / resultOpened / canvasOpened / canvasCreated
    let canvasID: String?   // 仅 ID，不写标题
    let sessionID: UUID?    // 仅检索会话关联用
    let tab: String?        // "search" | "ask"
    let source: String?     // "library" | "search" | "ask" | "graph" | "launch" | "agent"
}
```

**五个信号的统一定义**（Core `MetricsCalculator`，输入 `[MetricEvent]`，纯函数，可单测）：

1. **输入成功转成画布的比例** = `canvasGenerated` 次数 / `inputSubmitted` 次数（`inputSubmitted` 在底部输入条提交且真正进入处理时记；`canvasGenerated` 在该轮成功结束且 ChangeSet 至少新增一块 / 新建画布时记；取消 / 失败不计分子、计入分母）。
2. **生成后继续编辑的比例** = 生成后 7 天内出现人工编辑（`events.jsonl` 中 `origin = human` 且不是创建那一步）的生成画布数 / 生成画布总数。由 `canvasGenerated` 的 canvasID + 事件流派生。
3. **多轮修改任务完成率** = 同一画布上连续 ≥2 轮 Agent 修改（本轮之前该画布已有过 Agent 修改、且中间未新建画布）中，最后一轮 `agent-trace` 为 `outcome = done` 且之后 24h 内没有被 `undo(target:)` 撤销的任务数 / 全部多轮修改任务数。从 `agent-trace.jsonl` + `events.jsonl` 派生。
4. **检索后跳转到来源的比例** = 有至少一次 `resultOpened`（点搜索结果、点提问引用、点「相近内容」）的 `searchSubmitted` 会话数 / `searchSubmitted` 会话数（会话 = 一次搜索提交或提问提交，`sessionID` 关联到结果页离开或下一次提交）。只算跳转行为，不算停留。
5. **每周被重新打开的画布数** = 每个 ISO 周内被 `canvasOpened` 且创建时间早于该周的 distinct canvasID 数（`canvasOpened` 在用户打开已有画布时记，来源包括左栏 / 搜索 / 提问引用 / 图谱 / 启动恢复）。

**记录点（App 层，只埋这六处）**：`WorkspaceModel`（打开画布、新建画布、提交输入条、搜索 / 提问提交、结果跳转）与 `AgentSession`（一轮成功生成画布）。所有记录走 `MetricsStore.record` 异步 fire-and-forget，不阻塞 UI。

**展示**：设置 → 数据新增卡片「使用情况（仅本机）」：显示五项信号（近 7 天；无样本显示「暂无样本」而不是 0 造成误解），每项标题 + 数值 + 一句口径说明（折叠）；底部小字「只存本机 `~/.mangoy/metrics/events.jsonl`；不记录问题正文与口令，不联网」+「清空统计」二次确认 +「复制摘要」。

**验证**：新增 Core `MetricsTests`（用构造事件夹具 + 页面级时间断言五条公式、周界、7 天窗口、撤销扣减、坏行跳过、清空；断言序列化结果不含 query/token 等键；先造红后转绿）；App 走查用 DEBUG 口子产生事件并从设置页读回；`grep` 验证 `~/.mangoy` 下无网络上报调用。

### 5.4 实施拆分

| 步 | 内容 | 出口 |
|---|---|---|
| **P6.3a 快捷键** | 审计表；`ShortcutCatalog` + 菜单接入；快捷键一览浮层；冲突修复 | §7.1 快捷键静态表过；手测每个键可用、文本焦点不误触 |
| **P6.3b 空态** | `EmptyStateView`；逐面替换；文案定稿 | 每个场景浅 / 深截图；空态都有下一步 |
| **P6.3c 本地指标** | Core `Metrics/`（Model / Store / Calculator）+ `MetricsTests`（造红）+ App 记录点 + 设置数据页使用情况卡 | §7.1 指标单测全绿；设置页五项信号可读；无网络、无原文 |

---

## 6. 责任划分与新增文件

| 模块 | 归属 | 新增 / 改动 |
|---|---|---|
| 主题 token / 组件 / 字体 | App `mangoy/Theme/` | `MangoTheme.swift`、`MangoType.swift`、`MangoComponents.swift`（新增） |
| 外观 | App `SettingsView` / `RootView` | 复用 `AppAppearance`（保留 `ui.appearance` 值域）；主题 token 动态解析 |
| 块色板 | App `BlockAppearance.swift` | 改读 token；形状语义不变 |
| 各面视图 | App `mangoy/*.swift` | 替换硬编码字体 / 颜色 / 材质 / 圆角 / 间距为 token |
| 性能测量口子 | App `RootView` / `mangoyApp` | DEBUG `MANGOY_PERF_LIB` / `MANGOY_PERF_LOG`（不写画布事件流） |
| 快捷键 | App `mangoyApp` + 新 `ShortcutCatalog.swift` / 帮助浮层 | 菜单与一览共用同一数据 |
| 空态组件 | App `Theme/MangoComponents.swift` | 各面接入 |
| 本地指标 | Core `MangoYCore/Sources/MangoYCore/Metrics/` + App 记录点 + 设置数据页 | `MetricEvent.swift`、`MetricsStore.swift`、`MetricsCalculator.swift` + `MetricsTests.swift` |
| pbxproj | `mangoy.xcodeproj/project.pbxproj` | 新 App 文件按既有四处登记 |

---

## 7. 验收清单

### 7.1 可自动 / 静态验证

1. **门禁**：`./scripts/gate.sh` → Core 单测全绿（P6 结束应 ≥ 348 + 指标 / 审查新增用例）、App 构建 warnings=0。
2. **硬编码守卫**（grep 规则）：`mangoy/` 除 `Theme/` 与 `BlockAppearance.swift` 外无 `Color(hex` / `NSColor(hex` / `.font(.system(size:`（画布块按 zoom 计算的字号处例外，白名单写明）；无 `.regularMaterial` / `.ultraThinMaterial` / `.thickMaterial` 手写材质；无 `Color.accentColor`。
3. **字号下限**：界面源码中 `.font(.system(size:` 的字号集合 ⊆ {10, 11, 12, 13, 14, 15, 22}（mono 同表 11/12）；无 7 / 8 / 9 / 9.5 / 10.5 / 11.5。
4. **对比度表**：§3.2 的浅 / 深 token 对比度在迁移后复核通过（正文 ≥4.5:1；非正文 / 图标 ≥3:1；浅色主按钮白字 ≥4.5:1；深色主按钮深字 ≥4.5:1）。
5. **性能**：200 块基准库连续拖拽 5s 平均 ≥30fps；无 >200ms 卡顿；冷启动 / 搜索 / 图谱记录基线且优化后不回归（基线表入 §11）。
6. **审查**：P0 清零；P1 全部处理或写明不修理由；所有修复有测试或手测记录；warnings=0；无新增 `TODO` / `FIXME`。
7. **快捷键**：`ShortcutCatalog` 无重复键位；菜单快捷键与一览表一致；文本输入时 ⌘A / ⌘C / ⌘V / ⌘Z 行为不被抢。
8. **本地指标**：`MetricsTests` 覆盖五条公式、7 天 / ISO 周边界、撤销扣减、坏行跳过、清空、序列化无敏感字段；测试先造红后转绿（D8）。
9. **隐私**：`~/.mangoy/metrics/events.jsonl` 无正文 / query / token / key；全仓无新增网络上报代码；服务 / RAG 既有 token 零落盘断言仍绿。

### 7.2 真机手测（本机未授权辅助功能，鼠标 / 键盘交互需人工点）

1. 设置 → 通用：切浅色 / 深色 / 跟随系统，主窗 + 设置窗 + 弹层即时换色、无残留旧色块；跟随系统随 macOS 外观变化。
2. 主工作台：左栏选中、悬停、搜索、归档切换、标签 chip、右键菜单；右栏开关在工具栏且画布不再有浮层遮挡。
3. 画布：200 块基准库拖拽 / 平移 / 缩放 / 框选 / 连线 / 缩放条 / 标题双击改名 / 查找条；选中、悬停、拖拽手柄反馈清楚。
4. 输入条：聚焦环、识别 chip、模型 / 思考 chip、发送 / 停止、无 key 时「去设置」；运行态与空闲态同一卡形。
5. 搜索 / 提问：阅读列宽、键盘上下选择、命中高亮、点引用跳回、回答 `[n]`、冲突 / 拒答 / 失败卡在浅 / 深下的可读性。
6. 图谱：20 节点布局、选中、拖拽、建边删边、摘要卡、筛选；节点 / 边在浅 / 深下可辨。
7. 设置六个分类：窗口尺寸不拥挤、卡片 / 行 / 控件对齐、服务页状态 / 口令 / 调用记录 / 清空确认在浅 / 深下可读。
8. 快捷键一览：菜单「帮助 → 快捷键一览」/ `⌘/` 打开、分组、Esc 关闭；逐项核对常用键。
9. 空态：逐面触发（无画布、0 块、搜索无结果、提问未问、图谱空、右栏无对话、服务无调用）均有下一步；浅 / 深截图存档。
10. 本地指标：做一轮新建画布 / 编辑 / 搜索点击 / 跳回 / 再打开；设置数据页五信号变化符合预期；清空后归零；文件里无 query 原文。

---

## 8. 风险

| 风险 | 判断 | 处置 |
|---|---|---|
| 大改 UI 引入回归（布局裁切、命中区错位、拖拽失灵） | 高 | 分步迁移（主题 → 外壳 → 画布 → 内容面）；每步门禁 + 浅 / 深截图；最小窗检查；交互用例手测；Core 不动 |
| 迁移遗漏（旧色 / 旧字号残留导致「半新半旧」） | 中 | grep 守卫入 §7.1；做完一遍全仓扫；逐渐替换而不是重写视图 |
| 新配色对比度不达标 / 深色刺眼或发灰 | 中 | §3.2 已按 WCAG 算过；实现后复核表 + 真机截图；深色用墨蓝底不是纯黑 |
| 小肥鱼风格被过度解读为卖萌 / 彩色贴纸 | 低 | 原则 10 明写：只取配色、纸感、圆润与语气；不做角色 / 插画 |
| 性能优化找不到有效热点（只测了没变） | 中 | P6.2a 先量后改；按证据排序；一次一个热点并复测；不搞大重构 |
| 代码审查范围蔓延 / 修过头 | 中 | 按 P0 / P1 / P2 分级；P0 必须修，P1 修或写明理由，P2 只记录；每个修复有测试或手测；文档记录 |
| 主题改动与 P6.2 性能改动互相干扰 | 中 | 严格按顺序：P6.1 收口后进 P6.2；性能改完再跑 UI 截图回归 |
| 捷径 / 快捷键与系统或文本输入冲突 | 中 | 清单审计；文本焦点优先；快捷键一览单一来源；人工点验 |
| 本地指标泄露隐私 / 变相遥测 | 高 | 只记 ID / 枚举 / 时间；不记 query / 标题 / URL / 口令 / key；不联网；设置页写清口径；测试断言序列化无敏感键；可清空 |
| 指标埋点拖慢主流程 | 低 | 异步 fire-and-forget；写失败静默；文件超限裁剪；主流程不 await |
| 字体依赖系统导致跨机器差异 | 低 | 只用系统字体与等宽回退；不打包商业字体；必要时再拍板 JetBrains Mono |

---

## 9. 待拍板（每条带我的建议）

1. **主色方向（2026-12-15 已确认参考 DeepSeek 小肥鱼风格）**：建议**鲸蓝 #4D6BFE（选中 / 图标）/ #3056F5（主操作）/ 纸白 #F6F7FB / 深海墨蓝 #0B0D14** 作为 MangoY 新主色，替换系统蓝；`BlockAppearance` 的 7 个 tint 保留语义并降饱和重画。若你更想保留一点 MangoX 的「紫调」只做点缀，也请说——默认按纯鲸蓝。
2. **外观档位**：建议保留 `跟随系统 / 浅色 / 深色` 三档（复用 `ui.appearance`，老用户值不动）；**不加** MangoX 的 EVA 式第四档固定皮肤（那是 MangoX 专属）。若想要一个「深海」固定档（等同深色 + 鲸蓝），可另说。
3. **字体方案**：建议 UI 用系统 SF Pro + PingFang SC、等宽用系统 SF Mono / `.monospaced`（零字体依赖）；是否像 MangoX 打包 JetBrains Mono 做代码块字体？建议先不打包，若你看重代码块观感再加（OFL 许可，约 300KB）。
4. **设置窗尺寸**：建议 `800×400` → **`900×680`**（最小 780×520），左列 188；与 MangoX 的 920×780 接近但不照搬。
5. **画布纸面与点阵**：建议 `canvasPaper #F8FAFE`（比窗口纸略亮）+ 极淡点阵（可关）；若你想要「纯白画布」更像纸，也可选纯白，但块卡边界会更弱，需要靠描边加深。默认按 `#F8FAFE`。
6. **右侧 Agent 栏去留 / 宽度**：保持 304 宽、可收起，但去掉材质改实底；不改成 MangoX 的对话主界面（MangoY 画布是主角）。宽度留 304 是否够，走查后再定。
7. **快捷键一览入口**：建议「帮助 → 快捷键一览」+ `⌘/`；是否再加一个新快捷键（如 `⌘9` 适应内容）由你定，默认不加新键只整理现有。
8. **空态语气**：建议「简短直白 + 一点温度」，不做吉祥物大插画；空态图标统一线性 SF Symbol（如 `tray` / `square.and.pencil` / `magnifyingglass`），不画小肥鱼。
9. **指标展示位置与默认**：建议放 **设置 → 数据** 内的「使用情况（仅本机）」卡（不新增分类）；默认本地记录开启（否则没有样本），提供「清空统计」；是否还要「关闭统计」开关？建议加一个（尊重不想被记录的用户），默认开。
10. **指标口径细节**：第 2 条「生成后继续编辑」按 7 天窗口、第 3 条「多轮完成」按 24h 内未被撤销——窗口长度与「完成」定义见 §5.3，如有不同意见现在改；否则按此实现先跑起来。
11. **代码审查是否允许顺手改结构**：建议允许修 P0/P1（含拆 `AgentSession` / `WorkspaceModel` 大文件中的必要部分），但不做架构重写；性能改动只按 profiling 证据做。
12. **是否加主题走查口子**：建议加 DEBUG `MANGOY_THEME_SHOWCASE=1`（一屏展示色板 / 字阶 / 控件，浅深切换）便于截图验收；仅 DEBUG 生效，Release 不编译。

---

## 10. 开工顺序（每步门禁绿再下一步）

| 步 | 内容 | 出口 |
|---|---|---|
| **P6.1a** | 主题基座（Theme / Type / Components）、块色板迁移、设置窗尺寸与卡片、硬编码守卫 | 浅 / 深设置窗截图；grep 守卫通过（范围内） |
| **P6.1b** | 工作台外壳（RootView / LibraryPane / InspectorPane / 提示条 / 右栏开关入工具栏） | 主窗浅 / 深截图；最小窗不裁切 |
| **P6.1c** | 画布面（CanvasPane 浮层 / BlockCardView / RelationLayer / AgentInputBar） | 画布交互与截图；拖拽 / 选中 / 悬停手测 |
| **P6.1d** | 搜索 / 提问 / 图谱（SearchPane / AskResultView / GraphPane） | answered / refused / 搜索 / 图谱截图 |
| **P6.1e** | 全量视觉走查与截图存档、对比度复核、残余清理 | §7.1 视觉项全过；§7.2 1–7 手测过 |
| **P6.2a** | 性能基线（200 块基准库、启动 / 搜索 / 拖拽 / 图谱 / 设置页） | 基线表入 §11；热点名单 |
| **P6.2b** | 代码审查（清单 1–8；出 P0/P1/P2 表；先修 P0 + 补测试） | P0 清零；审查表入 §11；warnings=0 |
| **P6.2c** | 性能修复（按热点；每项前后复测） | 200 块 ≥30fps；其余不回归 |
| **P6.2d** | 复核：全门禁 + 截图回归 + 文档 | §7.1 性能 / 审查项全过；§11 记录 |
| **P6.3a** | 快捷键审计 + `ShortcutCatalog` + 快捷键一览 + 冲突修复 | §7.1 快捷键表通过；手测可用 |
| **P6.3b** | 空态组件与逐面接入 | 各空态浅 / 深截图；§7.2 #9 过 |
| **P6.3c** | Core `Metrics/`（含 `MetricsTests` 造红）+ App 记录点 + 设置数据页使用情况卡 | §7.1 指标单测全绿；§7.2 #10 过 |
| **P6.3d** | 收尾：文档 / CHANGELOG / README、门禁全绿、停下等拍板 commit | §7.2 全表过；门禁绿后停下 |

---

## 11. 落地记录

### P6.1a（主题基座 + 设置窗迁移，2026-12-15）

**新增 / 改动文件**
- 新增 `mangoy/Theme/MangoTheme.swift`（色板 / 间距 / 圆角 / 度量 / 动效 / 阴影 + `MangoTheme.Block` 块 tint 动态色对）、`MangoType.swift`（字阶 + `mono`）、`MangoComponents.swift`（`MangoCard` / `MangoDivider` / `SettingsCardHeader` / `SettingsRow` / `settingsCard`）；已登记 `mangoy.xcodeproj/project.pbxproj`（新增 `Theme` 组）。
- `mangoy/BlockAppearance.swift`：`palette(_:dark:)` 改读 `MangoTheme.Block` 动态色对（保留原签名）；`BlockBackground` 选中改 2px `accent` + `accentSoft` 柔光；删除本文件私有 `hex`。
- 设置窗：`SettingsView.swift`（左列 188 + 自绘选中行、右列 `bgBase` / padding 24 / 卡间距 16、窗口 900×680、最小 780×520）、`DeepSeekSettingsView.swift`、`RAGSettingsPage.swift`、`ServiceSettingsPage.swift`（字号 10/11 → 11/12、口令 mono 12、调用记录来源 12 medium、清空按钮 destructive、输入框改 `inputWell` + 1px 边）；`SettingsView` 尾部共用组件移入 `Theme/MangoComponents.swift`。

**定位修正（用户走查反馈）**
- 旧设置窗沿用之前 800×400 的 `NSWindow Frame` 存档，放大成 900×680 后会偏到屏幕右侧/上方。现每次打开在 `onAppear` 里按内容尺寸 900×680 显式计算窗口 frame 并居中到主屏 `visibleFrame`（实测 X=510 / 宽 900，横纵居中），同时设 `contentMinSize = 780×520`。
- 设计稿原写「`List(.sidebar)` 保留系统行为」；实走查发现系统实心蓝高亮与工作台左栏的 `selected` 柔底 + 3pt accent 竖条不一致，改为同样的自绘选中行（偏离点记录在此）。

**grep 守卫（范围内）**
- `SettingsView` / `DeepSeekSettingsView` / `RAGSettingsPage` / `ServiceSettingsPage` / `BlockAppearance` 无 `Color(hex` / `Color(nsColor:` / `.font(.system(size:` / `Color.accentColor` / 材质。
- 全仓 `mangoy/*.swift`（不含 `Theme/`）已无 `Color.accentColor` / `Color(nsColor:` / 材质；仅 `BlockCardView.swift` 保留按 `zoom` 计算的 `.font(.system(size: … * zoom))`（设计允许的例外）。

**验证**：门禁 step1 348 cases 绿、step2 warnings=0；浅 / 深设置窗（通用、模型、库内问答、开放服务）与工作台截图走查通过。

### P6.1b–d 提前并行（用户反馈「工作台和 settings 不搭」后一次性铺齐）

为消除设置窗已换鲸蓝纸而主工作台仍是旧灰/旧强调色的割裂，提前把三栏壳与三个面迁到同一套 token（布局大改仍按原计划留 P6.1c/d 后续精修）：

- **外壳（P6.1b）**：`RootView.swift`（左 244 / 右 304、`divider` 1px 分隔、右栏开关移入工具栏 trailing、顶部持久化警告改 `warningSoft` + 图标、底部提示改 `surface` 胶囊 + `shadowFloat`、模式切换胶囊 `inputWell` + 选中 `accentSoft`/`accentAction`）；`LibraryPane.swift`（40pt 页头 + 画布计数、搜索框 `inputWell` 圆角 10、标签 chip 22 高、列表行 34 高 + 选中 `selected` + 3pt accent 竖条 + hover、底部双 tab 等宽）；`InspectorPane.swift`（`bgSidebar` 实底、40pt「对话」标题 + 收起按钮、用户句 `userBubble`、TraceRow 状态色竖条、用量 mono 10）；`AgentInputBar.swift`（`surface` 圆角 16 + 1px 边 + `shadowFloat`、聚焦 2px accent 30% 环、发送按钮 28 圆形 `accentAction`/`onAccent`、运行态同一卡形）。
- **画布面（P6.1c 部分）**：`CanvasPane.swift`（`canvasPaper`、标题胶囊 / 缩放条 / 查找条 / 关联面板改 `surface` + 边 + `shadowFloat`、框选用 `selected` + `accent`）；`BlockCardView.swift`（手柄 / 连接点 / 分组边改 token，zoom 字号按设计保留）；`RelationLayer.swift`（线默认 `textMuted` 55% 1.2px、选中 `accent` 1.8px、标签胶囊 `surface`）；`BlockAppearancePopover.swift`（面板内按钮 / 色块环改 token）；`MarkdownRender.swift`（勾选 / 链接改 `accent` / `accentAction`）。
- **搜索 / 提问 / 图谱（P6.1d 部分）**：`SearchPane.swift`、`AskResultView.swift`、`GraphPane.swift` 颜色 / 字阶 / 底色 / 卡片迁到 token（搜索面 `bgBase` + `surface` 搜索卡 + 结果行选中柔底左竖条；回答正文 `reading` 14 / 行距 6、引用 `[n]` accent、冲突 / 失败告警 `warningSoft`、来源卡 `surface`；图谱 `canvasPaper` + 节点 `surface` 圆角 12、边 `textMuted`、筛选 chip / 摘要卡 token）。**未做**：搜索 / 提问居中 720 阅读列、图谱顶部筛选条合并与摘要卡信息收敛、块 hover 手柄等版式级重排，留 P6.1c/d 精修。

**验证（本段）**：门禁 step1 348 cases 绿、step2 warnings=0；主窗浅 / 深、图谱浅色、搜索浅色、设置窗深色截图走查；全仓 grep 守卫通过（仅块内 zoom 字号例外）。屏幕坐标为 1920×1080 主屏实测。

**未做 / 遗留（P6.1c–e）**：块 hover `accent` 40% 描边 + 右边缘手柄 / 缩放手柄 28×28 命中区；搜索 / 提问居中阅读列与范围条细化；图谱筛选条收敛与图例；设置页外观三档切换后的即时截图复核；`Reduce Motion` 全量降级；对比度数值复核与 §7.1 守卫脚本固化；截图存档。

### P6.1c/d 版式精修（commit `1b6870c` 之后，2026-12-15）

**P6.1c 画布面**
- `BlockAppearance.swift`：`BlockBackground` 新增 `hovering` 参数；悬停未选中描边 `accent` 40%、`lineWidth` 1px，选中保持 2px `accent` + 4pt `accent` 28% 晕。
- `BlockCardView.swift`：传入 `hovering`；连线手柄命中区扩到 28×28（`offset(x: 5)`）；新增右下缩放手柄（悬停且未选中 / 非分组 / 非编辑时显示 7pt `accent` 方块，28×28 命中区，复用 `resizeGesture(.bottomRight)`）。
- `CanvasPane.swift`：标题胶囊双击进入重命名（`alert` 单行输入 → `model.rename(canvas.id, to:)`，空名不保存）。
- `AgentInputBar` 宽度已由外层 `padding(.horizontal, 24)` + `.frame(maxWidth: 720)` 实现 `min(720, 可用宽-48)`，无需改动。

**P6.1d 搜索 / 提问 / 图谱**
- `SearchPane.swift`：内容收敛到居中阅读列 `maxWidth: 720`（窄窗左右各 20 padding）；结果列表间距 4、每行为 `surface` 卡（1px 边，选中 `selected` + `accent` 35% 边 + 左 3pt `accent` 条）；命中词加 `accentSoft` 底。
- `AskResultView.swift`：`[n]` 引用与命中词改 `accentSoft` 底胶囊；复制回答点击后按钮文案变「已复制」并以 `success` 色显示 1.5s（不再用 `model.flash`）；拒答正文包进 `surfaceRaised` 圆角 12 卡片 + 1px 边，标题 `info.circle` 中性图标（不用红）。
- `GraphPane.swift`：节点新增 hover（背景 `surfaceRaised`、描边 `accent` 40%）；选中节点 `accent` 2px 边 + 晕影半径 6；归档 / 筛选弱化到 0.40；边宽实线选中 1.8 / active 1.6 / 默认 1.2，虚线选中 1.8。
- 与设计稿差异：复制按钮常显（未做「hover 才显现」，避免隐藏操作）；图谱顶部已收成「筛选输入 + 范围 chips + 右侧计数 / 排序」一行 + 右上摘要卡，但未再加图例，摘要卡仍是「打开画布 / 关联」动作 + 标签信息；提问输入本就用 `TextField(axis: .vertical)` 多行、单行时呈现 40 高，未强行固定两行高度。

**动效降级（提前纳入）**
- `Theme/MangoTheme.swift`：`Motion.reduceMotion`（`NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`）与 `Motion.run(_:_:)`；`InspectorPane.swift`、`RootView.swift`、`mangoyApp.swift` 三处右栏开关改为 `MangoTheme.Motion.run(...)`，Reduce Motion 下直接切换。当前全仓仅此一处过渡动画。

**走查与门禁**
- 截图（`MANGOY_HOME=/tmp/mangoy-p61c MANGOY_DEMO=1`，窗口 1285×809 @2x，裁剪后核对）：主工作台浅色、搜索面浅 / 深（`MANGOY_SEARCH_QUERY=信息`，720 居中列 + 选中结果卡 + 命中高亮）、图谱选中态（`MANGOY_MODE=graph MANGOY_GRAPH_SELECT=1`）、提问 answered / refused（本地假 DeepSeek 服务 + `MANGOY_FAKE_KEY` + `MANGOY_API_BASE` + `MANGOY_ASK`）。深色走查用 `defaults write moofs.mangoy ui.appearance dark`，结束后已 `defaults delete`。
- hover 手柄（连线 / 缩放）与双击标题为代码核对 + 编译通过，未在静态截图中触发鼠标悬停。
- 门禁：step1 PASS 348 cases、step2 PASS warnings=0（`GATE GREEN`）。

**未做 / 遗留（P6.1e）**：对比度数值复核与 §7.1 守卫脚本固化；全界面浅 / 深截图存档；设置页外观三档即时切换复核；`MANGOY_THEME_SHOWCASE`（可选）；hover / 拖拽手测记录。

### P6.1e 走查收口（2026-12-15）

**对比度复核与 token 微调**
- 新增 `scripts/theme_guard.py`（§7.1 守卫脚本固化）：扫描硬编码颜色 / 材质 / 系统强调色、字号白名单，并解析 `MangoTheme.swift` 的浅 / 深 `adaptive` 色对核算对比度。当前结果：`THEME GUARD PASS`（硬编码 0 处、zoom 白名单 8 处、浅 / 深各 40 个 token 配对全过）。
- 复核发现并修正两处：
  - 浅色 `accentAction` `#3964FE` 当小号文字落 `accentSoft`（选中页签 / `[n]` 胶囊）只有 4.10:1、落 `bgBase` 4.43:1 → 压深为 `#3056F5`（白字 5.56:1、on `accentSoft` 4.80:1、on `bgBase` 5.20:1）；§3.2 表已同步。
  - 浅色块 tint `sandAccent` `#B08A45` 对 sand 面 2.84:1 → 调为 `#A98240`（3.14:1），块装饰色条全部 ≥3:1。
- 其余复核结果（均达标）：正文 / 次级 / 三级文字在 8 个底上浅色最低 4.63、深色最低 4.76；`textMuted` 浅 3.08–3.56 / 深 3.34–4.24（仅非正文）；`accent` 浅 3.74–4.33 / 深 4.94–6.27（图标 / 非正文）；`onAccent` on `accentAction` 浅 5.56 / 深 6.27；语义色 on `surface` 浅 5.02–5.41 / 深 6.51–9.36，在 12% soft 底上浅 4.29–4.59 / 深 5.44–7.45；`codeText` on `codeSurface` 13.5。

**最小窗与走查口子**
- `RootView.swift` 新增 DEBUG 口子 `MANGOY_WINDOW_SIZE=1100x720`（把主窗内容尺寸设成指定值，仅走查用）。
- 实测 1100×720 内容（窗口 1100×758）：左栏 244、画布、右栏 304 三栏与标题 / 模式切换 / 输入条均完整不裁切；画布内容超出部分可平移，属画布行为。

**截图存档**
- `/tmp/mangoy-p61e-shots/`（23 张 JPG，2.3MB；窗口 1285×809 主窗与 900×708 设置窗裁剪）：
  - 浅色：`light-main`、`light-search`、`light-graph`、`light-ask-answered`、`light-ask-refused`、`light-settings-{general,model,rag,data,service,about}`、`light-min-1100x720`。
  - 深色：`dark-main`、`dark-search`、`dark-graph`、`dark-ask-answered`、`dark-ask-refused`、`dark-settings-{general,model,rag,data,service,about}`。
- 深色用 `defaults write moofs.mangoy ui.appearance dark` 切换，结束后已删除恢复；提问回答 / 拒答用本地假 DeepSeek 服务 + `MANGOY_FAKE_KEY` + `MANGOY_API_BASE` 实跑。

**§7.1 / §7.2 核对**
- §7.1 视觉静态项：#2 硬编码守卫通过（`theme_guard.py`）；#3 字号集合仅 {9,10,11,12} 且全为 `BlockCardView` zoom 派生的白名单；#4 对比度表全部达标并已复核；#1 门禁 348 cases 绿、warnings=0。
- §7.2 视觉手测项：1（浅 / 深 / 跟随系统三档的**即时切换点击**）、2（左栏悬停 / 搜索 / 归档 / chip 点击）、3（拖拽 / 平移 / 缩放 / 框选 / 连线 / 缩放条 / 标题双击）、4（输入条聚焦环 / chip / 发送停止）、5（搜索键盘上下 / 点引用跳回）、6（图谱拖拽 / 建边删边 / 筛选点击）的**鼠标点击交互**仍需人工点验；静态布局与浅 / 深可读性已通过截图归档核对。

**未做 / 遗留**：`MANGOY_THEME_SHOWCASE`（设计标注可选，未加）；§7.2 的鼠标交互人工点验；P6.2 性能、P6.3 快捷键 / 空态 / 指标。

### P6.2 性能与代码审查（2026-12-15）

**基准场景与走查口子（仅 DEBUG）**
- `MANGOY_HOME=/tmp/mangoy-perf-home` + `DebugSeed.seedPerfLibIfNeeded`（`MANGOY_PERF_LIB=1` 首次生成）：20 张画布，首张 200 块（10×20 栅格 210×60） + 40 关系，其余 19 张各 5 块。
- 新增 `mangoy/PerfProbe.swift`（整文件 `#if DEBUG`，已登记 `project.pbxproj`）：`mark/time/beginFrames/beginDrive/stopDrive/recordFrame/endFrames` 与 `PerfFrameProbe`（`CADisplayLink` 帧间隔统计）；`MANGOY_PERF_LOG`、`MANGOY_PERF_MODE=pan|pan100|zoom|graphpan`、`MANGOY_PERF_SEARCH=1` 驱动脚本见 `/tmp/perf_run.sh`（未入库）。
- 关键环境坑：每次重建后调试包签名变化会触发系统钥匙串授权框（`SecurityAgent`），把首帧拖到 20–40s 且抢焦点降帧 → `KeychainSecretStore.secret(for:)` 在 DEBUG 且 `MANGOY_PERF_LOG != nil` 时直接返回 nil（走查不读取用户真实 key），驱动脚本每秒清理 `SecurityAgent` 并激活前台。
- 本机 idle 基线仅 30fps、>33ms 占 50–60%（显示链路/环境）；优化后与 idle 对比判断收益，`maxGap` 为卡顿判据。

**基线 → 优化后（200 块基准画布，各 2 次）**

| 场景 | 优化前 | 优化后 | 说明 |
|---|---|---|---|
| 平移 pan（fit 总览 ~25%） | 9.2–10.9fps，>33ms≈90%，maxGap 133–337ms | **30.0fps** ×2，>33ms 58.4/61.8%（idle 54–56%），maxGap 36.4–38.2ms | 与 idle 同量级 |
| 交互相放 zoom（sin 预览 35%，结束提交） | 4.7fps（`blockBody` 每帧 ×200） | **30.1fps** ×2，maxGap 33.4ms；提交后 900ms 观察窗单次重排 maxGap 173.6–194.8ms | 提交瞬时重排 <200ms；提交写回同步耗时 0.06–0.07ms |
| 细节态平移 pan100（100%） | ≈10fps | **28.7–28.9fps** ×2，maxGap 72.3–76.2ms | idle 上限 30fps |
| 图谱平移 graphpan（20 节点 79 边） | 未单独量基线 | **30.0fps** ×2，maxGap 56.0–56.6ms | `graphNodes=20` |
| 启动（200 块） | `model-ready` ≈320–440ms，`first-canvas` ≈0.6–1.5s | `model-ready` +1300–1492ms、`first-canvas` +1785–1979ms（debug 壳 + 本机负载；系统忙时分别 +1664–1677 / +2175–2183，同时 idle maxGap 55–128ms） | 无 >200ms 启动卡顿；无功能回归 |
| 搜索（5 词） | — | `prepare-search` 0.35–0.63ms；每词 `search` 0.33–1.79ms | 极快 |
| 图谱快照 / 布局 | — | `graph-snapshot` 10.49ms；`graph-layout` 42.42ms（20 节点 / 79 边） | 仅改查询时触发 |
| 服务页调用记录 | — | `service-calls-refresh` 1.51–6.14ms（50 条 / 1.5s 轮询） | 视图存活期间轮询，可接受 |

**热点定位与处理**
- 定位：`sample` 调用图（主线程）显示耗时集中在 `CA::Transaction::commit → NSDisplayCycleFlush → layoutIfNeeded → _NSViewLayout → SwiftUI → AG::Graph::UpdateStack::update/propagate_dirty`，即 SwiftUI 布局 / AttributeGraph 重算，而非业务计算。
- 方案（混合：总览态栅格缓存 + 细节态视口裁切 + 交互缩放预览）：
  1. **平移隔离观察层**：`WorkspaceModel.pan` 不再 `@Published`，委托给轻量 `CanvasViewportState`（`@Published pan/liveZoomScale/liveZoomAnchor/liveZoomTarget` + `CanvasCullState`）；`CanvasViewportTransform`（`@ObservedObject`）只做 `content.scaleEffect(...).offset(pan)`，平移每帧不重跑 `CanvasPane.body`。`CanvasCullState` 只在 pan 偏离裁切锚点 >48pt 或缩放预览变化时更新。
  2. **总览态（zoom < 0.6）**：`CanvasBoardContent`（Equatable，承载 `RelationLayer` + `ForEach(blocks)`，块 `.equatable()`）整体 `.drawingGroup()` 缓存成一张位图（最大 60% ≈ 1440×960pt @2x），平移/预览只变换图层。原生 `Menu` 不能进 Metal 栅格 → 卡片加 `showsMenu`（总览 false / 细节 true），总览选中块由外部 `BlockMenuOverlay`（含外观 popover）叠在栅格之上；修复前 hover/选中菜单显示为黄底禁止图标。
  3. **细节态（zoom ≥ 0.6）**：`CulledBoardLayer` 观察 `cull`，按“裁切锚点 + 预览缩放反推”只实例化视口 + 96pt 缓冲内的块（100% 时约 40 块），关系只保留两端可见的。
  4. **交互缩放预览**：`beginZoomPreview(anchor:)` / `setZoomPreview(target:)` / `zoomByPreview(factor:anchor:)` / `scheduleZoomPreviewCommit` / `commitZoomPreview`；⌘滚轮、触控板 magnify（移到最外层 ZStack，锚点 `startAnchor * viewport`）、缩放条 ± 按钮全部只走 `scaleEffect` 预览，停手 140–180ms 或手势结束一次性写回 `zoom/pan`；平移/打开画布前先提交；`ZoomReadout` 显示目标值。
  5. **卡内布局**：块卡从 `.position`（子视图撑满整张画布，200 块每个都是 2400×1600）改 topLeading + `.offset`；`BlockCardView` / `RelationLayer` 改 Equatable / 预建 `blockIndex` 字典；`markdownBlocks(for:)` 加缓存；`commitDraft()` 移入 `isEditing` 变为 false 的分支。
- 实验记录（均复测后保留有效项）：隔离平移层 pan 21.3fps（未裁切）；总览 `drawingGroup` pan 30.0fps；细节态无裁切 ≈10fps → 裁切后 ≈28.7fps；`cullMargin` 40 不够稳定 → 96、锚点阈值 48。另试过“总览固定按 60% 排版 + `scaleEffect(zoom/0.6)`”以消除缩放提交重排（hold maxGap 降到 54–113ms），但该方案下总览块点击选中失效（栅格布局尺寸大于外框，命中测试对不上），**已整体回滚**，保留当前直接按 `zoom` 排版版本。

**代码审查发现表（按 §4.2 八项清单过 App 24 文件 + Core 关键路径）**

| 文件 / 位置 | 问题 | 级别 | 处理 | 验证 |
|---|---|---|---|---|
| `MangoYCore/.../Agent/UrlGuard.swift` `looksInternal` | 可被非规范内网写法绕过：`127.1`、`2130706433`、`0x7f.0.0.1`、`0177.0.0.1`、`[::ffff:127.0.0.1]`、`[::ffff:7f00:1]`、`[::]`、`[fe80::1]` 被判外部地址，可能把请求外发给 DeepSeek | **P0** | 重写判定：去尾点；`::` / `0.0.0.0` 判内网；含冒号按 IPv6 处理、仅全球单播 `2`/`3` 开头放行（公网 `[2606:…]`/`[2001:…]` 不误伤）；IPv4 末段数字但不满足规范四段十进制一律判内网；规范四段仍走原网段表 | 先加红测试 `UrlGuardTests.testRejectsNonCanonicalInternalForms`（8 条内网形态全失败 + 2 条公网 IPv6）→ 修后转绿；349 cases 全绿 |
| `mangoy/WorkspaceModel.swift` `undo()/redo()` | `try? store.undo/redo` 吞错仍 `finishHistoryStep()`（revision+1、清 `editingBlock`），失败时状态与存储分叉 | **P1** | 改 `do/catch`：失败写 `errorMessage` 并提前 return，不推进 revision | 编译 + 门禁 349 cases；行为路径人工核对 |
| `MangoYCore/.../Service/CallLogStore.swift` `append` catch | release 也 `print` 系统错误与路径到 stderr | **P1** | `print` 包 `#if DEBUG` | 编译 warnings=0 |
| `mangoy/InputParser.swift` 两处 `try! NSRegularExpression` | 静态正则常量，失败即 crash（字面量恒定，理论不可达） | P2 | 仅记录（常量字面量编译期可验证，改 `try?` 需为不可达分支设计降级） | — |
| `WorkspaceModel.zoomBy/zoomIn/zoomOut` | 公开 API 现无调用方（按钮改走预览路径） | P2 | 仅记录，留 P6.3 清理或标注 | `grep` 确认 App 内无调用 |
| `WorkspaceModel.setGraphQuery` | 每次按键同步 `refreshGraph(resetFit: true)`（snapshot+layout ≈53ms） | P2 | 仅记录（20 节点下 <60ms，未造成可感卡顿） | 实测 graph-snapshot/layout |
| `ServiceSettingsPage` 1.5s 轮询 | `.task` 随视图消失取消 | P2 | 结论可接受，记录 | 代码核对 |
| `WorkspaceModel.swift` / `GraphPane.swift` / `AgentSession.swift` 体积 | 单文件 2k+ 行，职责偏多 | P2 | 仅记录（本轮性能改动已把视口/裁切状态拆出 `CanvasViewportState`）；不搞大重构 | — |
| Core 全仓 `try?` 约 110 处 | 多为可接受的可选读/恢复路径；已修 undo/redo 一处误吞 | P2 | 仅记录 | — |
| `CanvasPane` 缩放条提示「双击块自动回到 100% 编辑」 | 与 `BlockCardView.onTapGesture(count:2)` 的 `guard model.canEdit`（zoom<0.6 返回）不一致：总览态双击块只选中不进入编辑，也不回 100%。文案来自旧提交 `de6fe17`，非 P6.2 引入 | P2 | 记录未改（行为变更留 P6.3 拍板：要么补「双击→100% 并聚焦」，要么改文案） | 真机双击总览态块确认 |

**其余清单核对（无 P0/P1）**
- 架构纪律：Core imports 仅 Foundation/CoreGraphics/CoreFoundation/Network/SQLite3/Security，无 SwiftUI/AppKit；画布写路径只经 `CanvasCommand`（Service / RAG 不写画布事件流）。
- 并发/状态：`AgentSession.cancel()` 取消 task、`execute` defer 复位 `agentRunning`；`PerfProbe` 仅主线程标记；`CanvasViewportTransform` 观察源与 `cull` 阈值发布无环。
- 隐私/安全：`LoopbackServer` 只 bind 127.0.0.1、Bearer token、64KB body 上限、超限 413；`PathGate` 解析 symlink；`AgentSession.debugLog` 仅 DEBUG；`NSEvent` monitor 成对移除。
- 死代码/一致性：全仓无 TODO/FIXME/HACK；`README` / 注释与实现核对一致；`theme_guard.py` 通过（硬编码颜色 0、zoom 字号白名单 9 处、浅/深各 40 token 对比度达标）。
- 测试缺口：补齐 URL 内网判定非规范形态一组用例（见上）；undo/redo 存储失败分支与 `CallLogStore` 日志属可测但成本高，列为 P6.3 可选补测。

**复核**
- 门禁：`./scripts/gate.sh` → step1 PASS 349 cases、step2 PASS warnings=0、`GATE GREEN`；`python3 scripts/theme_guard.py` → PASS。
- 真机交互截图（`/tmp/mangoy-p61e-shots/p62-*.jpg`）：总览态选中块边框 + 右上 ⋯ 菜单叠加正常（无禁止图标）；细节态悬停手柄/菜单、双击进入编辑（TextEditor 正常）、拖拽块（选中环跟随）、滚动平移后视口内块完整无缺块。
- 性能复测数据见上表（`/tmp/perf-final-*.log`）；最终代码未保留任何临时 profiling 开关（`bump`/`MANGOY_PERF_LIMIT`/`NO_REL`/`EDIT` 均已移除），仅保留 DEBUG 走查口子。

**未做 / 遗留**
- 缩放提交瞬间 200 块重排一次（175–195ms，<200ms 阈值；再压低需要“总览固定参考排版”，本轮实验因命中失效已回滚）。
- P2 记录项均未动；缩放条提示与总览双击行为不一致待拍板；`MANGOY_THEME_SHOWCASE`（可选）与 §7.2 鼠标交互人工点验仍留；P6.3（快捷键 / 空态 / 本地指标埋点）未开始。

### P6.3 快捷键、空态、本地指标埋点（2026-12-15）

**P6.3a 快捷键**
- 审计现有菜单与局部快捷键：菜单项 21 个（撤销/重做/新建画布/新建文本块/复制画布/全选/查找/拷贝/剪切/粘贴/三模式切换/全局搜索/适应/100%/右栏/编组/解组/删除），局部：输入条 ↩ 提交 · Esc 取消、提问 ⌘↵、搜索 ↑↓/↩/Esc、画布空格拖动平移、滚轮平移/⌘滚轮缩放、双击空白加块、双击块编辑、Esc 退出编辑。
- 冲突核对：⌘1（100%）与 ⌃1（画布）修饰键不同；⌘F（画布查找）与 ⇧⌘F（全局搜索）不冲突；⌘G/⇧⌘G 只用于编组/解组（查找下一个/上一个无菜单绑定，走查找条 ↩ 与按钮）；⌘A/⌘C/⌘X/⌘V 继续经 `routeEdit` 在文本焦点下转发给第一响应者；Esc 在浮层/面板用 `.cancelAction`、搜索面 `onExitCommand`、块编辑 `onExitCommand` 分层处理；空格平移的本地监听不吞事件（`return event`）且编辑块时跳过。
- 新增 `mangoy/ShortcutCatalog.swift`（已登记 pbxproj）：`ShortcutID` + `ShortcutItem`（分组：通用/画布/块/输入条/搜索与提问）+ `ShortcutCatalog.all` 单一来源；菜单统一改 `.catalogShortcut(.id)`；`verifyUniqueBindings()` 启动时 DEBUG 断言无重复键位；`ShortcutCheatSheet` 浮层（520×580，分组列表+键帽样式，Esc/关闭按钮），入口：菜单栏「帮助 → 快捷键一览」与 `⌘/`（`model.showShortcutSheet` + RootView `.sheet`）；图标按钮 `.help` 文案与目录一致。
- 已知限制（P2 记录）：设置窗输入框焦点下按 ⌘Z 仍可能落到画布撤销（块内编辑因菜单项 disabled 已让位，搜索框/设置字段的 ⌘A/⌘C/⌘V 已由 `routeEdit` 转发）；未在本轮改动 undo/redo 菜单的 always-enabled 语义。

**P6.3b 空态**
- `Theme/MangoComponents.swift` 新增 `EmptyStateView`（线性 SF Symbol 30pt `accent` 55% / compact 20pt、标题 15 semibold、说明 12 secondary 最多两行、主按钮 `accentAction` + `onAccent`、可选次级动作与提示、居中偏上，不铺插画）。
- 接入场景：左栏无画布（主按钮「新建画布」）/无匹配（「清空搜索」）；画布未选画布（「新建画布」）/0 块（「新建文本块」+ 双击空白 / 粘链接提示）；搜索初始（范围与已收录块数 + ⌘⇧F 提示）/无结果（「清空搜索」+ 可选去标签筛选 + 归档提示）/索引损坏（「重建索引」沿用既有命令）；提问未提问（示例问题）；图谱无画布（「新建画布」）/筛选为空（「清除过滤」）；右栏无对话（升级说明按轮保留）；设置数据页服务最近调用为空（紧凑空态行）。
- 业务空态逻辑（范围 / 禁用解释）未动，只换表现。

**P6.3c 本地指标**
- 新增 Core `Metrics/`：`MetricEvent`（六种 kind：inputSubmitted / canvasGenerated / searchSubmitted / resultOpened / canvasOpened / canvasCreated；显式 `CodingKeys` 仅 id/at/kind/canvasID/sessionID/tab/source，不含 query/正文/URL/token/key）、`MetricsStore`（actor，`~/.mangoy/metrics/events.jsonl`，支持 `MANGOY_HOME`，坏行跳过计数，>1MB 且条数 >2000 时保留最近 2000 条，`clear()`；写入失败静默）、`MetricsCalculator`（纯函数，五项信号，ISO 周（周一开头、周四在周内），7 天滚动窗口，多轮完成 24h 内 undo 扣减，无样本 ratio 返回 nil）。
- App 记录点（六处，全部 `WorkspaceModel.recordMetric` fire-and-forget）：启动恢复打开画布（canvasOpened/launch）；左栏打开（canvasOpened/library）与新建画布（canvasCreated/library）；图谱打开（canvasOpened/graph）与跳转（resultOpened + canvasOpened/search|ask）；搜索关键词变化去抖后首次刷新（searchSubmitted/search 会话）；提问提交（searchSubmitted/ask 会话）；输入条提交（inputSubmitted）；Agent 成功生成（canvasGenerated；新建画布同时 canvasCreated，失败/取消/fallback 不记分子）。跳转统一走 `jump(to:on:)`，提问引用与搜索结果共用同一 resultOpened 记录。
- 设置 → 数据新增「使用情况（仅本机）」卡：五项信号（近 7 天；无样本显示「暂无样本」，不显示 0）、口径说明、底部隐私说明、复制摘要（NSPasteboard）、清空统计（二次确认，只清 events.jsonl）；数据来源：events.jsonl + 画布事件流（origin=human 的内容编辑、undo 事件）+ AgentTraceStore（每画布 runs，outcome==done）+ 画布 createdAt。
- DEBUG 走查口子：`MANGOY_METRICS_DEMO=1` 写一组演示事件（配 `MANGOY_HOME` 临时目录）。
- 验证：新增 `MangoYCoreTests/MetricsTests.swift` 9 条（先造红：桩实现下 15 处失败 → 恢复实现后全过）：五项公式、7 天窗口（8 天前排除）、生成后 7 天内人工编辑（8 天排除、生成前编辑不算）、多轮完成与 24h 撤销扣减、检索跳转按 session 关联、ISO 周边界（周一 00:00 计入、周日前 1 秒不计入、创建早于本周才算、重复打开去重）、无样本 nil、序列化仅允许键且无 query/token/key/text/url/question、坏行跳过、清空、>1MB 裁剪（保留最近 2000 条）。
- 实跑：`MANGOY_HOME=/tmp/mangoy-p63-demo MANGOY_DEMO=1 MANGOY_METRICS_DEMO=1 MANGOY_SETTINGS_CATEGORY=data` 截图确认设置页读回 `输入成功转成画布 50%（1/2）`、`生成后 7 天内继续人工编辑 100%（1/1）`、`检索后跳转到来源 100%（1/1）`、多轮/本周无样本显示；`events.jsonl` 7 行仅含允许字段；`MANGOY_SHORTCUT_SHEET=1` 截图确认快捷键一览分组与 Esc 关闭。

**复核**
- 门禁：`./scripts/gate.sh` → step1 PASS 358 cases（349 + 9 指标）、step2 PASS warnings=0、`GATE GREEN`；`python3 scripts/theme_guard.py` → PASS（硬编码 0、zoom 字号白名单 9、浅/深各 40 token 达标）；全仓无新增 TODO/FIXME。
- 截图：`/tmp/mangoy-p61e-shots/p63-data.jpg`（数据页使用情况卡）、`p63-shortcuts.jpg`（快捷键一览浮层）。
- 隐私：指标文件仅本机追加，App 指标记录无网络调用；`MetricsTests` 断言序列化不含 query/token/key/text/url/question。

**未做 / 遗留**
- §7.2 逐项人工点验（快捷键一览外逐键手测、空态深色逐面截图、设置字段 ⌘Z 的 P2 限制）未全量完成；P6.2 记录的 P2 项与缩放条提示不一致仍留待拍板；`MANGOY_THEME_SHOWCASE`（可选）未加。
- 本轮节奏检讨（用户反馈）：不为看不到体感收益的毫秒级优化反复试验，性能只做必要基线；P6.3 按最小实现收口，未扩大重构。
