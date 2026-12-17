# MangoY

macOS 原生的**个人知识现场**：URL / Markdown / 一个模糊问题进来，出来一张有限画布；多张画布靠标签与显式关系连成可检索的个人知识图谱。还能在应用内直接「问全库」（带引用的回答或明确拒答），并把同一套只读 RAG 能力开放给本机其他应用。

当前版本 **0.1.5**；完整变更见 [`CHANGELOG.md`](CHANGELOG.md)。

> 设计原则：终点不是「Agent 给出答案」，而是「一张用户还会再打开、愿意继续改的画布」。MangoY 被动——你坐下来整理时它递东西，人始终是主导。

## 功能概览

- **有限画布**：文本块 / 文字展示块，拖拽、缩放、拖空白平移、框选（`⌥` 拖动）、画布内查找（`⌘F`）、Markdown 子集渲染与自适应高度。
- **事件流为唯一真相**：每张画布一个 append-only `events.jsonl`；SQLite 只是可重放重建的投影（含 FTS5 索引）。
- **整体撤销 / 崩溃恢复**：每轮 Agent 修改一条 `ChangeSet`，可整轮撤销；异常退出后启动补全记录并可重发。
- **Agent 编辑闭环**：底部输入卡 → DeepSeek 原生 function calling（请求带 `tools`，模型自主决定 `fetch/search/read/canvas/create_canvas/done` 等工具）→ 校验与确定性布局 → 落块；底栏胶囊可选模型与思考强度（关/低/高/最高，渐变滑轨）；支持取消、断网与无 key 失败态；右栏显示步骤与 trace。
- **知识网络**：标签筛选 / 重命名 / 合并；跨画布显式关联与图谱面（确定性布局、可拖拽钉住、摘要卡）；跨画布全文搜索（中文 bigram + 单字回退）。
- **库内问答（P5.1）**：「搜索 | 提问」页签；FTS5 OR 宽召回 → LLM 相关性筛选（默认阈值 6，可在设置里调）→ 带 `[n]` 引用的回答 / 明确拒答 / 冲突并列；引用可点回来源块；设置 → 库内问答可调模型、召回数、证据预算与筛选阈值。
- **开放服务（P5.2）**：默认关闭，只监听 `127.0.0.1:<port>`（默认 8787），每次开启生成一次性口令（只存内存）；只读接口 `GET /v1/health`（免口令）、`POST /v1/search`、`POST /v1/ask`；可限定可读标签范围；设置 → 开放服务可看状态、口令、范围与最近 50 条调用记录（`~/.mangoy/service/calls.jsonl`，不记录口令）。不提供外部写入能力。
- **画布分享 / 导出图片**：画布右上角胶囊「分享」（`⇧⌘E`）把当前画布出成 2x PNG + TIFF 放进剪贴板，底部带 `MangoY · 画布标题 · 时间` 署名行；「导出 PNG」（`⌥⌘E`）存成干净图片文件（裁到内容包围盒，随系统浅/深色）。
- **界面与打磨（P6）**：浅色「鲸蓝纸」/ 深色「深海墨蓝」主题（三档外观）；`ShortcutCatalog` + 快捷键一览（`⌘/`）；统一空态；200 块画布平移/缩放 ≈30fps（总览位图缓存 + 细节态视口裁切 + 缩放预览）；本地五项行为信号（设置 → 数据「使用情况（仅本机）」，不联网、不记原文）。

## 环境与构建

- macOS 14+，Xcode 15+（Swift 5.9 toolchain；本机 `xcode-select` 可能指向 CommandLineTools，门禁脚本会自动选 `/Applications/Xcode.app`）。
- 无外部包依赖；Core 是本地 Swift Package `MangoYCore`，App 是 `mangoy.xcodeproj`（SwiftUI）。

```bash
# 一键门禁：Core 单测 + App Debug 构建
./scripts/gate.sh
# 构建产物
open build/Build/Products/Debug/mangoy.app

# 只跑 Core 单测 / 指定用例
swift test --package-path MangoYCore
swift test --package-path MangoYCore --filter ServiceTests
```

### 应用图标与发布

- 图标源图 `icon_work/AppIcon.png` 由 `icon_work/draw_icon.py` 程序化生成（候选在 `icon_work/candidates/`，需 anaconda 的 numpy + Pillow）；选定后 `bash scripts/gen-icon.sh` 生成全 10 档 `mangoy/Resources/AppIcon.icns`，`mangoy/Info.plist` 用 `CFBundleIconFile` 引用（不用 asset catalog：actool 档位不全）。
- 推 `v*` tag（或手动触发 `.github/workflows/release.yml` 填版本号）→ 跑 `scripts/gate.sh` → 编未签名 Release arm64 `.app` → 断言架构 / bundle id / 版本 / 图标 → 模拟下载者跑安装脚本 → 打 zip + `checksums.txt` → 创建 GitHub Release。手动触发不填版本号只跑门禁与构建。
- 安装：Release 附带 `MangoY-<ver>-install.sh`（由 `scripts/install-from-release.sh` 打包）：解包 → 清 quarantine → ad-hoc 重签 → `codesign --verify --strict` → 检查同名副本 → 启动验证，默认装到 `~/Applications`。
  ```bash
  shasum -a 256 -c checksums.txt
  bash MangoY-0.1.5-install.sh MangoY-0.1.5-arm64.zip
  ```

## 目录结构

```
docs/                各阶段设计稿与落地记录（P0 总纲 → P6 打磨与指标）
MangoYCore/          无 SwiftUI 的核心包：Model / Store / Journal / Command / Projection /
                     Search / Agent / RAG / Service / Metrics
mangoy/              SwiftUI App：三栏工作台、画布 / 图谱 / 搜索面、Agent 栏、设置页、Theme
scripts/gate.sh      门禁脚本（step1 swift test；step2 xcodebuild build）
scripts/theme_guard.py 主题硬编码 / 字号 / 对比度静态守卫
scripts/gen-icon.sh  从 icon_work/AppIcon.png 生成全档 AppIcon.icns
scripts/install-from-release.sh  Release 包本地安装 / 重签脚本（随 Release 附为 MangoY-<ver>-install.sh）
icon_work/           图标源图与程序化绘制脚本
.github/             Release workflow 与发布说明后缀
CHANGELOG.md         版本与阶段变更摘要
```

## 数据与隐私

数据默认都在 `~/.mangoy/`（可用环境变量 `MANGOY_HOME` 指向隔离目录）：

| 路径 | 内容 |
|---|---|
| `canvases/<canvasId>/events.jsonl` | 画布事件流（唯一真相，append-only） |
| `canvases/<canvasId>/agent-trace.jsonl` | Agent 每轮调用 trace |
| `mangoy.db` | SQLite 投影（块 / 关系 / 标签 / 画布元数据 / FTS5 索引） |
| `rag/config.json` | 库内问答参数 |
| `service/config.json` | 开放服务端口与可读范围（开关状态不持久化） |
| `service/calls.jsonl` | 外部调用记录（不含口令与库内容全文） |
| `metrics/events.jsonl` | 本地使用指标事件（仅 ID / 枚举 / 时间，不记原文、不联网） |

- DeepSeek API Key 存 Keychain（`SecretStore`），不写入画布、日志或调用记录。
- 开放服务默认关闭、退出即停；口令只存在内存，关闭或重新生成即失效；调用记录与响应都不回显口令。
- 本机任意进程都能连 `127.0.0.1`，因此服务只做只读暴露，不宣称「仅本机 = 安全」。

## 文档

- `docs/P0-functional-design.md`：定位、技术决策（D1 JSONL 唯一真相、D2 统一写入、D8 门禁纪律）与阶段顺序
- `docs/P1…P4-functional-design.md`：画布闭环 / Agent 闭环 / 稳定性 / 知识网络
- `docs/P5-functional-design.md`：库内问答与能力开放（含接口协议、验收清单与落地记录）
- `docs/P6-functional-design.md`：主题重做 / 性能与代码审查 / 快捷键、空态与本地指标
- `CHANGELOG.md`：版本变更记录（当前 `0.1.5`）

## 许可

Apache License 2.0，见 `LICENSE`。
