# S2-P0b brief — 基准 v2 + 用例清单单一来源

> 状态：**定稿**（2026-12-06 宿主裁定，依据 `docs/decisions.md` 同日行与 S2-P0 review B6/N1）。
> 本段是 S2-P0 的**后续段**，不是重开：引擎语义不许动，只加端到端覆盖面。

## 0. 预授权（写死）

| 项 | 值 |
|---|---|
| **纸张** | **0 张**（禁止打印、禁止连 `203.0.113.100`） |
| 打印机 | 不许碰 |
| Android SDK | 不许装（阻塞 S3+，与本段无关） |
| 可装包 | 无。`gs / pdftoppm / pdfinfo / python3 / jdk21 / gradle wrapper` 已在位 |
| 网络 | 允许 Gradle 正常解析；判据必须在 `env PATH=/usr/bin:/bin --offline` 下也能出可解释结果 |
| 模型 | **本地** `llama.cpp/qwen3.8-flash-next-iq3_xxs:high`（改代码重活一律本地，见 decisions 配额行） |
| 超时 | 单条 gradle `timeout 300`；整段 `ENGINE_TIMEOUT=300`；单 worker 自我预算 ≤ 50 分钟；**必须边做边写报告**（workflow §9.z） |
| 注入纪律 | 注入前先 commit；只用 `cp` 备份 + `cmp` 还原；**禁止 `git checkout` / `git reset`**（§9.x） |
| 宿主并发纪律 | 本段 active 期间宿主**不得 `git add -A`**，只用显式路径（§9.v） |

## 1. 目标（可演示的增量）

S2-P0 的 12 条基准在 **`gutter=0 / rotate=none / orientation=auto / 只用 A4 / allowUpscale=false /
up∈{1,2,4,6}`** 六个维度上是退化的（verify r1/r2 实证：把 `cap` 写死 1.0、把 gutter 丢掉、把纸名表改错，
12 条全绿）。本段把其中**能靠 CLI 表达**的维度补成真端到端用例，并顺手拆掉"恰好 12 个"这个假事实。

交付三件：
1. **基准 v2**：新增 `G13..G19` 共 7 条端到端用例（`tests/golden/` 19 份），锚点升版。
2. **用例清单单一来源**（B6）：`gen_golden.sh` 的 `^gen ` 行是唯一权威，派生
   `tests/golden/manifest.txt` 入库，`GoldenRunner.kt` / `verify.sh` / `gen_fixtures.sh` / `nupgeom.py`
   全部改读它；**任何地方再出现"用例条数"的字面量都算未完成**。
3. **`nupgeom_parity` 合成轨扩到全 9 纸名**（N1）：现在只跑 `letter`，改了 `nup.py` 的
   `a5/a6/b5/b6/legal/executive/16k` 数值今天不红。

## 2. 不改什么

- **`tools/nup.py` 一个字节都不许改语义**（红线；它是基准的生产者）。唯一允许的改动：
  为写 manifest 而加的**输出侧**代码（把 `gen` 的参数串落盘），且不得改变任何 JSON 的字节。
- 引擎算法（`LayoutEngine.kt` / `LayoutModel.kt`）不许动。本段只让 runner **多跑几条用例**。
- `docs/**` 不许改（宿主 owns）。发现规格与产物冲突 → `contact_supervisor`，不要自己改文档圆场。
- 老 12 条基准的**字节必须不变**（见 §6 硬要求）。

## 3. owned files

`tools/gen_golden.sh`、`tools/gen_fixtures.sh`、`tools/nupgeom.py`、`tools/verify.sh`、
`core/src/main/kotlin/com/networkprint/core/GoldenRunner.kt`（只许改"读清单/加用例回显"这类外围），
`tests/golden/manifest.txt`（新建）、`tests/golden/G13..G19.json`（新建）、
`tests/fixtures/G13..G19.json`（新建）、`tmp/**`。

## 4. 宿主裁定（开工前已定，不要重新发明）

**R-1 up 的定义域**：`up=3` **进基准**（G15）。引擎**保持**对 `up` 宽容（`up: Int`，不加
`require(up in {1,2,4,6,9})`）。理由：FR-219 的 `{1,2,4,6,9}` 是**产品/UI 档位限制**，不是几何不变量；
`up=3` 是唯一一个" cols 只能取 1/3 的奇质数"，是整除筛最强的一根探针，引擎拒收它就把这根探针永久丢了。
review 的 C3 由此改为：**定义域限制落在 `:cli` 的 argparse 等价物与 S3 的 UI 上，不落在 `:core`**（S2-P1 执行）。

**R-2 期望值的来源**：7 条新用例的**字面量期望值必须由 §2.1 公式 + 样张实测尺寸手算推导**，
每条在 `verify.sh` 注释里写清算式（如 `819.212835/300 = 2.730709`）。
**严禁从生成的 `G1x.json` 里抄数值**——那正是 §9.y 要打死的"产物给自己发合格证"。
下一段 review 会**独立手算复核**（S2-P0 那轮复核过 7 组字面量，全部对得上，这次同样）。

**R-3 单一来源的形状**：
```
唯一权威  = tools/gen_golden.sh 里 `^gen ` 行的第二个字段（用例 id）与整行（参数串）
派生产物  = tests/golden/manifest.txt   每行：GNN <TAB> 参数串      ← 入库、可比对
消费者    = GoldenRunner（读目录清单，删掉 (1..12)）、verify.sh（N 从 manifest 行数来）、
            gen_fixtures.sh、nupgeom.py 的 cases 表
```
不许新增第四个"手抄的用例名列表"。

**R-4 判据条数**：`EXPECTED_S2P0` 19 → **21**（新增 `golden_case_set`、`baseline_v2_literals`），
`gate_contract` 的期望名单同步；S1-P0 分支**不动**（仍 24 行）。

## 5. 新用例（G13..G19）与各自钉住的语义

样张（`tools/samples/build.sh` 可重建，`pdfinfo` 已实测）：
`a4test.pdf` 1 页 595×842pt · `a4doc.pdf` 6 页 A4 · `inv.pdf` 4 页 A4（票面 200×120mm 在上） ·
`slides.pdf` 4 页 960×540pt · `rot90.pdf` 4 页 A4 带 `/Rotate 90`（`gen_golden.sh` 内生成）。

| id | 命令 | 钉住什么（此前零覆盖的维度） | 必须断到的字段 |
|---|---|---|---|
| **G13** | `a4test.pdf --up 1 --trim --allow-upscale` | `cap=+∞` 分支端到端（现在只有合成轨 `UP1-on`）；**与 G10 只差 `--allow-upscale` 一个 flag** | `scale == 1.037413`（高边限制 `819.212835/789.669291`）；`sheets[0]` = A4 纵 595.276×841.890；I1 仍成立；**G10↔G13 的 sheet 尺寸与 slot 映射必须相同**（钉住「唯一变量是 cap」） |
| **G14** | `slides.pdf --up 9` | `up=9` 这个档位此前 12 条里一次没跑过（3×3 整除筛） | cols/rows = 3×3；`landscape==true`；scale 手算值 |
| **G15** | `a4doc.pdf --pages 1-3 --up 3 --order down` | 奇质数档位 + down 序（R-1） | 候选只剩 1×3/3×1；`slot` 映射按 down 公式；末版满（3==up） |
| **G16** | `a4doc.pdf --pages 1-4 --up 4 --margin 0` | `margin=0` 顶格退化：`2·margin` 漏乘只在 0 上暴露 | cell = sheet/up 精确；`cell.x/y` 从 0 起；I2 原点断言 |
| **G17** | `a4doc.pdf --pages 1-4 --up 2 --reverse` | loader 页序面（§1.1，`:core` 之外但由同一条 CLI 链覆盖） | 页序与 G01 相反；`docIndex`/`pageIndex` 逐 placement |
| **G18** | `inv.pdf --up 4 --orientation landscape --rotate auto --trim` | **trim × 强制方向 × 旋转**三者叠加（此前每维各自都缺） | sheet = 841.890×595.276；`ctm[4]/[5]` 非零；`eff*` 与 rotCw 一致 |
| **G19** | `inv.pdf a4test.pdf slides.pdf --up 6` | **3 文档合并**（现在最多 2 doc） | `docIndex` 集合 = {0,1,2}；9 页 / 2 版；**版间 `minScale` 不同**（0.298229 vs 0.353456）= 每版独立求解的端到端证据（G06 裁定的推广）。**不断「分组按文档边界」** —— 见 §5.1 |

### 5.2 S2-P0b verify r1 之后的裁定（2026-12-06，B-2 / B-4）

child 的注入把 G15 和 G17 的立项理由打掉了，两处都是**我 brief 写错**：

- **G15（`--up 3`）必须换掉**。§0.4 明写"3 档不是规格、基准不使用它们"，而我把一个非规格档位
  钉进了 `golden_baseline_hash` 锚定的入库基准；它的第二个理由（补 `down` 序）也被 J3 证伪——
  `up=3` 只出 `3×1`，`rows=1` 退化，把 `DOWN` 写成 `ACROSS` 红的是 **G02**，G15 全绿，
  而 §12.8 自己就写着「任何单行/单列档位都不得用来测页序」。
  **裁定**：G15 → `a4doc.pdf --pages 1-6 --up 6 --order down`（合法档位、6 页恰好满版、
  `2×3/3×2` 使 down 真可观测、`up=6` 的 `cols∈{1,2,3,6}` 仍是整除筛）。
  `up=3` 那根探针**不丢**，挪进 `layout_options_sequence` 的合成输入（**不新增判据名，22 行不变**）。
  ⇒ 锚点 **v2 → v3**（只有 G15 变，G01..G12 与其余新用例必须逐字节不变）。
- **G17（`--reverse`）对 `:core` 端到端零覆盖，账要记对，用例保留**。J7：把 `spec.reverse` 强改 `false`，
  19 例的 sheet/cell/ctm/scale/slot **一个字段都没变**（`LayoutEngine.kt` 从不读它，是死字段）。
  它锁的是 `nup.py` 的 `pages.reverse()`，成本为零 ⇒ **保留用例，但 brief §5 的表加「`:core` 可观测」列**，
  S2-P1 的 `:pdfbox` 必须把 loader 面（`reverse` / `--pages`）消费起来并补端到端锁。
  **`--pages` 更彻底：`LayoutSpec` 连这个字段都没有**，G15 的 `--pages 1-6` 对引擎不可见。

本段账面（verify r1 实测，写报告用这个，别用我之前那句"补了 7 个引擎盲区"）：
端到端可观测 **6 条**（G13/G14/G15/G16/G18/G19），其中**独占绑定 3 条**（G13/G16/G18）、
共担 2 条（G14/G19）、引擎侧零覆盖 1 条（G17）。

每条都要在 `GoldenRunner` 的 12→19 循环里跑并对齐（`kotlin_engine_golden` 自动扩面，
**不许**把新用例排除在任何"只跑老 12 条"的分支里）。

### 5.1 开工后更正（2026-12-06，由 impl worker 实测提出、宿主裁定）

本段开工第一分钟 child 就报出 §5 两行与原型/规格冲突（全程在 `tmp/probe.v2/` 里探，未碰任何跟踪文件）。
两处都是**我的 brief 写错**：

1. **G13 原本漏 `--trim` ⇒ 钉不住它声称要钉的东西。** a4test 不 trim 时摆放矩形 = MediaBox 595.0×842.0，
   up=1 纵 1×1、margin 4mm ⇒ cell 572.598835×819.212835 → scale = **0.962351 < 1**，
   `cap=+∞` 在此**不 binding**，加不加 `--allow-upscale` 产物**完全相同**。
   裁定：加 `--trim`（scale 1.037413 > 1）。修正反而让 G13/G10 构成只差一个 flag 的对照对，比原用例更强。
   **副产品结论（只进文档不进代码）**：不 trim 时 A4 源页在 A4 纸上永远缩到 96.2%，`--allow-upscale`
   对它完全无效 —— 这正是「FR-221 的 1:1 必须配 `--trim` 才有意义」的机制解释。
2. **G19 的「分组按文档边界」不在规格里。** layout-spec §2.2 是 `group(i) = pages[i·up … (i+1)·up]`
   纯按页序切片，已锚定的 G06 版 2 本身就跨文档。我把应用层的「一张发票别拆开」心智模型（FR-105 的
   分组策略，属产品行为）漏写成了引擎几何断言。
   裁定：删该断言，**不动分组代码（红线）**。若真需要「每票独占一版」，那是新 FR，进 backlog 当候选。

## 6. 锚点升版流程（**本段最危险的地方，逐步做**）

1. `cp -a tests/golden tmp/golden.bak.v1`（先备份，不许就地覆盖）；
2. 先确认样张可重建：`bash tools/samples/build.sh` → 再 `bash tools/gen_golden.sh` **生成到隔离目录**
   `tmp/golden.v2`（照 S1/S2 的既有做法：`gen_golden.sh` 要支持 `GOLDEN_DIR` 环境变量覆盖，不许直接写 `tests/golden`）；
3. **硬要求：`cmp tmp/golden.v2/GNN.json tests/golden/GNN.json` 对 G01..G12 全部逐字节相同**。
   任何一条不同 ⇒ **停下来 `contact_supervisor`**（说明原型或环境语义漂了，不是"重新锚定"能盖过去的）；
4. 只有 G13..G19 是新增文件；把 19 份一起落到 `tests/golden/`，提交；
5. 新合并哈希写进 `tools/verify.sh` 的 `golden_baseline_hash` 常量（旧值 `bdc49f8749d8662b9c7eecb8e684a627a18059a3c1924a269706a99573c09551`
   在报告里留档，由宿主写进 decisions）；
6. `fixtures_gen_deterministic` / `fixtures_derivation` 随 manifest 自动扩到 19。

## 7. 判据改动

| 判据 | 动作 |
|---|---|
| `golden_case_set` | **新增**。断言三方一致：`tests/golden/*.json` 的 id 集合 == `manifest.txt` 行集合 == `gen_golden.sh` 里 `^gen ` 的 id 集合。缺/多/错位都记红，detail 点名差集 |
| `baseline_v2_literals` | **新增**。7 条新用例的手算字面量期望逐条对（R-2），detail 每条给「期望 ← 算式 ← 实到」 |
| `nupgeom_parity` | 合成轨从 `{letter}` 扩到全 9 纸名（N1），且新用例也进 parity 轨 |
| `golden_baseline_hash` | 常量升到 v2 值；判据逻辑不动 |
| `gate_contract` | 期望名单同步 21 条（S2 分支），S1 分支 23 条不动 |
| 其余 19 条 | 不动 |

## 8. 硬验收（逐格给命令与原文，缺一格即未完成）

1. **改老基准一个字节**（`G01` 里 `scale` 末位 +1）⇒ 红在 `golden_baseline_hash`，且**只红这一条**。
2. **三处清单只改两处**：从 `gen_golden.sh` 删 `gen G15` 但 manifest 保留 ⇒ `golden_case_set` 红（detail 报差集）；
   反向（manifest 删一行、脚本与文件留着）同样红。
3. **把"12"塞回去**：在 `GoldenRunner.kt` 恢复 `val cases = (1..12).map {...}` ⇒ 必须被某条判据抓到红
   （`golden_case_set` 或 `kotlin_engine_golden` 的 cases 数断言；抓不到 = 单一来源没做完，算未完成）。
4. **把某个新用例的字面量期望改错**（G14 的 cols×rows 写成 2×5）⇒ `baseline_v2_literals` 红。
5. **把 `nup.py` 的 `16k` 纸名数值改错** ⇒ `nupgeom_parity` 红（N1 的目的）。
6. 收尾：`env PATH=/usr/bin:/bin bash tools/verify.sh S2-P0` **22 行全绿、0 skipped、含 gate_contract**；
   `S1-P0` **24 行全绿**；`git status --porcelain` 干净；`docs/` 零改动。

**注意注入 4 的边界**：把字面量期望**从产物回填**这件事无法机械检测（R-2 靠注释里的算式 + 下一段 review 手算复核），
所以每条期望值**必须**在 `verify.sh` 注释里带可复算的算式，否则本段算未完成。

## 9. 报告要求

`tmp/reports/S2-P0b.impl.md`：改动清单、7 条新用例的算式表（期望 ← 推导 ← 实到）、锚点 v1→v2 前后哈希、
G01..G12 的 `cmp` 结果逐条、6 格硬验收的命令与原文输出、以及**任何一条你决定不做的项和为什么**。
**边做边写**，每完成一节覆盖重写一次。
