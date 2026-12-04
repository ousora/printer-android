# S2-P1a brief —— 契约收敛（Paper / LayoutFailure / Policy / 校验 / gate 归位）

> 状态：**定稿**（2026-12-06 宿主裁定，依据 `docs/backlog.md` §"S2-P0 review 带出的债"、
> `docs/decisions.md` 同日 7 行、`docs/implementation-plan.md §2.1`、`docs/layout-spec.md §0.1/§1/§7.2/§10/§11）。
> 本段**不新增产品功能**：只把 S2-P0 交付的形状收紧到可被 `:cli`/`:app` 稳定依赖，并给每条契约加判据。

## 0. 预授权（写死）

| 项 | 值 |
|---|---|
| **纸张** | **0 张**（禁止打印、禁止连 `203.0.113.100`） |
| 打印机 / CUPS | 不许碰 |
| Android SDK | 不许装 |
| 可装包 / 新依赖 | **无**。只用现有 `jdk21` + wrapper 8.14.2 + python3 + JUnit（已在缓存） |
| 网络 | 允许 Gradle 正常解析；判据必须在无网时也能给出可解释结果（不新增仓库） |
| 模型 | **本地** `llama.cpp/qwen3.8-flash-next-iq3_xxs` |
| 超时 | 单条 gradle `timeout 300`；整段 `ENGINE_TIMEOUT=600`；自我预算 ≤50 分钟；**边做边写报告**（§9.z） |
| 注入纪律 | 注入前先 commit；只用 `cp` 备份 + `cmp` 还原；**禁止 `git checkout` / `git reset`**（§9.x） |
| 宿主并发纪律 | 本段 active 期间宿主不得 `git add -A`（§9.v） |

## 1. 目标（可演示的增量）

`tools/verify.sh S2-P1a` 一条命令绿，且它**包含** S2-P0 的 22 条判据（子进程跑，不许复制粘贴判据）。
增量是四类契约各自有判据：**失败码**（`LayoutFailure` 闭集）、**策略分叉**（`OneToOnePolicy` 的 WARN/THROW）、
**输入校验**（非法输入快炸，不产空白版面）、**纸与上限**（`Paper.Custom`、`checkPrinterMax`、`resolveSourceRect`、`equivalentFontSize`）。
同时把 568 行 gate harness 搬出 `core/src/main`，让 `core_purity` 第一次真正断言“`:core` main 零 I/O”。

## 2. 范围（in scope）

- **A-1 `Paper` sealed**（`Named(name)` / `Custom(wMm,hMm)`）：`LayoutSpec.paper` 换型；`Papers.resolve()` 返回**纵向** `(wPt,hPt)`；
  未知名字 → `LayoutFailure("unknown-paper")`；`Custom` 尺寸非有限正数 → `IllegalArgumentException`。
- **A-2 `LayoutFailure(code, message, cause?)`**：删除 `NoLayoutException`；code 闭集 = `no-layout` / `unknown-paper` / `one-to-one-does-not-fit`。
- **A-3 `OneToOnePolicy { WARN, THROW }`**：`plan(pages, spec, oneToOnePolicy = WARN)`。WARN = 现有 golden 语义（§7.1）；
  THROW = 原型 CLI 语义（单页也塞不下时抛 `one-to-one-does-not-fit`，不产出）。
- **A-4 输入校验**（`plan()` 入口，全部抛 `IllegalArgumentException`）：尺寸有限且 >0、`rotate ∈ {0,90,180,270}`、
  `up ≥ 1`、`marginMm/gutterMm/trimInsetMm` 有限且 ≥0。另加一条**推导校验**：选定候选的 `cellW ≤ 0 || cellH ≤ 0`
  → `LayoutFailure("no-layout")`（否则 margin=200mm 会静默产出负尺寸格子与负 scale）。
  另：`pages.isEmpty()` → `LayoutFailure("no-layout")`（§1 第 6 条：没有可用页面 = 输入错误，不许产出空白 PDF）。
- **A-5 `resolveSourceRect(media, ink?, insetPt)`**：把 `nup.py:157-163` 的越界保护原样搬进 `:core`。
  **语义（review r2 第 4 条修正，宿主 2026-12-06 裁定）**：`ink == null` = 调用方选择不裁 → 返回 **media 本身**（不是 null）；
  只有 `ink` 非空但越界/退化才返回 `null`（调用方退回 MediaBox 并发 `trim-inactive`）。§6.1 的 R2 是权威。
- **A-6 `checkPrinterMax(wPt,hPt)`**：`min(w,h) ≤ 216·MM && max(w,h) ≤ 355.6·MM`（方向无关，§0.1）。
- **A-7 `Plan.equivalentFontSize(bodyPt = 24.0)`** = `bodyPt × min(所有 placement 的 scale)`；空版按 `1.0`。
- **A-8 harness 归位**：`GoldenRunner.kt` + `Json.kt` 移到 `core/src/test/kotlin/com/networkprint/core/`（现状 `GoldenRunner.kt` 913 行 / `Json.kt` 205 行，含 contract 段；“568/709 行”都是旧数）；
  `runGoldenRunner` 改用 `sourceSets["test"].runtimeClasspath`；`solveSheet / solveSheetForOneToOneGolden / planGroups /
  cellsFor / physicalSlot / gridPositions / cellBox / r6` 全部降 `internal`。`core_purity` 的 root 保持 `core/src/main/kotlin`。
- **A-9 `tools/verify.sh` 新增 `S2-P1a` 分支**（见 §6）。

## 3. 不改什么（out of scope）

- **`tools/verify.sh` 的 S2-P0 分支一个字都不许动**（判据名、条数、容差、锚点、逻辑）。新分支用**子进程**调它，不复制。
- `tools/nup.py`、`tools/nupgeom.py`、`tests/golden/**`、`tests/fixtures/**`、`tools/gen_*.sh`：零字节改动（红线）。
- S2-P0 的 19 条基准语义、分层容差、锚点 v3 `8a0fdee9…` 不变。
- 不引入 PDFBox（`:cli` 仍无源码；PDFBox 是 S2-P1b 的事），不加依赖、不加 source set、不加 Gradle 插件。
- `docs/**`、`workflows/**`、`.pi/**` 不许改（宿主 owns）。
- 不改 `:app`（还不存在）。不改 `FR` 语义。

## 4. owned files

- `core/src/main/kotlin/com/networkprint/core/LayoutModel.kt`
- `core/src/main/kotlin/com/networkprint/core/LayoutEngine.kt`
- `core/src/test/kotlin/com/networkprint/core/GoldenRunner.kt`（从 main 移入，`Json.kt` 一并移入）
- `core/src/test/kotlin/com/networkprint/core/LayoutEngineInvariantTest.kt`（换型后必要的机械修改，不许删断言）
- `core/build.gradle.kts`
- `tools/verify.sh`（**只许追加 S2-P1a 分支**；S2-P0 分支保持逐字不变）。例外（宿主 2026-12-06 裁定）：顶部 `usage()` 的“当前支持 S1-P0”已过时，可以在 fix 轮一并改对（只改帮助文案，不改任何判据）；
- `tmp/**`

## 5. 证据锚点

`docs/implementation-plan.md §2.1`（本段要落地的形状，逐字）·`docs/layout-spec.md §0.1`（纸名表/PRINTER_MAX）·
`§1` 第 3/6/8 条（越界保护、空输入、上限）·`§7.1/§7.2`（1:1 与 code 闭集）·`§10`（对照表）·`§11` 第 10 条（契约四件）·
`tools/nup.py:140-171`（`resolveSourceRect` 的原型规则，逐字搬）·`core/src/main/.../LayoutEngine.kt`（现有语义）·
`tools/verify.sh` 的 `S2-P0` 分支（只读参照，判据风格/`add_check`/`guard_segment`/`EXPECTED` 组装点）。

## 6. 机械验证（`tools/verify.sh S2-P1a`）

判据名是契约：**11 条 + `gate_contract`**，缺名/多名/重复名/空 detail 记红（§9.t）。输出契约与 §6 相同（绿 detail ≤160 字，
红不截断，全量落 `tmp/verify.S2-P1a.json`，stdout ≤8192 字节）。期望值（下面每个数字）**写进 verify.sh 的字面量**，
runner 只报实测值——不许由 runner 决定及格线（§9.y）。

| # | 判据名 | 断言 |
|---|---|---|
| 1 | `s2p0_gate` | 子进程 `tools/verify.sh S2-P0` 退出码 0 且 `passed: true`；detail 给条数（如 `22/22`）。红时 detail 必须贴上子进程最后一行 JSON 的 `checks[].name` 红名单 |
| 2 | `api_failure_codes` | 五个可达性：`Paper.Named("a3")` → `unknown-paper`；`pages=[]` → `no-layout`；`marginMm=200` → `no-layout`；1:1 + `THROW` + A4 页放 4 页版 → `one-to-one-does-not-fit`；**`marginMm=200` + 1:1 + `THROW` → 仍是 `no-layout`**（review r2 第 3 条：THROW 只许在“1:1 真塞不下”时用这个 code，推导校验的 no-layout 不许被吞成 one-to-one；`cause` 必须保留内层异常） |
| 3 | `one_to_one_policy_split` | 同一输入（1 页 595.276×841.89，a4/up=4/oneToOne）：`WARN` → `warnings.size == 1` 且 `max(scale) == 1.0`、`min(scale) == 1.0`；`THROW` → 抛 `one-to-one-does-not-fit` 且无 Plan |
| 4 | `input_validation` | 四格全部 `IllegalArgumentException`：`widthPt=0` / `rotate=45` / `up=0` / `marginMm=-1` |
| 5 | `resolve_source_rect_literals` | 6 个合成输入，期望见下表 §6.1（档 1e-9） |
| 6 | `printer_max_literals` | 5 格，期望见 §6.2 |
| 7 | `equivalent_font_size_literals` | 3 格，期望见 §6.3（档 1e-12） |
| 8 | `custom_paper_literals` | `Paper.Custom(100,150)` + 1 页 100×100mm、a4? 不，纸=该自定义、up=1、margin 4mm、gutter 0：sheet 尺寸与 scale 见 §6.4（档 1e-9） |
| 9 | `gate_source_set` | `git ls-files core/src/main` 的 `.kt` 集合**恰好** = `LayoutModel.kt`, `LayoutEngine.kt`；main 里没有 `fun main(`；`GoldenRunner.kt` 与 `Json.kt` 在 `core/src/test/kotlin/`。**已认可收紧**：实现同时看工作树孴 `git ls-files`（§9.x 的 `cp` 注入副本未跟踪，只看 ls-files 会漏）|
| 10 | `internal_decl_check` | 文本声明检查：`LayoutEngine.kt`/`LayoutModel.kt` 里 8 个内部名都带 `internal` 修饰；5 个入口（`plan`/`layoutOptions`/`paperSizes`/`placeMatrix`/`transformedBBox`）**不带任何修饰符**——`private`/`protected`/`internal` 都算红（review r2 第 1 条：旧实现只挡 internal）。**detail 必须写明这只是声明检查**；编译级证明在 S2-P1b（`:cli` 真调用时） |
| 11 | `core_main_purity_io` | **main 零 I/O**（fix r1 §B-1 发现 `core_purity` 的 import 白名单含 `java.io`，对 harness 回迁不咬）：扫 `core/src/main/kotlin/**/*.kt`，四类必须零命中——① import 含 `java.io.` / `java.nio.`；② **全限定用法** `java.io.` / `java.nio.`（review r2 第 2 条：`java.io.FileInputStream(...)` 可以无 import 绕过）；③ 字面量 `File(` / `readText(` / `writeText(` / `ProcessBuilder` / `Runtime.getRuntime`；④ stdout/stderr：`System.out` / `System.err` / `println(`。detail 列实际扫的文件与 import 清单，措辞必须写“**按 §6 清单**”，不许写“零 I/O 已证明”。**本判据属 S2-P1a，不改 S2-P0 分支的 `core_purity`** |
| — | `gate_contract` | 11 条名字集合相等、无重名、detail 均 ≥8 字 |

### 6.1 `resolve_source_rect_literals`（`MM = 72.0/25.4`，期望值按原型公式手算）

| id | media `(x,y,w,h)` | ink `(x0,y0,x1,y1)`（`gs_bboxes` 的四元组，不是 xywh） | inset | 期望 |
|---|---|---|---|---|
| R1 | `(0,0,595.276,841.89)` | `(10,20,110,120)` | 1mm | rect = `(7.165354330708661, 17.16535433070866, 105.66929133858268, 105.66929133858268)`（= `bx0−inset`, `by0−inset`, `(bx1−bx0)+2·inset`） |
| R2 | 同上 | `null` | 1mm | = media 本身 `(0,0,595.276,841.89)` |
| R3 | 同上 | `(10,20,10,120)`（退化，宽 0） | 1mm | `null` |
| R4 | 同上 | `(1000,1000,1100,1100)`（完全在页外） | 1mm | `null` |
| R5 | `(0,0,595,841)` | `(-1,10,100,100)`（超左边界 1pt < ±2pt 容差） | 1mm | rect = `(-3.834645669291339, 7.165354330708661, 106.66929133858268, 95.66929133858268)`；**R6 对照**：同输入但 `ink=(-3,10,100,100)`（超 3pt ≥ 2pt）→ `null` |

规则逐字取自 `tools/nup.py:157-163`：`bx1>bx0 && by1>by0 && bx0 ≥ media.x−2 && by0 ≥ media.y−2 && bx1 ≤ media.x+media.w+2 && by1 ≤ media.y+media.h+2`。

### 6.2 `printer_max_literals`（全部用 `×MM` 表达式算，别抄十进制）

| id | w×h | 期望 |
|---|---|---|
| P1 | A4 纵 `595.276 × 841.89` | true |
| P2 | A4 横 `841.89 × 595.276` | true（方向无关；这条是“横向无需豁免”的证据） |
| P3 | `216·MM × 355.6·MM`（= `612.2834645669292 × 1008.0000000000001`） | true（边界，闭区间） |
| P4 | `250·MM × 250·MM` | false（min 边 250mm > 216mm） |
| P5 | `300·MM × 370·MM` | false（长边 370mm > 355.6mm） |

### 6.3 `equivalent_font_size_literals`

| id | Plan | bodyPt | 期望 |
|---|---|---|---|
| F1 | 单版，placements scale = `{0.284}` | 24.0 | `6.815999999999999`（= `24×0.284`，按表达式比） |
| F2 | 两版，scale = `{1.0, 0.5}` | 24.0 | `12.0` |
| F3 | 空 Plan（`sheets=[]`） | 24.0 | `24.0`（不缩放） |

### 6.4 `custom_paper_literals`

`Paper.Custom(100.0, 150.0)` → sheet = `(283.46456692913387, 425.19685039370086)` pt（`100·MM`, `150·MM`）；
源页 `100mm × 100mm` = `(283.46456692913387, 283.46456692913387)` pt，up=1，margin 4mm，gutter 0：
`cell = 283.46456692913387 − 2·4·MM = 260.78740157480317`，`scale = min(cellW/ew, cellH/eh)` 对 ew=eh=283.46… → `0.9199999999999999`。
另外 6. `LayoutSpec(paper = Paper.Custom(0.0, 150.0))` → `IllegalArgumentException`（同判据内附加一格）。

> 实施更正（2026-12-06，impl 实测，宿主认可）：brief 此格写的 `260.78740157480317` 是十进制手算末位差 `5.7e-14`（< 1e-9 档，不影响判定）。
> verify 侧要写**表达式** `100*MM − 2*4*MM`，不准抄袭本行小数（§9.y：期望值不能从产物里抄）。实测值 `260.78740157480314`。

## 7. 宿主裁定（已定，不要重新发明）

1. **`:core` 对 `up` 保持宽容**（无 `require(up in {1,2,4,6,9})`）：只校验 `up ≥ 1`。档位限制在 `:cli`/UI（decisions R-1）。
2. **失败码与异常类型不要合并**：用户可解释 → `LayoutFailure`；调用方 bug → `IllegalArgumentException`。
   `widthPt=0` 属后者（**不是** `LayoutFailure`），不许为了“统一”把它降级成 warning。
3. **gate 位置用 test source set**，不新建 `core/src/gate/kotlin`（decisions C7/N2 行已写理由）。
4. **`r6` 只降 `internal`，不改名**。
5. `Border`/`LabelMode` 不实现（S3 打印作业属性）。`reverse`/`trim` 字段保留，但本段不消费（loader 面是 S2-P1b）。
6. **契约段不得被基准段连坐**（fix r1 §B-3 发现）：判据 2–8 必须能读 `:core:runGoldenRunner` 写出的 `contract` 段，**即使它的退出码非 0**
   （JSON 在 `exitProcess(1)` 之前已写完）。只有 JSON 不存在 / `contract` 段不可解析时才记「无法判定」。
   理由：G11 把 WARN 的 `scale` 钉在 1.0，所以 WARN 那半被 `kotlin_engine_golden` 共锁——那是事实，但不该让
   `one_to_one_policy_split` 失去自己的诊断文字。`THROW` 那半不受影响（基准里没有 THROW）。
7. **`core_purity` 一个字不动**（S2-P0 分支）：main 零 I/O 改由新判据 11 在 S2-P1a 分支承担。

## 8. 硬验收（逐格给命令与原文；缺一格即未完成）

注入纪律：**先 commit 再注入**；备份 `cp`、还原 `cp` + `cmp`；**禁止 `git checkout`**（§9.x）。
每格都要在报告里贴“红判据名集合”原文（不是“红了”）。

| 格 | 动作 | 期望红集合（不是“只红一条”，§9.r） |
|---|---|---|
| ① | 把 `checkPrinterMax` 改成 `max(w,h) ≤ 216·MM` | `{printer_max_literals}`（P2 的 A4 横必须红）；S2-P0 gate 仍绿 |
| ② | 删掉 `resolveSourceRect` 的越界判断（永远返回 rect） | `{resolve_source_rect_literals}`；S2-P0 gate 仍绿（证明 19 条基准盖不到它） |
| ③ | WARN 路径改回“静默缩放”（不强制 1.0） | `{s2p0_gate, one_to_one_policy_split}`（**2026-12-06 fix r1 实测后修正**：G11 把 WARN 的 scale 钉在 1.0 ⇒ `kotlin_engine_golden` 也红，但它包在 `s2p0_gate` 子进程里；`one_to_one_case` 不红——它只读基准。修正后判据 2–8 不再被基准红连坐，`one_to_one_policy_split` 的 detail 必须直接说“WARN 的 scale 必须全 1.0”）|
| ④ | 删掉 `plan()` 的 `require` 四格 | `{input_validation}`；`kotlin_engine_golden` 仍绿（19 条基准里没有非法尺寸） |
| ⑤ | `equivalentFontSize` 改成 `bodyPt × max(scale)`；再单独把空版改成 `0.0` | 第一次 `{equivalent_font_size_literals}`；第二次也 `{equivalent_font_size_literals}`（F3 那格咬人） |
| ⑥ | 把整个 harness（`GoldenRunner.kt` + `Json.kt`）移回 `core/src/main/kotlin`，能编译后再跑 | `{s2p0_gate, gate_source_set, core_main_purity_io}`（前两条是 fix r1 实测的 ⑥b；第三条是 fix r2 新增的 IO 判据）。**只移 `GoldenRunner.kt` 而把 `Json.kt` 留在 test 是编译断裂，不计入期望**——fix r1 §B-2 实测 9 红，那是“没编译成”不是“位置错了” |
| ⑦ | 把 `solveSheet` 的 `internal` 删掉 | `{internal_decl_check}` |
| ⑧ | `verify.sh` 的 `EXPECTED_S2P1A` 删一个名字 | `{gate_contract}`（§9.t：判据蒸发必须能被看见） |
| ⑧b | 删掉整个 `add_check "equivalent_font_size_literals" …` 块（连同契约值断言） | `{gate_contract}`，且 detail 必须说“缺名”，与 ⑧ 的“多名”分开 |
| ⑨ | 给 `MUST_PUBLIC` 里的入口加 `private`——**用 `transformedBBox`**（test 源集不调用，main 仍能编译） | `{internal_decl_check}`（旧实现只挡 internal，会漏）。**注**：对 `plan(` 本身加 `private` 会先撞 test 源集编译断裂（实测 9 红，含 8 条连坐），与 ⑥ 同类，不计入期望 |
| ⑩ | 在 main 里写一行 `val x = java.io.File("/tmp/x")`（无 import，review r2 第 2 条） | `{core_main_purity_io}`（旧实现会漏） |

## 9. 报告要求

- 路径 `tmp/reports/S2-P1a.impl.md`，**边做边写**（§9.z）；≤120 行，超长细节落 `tmp/S2-P1a.*.md` 并指路。
- 必须列出：实际判据数、每格注入的红集合原文、`git diff --stat`、以及“未做/做不到”的项（老实写比补圆好）。
- 最终回复只给：state、判据数、红集合原文指针、报告路径、未做项。**不要复述文件内容**。