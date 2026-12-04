# S2-P1c brief —— 3 张样张（`≤3` 纸，全项目第一次真打）

> 前情：S2-P1b 已让 `nupcli` 与 `nup.py` 逐字段一致（12/12，0 差异）。
> 本段唯一的事：用**我们自己的** `:cli` 打 3 张纸，纸上方向/页序/大小/无空白格正确。
> 这是整个 S2 的收尾，也是「引擎在纸面上真的对」的唯一证据。

## 0. 预授权（写死）

- **纸张：最多 3 张。** 三张样张各 1 张，**不许重打**；打坏了/打歪了/纸盒缺纸 → `contact_supervisor`（不算额度内，要宿主另裁）。
- **打印机：只允许 `203.0.113.100`（Lenovo LJ2268W），只允许经 `tools/print_ipp.sh`（不得 `-f`）**，本段之前任何阶段都禁连。
- **每张纸先渲图后送打**：`pdftoppm -r 150` 的产物必须自己看一眼（逐格非空），再进 `print_ipp.sh` 的闸门。
- **可跑**：`./gradlew`、`java`、`python3 tools/nup.py`（只做参照，不送打）、`bash tools/samples/build.sh`、`pdftoppm`/`pdfinfo`/`gs`、`timeout`、`bash tools/print_ipp.sh`、`bash tools/verify.sh`。
- **可改**：§4 owned files。`docs/**` 只读，**唯一例外**：`docs/paper-budget.md` 的表格行（打完立刻记一行，见 §6 第 5 条）。
- **要 `contact_supervisor`**：打印机不可达/缺纸/卡纸、三张里任何一张需要重打、纸上结果与渲图不符、发现必须改 out-of-scope 文件。
- **输出纪律**：报告 ≤120 行；终态回复只给结论 + 指针 + 条数（C9/C10）。

## 1. 目标（可演示的增量）

三张 A4，全部由 `nupcli`（不是 `nup.py`）生成并真打：

| 样张 | 输入（`bash tools/samples/build.sh` 现生成） | 参数 | 纸上该看到什么 |
|---|---|---|---|
| **S1 两页版** | `tmp/a4doc.pdf` 第 1–2 页 | `--pages 1-2 --up 2` | 两页上下排（或左右，按 across），页序 1→2，无空白格 |
| **S2 四页版横** | `tmp/slides.pdf` 4 页（960×540） | `--up 4` | 自动切横向，2×2，缩放≈42.7%，四格都满 |
| **S3 发票裁白边** | `tmp/inv.pdf` 第 1–4 页 | `--pages 1-4 --up 4 --trim` | 白边被裁掉（内容贴格），scale≈71.3%，四格都满 |

**每张纸同时回答四个问题**：① 方向对不对；② 页序对不对（S1 一眼可辨）；③ 大小/缩放对不对（格内是否留白边）；④ 有没有空白格（引擎/写入器崩了的第一症状）。

## 2. 范围（in scope）

| # | 内容 |
|---|---|
| C-1 | 三张样张的 PDF 用 `nupcli` 生成（`--plan-json` 一并留档），**不许**用 `nup.py -o` 生成后送去打（那就不是验我们的引擎） |
| C-2 | 送打前：`pdftoppm -r 150` 渲图 + 逐格非空检查（每格像素方差不低于阈值），结果写进报告 |
| C-3 | 真打：`tools/print_ipp.sh <pdf>`，三张各一次，过一个记一个 |
| C-4 | 打完在 `docs/paper-budget.md` 加 3 行（日期/job/样张/张数/发起人/结论），**只准动表格行** |
| C-5 | `tools/verify.sh S2-P1c` 新增第 6 个分支（§6） |

## 3. 不改什么（out of scope）

- 不动 `:core`/`:pdfbox`/`:cli` 的产品代码（生成样张只用现有 `nupcli`；发现 bug → `contact_supervisor`，不在本段顺手修）；
- 不动 `tools/verify.sh` 的 S1-P0/S2-P0/S2-P1a/S2-P1b 四个分支（逐字）；
- 不加打印属性（`Border`/`LabelMode`/双面/装订）——S3 的事；
- 不放宽 S2-P1b 的任何期望/容差；不为"纸上看起来对"去调 `--trim-inset` 之外任何参数。

## 4. owned files

```
tmp/**                          （样张 PDF / 渲图 / plan-json / 日志）
docs/paper-budget.md            （**只加 3 个表格行**，不许改预算与纪律段）
tools/verify.sh                 （只加 S2-P1c 分支）
```

## 5. 证据锚点

- `docs/layout-spec.md §8`（样张语义）与 `§2.1`（数值档）；
- `docs/implementation-plan.md §3 P1c`（验收句）与 §4.1（省纸三条纪律）；
- `tools/print_ipp.sh` 的 `gate()`（拒空白页/不可解析；`-f` 是禁用口）；
- `tmp/reports/S2-P1b.{impl,fix.1}.md` 的样张/对拍数字（S2/S3 的缩放期望从这里来：42.7% / 71.3%）；
- `tests/golden/G04.json`（slides 4 页版的 `minScale` 与 `landscape`）。

## 6. 机械验证（`tools/verify.sh S2-P1c`）

5 条 + `gate_contract` = 6 条，名字进 `EXPECTED_S2P1C`。**纸上的"对不对"人眼判定，机械只能守到送打前**——这点必须在 detail 里写明，不许假装 gate 能看纸。

| # | 名称 | 判据 |
|---|---|---|
| 1 | `s2p1b_gate` | 子进程 `tools/verify.sh S2-P1b` 12/12（红只记在本条） |
| 2 | `sample_pdfs_built` | 三张 PDF 在盘且可解析；页数 = 1；MediaBox = A4 对应方向（S2 是 841.89×595.276）；`--plan-json` 的 sheets=1、placements 数 = 2/4/4、S2 的 `minScale` 在 0.427±0.001、S3 在 0.713±0.001（用 §5 的锚点，不抄 impl 报告的小数） |
| 3 | `render_precheck` | 三张各有 `tmp/S2-P1c/*.png`（150dpi，宽度≈1240px）；逐格非空：把每格切成 cells×rows 的方块，每块像素标准差 > 8（空白格必红），detail 给每格数字 |
| 4 | `print_gate_passed` | 对三张各跑一次 `print_ipp.sh` 的**闸门段**（`bash -n` 后只跑 `gate()` 等价检查，或 `print_ipp.sh` 的 dry-run 口——不许真送打两次）；每张 detail 写 "`N 页，M 页有墨迹`"；任何一张被拒 = 红 |
| 5 | `paper_log` | `docs/paper-budget.md` 里 S2-P1c 的行数 = 3、张数合计 = 3、每行有 job 名；**>3 = 红（超预算）**；行存在但没真打（报告里的 job 状态）也要在这里对上 |
| 6 | `gate_contract` | `EXPECTED_S2P1C` 恰 5 名且与 `add_check` 发射集合相等（`skipped` 在本分支算红） |

## 7. 宿主裁定（已定）

- **H1 只打 3 张，不打"多打一张保险"。** 纸面证据的价值在"设计好的样本"，不在数量；打坏了走 `contact_supervisor`。
- **H2 送打前的 gate 不许 `-f`**：`-f` 是 2026-12-03 事故的口子，本段任何情况下不用。
- **H3 纸上的最终判定权在用户**：worker 打印 + 记录 + 报告"该看到什么"，`DoD` 里"纸上正确"一行标 `待用户目视`，不许自己判"正确"。
- **H4 S1 两页版用 `--pages 1-2`**（a4doc 是 6 页）：页序一眼可辨，且 2-up 是最容易看出"上下颠倒"的档。
- **H5 三张全部 A4 纵向送纸**（`media=iso_a4_210x297mm`，`print_ipp.sh` 默认）；S2 样张的 PDF 是横向页，打印机按 A4 纵向出纸时内容会旋转——**这本身就是 I7 要看的东西**，报告里写清实际方向。

## 8. 硬验收（缺一格即未完成）

1. `tools/verify.sh S2-P1c` rc=0、6 条全绿；`S2-P1b` 12/12、`S2-P1a` 12/12、`S2-P0` 22/22、`S1-P0` 24/24。
2. 三张样张的 `--plan-json` + 渲图文件名 + 每格像素标准差数字进报告。
3. `docs/paper-budget.md` 恰好 3 行新记录，合计 3 张。
4. 每张纸的送打日志（`N 页，M 页有墨迹`）与 job 名。
5. `git status` 空（打印后不改产品代码）；报告写"待用户目视"的四个问题逐条该看到什么。
6. 若任何一张没打成：报告写"因预算/故障跳过 + 已 contact_supervisor"，**不许**用 `nup.py` 的产物顶替（那是另一条腿）。

## 9. 报告要求

`tmp/reports/S2-P1c.<stage>.md` ≤120 行：`§1 三张样张的参数与产物`、`§2 gate 6 条证据`、`§3 每张的渲图数字（逐格标准差）与送打日志`、`§4 纸面"该看到什么"（四条问题逐条）`、`§5 与 brief 的偏离`、`§6 未做项（人眼判定）`。