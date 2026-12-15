# MangoY 功能设计文档 · P3（会话与撤销：跨轮可追溯）

> 状态：已完成（2026-12-15，P3.1–P3.6 门禁绿 300 用例）。前置：P2a（`0.0.2`，272 绿）。不改 P2a 的 loop/工具/预算，不改 D1（事件流是唯一真相）。

## 1. 目标与验收

同一张画布连续对话，前后接得上、能整轮退回、出事说得清。

1. 连续 5 轮：改短块 → 加块 → 连线 → 「刚才那块再压一句」→ 删关系；指代正确，已撤销状态不被当现状。
2. 第 5 轮后 `⌘Z`：回到第 4 轮末（整轮一次撤），右栏第 5 轮标「已撤销」；`⌘⇧Z` 可恢复。
3. 第 3 轮中 `kill -9`：重启识别未完成轮、自动撤回半截改动、右栏留「异常退出」；前两轮保留；再启不重复处理。
4. 断网发一句：不假装成功、画布不动、原句可重发。

**不做**：多会话/会话列表（一张画布 = 一条连续对话）；跨画布记忆（P5）；时间旅行（线性撤销）；多窗口协同；自动重试轰炸。

## 2. 会话模型

- **线程 = canvasID，一轮 = TurnID**；`Origin.agent(session:)` 直接用 TurnID（= `runID`），旧 UUID 事件照解码，仅匹配不上新轮。
- **对话记录两段写**（`agent-trace.jsonl`，append-only）：`start`（写画布前落 `runID/startedAt/input`）、`finish`（落 `seconds/outcome/changeSetID/entries/model`）。读时折叠：start+finish=一轮；只有 start=`interrupted`；旧裸 `TraceRun` 行按旧格式读。
- **两份真相分工**：事件流答“画布是什么”，trace 答“发生过什么”，靠 TurnID 关联、不互写；撤销不删对话行。
- `outcome` 六选一：`done / asked / overBudget / failed / cancelled / interrupted`（右栏结论只靠它）。
- 切画布：`displayEntries(for:)` 只取当前画布历史；进行中 trace 只挂 `activeCanvas`。

## 3. 跨轮不串味

**3.1 上下文窗口**：每轮提示词 = 【前情】+【当前画布】（每轮重算 `CanvasSummary`）。
- 前情只带最近 3 个未撤销轮，每行 ≤80 字（用户原句 + 一句结果），总 ≤600 字；已撤销轮不进事实部分。
- system 固定：**当前摘要永远压过前情**（前情只用于认指代，不当现状）；不全量喂历史。

**3.2 别名稳定**：`bN` 为画布级编号，由事件流（`blockAdd` 顺序）派生——删除/撤销不回收，新块续号，人类建的块也有号；`CanvasStore` 维护内存 `CanvasAliasBook`（启动/重放/追加同步），不新增持久化文件；`CanvasAliasTable` 退化为“本轮新块注册”薄封装。

**3.3 ask 承接**：`outcome=asked` 的轮带问题与候选，下一轮前情末行写「上一轮你问了：…；用户这句话是在回答它」；不新增“待回答”模式，照常三元组解析。

**3.4 运行中冻结（单写者）**：跑时画布只读——可平移/缩放/选中/看历史，禁止编辑/拖拽/改尺寸/删除/连线/`⌘Z`/`⌘⇧Z`/新建块；输入条只留「停止」；`defer` 解锁。`canEdit = zoom >= 0.6 && !agentRunning`。兜底：`undo(target:)` 返回 nil 时 output 必须写「本轮改动没能撤回，请手动 ⌘Z」。

## 4. 整组撤销

粒度：一轮 = 1 ChangeSet = 1 撤销条目（P2a 已落地）。P3 补可见性：

- `finish.changeSetID`：首次写画布即记；整轮无写入为 nil。
- `CanvasStore` 只读查询：`isUndone / isUndoable(=栈顶) / topUndoChangeSet`。
- 右栏轮底一行：栈顶未撤 =「N 个动作 · 可撤销」+「撤销本轮」按钮（走 `WorkspaceModel.undo()` 同一条路）；非栈顶 =「N 个动作」无按钮；已撤销 =「已撤销」（可重做时加 `⌘⇧Z 可恢复`）；对话行不消失。
- DAG 落块轮同款（撤 `createCanvas` 连画布一起撤）。
- 深度仍是人 + Agent 合计最近 50 个 ChangeSet；跨重启只可撤不可重做（P1 既有决策）。

## 5. 崩溃恢复与异常态

**5.1 `kill -9` 恢复**（`AgentRecovery.recover(store:traceStore:now:)`，`CanvasStore.open` 后、UI 前执行一次，幂等）

| 情形 | 处置 |
|---|---|
| 无任何画布事件 | 只补合成 finish（output「上次异常退出，没来得及改画布」） |
| 有 agent cs、未撤、且在撤销栈顶 | 追加 `.undo(cs)`（`EventLog.append` + 投影重建），合成 finish 写明已撤回 + `changeSetID` |
| 有 cs 但不在栈顶 | 不自动撤，合成 finish 写明改动还在、未自动撤回 |
| finish 半行 | 按坏行跳过 → 判 interrupted，走上面 |
| 无 start/finish 的孤立 agent cs | 不猜不动画布 |

- 合成 finish 落盘后再次启动不再 interrupted；落盘失败保留状态下次重试。
- 接受边界：事件落盘与 finish 落盘之间毫秒窗口被 kill → 本轮按 interrupted 撤回（宁丢一轮，不留半张）。
- 恢复轮直接显示右栏，不弹额外警告。

**5.2 断网/网络失败**：复用 `NetworkReason` + 回滚 + 橙色 `failed` 行；失败/取消后输入条为空则回填原句；右栏给「重发这一句」（新轮新 cs，不复活旧轮）。

**5.3 持久化/索引异常可见**：`lastPersistenceError` 改画布顶部常驻细橙条「改动还没写进磁盘：…」（原因平铺，无点击展开），写成功后消失；trace 写盘失败 footer 常驻「对话没存下来：…」；`bootIssues` 既有 alert 不变。

**5.4 每轮状态一句话**：`outcome` 映射尾标 完成 / 问到一半 / 到上限 / 失败 / 已取消 / 异常退出；失败类必须同时说明画布状态（撤回了/留着了/没动）。

## 6. 数据形态

```swift
enum TurnOutcome: String, Codable, Sendable { case done, asked, overBudget, failed, cancelled, interrupted }
struct TraceRun: Codable, Hashable, Sendable {
    // 旧字段：id(=TurnID), startedAt, seconds, entries
    var changeSetID: UUID?       // 新，缺省 nil
    var outcome: TurnOutcome     // 新，旧行缺省 .done
    var model: String?           // 新
}
```
- 两种信封：`{"kind":"start",...}` / `{"kind":"finish",...}`；无 `kind` 按旧 `TraceRun` 解。
- 新增字段一律 `decodeIfPresent` + 缺省；旧 `events.jsonl`/`agent-trace.jsonl` 必须能开。删画布目录整体删（含 trace）。

## 7. 责任划分

| 层 | 变化 |
|---|---|
| Core `CanvasStore` | 撤销只读查询；`CanvasAliasBook` 同步 |
| Core `AgentTraceStore` | start/finish 信封 + interrupted 折叠，兼容旧行 |
| Core 新增 `AgentContext` | 组前情块（3 轮/80 字/600 字/冲突提示），纯函数 |
| Core 新增 `AgentRecovery` | 崩溃恢复决策与落盘，幂等 |
| `AgentSession` | TurnID 统一；start/finish 落盘；按画布取历史；置清 `agentRunning`；失败回填输入 |
| `WorkspaceModel` | `agentRunning` 并进 `canEdit`/写入口/撤销 enable；常驻警示 |
| 视图 | 轮尾标/「撤销本轮」/「重发这一句」/「已撤销」；顶部黄条；只读态提示 |

## 8. 分步与状态

| 步 | 内容 | 状态 |
|---|---|---|
| P3.1 | 会话记录 v2：start/finish、outcome、changeSetID、旧行兼容、轮尾标 | ✅ `2404c09` |
| P3.2 | 撤销可见化：store 查询 + 右栏按钮/标记 | ✅ `dd55e93` |
| P3.3 | 跨轮不串味：别名稳定 + 前情 + ask 承接 + 切画布隔离 | ✅ `6605c50` |
| P3.4 | 冻结 + 异常态：turn lock、失败回填/重发、常驻警示条 | ✅ `ace965b` |
| P3.5 | 崩溃恢复：`AgentRecovery` + 真机 `kill -9` | ✅ `5bf206c` |
| P3.6 | 五轮真机剧本 + 门禁 | ✅ |

## 9. 验收

**单测**（先造红再绿）：别名稳定（删/加/复活/重放）；前情窗口（3 轮/80 字/600 字/全撤销为空）；ask 承接；trace 折叠（完整/interrupted/旧行/坏行）；整组撤销（cs 同组、`isUndoable` 仅栈顶、逐轮退回、redo 清空、`changeSetID` 一致）；恢复 5 情形（幂等、无事件、非栈顶、半行、无 interrupted 不写）。

**手测**：同画布 5 句指代与隔离；`⌘Z` 回上一轮 + 右栏已撤销 + `⌘⇧Z`；「撤销本轮」生效且非栈顶无按钮；第 3 轮中 `kill -9` 重启撤回且不重复；运行中写入被挡、结束恢复；断网失败回填/重发；在跑画布切走不污染新画布；目录不可写时顶部黄条常驻、恢复后消失。

## 10. 风险与已拍板

| 项 | 处置/结论 |
|---|---|
| 恢复误撤已完成轮（毫秒窗口） | 接受；宁丢一轮不留半张 |
| 前情带偏模型 | 当前摘要权威 + 冲突提示 + 3 轮 + 撤销轮不进事实 |
| 别名派生出错 | 只认事件流不写第二份；单测覆盖删/加/复活/重放 |
| 冻结 60s 发闷 | 步骤可看、停止可点、运行条明说 |
| trace 只增不减 | 个人量级无感；轮转/压缩留 P6 |
| 拍板结论 | 冻结单写者；默认自动撤回未收尾轮；前情 3 轮/80/600；撤销按钮只给栈顶；别名由事件流派生；回填仅在输入条为空 |

## 11. 落地记录（2026-12-15）

- 提交：`2404c09` / `dd55e93` / `6605c50` / `ace965b` / `5bf206c`。
- 与设计差异：`AgentRecovery` 无 `log` 参数（画布取 `store.canvases(includingArchived:)`）；警示条原因平铺无展开；只读视觉反馈为输入条上一行「画布暂时只读」+ 写操作被 `canEdit` 拒绝并 flash。
- 真机已验：`kill -9` 补合成 finish「上次异常退出，没来得及改画布」+ 重发，再次启动零新增行；真 key 单轮 finish 带 `done` + `changeSetID`，右栏 5 动作 +「撤销本轮」。
- 真机未验：手测 #1/#2/#3/#5/#6/#7/#8 交互剧本（无辅助功能权限，需手点）。
