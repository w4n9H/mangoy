# MangoY 功能设计文档（P2：接 Agent · 一句话生成一张可编辑画布）

> 状态：草案 v1 · 2026-12-14
> 前置：`docs/P0-functional-design.md` D1–D8 定稿；P1 已交付（74 用例、App 可编）。
> 本阶段**只接一家模型：DeepSeek**；**不引 harness / ACP / pi / 子进程**，不做上下文压缩（理由见 §3.2）。
> 通过后进入 P3（同画布多轮修改 + 整轮撤销）。

---

## 1. 目标与验收（一句话）

**画布下方悬浮一个输入条：粘一个 URL、敲一句话、或把 `.md` 拖进去，右下角能看到"识别 → 检索 → 读取 → 成稿 → 落块"，最后得到一张 6–12 块、带关系线、每块可点回来源的画布；输入条上还能换模型和思考强度；撤销一次整轮消失，失败时画布不留半成品。**

必须同时成立的四条：

1. **同一条输入条，什么都能喂**：URL / `.md` / 一句话各跑通一次（粘进来的长文按 `长文` 处理），块数落在 6–12，关系 ≥ 3，块内文字与来源页面对得上（抽查 3 句）。
2. **模型不给坐标**：同一份模型输出跑两次，排版完全一致（像素级），且块与块不重叠、不出画布边界。
3. **失败不毁东西**：无 key / 链接读不出 / 文件读不了 / 搜不到 / 402 无余额 / 429·超时·断网 —— 六类失败都不产生半张画布，已有画布一个字不动，错误文案说得出"下一步做什么"（§6.1）。
4. **一次撤销撤整轮**：生成完按一次 ⌘Z，画布回到生成前的空态；不是撤 8 次。

---

## 2. 范围

**做**
- 供应商：**只接 DeepSeek**（`https://api.deepseek.com`，OpenAI 兼容 `POST /chat/completions`）
- 模型：默认 `deepseek-flash`（V4.1-Flash-1017），可选 `deepseek-v4-pro`；都 1M 上下文
- 联网：DeepSeek 独立 **Search API / Fetch API**（不走模型内建 `deepseek_web_search`，理由见 §3.3）
- 入口：**一条悬浮在画布下方的输入条**（不是三张卡、不是表单）；输入类型由 App 本地识别（§6.1）
- 输入条上可选**模型**（`deepseek-flash` / `deepseek-v4-pro`）与**思考强度**（关 / 低 / 高 / 最高），选择持久化
- 生成：模型输出**语义 JSON**（分区 / 文本 / 标签 / 关系），App 侧排版、量高、一次落块
- 右栏：Agent 区从"折叠一行"展开为步骤条 + 计数 + 取消 + 成本读数
- 来源：每块挂 `Source`，原文落本地 `sources/<sourceID>.md`，块上显示来源徽标
- Key：Keychain 存取，只在内存里用一次；设置页一个输入框 + "测试连接"

**不做（明确挡住，别偷偷加）**
- 多供应商 / provider 抽象层 / 模型路由（只有一家，抽象是负债；将来加第二家再抽）
- **多个独立入口卡 / 入口表单 / 向导**（一条输入条就够；多一个入口 = 多一次"我要点哪个"的判断）
- pi / ACP / 子进程 / 工具插件（MangoX 那套是"多 agent 常驻 + 定时主动"，MangoY 是一次性生成，不需要）
- **上下文压缩 / 摘要 / 滑动窗口**：P2 每次生成只有**两次无历史的独立模型请求**（识别在本地做），最长一次输入 ≤ 60k tokens，1M 上下文下谈不上压缩（§3.2）
- 多轮追问、会话、轨迹回放（P3）
- 模型内建 `deepseek_web_search` / `deepseek_read_url` 服务端工具（§3.3）
- 自动重试轰炸、断点续跑、后台生成（关窗口就停）
- 生成后再自动"优化排版"、自动补关系（P7 打磨）

---

## 3. 四个定死的决策

### 3.1 D-P2-1 · 只接 DeepSeek，OpenAI 兼容协议

- **结论**：`POST https://api.deepseek.com/chat/completions`，`Authorization: Bearer <key>`，请求/响应按 OpenAI Chat Completions 形状。不启用 DeepSeek 的 Anthropic 兼容口（`/anthropic`）。
- **理由**：一家供应商 + 一种协议，适配面收敛到一张表（§4.1）。选 OpenAI 形状是因为它的流式 `delta` 与 `tool_calls` 拼装是行业最通行的写法，将来真要换家，改动是"换 baseURL + 模型名"，不是"换协议"。
- **模型与价格**（官方价目表，2026-12-14 核）：

| 模型 id | 版本 | 上下文 | 单次最大输出 | 输入（peak，未命中缓存） | 输入（缓存命中） | 输出 | 并发 |
|---|---|---|---|---|---|---|---|
| `deepseek-flash` | DeepSeek-V4.1-Flash-1017 | 1M | 384K | $0.30 / M | $0.006 / M | $1.20 / M | 2500 |
| `deepseek-v4-pro` | DeepSeek-V4-Pro-0813 | 1M | 384K | $1.32 / M | $0.044 / M | $3.96 / M | 500 |

  低峰（UTC 非 01–04 / 06–10 工作日）全部**半价**。`deepseek-v4-flash` 是已退役旧名，仍接受但由 1017 提供服务 —— 代码里只写 `deepseek-flash`。
- **两个必须知道的坑**（官方 Thinking Mode 文档，实测前先记住）：
  1. **thinking 默认是开的**，默认 effort = `high`；关掉要显式 `{"thinking":{"type":"disabled"}}`。
  2. thinking 模式下 `temperature` / `presence_penalty` / `frequency_penalty` **被忽略且不报错** —— 想靠温度稳定输出是幻觉，稳定性只能靠 §4.2 的 schema + 一次修复。
- **否决**：Anthropic 格式（多一层协议差异，收益为零）；同时接两家"以防限流"（P2 的失败重试预算够用，双写 = 双份验收）。

### 3.2 D-P2-2 · 固定流水线（识别 → 规划 → 检索 → 成稿），不做 tool 循环

- **结论**：一次生成 = **2 次模型调用（规划 + 成稿，至多再加 1 次 schema 修复）+ N 次 Search + M 次 Fetch**，顺序固定：

```
⓪ 识别输入          （本地判定 网页/文档/长文/主题，不调模型）
① 规划 queries      （模型第 1 次，thinking off，输出 {"queries":[…]}）
② 检索 / 读取        （App 直接调 Search / Fetch，不经过模型）
③ 写画布 JSON       （模型第 2 次，thinking on，输出 4.2 的 schema）
```

- **理由**（按分量排）：
  1. **没有历史 = 不需要上下文管理**。每次调用的 messages 都是"系统提示 + 本次素材"，两次模型调用之间不共享对话。P2 不需要压缩、摘要、截断策略、token 预算回收 —— 这些全是 tool 循环才带来的问题。
  2. **thinking + tools 有一条硬契约**：请求带 `tools` 时，**每一轮都必须把上一轮的 `reasoning_content` 原样传回**，漏了就 400。不声明 tools，这条契约整条不存在（官方 Thinking Mode 文档 · Tool Calls 节）。
  3. **可测**。每一步都是纯函数：输入 → 请求体 → 响应 → 结构。单测用录制的 fixture，不联网。
- **代价（认）**：模型不能"看到搜索结果后改主意再搜一次"。P2 用固定 N 补：一句话输入给 2–3 条 query、最多 3 页；URL 输入直接 fetch 该页 + 1 条补充 query。**不够聪明但可预期**，这正是 P2 的量级。P3 多轮时再谈"允许一次追加检索"。
- **否决**：agent loop（每轮 tool_call 都要回填 reasoning_content、要管步数上限、要防死循环，换来的好处 P2 用不上）；一次性把搜索塞进模型内建工具（§3.3）。

### 3.3 D-P2-3 · 用独立 Search / Fetch API，不用模型内建 web 工具

- **结论**：`POST /v1/tools/search`、`POST /v1/tools/fetch`，App 自己调、自己截断、自己存原文。

| | 独立 API（选它） | 内建 `deepseek_web_search` / `deepseek_read_url`（不选） |
|---|---|---|
| 谁决定搜什么 | 我在 ① 里定，可复现 | 模型边想边搜，>20 次调用上限，不可复现 |
| 拿得到原文吗 | **拿到 `content`（Markdown）**，能落盘 | 正文在 `signature` / `encrypted_content` 里加密带回，**不能当正文导出** |
| 计费 | $0.75 / 千次成功请求（文本 search 和 fetch 各一档） | 2026-11-18 起服务端工具**不再单独计费**，只算 token |
| 失败可归因 | HTTP 码明确（400/401/402/403/404/408/429/5xx） | 工具结果里 `unavailable`，要二次解释 |

- **原文必须拿得到**：P1 §5.3 明确要求"块 > 16k 时全文落盘"（`docs/P1-functional-design.md:193`），而内建工具的正文是加密字段，落不了盘。这一条直接决定选独立 API。
- 计费差异很小：一张画布 3 search + 3 fetch ≈ $0.0045 ≈ ¥0.03，相对模型 token（¥0.1–0.2/张）可忽略。**为可归因和可落盘付这三分钱，值。**

### 3.4 D-P2-4 · 排版在 App 侧，模型只许给语义

- **结论**：模型输出不含任何坐标/尺寸。它给"分区 + 顺序 + 文本 + 关系端点"，App 用**确定性排版器**成帧。
- **理由（有实测）**：块的**真实高度由视图量出来**，不是声明的。P1 第一版文章画布我按 110–150pt 声明高度，应用量完写回 44–76pt，每块原地收缩、行间空出一大片，首行还被视口顶裁掉（`~/.mangoy/canvases/7DD9C215…/events.jsonl` 里 19 条 `block.frames`，例如 arch 块声明 210 → 实测 155）。**模型给的像素坐标必然同样错**，而且它连字宽都算不准。
- **落地方案（两趟，一次提交）**：
  1. 按语义顺序算**行/列**（§4.4 的规则），给出初始 frame（高度用估算值 `44 + 17.4 × 行数`）。
  2. 块视图量高后，App 收齐**全部**实测高度 → 重算 y（行高 = 本行最高块 + 行距）→ **一次 `setFrames`**。
  3. 两次 `addBlock`/`setFrames` 都在**同一个 ChangeSet** 里，用户只看到一次落块、一次撤销。
- **否决**：让模型输出 `x/y`（错得没边，还要写"重叠修正"补丁）；用 `LazyVGrid` 之类容器布局（块要能被用户拖走，frame 必须是数据，见 P1 §7.2）。

---

## 4. 接口契约

### 4.1 端点清单（全部只用这几个）

| 用途 | 方法 | 地址 | 鉴权 |
|---|---|---|---|
| 生成 / 规划 | POST | `https://api.deepseek.com/chat/completions` | `Bearer` |
| 模型清单（接"测试连接"） | GET | `https://api.deepseek.com/models` | `Bearer` |
| 搜索 | POST | `https://api.deepseek.com/v1/tools/search` | `Bearer` |
| 读页 | POST | `https://api.deepseek.com/v1/tools/fetch` | `Bearer` |

模型清单这一条照 MangoX 的做法：`baseURL + "/models"`（`mangox/Models/ProviderPresets.swift:60`），"测试连接"= 拉清单 + 校验 key，比发一次生成便宜。

### 4.2 成稿那一步：写画布的 schema（唯一的结构化调用）

请求：`thinking: enabled`、`reasoning_effort: high`，**不带 `tools`**，`response_format: {"type":"json_object"}`，温度不设（thinking 下无效）。

```jsonc
// 响应必须能被这段解析（严格校验，多一个键不算错，缺键算错）
{
  "title": "≤ 40 字，不含换行",          // 画布名
  "tags": ["≤ 4 个，各 ≤ 12 字"],
  "sections": [                          // 4–12 个；默认目标 6–9
    {
      "text": "Markdown 子集（见 §4.5），≤ 1200 字",
      "shape": "card|note|quote|pill|code",
      "tint": "plain|sand|sage|rose|sky|violet|graphite",
      "role": "lead|point|detail|claim|citation"   // 只用于排版优先级，不显示
    }
  ],
  "relations": [                         // ≥ 3（sections ≥ 4 时）；端点按 section 下标
    {"from": 0, "to": 1, "label": "supports|cites|contrasts|extends"}
  ]
}
```

**校验与一次修复**（`CanvasDraftValidator`）：
- 键缺失 / 类型错 / 下标越界 / `from == to` / 重复边 / `sections` 不在 4–12 → 把**错误清单**拼进一条 user 消息重问**一次**（不是重试整条流水线）。仍不合格 → 走"降级产物"：把已有素材按段切成 4–6 块纯文本（无关系），并在右栏写明"结构没成，已按段落落地"。
- `relations` 少于 3 条（schema 的 `≥ 3`）但 `sections ≥ 4` → 同样修复一次；修完仍为空则接受 0 边（不造假边），仍是 1–2 条则按不合格走降级。
- 超过 12 段 → 截到 12，多出的内容合并进最后一块，尾部标"（已合并 N 段）"。

### 4.3 检索/读取那一步：Search / Fetch 的硬参数（照抄 MangoX 的实测配置）

MangoX 这套已经在真机上跑过，`mangox/Agent/PiRpcTransport.swift`：

| 项 | 值 | 出处 |
|---|---|---|
| Search 请求 | `{query, count, need_content:false}` | 官方 Search & Fetch 文档 |
| Search `count` | 默认 10，上限 50；我们取 **6** | 同上（1–50） |
| Fetch 请求 | `{url}`，≤ 8192 字符，仅 http/https，带 host，不带账密 | 同上 + `PiRpcTransport.swift:2034` |
| 单次尝试超时 | **20s** | `:2028` |
| 最多尝试 | **5** 次，退避 1s / 2s / 4s | `:2025–2026` |
| 可重试状态码 | **408 / 429 / 5xx** | `:2027` |
| 不可重试 | 400 参数错 · 401 key 错 · 402 无余额 · 403 策略拒 · 404 读不出正文 | 官方 Billing/Errors 文档 |
| 输出上限 | 2000 行 / 80KB / 单页正文 8000 字符 | `:2031–2034` |
| 内网地址 | **本地预检直接拒**（10/127/169.254/172.16–31/192.168/100.64–127、`.local/.internal/.lan`、localhost） | `:2157` `looksInternal` |

> 内网护栏不是洁癖：URL 文本本身会发给 `api.deepseek.com`，**一个内网地址就等于把内网拓扑送出去**，而 DeepSeek 那边根本抓不到它（MangoX 同款注释，`:2154`）。这条 P2 必须移植。

**选页规则**（一句话输入，纯本地、可复现）：
1. 每个 query 取 `results`，按 `authority ≥ 3` 或 `rerank_score ≥ 1.5` 过滤；
2. 按 `rerank_score` 降序、`url` 去重；
3. 取前 **3** 页 Fetch；任一页 403/404 就换下一名，总尝试 ≤ 5。

### 4.4 排版器（`CanvasLayoutPacker`，纯函数，无 UI）

输入：`sections` 数量与 `role`；输出：每块的 `frame`。

- **列数**：`n ≤ 4 → 1 列；5–8 → 2 列；9–12 → 3 列`。列宽固定 **340**，列距 **40**，行距 **36**（P1 实测：340 宽在 70–100% 缩放下可读；行距 36 在实测高度下不再贴脸）。
- **顺序**：`lead` 永远第一块、**跨列**（宽 = 列数×340 + 列距）；`claim`/`citation` 靠后，`citation` 固定 `shape: code, tint: graphite, fontScale: small`。
  **"第一块"按排版序算，不看模型给的 `role`** —— 模型经常漏给 `lead`，按 role 判会让右列顶上留一整块空洞（P2.5 真机撞见，已改成与配色同一口径）。
- **分行**：按顺序填列，每列块数均衡（差 ≤ 1）；`role: detail` 的块与它前面的 `point` 同列优先。
- **高度**：初始 `44 + 17.4 × 估算行数`；量高后重算（§3.4）。
- **边界**：所有 frame 夹到 `[0, canvas.size]`，画布默认 2400×1600，超出就缩列宽（340 → 300 → 260），不缩字号。
- **验收**：同一输入两次调用输出 byte-identical；任意两块不相交；全部在界内（单测 3 条）。

### 4.5 块内文本的 Markdown 子集

只允许 P1 解析器已经支持的那几样（`MangoYCore/Sources/MangoYCore/Markdown/MarkdownParser.swift`）：`#`–`######` 标题、`-` 列表、`1.` 有序列表、`**粗体**`、`` `行内代码` ``、`>` 引用、`$$公式$$`。
提示词里**明确写"不要表格、不要图片、不要链接语法"**（P1 解析器不认，会出现字面 `|` 和 `![`）。
每块 ≤ 1200 字；一块只讲一件事（对应 boss 2026-12-14 的反馈：同类条目**合块**，不许一句一块）。

---

## 5. 写入路径与数据（D2 的落地）

### 5.1 一条输入条，三个分支，同一个终点

```
输入条一次提交
  ├ 像 URL      → Fetch 该页（+1 条补充 query）
  ├ 像文件/长文  → 读本地 .md（不联网）
  └ 其它        → Search 2–3 条 query → 选页 → Fetch ≤3
        ↓
AgentSession.run(input) → CanvasDraft → CanvasCommand → CanvasStore → 一条 ChangeSet
```

- 分支只决定"素材怎么来"，后面全同一条路：**一个 Draft、一个 ChangeSet、一次撤销**。
- 只调 P1 已有的命令：`createCanvas` / `addBlock(kind:frame:text:source:)` / `addRelation` / `setCanvasTags` / `renameCanvas` / `setFrames`。**不新增写路径**，`CanvasStore` 之外不碰事件流。
- `origin: .agent(session: UUID)`（`MangoYCore/Sources/MangoYCore/Command/Origin.swift:6`，P1 已留位）；`intent` 必填，一个字："整理 <标题>"，右栏原文显示。
- **P2 只写新建画布**。已有画布不接生成（"继续改这张"是 P3），所以"失败不毁东西"天然成立；输入条在非空画布上折叠成"新建"胶囊，从 UI 上就不给人"在原地改"的错觉（§6.1）。

### 5.2 ChangeSet 粒度：整轮一条

| 方案 | 撤销体验 | 事件流 | 选 |
|---|---|---|---|
| 每块一条 ChangeSet | 撤 8 次才干净 | 8 条，噪声大 | ✗ |
| **整轮一条**（含 `addBlock`×n + `addRelation`×m + `setFrames`） | **一次 ⌘Z 全撤** | 1 条，`undo` 指一下就行 | ✓ |
| 落块时直接改投影、不进事件流 | 撤不了 | 真相分裂 | ✗✗ |

代价：块之间"边写边显示"没有（画布在落块前是空的，右栏在动）。**这是刻意的**：P2 要的是"要么完整要么没有"，不是打字机效果。

### 5.3 来源与原文（顺手把 P1 的欠账还掉）

P1 §5.3 留了一条：块 > 16k 会截断，全文应落 `blobs/<blockID>.txt`，但**没做**（`docs/P1-functional-design.md:195`、§10 `:404`）。P2 换一种更省的做法，并且不再欠：

| 东西 | 去哪 | 说明 |
|---|---|---|
| 块正文 | `blocks.text`（≤ 1200 字） | 模型蒸馏后的结构化文本，人可编辑 |
| 页面原文 | `~/.mangoy/canvases/<id>/sources/<sourceID>.md` | Fetch 回来的 Markdown 原样落盘，≤ 80KB（§4.3 上限） |
| 来源元数据 | `sources` 表 + `Source(kind:.web, title, url, capturedAt)` | `capturedAt` 必须显示：用户要能判断"这是什么时候的" |

于是**块文本永远碰不到 16k 上限**，`blobs/<blockID>.txt` 这套可以**正式不做**（P1 §5.3 的 `blobs` 路径在 P2 文档里作废，改为 `sources/`）。块右上角 `⋯` 的"查看来源…"从灰变亮：打开 `sources/<id>.md` 的只读面板（复用 P1 查找面板样式）。

### 5.4 中断与取消

- 取消（右栏按钮 / 关窗口 / Esc）→ `Task.cancel()` → URLSession 取消 → **不提交任何命令**，画布保持空，右栏留一行"已取消 · 本次调用了 3 次检索"。
- 落块之后没有取消：ChangeSet 一次提交完，撤销归 ⌘Z。
- 进程被 kill：没有半条 ChangeSet（事件流整批一次 write，P1 已验"半行截断只丢那一条"），重开是空画布。

---

## 6. 交互规格

### 6.1 悬浮输入条（唯一入口，取代 P1 的三张空态卡）

**位置与形态**
- 贴画布 pane 底部居中，`overlay` 而非布局的一部分：**输入条出现/消失不改变视口，不动已 fit 的缩放**（P1 `fitToViewport` 按视口算，多占 60pt 就会重排）。
- 宽 `min(720, 视口宽 − 48)`，单行高 44，圆角 12，`.ultraThinMaterial` + 1px 分隔线（与 P1 右栏同一套材质，不引入新样式）；距底 16。
- 组成：`[📎 附件] [输入框 grow] [模型 chip ▾] [思考 chip ▾] [↑ 发送]`。
- 空画布常显；**画布非空时折叠成右下角「✨ 新建」胶囊**（与缩放控件同排靠左），点它 = 新建一张空画布并展开输入条 —— 语义上"输入永远是新建一张"（§5.1），不给人"在原地追加"的错觉。

**输入识别（本地、零 token，提交前就显示"我把它当什么"）**

| 判定（按顺序） | 条件 | 分支 | 输入框右上角标签 |
|---|---|---|---|
| URL | trim 后是单个 `http(s)://` 地址，≤ 8192 字 | Fetch 该页（+1 条补充 query） | `网页` |
| 文件 | 拖入/选择 `.md`/`.markdown`/`.txt`，或整段是存在的绝对路径 | 读本地文件，不联网 | `文档` |
| 长文 | 含 `# ` / `- ` 且 ≥ 3 行、≥ 200 字（粘进来的 Markdown） | 直接成稿，不联网 | `长文` |
| 其它 | 其余 | Search → Fetch | `主题` |

标签常显：**不许自己猜完了不说**。识别错时用户能立刻看懂为什么走错路（比如把带空格的 URL 判成主题）。

**模型与思考（两个 chip，选择持久化到 `app_state`）**

| chip | 可选项 | 默认 | 说明 |
|---|---|---|---|
| 模型 | `DeepSeek V4.1 Flash` / `DeepSeek V4 Pro` | Flash | 影响 ①规划 与 ④成稿 两次调用；Pro 输入贵 4.4 倍（§4.1） |
| 思考 | `关` / `低` / `高` / `最高` | **高** | 关 → `{"thinking":{"type":"disabled"}}`；低/高/最高 → `reasoning_effort: low/high/max` |

- 两个选择写 `app_state`（键 `agent.model` / `agent.thinking`），**不进事件流**：它们不改画布内容，进了会让"撤销"撤到模型切换上。
- ① 规划那次调用**永远 thinking off**（只要 2–5 个 query，开思考是白花钱）；chip 只作用于 ④ 成稿。步骤条头部显示实际组合："flash · 思考 高"。
- chip 展开时给一句成本提示："思考最高：更慢更贵，适合结构复杂的长文"。

**键盘与状态**

| 键 / 状态 | 行为 |
|---|---|
| `⏎` | 提交（输入框不插换行；`⇧⏎` 换行，长文粘贴不受影响） |
| `Esc` | 有内容先清空，再按一次失焦（不关画布、不改缩放） |
| `⌘V` 粘 URL | 立即识别并显示 `网页` 标签（**不自动提交**） |
| 提交中 | 输入条只读 + 发送变 `停止`（同一个 `Task.cancel`，§5.4） |
| 无 key | 输入框禁用，占位"先去设置里填 DeepSeek API Key"，点击直达设置页 |
| 提交成功 | 清空并折叠成"新建"胶囊 |

**失败文案（首句说事，第二句说下一步）**

| 情况 | 首句 · 下一步 |
|---|---|
| URL 读不出正文（403/404） | "这个链接读不出正文" · 换一个，或直接说想要什么 |
| 文件非 UTF-8 / > 1MB | "这个文件读不了（不是 UTF-8 或超过 1MB）" · 另存成 UTF-8 再试 |
| 主题搜不到 | "没搜到能用的结果" · 换个说法，或直接给一个链接 |
| 402 无余额 | "DeepSeek 账户没余额了" · 充值后再点一次（**不自动重试**） |
| 429 / 408 / 5xx | "DeepSeek 那边忙" · 已重试 5 次，稍后再点一次 |
| 网络不通 | "网络不通" · 检查网络/代理（2026-12-14 真踩过：链路抖动时 push 和 https 一起挂） |

### 6.2 右栏步骤条（Agent 区展开后）

```
flash · 思考高 · 输入判定「主题」
⓪ 识别          主题                      0.0s
① 规划查询      2 条 query               0.6s
② 检索          3 次 · 命中 11 条         2.1s
③ 读取          2 页 · 14.3k 字符         3.4s
④ 成稿          8 块 · 5 条关系           9.8s
⑤ 落块          一次提交                  0.1s
────────────────────────────────────
合计 16.1s · in 41.2k / out 3.8k · ≈ ¥0.12
```

- 每步一行，状态 `进行中 / 完成 / 跳过 / 失败`；失败行展开显示 HTTP 码 + 一句人话（§4.3 的分流表）。
- 计数与费用是**读数**不是估算：`usage` 字段直接取（`prompt_tokens` / `completion_tokens` / `prompt_cache_hit_tokens`），按 §4.1 价目换算，缓存命中的 token 按命中价算 —— **不能拿"未命中"价乘总数**，那是虚高 5 倍。
- 进度只在这一栏动，画布在 ⑤ 之前保持原样（空）。**不做假进度条**：没有百分比，只有"第几步 / 第几页"。

### 6.3 落块后的观感（验收看得见的部分）

- 自动 `fit()`（P1 已有：按内容包围盒 + 48pt padding，`WorkspaceModel.swift:141`），目标缩放 **70–100%**；掉到 60% 以下说明块太多/太宽，视为排版失败（单测断言 zoom ≥ 0.7）。
- 第一块是 `lead`（标题 + 一句话结论），颜色取 `violet`（P1 的强调色）；来源卡固定深底 `code` 块（P1.7 的 graphite 不受深浅色影响）。
- 关系线 ≥ 3 条，标签只用 P1 那四个（支持 / 引用 / 对比 / 延伸）。

---

## 7. Key 与隐私

| 项 | 规定 |
|---|---|
| 存放 | **Keychain**（`kSecClassGenericPassword`，service `cn.mangoy.deepseek`），不写 `UserDefaults`、不写事件流、不写日志 |
| 使用 | 进程启动不读；用户触发生成时读一次进内存，请求结束即释放；设置页只在"测试连接"时读 |
| 日志 | 请求日志只记"端点数 / 状态码 / token 数 / 耗时"，**不记 prompt、不记 URL 全文**（URL 只记 host） |
| 外发范围 | 只有三类东西出门：`query` 文本、目标 URL、给模型的素材片段。设置页用一句话说清："你的查询和网页地址会发给 api.deepseek.com" |
| 内网 | §4.3 的 `looksInternal` 预检，命中即拒并提示"内网地址不外发" |
| 原文 | Fetch 回来的正文只落本地，不回传、不上传 |

> 为什么不用"环境变量兜底像 MangoX"：MangoX 是 pi 子进程要靠 env 递进去（`MANGOX_DEEPSEEK_KEY`），MangoY 是进程内调用，**多一条 env 路径就多一处泄漏面**。只留 Keychain 一条。

---

## 8. 分步计划（每步独立可验，门禁全绿再进下一步）

| 步 | 做什么 | 产出（能看到什么） | 门禁 |
|---|---|---|---|
| **P2.1** ✅ | 已实现（2026-12-14）：`DeepSeekClient` + `HTTPClient`（`URLSession`，协议注入供假传输）+ `SecretStore` / `KeychainSecretStore`（service `cn.mangoy.secrets`）+ 设置页「模型」页 | 存/清 key；真 key 实测「连通 · 可用模型 2 个（deepseek-flash / deepseek-v4-pro）」 | 单测 81 cases；真机 401 文案与真实 key 200 各一次 |
| **P2.2** ✅ | 已实现（2026-12-14）：`SearchClient` / `FetchClient` + `UrlGuard` + `RetryPolicy` / `TextBudget`；`DeepSeekError` 加 `.fetchUnavailable(403/404)` 一档 | 35 条新单测（假传输，零联网）；修掉两个真 bug：不可重试码被宽 `catch` 捞回又重试满 5 次、放弃前多睡一次 4s | 门禁绿：step1 117 用例（116 pass + 1 跳过）· step2 0 warning。**真 key 端到端留到 P2.5 手测**（本步只验参数与分流） |
| **P2.3** ✅ | 已实现（2026-12-14）：`CanvasDraft` / `DraftRole` / `DraftIssue` / `CanvasDraftValidator` / `DraftAssembler`（一次修复）/ `DraftFallback` | 28 条新单测；**坑**：`any is Bool` 会把 `NSNumber` 的 0/1 认成布尔，关系 from=0/to=1 全被丢（改用 `CFBooleanGetTypeID` 区分） | 门禁绿：step1 145 用例（144 pass + 1 跳过）· step2 0 warning。合法/缺键/越界/自环/重复边/13 段各一条；修复请求只发一次（spy 计次） |
| **P2.4** ✅ | 已实现（2026-12-14）：`CanvasLayoutPacker`（确定性排版 + 两趟量高）+ `DraftComposer`（lead 用 violet、citation 固定 code/graphite/small）+ `store.applyTurn` / `continueTurn`（一轮一条 ChangeSet；第二趟 `setFrames` **追加进同一条**，不新增撤销步） | `MANGOY_FAKE_DRAFT=1` 铺出一张 6 块 2 列画布（缩放 97%，lead 跨列、citation 深底垫底、关系 4 条） | 16 条新单测（确定性/无重叠/界内/列宽 340→300→260/一次撤销全撤/失败零残留）；临时库实测 21 条事件**同一个 cs** |
| **P2.5** ✅ | 已实现（2026-12-14）：`AgentInputBar`（📎/输入框/标签/chip/↑，非空画布只剩「新建」胶囊）+ `InputClassifier`（网页/文档/长文/主题）+ `AgentSession` 六步编排 + `ChatClient` / `DeepSeekPricing` + 右栏步骤条与计费读数 + 取消 | 三类输入各一次：URL 8 块 4 关系（¥0.030）、`.md` 9 块 7 关系（¥0.008）、主题 9 块 8 关系（30.1s / ¥0.057）；取消留「已取消 · 本次调用了 3 次检索、2 次读取、1 次模型调用」且画布空 | 30 条新单测（chat/计费/识别/选页/提示词/取消读数）。**三个真 bug**：①`DeepSeekError` 未接 `LocalizedError`，右栏打出 `fetchUnavailable(404)`；②取消被检索/读取的 `catch` 吞掉，循环继续把该格标成 ✓；③`lead` 跨列按 role 判，模型漏给时右列顶上留空洞。`kill -9` @3.5s：五张表 0 行、无 `canvases/` 目录，重开库正常 |
| **P2.6** | 失败路径收口（六种）+ 空态/错误文案 + 文档回填 | 断网、错 key、无余额都能说人话 | 六种失败各手测一次，画布零残留 |

**每步一个 commit**；P2 全部做完再停下等拍板（P0 D8：不自动提交）。

---

## 9. 门禁与手测清单

**自动（`scripts/gate.sh` 扩一项）**
1. `swift test` 全绿，新增用例覆盖 §8 各步列出的反例（**每个断言先造一次红**）。
2. `xcodebuild build` warnings = 0。
3. 离线默认：测试进程**不发起任何真实网络请求**（`HttpTransport` 在测试里必须注入假实现，CI 里断网也能绿）。
4. 真机冒烟单独一条、需环境变量：`DEEPSEEK_API_KEY=… ./scripts/smoke/p2-live.sh`，**没设就 skip 并打印"跳过（无 key）"** —— 不伪装成通过。

**手测 12 项**

| # | 动作 | 通过标准 |
|---|---|---|
| 1 | 输入条粘一个公众号/新闻 URL | 标签变 `网页`，出 6–12 块、关系 ≥ 3、来源徽标可点开原文 |
| 2 | 拖入/选一个 5KB `.md` | 标签 `文档`，按文档结构分块，标题/列表不丢 |
| 3 | 输一个主题（如"冰岛人口"） | 标签 `主题`，走完检索+读取，结论句能对上原文 |
| 4 | 生成完按一次 ⌘Z | 画布回空态 |
| 5 | 生成中点 `停止` | 3 秒内停，画布空，右栏留"已取消" |
| 6 | 断网后生成 | 说"网络不通"，不卡死、不半张画布 |
| 7 | 错误 key | 401 文案，输入条可继续编辑（改 key 后重试） |
| 8 | 无余额（402） | "账户没余额了"，且**不重试** |
| 9 | 搜一个搜不到的主题 | "没搜到"，画布空，无假答案 |
| 10 | 生成后切到另一张画布再切回 | 缩放与内容原样（P1 的 `onChange(selectedCanvas)` 不回归） |
| 11 | 空画布 hover 输入条 / 提交中 | 输入条出现、变高、切换状态时**缩放百分比不动**（不改视口） |
| 12 | 在有内容的画布上找输入条 | 只剩右下角「新建」胶囊；点它 → 新空画布 + 输入条展开 |

---

## 10. 风险与明确后置

| 风险 | 判断 | 处置 |
|---|---|---|
| 模型输出 JSON 走形 | 高（thinking 下 temperature 无效，只能靠 schema） | `response_format: json_object` + 严格校验 + **一次**修复 + 降级按段落落块 |
| 关系线被模型写成废话（全是 supports） | 中 | 提示词给每个标签一句判据（引用=有出处、对比=观点相反、延伸=补一层）；标签只用四个，不许自造 |
| 长文进块导致"一屏一块" | 中 | 每块 ≤ 1200 字 + 目标 6–9 块；超出发 `fold`（P1 已有折叠条） |
| 排版在窄列下块变高、互相顶到 | 中（P1 实测踩过） | 两趟量高 + 行高取本行最大 + 行距 36；缩列宽而不是缩字号 |
| 内网 URL 外泄 | 低但后果重 | §4.3 预检；日志只记 host |
| 成本失控（用户连着生成） | 低 | 每画布硬上限：3 search + 5 fetch + 3 次模型调用（含 1 次修复）；超了报"这次查得太多，先停一下" |
| 供应商单点（DeepSeek 挂了/限流） | 中 | P2 明确接受：失败就失败，文案说清；**不做**多 provider 兜底 |
| 上下文压缩 | **P2 不需要** | 每次请求无历史，最长输入 ≈ 60k/1M；P3 多轮时口径 = "只带最近 2 轮 + 结构化摘要"，仍不引 harness |

**明确后置**
- 多轮追问 / 会话恢复 → P3
- 手动"再补一块/再补一条关系" → P3
- 本地小模型（Qwen 部署后）与 embedding → P5
- 落块时的流式打字效果 → 不做（§5.2 的取舍）
- 原文面板的全文搜索 → P4（FTS 阶段一起）

---

## 11. 与 mangox 的复用边界（读代码时别照抄错地方）

| 照抄 | 不抄 |
|---|---|
| Search/Fetch 常量、重试表、状态码分流、URL 预检（`PiRpcTransport.swift:2018–2200`） | pi 子进程 / ACP / 扩展热挂载（MangoX 是多 agent 常驻，MangoY 是一次性） |
| 模型预设元数据（`ProviderPresets.swift:60–70`：1M 上下文、384K 输出、thinkingLevelMap） | 四家 provider 预设库（MangoY 只留 DeepSeek） |
| 错误文案"人话化"的写法 | 环境变量递 key（MangoY 只走 Keychain） |
| 输出截断上限（2000 行 / 80KB / 8k 字符） | 会话轨迹落盘与回放（P3 再谈） |
