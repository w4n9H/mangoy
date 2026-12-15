# MangoY 功能设计文档 · P2（接 Agent：一句话生成可编辑画布）

> 状态：已完成（2026-12-14）。前置：P0 D1–D8、P1 地基。本阶段只接 DeepSeek，不做多轮编辑（见 `P2a`）。

## 1. 目标与验收

画布底部一条悬浮输入条：URL / `.md` / 一句话 → 本地识别 → 规划 → 检索 → 读取 → 成稿 → 落块，生成 6–12 块、带关系、可点回来源的画布，可切模型与思考强度；一次 ⌘Z 撤整轮，失败不留半成品。

四条硬验收：
1. URL / `.md` / 一句话各跑通一次，块数 6–12、关系 ≥ 3、正文与来源对得上。
2. 模型不输出坐标：同一输出两次排版一致，块不重叠、不出界。
3. 六类失败（无 key / 链接读不出 / 文件读不了 / 搜不到 / 402 / 429·超时·断网）零残留，错误文案给出下一步。
4. 一次撤销撤整轮，不是撤 N 次。

## 2. 范围

**做**：DeepSeek（OpenAI 兼容 `/chat/completions`）；模型 `deepseek-flash`（默认）/ `deepseek-v4-pro`；独立 Search / Fetch API；唯一入口 = 画布底部悬浮输入条；模型与思考强度 chip（持久化）；模型只出语义 JSON，App 侧确定性排版、两趟量高、一次落块；右栏步骤条 + token/成本读数 + 取消；块挂 `Source`，原文落 `sources/<id>.md`；Keychain 存 key + 测试连接。

**不做**：多供应商/路由；多个入口卡/表单；pi/ACP/子进程/插件；上下文压缩/摘要（两次无历史调用）；会话与轨迹（P3）；模型内建 web 工具；断点续跑/后台生成；自动优化排版。

## 3. 关键决策

- **D-P2-1 只接 DeepSeek**：`POST https://api.deepseek.com/chat/completions`，Bearer key，OpenAI 形状。
  - 价格（2026-12-14）：`deepseek-flash` 上下文 1M / 输出 384K，输入 $0.30/M（缓存命中 $0.006/M）、输出 $1.20/M；`deepseek-v4-pro` $1.32/$0.044/$3.96 每 M；低峰半价。
  - thinking 默认开启（effort=high），关闭须显式 `{"thinking":{"type":"disabled"}}`；thinking 下 temperature/penalty 无效，稳定性只靠 schema + 一次修复。
- **D-P2-2 固定流水线，不做 tool 循环**：本地识别 → 规划 queries（第 1 次模型，thinking off）→ App 调 Search/Fetch → 成稿 JSON（第 2 次模型，thinking on；至多 1 次修复）→ 落块。无历史、可单测、无 reasoning_content 回传契约。
- **D-P2-3 用独立 Search / Fetch API**：`POST /v1/tools/search`、`/v1/tools/fetch`，App 自己调/截断/落盘。内建 web 工具正文加密在 signature 里无法保存为原文，且不可复现。
- **D-P2-4 排版在 App 侧**：模型只给分区/顺序/文本/关系；App 确定性排版 → 视图量高 → 同一 ChangeSet 内一次 `setFrames`。

## 4. 接口契约

**端点**：生成/规划 `POST https://api.deepseek.com/chat/completions`；模型清单 `GET /models`（测试连接）；搜索 `POST /v1/tools/search`；读页 `POST /v1/tools/fetch`。

**成稿 schema**（`response_format: json_object`、thinking enabled、不带 tools；多键不算错、缺键算错）：
```jsonc
{
  "title": "≤40 字单行",
  "tags": ["≤4 个，各 ≤12 字"],
  "sections": [                        // 4–12，目标 6–9
    {"text": "Markdown 子集，≤200 字", "shape": "card|note|quote|pill|code",
     "tint": "plain|sand|sage|rose|sky|violet|graphite", "role": "lead|point|detail|claim|citation"}
  ],
  "relations": [                       // sections≥4 时 ≥3；端点用下标
    {"from": 0, "to": 1, "label": "supports|cites|contrasts|extends"}
  ]
}
```
校验与修复（`CanvasDraftValidator`）：缺键/类型错/越界/自环/重复边/段数不合法/关系不足 → 错误清单回问**一次**；仍不合格或关系 1–2 条 → 降级按段切 4–6 块纯文本（无关系）并在右栏说明。超 12 段截到 12 并合并尾部。长度超标先修复一次，仍超则收下并灰字提示（不降级）。

**Search / Fetch 硬参数**：Search `{query, count: 6, need_content:false}`；Fetch `{url}`（http/https、≤8192 字、带 host、无账密）；单次超时 20s；最多 5 次尝试，退避 1/2/4s；仅 408/429/5xx 重试；输出 ≤2000 行 / 80KB / 单页 8k 字符；内网地址本地预检直接拒（10/8、127、169.254、172.16–31、192.168、100.64–127、localhost、`.local/.internal/.lan` 及非规范写法）。选页：`authority ≥3` 或 `rerank ≥1.5` → 按 rerank 降序去重 → 取前 3 页，403/404 顺延，总尝试 ≤5。

**排版器 `CanvasLayoutPacker`**：列数 n≤4→1、5–8→2、9–12→3；列宽 340、列距 40、行距 36（超界缩列宽 340→300→260，不缩字号）；首块（排版序）跨列；citation 强制 `code/graphite/small`；高度 `44 + 17.4 × 行数` 估算后两趟量高重算；全部 frame 夹在画布内。单测：两次输出一致、两两不相交、界内。

**块内 Markdown**：仅 P1 子集（标题、列表、有序列表、粗体、行内代码、引用、公式占位）；提示词禁止表格/图片/链接语法。长度口径：单块 ≤200 字、全张 ≤2000 字、块数 6–9（硬界 4–12）；提示词含负向清单与自检。

## 5. 写入路径

- 三分支（URL → Fetch + 1 条补充 query；文件/长文 → 读本地不联网；其它 → Search 2–3 query → Fetch ≤3）汇入同一 `AgentSession.run → CanvasDraft → CanvasCommand → CanvasStore`，一个 Draft、一条 ChangeSet、一次撤销。
- 只调用 P1 已有命令；`origin: .agent(session:)`；`intent` 必填；P2 只写新建画布。
- 来源：块正文 ≤200 字；页面原文落 `~/.mangoy/canvases/<id>/sources/<sourceID>.md`；来源元数据入 `sources` 表（含 `capturedAt` 并显示）；块 `⋯` 可打开只读原文面板。P1 的 `blobs/` 方案作废，改由 `sources/` 承接。
- 取消（按钮/Esc/关窗）：`Task.cancel()` → 不提交任何命令，右栏留“已取消 · 本次调用…”；落块后不可取消，撤销归 ⌘Z；进程被杀无半条 ChangeSet。

## 6. 交互

**输入条**：画布 pane 底部居中 `overlay`（不占布局、不改视口）；宽 `min(720, 宽−48)`，高 44，圆角 12，材质化底；组成 `[📎][输入框][模型 chip][思考 chip][↑]`。空画布常显；画布非空折叠为右下角「新建」胶囊（点击新建空画布并展开输入条）。

**本地识别标签**（常显）：`http(s)` 单链接 → `网页`；`.md/.markdown/.txt` 或绝对路径 → `文档`；粘入 Markdown（`# `/`- ` 且 ≥3 行、≥200 字）→ `长文`；其余 → `主题`。

**模型/思考 chip**：模型 `DeepSeek V4.1 Flash`（默认）/ `DeepSeek V4 Pro`；思考 `关/低/高/最高`（默认高）。写入 `app_state`（`agent.model`/`agent.thinking`），不进事件流；规划调用永远 thinking off，chip 只影响成稿。

**键盘**：`⏎` 提交、`⇧⏎` 换行；`Esc` 先清空再失焦；`⌘V` 粘 URL 只识别不自动提交；提交中只读且发送变停止；无 key 输入禁用并跳设置；成功后清空折叠。

**失败文案（首句说事，第二句下一步；测试断言原文）**：
- 无 key：占位「先去设置里填 DeepSeek API Key」，输入禁用 + 钥匙按钮。
- 403/404：「这个链接读不出正文（403）。换一个链接，或者直接说想要什么。」
- 文件非 UTF-8 / >1MB：「这个文件读不了（不是 UTF-8 或超过 1MB）。另存成 UTF-8 再试。」
- 无结果：「没搜到能用的结果。换个说法，或直接给一个链接。」（红灯在②检索）
- 401：「Key 不对（401）。检查有没有复制完整，或去 DeepSeek 后台重新生成一个。」
- 402：「DeepSeek 账户没余额了（402）。充值后再点一次 —— 重试多少次都是同一个结果。」（不重试）
- 429/408/5xx：「DeepSeek 那边忙（429）。已经自动重试过，等半分钟再点一次。」
- 网络不通：「网络不通：连不上服务器（端口不通，或被代理拦了）。检查代理/公司网再试。」
- 版面溢出（不失败）：「版面超出画布，已把块夹进界内（可能互相压住）—— 删掉几块，或把长块拆短。」

取消必须还原为 `CancellationError`（不显示网络不通、不再重试）；失败红灯落在进行中步骤，否则退到最近已完成步骤。

**右栏步骤条**：`flash · 思考高 · 输入判定「主题」` 头部 + ⓪识别…⑤落块每步行（进行中/完成/跳过/失败）+ `合计 xs · in/out tokens · ≈ ¥x`；费用按实际 usage（含缓存命中价）算；不做百分比假进度。

**落块观感**：自动 `fit()` 目标 70–100%（<70% 视为排版失败）；首块为 lead（violet）；citation 固定深底 code；关系 ≥3，标签限四种。

## 7. Key 与隐私

- Key 仅存 Keychain（`kSecClassGenericPassword`，service `cn.mangoy.deepseek`），不写 UserDefaults/事件流/日志；启动不读，生成时读一次用后释放。
- 请求日志只记端点数/状态码/token/耗时；不记 prompt、URL 只记 host。
- 外发仅 query、目标 URL、素材片段；内网地址预检拒绝；抓回原文只落本地。

## 8. 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P2.1 | DeepSeekClient / HTTPClient / SecretStore+Keychain / 设置「模型」页 + 测试连接 | ✅ |
| P2.2 | Search / Fetch client + UrlGuard + RetryPolicy / TextBudget + 错误分流 | ✅ |
| P2.3 | CanvasDraft / Validator / DraftAssembler 一次修复 / DraftFallback | ✅ |
| P2.4 | CanvasLayoutPacker + DraftComposer + `applyTurn/continueTurn` 一轮一条 ChangeSet | ✅ |
| P2.5 | AgentInputBar + InputClassifier + AgentSession 六步编排 + 右栏步骤条 + 取消 | ✅ |
| P2.6 | NetworkReason 中文归因 + 无 key 态 + 溢出提示 + 失败红灯落点 | ✅ |
| P2a | 同画布有界编辑 loop（见 `P2a-editing-loop-design.md`） | ✅ 后续单独文档 |

## 9. 门禁与验证

- `swift test` 全绿（断言先造红）；`xcodebuild build` warnings=0；离线默认不发起真实网络（注入假传输）；真机冒烟单独脚本，未设 key 显式 skip。
- DEBUG 走查口子：`MANGOY_HOME`、`MANGOY_FAKE_KEY`、`MANGOY_API_BASE`、`MANGOY_AGENT_INPUT`、`MANGOY_AGENT_CANCEL_AFTER_MS`、`MANGOY_FAKE_DRAFT`。
- 手测 13 项：URL/文档/主题三类生成（块数、关系、来源可点）、⌘Z 撤整轮、取消、断网、401、402 不重试、无结果无假答案、切画布再切回保持、输入条出现/变高不改缩放、非空画布只剩「新建」胶囊、长文长度约束。全部真机走查通过（其中 ⌘Z 像素级与缩放不动项由事件流与后续走查补证）。

## 10. 风险与边界

- JSON 走形：`json_object` + 严格校验 + 一次修复 + 降级纯文本。
- 关系全是 supports：提示词给四类标签判据，不许自造。
- 长文一屏一块：字数三闸 + 折叠；降级按 400 字切块。
- 排版重叠：两趟量高 + 行高取最大 + 缩列宽不缩字号。
- 内网外泄：本地预检 + 日志只记 host。
- 成本：每画布硬上限 3 search + 5 fetch + 3 次模型调用（含修复）。
- 单供应商风险接受；多 provider 不做；会话/恢复留 P3；手动补块/编辑轮带检索留 P2a/P2b。
- 与 mangox 复用仅限 Search/Fetch 常量、重试分流、URL 预检、模型元数据、错误文案风格；不抄 pi/ACP、多 provider、env 递 key、会话回放。
