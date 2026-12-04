# 事故条款（workflow.md 的附录，child 不读）

本文件是 `docs/workflow.md` §9 事故条款的**原文归档**。`workflow.md` 只留骨架与索引；
这里是每一条的完整推导、实测数据与被否方案。

**读法**：不要整读。红的时候按锚点 `rg -n '§9\.z' docs/` 定位，或直接用
`workflow.md` §9 索引表里的锚点。宿主在写决策/报告时可以引这里的锚点。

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

### 9.ι 在 run 里触发压缩 = 打断会话（2026-12-06）

**症状**：自动压缩之后会话停在半路，没有最终回复，得人打一句"继续"/"什么情况"才动。

**证据**（`~/.pi/agent/sessions/` 三份 jsonl，10 次压缩逐条比对）：
4 次压缩前紧跟着一条**空** assistant 消息 —— `content: []`、`stopReason: "aborted"`、
`errorMessage: "Operation aborted"`、`usage` 全 0、`durationMs: 0`；而全库**所有** aborted 消息
后面 100% 是 compaction（0 例外）。判据是它前一条是不是 `toolResult`：若是，说明 run 还在跑
（模型还要再发一次请求），此时压就把这一轮拍死；若是完整 assistant 回复，就没被打断。

**根因**：pi 的 `turn_end` 是**每个模型回合**都发（不是"用户请求结束"），run 还在继续；
在这个事件里调 `ctx.compact()` 会 abort 当前 run。文档原话：`agent_end` 不是最终空闲信号，
要用 `agent_settled`（"no automatic retry, compaction, or queued continuation will run"）。

**规矩**：
1. 到线（200k）只置 `pending`，真正压缩放到 `agent_settled`；`ctx.isIdle()` 在 `turn_end` 里恒为 false，
   所以"加个 isIdle 判断"等于永远不压，别那样写。
2. 只有撞硬上限（窗口 × 0.95）才允许在 run 中当场压 —— 被打断也比 429 强（429 是整轮白跑且没有摘要），
   且每轮只许开一次枪（`hardShot`）。
3. 诊断"会话莫名停了"先跑：读会话 jsonl，找 `stopReason: "aborted"`，看它后面跟的是不是 compaction。

**自测**（不启真实会话）：用 pi 自带的 jiti 加载扩展 + 假 pi/ctx 打一遍状态机
（150k 不动 / 210k turn_end 只置 pending / 210k settled 开一枪 / 未回落不再开 / 250k 当场压且只一次）。
