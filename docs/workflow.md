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
| C9 | **上下文预算**：宿主自己也是 `qwen3.8-flash`（token plan lite，256k，超限易 429）→ 压缩由**扩展自动触发**，人工 `/compact` 只是可选兜底，**绝不因此打断 sprint** | `.pi/extensions/orchestrator-compact.ts`（45% 或单轮 +24k 自动压）+ `.pi/settings.json` 的 `reserveTokens` 兜底。详见 §10 |
| C9b | **无人值守优先**：流程里不许存在"等用户按键"的步骤；子代理要决策时问主会话，**主会话按 §11 的授权表当场自己定**并记进 `docs/decisions.md` | brief 用**预授权**（§11）而非中途请示；只有物理/不可逆且超预算的动作才降级为"跳过并记录" |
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
| 主会话（orchestrator） | 是（回填文档与决策日志） | 是 | 是（唯一入口） | **是（授权者）** |
| `scout` | 只写 `tmp/reports/` | 只读命令 | 否 | **否** |
| `worker` | 是（限 owned files） | 是（构建/测试） | 否 | brief 预授权额度内可以（打完记台账） |
| `reviewer` | **否**（只读） | 只读命令 | 否 | 否 |

- 子代理一律 `defaultContext: fresh`（不给它看主会话未完成的对话，从 brief 出发）
- `reviewer` 必须**独立上下文**，否则评审等于自我确认
- child 需要产品决策时用 `contact_supervisor({reason:"need_decision"})`，**不许猜**（C8 就靠这个兜住）

---

## 4. 怎么启动

### 4.1 整段模式（**默认**：一次启动跑完六段，无人值守）

```js
subagent({
  workflow: "./workflows/sprint.js",
  args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md" },
  async: true,
  options: { timeoutMs: 2700000 }   // 45 分钟；不要给写者设 toolBudget 硬上限
});
```

选它做默认有三个理由：**宿主只被唤醒一次**（上下文最省，C9 的自动压缩基本用不上）；
循环不断（六段 + fix 轮全在脚本里 `await` 串完）；真需要拍板时 child 走
`contact_supervisor`，**宿主当场答复**，不打扰用户。

⚠️ 不要给写者设 `toolBudget` 硬上限：默认工具预算会卡住读/搜工具而不是写工具，
实现型 child 的边界应该用窄任务 + 外层 `timeoutMs` 来表达（pi-subagents 的预算指引）。
只有只读的 scout / reviewer / verify 步骤适合加硬预算。

### 4.2 逐段模式（用于续跑、高风险段、或上一段返回 needs_decision 之后）

```js
subagent({
  workflow: "./workflows/stage.js",
  args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md", stage: "impl", round: 0 },
  async: true,
  options: { timeoutMs: 1500000 }   // 25 分钟/段
});
```

段序：`recon → impl → verify(r) → review(r) → fix(r)? → retro`。返回体带 `next`（下一段）。
用途是**断点续跑**与**风险隔离**（例如要真打样张的那段单独跑，出事好定位），
不是为了停下来等按键。连跑时同样由扩展自动管上下文。

### 4.3 并行评审（唯一允许的并行形状）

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

### 9.y 门禁命令必须「真跑」（2026-12-04 补）

Gate 绿有三种假绿来源，逐个封：

| 假绿 | 实例 | 封法 |
|---|---|---|
| 构建缓存 | `:core:test` 第二次跑变 `UP-TO-DATE`，XML 时间戳是上一轮的 → 「绿」证明不了本次执行 | gate 里强制 `--rerun-tasks`（或 `outputs.upToDateWhen { false }`）；**看 task 是否真执行，不看产物是否存在** |
| 跳过当通过 | 无 JDK 时长期 `skipped`，掩盖了「骨架根本没声明仓库」这个真 bug | skipped 必须在 JSON 里显式列出并计数；宿主补好环境后**必须重跑**，不许沿用旧结论 |
| 判据回填 | 期望值从被测产物现算，等于给实现盖章 | 期望值写进 brief §6 / plan §3，且**时间线早于产物**（verify 段核 git log） |

另：**声称的环境变更要现场核实**。本仓库 decisions 曾写「不装系统 gradle」，实际 `/usr/bin/gradle` 9.9.3 装着——结论未受影响（`verify.sh` 优先 `./gradlew`），但文档说错就是错。

### 9.x 负例注入纪律（2026-12-03 事故补）

- **做源码级注入之前先提交**（`git add -A && git commit`），或用 `cp` 做备份。
- **禁止用 `git checkout <file>` / `git reset` 恢复未提交的工作**——它会把本轮尚未提交的成果一起冲掉。
  S1-P0 r1 就发生过：worker 注入负例后用 `git checkout tools/nup.py` 还原，r1 改动全丢，被迫重写。
- 恢复后必须**重跑全套验证**（不能只跑受影响那一项），并核对合并哈希回到注入前的值。
- 环境自举**不得依赖 `pacman` 可用**：本机 CachyOS 仓库签名已坏（见 decisions 2026-12-03），
  装工具链优先走免 sudo/免仓库的 tarball 路线。

### 9.s 脚本不解析 = 静默通过（2026-12-06）

`sprint.js` 的 `COMMON` 数组少一个逗号（`2080bc0` 追加 structured_output envelope 那条时漏的），
整个默认入口**不可解析**；而 §9 里那句"三个脚本均已通过 validate"从此没人复跑过 ——
`/sprint` 的默认路径从 2026-12-03 23:26 起就是死的，全靠 `stage.js` 逐段跑兜着
（`tmp/reports/` 里只有 `stage.js` 才会产出的 `fix.<round>.md`），所以没人发现。

这与 §9.t（判据蒸发）同族：**门禁只对能被解析的东西求值**。三条规矩：

1. 改完任何 `workflows/*.js` 立刻 `tools/wfcheck.sh`。脚本体允许顶层 `await` / 顶层 `return`，
   裸 `node --check` 会误报（`await is only valid…` / `Illegal return statement`），必须包一层 async IIFE。
2. `/sprint` 前置自检包含它，不通过不启动。
3. 文档里写"已通过 X"必须同时给**能重跑的命令**，否则那句话会自己过期。

## 9. 文件清单（这套工作流的组成）

| 文件 | 作用 | 谁写 |
|---|---|---|
| `docs/workflow.md` | 执行协议（本文档） | 主会话 |
| `docs/backlog.md` | story 卡 + sprint 队列 + 状态 | 主会话（retro 后更新） |
| `docs/briefs/TEMPLATE.md` | brief 七节契约 | 主会话（每 sprint 开前填） |
| `docs/briefs/S<n>.md` | 单个 sprint 的契约 | 主会话 |
| `docs/paper-budget.md` | 试纸台账 | 授权打印的人追加 |
| `workflows/sprint.js` | 六段串行循环（整段跑；`tools/wfcheck.sh` 静态门禁） | 静态产物 |
| `workflows/stage.js` | 逐段跑（续跑/高风险段），一段一 child，带 `next` | 静态产物 |
| `workflows/fanout.js` | 受限并行（1 本地 + 1 云端，≤2 道） | 静态产物 |
| `.pi/prompts/sprint.md` | `/sprint` 入口 | 静态产物 |
| `.pi/extensions/orchestrator-compact.ts` | **自动压缩宿主上下文**（C9） | 静态产物 |
| `.pi/settings.json` | `reserveTokens` 兜底阈值压缩（C9-B） | 静态产物 |
| `docs/decisions.md` | 宿主自决台账（C9b / §11 授权表） | 宿主每拍一次板加一行 |
| `tools/verify.sh` | **机械验收契约**（S1 交付） | worker |
| `tools/wfcheck.sh` | **工作流脚本静态门禁**（§9.s：包 async IIFE 后 `node --check`） | 静态产物 |
| `tests/golden/*.json` | 12 个基准用例（S1 交付） | worker 生成 |

**当前状态**（本条修订于 2026-12-06）：工作流脚本的可解析性由 `tools/wfcheck.sh` 判定，
**退出码 0 才算过**；`subagent({action:"validate"})` 仍是权威检查，但必须真的跑一次。
已跑过 S1-P0、S2-P0/S2-P0b（证据在 `tmp/reports/`），`tools/verify.sh S2-P0` 现约 13 s、rc=0。
JDK21+Gradle 仍未装 → gradle 判据长期 `skipped`，属 §9.y 的"跳过当通过"禁区，补环境后必须重跑。

---

## 10. 上下文预算（C9/C10）：自动，不打断

**问题不是子代理，是宿主自己。** 编排会话就跑在 `qwen-token-plan-individual-cn/qwen3.8-flash`，
token plan 上下文 **256k**，逼近上限时 provider 容易 **429**（不是干净的 overflow 恢复）。
子代理是 fresh 上下文、独立额度，不占宿主的窗口；但每段结果的分析都落在宿主历史里。

### 三道自动闸（无需人工，sprint 不停）

| 闸 | 位置 | 作用 |
|---|---|---|
| **A. 扩展自动压缩（主闸）** | `.pi/extensions/orchestrator-compact.ts` | `turn_end` 检查：**占用 ≥ 计划上限的 88%（≈225k）** 或 **较上次压缩新增 ≥60k** → 自动 `ctx.compact()`；20k 冷却防空转。判定用的是 **`PLAN_TOKEN_LIMIT = 256000`**，不信目录申报值 |
| **B. pi 内置阈值压缩（兜底）** | `.pi/settings.json` → `compaction.modelOverrides[...].reserveTokens = 30000` | 公式是 `tokens > contextWindow − reserveTokens`，而该模型**申报** `contextWindow = 1,000,000` → 这条要精确生效得先把真实 256k 写进 `~/.pi/agent/models.json`（未写，见 `docs/decisions.md`）；没写时它是远处的保险丝，主闸仍是 A |
| **A2. 保命三条** | `.pi/extensions/orchestrator-compact.ts` | **R1** 子进程（`PI_SUBAGENT_CHILD` / `PI_SUBAGENT_RUNNER_PID` / `PI_SUBAGENT_PARENT_SESSION`）一律不装钩子——项目扩展会被后台 child 一起加载；**R2** 压缩回调里绝不碰 ctx（压缩会替换 session，捕获的 ctx 变 stale，读 `ctx.hasUI` 就抛）；**R3** handler 全包 try/catch，**扩展抛异常 = 整个 pi 进程 exit 1 = 那一幕 run failed** | | pi 自身 | 真撞超限 429/overflow 时 pi 会**压缩后重试一次**——所以阈值可以贴着上限放，不必提前留大额空 |
| **C. 输出纪律** | 脚本内建（C10） | child 一律 `outputMode:"file-only"`，返回体只有 verdict/blockers/指针；宿主用 `rg -n` 定位再读局部行区间，不整份 cat |

**阈值为什么放这么高**：256k 不是硬失败线（超了还能靠 overflow 恢复救回来），
提前卡在 90k/120k 只是白白把可用上下文砍掉一半，还多烧摘要请求。默认 90k 是错的，已改成贴上限。

所以 `stage.js` 返回体里的 `context` 字段**只是信息提示**，不是要你按键；
`/compact-now`（扩展提供的命令）和 `/compact` 是**可选兜底**，不出现就等于流程卡住。

### 状态靠文件，不靠记忆

| 文件 | 内容 | 谁写 |
|---|---|---|
| `tmp/reports/<sprint>.<段>.md` | 各段完整报告（细节在这，压缩掉也不丢） | child |
| `tmp/reports/<sprint>.ledger.md` | 一行一段的状态流水（段/轮/verdict/blocker 数/next） | 宿主每轮追加 |
| `docs/decisions.md` | 宿主自己拍的板 + 理由（入库，事后可审） | 宿主 |
| `docs/paper-budget.md` | 纸张台账 | 授权打印的人 |

**ledger 是硬要求**：压缩后宿主看到的是摘要而非原文，没有 ledger 就只能靠摘要的模糊记忆推进——
那正是今天 job 5 空白纸的成因模式（跳过中间核验，相信"应该没问题"）。

### 为什么不做成"每段都压"

压缩自身要发一次摘要请求（同一个云端模型，输入≈当前全部上下文）。六段全压 = 六次额外请求，
既慢又自己制造限流。所以按**贴上限 + 增量**触发：一个 sprint 通常压 0–1 次。

### 申报窗口是 1M，真实是 256k（踩过的坑）

`models-store.json` 里 `qwen3.8-flash` 的 `contextWindow` = **1,000,000**，
而 token plan 实际给 **~256k**。任何按 `contextWindow` **百分比**算的闸门都会静默失效
（45% × 1M = 450k，早过了 256k 还不触发）。所以扩展里一律
`window = min(申报值, PLAN_TOKEN_LIMIT)`。要根治就在 `~/.pi/agent/models.json` 写
`modelOverrides` 把真实窗口声明成 256000——那会改到全局模型配置，属 §11 的 D 级，留给人决定。

---

## 11. 决策权与预授权（C9b：无人值守）

流程里**不允许有"等用户按键"的步骤**。子代理遇到需要拍板的事 → `contact_supervisor` →
**宿主自己分析并答复**，然后记进 `docs/decisions.md`。用户的角色是**事后审台账**，不是当场闸门。

### 授权表

| 级别 | 范围 | 宿主动作 |
|---|---|---|
| **A 自决并执行** | 技术选型、实现顺序、修哪个 blocker、测试设计、黄金用例容差、模块边界、依赖小版本、文档措辞 | 当场定 → 答复 child → 记 `docs/decisions.md` 一行（含理由与被否方案） |
| **B 自决但降级** | 装官方包（JDK/Gradle/Android SDK via pacman/官网）、跑构建、跑 `adb` 冒烟 | 执行前记一条；失败**不重试刷屏**，记 blocked 并继续别的事 |
| **C 预算内自决，超预算跳过** | **打印纸张**（S1=0 / S2≤3 / S3≤5 / S4≤5 / S5≤3，总 ≤16） | brief 里**预授权**，worker 额度内直接打并记台账；超出预算 → **不打印**，改用渲图核验 + 在报告与 decisions.md 记"因预算跳过" |
| **D 必须留给人** | 删除已入库文档结论、改 FR 编号语义、放弃某条 Must 需求、动打印机固件/网络配置、`git push --force`、任何不可逆的机器外变更 | **不做**，写进 ledger 的"待裁决"，继续跑与本决策无关的段；全部跑完后一次性汇报 |

### brief 用预授权，不用中途请示

写 brief 时就把额度写死在第 7 节（纸张数、可跑的命令、可装的包）。
这样 child 不需要中途问人——**问人 = 打断 = 违约**。

### 决策日志格式（`docs/decisions.md`）

```
| 日期 | sprint | 议题 | 决定 | 理由 / 被否方案 | 级别 |
```

事后你只需读这一个文件 + `git log`，就能审计我替你拍的所有板。


### 9.z 超时不是失败，是销毁证据（2026-12-04）

S1-P0 verify r2：scout 跑到第 44 分钟、360 轮，父 workflow `timeoutMs:1800000` 先到期，
**把子进程连坐停掉**，报告未落盘，只剩 80 字节输出桩。三条硬规矩：

1. **父级 deadline 是子级上限**（见本节）。`runs.run` 必须显式带
   `timeoutMs`，且启动 workflow 时父级要给「子级 + 余量」，不能拿父级当唯一闸门。
2. **报告边做边写**：先创建目标文件，每完成一项覆盖重写一次。一次性写 = 超时全丢。
3. **被停止的 run 不可 resume**（`tool-reference/resume`：stopped runs remain
   non-resumable），超时也不在可自动续跑的 stopCause 里。唯一救援是它的
   `subagent-artifacts/<id>_scout_transcript.jsonl` — 抽成摘要喂下一棒，
   比从零重跑省一个数量级（本次 47KB 摘要覆盖了 4 次连跑 + 注入 A/B/C 的全部证据）。

推论：**单段单子的复核，优先用单发 subagent（带自己的 `options.timeoutMs`），
不要用 workflow 包一层** —— 包一层只是多造一个能杀死它的父级期限。

### 9.w 引号嵌套是本项目的重复事故源（2026-12-04，已咬 3 次）

同一 session 内三次因 **ASCII 引号嵌套**失败：shell `-m` 里放引号、Python f-string 里放
双引号、heredoc 里的 Python 字符串用 `"..."` 定界又在内容里写 `"`。规则：

- Python 脚本一律用**单引号**定界字符串，内容里的引号写 `「」` 或转义；
- `git commit` 一律 `git commit -F - <<'MSG'`，不用 `-m`；
- 需要在 markdown 表格单元里写竖线，用 `\|`，别为此改成双引号定界。
### 9.z 补遗（2026-12-04 实证：单次模型响应可以穿过所有超时）

S2-P0 impl（`e90b4c24`，本地模型 + thinking high）的事件时间线：

```
02:08:08  user 消息注入
06:32:03  第一条 assistant 回复          ← 单请求阻塞 15835 s（4h24m）
06:32:07 起  每个 turn 2–6 s             ← 模型本身没问题
```

由此三条：

1. **运行级 `timeoutMs` 是在轮次边界协作检查的，不能抢占一次挂死的模型请求。**
   我设的 45 分钟在 02:53 就该杀，实际 4h26m 仍存活。真正约束单次响应的是 Pi 的
   `httpIdleTimeoutMs`（本机 600000），而它按"无字节流动"计时——服务端**缓慢持续吐字**
   时永不触发。⇒ 别再把子级超时当保险丝，它只在多轮快响应时有效。
2. **静默挂死不会通知宿主。** 105s 无活动的 attention notice 整段没有出现过。
   所以无人值守的可信性不来自"等唤醒"，只能来自**产物侧证据**：报告与文件必须早落盘、
   频繁覆盖重写。本轮靠这条把活救回来（06:34 报告 + `tools/nupgeom.py` 等已出现）。
3. **宿主必须在派活后主动做一次"产出存在性"检查**（`ls` 报告文件 + `git status`），
   而不是只在收到 notice 时看。挂死 4 小时期间我没有任何信号，这是流程的真实漏洞。

配套可选项：子级 `checkpointBeforeDeadlineMs`（到期限前发一次「停下并汇报已改文件/构建状态」
的 best-effort steer）——但它同样受第 1 条限制。

### 9.v 宿主提交纪律（2026-12-04 事故）

child 在同一 worktree 活跃时，宿主**禁止 `git add -A` / `git add .`**——只加自己的显式路径。
实证：`85b107a` 把我的文档提交与 child 尚未提交的交付物（`tools/nupgeom.py`、
`tools/gen_fixtures.sh`、`tests/fixtures/`）混在一起，历史不可改写（force push 属 §11 D 级）。

### 9.u 判据只许扫跟踪文件（2026-12-04，BL-10）

任何判据**不得**扫描工作树里未跟踪的文件（`grep -rl .`、`find .` 都算）。
理由：§9.x 要求实验副本放在 `tmp/` 里，于是「遵守纪律」这个动作本身会把门禁变红——
验证纪律与门禁互相打架，而且门禁换机不可重复。
正确写法：`git ls-files -z` 的结果再按后缀过滤。

### 9.t 判据的条数与名字是契约（2026-12-04，BL-12）

门禁脚本**必须**在收尾处断言「应有 N 条、且名字齐」；缺名字或多名字都记红（判据名 `verify_internal`）。
理由：`passed = all(c["ok"] for c in checks)` 只对**已存在**的判据求值——
一段判据代码中途抛异常、或上游产物少一个键，会让那条判据**整块静默消失**，
条数从 17 变 16 而 `passed` 仍是 `true`。这与「skipped 不是判据」是同一族失效，
只是更隐蔽：它不留任何红、也不留任何跳过的痕迹。
配套要求：读上游 JSON 时一律用 `.get(key, 缺失标记)` 而不是下标取（缺键 ⇒ 该判据红「上游没产出」），
并且 `set -e` **不能**代替这条——契约守卫要在 `passed` 计算之前，且要覆盖 `pipefail` 吞掉的退出码。

本项目两次实证：`verify.sh` 的 S2-P0 分支（17 条）与 S1-P0 分支（23 条）**都**只有 `all()`，
删掉 runner 的 `tieFirstCandidate` 键即可让 `tie_prefers_first_candidate` 蒸发而门禁 rc=0。

### 9.r 验收格子的期望是「全部独立锁」，不是「只红一条」（2026-12-06，已咬 3 次）

写负例验收格子时，我三次都把期望写成「改 X ⇒ **只**红判据 A」，而现实是同一个事实被多把锁看着：

1. S2-P0 fix r2 的 ①：期望「删 runner 键 ⇒ 红在 `gate_contract`」——与修法 (b)（缺键 ⇒ 该判据自己红）**互斥**，
   (b) 生效后块根本不崩，红自然落在拥有一致的判据上。child 顶回。
2. S2-P0b 的 ①′：修前 `passed=all()` 的蒸发格，期望同样写歪。
3. S2-P0b 第 1 格：期望「改老基准 1 个量化步 ⇒ 只红 `golden_baseline_hash`」，
   实测红两条——`nup_py_semantics_unchanged` 也响，因为它比对「现跑产物 vs 入库基准」，
   **任何**字节改动必然破坏该等式。而它响是**对的**：那正是它作为第三实现锁的存在理由。

**规则**：写格子前先回答**「这个事实被几把锁看着」**，期望写成
**红集合 == 那个锁集合**（不是 ⊇、不是「只红一条」），并追加两条：

- **证据一致性**：所有红的 detail 必须点名**同一个文件/字段**。两把锁同时响但说的是两件事，
  与"没有红"同样没有信息量。
- **注入量必须大于该字段实际生效的档位**（第 4 次实证）：我要求「扰动 `rectSrc` 2e-6 ⇒ 必须红」，
  而 `rectSrc` 档 = 5e-6，这条断言在算术上不可能成立。写灵敏度格子前**先查档位再定注入量**。
- **配对格**：若某格的结论是「改动太小 ⇒ 只有哈希锁看得见」（本例：1 个量化步的 scale 编辑被
  §2.1 的 1e-6 档完全吸收，`kotlin_engine_golden` 不红），**必须配一格同文件、大幅改动（1e-3 级）、
  期望档位锁也红**。否则前一格的红可能只是哈希在孤芳自赏。

**禁止的修法**：为了让格子字面成立而拆掉其中一把锁（本轮的选项 ①：把 `nup_py_semantics_unchanged`
改成不再与 `tests/golden` 比对）。**是期望写错了，不是冗余错了。**

### 9.w 补遗：先算后写，`open(p,'w')` 会把文件截空（2026-12-06 实证）

我写 `open(p,'w',encoding='utf-8').write('\'\n\'.join(out))` —— **求值顺序是先 open（截空）再 join**，
`join` 抛 TypeError 时文件已经 0 字节。`docs/layout-spec.md` 整个被清掉，靠 §9.x"动手前先提交"零丢失恢复。

规则：**改文件一律两段式**——
```python
txt = transform(lines)          # 1) 全部计算与 assert 先做完
open(p, "w").write(txt)         # 2) 最后一步才开写句柄
```
配合：写之前 `cp` 一份到 `tmp/damaged/`，写之后 `grep -c ""` 核行数、`cmp` 核未改区域。
恢复损坏文件用 `git cat-file -p HEAD:path > path`（**不是 `git checkout`**，§9.x 禁的是拿 checkout 撤注入）。

### 9.σ 上下文是配额，不是免费的（2026-12-06，被 429 打断一次后量的）

云端 verify r2 死在 `insufficient_quota`。事后用 `tools/session-hygiene.sh` 量本会话（5.1 MB / 1421 条）：

| 污染类 | 实测 | 说明 |
|---|---|---|
| **我 `read` 渲染出的 PNG** | **11 张 = 553 KB base64 ≈ 162k token，占工具结果总重 56%** | 最大单一来源。`read(path, offset=1, limit=1)` 读图片时 **limit 完全不减体积**，整张 base64 照进上下文。它不报错，只安静吃窗口 |
| 压缩摘要 | 9 次，最长 **24386 字符**，且单调增长 11.7k → 19.9k | 协议文档在长成怪物：`workflow.md` 30 KB + `decisions.md` 35 KB + brief 14 KB，每轮 child 都被要求「先读 workflow.md 全文」 |
| 子代理通知 | 66 条 / 150 KB | 含 retention 目录、session 文件路径、mission UUID —— 对我毫无用处 |

**制度**：
1. **宿主禁止把图像读进主会话**。项目 `.pi/settings.json` 已开 `images.blockImages: true`（新开生效）。
   S2 起版面验收**只靠数值判据**（`ctm` / `rect` / `slot` / 手算字面量），不靠我肉眼比对渲染图。
   真需要看图时：临时把该项改回 `false`，且**先降采样再读**（`pdftoppm -r 40` 或 `convert -resize 900x`），一次一张。
2. **每段收尾跑 `tools/session-hygiene.sh`**，红就把红项写进台账，别拖到 429。
3. **判据/教训文档不许无限增殖**：本文件只留协议骨架，事故条款（§9.t–§9.σ）应拆到 `docs/workflow-lessons.md`，
   child 的 BRIEFING 只读骨架 + 本轮 brief。（拆分待用户确认，见下）
4. **别手派单条 subagent**：S2-P0b 我全程手派，`runs.run` / `emit` / `outputSchema` / 绝对路径落盘
   这些**运行时**契约一次真实调用都没验过 —— 和 sprint.js 语法坏了还写着"validate 通过"是同一类病。
   现在由 `workflows/smoke.js` 堵：它派一个真 child，断言 6 项运行时契约。

### 9.η workflow 脚本的 API 不靠猜（2026-12-06，smoke 三轮迭代各抓一个）

`workflows/smoke.js` 真派一个 child 断言运行时契约。三轮的结果：

| 轮 | 抓到 | 教训 |
|---|---|---|
| 1 | `runs.run` 的 key 必须匹配 `/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/`，**下划线开头整段起不来** | `sprint + ".recon"` 这种拼法要在**入口**校验 sprint 名，别等第一个 `runs.run` 炸（stage.js/sprint.js 已加守卫） |
| 1 | 探针任务写了本仓库不存在的 `README.md` | 文档与现实脱节；child 没瞎猜也没造文件，而是**停下来问 supervisor** —— 上报链是通的 |
| 2 | 断言 `r.outputPath` 失败 → 真实字段是 **`outputReference`**；且 `r.error` **不存在**，那条 `no_run_error` 是**永远为真的伪断言** | 伪断言比没断言更坏：它把"坏了"判成"正常"。**断言前先回传 `Object.keys(r)` 把字段名照出来** |
| 3 | 6/6 全绿 | 运行时链路自此有真实调用背书 |

**`runs.run` 返回的 14 个键**（v3 实测）：
`key ok asyncDir agent runId output structuredOutput resolvedContext outputReference outputArtifactPath resumability continuation artifactPaths results`

**调用侧三条**（都是我自己反复踩的）：
1. `workflow` 是**顶层字段**，不是 `options.workflow` —— 我同一轮里踩了两次才成功。
2. `args.round` 必须传**数字**：`args.round === undefined ? 0 : args.round` 之后按 truthy 分支，
   传 `"1"` 会被当成 round>0 的修复轮 → 报告名变成 `.r1`，读不到上一段。
3. **父级 `options.timeoutMs` 必须 > 子级 `CH` + 余量**，否则父级期限把子级压到剩余时间内
   （§9.z 规则 1 的 workflow 版；stage.js 里 `CH = max(600000, timeoutMs - 300000)` 就是这个余量）。

**`emit()` 的进度只在最终通知里回显**，父级拿不到中间态 —— 所以"看着它跑"是错觉，
中途要看状态只能用 `subagent({action:"status", id})` 一次性查，不要轮询。

