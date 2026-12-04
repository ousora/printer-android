# 版面规格（layout-spec）—— N-up 拼版的可实现规格

版本：v1.0（2026-12-03，S1-P0 交付物）
上游：`docs/requirements.md` §4.2（FR-201…FR-225）、`docs/implementation-plan.md` §2.1（接口）与 §2.2（不变式）
参照实现：`tools/nup.py`（Python/pypdf 原型，**行为参照**，不是规格本体）
基准：`tests/golden/G01.json … G12.json`，由 `tools/gen_golden.sh` 生成

> 本文档的目标：**照着它能写出 Kotlin，而不需要再回头读 Python。**
> 因此凡"实现里靠枚举顺序、靠默认值、靠某个中间变量的初值"的地方，这里都写成明文规定。
> 术语一律用 `nup.py` 里已有的名字（`cell_box` / `transformed_bbox` / `place_matrix` / `solve_sheet`），
> Kotlin 侧对应名字见 §11。

---

## 0. 前置与约定

### 0.1 单位与常量

| 常量 | 值 | 说明 |
|---|---|---|
| `MM` | `72 / 25.4 = 2.834645669291339` pt/mm | 所有对外参数（margin/gutter/paper）用 **mm**，内部几何一律用 **pt** |
| A4 纵 | `595.276 × 841.890` pt | `210 × 297 mm` |
| A4 横 | `841.890 × 595.276` pt | 由纵向交换得到，不是另一个常量 |
| Letter | `612 × 792` pt | `215.9 × 279.4 mm` |

**纸名表（闭集，2026-12-04 补）**——均按**纵向**定义，横向由交换得到。本表是规范字面量：
实现里出现表外纸名即为错，表内任一数值改动即为基准变更（判据 `paper_table_literals`，见 §2.1 效力表）：

| 纸名 | 宽 pt | 高 pt | 毫米 | 备注 |
|---|---|---|---|---|
| `a4` | `595.276` | `841.890` | 210 × 297 | 基准 12 用例唯一用到的纸 |
| `a5` | `419.528` | `595.276` | 148 × 210 | |
| `a6` | `297.638` | `419.528` | 105 × 148 | |
| `b5` | `515.906` | `728.504` | 182 × 257 | **JIS** B5，不是 ISO B5（ISO B5 = 176×250） |
| `b6` | `362.268` | `515.906` | 128 × 182 | JIS B6 |
| `letter` | `612.0` | `792.0` | 215.9 × 279.4 | |
| `legal` | `612.0` | `1008.0` | 215.9 × 355.6 | |
| `executive` | `540.0` | `720.0` | 190.5 × 254 | |
| `16k` | `185 × MM` | `260 × MM` | 185 × 260 | 国产 16 开；写法必须是 `毫米 × MM` |

注意 `a4` 与 `16k` 在 `nup.py` / `LayoutModel.kt` 里**必须保持 `595.276 * MM / MM`、`185 * MM` 这种写法**
而不是直接写小数：基准的 `sheets[].widthPt/heightPt` 就是这些表达式算出来的，
换写法会在 I1 的 1e-9 档上抖位。

| `PRINTER_MAX` | `216 × 355.6` mm | 目标机上限（`requirements.md` §3.2），本规格不参与几何计算，只做输入校验。**判法（S2-P1a 裁定）**：`checkPrinterMax(wPt,hPt) = min(w,h) ≤ 216mm 且 max(w,h) ≤ 355.6mm`——方向无关，否则会拒掉引擎自己产出的每个横向 A4（297×210）。纯函数在 `:core`，由 `:cli`/`:app` 送打前调用 |

规则：**用户输入 mm → 立刻换算成 pt**，之后所有几何、比较、输出都用 pt。
不许在几何里再出现 mm，也不许用整数 pt（原型用 float，Kotlin 用 `Double`）。

### 0.2 坐标系

- **版面坐标**：原点在**版面左下角**，x 向右，**y 向上**（PDF 用户空间，不是屏幕坐标）。
- **行号 r 从上往下数**（阅读顺序），列号 c 从左往右数；`r` 不是版面 y。
  两者换算见 §2.1（`cell_box`）。
- **源页坐标**：源页内容流用的是**它自己的整页坐标**，原点由 MediaBox 的 `(left, bottom)` 给出，
  可能不是 `(0, 0)`。裁白边（`trim`）时原点变成墨迹包围盒的左下角。**这就是 I2 的由来**（§4）。

### 0.3 ctm 记法

`ctm = [a b c d e f]` 作用于**行向量** `[x y 1]`：

```
x' = a·x + c·y + e
y' = b·x + d·y + f
```

即 PDF 的 `cm` 算子顺序（先写 `a b c d e f`）。Kotlin 端对应 `AffineTransform(a, b, c, d, e, f)`
（PDFBox 的 `PDPageContentStream.transformMatrix` / Form XObject 的 `Matrix`）——**六元组顺序与 PDF 一致，不许自己换排法**。

### 0.4 合法档位

**合法档位 = {1, 2, 4, 6, 9}**（FR-219，用户确认；`NUp` 枚举只有这五个）。

- `nup.py --up` 的 choices 里还留着 `3 / 8 / 16`：**那是原型遗留能力，不是规格**，
  黄金基准**任何一条**都不使用它们（基准 v2 起这条从「G1–G12」扩到全表，见 §0.4 末），UI 也不许暴露（`docs/decisions.md` 2026-12-03 S1-P0 裁定）。
- 8/16 已移出范围；3 档不在档位表里（`requirements.md` §15.1 只给 1/2/4/6/9）。
- **非规格档位的探针价值放在合成轨，不放进入库基准**（2026-12-06 裁定，S2-P0b verify r1 的 B-2）：
  `up=3` 这类"唯一奇质数 ⇒ 整除筛最强探针"的输入，由 `layout_options_sequence` 的**合成输入**断言；
  基准 JSON 是 `golden_baseline_hash` 锚定的入库产物，把非规格输入钉进去等于让锚点为一个产品不可能的输入背书。
  同时：`:core` 的 `LayoutSpec.up` **保持 `Int` 不加 `require`**（decisions 2026-12-06 R-1）——
  定义域限制落在 `:cli` 的参数校验与 S3 的 UI 档位上，不在几何层。

### 0.5 默认参数（`LayoutSpec` 默认值，与 `nup.py` 一致）

| 参数 | 默认 | 备注 |
|---|---|---|
| `paper` | `a4` | MVP 只需 A4（FR-205b） |
| `margin` | `4.0` mm | 实测不可印区（§3.2）；允许 0（FR-205） |
| `gutter` | `0.0` mm | 独立可调、允许 0（FR-205b） |
| `trimInset` | `1.0` mm | 裁白边时每边保留的余量 |
| `order` | `across` | →↓ 先横后竖（FR-203） |
| `rotate` | `none` | **默认禁止旋转源页**（FR-202b / I4） |
| `orientation` | `auto` | 允许自动切横向纸（FR-204 / I7） |
| `allowUpscale` | `false` | 缩放封顶 100%（FR-205c / I3） |
| `oneToOne` | `false` | 1:1 贴票模式（FR-221） |
| `trim` | `false` | 裁白边（FR-205d） |
| `reverse` / `pages` | 关 / 全序 | FR-209 |
| `border` / `label` | `none` / `none` | 不进几何，也不进黄金基准（§9.4） |

### 0.6 术语

| 术语 | 定义 |
|---|---|
| **源页 `SourcePage`** | 一页输入文档的几何：MediaBox 宽高、原点 `(ox, oy)`、`/Rotate`、可选墨迹包围盒 |
| **eff 尺寸** | 应用 `/Rotate` 之后的显示尺寸：`effW = rot∈{90,270} ? rawH : rawW`，`effH = rot∈{90,270} ? rawW : rawH` |
| **版 / sheet** | 一张输出纸；`sheetW × sheetH` |
| **格 / cell** | 版面里的一个等分矩形，`cellW = (sheetW − 2·margin − (cols−1)·gutter) / cols`（高同理） |
| **slot** | **物理格号** `r·cols + c`（row-major，从左上数，`0 … cols·rows−1`）；页序另用 `pageIndex` 表（§2.1） |
| **placement** | 一个"源页→格子"的摆放决定：`slot / scale / rotateCw / rect / ctm` |
| **rect** | 源页摆放后在版面坐标下的**包围盒**（含原点偏移的效果），不是目标格子 |
| **group** | 一次求解的源页集合（最多 `up` 页），`up` = 档位（1/2/4/6/9） |

### 0.7 样本归属（黄金基准的输入从哪来）

| 输入 | 由谁生成 | 说明 |
|---|---|---|
| `tmp/slides.pdf` | `tools/samples/build.sh`（源 `tools/samples/slides.ps`） | 4 页 `960 × 540` pt（16:9），G4/G5/G6 |
| `tmp/inv.pdf` | 同上（`inv4.ps`） | 4 页 A4，票面 200×120mm 在上、其余大片空白，G8/G9/G12 |
| `tmp/a4doc.pdf` | 同上（`a4doc.ps`） | **6 页** A4 纵（MediaBox `595 × 842` pt 整数值），G1/G2/G3/G6 |
| `tmp/a4test.pdf` | 同上（`a4test.ps`） | 单页 A4，G10/G11 |
| `tmp/rot90.pdf` | **`tools/gen_golden.sh`**（用 pypdf 取 `a4doc.pdf` 前 4 页并 `set /Rotate 90`） | G7 专用；**不是 `samples/build.sh` 的产物**，`samples/build.sh` 不在 S1 的 owned files 里 |

基准输入一律现生成，不许复用 `tmp/` 里的历史 PDF（`g4.pdf`… 之类残留）——
`requirements.md` §13.2 的空白纸事故就是"拿过期文件当现状"造成的。

---

## 1. 输入模型（`:core` 的 `SourcePage`）

```kotlin
data class SourcePage(
    val docIndex: Int, val pageIndex: Int,
    val widthPt: Double, val heightPt: Double,   // MediaBox 宽高
    val originXpt: Double, val originYpt: Double,// MediaBox 的 (left, bottom)；裁白边后 = 墨迹盒左下
    val rotate: Int,                             // /Rotate：0/90/180/270（顺时针）
    val inkRect: RectPt?,                        // 墨迹包围盒；null = 不裁
)
```

读取规则（对应 `nup.py: load_sources`）：

1. `rawW/rawH = MediaBox.width/height`，`ox/oy = MediaBox.left/bottom`。
2. `pageRot = (/Rotate 或 0) % 360`。**只读数值，不许假设阅读器会帮忙转**。
3. `trim = true` 时用墨迹包围盒替换摆放矩形（GS `bbox` 设备 / PDFBox 侧的等价测量）：
   - 取 `(bx0, by0, bx1, by1)`；
   - `ox = bx0 − trimInset`，`oy = by0 − trimInset`，`rawW = (bx1−bx0) + 2·trimInset`，`rawH = (by1−by0) + 2·trimInset`；
   - **越界保护**：墨迹盒必须满足 `bx1 > bx0`、`by1 > by0`、且不超出 MediaBox 太多（原型用 ±2pt 容差）；
     否则**退回 MediaBox**（不裁），不许产出飞出页面的摆放。S2-P1a 起这条逻辑住在 `:core` 纯函数
     `resolveSourceRect(media, ink?, insetPt): RectPt?`（`null` = 退回 MediaBox），由 loader 发 `trim-inactive`。
4. `docIndex` 按命令行/选择顺序从 0 递增；`pageIndex` 是**源文件里的 0-based 页号**（不是输出页号）。
5. `pages` 选择串（`1-5,8,10-`）**只在单文件时生效**（多文件时按文件顺序连排，FR-105）。
6. **没有可用页面 = 输入错误**：选空、文件无页、`--pages` 越界等情形必须**报错退出，绝不产出空白 PDF**
   （原型：`nup.py: build()` / `golden_build()` 的 `SystemExit("没有可用页面")`）。失败路径的 code 由 S2 在 §7.2 表里登记。
7. **加密 PDF 不支持**（`requirements.md` FR-106 = C）：读到加密输入就失败并说明原因，不许静默产出几何错的摆放。
8. **纸张上限存在**：目标机 LJ2268W 的 media-supported 与自定义上限（原型 `PRINTER_MAX = 216×355.6mm`，`requirements.md` §3.2）
   是输入约束的边界；校验规则已定（S2-P1a，§0.1 的 `checkPrinterMax`）：**按输出页几何、方向无关比较，
   由 `:cli`/`:app` 送打前调用，引擎几何不消费**。FR-508 的“超出则自动缩放或明确报错”由 UI/CLI 决定。

---

## 2. 分组、页序与格子几何

### 2.1 slot 映射（`grid_positions` + `cell_box`）

两个不同的序号，**不许混**（2026-12-03 裁定的核心）：

| 名字 | 定义 | 用在哪 |
|---|---|---|
| **页序序号 `i`** | 页在组内的位置 `0 … group−1`（即 `indexInGroup`） | 只做 `grid_positions` 的入参；基准里用 `pageIndex` 溯源 |
| **物理格号 `slot`** | `slot = r·cols + c`（row-major，从左上数） | **黄金 JSON 的 `cells[].slot` 与 `placements[].slot` 一律是这个** |

`grid_positions(cols, rows, order)` 返回**第 `i` 页要占的格子** `(c, r)`，`r` 从**顶部**数：

| order | 公式 | 直觉 |
|---|---|---|
| `across`（默认） | `c = i % cols`，`r = i / cols`（整除） | →↓ 先横后竖 |
| `down` | `c = i / rows`，`r = i % rows` | ↓→ 先竖后横 |

于是页序 → 格号：

```
across：slot(i) = i                       // r·cols + c = (i/cols)·cols + (i%cols)
down  ：slot(i) = (i % rows)·cols + (i / rows)
```

2×2 的具体值（G1 与 G2 的断言就是这张表）：

| order | 页 `i = 0,1,2,3` 落在的格号 | 按格号升序读到的页序 |
|---|---|---|
| `across` | `[0,1,2,3]` | `[0,1,2,3]` |
| `down` | `[0,2,1,3]` | `[0,2,1,3]` |

**为什么基准必须导出格号而不是页序序号**：页序序号恒等于 `0 … up−1`、与 `order` 无关，
那样的 `slot` 是个装饰字段——I6 的 `down` 分支在字段层零覆盖，Kotlin 把公式写错也能对基准全绿。

**退化情形**：`rows = 1` 或 `cols = 1` 时两种 order 给出同一组 `(c, r)`（公式的退化性质，不是 bug）。
因此单行/单列档位（含 `--up 2` 的 2×1、`--up 1` 的 1×1）**不得用来测页序**；
基准里负责测 order 的是 G1（2×1 的 across，只作 G2 的对照组）与 G2（2×2 的 down）。

格子矩形（版面坐标，原点左下、y 向上）。用格号表达时 `c = slot % cols`、`r = ⌊slot / cols⌋`：

```
cellW = (sheetW − 2·margin − (cols − 1)·gutter) / cols
cellH = (sheetH − 2·margin − (rows − 1)·gutter) / rows
x = margin + (slot % cols) · (cellW + gutter)
y = sheetH − margin − (⌊slot / cols⌋ + 1) · cellH      // 第 0 行在顶部
```

**这条公式本身是判据**：`verify.sh` 的 `rect_slot_formula` 对每个 `cell` 与每个 `placement.cell`
都重算上面两式（要求 `cells[k].slot == k`、`placement.cell.slot == placement.slot`），容差 **`1e-5`**；
它防的是“`slot` 与 `x/y` 各自错、但互相自洽”——只有 `order_case` 是不够的。

**两个容差各管一件事，别混**（review P2-4）：

| 容差 | 用在哪 | 为什么是这个值 |
|---|---|---|
| `1e-5` | `rect_slot_formula`（`verify.sh` 的 `TOL`）的 **slot ↔ 几何一致性**：重算 `cellW/cellH/x/y` | 基准里的坐标只量化到 6 位小数（`r6`，单值误差 ≤ `5e-7`），而 `x` 要按 `slot % cols` 累加 `cols` 次 `(cellW + gutter)`，误差会凑起来；给 1e-5 是为了不把“量化 + 累加”本身报成 bug |
| `1e-6` | §8 / §11 的 **数值比对**：Kotlin 产出的 `scale` / `ctm[0..3]` 与基准 JSON 里的值 | 基准本身只有 6 位小数，再细就没有可比精度 |
| `5e-6` | `placement.rect.*`、`effWidthPt/effHeightPt`、`src*Pt` | 单步算术 + `r6` 量化；实测最大 `4.14e-6`（G02） |
| **`1e-4`** | **`ctm[4]/ctm[5]`（I2 的原点偏移）** | 2026-12-04 裁定：ctm 是**全精度算完才 round**，而可用于重放的 cell 几何已被 `r6` 量化，round-trip 必然带进 `scale × 5e-7 × (1 + srcOrigin/rectW)` 量级的误差，实测最大 **`2.07e-4` pt ≈ 0.007 mm**，故 **1e-6 对 e/f 不可执行**。放宽必须配两条硬断言补偿：`srcOrigin` 置零 ⇒ `e/f` 必须变化；`ctm` 作用在 `(ox,oy)` 的点必须落在该 cell 矩形内 |
| 负零 | `-0.0` 按**数值相等**比，不许因符号报红 | 基准里 `-0.0` 出现 4 次（`G08`），而 JVM `Math.cos(π/2)` 给 `+6.12e-17` → r6 后是 `+0.0`，逐字节比必假红 |

参考值（`margin = 4mm`、`gutter = 0`、A4）：

| 档位×排法 | sheet (pt) | cell (pt) | cell (mm) | slot0 的 `(x, y)` |
|---|---|---|---|---|
| 1 → 1×1 纵 | 595.276×841.890 | 572.599×819.213 | 202.0×289.0 | (11.339, 11.339) |
| 2 → 2×1 横 | 841.890×595.276 | 409.606×572.599 | 144.5×202.0 | (11.339, 11.339) |
| 4 → 2×2 纵 | 595.276×841.890 | 286.299×409.606 | 101.0×144.5 | (11.339, 420.945) |
| 4 → 2×2 横 | 841.890×595.276 | 409.606×286.299 | 144.5×101.0 | (11.339, 297.638) |
| 6 → 2×3 横 | 841.890×595.276 | 409.606×190.866 | 144.5×67.33 | (11.339, 393.071) |
| 6 → 3×2 横 | 841.890×595.276 | 273.071×286.299 | 96.33×101.0 | (11.339, 297.638) |
| 9 → 3×3 纵 | 595.276×841.890 | 190.866×273.071 | 67.33×96.33 | (11.339, 557.480) |

（`4mm = 11.3386pt`。）

### 2.2 分组（决定"有几版"）

`group(i) = pages[i·up … (i+1)·up)`，最后一组可以不满 `up`。

- **末版不回填、不重排**（I6）：不许把后面的页提前来填满末版，也不许为"更好看"改变页序。
- **每组独立求解**（见 §3.5）：不同组之间不共享缩放比例。
- `oneToOne = true` 时分组改成**贪心装填**：从空 buf 开始，逐个试"加上这页还能 1:1 塞下吗"，
  不能则封箱、以该页开新箱。
  实现入口是 `nup.py: plan_groups()`（不是 `build()` 里的片段；`build()` 与 `golden_build()` 共用它）。
  它的 `warnings=` 参数就是两条路径的分岔：`warnings=None`（CLI）单页也塞不下时**抛 `SystemExit`**；
  `warnings=list`（仅 `--golden`）**不抛**，让该页独占一组、由 `solve_sheet_for_golden()` 记 warning（§9.5）。

---

## 3. 求解器（`solve_sheet`）

### 3.1 候选版面枚举（`layout_options`）

```
// 强制方向＝直接选定纸张尺寸，不是「先给纵向再过滤」（那样会让 LANDSCAPE 候选恒空）
if orientation == PORTRAIT:  sizes = [ (paperW, paperH) ]
if orientation == LANDSCAPE: sizes = [ (paperH, paperW) ]
if orientation == AUTO:      sizes = [ (paperW, paperH), (paperH, paperW) ]   // 纵向块整体在前
if sizes 中有两个尺寸相等（正方形纸）: 去重 ⇒ 序列长度 1
for (sheetW, sheetH) in sizes:
    for cols in 1..up:                       // 升序
        if up % cols != 0: continue          // 只允许整除，rows = up / cols
        candidates += (cols, up / cols, sheetW, sheetH)
```

> **2026-12-04 修正（verify r1 的 BL-7，原伪码是错的）**：本节旧版写
> `sizes = orientation == AUTO ? [两个] : [纵向那一个]`，同时又用
> `if orientation == LANDSCAPE and sheetH > sheetW: continue` 过滤。`paperW/paperH` 永远是
> **纵向定义**，于是强制 `landscape` 时第二个 `continue` 把所有候选滤光 → 候选集恒空 →
> 必然 `NoLayoutException`。`tools/nup.py` 同样坏（`--up 4 --orientation landscape` 实测报
> 「无法为 4 页找到可用版面」rc=1，而 `--orientation portrait` rc=0）。因为入库 19 条基准的
> `orientation` **全是 `auto`**，这个缺陷在端到端基准上完全不可见 —— 判据
> `orientation_forced_literals` 就是为它加的。修正后语义：**强制方向选定尺寸，不再过滤**；
> `auto` 的枚举序列不变 ⇒ 基准逐字节不变（这一条是 fix 轮的硬验收项）。

**枚举顺序是规范的一部分**：目标函数取严格 `>`，所以**并列时先出现者胜出**。
Kotlin 端若把横向排在前面、或 cols 降序枚举，或在并列时用 `>=` 取后者，就会在并列情形选到
另一个版面。**但这一点在 12 个端到端基准上不可判定**（impl 负例 ⑥：改成先横后纵 12 全绿），
所以由 `layout_options_sequence` 与 `tie_prefers_first_candidate` 两条**单元断言**锁住，
效力标「锁引擎行为」而**不是**「锁基准语义」。正方形去重那条用合成 `612 × 612` 输入断言。

> 实现结构（BL-7 修正后，写断言时必须知道）：`layoutOptions(up, paper, orientation)`
> **就是方向的唯一决策点**——它按 `orientation` 选定纸张尺寸集合（`auto` 给纵∪横去重、
> `portrait`/`landscape` 只给单值），**`solveSheet()` 的候选循环里不再做任何方向过滤**。
> 修前的写法是「候选全枚举、在 `solveSheet` 里过滤」，那份描述已于 2026-12-04 作废；
> 照它写出的移植会让 `orientation=landscape` 永远抛 `NoLayoutException`（就是 BL-7）。
> 三处同步：`LayoutEngine.kt:52` / `nup.py:197` / `nupgeom.py:117`；判据
> `orientation_forced_literals` 与 `layout_options_sequence`。

### 3.2 每页的候选缩放与旋转

对组内第 `i` 页（`i < cols·rows`）：

```
extras = allowRotateToFill ? [0, 90, 180, 270] : [0]     // FR-208，默认只 0
for extra in extras:
    rot   = (page.rotate + extra) % 360
    ew,eh = (extra in {0,180}) ? (effW, effH) : (effH, effW)
    cand  = min(cellW / ew, cellH / eh)
    if oneToOne:
        if ew <= cellW and eh <= cellH: cand = 1.0        // 1:1 只在真塞得下时成立
        else: continue                                     // 不缩放、不换格
    cand  = min(cand, cap)                                 // I3：cap = allowUpscale ? ∞ : 1.0
    取 cand 最大的那个 extra
```

若某页没有任何候选 → 该候选版面整体作废（换下一个候选版面）。

**评分阶段与产出阶段的 extras 集合必须一致**（原型评分用 `[0,90,270]`、产出用 `[0,90,180,270]`；
`extra = 180` 不改变 `ew/eh`，所以结果相同。Kotlin 端统一用 `[0,90,180,270]` 即可，别在这里造出差异）。

### 3.3 目标函数（I4 的数学形式）

```
key(candidate) = max over pages? NO —— 是 min(scales_of_pages)
选择：使 key 最大的候选；并列取枚举中先出现者
```

即"**让同版里最小的那个缩放尽可能大**"——保证同版字号一致，且**方向保真优先**
（因为默认 `extras = [0]`，不许靠旋转把宽页塞进窄格来骗取更大缩放）。

反例（已实测）：纯最大化缩放会把 16:9 幻灯片全部竖过来塞进 3 列窄格 → 不可读（FR-222）。

### 3.4 求解器伪码（与 `nup.py: solve_sheet` 一一对应）

```python
def solve_sheet(group, up, paper, margin, gutter, order, allowRotate,
                oneToOne, orientation, allowUpscale=False):
    cap = inf if allowUpscale else 1.0
    best = None                                  # (key, cols, rows, sheetW, sheetH)
    for (cols, rows, sheetW, sheetH) in layout_options(up, paper, orientation):
        # §3.1：方向在这里定（BL-7 修正后 solveSheet 不再过滤）
        scales = []
        for i, page in enumerate(group):
            if i >= cols * rows: break
            cell = cell_box(cols, rows, i, order, sheetW, sheetH, margin, gutter)
            s = max_scale_for_page(page, cell, extras, oneToOne, cap)   # §3.2
            if s is None: scales = []; break
            scales.append(s)
        if not scales: continue
        key = min(scales)
        if best is None or key > best[0]: best = (key, cols, rows, sheetW, sheetH)
    if best is None: raise NoLayout             # 原型：SystemExit；Kotlin：Plan 失败 + Warning
    # 用选中的 (cols, rows, sheetW, sheetH) 逐页摆放（§4）
```

### 3.5 一版一组：每版独立求解（**已裁定，G6 的判据**）

`nup.py` 的 `build()` / `golden_build()` 先调 `plan_groups()` 按 §2.2 切片，再**对每组单独调用** `solve_sheet`。
因此同一个任务里不同版的缩放可以不同（实测混排任务三版 = 48.1% / 34.0% / 42.7%，见 G6）。

- **这是基准描述的行为**：Kotlin 端必须同样"逐版独立求解"，不许把整任务统一成一个比例。
- `FR-207` 的"可切换统一缩放比例（保证同任务字号一致）"是 **S 级可选功能**，本规格只作**目标行为声明**：
  若实现，需要一个新开关（例如 `unifyScaleAcrossSheets: Boolean = false`）并**新增 G6b 基准**；
  在实现之前**不生成该基准**（无实现即无基准）。

---

## 4. ctm 四步合成（I2 的公式，硬性检查项）

选中版面后，对每页：

```python
# 1) 先以"零平移"求变换后的包围盒（这一步必须带上源矩形原点 ox/oy）
(bx, by, bw, bh) = transformed_bbox(rawW, rawH, ox, oy, rotCw, scale)

# 2) 在格子里居中
tx = cellX + (cellW − bw) / 2 − bx
ty = cellY + (cellH − bh) / 2 − by

# 3) 组装六元组（缩放 + 顺时针旋转 + 平移）
theta = radians(−rotCw)          # PDF y 轴向上：顺时针 = 负角
a = scale · cos(theta)
b = scale · sin(theta)
c = −scale · sin(theta)
d = scale · cos(theta)
ctm = (a, b, c, d, tx, ty)
```

`transformed_bbox` 的定义：把源矩形四个角
`(ox, oy) (ox+rawW, oy) (ox, oy+rawH) (ox+rawW, oy+rawH)`
只经过**缩放与旋转**（`e = f = 0`）变换，再取轴对齐包围盒
（`min x, min y, maxx−minx, maxy−miny`）。

### 为什么写成四步

`ctm` 必须一次性表达 **平移(−ox, −oy) → 缩放 → 旋转 → 平移到格** 四步。
上面式子里"平移(−ox,−oy)"没有显式出现，是因为它被 `transformed_bbox` 与 `tx/ty` 的 `−bx/−by` 吸收了。
展开后等价于：

```
tx = cellX + (cellW − bw)/2 − (变换后的 ox 位置)
```

**硬性检查项（必须写成单测断言）**：

> 若把 `transformed_bbox` 写成"只传宽高、不传原点"（即 `ox = oy = 0`），
> 当 `trim` 让 `ox/oy ≠ 0` 时，`tx/ty` 会算错，内容整体飞出页面 ——
> 纸面上就是**带边框的空白格**（2026-12-03 job 5 事故族，`requirements.md` §13.1 第 4 条）。

因此 `:core` 的单测必须断言：`ctm.e` 与 `ctm.f` 随 `ox/oy` 变化而变化，
且 `ctm` 作用在 `(ox, oy)` 上得到的点落在格子矩形内（G8/G9/G10 的基准里有 `srcOriginX/Y` 就是为了能断言这条）。

### 数值样例（G8：发票 + trim + 4 页版）

`tmp/inv.pdf` 裁白边后源页 `574.669 × 347.669` pt（gs bbox `13 424 582 766` ⇒ 墨迹 `569 × 342`，再加 `--trim-inset 1` 每边 2.834646 pt）、原点非零，
`cell = 409.606 × 286.299`，`scale = 0.713…`。基准 JSON `tests/golden/G08.json` 里
每页的 `srcOriginXpt/srcOriginYpt`、`ctm[4]/ctm[5]`、`rect` 三者必须自洽：
`rect` = `ctm` 作用在源矩形四角得到的包围盒。**这条也是 S2 的必检项**（比数值不比像素）。

---

## 5. `/Rotate` 的处理（I5）

```
rotCw = (page.rotate + extra) % 360          // extra 来自 §3.2 的 extras
```

- `rotate = none`（默认）→ `extra ∈ {0}`；`rotate = auto` → `extra ∈ {0, 90, 180, 270}`。
- **pypdf 与 PDFBox 都不会在把页当 Form XObject 合并时自动应用 `/Rotate`。**
  `/Rotate` 在 XObject 层面无效，必须**手动乘进矩阵**，否则横版内容打歪（实测 FR-206 通过）。
- 顺时针 90° 在 PDF 坐标系里是**负角**（§4 的 `theta = −rotCw`）。
  摆放后的视觉效果必须与 PDF 阅读器一致：几何转横向、内容**顺时针**转（`requirements.md` §13.1 第 5 条）。
- `effW/effH`（§0.6）已经把 `page.rotate` 折进去了；求解器比较格子时用 eff 尺寸，
  而 `transformed_bbox` 用的是 **raw 尺寸 + rotCw**。这两处不许混用——混用会把 `rect` 算成旋转前的。

---

## 6. 七条不变式（每条都必须是可断言的形式）

### I1 输出页尺寸严格等于目标纸张

`sheetW × sheetH` 必须等于所选纸张（A4 纵 `595.276×841.890`，A4 横 `841.890×595.276`）。
**不许**用"源页尺寸 + 边距"凑版面（原型 v1 打歪的根因）。
断言：`|sheetW − expectedW| < 1e-9 and |sheetH − expectedH| < 1e-9`，且 `landscape == (sheetW > sheetH)`。

### I2 ctm 含源矩形原点偏移（四步合成）

见 §4。断言：`ctm.e/ctm.f` 与 `ox/oy` 相关；把 `ox/oy` 置零必须让某条测试变红。

### I3 缩放封顶 100%

`scale ≤ 1.0`，除非 `allowUpscale = true`。
`cap = allowUpscale ? +∞ : 1.0`，且 `cap` 在**每个候选**上都应用（不是只在最后裁剪）。
背景：裁白边后格子比内容大时曾冲到 **240.5%**（`requirements.md` §13.1 第 3 条）——无限放大是 bug。
断言：`allowUpscale == false ⇒ ∀ placement: scale ≤ 1.0`，且 G10 的 `scale == 1.0` **恰好**成立。

### I4 方向保真 > 缩放最大化

默认 `extras = {0}`（`rotate = none`）。求解器目标 `max min(scales)` 只在**不旋转**的候选之间比较。
断言：G4 的幻灯片保持横向（`rotateCw == 0`）且 `sheet` 为横向，scale = 42.7%（不是"竖过来"的更大值）。

### I5 `/Rotate` 必须手动乘进矩阵

见 §5。断言：G7 的 `rotateCw ≠ 0`（源页 `/Rotate 90` 被写进 ctm），且 `ctm` 的旋转分量与
`rotateCw`、`scale` 一致（`a == scale·cos(−θ)` 等）。

### I6 页序映射与末版

`slot = f(indexInGroup, cols, rows, order) = r·cols + c`（§2.1 的**物理格号**）。**末版不回填、不重排**。

**读取序列只有一种拼法**（S2 照这句写，别自己发明；review P1-3）：
**每版内**按 `slot` 升序读 `placements[].pageIndex`，**版间**按 `sheetIndex` 升序拼接，`pageIndex` 是 **0-based**。

反例（这就是那个坑）：G1 是 `--up 2` 的两版（每版 `2×1` 横，格号各自是 0/1）。若把两版**混在一起**按 `slot` 排（稳定排序），
得到的是 `[0,2,1,3]` —— 恰好与 G2 的正确值同名：两条断言互相抵消，`order_case` 看起来还在跑、其实已经测不到 `order`。
正确值 `[0,1,2,3]` 只能由“每版内排序、再按版拼接”得到（`verify.sh: slot_page_seq()` 就是这么写的）。

断言（S1 已由 `verify.sh` 机械执行，**每条都在两条轨上各跑一次**；下表逐条标注效力类型——
不是“部分执行”，也不是“计划中”。S2 在 `:core` 单测里按这张表复用，不许照抄笼统话）：

| 判据（断言内容） | 入库轨 `tests/golden/`（判据名裸，brief §6 契约名） | 重生成轨 `tmp/golden.regen/`（判据名加 `@regen`，由当前 `nup.py` 当场生成） | 基准层守卫 |
|---|---|---|---|
| `order_case`：每版内按格号升序读 `placements[].pageIndex`、再按 `sheetIndex` 拼接 → G1 = `[0,1,2,3]`、G2 = `[0,2,1,3]`，且两者必须不同 | **锁基准语义**（S2 的 Kotlin 必须复现这份 slot→页序映射） | **锁引擎行为**（原型今天的页序映射仍是这两个序列，不是上一轮磁盘遗留物的回声） | `golden_baseline_hash`：**锁基准未被编辑** |
| `rect_slot_formula`：每个 `cells[k]` 与每个 `placement.cell` 的 `(x, y, w, h)` 满足 §2.1 的格号公式 | **锁基准语义** | **锁引擎行为** | 同上：`golden_baseline_hash` |
| `last_sheet_no_backfill`（G3）：第二版**只有 1 个** placement、其 `slot == 0`、`pageIndex == 4`（0-based），其余 3 格为空；各版 `pageIndex` 互不相交、并集 = `0..4`（不许从别的版借页、不许回填） | **锁基准语义** | **锁引擎行为** | 同上：`golden_baseline_hash` |

为什么必须分两轨（2026-12-04 裁定，`tmp/reports/S1-P0.verify.2.md` §2）：只读入库文件的判据是**基准快照的一致性
检查**，不是**引擎的行为检查**——引擎回归要等下一轮重生成才能落到它们身上（红是“借来的”），而脏基准能被重生成洗成
自证一致。两轨跑完后由 `golden_semantic_dual_track` 归因：红只在 `@regen` 轨 = 当前引擎行为变了而基准未动；
红只在裸名轨 = 基准被编辑或与引擎不一致；两轨同红 = 基准与引擎一起坏。
**「锁引擎行为」这一轨今天锁的是原型 `nup.py`**（Kotlin 引擎还不存在）：S2 复用这张表时不许把它读成“Kotlin 已被这些判据锁住”，
那是 S2 自己要用 `:core` 单测重建的东西（§11）。

### I7 4/6 页版在 `orientation = AUTO` 时自动切横向纸

A4 纵 2×2 的格子只给 29.8%（幻灯片），横向 2×2 给 42.7%——可读与不可读的差别（§3.6）。
断言：G4/G5 的 `landscape == true`（`widthPt > heightPt`），且 `orientation == AUTO` 时未显式要求横向。

---

## 7. 缩放上限、1:1 模式与告警语义

### 7.1 `oneToOne`（FR-221）

1:1 = 源页按真实 mm 摆放（`scale` 恒 1.0）。塞不下时**不许静默缩放**。

**规格目标行为**：返回 warning（指出哪页放不下），不产出 `scale ≠ 1.0` 的 placement。

**事实说明（硬要求，别读成"原型已经这样"）**：
> **`nup.py` CLI 在 1:1 放不下时仍抛错退出（`SystemExit`，exit=1、无产物），这是原型现状，不是规格目标；
> 规格目标是返回 warning。** 另有一条已实打验证的原型分支：多页贪心分组时会给已装下的页封箱、
> 并对单页也塞不下的情况直接报错（`solve_sheet()` 内部还留着"已改为缩放"的回退，实际到不了）。
> 黄金基准 `G11.json` 走的是 `--golden` 专用告警分支（§9.5），CLI 默认路径行为未改。

**实现形态（S2-P1a 定）**：`OneToOnePolicy.WARN` = 上述规格目标（`scale` 恒 1.0 + warning，`:core` 默认）；
`THROW` = 原型 CLI 语义（1:1 真塞不下时抛 `one-to-one-does-not-fit`，`:cli` 显式选用以对齐 `nup.py` 的 exit 1）。
G11 把 WARN 的 `scale` 钉在 1.0 ⇒ **WARN 那一半与基准共锁**（注入 ③ 实测 `{s2p0_gate, one_to_one_policy_split}`）。
`THROW` 的 code 分类：关掉 1:1 能重解出候选 ⇒ `one-to-one-does-not-fit`；结构性无版面 ⇒ `no-layout`（都带 `cause`）。
**已知缺口（记 P1b）**：混合尺寸时尾部单页走 `solveSheet`，同一用户可见条件报成 `no-layout`。

### 7.2 Warning 的最小契约（S1 定，S2 起可用）

`warnings` 是数组；每条至少：

```json
{ "code": "one-to-one-does-not-fit",
  "severity": "warning",
  "docIndex": 0, "pageIndex": 0,
  "srcLabel": "a4test.pdf p1",
  "message": "1:1 放不下：a4test.pdf p1 209.9x297.0mm（格 144.5x202.0mm），未缩放" }
```

（文案里的 `209.9x297.0mm` 就是 `tests/golden/G11.json` 里的实测值：`a4test.pdf` 裁白边后的墨迹盒 +
`trimInset = 1mm`，不是 A4 名义尺寸 `210.0x297.0`。新写文案时以基准 JSON 为准，不要拿纸名凑数。）

| code | 触发条件 | UI 含义 |
|---|---|---|
| `one-to-one-does-not-fit` | `oneToOne` 且页的 eff 尺寸大于格子 | "塞不进"，让用户换档位（FR-221） |
| `no-layout` | 候选版面全灭（原型 `SystemExit`） | 任务失败，给换档建议 |
| `unknown-paper` | `Paper.Named` 的名字不在 §0.1 闭集里 | 参数/UI 传错；直接报错，不猜默认纸 |
| `trim-inactive` | 墨迹盒越界/退化，退回 MediaBox | 告诉用户"这页没裁到"（§1.3 的越界保护） |

`severity` 只有 `warning` / `error`；文案是人话（UI 直接显示，FR-221/失败路径要求"不静默"）。
新增 code 要在这张表里登记，不许散落字符串。
**抛错形态（S2-P1a 起）**：`LayoutFailure(code, message, cause?)`，`code` 取本表闭集；
`oneToOnePolicy = THROW` 时用 `one-to-one-does-not-fit`，未知输入尺寸/`rotate` 不是 0/90/180/270 属调用方 bug →
`IllegalArgumentException`（快炸，不放宽成 warning）。

---

## 8. 黄金用例 G1–G19

约定：每个用例对应 `tests/golden/Gxx.json`（§9）。"实测期望"是 **2026-12-03 用现生成样本重跑得到的值**，
不是从文档推导的。基准 **v3** 起共 **19 条**，清单唯一权威是 `tests/golden/manifest.txt`（派生自 `tools/gen_golden.sh` 的 `^gen ` 行）。S2 的比对是

### G1 — 4 页 A4 纵，2 页版（页序 across）

- 输入：`tmp/a4doc.pdf --pages 1-4 --up 2`
- 断言重点：**cell 尺寸** + 页序 `across`（I6/I1）
- 实测期望：2 版；每版 `2列×1行`、`landscape = true`、`841.890×595.276` pt、cell `409.606×572.599` pt、
  `scale = 0.680`（68.0%，§15.1 A4/2 档）；每版 `cells[].slot = [0,1]`，slot 0/1 的 `pageIndex = 0/1`（版2 是 2/3）
  → 按格号升序读 `pageIndex` 得 `[0,1,2,3]`

### G2 — 4 页 A4 纵，**4 页版** + `order = down`

- 输入：`tmp/a4doc.pdf --pages 1-4 --up 4 --order down`
- 背景：原表写的是"同 G1（2 页版）+ down"，但 `rows = 1` 时 `across` 与 `down` 给出**完全相同**的 `(c, r)`
  → 断言不存在（2026-12-03 裁定改为 4 页版；`implementation-plan.md` §3 的 G2 行已回填该偏离）
- 断言重点：slot 映射与 G1 **不同**（`down` 时 `c = i / rows`、`r = i % rows`，列主序 → 格号 `slot = r·cols + c`）
- 实测期望：1 版 `2×2 纵`（`595.276×841.890`）、cell `286.299×409.606`、`scale = 0.481`；
  页 `i = 0,1,2,3` 分别落在格号 **`[0,2,1,3]`**（格号 1 = 右上、格号 2 = 左下），
  即**按格号升序读 `pageIndex` = `[0,2,1,3]`**（1-based 页号 `[1,3,2,4]`），而 G1 是 `[0,1,2,3]`
  （`verify.sh` 的 `order_case` 直读 `slot` 断言这两个序列，并要求它们不同）

### G3 — 5 页 4 页版（末版不回填、不重排）

- 输入：`tmp/a4doc.pdf --pages 1-5 --up 4`
- 断言重点：I6 末版行为
- 实测期望：2 版；版1 `2×2 纵` 摆放 4/4、版2 `2×2 纵` 摆放 **1/4**，`scale` 两版都是 `0.481`；
  版2 唯一 placement 的 `slot = 0`、`pageIndex = 4`
  → `verify.sh` 的 `last_sheet_no_backfill` 判据就是这三件事（末版恰好 1 个 placement、其余 3 格空、各版 `pageIndex` 无交集且并集 = `0..4`）

### G4 — 16:9 幻灯片 960×540，4 页版（I7 + I4）

- 输入：`tmp/slides.pdf --up 4`
- 断言重点：**自动切横向纸**、幻灯片不许被转成竖条
- 实测期望：1 版，`2×2`、`landscape = true`、`scale = 0.427`（**42.7%**）、全部 `rotateCw = 0`

### G5 — 同 G4，6 页版

- 输入：`tmp/slides.pdf --up 6`
- 断言重点：候选枚举选中 `2×3 横`（不是 `3×2 横`）
- 实测期望：1 版，`2列×3行`、`landscape = true`、`scale = 0.353`（**35.3%**）、摆放 **4/6**（只有 4 页源）

### G6 — 混合尺寸（A4 + 幻灯片），**每版独立求解**

- 输入：`tmp/a4doc.pdf tmp/slides.pdf --up 4`（6 + 4 = 10 页 → 3 版）
- 断言重点（**2026-12-03 裁定后的判据**）：
  1. **不裁剪**：每个 placement 的 `rect` 落在它的 cell 内（`fitsInCell = true`）；
  2. **每版 `scale ≤ 各格上限`**：每个 placement 的 `scale ≤ min(cellW/ew, cellH/eh)` 且 ≤ 1.0（I3）；
  3. **允许版间比例不同**：三版的 `minScale` 不必相等（实测就不等）。
- 实测期望：3 版 = `48.1%`（A4 p1–4，2×2 纵）/ `34.0%`（A4 p5–6 + slides p1–2 混版，2×2 横）/ `42.7%`（slides p3–4，2×2 横）
- 不是基准的部分：FR-207 的"统一缩放比例"（S 级可切换）只在 §3.5 作目标行为声明，**没有 G6 黄金值**；
  真实现时补 `G6b`。

### G7 — 含 `/Rotate 90` 的页（I5）

- 输入：`tmp/rot90.pdf --up 4 --orientation auto`（`rot90.pdf` 由 `gen_golden.sh` 生成：A4 纵页 + `/Rotate 90`，4 页）
- 断言重点：`/Rotate` 被手动乘进矩阵，且**几何转横向、内容顺时针**
- 实测期望：1 版，`2×2`、`landscape = true`（`841.890×595.276`）、`scale = 0.481`（48.1%）、
  所有 placement 的 `rotateCw = 90`、`pageRotate = 90`
- 注：早先用 `--up 2` 得到的是**纵向**版（68.0%），不满足"且 sheet 为横向"的判据 → 参数已改为 `--up 4`（裁定记录见 `docs/decisions.md`）

### G8 — 发票 + `--trim`（I2 的原点偏移）

- 输入：`tmp/inv.pdf --up 4 --trim`
- 断言重点：`ctm` 含源矩形原点偏移；`srcOriginXpt/srcOriginYpt` 非 0
- 实测期望：1 版，`2×2 横`、`scale = 0.713`（**71.3%**）；裁白边收益 48.1% → 71.3%（§13.1 第 2 条）

### G9 — 发票 + `--trim` + 2 页版（I3 不越 100%）

- 输入：`tmp/inv.pdf --up 2 --trim`
- 断言重点：`scale` 逼近但不超过 1.0
- 实测期望：2 版，各 `1列×2行`、`landscape = false`、`scale = 0.996`（**99.6%**，≈原尺寸）

### G10 — 内容小于格子且未开 `--allow-upscale`（I3 恰好 1.0）

- 输入：`tmp/a4test.pdf --up 1 --trim`
- 断言重点：`allowUpscale = false` 且 `scale == 1.0` **恰好**（不是"接近"）
- 实测期望：1 版 1 格，`1×1 纵`、`scale = 1.000`

### G11 — `oneToOne` 且放不下（FR-221，返回 warning）

- 输入：`tmp/a4test.pdf --up 2 --one-to-one`（走 `--golden` 专用告警分支，§9.5）
- 断言重点（裁定形式）：`oneToOne = true` + `warnings` 非空 + **不存在 `scale ≠ 1.0` 的 placement**
  （即 `verify.sh` 的 `one_to_one_case`）
- 实测期望（基准内容）：1 版（借 §9.5 的 relaxed 版面：`2×1 横`，cell `409.606×572.599` pt），
  1 个 placement `scale = 1.0` 且 `fitsInCell = false`，1 条 `one-to-one-does-not-fit`
- **CLI 现状**：同一命令不带 `--golden` 时 `nup.py` 抛 `SystemExit`（exit=1、无产物）。见 §7.1 事实说明。

### G12 — 多文件合并（FR-105）

- 输入：`tmp/inv.pdf tmp/a4test.pdf --up 6`
- 断言重点：`docIndex` 顺序与页序连续；多文件时 `--pages` 不生效（§1.5）
- 实测期望：1 版 `3列×2行 横`、摆放 **5/6**、`scale = 0.340`（34.0%）；
  placements 的 `docIndex` 依次为 `0,0,0,0,1`，`pageIndex` 依次为 `0,1,2,3,0`

---


### G13–G19（基准 v2 新增、v3 换档）

> 表里的数值取自**锚定的入库基准**（锚定值，不是从本节推导的）。手算推导与算式在 `tools/verify.sh` 的 `baseline_v2_literals` 与 `tools/calc_v2_literals.py`（两份独立实现互相对账）。
> 覆盖账面（S2-P0b verify r1 注入实测）：端到端可观测 6 条、**独占绑定 3 条（G13/G16/G18）**、共担 2 条、引擎侧零覆盖 1 条（G17）。
> 「格号→页序」= 把首版 placements **按 `slot` 升序**后读 `pageIndex`（`placements` 数组本身是**页序**，不是格序 —— 直接按数组序读会恒得 `[0,1,2,…]`，把 down 序的断言读成假绿）。

| id | 命令 | 锚定实测 |

|---|---|---|
| **G13** | `--up 1 --trim --allow-upscale` | 1 版 · 首版 1×1 · 595.276×841.890 pt · landscape=False · minScale=1.037413 · 格号→页序=[0] |
| ″ | **钉住** | `cap=+∞` 唯一端到端载体；与 **G10 只差 `--allow-upscale`**（1.0 vs 1.037413）⇒ 端到端 off/on 对照对 |
| **G14** | `--up 9` | 1 版 · 首版 3×3 · 841.890×595.276 pt · landscape=True · minScale=0.284449 · 格号→页序=[0, 1, 2, 3] |
| ″ | **钉住** | `up=9` 档位此前从未跑过；3×3 整除筛 + 自动切横 |
| **G15** | `--up 6 --order down --pages 1-6` | 1 版 · 首版 3×2 · 841.890×595.276 pt · landscape=True · minScale=0.340023 · 格号→页序=[0, 2, 4, 1, 3, 5] |
| ″ | **钉住** | `up=6 --order down`：6 页恰好满版、`2×3/3×2` 使 down 可观测、`cols∈{1,2,3,6}` 仍是整除筛。**基准 v2 曾用 `up=3`，因 §0.4 排除非规格档位已在 v3 换掉**；`up=3` 探针移入 `layout_options_sequence` 的 LO-3 合成轨 |
| **G16** | `--up 4 --margin 0 --pages 1-4` | 1 版 · 首版 2×2 · 595.276×841.890 pt · landscape=False · minScale=0.499935 · 格号→页序=[0, 1, 2, 3] |
| ″ | **钉住** | `margin=0` 顶格退化——`2·margin` 漏乘只在 0 上暴露 |
| **G17** | `--up 2 --pages 1-4 --reverse` | 2 版 · 首版 2×1 · 841.890×595.276 pt · landscape=True · minScale=0.680046/0.680046 · 格号→页序=[3, 2] |
| ″ | **钉住** | `--reverse`：**只锁原型 loader 面**，`:core` 端到端零覆盖（`LayoutSpec.reverse` 不被引擎读）。S2-P1 的 `:pdfbox` 消费它之前，这条不算引擎覆盖 |
| **G18** | `--up 4 --rotate auto --orientation landscape --trim` | 1 版 · 首版 2×2 · 841.890×595.276 pt · landscape=True · minScale=0.712769 · 格号→页序=[0, 1, 2, 3] |
| ″ | **钉住** | `trim × 强制横 × rotate` 三者叠加；`ctm[4]/[5]` 非零 |
| **G19** | `a4test.pdf slides.pdf --up 6` | 2 版 · 首版 2×3 · 595.276×841.890 pt · landscape=False · minScale=0.298229/0.353456 · 格号→页序=[0, 1, 2, 3, 0, 0] · docIndex=[0, 1, 2] |
| ″ | **钉住** | 3 文档合并（此前最多 2 doc）：`docIndex` 三个值 + **版间 minScale 不同** = 每版独立求解的端到端证据 |

## 9. 黄金基准 JSON schema（`tests/golden/Gxx.json`）

### 9.1 命名与生成

- 文件：`G01.json … G19.json`（条数**不在文档里写**；唯一权威是 `tools/gen_golden.sh` 的 `^gen ` 行 → `tests/golden/manifest.txt`，`verify.sh` 按 manifest 判）
- 生成：`tools/gen_golden.sh` → `python3 tools/nup.py <样本> <参数> --golden tests/golden/Gxx.json`
- 生成前置：先跑 `tools/samples/build.sh`；再用 pypdf 现生成 `tmp/rot90.pdf`

### 9.2 顶层字段

| 字段 | 类型 | 说明 |
|---|---|---|
| `case` | string | 文件名主干（`"G04"`），便于人读 |
| `schema` | int | 当前 `1` |
| `tool` | string | `"tools/nup.py"` |
| `argv` | array | 该用例的**参数**（不含 `-o`），用于复现 |
| `paper/up/order/orientation/rotate` | string/int | 求解器输入回放 |
| `trim/trimInsetMm/reverse/oneToOne/allowUpscale` | bool/number | 同上 |
| `marginMm/gutterMm` | number | 同上 |
| `ptPerMm` | number | `2.834646`（6 位小数） |
| `sheets` | array | §9.3 |
| `warnings` | array | §7.2（正常用例为 `[]`） |

### 9.3 sheet 字段

| 字段 | 说明 |
|---|---|
| `sheetIndex` | 1-based 版号 |
| `widthPt/heightPt` | 版尺寸（I1） |
| `cols/rows/up` | 网格；`up = cols·rows` |
| `landscape` | `widthPt > heightPt` |
| `cellWPt/cellHPt` | 格子尺寸（同版各格相同） |
| `cells` | **长度 = cols·rows**，**按物理格号升序**（`cells[k].slot == k`，含空格子），每格 `{slot,x,y,w,h}` |
| `minScale` | 本版最小 `scale`（目标函数 `key`） |
| `placements` | §9.4，长度 ≤ `up`（末版可少） |

### 9.4 placement 字段

| 字段 | 说明 |
|---|---|
| `slot` | **物理格号** `r·cols + c`（row-major，从左上数；§2.1）。**不是页序序号**：`order = down` 时组内第 2 页（`i = 1`）落在格号 2 |
| `docIndex/pageIndex/srcLabel` | 溯源（G12/G11 断言用） |
| `srcWidthPt/srcHeightPt` | 摆放矩形 raw 尺寸（trim 后是墨迹盒+inset） |
| `srcOriginXpt/srcOriginYpt` | 摆放矩形原点（**I2 断言用**） |
| `pageRotate` | 源页 `/Rotate` |
| `effWidthPt/effHeightPt` | 应用 `pageRotate` 后的显示尺寸（求解器比较用） |
| `scale` | 6 位小数；I3 断言用 |
| `rotateCw` | `pageRotate + extra`（mod 360） |
| `cell` | 该 placement 目标格 `{slot,x,y,w,h}`；`cell.slot` 必须等于本 placement 的 `slot` |
| `rect` | 摆放后的包围盒 `{x,y,w,h}`（版面坐标） |
| `ctm` | **长度 6 的数组** `[a,b,c,d,e,f]` |
| `fitsInCell` | `rect` 是否完整落在 `cell` 内（G6 的"不裁剪"判据） |

### 9.5 `--golden` 专用分支（不改 CLI 语义）

`--golden` 只影响导出路径，**不改版面语义、不改 CLI 默认行为**：

1. 不写 PDF、不跑 `overlay_pdf()`（`--border/--label` 走 gs 二次生成 → 非确定性 + 依赖 gs 版本）。
2. `oneToOne` 且放不下时：借"非 1:1 路径"选出同一套候选版面（§3.1 的枚举与目标函数不变），
   然后把该版所有 placement 的 `scale` 强制回 **1.0** 并按 §4 重算 `ctm/rect`，
   对每页追加一条 `one-to-one-does-not-fit`。
   —— 这就是"警告而不是静默缩放"的目标行为；`fitsInCell` 会是 `false`，基准如实记录。
3. `verify.sh` 对 G11 的判据（`one_to_one_case`）：`oneToOne == true`、`warnings` 非空、
   且**不存在 `scale ≠ 1.0` 的 placement**（每条 warning 还必须带 §7.2 的字段）。
   这条判据跑两轨，效力按轨而定（同 §6 I6 的表，不许读成“已证明引擎不会静默缩放”的一句话）：
   - `one_to_one_case`（入库轨，读 `tests/golden/G11.json`）= **锁基准语义**：S2 的 Kotlin 必须复现“放不下 → 强制 1.0 + warning”；
   - `one_to_one_case@regen`（重生成轨，读 `tmp/golden.regen/G11.json`，由当前 `nup.py` 当场生成）= **锁引擎行为**：原型今天确实不静默缩放；
   - `golden_baseline_hash` = **锁基准未被编辑**：`cat tests/golden/G??.json | sha256sum` 必须等于 `tools/verify.sh` 里写死的常量
     `bdc49f87…`（锚点 v3 `8a0fdee9…`；v1 `bdc49f87…` = 提交 `714a942`。时间线早于该判据，workflow.md §9.y）。
   三件事不是一件事：脏引擎能当场把 `scale=0.9` 写进入库基准、并把“重跑一致”洗成自证一致（verify r2 §2.2 run6），
   只有常量锚点能拒绝这种“新基准”。
4. `--golden` 与 `-o/--output` **互斥**：两者同时出现时 `argparse` 报错退出（exit 2）。
   `-o` 的默认值仍是 `None`（只导出基准时可省略），但用户显式给了 `-o` 就不许静默丢掉（review P2-9）。
   导出侧同理：`argv` 回放只写非默认的 flag（包括 `--trim-inset`），所以拿 JSON 里的 `argv` 重跑就能重现该 JSON。

### 9.6 确定性要求（`golden_deterministic` 判据）

- 数值一律 `round(v, 6)`；JSON 用 `sort_keys=True`、固定缩进、结尾换行；
  不许出现时间戳、mtime、绝对路径、临时目录、随机数。
- 输入一律现生成（§0.7），`argv` 里只写相对路径。
- `golden_deterministic`（r2 起）比的是**入库基准**与**隔离重生产物**（`GOLDEN_DIR=tmp/golden.regen bash tools/gen_golden.sh`）
  的字节：**gate 不再就地覆盖 `tests/golden/`**（旧写法把“基准已被污染”洗成自证一致，verify r2 §2.2 run6）。
  它只证明“当前引擎逐字节复现基准”；“基准就是那份基准”由 `golden_baseline_hash` 的常量锚点证明（brief §6.1）。
- `--trim` 用例（G8/G9/G10）依赖 `gs -sDEVICE=bbox` 的输出：换 Ghostscript 大版本可能改变墨迹盒 →
  基准必须和 `gen_golden.sh` 一起重跑生成，不许手工编辑 JSON。

---

## 10. 与 `nup.py` 的对应关系（移植对照表）

| 规格小节 | `nup.py` | Kotlin（`:core`，plan §2.1） |
|---|---|---|
| §1 输入模型 | `load_sources()` / `SrcPage` | `SourcePage`（墨迹盒由 `:pdfbox`/`:app` 侧测量后传入） |
| §2.1 slot/格子 | `grid_positions()` / `cell_box()` / `physical_slot()`（导出时把页序序号换成格号） | `LayoutEngine.cellsFor(cols,rows,order,sheet,margin,gutter)` |
| §2.2 分组 | `plan_groups()`（`nup.py:244`，被 `build()` 与 `golden_build()` 共用）的 `pages[i:i+up]`；`warnings=None` → 1:1 单页塞不下时抛 `SystemExit`（CLI），`warnings=list` → 不抛、该页独占一组并记 warning（`--golden`） | `LayoutEngine.planGroups(..., warnings: MutableList<Warning>?)`（**internal**）。判由 `plan(..., oneToOnePolicy)` 选：`WARN` → 传空 list（§7.1 目标），`THROW` → 传 null（原型 CLI 行为，供 `:cli` 对拍） |
| §1 第 3 条/§7.2 `trim-inactive` | `load_sources()` 的越界保护（`nup.py:157-163`，静默退回 MediaBox、不发 code） | `resolveSourceRect(media, ink?, insetPt): RectPt?`（纯函数）+ loader 侧发 `trim-inactive` |
| §1 第 8 条 `PRINTER_MAX` | 三份实现均无（2026-12-06 前的已知缺口） | `checkPrinterMax(wPt,hPt)`（纯函数，方向无关）；`:cli`/`:app` 调用 |
| FR-225 等效字号 | 无（需求侧数字 6.8pt 来自实测记录） | `Plan.equivalentFontSize(bodyPt = 24.0)` = `bodyPt × min(minScale)`，空版按 1.0 |
| §3.1 候选枚举 | `layout_options(up, paper, orientation)` | `layoutOptions(up, paper, orientation: PaperOrientation)`（BL-7 后为方向唯一决策点） |
| §3.2/3.3 求解 | `solve_sheet()` 前半 | `solveSheet(...)` |
| §4 ctm | `place_matrix()` / `transformed_bbox()` | `placeMatrix(rotCw, s, tx, ty)` / `transformedBBox(...)` |
| §5 `/Rotate` | `SrcPage.eff_w/eff_h` + `rot = (page_rot + extra) % 360` | 同名 |
| §6 I1–I7 | —（散在实测记录里） | 各自一条单测（见 §6 各条的"断言"） |
| §7.2 warnings | 打印到 stderr / `SystemExit` | `Plan.warnings: List<Warning>` |

---


## 11. Kotlin 侧的强制断言（S2 起，`:core` 单测）

1. `I1`：`sheet.widthPt/heightPt` 与纸张常量严格相等（1e-9）。
2. `I2`：同一页在 `ox/oy = (0,0)` 与 `(ox,oy) ≠ (0,0)` 时 `ctm.e/f` 必须不同；
   并断言 `ctm` 作用在 `(ox,oy)` 上得到的点落在 cell 内（用 G8/G9 的数值）。
3. `I3`：`allowUpscale = false` ⇒ 所有 `scale ≤ 1.0`；G10 ⇒ `scale == 1.0`。
4. `I4`：G4 全部 `rotateCw == 0` 且 `landscape == true`。
5. `I5`：G7 全部 `rotateCw == 90`，且 `ctm` 六元组与 `placeMatrix(90, s, tx, ty)` 一致。
6. `I6`：**每版内**按格号升序读 `placements[].pageIndex`、**版间**按 `sheetIndex` 升序拼接（§6 I6 的唯一拼法）
   —— G1 = `[0,1,2,3]`、G2 = `[0,2,1,3]`；每个 `cells[k]` 与 `placement.cell` 的 `(x, y)` 满足 §2.1 的格号公式
   （`rect_slot_formula`）；G3 末版只有 1 个 placement（`slot = 0`、`pageIndex = 4`）且不从别的版借页。
7. `I7`：G4/G5 的 `landscape == true`。
8. `G6`：三版 `minScale` 互不相同，且每版每 placement 的 `scale ≤ min(cellW/ew, cellH/eh)`、`fitsInCell == true`。
9. `G11`：`oneToOne == true`、`warnings` 非空、且不存在 `scale ≠ 1.0` 的 placement（与 `verify.sh` 的 `one_to_one_case` 同一条）。
10. **契约 11 条**（S2-P1a 起，`:core` 字面量断言，`verify.sh S2-P1a` 分支；名字以 `EXPECTED_S2P1A` 为唯一来源）：
    `s2p0_gate`、`api_failure_codes`、`one_to_one_policy_split`、`input_validation`、
    `resolve_source_rect_literals`、`printer_max_literals`、`equivalent_font_size_literals`、
    `custom_paper_literals`、`gate_source_set`、`internal_decl_check`、`core_main_purity_io`（+ `gate_contract`）。细目：
    `LayoutFailure` 的三个 code 各自可达（未知纸名 / 候选全灭 / 1:1 且 `Policy.THROW`）；
    `Policy.WARN` 与 `THROW` 在同一合成输入上必须分叉；`widthPt=0`、`rotate=45` 抛 `IllegalArgumentException`；
    `resolveSourceRect` 的越界/退化输入返回 `null`（`ink == null` 例外：不裁 → 返回 media 本身）；`checkPrinterMax` 的 A4 纵/横都通过、
    `250×250mm` 拒（min 边超 216mm）、`300×370mm` 拒（长边超 355.6mm）；
    `equivalentFontSize` 在手建 `Plan` 上等于 `bodyPt × minScale`。

**效力类型（四类，S2-P1a 补第四类）**：

| 类型 | 含义 | 今天由谁承担 |
|---|---|---|
| 锁基准语义 | 入库基准里的数值就是规格期望 ⇒ Kotlin 必须复现 | `kotlin_engine_golden` + G1–G19 |
| 锁引擎行为 | 原型/引擎**今天**的行为（重生成轨、单元断言） | `@regen` 轨、`layout_options_sequence`、`tie_prefers_first_candidate` |
| 锁基准未被编辑 | 基准字节没被改过 | `golden_baseline_hash` 常量锚点 |
| **锁字面量行为（合成输入）** | 期望值来自规格公式手算，输入是合成的、不入库基准 | `orientation_forced_literals` / `gutter_literals` / `rotate_auto_literals` / `paper_table_literals` / `upscale_literals` / `baseline_v2_literals` / S2-P1a 的契约字面量 |

第四类**不是**“基准已覆盖”：它证明的是“引擎在这条合成输入上按规格算”，不证明任何端到端用例存在。

比数值不比像素：**容差是分层的，不是统一 1e-6**（见 §2.1 容差分工表）——
`scale` / `ctm[0..3]` 用 **1e-6**，`rect` / `src*` 用 **5e-6**，slot ↔ 几何一致性用 **1e-5**
（`rect_slot_formula`，因 `x` 要累加 `cols` 次），**`ctm[4]/ctm[5]` 用 1e-4**
（基准 round-trip 实测偏差 2.07e-4 pt；须配 §2.1 那条「`srcOrigin` 置零 ⇒ e/f 必须变化」硬断言）。
另：`-0.0` 按数值相等比，不因符号报红。

---

## 12. 本规格的已知边界（别当成"已经证明"）

1. `spec_sections` 机械检查只能证明 **I1–I7 / G1–G19 的标记存在**，不能证明规格无歧义；
   规格完备性由 review 段的 verdict 兜。
2. `golden_deterministic` 只证明**当前引擎逐字节复现入库基准**，不证明基准**正确**，也不证明基准**未被改过**
   （后者由 `golden_baseline_hash` 的常量锚点证明，§9.6）；基准正确性靠
   `requirements.md` §13.1/§15.1 的实测记录 + 本文“实测期望”数值复现。
3. G1/G2/G3 的 slot 映射在 S1 已有三条机械断言：`order_case`（**直读 `slot`** 的格号→页序序列，每版内排序、按版拼接）、
   `rect_slot_formula`（slot↔几何一致）与 `last_sheet_no_backfill`（末版不回填、不借页）。
   每条都在**入库轨与重生成轨各跑一次**，效力类型见 §6 I6 的表。
   S2 的 `:core` 单测必须重做同一套断言，而不是只比 `scale`。
4. `gradle_skeleton` 现在**只验构建配置，不验代码**（review P2-10）：
   - r2 起它是真跑的：`./gradlew`（wrapper 8.14.2）+ `--rerun-tasks`，日志里有一条不带后缀的
     `> Task :core:test`（原文写进 detail）。只有 `java` 不在 PATH 时才记 `skipped`；
     一旦记了 skipped，“骨架能跑”就是**未验证项**，补好环境必须重跑，不许沿用旧结论（workflow §9.y）。
   - `:cli:compileKotlin` 今天是 `NO-SOURCE`（`:cli` 还没源码，S2-P1b 才给）。所以它盖的是
     插件解析 / 仓库声明 / JDK ≥ 21 / `:core` 测试任务真执行，而不是“两个模块都有代码被验”。
     **S2-P1b 起该判据必须要求非 `NO-SOURCE`**（给 `:cli` 源码后仍允许 NO-SOURCE = 放行“没源码”）。
5. Gradle 缓存假绿（docs/workflow.md §9.y 第一条）已封但需时时警惕：判据只认日志里
   **非 UP-TO-DATE / FROM-CACHE / NO-SOURCE / SKIPPED** 的 `> Task :core:test` 行，不看产物时间戳；
   封法是 `--rerun-tasks` + `core/build.gradle.kts` 的 `outputs.upToDateWhen { false }`。
   `org.gradle.caching=true` 保留：缓存只能决定 task 能不能被跳过，而 --rerun-tasks 强迫它重执行，
   所以缓存不再参与“有没有跑”的判定。上一轮（r2）正是因为 `-q` 把 `> Task` 行全吞（日志 0 字节），
   “绿：1s”没有任何证据——review P1-1 补的就是这个通道。
6. `Warning` 的 UI 呈现与失败形态已在 S2-P1a 定：用户可解释的失败抛 `LayoutFailure(code,…)`（§7.2 闭集），
   调用方 bug 抛 `IllegalArgumentException`；`no-layout` 不再靠 `SystemExit`。
7. `trim-inactive` 只是**登记**（§7.2）：原型 `nup.py: load_sources()` 的越界保护（`nup.py:157-163`）
   只是**静默退回 MediaBox**，不发 code，入库 19 条基准全不触发（G13/G18/G19 用了 trim 也不触发）。本 sprint 不改版面行为（brief §3），
   所以它今天没有判据。S2 在 Kotlin 端发这个 code 时，必须同时给一条能触发它的基准。
   输入侧同理：0 页与加密输入今天只有 `SystemExit`（§1 第 6/7 条），S1 不实现它们的失败契约。
8. `rows = 1` 或 `cols = 1` 时 `across` 与 `down` 重合（§2.1），所以任何单行/单列档位都不得用来测页序——
   给 S2 写 Kotlin 的人防“顺手加个 2 页版的 order 变体”：那是一条永远为真的断言。
   `order_case` 里 G1（2×1 横）只作为 G2（2×2 纵 down）的对照组，它自己两种 order 给出同一组格号。
