# NetworkPrint 工作流（Agile SDLC + subagent 执行）

版本：v1.0（2026-12-03）
上游：`docs/implementation-plan.md`（P0–P5 阶段）、`docs/requirements.md` v0.4
本文档是**执行协议**：谁做、按什么节奏做、每步怎么算合格、什么情况下必须停下来问人。

---

## 0. 硬约束（用户策略，优先级最高）

| # | 约束 | 落实方式 |
|---|---|---|
| C1 | **每一步都由 subagent 执行**，主会话只做编排与决策 | `workflows/sprint.js` 里每个阶段都是一次 `runs.run` |
| C2 | **一次只有一个 subagent**（WIP = 1） | 脚本全程串行 `await`，不使用 `runs.all` |
| C3 | subagent 模型固定 **`llama.cpp/qwen3.8-flash-next-iq3_xxs`** | 每个 child 显式传 `model: LOCAL`，覆盖 settings 里的 agentOverrides |
| C4 | **确需并行时，第二道只能用 `qwen-token-plan-individual-cn/qwen3.8-flash`** | 并行只允许出现在 `workflows/fanout.js`，且严格 1 本地 + 1 云端 |
| C5 | 本地 llama.cpp **只有 1 个 slot**，两路本地 = 服务端串行 = 纯负收益 | 并行度上限 2；`config.json` 已把 `globalConcurrencyLimit` 压到 2 |
| C6 | **配额/可用性失败时报告，不换模型** | 脚本遇到 child `ok:false` 立即返回，不自动降级重试 |
| C7 | **不许自作主张派 subagent**：只有本工作流被显式启动时才派 | 启动权在主会话；child 一律不带 `subagent` 工具 |
| C8 | **试纸预算**：subagent 不得自行送打真机；需打印时先 `contact_supervisor` 请示 | brief 模板第 6 节 + `docs/paper-budget.md` 台账 |
| C9 | **上下文预算**：宿主自己也是 `qwen3.8-flash`（token plan lite，200k，超限易 429）→ 每分析完一段 subagent 结果，必须请你手动 `/compact` 一次再继续 | 默认用 `workflows/stage.js` 逐段启动；`sprint.js` 整段跑仅在上下文宽裕时用。详见 §10 |
| C10 | 报告只走**文件指针**：child 一律 `outputMode:"file-only"`，宿主用 `rg -n`/`head` 定位，不把长报告读进上下文 | 已内置于 stage.js / sprint.js；§10 有读取约束 |

**开工前置（P0 的第 0 步，人工做一次）**：`git init` + 首次提交。
理由：managed worktree 隔离、handoff 补丁捕获、以及"这轮改了什么"的可追溯性都要求干净工作树；
现在项目还不是 git 仓库，任何写代码的 sprint 都无法安全回滚。

---

## 1. 节奏：一个 sprint = 一个阶段 = 一个可演示增量

| Sprint | 对应阶段 | 增量（Sprint Demo 看什么） | 试纸预算 | 需要 SDK |
|---|---|---|---|---|
| **S1** | P0 | `docs/layout-spec.md` + `tools/verify.sh S1` 绿 + 12 个黄金基准 JSON | **0** | 否 |
| **S2** | P1 | `nupcli` 在 Linux 上产出与 `nup.py` 一致的 PDF，黄金 12/12 绿 | ≤3 | 否 |
| **S3** | P2 | 手机侧载 APK：选文件 → 参数 → 预览 → 系统打印出纸 | ≤5 | 是 |
| **S4** | P3 | 12 张发票 → 3 张 A4 贴票（合并 + 裁白边 + 模板） | ≤5 | 是 |
| **S5** | P4 | IPP 直连：状态轮询 + 本地历史 + 通道切换 | ≤3 | 是 |
| S6+ | P5 | 按需拉单卡 | 按需 | 是 |

**Sprint 循环（六段，全部串行）**

```
clarify → implement → verify(机械) → review(独立上下文) → fix(≤2 轮) → retro(回填文档)
```

| 段 | 角色 | 模型 | 关键要求 |
|---|---|---|---|
| **clarify** | `scout` | 本地 | 读 brief + 实施文档，产出执行清单；**发现 DoR 不满足就返回 blockers**，不许硬做 |
| **implement** | `worker` | 本地 | 单写者；只碰 brief 里的 owned files；自己跑一遍验证 |
| **verify** | `scout` + **typed gate** | 本地 | 机械判定：`tools/verify.sh <sprint>` 必须输出 JSON `{"passed":bool,...}`；**人肉"看起来对了"不算过** |
| **review** | `reviewer`（fresh 上下文，只读） | 本地 | 结构化结论 `verdict: ok / ok_with_notes / block` |
| **fix** | `worker` | 本地 | 只修 blocker；≤2 轮；每轮后重跑 verify + review |
| **retro** | `scout` | 本地 | 产出要回填的条目、纸张消耗、对下一 sprint 的调整 |

---

## 2. DoR / DoD

**Definition of Ready**（clarify 段会逐条检查，任一不满足 → 返回 blockers 并停）

1. `docs/briefs/<sprint>.md` 存在，且七节齐全（目标 / 范围 / **不改什么** / owned files / 证据锚点 / 机械验证 / 升级条件+试纸授权）
2. 该 sprint 的**验收命令已存在或本身就是交付物**（S1 的交付物之一就是 `tools/verify.sh`）
3. 上游文档已回填本轮结论（不留"待确认"的关键假设）
4. 工作树干净（git），或已声明 worktree 隔离
5. 试纸预算有余量

**Definition of Done**（retro 段之后才算完）

1. `verify` 的 gate 返回 `passed: true`
2. `review` 的 verdict 不是 `block`（或 blocker 已全部处置并复验）
3. 黄金用例/测试**新增或更新**，不是删掉才变绿
4. 结论回填 `docs/requirements.md` 或 `docs/implementation-plan.md`（写清"实测/实做结论"，含被否证的假设）
5. `docs/paper-budget.md` 记了实际用纸张数
6. 一次提交，message 形如 `S2: LayoutEngine 移植完成，黄金 12/12`

---

## 3. 角色与边界

| 角色 | 能改文件 | 能跑命令 | 能派 subagent | 能真打打印机 |
|---|---|---|---|---|
| 主会话（orchestrator） | 否（编排与决策） | 是 | 是（唯一入口） | **是（唯一授权者）** |
| `scout` | 只写 `tmp/reports/` | 只读命令 | 否 | **否** |
| `worker` | 是（限 owned files） | 是（构建/测试） | 否 | **否，须先请示** |
| `reviewer` | **否**（只读） | 只读命令 | 否 | 否 |

- 子代理一律 `defaultContext: fresh`（不给它看主会话未完成的对话，从 brief 出发）
- `reviewer` 必须**独立上下文**，否则评审等于自我确认
- child 需要产品决策时用 `contact_supervisor({reason:"need_decision"})`，**不许猜**（C8 就靠这个兜住）

---

## 4. 怎么启动

### 4.1 逐段模式（**默认**，因 C9）

一段 = 一次异步 subagent 启动 = 一次宿主唤醒。每段结束后宿主**必须停下来请你 `/compact`**：

```js
// 顺序：recon → impl → verify(round r) → review(round r) → fix(round r)? → retro
subagent({
  workflow: "./workflows/stage.js",
  args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md", stage: "recon", round: 0 },
  async: true,
  options: { timeoutMs: 1500000 }   // 25 分钟/段；写者不设 toolBudget 硬上限
});
```

stage.js 返回体里直接带 `next`（下一段）和 `compact`（该粘的压缩指令），宿主每轮只处理这两个字段。

### 4.2 整段模式（只在上下文宽裕、或 sprint 很短时用）

```js
subagent({
  workflow: "./workflows/sprint.js",
  args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md" },
  async: true,
  options: { timeoutMs: 2700000 }   // 2700000 ms = 45 分钟
});
```

⚠️ **不要给写者设 `toolBudget` 硬上限**：默认工具预算会卡住读/搜工具而不是写工具，
实现型 child 的边界应该用窄任务 + 外层 `timeoutMs` 来表达（pi-subagents 的预算指引）。
只有只读的 scout / reviewer / verify 步骤适合加硬预算。

```js
// 需要并行时（只允许这一种形状：1 本地 + 1 云端，且都是只读评审）
subagent({
  workflow: "./workflows/fanout.js",
  args: { sprint: "S2-P1", target: "tmp/reports/S2-P1.impl.md", angles: ["correctness", "tests"] },
  async: true
});
```

或用斜杠命令：`/sprint S1-P0 docs/briefs/S1-P0.md`

**后台运行期间**：完成会自动唤醒主会话，**不要 sleep 轮询**；查状态用 `subagent({action:"status"})` 一次性查。

---

## 5. 失败与恢复

| 情况 | 处置 |
|---|---|
| child `ok:false`（模型不可用/配额/崩溃） | 脚本立即返回 `{state:"failed", step, error}`；主会话**如实上报**，不换模型、不改用 CLI、不派前台代跑 |
| 本地 slot 撞车（两路都要本地） | 禁止：并行只走 `fanout.js`，第二道强制云端 |
| gate 不通过 | 进 fix 轮；连续 2 轮不过 → 停，报"哪条断言、失败日志、最小复现命令" |
| reviewer 提的是**范围外/需产品决策** | 归类为 `out_of_scope`，**不阻塞**，写进 retro 的待确认项 |
| sprint 中途要真打 | child 走 `contact_supervisor` 请示；主会话同意才打，并在台账记一笔 |
| 工作流被中断/重载 | 同一 `args` 重跑会复用已成功的 child（`reused:true`）；跨会话用 `options.reuseFrom` |

**finding 处置分类**（review 回来后由主会话分类，child 无权决定循环结果）：
`valid blocker`（当场修）/ `valid non-blocker`（记录或延后）/ `stale`（已修或不存在，引证）/
`invalid`（与源码或已批范围矛盾，引证）/ `out of scope`（升级给人）/ `speculative`（无契约无复现，不阻塞）。

---

## 6. 机械验证契约（整个流程的承重墙）

每个 sprint 必须能通过一条命令判定成败：

```
tools/verify.sh <sprint-id>
  → stdout 最后一行必须是 JSON：{"sprint":"S1-P0","passed":true,"checks":[{"name":"golden","ok":true,"detail":"12/12"}]}
  → 退出码 0 = 过，非 0 = 不过
```

- S1 交付 `tools/verify.sh` 骨架 + `tools/gen_golden.sh`（用 `nup.py --golden` 生成 12 个基准）
- S2 加 `--up/--order/--trim/--rotate` 的黄金比对（**比数值，不比像素**）
- S3 加 `gradle :app:assembleDebug` + `adb shell pm install` 冒烟
- S4/S5 加合并、裁白边、IPP 属性探测的断言

**为什么卡这么死**：这个项目最容易骗自己的地方就是"看着像对了"——
今天 job 5 那张空白纸，就是跳过渲图直接看结论造成的。机械验证把"我觉得"变成"命令返回 0"。

---

## 7. 产物落点

| 类型 | 位置 | 入库 |
|---|---|---|
| 文档（规格/backlog/brief/retro 结论/台账） | `docs/` | ✅ |
| 工作流脚本 | `workflows/` | ✅ |
| 斜杠命令入口 | `.pi/prompts/sprint.md` | ✅ |
| 代码与脚本 | `:core` `:cli` `:app` `tools/` | ✅ |
| 样本 PDF 源（`.ps`） | `tools/samples/` | ✅ |
| **黄金基准**（S2 的验收依据） | `tests/golden/` | ✅ |
| 中间产物、试打 PDF、child 报告 | **`tmp/`** | ❌（`.gitignore`） |

`tmp/` 是硬约定：`/tmp` 会被清，清了就等于实验没做过。

---

## 8. 与需求/实施文档的闭环

```
requirements.md ──实测结论──┐
implementation-plan.md ──阶段──→ backlog.md ──→ briefs/S<n>.md ──→ sprint.js ──→ verify/review
                                                                      │
                              paper-budget.md ←── 纸张消耗 ←──────────┤
                                                                      │
                              retro → 回填 requirements/plan（含否证）──┘
```

**每个 sprint 结束必须回填**，包括**被否证的假设**（今天"打印机整页内缩"就是被标尺实测否证的）。
不回填的结论等于没做——下个 sprint 会重新猜一遍。

---

## 9. 文件清单（这套工作流的组成）

| 文件 | 作用 | 谁写 |
|---|---|---|
| `docs/workflow.md` | 执行协议（本文档） | 主会话 |
| `docs/backlog.md` | story 卡 + sprint 队列 + 状态 | 主会话（retro 后更新） |
| `docs/briefs/TEMPLATE.md` | brief 七节契约 | 主会话（每 sprint 开前填） |
| `docs/briefs/S<n>.md` | 单个 sprint 的契约 | 主会话 |
| `docs/paper-budget.md` | 试纸台账 | 授权打印的人追加 |
| `workflows/sprint.js` | 六段串行循环（整段跑，已 validate） | 静态产物 |
| `workflows/stage.js` | **逐段跑（默认）**，一段一 child，带 `next` + `compact` 指令 | 静态产物 |
| `workflows/fanout.js` | 受限并行（1 本地 + 1 云端，≤2 道） | 静态产物 |
| `.pi/prompts/sprint.md` | `/sprint` 入口 | 静态产物 |
| `tools/verify.sh` | **机械验收契约**（S1 交付） | worker |
| `tests/golden/*.json` | 12 个基准用例（S1 交付） | worker 生成 |

**当前状态**：三个脚本均通过 `subagent({action:"validate"})`；已 `git init` + 首提交 + 推送 Gitea；
**尚未执行任何 sprint**（用户要求先不开工）。唯一剩余前置：装 JDK21+Gradle（只影响 A4 一项，会记 `skipped`）。

---

## 10. 上下文预算（C9/C10）

**问题不是子代理，是宿主自己。** 当前会话就跑在 `qwen3.8-flash / qwen-token-plan-individual-cn`，
token plan 上下文 **200k**，超了容易 **429**。子代理是 fresh 上下文、各自独立，不占宿主的额度；
但**每一段的结果都会落进宿主的对话历史**——六段 sprint 连跑，六份报告 + 六次分析，加上
我读文件的工具输出，很容易把宿主推到限额。

### 规则

| # | 规则 | 做法 |
|---|---|---|
| R1 | **每分析完一段就压缩一次** | 用 `stage.js` 逐段跑；每段返回体的 `compact` 字段就是要粘的命令，**照粘** |
| R2 | 压缩只留状态，不留原文 | 保留：sprint 号、已过哪几段、各段 verdict、blocker 摘要（每条一行）、试纸数、待回填条目。**丢弃**：child 报告全文、diff、测试日志 |
| R3 | 报告不进上下文 | child 一律 `outputMode:"file-only"`；需要细节用 `rg -n "关键词" tmp/reports/*.md` 定位后再 `read` 局部行区间，**不要整份 `cat`** |
| R4 | 状态靠文件，不靠记忆 | 每段结论追加一行到 `tmp/reports/<sprint>.ledger.md`（见下）；压缩后靠 ledger 恢复现场，**不靠宿主回忆** |
| R5 | 失败不重试刷屏 | child `ok:false` 时只报一次原因，不反复 `status` 轮询（每次轮询都吃上下文） |

### 每段的标准动作（宿主的固定流程）

```
1. subagent({workflow:"./workflows/stage.js", args:{sprint,brief,stage,round}, async:true})
2. 唤醒 → 只看返回体：state / verdict / blockers / report / next / compact
3. 需要细节：rg -n "<blocker 关键词>" tmp/reports/<sprint>.<stage>.md
4. 追加台账一行：
   echo "S1-P0 recon r0 ok=ready blockers=0 next=impl" >> tmp/reports/S1-P0.ledger.md
5. 把返回体的 compact 字段贴给用户 → 等 /compact 完成 → 再启下一段
```

**ledger 是硬要求**：`/compact` 之后宿主看到的是摘要而不是原文，没有 ledger 就只能靠摘要的模糊记忆
继续推进——那正是今天 job 5 空白纸的成因模式（跳过中间核验，直接相信"应该没问题"）。

### 为什么不由 agent 自动压缩

`/compact` 是用户命令，agent 无法自己触发（扩展只有 `session_before_compact` 钩子可定制行为）。
所以流程必须设计成**每段自然停在等你按 `/compact` 的地方**——这也是把"人工闸门"放在
每段之后而不是每 sprint 之后的原因：一个 sprint 六段，攒到最后一次压缩，中间五段的结果已经把窗口撑爆了。
