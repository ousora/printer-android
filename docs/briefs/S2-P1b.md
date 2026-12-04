# S2-P1b brief —— `:pdfbox` 共享源码 + `:cli` 对拍（0 纸）

> 前情：S2-P1a 已交付 `:core` 契约 12/12。本段把引擎接到真 PDF 上，并用 `:cli` 与 `:python` 对拍。
> 宿主裁定见 §7，不要重新发明；`document` 里的符号以 `docs/implementation-plan.md §2.1`（=代码）为准。

## 0. 预授权（写死）

- **纸张：0 张。** 本段任何情况下都不许连打印机（含 `203.0.113.100`）。样板用 `pdftoppm` 渲图核验。
- **可跑**：`./gradlew`（含下载 Maven Central 依赖）、`java`、`python3 tools/nup.py`、`bash tools/samples/build.sh`、
  `pdftoppm`/`pdfinfo`、`timeout`、`sha256sum`、`cmp`/`cp`/`mv`/`rm`（仅 `tmp/` 与自己的 owned 文件）。
- **可改**：§4 的 owned files。文档只读（含 `docs/**`）；报告写 `tmp/reports/S2-P1b.<stage>.md`。
- **要 `contact_supervisor`**：规格冲突、上游假设被实测否证、必须改 out-of-scope 文件、D 级决定（改 FR 语义/删已入库结论）。
- **输出纪律**：报告 ≤120 行；终态回复只给结论 + 指针 + 条数（C9/C10）。

## 1. 目标（可演示的增量）

```
./gradlew :cli:installDist
cli/build/install/nupcli/bin/nupcli --up 4 --trim in.pdf -o out.pdf
```
产出合法 PDF；且 `nupcli --plan-json p.json --up 4 --trim in.pdf` 的 JSON 与
`python3 tools/nup.py --golden g.json --up 4 --trim in.pdf` 的 **sheets/placements/ctm/scale 逐字段一致**
（|Δ| ≤ 1e-6），`out.pdf` 的页数/MediaBox 与 `p.json` 自洽。

## 2. 范围（in scope）

| # | 内容 |
|---|---|
| B-1 | **`:pdfbox` 新模块**（Kotlin/JVM，`implementation(project(":core"))` + PDFBox）：`PdfBoxLoader`（PDF → `List<SourcePage>`，含 `/Rotate` 归一化、`resolveSourceRect` 裁白边、`trim-inactive` 告警）与 `PdfBoxImposer.impose(src, plan, out: OutputStream)`（按 `Plan` 的 ctm 页级拼版，保矢量、不重编码字体） |
| B-2 | **`:cli` 命令行**：参数面与 `tools/nup.py` 等价（`--up/--cols/--rows/--paper/--margin/--gutter/--order/--rotate/--orientation/--pages/--reverse/--one-to-one/--trim/--trim-inset/--allow-upscale/-o`），另有 `--plan-json OUT.json`（宿主授权的诊断输出，见 §7 H2）；`main()` 只调 `plan()` + `impose()` |
| B-3 | **loader 面消费**：`--pages`（`1-5,8,10-` 语法）与 `--reverse` 必须改变 `--plan-json` 的页序；`LayoutSpec.reverse` 不是死字段。样本页数以 `pdfinfo` 现测为准（`bash tools/samples/build.sh`；`tmp/a4doc.pdf` **6 页**、`tmp/inv.pdf` 4 页、`tmp/slides.pdf` 4 页、`tmp/rot90.pdf` 1 页——2026-12-06 recon 实测）|
| B-4 | **P1a 剩余债（backlog 明确归本段）**：`internal_decl_check` 正则绕过口（修饰符不相邻/独占一行 + `MUST_PUBLIC` absent 检查）；`throw_code_unified`（THROW 混合尺寸尾部单页，补第 6 格）；`core_main_purity_io` 补 `print(`、块注释措辞；KDoc 错字「桦→塞」；`custom_paper_literals` 回显输入 spec |
| B-5 | **`:cli` 退出码**：`IllegalArgumentException`/用法错 → 2；`LayoutFailure` → 1（对齐 `nup.py` 的 `SystemExit`） |

## 3. 不改什么（out of scope）

- 不动 `:core` 的几何算法与 19 条基准（`tests/golden/**` 只读，`tools/nup.py` 只读）；
- 不动 `:app`、不引入 Android SDK、不装 `platforms;*`；`:pdfbox` 的 main 里**不许出现 `java.awt`**（`:app` 将来要直接消费同一份源码）；
- 不加 `Border`/`LabelMode`/`NUp` 三个被否掉的东西（S3 的打印作业属性）；
- 不为了让 gate 变绿而放宽任何期望/容差（基准 1e-9/1e-12 档、对拍 1e-6 档都是契约）；
- `:core` 的 public 面不再扩大（`internal_decl_check` 的 5 个入口名字一字不改）。

## 4. owned files

```
pdfbox/**                      （新模块：build.gradle.kts + src/main/kotlin/**）
cli/**
settings.gradle.kts            （只加 include(":pdfbox")）
gradle/libs.versions.toml      （只加 pdfbox 版本与 library）
core/src/main/kotlin/**        （只 B-4 的 throw 统一 + KDoc 错字，几何零改动）
core/src/test/kotlin/**        （runner：contract 第 6 格、custom paper 回显）
tools/verify.sh                （新增 S2-P1b 分支；S1-P0/S2-P0/S2-P1a 分支逐字不动）
```

`tmp/**` 随便用。`docs/**`、`tests/**`、`tools/nup.py`、`tools/gen_golden.sh`、`tools/samples/**` 只读。

## 5. 证据锚点

- `docs/implementation-plan.md §2.1`（类型/入口/失败闭集）、`§2.2`（7 条不变式）、`§3 P1b`；
- `docs/layout-spec.md §7.1`（WARN/THROW 两义）、`§9.5`（`--golden` 路径）、`§10`（引擎零覆盖清单）；
- `tools/nup.py`：`load_sources()`（`--pages`/`--reverse`/`--trim` 的语义，:110-175）、`build()`（:600 起）、`golden_argv()`；
- `tests/golden/G01.json`（`sheets[].placements[]` 的字段全集）= 对拍 schema；
- `tmp/a4doc.pdf` / `tmp/slides.pdf` / `tmp/inv.pdf` / `tmp/rot90.pdf`（`bash tools/samples/build.sh` 现生成，不许入库）；
- `tools/verify.sh` 的 `add_check/emit_result/guard_segment`（禁改）与 S2-P1a 分支（照抄上下文隔离写法）。

## 6. 机械验证（`tools/verify.sh S2-P1b`）

12 条，缺一条即未完成；名字进 `EXPECTED_S2P1B`，`gate_contract` 比对集合。

| # | 名称 | 判据（detail 必须给原文/数字） |
|---|---|---|
| 1 | `s2p1a_gate` | 子进程跑 `tools/verify.sh S2-P1a`，12 条全绿（红只记在本条） |
| 2 | `gradle_skeleton` | 沿用 S2 口径 **并加**：`:cli:compileKotlin` 必须真执行（行内无 `NO-SOURCE`）、`:pdfbox:compileKotlin` 同理；`--rerun-tasks`；日志原文进 detail |
| 3 | `pdfbox_module` | `settings.gradle.kts` 有 `:pdfbox`；`pdfbox/build.gradle.kts` 依赖 `:core` + PDFBox（版本来自 `libs.versions.toml`，不写死字符串）；`rg 'java\.awt' pdfbox/src/main` 零命中 |
| 4 | `cli_visibility_compile` | 编译级双向证明：① `:cli` 正常编译（它调 `plan()`）；② `verify.sh` 临时写 `cli/src/main/kotlin/.../InternalProbe.kt` 调 `LayoutEngine.solveSheet(...)` → 必须**编译失败**且日志含 "cannot access" 类信息 → 删探针；落盘脚本禁 `git checkout/reset/stash` |
| 5 | `plan_json_parity` | 5 组参数（见 §6.1）各跑 `nupcli --plan-json` 与 `nup.py --golden`，逐字段比 `sheets[].{widthPt,heightPt,minScale,landscape,colWPt,cellWPt,cellHPt}`、`placements[].{slot,scale,ctm[6],rect[4],fitsInCell,docIndex,pageIndex,pageRotate}`，|Δ| ≤ 1e-6；条数/顺序也必须一致 |
| 6 | `cli_pdf_output` | `pdfinfo` 页数 = `p.json` 的 `sheets` 数；每页 MediaBox = `widthPt×heightPt`（±1e-3）；每页内容流非空（≥200 B） |
| 7 | `pages_reverse_consumed` | 在 `tmp/a4doc.pdf`（6 页）上：`--pages 2,5 --reverse` 的 `--plan-json` 页序必须是 `[5,2]` 的 `docIndex/pageIndex` 序列；去掉 `--reverse` 得 `[2,5]`；总页数 6→2 |
| 8 | `rotate_normalize` | `:pdfbox` 的 `normalizeRotate`：450→90、−90→270、720→0、45→抛 `IllegalArgumentException`；`tmp/rot90.pdf` 经 loader 后 `pageRotate` 与 `nup.py --golden` 一致 |
| 9 | `cli_exit_codes` | **一律比 `:cli` 自己的 rc**（不跟 `nup.py` 比这一条）：`--paper a3`（闭集外）→ rc=2 且 stderr 不含堆栈；`--margin 200` → rc=1 且含 `no-layout`；`--one-to-one --up 4` → rc=1 且含 `one-to-one-does-not-fit`。**已知与原型分歧（已裁，H8）**：`nup.py --margin 200` rc=0 且产负 scale |
| 10 | `internal_decl_check` | 修 B-4：先定位 `\b(fun|val)\s+NAME\b` 再查该行/前一行任意修饰符；`MUST_PUBLIC` 也要求"恰好 1 个声明命中"（删入口必红）。注入格见 §6.2 |
| 11 | `core_main_purity_io` | 沿用 P1a 四类 + 补 `print(`；块注释措辞改成"按 §6 清单"；注入格见 §6.2 |
| 12 | `gate_contract` | `EXPECTED_S2P1B` 恰 12 名且与 `add_check` 实际发射集合相等（多名/缺名红）。**`skipped` 只在 S2-P1b 分支算红**（`add_skipped` 在 S1-P0/S2-P0 分支合法，那两段逐字不动），本分支不得调用 `add_skipped`，判据名进 `EXPECTED_S2P1B` 才算发射 |

### 6.1 对拍五组（全部 `bash tools/samples/build.sh` 现生成）

| 组 | 命令 | 看点 |
|---|---|---|
| C1 | `--pages 1-4 --up 4` on `a4doc` | 页序 across、slot 映射 |
| C2 | `--pages 1-4 --up 2 --trim` on `inv` | 裁白边：`rect` 原点偏移 + 71.3% 量级 |
| C3 | `--up 6 --order down` on `slides` | 自动切横 + 多行 slot |
| C4 | `--paper a5 --up 9 --margin 10 --gutter 5` | 非默认纸/边距/间距，格子公式 |
| C5 | `--one-to-one` 4 页版（`--up 4`） | 双方都失败：rc=1 + code 一致（不算 content parity） |

### 6.2 注入格（每格：先 commit → `cp` 备份 → 改 → 跑 → 记红集合原文 → `cp` 还原 + `cmp` → `git status` 空）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | `pdfbox/src/main` 加一行 `import java.awt.Color` | `{pdfbox_module}` |
| b | `--reverse` 从 loader 调用链里摘掉（保留字段） | `{pages_reverse_consumed}` |
| c | `impose()` 把 `ctm` 的 `e/f` 置 0 | `{cli_pdf_output}`（或 parity 不红—须写明哪一条先红） |
| d | `verify.sh` 的 `EXPECTED_S2P1B` 少写一个名字 | `{gate_contract}`（缺名） |
| e | `:cli` 的 `--plan-json` 少写 `ctm` 一个字段 | `{plan_json_parity}` |
| f | 给 `plan` 前加 `private inline`（不相邻修饰符，P1a 遗留绕过口） | `{internal_decl_check}` |

## 7. 宿主裁定（已定，不要重新发明）

**H8（recon B3，2026-12-06）** `--margin 200` 的行为分歧：`nup.py` rc=0 且算到负 scale（cellW<0），`:core` 按 A-3 抛 `no-layout`。
**`:core` 是对的**（静默产负格子是原型 bug，A-3 就是为此立的），判据 9 只比 `:cli` 的 rc；这条分歧写进 `decisions.md`，不进对拍表。

**H9（recon B1）** 判据条数一律是 `add_check` 实际发射数，`EXPECTED_*` 是不含 `gate_contract` 的对照集合；
文档里写 `22/22`、`24/24`、`12/12` 都是发射总数，不要拿它去和 `EXPECTED_*` 的元素数对等。

**H10（recon B2）** `:pdfbox` 是**真 Gradle 模块**、PDFBox 桌面版 **2.0.31**（2.0.x 是唯一 Android 可用的线）；
`implementation-plan.md §1.2/§2` 已由宿主同步（`2026-12-06`），brief 与正文档不再互相打架。

**H11（recon B4）** `skipped` 的合法性按分支看：旧分支合法、S2-P1b 分支零调用；`gate_contract` 只在"本分支发射集合 ≠ EXPECTED"时红。

- **H1 PDFBox 版本：`2.0.31`（2.0.x 是唯一在 Android 上可用的线）**，写进 `libs.versions.toml`；`:pdfbox` 的 main 不用 `java.awt`/`javax.imageio`。
- **H2 `--plan-json` 是诊断输出，不是产品功能**：schema 与 `tests/golden/G01.json` 同构（`sheets[].placements[]` 字段全集 + `warnings`），数值 `r6` 六位小数；只在 CLI 用，`:core` 不加公开 API。
- **H3 对拍容差 1e-6**（不是 1e-9）：基准 JSON 本身就是 `r6` 产物，容差比它细没有意义；`ctm` 的 `e/f` 也按 1e-6。
- **H4 `internal` 的编译级证明** = `:cli` 真调用 `plan()` + 探针调用 `solveSheet` 必须编译失败（§6 第 4 条）。`core_purity` 的宽松性不再借 `core_main_purity_io` 掩盖。
- **H5 `:pdfbox` 不做 Android 构建**：它是 Kotlin/JVM 模块，`:app` 将来用 source 共享（`implementation-plan §1.1` 的原意）。别加 `com.android.library`。
- **H6 THROW 混合尺寸（`[100×100mm, A4]` + `up=4` + 1:1 + THROW）必须是 `one-to-one-does-not-fit`**：把 `oneToOneFailure` 抽成共用 helper，`planGroups` 的两条抛出路径都走它；判据 9 + runner 第 6 格钉住。`cause` 保留。
- **H7 `--pages` 语法与 `nup.py` 一致**（`1-5,8,10-`），空选结果 → rc=2（"没有可用页面"是用法错，不是版面失败）。

## 8. 硬验收（逐格给命令与原文；缺一格即未完成）

1. `tools/verify.sh S2-P1b` rc=0、12 条全绿、`tmp/verify.S2-P1b.json` 在盘。
2. `S2-P1a` 12/12（= `EXPECTED_S2P1A` 11 + `gate_contract`）、`S2-P0` 22/22（= 21 + 1）、`S1-P0` 24/24（= 23 + 1）——三个数字都是 **`add_check` 实际发射总数**，`EXPECTED_*` 集合是"不含 `gate_contract` 的对照表"（recon B1 已裁，见 §7 H9）；旧分支逐字未动：给 hunk 行号区间证明。
3. 五组对拍的差异表（最大 |Δ| 与字段名），空表也要写出"0 差异"。
4. 注入 a–f 六格的红集合原文（`tmp/S2-P1b.inj/`），与期望逐格对照。
5. 一次 `nupcli --up 4 --trim` 的 `pdfinfo` 输出 + `pdftoppm` 渲图文件名（自己看一眼，不许只靠 pdffonts）。
6. `git status` 空、`git diff --stat` 列出的每个文件都在 §4 内。

## 9. 报告要求

`tmp/reports/S2-P1b.<stage>.md` ≤120 行：
`§1 本次做了什么（文件:行）`、`§2 gate 12 条各自的证据（原文/数字）`、`§3 六格注入`、`§4 对拍差异表`、
`§5 与 brief 的偏离（逐条给理由）`、`§6 未做项与下一段依赖`。别复述 brief。