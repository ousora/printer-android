package com.networkprint.core

import java.util.Locale

/**
 * 纯 Kotlin 版面引擎 —— `tools/nup.py` 的 §6.4 移植面 1:1 直译（规格 = `docs/layout-spec.md`）。
 *
 * 边界（brief §6.4）：这里**没有** PDF、没有 ghostscript、没有 CLI 壳。
 * `gs_bboxes() / load_sources() 的读取半边 / overlay_pdf() / build() / golden_build() / main() / parse_pages()`
 * 都不移植；`slot_of()` 是原型里的死代码，这里**不复制**（真实映射在 `gridPositions`）。
 * 输入 = `SourcePage[]`（值来自 `tests/fixtures/Gxx.json`），输出 = [Plan]。
 */
object LayoutEngine {

    /** 候选版面 (cols, rows, sheetW, sheetH)。 */
    data class Candidate(val cols: Int, val rows: Int, val sheetW: Double, val sheetH: Double)

    /**
     * 第 `i` 页要占的格子 `(c, r)`，`r` 从**顶部**数（layout-spec §2.1）。
     * `ACROSS`：`c = i % cols, r = i / cols`；`DOWN`：`c = i / rows, r = i % rows`。
     */
    internal fun gridPositions(cols: Int, rows: Int, order: PageOrder): List<Pair<Int, Int>> {
        val pts = ArrayList<Pair<Int, Int>>(cols * rows)
        if (order == PageOrder.ACROSS) {
            for (r in 0 until rows) for (c in 0 until cols) pts += (c to r)
        } else {
            for (c in 0 until cols) for (r in 0 until rows) pts += (c to r)
        }
        return pts
    }

    /**
     * 强制方向 = **选定纸张尺寸**，不是「先给纵向、再用 `continue` 过滤」（layout-spec §3.1，2026-12-04 BL-7 修正）。
     * `Papers` 里永远是纵向定义，旧写法下 `LANDSCAPE` 会被 `sheetH > sheetW` 那条 `continue` 滤光
     * ⇒ 候选恒空 ⇒ `orientation = landscape` 必然抛 [LayoutFailure] `no-layout`（判据 `orientation_forced_literals`）。
     * `AUTO` 保持「纵向块整体在前」的规范顺序；正方形纸两向相同 ⇒ 去重。
     */
    fun paperSizes(paper: Pair<Double, Double>, orientation: PaperOrientation): List<Pair<Double, Double>> {
        val sizes = when (orientation) {
            PaperOrientation.PORTRAIT -> listOf(paper)
            PaperOrientation.LANDSCAPE -> listOf(paper.second to paper.first)
            PaperOrientation.AUTO -> listOf(paper, paper.second to paper.first)
        }
        return sizes.distinct()
    }

    /**
     * 候选枚举（layout-spec §3.1）。**枚举顺序是规范的一部分**：目标函数取严格 `>`，
     * 并列时先出现者胜出 ⇒ 纵向先、横向后，`cols` 升序，只允许整除
     * （判据 `layout_options_sequence` 与 `tie_prefers_first_candidate`）。
     */
    fun layoutOptions(up: Int, paper: Pair<Double, Double>, orientation: PaperOrientation): List<Candidate> {
        val out = ArrayList<Candidate>()
        for ((sheetW, sheetH) in paperSizes(paper, orientation)) {
            for (cols in 1..up) {
                if (up % cols != 0) continue
                out += Candidate(cols, up / cols, sheetW, sheetH)
            }
        }
        return out
    }

    /**
     * 第 `i` 页（页序序号，不是格号）的格子矩形（layout-spec §2.1）。
     * **单乘式** `margin + c·(cellW + gutter)`：写成累加会在 G12 上与基准差 8.9e-7（brief §6.2）。
     */
    internal fun cellBox(cols: Int, rows: Int, i: Int, order: PageOrder,
                sheetW: Double, sheetH: Double, margin: Double, gutter: Double): RectPt {
        val cellW = (sheetW - 2 * margin - (cols - 1) * gutter) / cols
        val cellH = (sheetH - 2 * margin - (rows - 1) * gutter) / rows
        val (c, r) = gridPositions(cols, rows, order)[i]
        val x = margin + c * (cellW + gutter)
        val y = sheetH - margin - (r + 1) * cellH   // 第 0 行在顶部
        return RectPt(x, y, cellW, cellH)
    }

    /** 页序序号 → **物理格号** `r·cols + c`（layout-spec §2.1；基准 JSON 的 `slot` 就是这个）。 */
    internal fun physicalSlot(cols: Int, rows: Int, i: Int, order: PageOrder): Int {
        val (c, r) = gridPositions(cols, rows, order)[i]
        return r * cols + c
    }

    /** 按物理格号升序展开本版所有格子（含空格子），与 `order` 无关（layout-spec §9.3 的 `cells`）。 */
    internal fun cellsFor(cols: Int, rows: Int, order: PageOrder,
                 sheetW: Double, sheetH: Double, margin: Double, gutter: Double): List<RectPt> {
        val at = arrayOfNulls<RectPt>(cols * rows)
        for (i in 0 until cols * rows) {
            val (c, r) = gridPositions(cols, rows, order)[i]
            at[r * cols + c] = cellBox(cols, rows, i, order, sheetW, sheetH, margin, gutter)
        }
        return at.map { it!! }
    }

    /**
     * PDF `cm` 六元组：平移(−origin) → 缩放 → **顺时针**旋转 → 平移到格（layout-spec §4）。
     * PDF y 轴向上，所以顺时针 = 负角。
     */
    fun placeMatrix(rotCw: Int, scale: Double, tx: Double, ty: Double): Ctm {
        val theta = Math.toRadians(-rotCw.toDouble())
        val ca = Math.cos(theta)
        val sa = Math.sin(theta)
        return Ctm(scale * ca, scale * sa, -scale * sa, scale * ca, tx, ty)
    }

    /**
     * 源矩形 `[ox, ox+rawW] × [oy, oy+rawH]` 只经缩放+旋转（`e = f = 0`）后的轴对齐包围盒。
     * **必须带 ox/oy**（I2 的坑，layout-spec §4「为什么写成四步」）：漏掉会把内容整体推到版面外。
     */
    fun transformedBBox(rawW: Double, rawH: Double, ox: Double, oy: Double,
                        rotCw: Int, scale: Double): RectPt {
        val m = placeMatrix(rotCw, scale, 0.0, 0.0)
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        for ((x, y) in listOf(ox to oy, (ox + rawW) to oy, ox to (oy + rawH), (ox + rawW) to (oy + rawH))) {
            val px = m.a * x + m.c * y
            val py = m.b * x + m.d * y
            if (px < minX) minX = px
            if (py < minY) minY = py
            if (px > maxX) maxX = px
            if (py > maxY) maxY = py
        }
        return RectPt(minX, minY, maxX - minX, maxY - minY)
    }

    /**
     * layout-spec §4 的四步合成：零平移包围盒 → 在格内居中 → 组装 ctm。
     * `solveSheet` / `solveSheetForOneToOneGolden` 与 `GoldenRunner` 的 `devFromGoldenCell` 重放共用这一份，
     * runner 不另写一份几何（否则归因就把引擎的 bug 复制了一遍）。
     */
    fun centeredInCell(page: SourcePage, cell: RectPt, scale: Double, rotCw: Int): Pair<RectPt, Ctm> {
        val bbox = transformedBBox(page.widthPt, page.heightPt, page.originXpt, page.originYpt, rotCw, scale)
        val tx = cell.x + (cell.w - bbox.w) / 2 - bbox.x
        val ty = cell.y + (cell.h - bbox.h) / 2 - bbox.y
        val m = placeMatrix(rotCw, scale, tx, ty)
        return (RectPt(bbox.x + tx, bbox.y + ty, bbox.w, bbox.h) to m)
    }

    /** §3.2 的 extras：`NONE` → `[0]`，`AUTO` → `[0, 90, 180, 270]`。 */
    private fun extrasFor(allowRotate: Boolean): List<Int> =
        if (allowRotate) listOf(0, 90, 180, 270) else listOf(0)

    /**
     * 在候选版面中选「让同版里最小的那个缩放尽可能大」的那个（I4，layout-spec §3.3/§3.4）。
     *
     * 与原型的唯一差别（规格 §3.2 明确要求，brief §6.4）：`nup.py` 评分阶段用 `[0,90,270]`、
     * 产出阶段用 `[0,90,180,270]`；Kotlin **两阶段统一用 `[0,90,180,270]`**。
     * `extra = 180` 不改变 `effW/effH`，且并列时先出现者胜 ⇒ 两者结果相同。**即便基准 v3 里有了 G18
     * （`--rotate auto`），90/270 的平局在端到端基准上仍不可判定**：G18 四个页的最优 `extra` 全是 0，
     * 把 `extrasFor` 改成 `[0,270,90,180]` 实测 19 条全绿（S2-P0b fix r1），只有合成判据
     * `rotate_auto_literals` 红。能区分 `[0,90,180,270]` 与 `[0,270,90,180]` 的输入只由那条判据提供
     * （verify r1 的 BL-4/5；旧文案「12 个基准的 rotate 全是 none」在 19 条上已经是假话）。
     */
    internal fun solveSheet(
        group: List<SourcePage>, up: Int, paper: Pair<Double, Double>,
        margin: Double, gutter: Double, order: PageOrder,
        allowRotate: Boolean, oneToOne: Boolean, orientation: PaperOrientation,
        allowUpscale: Boolean = false,
    ): Sheet {
        val cap = if (allowUpscale) Double.POSITIVE_INFINITY else 1.0
        var best: Candidate? = null
        var bestKey = Double.NEGATIVE_INFINITY

        // §3.1（2026-12-04 修正）：方向在 `layoutOptions` 里选定尺寸，这里**不再过滤**。
        for (cand in layoutOptions(up, paper, orientation)) {

            val scales = ArrayList<Double>()
            var ok = true
            for (i in group.indices) {
                if (i >= cand.cols * cand.rows) break
                val cell = cellBox(cand.cols, cand.rows, i, order, cand.sheetW, cand.sheetH, margin, gutter)
                var bestPage: Pair<Double, Int>? = null
                for (extra in extrasFor(allowRotate)) {
                    val (ew, eh) = if (extra == 0 || extra == 180) {
                        group[i].effWidthPt to group[i].effHeightPt
                    } else {
                        group[i].effHeightPt to group[i].effWidthPt
                    }
                    var s = minOf(cell.w / ew, cell.h / eh)
                    if (oneToOne) {
                        if (ew <= cell.w && eh <= cell.h) s = 1.0 else continue
                    }
                    s = minOf(s, cap)
                    val cur = bestPage
                    if (cur == null || s > cur.first) bestPage = (s to extra)
                }
                val picked = bestPage
                if (picked == null) { ok = false; break }
                scales += picked.first
            }
            if (!ok || scales.isEmpty()) continue
            val key = scales.min()
            if (best == null || key > bestKey) { best = cand; bestKey = key }
        }

        val chosen = best ?: throw LayoutFailure("no-layout", "无法为 ${group.size} 页找到可用版面（up=$up）")

        // **推导校验**（brief §2 A-4）：margin/gutter 比纸张还大时候选仍会被选出来（`cell/ew` 是负数，
        // 目标函数取严格 `>` 时「不那么负」的那个反而胜出），不卡这里就会静默产出负尺寸格子与负 scale。
        val probeCell = cellBox(chosen.cols, chosen.rows, 0, order, chosen.sheetW, chosen.sheetH, margin, gutter)
        if (probeCell.w <= 0.0 || probeCell.h <= 0.0) {
            throw LayoutFailure(
                "no-layout",
                String.format(
                    Locale.ROOT,
                    "边距/间隔占满了版面：格 %.1f x %.1f pt（up=%d）",
                    probeCell.w, probeCell.h, up,
                ),
            )
        }
        val cells = cellsFor(chosen.cols, chosen.rows, order, chosen.sheetW, chosen.sheetH, margin, gutter)
        val placements = ArrayList<Placement>()

        for (i in group.indices) {
            if (i >= chosen.cols * chosen.rows) break
            val cell = cellBox(chosen.cols, chosen.rows, i, order, chosen.sheetW, chosen.sheetH, margin, gutter)
            val page = group[i]

            val cands = ArrayList<Pair<Double, Int>>()
            for (extra in extrasFor(allowRotate)) {
                val (ew, eh) = if (extra == 0 || extra == 180) page.effWidthPt to page.effHeightPt else page.effHeightPt to page.effWidthPt
                var s = minOf(cell.w / ew, cell.h / eh)
                if (oneToOne) {
                    if (!(ew <= cell.w && eh <= cell.h)) continue
                    s = 1.0
                }
                cands += (minOf(s, cap) to extra)
            }
            // FR-221：1:1 塞不下**不许静默缩放**。原型里那条"已改为缩放"的回退实际到不了
            // （`planGroups` 先把这种页分出去），Kotlin 不保留它 —— 到不了的路径不留静默缩放通道。
            if (cands.isEmpty()) {
                throw LayoutFailure(
                    "one-to-one-does-not-fit",
                    "1:1 模式下放不下：${page.srcLabel} ${r6(page.effWidthPt / MM)}x${r6(page.effHeightPt / MM)}mm",
                )
            }
            var picked = cands[0]
            for (c in cands.drop(1)) if (c.first > picked.first) picked = c

            val scale = picked.first
            val rotateCw = (page.rotate + picked.second) % 360
            val (rect, ctm) = centeredInCell(page, cell, scale, rotateCw)
            placements += Placement(
                page = page,
                indexInGroup = i,
                slot = physicalSlot(chosen.cols, chosen.rows, i, order),
                scale = scale,
                rotateCw = rotateCw,
                cell = cell,
                rect = rect,
                ctm = ctm,
            )
        }
        return Sheet(0, chosen.cols, chosen.rows, chosen.sheetW, chosen.sheetH, cells, placements)
    }

    /**
     * `oneToOne` 且塞不下时的 golden 语义（layout-spec §9.5、decisions 2026-12-03 FR-221）：
     * 借「非 1:1 路径」选出同一套候选（枚举与目标函数不变）→ 本版所有 placement 的 `scale` 强制回 1.0
     * → 按 §4 重算 ctm/rect → 逐页记 `one-to-one-does-not-fit`。非 1:1 候选全灭时照旧抛 [LayoutFailure] `no-layout`。
     */
    internal fun solveSheetForOneToOneGolden(
        group: List<SourcePage>, up: Int, paper: Pair<Double, Double>,
        margin: Double, gutter: Double, order: PageOrder, allowRotate: Boolean,
        oneToOne: Boolean, orientation: PaperOrientation, allowUpscale: Boolean,
        warnings: MutableList<Warning>,
    ): Sheet {
        val sheet: Sheet = try {
            solveSheet(group, up, paper, margin, gutter, order, allowRotate, oneToOne, orientation, allowUpscale)
        } catch (e: LayoutFailure) {
            if (!oneToOne) throw e
            val forced = solveSheet(group, up, paper, margin, gutter, order, allowRotate, false, orientation, allowUpscale)
            val rebuilt = forced.placements.map { pl ->
                val cell = cellBox(forced.cols, forced.rows, pl.indexInGroup, order, forced.widthPt, forced.heightPt, margin, gutter)
                val scale = 1.0
                val (rect, ctm) = centeredInCell(pl.page, cell, scale, pl.rotateCw)
                warnings += Warning(
                    code = "one-to-one-does-not-fit",
                    severity = "warning",
                    docIndex = pl.page.docIndex,
                    pageIndex = pl.page.pageIndex,
                    srcLabel = pl.page.srcLabel,
                    message = String.format(
                        Locale.ROOT,
                        "1:1 放不下：%s %.1fx%.1fmm（格 %.1fx%.1fmm），未缩放",
                        pl.page.srcLabel, pl.page.effWidthPt / MM, pl.page.effHeightPt / MM, cell.w / MM, cell.h / MM,
                    ),
                )
                Placement(pl.page, pl.indexInGroup, pl.slot, scale, pl.rotateCw, cell, rect, ctm)
            }
            Sheet(forced.sheetIndex, forced.cols, forced.rows, forced.widthPt, forced.heightPt, forced.cells, rebuilt)
        }
        return sheet
    }

    /**
     * 把源页切成「每版一组」（layout-spec §2.2）。
     *
     * `warnings == null` 是原型的 CLI 路径（1:1 下单页也塞不下时抛错，§7.1）；
     * `warnings != null` 是 golden 路径（不抛，让该页独占一组，warning 由 [solveSheetForOneToOneGolden] 记，
     * 避免同一页报两次）。S2-P0 只走 golden 那条，但两条语义都照搬，不在这里改行为。
     * THROW 那条的 **失败码**由 [oneToOneFailure] 决定（brief §6 判据 2：只锁 code 与 cause，分组行为不变）。
     */
    internal fun planGroups(
        pages: List<SourcePage>, up: Int, paper: Pair<Double, Double>, margin: Double, gutter: Double,
        order: PageOrder, allowRotate: Boolean, oneToOne: Boolean, orientation: PaperOrientation,
        allowUpscale: Boolean, warnings: MutableList<Warning>?,
    ): List<List<SourcePage>> {
        if (!oneToOne) {
            return pages.chunked(up)
        }
        val groups = ArrayList<List<SourcePage>>()
        var buf = listOf<SourcePage>()
        for (pg in pages) {
            val trial = buf + pg
            var inner: LayoutFailure? = null
            val fits = try {
                solveSheet(trial, up, paper, margin, gutter, order, allowRotate, true, orientation, allowUpscale)
                    .placements.size == trial.size
            } catch (e: LayoutFailure) {
                inner = e
                false
            }
            if (fits) {
                buf = trial
            } else {
                if (buf.isEmpty()) {
                    if (warnings == null) {
                        throw oneToOneFailure(
                            pg, trial, up, paper, margin, gutter, order, allowRotate, orientation, allowUpscale, inner,
                        )
                    }
                    groups += listOf(pg)
                    buf = emptyList()
                    continue
                }
                // 混合尺寸的尾部单页（backlog「S2-P1a 剩余债」第 2 条 / brief §7 H6）：这一页单独成组时也塞不下，
                // 用户可见条件与上面那条完全相同 ⇒ 必须走同一个 helper。以前不在这里分诊：它会在后面的
                // `solveSheet` 里以「候选全灭」的名义抛 `no-layout`，而 `:cli`（S2-P1b）按 code 分诊 ⇒ 读错。
                var tailInner: LayoutFailure? = null
                val tailFits = try {
                    solveSheet(listOf(pg), up, paper, margin, gutter, order, allowRotate, true, orientation, allowUpscale)
                        .placements.size == 1
                } catch (e: LayoutFailure) {
                    tailInner = e
                    false
                }
                if (!tailFits && warnings == null) {
                    throw oneToOneFailure(
                        pg, listOf(pg), up, paper, margin, gutter, order, allowRotate, orientation, allowUpscale, tailInner,
                    )
                }
                groups += buf
                buf = listOf(pg)
            }
        }
        if (buf.isNotEmpty()) groups += buf
        return groups
    }

    /**
     * `planGroups` 的两条 `THROW` 抛出路径（`buf.isEmpty()` 与混合尺寸的尾部单页，H6）都走这一份。
     *
     * `THROW` 分支的失败码（brief §6 判据 2 第 5 格 / review r2 第 3 条）：`one-to-one-does-not-fit` 只许用于
     * **「1:1 真塞不下」**——同一组页去掉 1:1 约束后**有**可用版面。去掉约束也没有版面（候选全灭、
     * 推导校验 `cellW/cellH ≤ 0`、边距占满）就是结构性失败，必须保留内层 code（`no-layout`）并把内层异常
     * 放进 `cause`：`:cli`（S2-P1b）按 code 分诊，吞码 = 读错。
     *
     * 判别方式 = 同参重解一次、只把 `oneToOne` 关掉（与 [solveSheetForOneToOneGolden] 的退回同一套路），
     * 不给 [LayoutFailure] 加新字段、不扩 code 闭集（A-2 的闭集是契约）。
     */
    private fun oneToOneFailure(
        page: SourcePage, group: List<SourcePage>, up: Int, paper: Pair<Double, Double>,
        margin: Double, gutter: Double, order: PageOrder, allowRotate: Boolean,
        orientation: PaperOrientation, allowUpscale: Boolean, inner: LayoutFailure?,
    ): LayoutFailure {
        val structural = try {
            solveSheet(group, up, paper, margin, gutter, order, allowRotate, false, orientation, allowUpscale)
            false
        } catch (e: LayoutFailure) {
            true
        }
        val code = if (structural) (inner?.code ?: "no-layout") else "one-to-one-does-not-fit"
        val message = if (structural) {
            String.format(
                Locale.ROOT,
                "1:1 模式下的结构性失败（不是「页塞不下」）：%s；内层 code = %s",
                inner?.message ?: "无可用版面", inner?.code ?: "无",
            )
        } else {
            String.format(
                Locale.ROOT, "1:1 模式下单页也放不下：%s %.0fx%.0fmm",
                page.srcLabel, page.effWidthPt / MM, page.effHeightPt / MM,
            )
        }
        return LayoutFailure(code, message, cause = inner)
    }

    /**
     * 端到端：源页 + [LayoutSpec] → [Plan]（layout-spec §10）。唯一产品入口（implementation-plan §2.1）。
     *
     * 失败分工（§7.2 / brief §7 第 2 条）：非法输入 → [IllegalArgumentException]（调用方 bug，快炸）；
     * 候选全灭 / 未知纸名 / `THROW` 下 1:1 塞不下 → [LayoutFailure]（code 取 `no-layout` /
     * `unknown-paper` / `one-to-one-does-not-fit`）。
     * [oneToOnePolicy]：`WARN` = `nup.py: golden_build()` 的告警语义（§9.5）；`THROW` = 原型 CLI 语义（§7.1）。
     */
    fun plan(
        pages: List<SourcePage>,
        spec: LayoutSpec,
        oneToOnePolicy: OneToOnePolicy = OneToOnePolicy.WARN,
    ): Plan {
        requireValidInput(pages, spec)
        val paper = Papers.resolve(spec.paper)
        // layout-spec §1 第 6 条：没有可用页面 = 输入错误，绝不产出空白版面（必须在切组之前）。
        if (pages.isEmpty()) {
            throw LayoutFailure("no-layout", "没有可用页面（pages 为空）：layout-spec §1 第 6 条——输入错误，不产出空白版面")
        }
        val margin = spec.marginMm * MM
        val gutter = spec.gutterMm * MM
        val allowRotate = spec.rotate == RotateMode.AUTO
        // `warnings == null` 就是 [planGroups] 里的 THROW 分支开关（§9.5 vs §7.1）。
        val warnings = if (oneToOnePolicy == OneToOnePolicy.WARN) ArrayList<Warning>() else null
        val groups = planGroups(
            pages, spec.up, paper, margin, gutter, spec.order, allowRotate,
            spec.oneToOne, spec.orientation, spec.allowUpscale, warnings,
        )
        val sheets = groups.mapIndexed { idx, group ->
            val sheet = if (warnings != null) {
                solveSheetForOneToOneGolden(
                    group, spec.up, paper, margin, gutter, spec.order, allowRotate,
                    spec.oneToOne, spec.orientation, spec.allowUpscale, warnings,
                )
            } else {
                solveSheet(
                    group, spec.up, paper, margin, gutter, spec.order, allowRotate,
                    spec.oneToOne, spec.orientation, spec.allowUpscale,
                )
            }
            sheet.copy(sheetIndex = idx + 1)      // sheetIndex 是 1-based（§9.3）
        }
        return Plan(sheets, warnings ?: emptyList())
    }

    /**
     * `plan()` 入口的输入校验（brief §2 A-4）：全部 [IllegalArgumentException]。
     * `:core` 对 `up` 保持宽容（brief §7 第 1 条 / decisions R-1）：只查 `up ≥ 1`，档位限制在 `:cli`/UI。
     */
    private fun requireValidInput(pages: List<SourcePage>, spec: LayoutSpec) {
        require(spec.up >= 1) { "up 必须 ≥ 1（实到 ${spec.up}）" }
        for ((label, v) in listOf("marginMm" to spec.marginMm, "gutterMm" to spec.gutterMm, "trimInsetMm" to spec.trimInsetMm)) {
            require(v.isFinite() && v >= 0.0) { "$label 必须是有限且 ≥ 0 的毫米数（实到 $v）" }
        }
        for (p in pages) {
            require(p.widthPt.isFinite() && p.widthPt > 0.0) { "widthPt 必须是有限正数（${p.srcLabel} 实到 ${p.widthPt}）" }
            require(p.heightPt.isFinite() && p.heightPt > 0.0) { "heightPt 必须是有限正数（${p.srcLabel} 实到 ${p.heightPt}）" }
            require(p.originXpt.isFinite() && p.originYpt.isFinite()) { "originXpt/originYpt 必须是有限数（${p.srcLabel} 实到 ${p.originXpt}/${p.originYpt}）" }
            // §1 第 2 条 / §7.2：`/Rotate` 只允许这四个值（I5 要手动乘进矩阵，不猜其它角）。
            require(p.rotate in ROTATE_CW_VALUES) { "rotate 必须取 ${ROTATE_CW_VALUES}（${p.srcLabel} 实到 ${p.rotate}）" }
        }
    }

    /** 合法的 `/Rotate` 值（layout-spec §1 第 2 条）。 */
    private val ROTATE_CW_VALUES = setOf(0, 90, 180, 270)
}

/** 原型（`nup.py:157`）的越界容差：± 2pt。 */
private const val SRC_RECT_TOLERANCE_PT = 2.0


/**
 * layout-spec §1 第 3 条的越界保护：`tools/nup.py:157-163` 的逐字移植（brief §2 A-5）。
 * 墨迹盒退化（`bx1 ≤ bx0` 或 `by1 ≤ by0`）或超出 MediaBox 超过 ± 2pt → 返回 `null`，
 * 调用方退回 MediaBox 并发 `trim-inactive`（§7.2）——不许产出飞出页面的摆放（I2）。
 * 命中时按 §1 第 3 条的公式返回摆放矩形：`ox = bx0 − inset`、`w = (bx1−bx0) + 2·inset`。
 */
fun resolveSourceRect(media: RectPt, ink: RectPt?, insetPt: Double): RectPt? {
    if (ink == null) return media
    val (bx0, by0) = ink.x to ink.y
    val (bx1, by1) = (ink.x + ink.w) to (ink.y + ink.h)
    val (x0, y0) = media.x to media.y
    val tol = SRC_RECT_TOLERANCE_PT
    // 逐字比对 nup.py:157-163 的六个条件
    val fits = bx1 > bx0 && by1 > by0 && bx0 >= x0 - tol && by0 >= y0 - tol &&
        bx1 <= x0 + media.w + tol && by1 <= y0 + media.h + tol
    if (!fits) return null
    return RectPt(bx0 - insetPt, by0 - insetPt, (bx1 - bx0) + 2 * insetPt, (by1 - by0) + 2 * insetPt)
}
