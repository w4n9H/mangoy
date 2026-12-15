# Changelog

本文件按版本/研发阶段记录 MangoY 的主要变更。格式参考 Keep a Changelog，版本号以 `mangoy.xcodeproj` 的 `MARKETING_VERSION` 与 git tag 为准。

## [0.1.0] - 2026-12-15 — P5 库内问答与能力开放

### Added

- **库内问答（P5.1a / P5.1b）**
  - Core `RAG/`：`RAGConfig(Store)`、OR 召回（`Retriever`）、批量 LLM 相关性筛选（`RelevanceGate`，0–10 分、默认阈值 6、修复重试）、`RAGAnswerEngine`（证据预算、引用抽取与重编号、冲突校验、五道拒答闸）。
  - 搜索面顶部「搜索 | 提问」页签；带 `[n]` 引用的回答、冲突并列提示、拒答固定文案与「找到的相近内容（未生成回答）」、引用可点回来源块、复制回答、两段进度与取消、失败可重试。
  - 设置 → 库内问答：回答模型 / 思考强度 / 裁判模型 / 召回数 / 单画布上限 / 证据段数 / 证据字数 / 相关性筛选开关 / 阈值，以及恢复默认。
- **本地只读服务（P5.2a / P5.2b）**
  - Core `Service/`：`ServiceConfig(Store)`（端口 1024–65535、可读范围「全部非归档画布 / 仅指定标签」，无写开关）、`ServiceToken`（32 字节随机 base64url、常量时间比较）、`LocalService` 纯处理器、`CallLogStore`（`~/.mangoy/service/calls.jsonl`）、`LoopbackServer`（`Network.framework`，仅绑 `127.0.0.1`，EADDRINUSE 即时报错，读头/整体超时与 64 KB 请求体上限）。
  - 接口：`GET /v1/health`（免口令，只含版本与 `capabilities{search,ask}`）、`POST /v1/search`（`query` / `limit` 1–50 / `tag` 只能收窄）、`POST /v1/ask`（`answered` 含引用与 `gate`，拒答为 200 `refused` + `reason`，模型故障 502、并发 429）；固定 `Cache-Control: no-store`、`X-Content-Type-Options: nosniff`，无 CORS。
  - App `LocalServiceController` + `SettingsView` 新增「开放服务」分类：开关（默认关、重启不自动开、退出即停）、端口、口令（遮蔽 / 显示 / 复制 / 重新生成，仅内存）、允许读取范围（标签 chips 多选，空选禁用开启）、最近 50 条调用记录（倒序、可展开、可清空）。
  - 调用记录与响应绝不记录访问口令；401 不记 query、不解析 body。

### Changed

- `/v1/search` 的 `score` 由原始 bm25 小数改为**可观测的 1–10 正整数**（本次命中内按相对强度归一，最佳命中 10，`hits` 按 score 不增排序）。
- 设置分类顺序调整为：通用 / 模型 / 库内问答 / 数据 / 开放服务 / 关于。

### Not Included / Frozen

- **P5.1c 内置 `NLEmbedding` 语义召回已冻结**：不引入 embedding、向量表与混合召回；保持 FTS5 OR 召回 + LLM 相关性筛选路线。
- **外部写入不在 P5.2**：不注册写入路由、不设 `allowWrite`、`capabilities` 不含 `write`。
- 不做 MCP / SSE / 流式 / CORS；不做菜单栏常驻与局域网/公网监听。

### Verification

- 门禁：`./scripts/gate.sh` → Core 单测 348 cases 绿、App 构建 warnings=0。
- 真机走查：默认关闭零监听；开启后 `/v1/health` 免口令 200、401/403/400/404/405 与 `Allow` 头、search/ask 回答与拒答、范围收窄、端口占用失败态、改端口/范围重启记住、关闭后连接被拒、调用记录与口令零落盘（413 与并发 429 由 Core 单测覆盖）；P5.1 提问 / 拒答与设置页渲染。
- 遗留真机点验项（本机未授权辅助功能，鼠标/键盘交互无法脚本驱动）：P5 提问页 #4–#6 等点击剧本与开放服务部分按钮点击，详见 `docs/P5-functional-design.md` §11。

## [0.0.4] - 2026-12-15 — P4 知识网络与跨画布检索

### Added

- 跨画布全文搜索（FTS5 + 中文 bigram + 单字 LIKE 回退）：搜索面、范围条（归档 / 标签 / 画布）、键盘选择、跳回来源块。
- 画布显式关联（`CanvasLink`）与图谱面：确定性力导向布局、节点拖拽钉住、建边/删边、摘要卡、标签与标题过滤。
- 标签重命名 / 合并（含跨画布全局事件与整库重放）、左栏标签操作与筛选胶囊。
- 模式切换（画布 / 图谱 / 搜索）放入窗口工具栏。

### Changed

- 窗口默认尺寸与检查器宽度调整，工具栏收紧给画布让出空间。

## [0.0.3] - 2026-12-15 — P3 Agent 稳定性

### Added

- 每轮会话记录（start / finish 信封、outcome、ChangeSet 关联）与右栏撤销可见化。
- 跨轮上下文边界与稳定画布别名；运行中画布冻结与只读提示。
- 崩溃恢复：异常退出后启动补全未完成记录、标记「异常退出」并支持重发；失败输入回填与持久化警示。

## [0.0.2] - 2026-12-15 — P2 Agent 编辑闭环

### Added

- DeepSeek 客户端、Keychain 密钥存储与模型设置。
- 工具搜索 / 抓取客户端（URL 校验与重试）、画布草稿解码 / 校验 / 单次修复、确定性布局打包、整轮一条 `ChangeSet`。
- 悬浮输入条、输入意图分类、右栏对话式 Agent 面板、取消与失败路径（断网、无 key、超限）。

## [0.0.1] - 2026-12-14 — P1 核心画布闭环

### Added

- 画布模型、统一命令层与 `ChangeSet` 撤销；JSONL 事件日志（唯一真相）与 SQLite 投影、四路启动恢复。
- 块编辑 / 关系 / 标签 / 画布库；Marquee 框选、滚轮缩放、画布内查找、块菜单。
- 块样式、Markdown 子集渲染、自适应块高与视口重适配；命中测试、编辑器焦点与命令路由。

### Fixed

- 块命中测试、编辑器焦点与命令路由问题（P1 收尾）。

## [0.0.0] - 2026-12-14 — 项目起点

### Added

- 初始仓库、P0/P1 设计文档、P1.1 App 骨架与门禁脚本。
