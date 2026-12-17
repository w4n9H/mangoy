# Changelog

本文件按版本记录 MangoY 的变更。格式参考 Keep a Changelog，版本号以 `mangoy.xcodeproj` 的 `MARKETING_VERSION` 与 git tag 为准。

## [0.1.5] - 2026-12-17 — 修复点画布变成「刚刚」与稀疏图谱布局

### Fixed

- **点画布列表不再刷新「更新时间」**：打开画布时视图量高会写回 `block.frames`，此前这类只动版面的事件也会刷新 `updatedAt`，导致点一下画布列表时间就变成「刚刚」且重新排到最前。现在只有内容 / 结构 / 标签 / 重命名等变更才更新 `updatedAt`，拖位置与量高不算。
- **图谱在画布少、无关联时布局过散**：向心力太弱导致无边的少节点被斥力推到两三千远，适应内容后节点缩得很小；调强向心力后 4 个无边节点收敛成紧凑菱形，节点保持接近原始大小，带边图与最小间距约束不变。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 357 cases 绿、App 构建 warnings=0。
- `python3 scripts/theme_guard.py` → PASS（43 个 token 对比度、字号白名单、零硬编码颜色）。
- 真机验证：点列表画布后时间不变、排序不变；`MANGOY_MODE=graph` 下 4 张画布紧凑显示。

## [0.1.4] - 2026-12-17 — 画布拖动、列表与对话轨迹界面重设计

### Changed

- **画布空白拖动平移**：在画布空白处按住拖动即可平移画布；按住 `⌥` 拖动改为框选（`⇧` 追加选择），不再需要先按空格。滚轮平移与 `⌘` 滚轮缩放不变。
- **画布列表更清爽**：每行标题加粗，次要信息更淡；内容块数 / 标签数 / 更新时间改为小图标 + 数字排在一行；行尾「…」菜单承接重命名、复制、归档、删除（右键菜单保留），列表行更舒展。
- **左栏底部简化**：去掉「图谱」「全局搜索」两个页签（顶部分段切换、菜单栏与快捷键仍可进入），底部改为一个齿轮按钮直达设置（`⌘,`）。
- **右栏 Agent 轨迹重设计**：收起行只显示中文工具名、是否失败、耗时，不再显示搜索词 / URL 等参数摘要；失败行带橙色竖条与「失败」标，运行中显示转圈；点击展开后先看参数再看结果 / 思考全文，成功的行不加标记。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 354 cases 绿、App 构建 warnings=0。
- `python3 scripts/theme_guard.py` → PASS（43 个 token 对比度、字号白名单、零硬编码颜色）。
- 真机验证：空白拖动平移 / `⌥` 框选、列表行与「…」菜单、设置齿轮打开设置窗、右栏轨迹收起与展开。

## [0.1.3] - 2026-12-17 — 画布分享导出、英文前缀搜索与界面精简

### Added

- **画布分享 / 导出图片**：画布右上角新增胶囊按钮。「分享」（`⇧⌘E`，画布菜单同项）把当前画布离屏渲染为 2x PNG + TIFF 放进剪贴板，底部带 `MangoY · 画布标题 · 时间` 署名行；「导出 PNG」（`⌥⌘E`）经保存面板写出干净 PNG（裁到内容包围盒外扩 56pt，空画布退回整张，跟随系统浅/深色）。
- 搜索 / 提问页范围条改为「含归档」胶囊（带归档数量）+ 右侧「已收录 N 个块」统计。

### Changed

- **画布库与搜索 / 提问页去掉标签筛选行**：标签胶囊显示不全、显示全又占空间；搜索框仍同时匹配画布标题与标签名，图谱页保留标签过滤。左栏也因此更紧凑。
- **提问输入框对齐搜索框**：高 40pt、居中对齐；单行紧凑不膨胀，长问题自动换行增高（最多 4 行）；**回车直接提交**，`⇧↵` / `⌥↵` 换行（此前仅 `⌘↵` 提交）。
- 空画布上的 Agent 输入：选中一张还没有块的画布时，生成内容写进这张画布（改名 + 落块 + 关系，整轮一条 `ChangeSet`），不再另建一张新画布；只有没有画布时才新建。

### Fixed

- **英文前缀搜索**：FTS5 拉丁词改为前缀匹配，搜 `deep` 可命中 `DeepSeek`（`deepseek` 仍可）；中文 bigram 保持精确匹配，提问召回同步受益。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 353 cases 绿、App 构建 warnings=0。
- `python3 scripts/theme_guard.py` → PASS（43 个 token 对比度、字号白名单、零硬编码颜色）。
- 真机验证：分享剪贴板（PNG+TIFF、署名行）、`NSSavePanel` 导出、浅/深色出图、`deep` 命中 DeepSeek、提问输入框单行/多行与回车提交。

### Internal

- Debug 构建与正式版隔离：Debug bundle id `moofs.mangoy.dev` / 显示名「MangoY Dev」、数据落 `~/.mangoy-dev`、Keychain service `cn.mangoy.dev.secrets`；构建目录迁到隐藏目录 `.build-app/`（保留 `build` 软链），Spotlight 不再索引开发包，避免启动台/图标被临时副本干扰。

## [0.1.2] - 2026-12-17 — 原生工具调用与卡片式输入条

### Added

- **原生 function calling**：工具定义（`AgentToolSchemas`，9 个工具的 JSON Schema）随请求 `tools` 字段下发，不再在 system prompt 手写清单；支持模型返回 `tool_calls`（含同轮并行多调用）、逐条以 `role:"tool"` + `tool_call_id` 回喂、assistant 消息回传 `tool_calls` 与 `reasoning_content`。
- **`create_canvas` 工具**：当前无画布时一次写整张；新增错误码 `canvas_invalid` / `canvas_exists` / `no_canvas`。
- **模型与思考强度选择器**：输入卡底栏药丸 → popover：上半模型列表（`DeepSeek V4.1 Flash` / `DeepSeek V4 Pro`，选中项带勾选与底色），下半思考强度滑轨（关 / 低 / 高 / 最高，蓝→紫→粉渐变粗胶囊轨、刻度竖线、颗粒动效与圆形把手，可点击或拖拽吸附）。
- **卡片式输入区**（对齐 MangoX `ChatComposer`）：空白区域三行高（可随输入增长）、底栏 `paperclip` 附件 + 模型/思考胶囊 + 圆形发送按钮（无 Key 时改为钥匙按钮直达设置）。

### Changed

- **Agent 改为单一模型自主 loop**：删除输入分类（`InputClassifier`）与固定流水线（意图分支 / 计划查询 / 页面挑选 / 草稿拼装），由模型在 `fetch/search/read/ls/grep/ask/canvas/create_canvas/done` 中自行决策。
- **画布内容配额放开**：草稿校验只校格式与下标，不设字数 / 总数 / 删块上限；布局装不下时自动扩充画布至 `CanvasDefaults.maxSize`。
- **工具调用不设本地运行时上限**：移除 search/fetch/chat/writes/read 次数与总时长预算；仅在 system prompt 软指导 `search` / `fetch` 各 10 次以内、够用就停，运行中可随时停止。
- **缩放 / 适应胶囊移至画布右上角**（查找条打开时在其左侧），不再被底部输入条遮挡。
- **输入框快捷键修复**：`WorkspaceModel.routeEdit` 统一转发给当前 field editor（⌘C/⌘V/⌘A/⌘X）；新增 `FieldFocusResetter`，点击非文本区域时自动退出输入焦点。
- 主题 token 新增滑轨渐变（`railStart/railMid/railEnd`）与 `Radius.composer`。

### Fixed

- 修复投影 / 画布状态与撤销重做的 P0/P1 一致性问题（`Projection`、`CanvasStore`、`CanvasOps`）。
- 本地只读服务 `LoopbackServer` 加固：请求体上限、超时、并发与错误响应处理。
- `RAGAnswerEngine` 拒答 / 引用 / 证据预算修复。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 350 cases 绿、App 构建 warnings=0。
- `python3 scripts/theme_guard.py` → PASS（43 个 token 对比度、字号白名单、零硬编码颜色）。
- 真机验证：原生 function calling 用官方 API 实测多轮 loop、并行 `tool_calls`、`create_canvas` 与画布编辑；输入条与滑轨 popover 真机截图核对。

## [0.1.1] - 2026-12-15 — 首个可食用版本

MangoY 的首个可食用版本：本地画布 + Agent 编辑 + 搜索/图谱 + 库内问答 + 本机只读服务 + 鲸蓝主题与打磨，合并了 P1–P6 全部内容。0.0.x 为内部阶段性 tag，其内容已全部并入本版本。

### Added

- **有限画布与编辑（P1）**
  - 三栏工作台（画布库 / 画布 / 右栏 Agent 与检查器）；缩放平移、块增删改移缩、框选、编组、画布内查找（`⌘F`）、标签与画布库（新建 / 重命名 / 复制 / 归档 / 删除）。
  - 块类型 text / webSummary / docSummary / group，5 形状 × 7 tint × 3 字号 × 3 对齐；Markdown 子集渲染（标题 / 列表 / 引用 / 围栏代码 / 分割线 / 任务清单、行内样式、TeX 占位）、自适应块高、>12 行折叠。
  - 画布内单向/双向关系（支持 / 引用 / 对比 / 延伸）；JSONL 事件流为唯一真相 + SQLite 投影（含 FTS5）；每画布 50 组 `ChangeSet` 撤销/重做；启动一致性检查与损坏恢复。
- **Agent 编辑闭环（P2 / P2a）**
  - DeepSeek 客户端、Keychain 密钥存储与「设置 → 模型」；悬浮输入条意图分类（新画布 / 加块 / 改块 / 提问）。
  - 网页/文档来源搜索与抓取（`UrlGuard` 内网拦截、重试）、画布草稿解码 / 校验 / 单次修复、确定性布局 `CanvasLayoutPacker`、整轮一条 `ChangeSet`。
  - 右栏对话式轨迹（步骤条与每轮 trace）、工具调用循环（读画布 / 写草稿 / ask）、取消与失败态（断网、无 key、超限）、8 类回喂错误码与单轮预算。
- **会话稳定与跨轮追溯（P3）**
  - 一张画布 = 一条持续对话；每轮 `start` / `finish` 记录（`outcome`、`changeSetID`）；右栏按轮显示并可「撤销本轮」（线性撤销，只给栈顶轮）。
  - 跨轮上下文窗口（当前摘要权威 + 最近 3 个未撤销轮 ≤600 字）、画布级别名稳定（`bN` 派生自事件流、删/撤不回收）、`ask` 承接；运行中画布冻结（单写者）。
  - 崩溃恢复：未收尾轮自动撤回并标「异常退出」、可重发；失败输入回填；持久化/trace 失败常驻提示条。
- **知识网络与检索（P4）**
  - 跨画布全文搜索（FTS5 + 中文 bigram 预切词 + 单字 LIKE 回退）：搜索面、范围条（归档 / 标签）、命中片段高亮、键盘选择、点结果跳回并居中来源块。
  - 画布显式关联 `CanvasLink` 与图谱面：确定性力导向布局（可拖拽钉住）、实线（显式关联）/虚线（共享标签）、建边删边、摘要卡、标签与标题过滤、标签段与筛选。
  - 标签重命名 / 合并（跨画布全局事件与整库重放）。
- **库内问答（P5.1）**
  - Core `RAG/`：`RAGConfig(Store)`、FTS5 OR 宽召回、批量 LLM 相关性筛选（`RelevanceGate`，0–10 分、默认阈值 6、修复重试）、`RAGAnswerEngine`（证据预算、引用抽取与重编号、冲突校验、五道拒答闸）。
  - 搜索面「搜索 | 提问」页签：带 `[n]` 引用的回答、冲突并列提示、拒答固定文案与「找到的相近内容（未生成回答）」、引用可点回来源块、复制回答、两段进度与取消、失败可重试。
  - 设置 → 库内问答：回答/裁判模型、思考强度、召回数、单画布上限、证据段数/字数、相关性筛选开关与阈值、恢复默认。
- **本地只读服务（P5.2）**
  - Core `Service/`：`ServiceConfig(Store)`（端口 1024–65535、可读范围「全部非归档画布 / 仅指定标签」）、`ServiceToken`（32 字节随机、仅内存、常量时间比较）、`LocalService` 纯处理器、`CallLogStore`（`~/.mangoy/service/calls.jsonl`）、`LoopbackServer`（仅监听 `127.0.0.1`，端口占用即时报错，读头/整体超时与 64 KB 请求体上限）。
  - 接口：`GET /v1/health`（免口令，只含版本与 `capabilities{search,ask}`）、`POST /v1/search`（`query` / `limit` 1–50 / `tag` 只能收窄，`score` 为 1–10 正整数）、`POST /v1/ask`（`answered` 含引用与 `gate`；拒答为 200 `refused` + `reason`；模型故障 502、并发 429）；固定 `Cache-Control: no-store`、`X-Content-Type-Options: nosniff`，无 CORS。
  - 设置 → 开放服务：默认关闭、重启不自动开、退出即停；端口、口令（遮蔽 / 显示 / 复制 / 重新生成）、允许读取范围、最近 50 条调用记录（可展开、可清空）；响应与调用记录绝不记口令。
- **主题、体验与打磨（P6）**
  - 鲸蓝 / 深海墨蓝主题系统（`Theme/`：浅色鲸白纸 + 鲸蓝、深色深海墨蓝 + 亮鲸蓝）；三档外观（跟随系统 / 浅色 / 深色）；三栏、画布、输入条、搜索 / 提问、图谱、设置窗（900×680）与块外观弹层逐面重排。
  - 性能：200 块基准画布平移 / 缩放 / 细节态 ≈29–30fps（优化前 4.7–10.9fps）；总览位图缓存 + 细节态视口裁切 + 交互缩放预览。
  - 快捷键：`ShortcutCatalog` 单一来源 + 「帮助 → 快捷键一览」（`⌘/`）浮层，DEBUG 校验无重复键位。
  - 空态：统一 `EmptyStateView` 覆盖左栏 / 画布 / 搜索 / 提问 / 图谱 / 右栏 / 服务调用列表。
  - 本地指标（仅本机、不联网）：五项行为信号（输入转画布、生成后继续编辑、多轮完成率、检索后跳来源、每周重开画布）；设置 → 数据「使用情况（仅本机）」可查看 / 复制摘要 / 清空。
  - 应用图标（鲸蓝渐变底 + 奶油芒果，全 10 档 `AppIcon.icns`）与 GitHub Release workflow（tag → 门禁 → 未签名 arm64 包 → zip + checksums + Release）；`scripts/install-from-release.sh` 安装 / 重签脚本（解包、清 quarantine、ad-hoc 签名、校验、同名副本提示、启动验证；随 Release 作为 `MangoY-<ver>-install.sh` 提供）。

### Changed

- 设置分类顺序：通用 / 模型 / 库内问答 / 数据 / 开放服务 / 关于。
- 画布、三栏、搜索 / 提问、图谱、设置页全部改读主题 token；移除手写材质、系统强调色与零碎字号（`theme_guard.py` 守卫通过）。

### Fixed

- `UrlGuard.looksInternal` 可被非规范内网写法（`127.1`、`2130706433`、`0x7f.0.0.1`、`0177.0.0.1`、`[::ffff:127.0.0.1]`、`[::]`、`[fe80::1]` 等）绕过导致请求外发的问题；新增先红后绿用例。
- 撤销 / 重做失败时不再静默推进 revision（写入 `errorMessage`）。
- 调试日志泄漏：`CallLogStore` 写失败日志仅在 DEBUG 输出。

### Not Included / Frozen

- P5.1c 内置 `NLEmbedding` 语义召回已冻结：保持 FTS5 OR 召回 + LLM 相关性筛选路线。
- 外部写入不在本版本：`/v1/health`、`/v1/search`、`/v1/ask` 均为只读，`capabilities` 不含 `write`。
- 不做 MCP / SSE / 流式 / CORS；不做菜单栏常驻与局域网/公网监听；不做多轮对话记忆与跨画布 Agent 记忆。
- 已知遗留：总览态双击块不进入编辑（与缩放条提示文案不一致，待拍板）；设置窗输入框焦点下 `⌘Z` 可能落到画布撤销；部分鼠标/键盘交互项待人工点验。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 358 cases 绿、App 构建 warnings=0。
- `python3 scripts/theme_guard.py` → PASS（硬编码颜色 0、zoom 字号白名单 9、浅/深各 40 个 token 对比度达标）。
- 性能（200 块基准画布）：平移 30.0fps、交互缩放 30.1fps、细节态平移 28.7–28.9fps、图谱平移 30.0fps；搜索 0.33–1.79ms/词。
- 真机走查：P5 库内问答 / 开放服务（health 免口令、401/403/400/404/405、search/ask、拒答、端口占用、重启记住配置、口令零落盘）；P6 浅/深 23 张截图、指标演示与快捷键浮层截图；详见 `docs/P5` / `docs/P6` 落地记录。
- 未人工点验项（本机未授权辅助功能，鼠标/键盘交互无法脚本驱动）已在各阶段文档中列明。
