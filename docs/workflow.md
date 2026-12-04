# NetworkPrint 工作流（Agile SDLC + subagent 执行）

版本：v2.0（2026-12-06，按实测上下文账重构）
上游：`docs/implementation-plan.md`（阶段）、`docs/requirements.md` v0.4
**事故条款不在本文件**：13 条实测教训全部归档在 `docs/workflow-lessons.md`（child 不读，红时按锚点 `rg`）。
本文档只留协议骨架 —— 它会被宿主反复读到，**总字节由 `tools/doc-budget.sh` 守着**。

---

## 0. 硬约束（用户策略，优先级最高）

| # | 约束 | 落实方式 |
|---|---|---|
| C1 | **每一步都由 subagent 执行**，主会话只做编排与决策 | `workflows/sprint.js` 里每个阶段都是一次 `runs.run` |
| C2 | **一次只有一个 subagent**（WIP = 1） | 脚本全程串行 `await`，不使用 `runs.all` |
| C3 | subagent 模型固定 **`llama.cpp/qwen3.8-flash-next-iq3_xxs`** | 每个 child 显式传 `model: LOCAL` |
| C4 | 确需并行时，第二道只能用 `qwen-token-plan-individual-cn/qwen3.8-flash` | 并行只允许 `workflows/fanout.js`，严格 1 本地 + 1 云端 |
| C5 | 本地 llama.cpp 只有 1 个 slot；并行度上限 2 | `config.json` 的 `globalConcurrencyLimit` = 2 |
| C6 | **配额/可用性失败时报告，不换模型** | child `ok:false` 立即返回，不自动降级重试 |
| C7 | **不许自作主张派 subagent** | 启动权在主会话；child 一律不带 `subagent` 工具 |
| C8 | **试纸预算**：child 不得自行送打真机 | brief 第 6/7 节预授权 + `docs/paper-budget.md` 台账 |
| C9 | **上下文预算**：宿主跑在 256k 的 token plan 上，超限易 429 → 压缩自动触发，人工 `/compact` 只是兜底，**绝不因此打断 sprint** | `.pi/extensions/orchestrator-compact.ts`（200k 触发）+ `settings.json` `reserveTokens` 兜底 |
| C9b | **无人值守优先**：流程里不许有"等用户按键"；child 要决策就问宿主，宿主按 §11 当场定并记 `docs/decisions.md` | brief 用预授权，不用中途请示 |
| C10 | 报告只走**文件指针**：child 一律 `outputMode:"file-only"` | stage.js / sprint.js 内建 |
| **C11** | **固定输入预算**：child 的 task ≤ 1.5 KB，**任何 task 不得要求整读 `workflow.md` / `implementation-plan.md`**（协议已在 task 里说清，细节用 `rg` 查指针） | `tools/doc-budget.sh` 机械判定；每 child 省 ~16k token |
| **C12** | **宿主读报告只读行区间**：`rg -n` 定位 → `read offset/limit`；**禁止 cat 整份报告**（单份 20–50 KB） | 报告都在 `tmp/reports/`，`tools/session-hygiene.sh` 量 |

**开工前置（一次性）**：`git init` + 干净工作树。managed worktree 隔离、handoff 补丁捕获、可回滚都依赖它。

---

## 1. 节奏：一个 sprint = 一个阶段 = 一个可演示增量

| Sprint | 阶段 | 增量 | 试纸 | SDK |
|---|---|---|---|---|
| S1 | P0 | `layout-spec.md` + 黄金基准 + `verify.sh` 绿 | 0 | 否 |
| S2 | P1 | `nupcli` 产物与 `nup.py` 一致 | ≤3 | 否 |
| S3 | P2 | 手机侧载 APK：选文件→参数→预览→打印 | ≤5 | 是 |
| S4 | P3 | 12 张发票 → 3 张 A4 贴票 | ≤5 | 是 |
| S5 | P4 | IPP 直连：状态轮询 + 历史 + 通道切换 | ≤3 | 是 |

```
clarify → implement → verify(机械) → review(独立上下文) → fix(≤2 轮) → retro(回填文档)
```

| 段 | 角色 | 关键要求 |
|---|---|---|
| clarify | `scout` | 读 brief + 实施文档，产出执行清单；DoR 不满足就返回 blockers |
| implement | `worker` | 单写者；只碰 brief 的 owned files；自己跑一遍验证 |
| verify | `verify` | **只跑 gate，不读协议文档**（gate 由 host 执行，child 不产生判定） |
| review | `reviewer` | fresh 上下文、只读；`verdict: ok / ok_with_notes / block` |
| fix | `worker` | 只修 blocker；≤2 轮；每轮重跑 verify + review |
| retro | `scout` | 产出回填条目、纸张消耗、下轮调整 |

---

## 2. DoR / DoD

**DoR**（clarify 逐条核，任一不满足 → 返回 blockers 并停）
1. `docs/briefs/<sprint>.md` 七节齐全（目标 / 范围 / 不改什么 / owned files / 证据锚点 / 机械验证 / 升级条件+试纸授权）
2. 该 sprint 的验收命令已存在，或它本身就是交付物
3. 上游文档已回填本轮结论（不留关键假设待确认）
4. 工作树干净，或已声明 worktree 隔离
5. 试纸预算有余量

**DoD**（retro 之后才算完）
1. gate 返回 `passed: true` 2. verdict 不是 `block`（或 blocker 已处置并复验）
3. 黄金用例/测试**新增或更新**，不是删掉才变绿 4. 结论回填 `requirements.md` / `implementation-plan.md`（含被否证假设）
5. `paper-budget.md` 记了实际张数 6. 一次提交，message 形如 `S2: LayoutEngine 移植完成，黄金 19/19`

---

## 3. 角色与边界

| 角色 | 改文件 | 跑命令 | 派 subagent | 真打 |
|---|---|---|---|---|
| 主会话 | 是（回填文档/决策） | 是 | 是（唯一入口） | 是（授权者） |
| `scout` | 只写 `tmp/reports/` | 只读命令 | 否 | 否 |
| `verify` | 否 | 只跑 gate | 否 | 否 |
| `worker` | 是（限 owned files） | 构建/测试 | 否 | brief 授权额度内 |
| `reviewer` | 否 | 只读命令 | 否 | 否 |

- child 一律 `defaultContext: fresh`，从 brief 出发
- `reviewer` 必须独立上下文，否则评审等于自我确认
- child 要产品决策时用 `contact_supervisor`，**不许猜**

---

## 4. 怎么启动

**整段（默认）** —— 一次启动跑完六段，宿主只被唤醒一次：

```js
subagent({ workflow: "./workflows/sprint.js",
  args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md" },
  async: true, options: { timeoutMs: 2700000 } })
```

**逐段（续跑 / 高风险段）**：`workflow: "./workflows/stage.js"`，`args` 加 `stage` 与 `round`；
返回体带 `next`。**并行评审**：`./workflows/fanout.js`（唯一允许的并行形状）。

- 写者不设 `toolBudget` 硬上限，边界用窄任务 + 外层 `timeoutMs` 表达
- 父级 `timeoutMs` 必须 > 子级 `CH` + 余量（否则父级期限压死子级，§9.z）
- 后台运行期间**不要 sleep 轮询**；查状态用 `subagent({action:"status"})` 一次性查

---

## 5. 失败与恢复

| 情况 | 处置 |
|---|---|
| child `ok:false`（配额/崩溃） | 脚本返回 `{state:"failed",step,error}`；如实上报，**不换模型、不改用 CLI** |
| 本地 slot 撞车 | 禁止：并行只走 `fanout.js` |
| gate 不通过 | 进 fix 轮；连续 2 轮不过 → 停，报"哪条断言、失败日志、最小复现命令" |
| reviewer 提范围外/需产品决策 | 归 `out_of_scope`，不阻塞，写进 retro 待确认项 |
| 中途要真打 | child 走 `contact_supervisor`；宿主同意才打并记台账 |
| 被中断/重载 | 同 `args` 重跑复用已成功的 child（`reused:true`）；跨会话用 `reuseFrom` |

finding 分类（宿主做，child 无权决定循环）：`valid blocker` / `valid non-blocker` / `stale` / `invalid` / `out of scope` / `speculative`。

---

## 6. 机械验证契约（承重墙）

```
tools/verify.sh <sprint-id>
  → stdout 最后一行 JSON：{"sprint":"S1-P0","passed":true,"checks":[{"name":..,"ok":..,"detail":..}]}
  → 退出码 0 = 过
```

- **输出体积是契约的一部分**（C11）：绿判据 detail ≤ 160 字（不够再收紧到 40），红判据**永不截断**，
  全量落 `tmp/verify.<sprint>.json`；stdout 目标 ≤ 8192 字节。理由：宿主每跑一次 gate 就被灌一次，
  绿的细节没有信息量，红的细节是唯一的证据。**超上限不改判任何判据**（绿的已截到 40 说明超的来自红，
  而红是证据；拿 `gate_contract` 去表示"体积超限"会顺手抹掉"判据有没有蒸发"这条契约结论）。
- 判据名/条数是契约：缺名、多名、重复名、空 detail 都记红（§9.t）
- 期望值必须**早于产物**且独立于被测产物（§9.y）；禁止为了变绿放宽断言
- 任何判据只许扫 `git ls-files`（§9.u）；负例注入前先提交（§9.x）

S1 交付 `verify.sh` + `gen_golden.sh`；S2 加数值比对；S3 加 `assembleDebug` + `adb install` 冒烟；S4/S5 加合并/裁白边/IPP 断言。

---

## 7. 产物落点

| 类型 | 位置 | 入库 |
|---|---|---|
| 文档（规格/brief/retro/台账/决策） | `docs/` | ✅ |
| 工作流脚本与斜杠命令 | `workflows/` `.pi/prompts/` | ✅ |
| 代码与脚本 | `:core` `:cli` `:app` `tools/` | ✅ |
| 黄金基准 | `tests/golden/` | ✅ |
| 中间产物、试打 PDF、child 报告 | **`tmp/`** | ❌ |

`tmp/` 是硬约定：系统 `/tmp` 会被清，清了等于实验没做过。

---

## 8. 与需求/实施文档的闭环

```
requirements.md ──实测结论──┐
implementation-plan.md ──阶段──→ backlog.md ──→ briefs/S<n>.md ──→ sprint.js ──→ verify/review
                              paper-budget.md ←── 纸张消耗 ←──────────┤
                              retro → 回填 requirements/plan（含否证）──┘
```

每个 sprint 结束必须回填，**包括被否证的假设**。不回填等于没做。

---

## 9. 文件清单与事故条款索引

| 文件 | 作用 | 谁写 |
|---|---|---|
| `docs/workflow.md` | 执行协议（本文档，骨架） | 主会话 |
| `docs/workflow-lessons.md` | **事故条款原文归档**（child 不读） | 主会话追加 |
| `docs/backlog.md` | story 卡 + sprint 队列 + 状态 | 主会话（retro 后） |
| `docs/briefs/TEMPLATE.md` / `S<n>.md` | brief 七节契约 | 主会话 |
| `docs/decisions.md` | 宿主自决台账 | 宿主每拍一次板加一行 |
| `docs/paper-budget.md` | 试纸台账 | 授权打印的人 |
| `workflows/sprint.js` | 六段串行循环（默认入口） | 静态产物 |
| `workflows/stage.js` | 逐段跑（续跑/高风险段） | 静态产物 |
| `workflows/fanout.js` | 受限并行（1 本地 + 1 云端） | 静态产物 |
| `workflows/smoke.js` | **运行时契约冒烟**（真派一个 child） | 静态产物 |
| `.pi/agents/verify.md` | verify 段的极简 agent（不读协议） | 静态产物 |
| `.pi/extensions/orchestrator-compact.ts` | 宿主自动压缩 | 静态产物 |
| `tools/verify.sh` | 机械验收契约 | worker |
| `tools/wfcheck.sh` | 脚本可解析性 + 锚点 + 固定输入预算 | 静态产物 |
| `tools/doc-budget.sh` | 协议文档与 BRIEFING 预算 | 静态产物 |
| `tools/session-hygiene.sh` | 上下文卫生测厚仪（宿主/child/固定输入） | 静态产物 |

**改完任何 `workflows/*.js` 立刻 `tools/wfcheck.sh`**（§9.s）。文档里写"已通过 X"必须同时给能重跑的命令。

### 事故条款索引（正文在 `docs/workflow-lessons.md`）

| 锚点 | 一句话 |
|---|---|
| §9.y | 门禁必须真跑：缓存、skipped、回填三种假绿 |
| §9.x | 负例注入前先提交；禁用 `git checkout` 撤未提交改动 |
| §9.s | 脚本不解析 = 静默通过（`sprint.js` 少一个逗号死了一周） |
| §9.z | 父级超时不等于子级停止；**报告必须边做边写**；stopped run 不可 resume |
| §9.z 补遗 | 单次模型响应可穿过所有超时（实测 4h24m）；静默挂死不会通知 |
| §9.w | 引号嵌套事故源；`git commit -F -` 不用 `-m` |
| §9.w 补遗 | **先算后写**：`open(p,'w')` 会把文件截空 |
| §9.v | child 活跃期间宿主禁用 `git add -A` |
| §9.u | 判据只许扫 `git ls-files` |
| §9.t | 判据条数与名字是契约；`all()` 挡不住"判据蒸发" |
| §9.r | 验收格子的期望是「全部独立锁」，不是「只红一条」 |
| §9.σ | 上下文是配额：图像 162k token 是最大单项污染 |
| §9.η | workflow 脚本的 API 不靠猜（`runs.run` 的 14 个键、key 正则、round 必须数字） |

---

## 10. 上下文预算（C9/C10/C11）：自动，不打断

**问题不只是子代理，是宿主自己**：编排会话跑在 256k 的 token plan 上，逼近上限时 provider 会 429。
child 是 fresh 上下文、独立额度，但每段结果都落在宿主历史里。

| 闸 | 位置 | 作用 |
|---|---|---|
| A 扩展自动压缩（主闸） | `orchestrator-compact.ts` | `turn_end` 检查：tokens ≥ 200k 或 ≥ 窗口 92%（取小）→ `ctx.compact()` |
| B pi 内置阈值（兜底） | `settings.json` `reserveTokens=30000` | 按申报窗口 1M 算 = 970k，在本模型上兜不到 → 主闸仍是 A |
| C 输出纪律 | 脚本内建（C10/C11/C12） | child `file-only`；task ≤ 1.5 KB；宿主只读行区间 |

**保命三条**（扩展里已实现，改它之前先读 `.pi/extensions/orchestrator-compact.ts` 头注释）：
R1 子进程一律不装钩子；R2 压缩回调不碰 ctx（session 被替换后 stale）；R3 handler 全包 try/catch（扩展崩 = 会话崩）。

**状态靠文件，不靠记忆**：`tmp/reports/<sprint>.<段>.md`（细节）、`<sprint>.ledger.md`（段状态流水，
宿主每轮追加）、`docs/decisions.md`（决策）。压缩后看到的是摘要，没有 ledger 就只能靠模糊记忆推进。

**阈值为什么贴上限而不是保守**：256k 不是硬失败线——到 200k 时请求仍正常，只是再长就会把
"压缩摘要 + 下一段产物"一起挤爆；反过来按 90k 保守压缩是**错的**（2026-12-03 实测：每段都压 =
每段一次额外摘要请求，自己制造限流，且摘要越压越糊）。所以只留 `≥200k` 这一条绝对线。

**为什么不做成"每段都压"**：压缩自身要发一次摘要请求（输入≈全部上下文），六段全压 = 六次额外请求，
既慢又自己制造限流。贴上限 + 增量触发，一个 sprint 通常压 0–1 次。

**申报窗口是 1M，真实 256k**（踩过的坑）：任何按 `contextWindow` 百分比算的闸门都会静默失效，
所以扩展里一律 `window = min(申报值, 256000)`。根治要改全局 `models.json`，属 §11 D 级。

---

## 11. 决策权与预授权（C9b：无人值守）

流程里**不允许有"等用户按键"的步骤**。child 要拍板 → `contact_supervisor` → 宿主按本表当场答复 → 记 `docs/decisions.md`。
用户的角色是**事后审台账**。

| 级别 | 范围 | 宿主动作 |
|---|---|---|
| A 自决并执行 | 技术选型、实现顺序、修哪个 blocker、测试设计、容差、模块边界、文档措辞 | 当场定 → 答复 child → 记一行（含理由与否决方案） |
| B 自决但降级 | 装官方包、跑构建、`adb` 冒烟 | 执行前记一条；失败**不重试刷屏**，记 blocked 继续别的 |
| C 预算内自决 | **纸张**（S1=0/S2≤3/S3≤5/S4≤5/S5≤3，总 ≤16） | brief 预授权内直接打并记台账；超预算 → 不打印，改渲图核验并记"因预算跳过" |
| D 必须留给人 | 删已入库结论、改 FR 语义、放弃 Must、动固件/网络、`--force`、任何不可逆机器外变更 | **不做**，写进 ledger 待裁决，继续无关部分，最后一次性汇报 |

**brief 用预授权**：额度写死在第 7 节（纸张数、可跑命令、可装的包），child 不需要中途问人 —— 问人 = 打断 = 违约。

**决策日志格式**：`| 日期 | sprint | 议题 | 决定 | 理由 / 被否方案 | 级别 |`。
事后你只需读这个文件 + `git log`，就能审计我替你拍的所有板。