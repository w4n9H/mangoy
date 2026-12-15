# P2a 有界编辑 loop（设计稿）

> 状态：已实现（2026-12-15）。定位：P2 的补丁 —— 画布已落块后，用一句话改它；首轮空画布生成仍走 P2 六步流水线。

## 1. 目标与非目标

**目标**：空画布生成 → 同一画布连续编辑（改短/改长某块、合并、加关系）→ 任何一轮一次 ⌘Z 回本轮之前。

**非目标**：无界自主 agent；模型碰坐标（位置/高度全归本地排版）；多画布批量操作、归档/删除。

## 2. 入口解析：一句话拆成三元组

| 字段 | 取值 | 来源 |
|---|---|---|
| `scope` | `new` / `canvas(id)` / `block(id)` | 本地：空画布→new，否则当前画布 |
| `sources` | 0…n 个 `url` / `file` / `pastedText` | 本地确定性抽取 |
| `instruction` | 去掉引用后的剩余文本，可空 | 原文挖掉引用片段 |

- URL 正则 `https?://[^\s，。；、）】"'<>]+` 去尾标点；文件匹配 `(?:~|/)[^\s…]+\.(md|markdown|txt)` 且 `fileExists`，不存在时标「路径读不到」不降级。
- 引用挖空 = 默认「整理这些来源」。
- 意图（analyze/compare/extract/edit/ask）复用既有的规划/第一次 chat 调用，无额外成本；失败退回本地四分支。
- 标签三段式常显可点改：`新建 · 网页 ×1 · 分析` / `改这张 · 第 3 块`。

## 3. Loop 形状与终止

```
指令 → 画布摘要 + op schema → 模型出 1 个 op → 本地校验 → 执行（写命令）→ 量高
→ 回喂 {ok, height, moved, error} → 循环至 done / 超预算 / 用户停止 → 整轮一条 ChangeSet
```

| 终止 | 条件 | 收尾 |
|---|---|---|
| 正常 | 输出 `done{summary}` | 提交整条 cs |
| 超预算 | op > 8 / chat > 12 / 墙钟 > 60s | 提交已完成部分，提示可再说一句继续 |
| 失败/取消 | 连续 2 次同类校验错 / 用户停止 / 网络错误 | `undo(target: cs)` 整轮回滚 |

原则：边改边可见（立即写 + 失败整条回滚），不做草稿区。

## 4. 工具层

6 个工具：`read` / `ls` / `grep` / `search` / `fetch` / `canvas` + 独立 `ask`。不给 bash；坐标不开放。

| 工具 | 参数 | 边界与预算 |
|---|---|---|
| `read` | path, offset?, limit? | ≤1MB；默认前 400 行 + totalLines；非 UTF-8 → `not_text` |
| `ls` | path, pattern? | 单层；≤500 条；只回名字/类型/大小 |
| `grep` | path, pattern, ignore_case?, max_results? | 授权目录、仅 `.md/.txt`、≤200 文件/5MB、命中 ≤50、15s 上限 |
| `search` | query, count? | ≤3 次/轮；6–8 条；保留 date |
| `fetch` | url | ≤5 次/轮；过 `UrlGuard`；80KB 截断并报 omittedLines |
| `canvas` | type + 字段 | 写 ≤8/轮、get ≤4/轮；一个 type 一条命令 |
| `ask` | question, candidates? | ≤1 次/轮；暂停等用户回答 |

**canvas types**：`get`（全文+关系+同列邻居，≤200 字）；`update_text`（≤200 字）；`rename_block`（≤60 字）；`set_style`（四字段白名单）；`add_block`（kind 白名单、必须带 `source{url|path}` 或显式 `source:null`、frame 本地算）；`delete_block`（≤2 块/轮）；`add_relation`（四标签、拒自环/重复）；`remove_relation`（按 from/to/label 三元组）；`done{summary ≤80 字}`。
- 未知字段严格拒（`unknown_field`）；块 ID 用别名 `b1…b9`，执行前查表；`ask` 不属于 canvas type（不写画布）。

**访问闸**（read/ls/grep）：授权根只限本轮用户显式给出的路径、拖入文件或其子目录；一律拒 `/`、`~`、`/System`、`/Library`、`/Applications`、`~/Library`；symlink 解析后须仍在根内；敏感文件黑名单（`.env*`、`.ssh/*`、`id_rsa*`、`*.pem`、`*.key`、`*.p12`、`.netrc`、`credentials*`、`*.kdbx`、`.git/config`）→ `sensitive_path`；体积与文本类型限制同上。相对路径以 `~` 为默认根，解析成绝对路径后仍过三道闸。
- 上下文：system 带当前时间/时区、画布摘要（`bN` + role + 标题 + 前 60 字 + 关系，约 1.5k token）、路径外发提示。

## 5. 提示词硬规则（每条对应校验）

1. 只能用摘要里出现的 `bN`；2. 一次只输出一个 op；3. 不给坐标/尺寸/z 序；4. 单块 ≤200 字、全张 ≤2000 字、title ≤60 字、保留原文术语；5. 关系标签四选一；6. 不确定指哪个块就 `ask` 并给 2–3 候选；7. 完成即 `done`，不顺手优化；8. 最多 8 动作；9. 只用给定工具、无 bash；10. 路径只能来自用户给过的位置，被拒不要换写法重试。

## 6. 回喂与错误

每次执行回一行 JSON + 一句人话（`{ok, block, height, pushed, overflowed}` / `{ok:false, code, message, hint}`）。`height` 来自真实测量；8 种错误码：`unknown_block` / `invalid_enum` / `text_too_long` / `body_too_long` / `relation_duplicate` / `relation_self` / `outside_canvas` / `budget_exceeded`；连续 2 次同类错误停止并说明。

## 7. 增量排版

文本变长只重排该块所在列（下方块整体平移 delta，跨列不动）；变短不上提；新增块插在 `after` 同列下方或列尾；整列超界夹进界内并标 `overflowed`；整张重排为显式动作且二次确认。

## 8. 预算

canvas 写 8 / get 4；read/ls/grep 6/3/4；chat 12；墙钟 60s；摘要约 1.5k token；单轮 ¥0.01–0.05。

## 9. 验收

**单测**：三个原话的引用/指令切分；引用边界（尾随标点、多 URL、不存在路径）；8 种错误码；别名映射；摘要 ≤1.5k 且可反查；一轮 8 op 同一 cs；连续 2 次同类错停止并回滚；read/ls/grep 各闸（根外、敏感、symlink、二进制、超限）且不发网络请求；canvas 未知 type/缺字段/多余字段；ask 暂停 loop。
**手测**：改短某块（只动该块、下方平移、⌘Z 还原）；改长（同列下推不重叠）；合并两块（关系不悬空）；加延伸线；指代不明反问一次；要求新建画布时明确拒绝并建议 ⌘N；停止/断网整轮回滚。

## 10. 风险与拍板

- 风险：模型指错块（反问一次，仍错列候选）；摘要超预算（15 块以上只给标题+角色）；模型顺手优化（提示词+总结只列实际改动）；摘要外发需在设置页写明。
- 已拍板：相对路径以 `~` 为根；指代不中反问 1 次；文件名保持 `P2a-editing-loop-design.md`。

## 11. 右栏 UI（2026-12-15 定）

- 右栏 = 窄化 Agent 对话区：一轮 = 用户气泡 + MangoY 回应（可折叠思考/工具步骤行 + Markdown 正文）；`AgentTurn.turns(from:)` 按 input 切轮，步骤默认收起、失败染橙。
- 历史按画布持久化：`AgentTraceStore` → `<logRoot>/canvases/<canvasID>/agent-trace.jsonl`，切画布/启动 `loadHistory(for:)`；新建 DAG 也写同一轨迹。
- 块外观（形状/底色/字号/对齐）收进块 `⋯` →「外观…」弹层（`BlockAppearancePopover`）。
