package com.networkprint.core

import java.io.File
import java.util.Locale

/**
 * 容差档（**只此一张表**：brief §6.2 = layout-spec §2.1 的容差分工表）。
 * 这里不许出现表外的档位；想加 → 先问宿主（brief §7）。
 */
object Tolerances {
    const val SHEET_PT = 1e-9      // I1：sheets[].widthPt/heightPt vs 纸张常量
    const val SCALE = 1e-6         // placement.scale / sheet.minScale
    const val CTM_ABCD = 1e-6      // I5：ctm[0..3]
    const val CTM_EF = 1e-4        // I2 的原点偏移（2026-12-04 宿主裁定；配 I2 两条硬断言）
    const val CELL = 1e-5          // slot ↔ 格子几何（cells[k]、placement.cell、cellWPt/HPt）
    const val RECT_SRC = 5e-6      // rect.*、src*Pt、eff*Pt

    /** 档位取值 / 表名（红的时候一眼知道打穿的是哪一档）。 */
    fun tol(tier: String): Double = when (tier) {
        "sheetPt" -> SHEET_PT
        "scale" -> SCALE
        "ctmABCD" -> CTM_ABCD
        "ctmEF" -> CTM_EF
        "cell" -> CELL
        "rectSrc" -> RECT_SRC
        else -> throw IllegalArgumentException("表外套位 $tier")
    }

    fun name(tier: String): String = when (tier) {
        "sheetPt" -> "sheet W/H=1e-9"
        "scale" -> "scale=1e-6"
        "ctmABCD" -> "ctm[0..3]=1e-6"
        "ctmEF" -> "ctm[4/5]=1e-4"
        "cell" -> "cell 几何=1e-5"
        "rectSrc" -> "rect/src*/eff*=5e-6"
        else -> tier
    }
}

private fun sci(v: Double): String = String.format(Locale.ROOT, "%.2e", kotlin.math.abs(v))

/** 一个用例的比对账本。 */
private class CaseReport(val case: String) {
    val devExact = LinkedHashMap<String, Pair<Double, String>>()       // 引擎自己的 cell 几何
    val devFromGoldenCell = LinkedHashMap<String, Pair<Double, String>>() // 用基准里 round 过的 cell 几何重放
    val failures = ArrayList<String>()
    val hard = ArrayList<String>()
    val notes = ArrayList<String>()

    fun dev(track: MutableMap<String, Pair<Double, String>>, tier: String, value: Double, tag: String) {
        val cur = track[tier]
        if (cur == null || kotlin.math.abs(value) > cur.first) track[tier] = (kotlin.math.abs(value) to tag)
    }

    /** 数值比对：超档就记红，并把用的哪一档写进失败文本。 */
    fun checkNum(
        track: MutableMap<String, Pair<Double, String>>,
        tier: String,
        got: Double,
        want: Double,
        tag: String,
        hardNote: String? = null,
    ) {
        val d = got - want
        dev(track, tier, d, tag)
        if (kotlin.math.abs(d) > Tolerances.tol(tier)) {
            failures += "$tag: dev ${sci(d)} > ${Tolerances.name(tier)}${hardNote?.let { " [$it]" } ?: ""}"
        }
    }

    fun checkExact(tag: String, got: Any?, want: Any?, what: String) {
        if (got != want) failures += "$tag: $what 精确相等失败（引擎=$got 基准=$want）"
    }

    fun ok(): Boolean = failures.isEmpty()

    private fun devEntry(tier: String, dev: Double, at: String): Map<String, Any?> =
        linkedMapOf<String, Any?>("dev" to dev, "at" to at, "tier" to Tolerances.name(tier))

    fun maxDevSummary(): String {
        val parts = devExact.entries.sortedBy { it.key }
            .map { e -> "${e.key}=${sci(e.value.first)}@${Tolerances.name(e.key)}" }
        val g = devFromGoldenCell.entries.sortedBy { it.key }.map { e -> "${e.key}=${sci(e.value.first)}" }
        return "devExact{" + parts.joinToString(" ") + "} devFromGoldenCell{" + g.joinToString(" ") + "}"
    }

    fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "case" to case,
        "ok" to ok(),
        "maxDevExact" to devExact.entries.associate { e -> e.key to devEntry(e.key, e.value.first, e.value.second) },
        "maxDevFromGoldenCell" to devFromGoldenCell.entries.associate { e -> e.key to devEntry(e.key, e.value.first, e.value.second) },
        "failures" to failures.take(12),
        "hard" to hard.take(12),
        "notes" to notes.take(8),
    )
}

/** `--fixtures / --golden / --json` 跑完 12 个用例后的契约输出（brief §6.1 / §6.7）。 */
object GoldenRunner {

    private fun readJson(path: String): Map<String, Any?> = Json.parse(File(path).readText()).asMap()

    private fun fixtureToSpec(fx: Map<String, Any?>): Pair<LayoutSpec, List<SourcePage>> {
        val s = fx.req("layoutSpec").asMap()
        val spec = LayoutSpec(
            paper = s.req("paper").asString(),
            up = s.req("up").asInt(),
            order = PageOrder.valueOf(s.req("order").asString().uppercase(Locale.ROOT)),
            orientation = PaperOrientation.valueOf(s.req("orientation").asString().uppercase(Locale.ROOT)),
            rotate = RotateMode.valueOf(s.req("rotate").asString().uppercase(Locale.ROOT)),
            trim = s.req("trim").asBool(),
            trimInsetMm = s.req("trimInsetMm").asDouble(),
            reverse = s.req("reverse").asBool(),
            oneToOne = s.req("oneToOne").asBool(),
            allowUpscale = s.req("allowUpscale").asBool(),
            marginMm = s.req("marginMm").asDouble(),
            gutterMm = s.req("gutterMm").asDouble(),
        )
        val pages = fx.req("sourcePages").asList().map { raw ->
            val p = raw.asMap()
            SourcePage(
                docIndex = p.req("docIndex").asInt(),
                pageIndex = p.req("pageIndex").asInt(),
                srcLabel = p.req("srcLabel").asString(),
                widthPt = p.req("widthPt").asDouble(),
                heightPt = p.req("heightPt").asDouble(),
                originXpt = p.req("originXpt").asDouble(),
                originYpt = p.req("originYpt").asDouble(),
                rotate = p.req("rotate").asInt(),
            )
        }
        return spec to pages
    }

    /** 源矩形四角经 ctm 变换后的包围盒（layout-spec §4「rect = ctm 作用在源矩形四角得到的包围盒」）。 */
    private fun rectFromCtm(page: SourcePage, ctm: Ctm): RectPt {
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        for ((x, y) in listOf(
            page.originXpt to page.originYpt,
            (page.originXpt + page.widthPt) to page.originYpt,
            page.originXpt to (page.originYpt + page.heightPt),
            (page.originXpt + page.widthPt) to (page.originYpt + page.heightPt),
        )) {
            val px = ctm.mapX(x, y)
            val py = ctm.mapY(x, y)
            if (px < minX) minX = px
            if (py < minY) minY = py
            if (px > maxX) maxX = px
            if (py > maxY) maxY = py
        }
        return RectPt(minX, minY, maxX - minX, maxY - minY)
    }

    private fun runCase(case: String, fixturesDir: String, goldenDir: String, rep: CaseReport): Boolean {
        val fx = readJson("$fixturesDir/$case.json")
        val gold = readJson("$goldenDir/$case.json")
        val (spec, pages) = fixtureToSpec(fx)

        // ---- 输入回放字段精确相等（§6.2 第一行）：fixture 必须与基准同一份参数
        rep.checkExact("$case/argv", fx.req("argv"), gold.req("argv"), "argv 回放")
        rep.checkExact("$case/schema", fx.req("schema").asInt(), gold.req("schema").asInt(), "schema")
        rep.checkExact("$case/paper", spec.paper, gold.req("paper").asString(), "paper")
        rep.checkExact("$case/up", spec.up, gold.req("up").asInt(), "up")
        rep.checkExact("$case/order", spec.order.name.lowercase(Locale.ROOT), gold.req("order").asString(), "order")
        rep.checkExact("$case/orientation", spec.orientation.name.lowercase(Locale.ROOT), gold.req("orientation").asString(), "orientation")
        rep.checkExact("$case/rotate", spec.rotate.name.lowercase(Locale.ROOT), gold.req("rotate").asString(), "rotate")
        rep.checkExact("$case/trim", spec.trim, gold.req("trim").asBool(), "trim")
        rep.checkExact("$case/trimInsetMm", spec.trimInsetMm, gold.req("trimInsetMm").asDouble(), "trimInsetMm")
        rep.checkExact("$case/reverse", spec.reverse, gold.req("reverse").asBool(), "reverse")
        rep.checkExact("$case/oneToOne", spec.oneToOne, gold.req("oneToOne").asBool(), "oneToOne")
        rep.checkExact("$case/allowUpscale", spec.allowUpscale, gold.req("allowUpscale").asBool(), "allowUpscale")
        rep.checkExact("$case/marginMm", spec.marginMm, gold.req("marginMm").asDouble(), "marginMm")
        rep.checkExact("$case/gutterMm", spec.gutterMm, gold.req("gutterMm").asDouble(), "gutterMm")

        val plan = LayoutEngine.plan(pages, spec)
        val goldSheets = gold.req("sheets").asList().map { it.asMap() }.sortedBy { it.req("sheetIndex").asInt() }
        rep.checkExact("$case/sheets", plan.sheets.size, goldSheets.size, "版数")
        if (plan.sheets.size != goldSheets.size) return false

        val paper = Papers.byName.getValue(spec.paper)
        val wantOrder = if (spec.orientation == PaperOrientation.AUTO) listOf(paper, paper.second to paper.first) else listOf(paper)

        // ---- I6 页序读取序列（§6 I6 的唯一拼法：每版内按格号升序、版间按 sheetIndex 拼接）
        val slotPageSeq = ArrayList<Int>()
        for (sheet in plan.sheets) {
            slotPageSeq += sheet.placements.sortedBy { it.slot }.map { it.page.pageIndex }
        }
        val goldSeq = ArrayList<Int>()
        for (s in goldSheets) {
            goldSeq += s.req("placements").asList().map { it.asMap() }.sortedBy { it.req("slot").asInt() }.map { it.req("pageIndex").asInt() }
        }
        rep.checkExact("$case/slot->pageIndex", slotPageSeq, goldSeq, "页序映射")

        var hardOk = true
        val originProbe = ArrayList<String>()

        for ((gi, gs) in goldSheets.withIndex()) {
            val sh = plan.sheets[gi]
            val tag = "$case/sheet" + gs.req("sheetIndex").asInt()
            rep.checkExact(tag + "/sheetIndex", sh.sheetIndex, gs.req("sheetIndex").asInt(), "sheetIndex")
            rep.checkExact(tag + "/cols", sh.cols, gs.req("cols").asInt(), "cols")
            rep.checkExact(tag + "/rows", sh.rows, gs.req("rows").asInt(), "rows")
            rep.checkExact(tag + "/up", sh.up, gs.req("up").asInt(), "up")
            rep.checkExact(tag + "/landscape", sh.landscape, gs.req("landscape").asBool(), "landscape")
            // I1：页尺寸 = 纸张常量（既比基准，也比引擎自己的纸张表）
            rep.checkNum(rep.devExact, "sheetPt", sh.widthPt, gs.req("widthPt").asDouble(), "$tag/widthPt")
            rep.checkNum(rep.devExact, "sheetPt", sh.heightPt, gs.req("heightPt").asDouble(), "$tag/heightPt")
            val asPaper = wantOrder.firstOrNull { it.first == sh.widthPt && it.second == sh.heightPt }
            if (asPaper == null) {
                rep.failures += "$tag: 页尺寸 (${sh.widthPt}, ${sh.heightPt}) 不在纸张 ${spec.paper} 的纵横两向里（I1）"
                hardOk = false
            }
            rep.checkNum(rep.devExact, "cell", sh.cellWPt, gs.req("cellWPt").asDouble(), "$tag/cellWPt")
            rep.checkNum(rep.devExact, "cell", sh.cellHPt, gs.req("cellHPt").asDouble(), "$tag/cellHPt")
            rep.checkNum(rep.devExact, "scale", sh.minScale ?: Double.NaN, gs.req("minScale").asDouble(), "$tag/minScale")

            // ---- cells[]：按物理格号升序，slot == k，几何落在 1e-5 档
            val goldCells = gs.req("cells").asList().map { it.asMap() }
            rep.checkExact("$tag/cells.len", sh.cells.size, goldCells.size, "cells 长度")
            for (k in goldCells.indices) {
                val gc = goldCells[k]
                val ec = sh.cells.getOrElse(k) { RectPt(Double.NaN, Double.NaN, Double.NaN, Double.NaN) }
                rep.checkExact("$tag/cells[$k]/slot", k, gc.req("slot").asInt(), "cells[k].slot == k")
                rep.checkNum(rep.devExact, "cell", ec.x, gc.req("x").asDouble(), "$tag/cells[$k].x")
                rep.checkNum(rep.devExact, "cell", ec.y, gc.req("y").asDouble(), "$tag/cells[$k].y")
                rep.checkNum(rep.devExact, "cell", ec.w, gc.req("w").asDouble(), "$tag/cells[$k].w")
                rep.checkNum(rep.devExact, "cell", ec.h, gc.req("h").asDouble(), "$tag/cells[$k].h")
            }

            // ---- placements：按 (docIndex,pageIndex) 配对，slot 必须精确相等
            val goldPls = gs.req("placements").asList().map { it.asMap() }
            val engineByKey = sh.placements.associateBy { it.page.docIndex to it.page.pageIndex }
            for (gp in goldPls) {
                val key = gp.req("docIndex").asInt() to gp.req("pageIndex").asInt()
                val pl = engineByKey[key]
                if (pl == null) {
                    rep.failures += "$tag: 基准里的页 (doc${key.first},page${key.second}) 没被放置"
                    continue
                }
                val ptag = "$tag/slot" + gp.req("slot").asInt()
                rep.checkExact(ptag + "/slot", pl.slot, gp.req("slot").asInt(), "slot（物理格号）")
                rep.checkExact(ptag + "/docIndex", pl.page.docIndex, key.first, "docIndex")
                rep.checkExact(ptag + "/pageIndex", pl.page.pageIndex, key.second, "pageIndex")
                rep.checkExact(ptag + "/srcLabel", pl.page.srcLabel, gp.req("srcLabel").asString(), "srcLabel")
                rep.checkExact(ptag + "/pageRotate", pl.page.rotate, gp.req("pageRotate").asInt(), "pageRotate")
                rep.checkExact(ptag + "/rotateCw", pl.rotateCw, gp.req("rotateCw").asInt(), "rotateCw")
                rep.checkExact(ptag + "/fitsInCell", pl.fitsInCell(), gp.req("fitsInCell").asBool(), "fitsInCell")

                rep.checkNum(rep.devExact, "scale", pl.scale, gp.req("scale").asDouble(), "$ptag/scale")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.widthPt, gp.req("srcWidthPt").asDouble(), "$ptag/srcWidthPt")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.heightPt, gp.req("srcHeightPt").asDouble(), "$ptag/srcHeightPt")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.originXpt, gp.req("srcOriginXpt").asDouble(), "$ptag/srcOriginXpt")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.originYpt, gp.req("srcOriginYpt").asDouble(), "$ptag/srcOriginYpt")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.effWidthPt, gp.req("effWidthPt").asDouble(), "$ptag/effWidthPt")
                rep.checkNum(rep.devExact, "rectSrc", pl.page.effHeightPt, gp.req("effHeightPt").asDouble(), "$ptag/effHeightPt")
                rep.checkNum(rep.devExact, "cell", pl.cell.x, gp.req("cell").asMap().req("x").asDouble(), "$ptag/cell.x")
                rep.checkNum(rep.devExact, "cell", pl.cell.y, gp.req("cell").asMap().req("y").asDouble(), "$ptag/cell.y")
                rep.checkNum(rep.devExact, "cell", pl.cell.w, gp.req("cell").asMap().req("w").asDouble(), "$ptag/cell.w")
                rep.checkNum(rep.devExact, "cell", pl.cell.h, gp.req("cell").asMap().req("h").asDouble(), "$ptag/cell.h")
                rep.checkNum(rep.devExact, "rectSrc", pl.rect.x, gp.req("rect").asMap().req("x").asDouble(), "$ptag/rect.x")
                rep.checkNum(rep.devExact, "rectSrc", pl.rect.y, gp.req("rect").asMap().req("y").asDouble(), "$ptag/rect.y")
                rep.checkNum(rep.devExact, "rectSrc", pl.rect.w, gp.req("rect").asMap().req("w").asDouble(), "$ptag/rect.w")
                rep.checkNum(rep.devExact, "rectSrc", pl.rect.h, gp.req("rect").asMap().req("h").asDouble(), "$ptag/rect.h")
                val abcd = listOf(pl.ctm.a, pl.ctm.b, pl.ctm.c, pl.ctm.d)
                for (j in 0..3) {
                    rep.checkNum(rep.devExact, "ctmABCD", abcd[j], gp.req("ctm").asList()[j].asDouble(), "$ptag/ctm[$j]")
                }
                rep.checkNum(rep.devExact, "ctmEF", pl.ctm.e, gp.req("ctm").asList()[4].asDouble(), "$ptag/ctm[4]")
                rep.checkNum(rep.devExact, "ctmEF", pl.ctm.f, gp.req("ctm").asList()[5].asDouble(), "$ptag/ctm[5]")

                // devFromGoldenCell：基准里 round 过的 cell 几何 + 引擎自己的 scale/rot（§6.2 的归因第二档）
                val goldCell = RectPt(
                    gp.req("cell").asMap().req("x").asDouble(), gp.req("cell").asMap().req("y").asDouble(),
                    gp.req("cell").asMap().req("w").asDouble(), gp.req("cell").asMap().req("h").asDouble(),
                )
                val (gRect, gCtm) = LayoutEngine.centeredInCell(pl.page, goldCell, pl.scale, pl.rotateCw)
                rep.dev(rep.devFromGoldenCell, "cell", goldCell.w - pl.cell.w, "$ptag/cell.w(round 过)")
                rep.checkNum(rep.devFromGoldenCell, "ctmEF", gCtm.e, gp.req("ctm").asList()[4].asDouble(), "$ptag/ctm[4]←goldenCell")
                rep.checkNum(rep.devFromGoldenCell, "ctmEF", gCtm.f, gp.req("ctm").asList()[5].asDouble(), "$ptag/ctm[5]←goldenCell")
                rep.checkNum(rep.devFromGoldenCell, "rectSrc", gRect.x, gp.req("rect").asMap().req("x").asDouble(), "$ptag/rect.x←goldenCell")
                rep.checkNum(rep.devFromGoldenCell, "rectSrc", gRect.y, gp.req("rect").asMap().req("y").asDouble(), "$ptag/rect.y←goldenCell")

                // 硬断言 A（I5）：ctm 的旋转分量与 (scale, rotateCw) 一致
                val theta = Math.toRadians(-pl.rotateCw.toDouble())
                val s = pl.scale
                val want = listOf(s * Math.cos(theta), s * Math.sin(theta), -s * Math.sin(theta), s * Math.cos(theta))
                val gotABCD = listOf(pl.ctm.a, pl.ctm.b, pl.ctm.c, pl.ctm.d)
                for (j in 0..3) {
                    rep.checkNum(rep.devExact, "ctmABCD", gotABCD[j], want[j], "$ptag/ctm[$j] vs placeMatrix")
                }
                // 硬断言 B（§4 自洽）：rect == ctm 作用在源矩形四角的包围盒
                val viaCtm = rectFromCtm(pl.page, pl.ctm)
                for ((name, got, want2) in listOf(
                    Triple("x", pl.rect.x, viaCtm.x), Triple("y", pl.rect.y, viaCtm.y),
                    Triple("w", pl.rect.w, viaCtm.w), Triple("h", pl.rect.h, viaCtm.h),
                )) {
                    if (kotlin.math.abs(got - want2) > 1e-9) {
                        rep.failures += "$ptag: rect.$name=$got ≠ ctm 作用在源矩形四角的包围盒 ${want2}（§4 自洽）"
                        hardOk = false
                    }
                }
                // 硬断言 C（I2 ②）：ctm 作用在 (ox,oy) 的点落在该格矩形内。
                // 只对 fitsInCell == true 的 placement 成立：G11 是基准如实记录的溢出页（§9.5-2），
                // 它的 rect 本来就出格，这条对它没有意义 —— 它的覆盖由 fitsInCell 精确相等 + warning 提供。
                val fitsGold = gp.req("fitsInCell").asBool()
                if (fitsGold) {
                    val px = pl.ctm.mapX(pl.page.originXpt, pl.page.originYpt)
                    val py = pl.ctm.mapY(pl.page.originXpt, pl.page.originYpt)
                    val inside = px >= pl.cell.x - Tolerances.CTM_EF && px <= pl.cell.x + pl.cell.w + Tolerances.CTM_EF &&
                        py >= pl.cell.y - Tolerances.CTM_EF && py <= pl.cell.y + pl.cell.h + Tolerances.CTM_EF
                    if (!inside) {
                        rep.failures += "$ptag: I2 硬断言——ctm 作用在 (ox,oy)=(${pl.page.originXpt},${pl.page.originYpt}) 得到 ($px,$py)，不在格 ${pl.cell} 内"
                        hardOk = false
                    }
                }
                // 硬断言 D（I3）：allowUpscale=false ⇒ scale ≤ 1.0
                if (!spec.allowUpscale && pl.scale > 1.0) {
                    rep.failures += "$ptag: I3——scale=${pl.scale} > 1.0 而 allowUpscale=false"
                    hardOk = false
                }
                if (case == "G10" && pl.scale != 1.0) {
                    rep.failures += "$ptag: I3——G10 的 scale 必须恰好 1.0，实到 ${pl.scale}"
                    hardOk = false
                }

                // I2 ① 的原料：非零原点的 placement 记下，稍后整案重放（origin 置零）
                if (pl.page.originXpt != 0.0 || pl.page.originYpt != 0.0) {
                    originProbe += "$ptag(${pl.page.originXpt},${pl.page.originYpt})"
                }
            }
        }

        // ---- warnings：存在性 + code 集合精确相等；message 只记进 detail（§6.2）
        val goldWarns = gold.req("warnings").asList().map { it.asMap() }
        val gotCodes = plan.warnings.map { it.code }.sorted()
        val wantCodes = goldWarns.map { it.req("code").asString() }.sorted()
        rep.checkExact("$case/warnings.count", plan.warnings.size, goldWarns.size, "warnings 条数")
        rep.checkExact("$case/warnings.codes", gotCodes, wantCodes, "warnings code 集合")
        for ((i, gw) in goldWarns.withIndex()) {
            val w = plan.warnings.getOrNull(i) ?: continue
            rep.checkExact("$case/warnings[$i]/severity", w.severity, gw.req("severity").asString(), "severity")
            rep.checkExact("$case/warnings[$i]/docIndex", w.docIndex, gw.req("docIndex").asInt(), "docIndex")
            rep.checkExact("$case/warnings[$i]/pageIndex", w.pageIndex, gw.req("pageIndex").asInt(), "pageIndex")
            rep.checkExact("$case/warnings[$i]/srcLabel", w.srcLabel, gw.req("srcLabel").asString(), "srcLabel")
        }
        plan.warnings.forEach { rep.notes += "warning ${it.code}/${it.pageIndex}: ${it.message}" }
        // 硬断言 E（§6.2 最后一行 + §9.5-3）：oneToOne=true ⇒ warnings 非空 ∧ 所有 scale == 1.0
        if (spec.oneToOne) {
            if (plan.warnings.isEmpty()) {
                rep.failures += "$case: oneToOne=true 但 warnings 为空（§9.5-3 不许静默）"
                hardOk = false
            }
            val bad = plan.sheets.flatMap { it.placements }.filter { it.scale != 1.0 }
            if (bad.isNotEmpty()) {
                rep.failures += "$case: oneToOne=true 但存在 scale≠1.0 的 placement（静默缩放，违 FR-221）：${bad.map { it.page.pageIndex }}"
                hardOk = false
            }
        }

        // ---- 硬断言 C'（I2 ①）：把 srcOrigin 置零 ⇒ ctm.e/f 必须变化
        if (originProbe.isNotEmpty()) {
            val zeroed = pages.map { it.copy(originXpt = 0.0, originYpt = 0.0) }
            val plan0 = LayoutEngine.plan(zeroed, spec)
            var sumE = 0.0
            var sumF = 0.0
            val deltas = ArrayList<String>()
            for (sh in plan.sheets) {
                for (pl in sh.placements) {
                    if (pl.page.originXpt == 0.0 && pl.page.originYpt == 0.0) continue
                    val other = plan0.sheets.flatMap { it.placements }
                        .firstOrNull { it.page.docIndex == pl.page.docIndex && it.page.pageIndex == pl.page.pageIndex }
                        if (other == null) {
                            rep.failures += "$case: I2 硬断言——origin 置零后页 ${pl.page.pageIndex} 没被放置，无法比对"
                            hardOk = false
                            continue
                        }
                        val de = pl.ctm.e - other.ctm.e
                        val df = pl.ctm.f - other.ctm.f
                        sumE += kotlin.math.abs(de)
                        sumF += kotlin.math.abs(df)
                        deltas += "page${pl.page.pageIndex}: Δe=${sci(de)} Δf=${sci(df)}"
                    }
                }
            if (sumE <= 1e-9 || sumF <= 1e-9) {
                rep.failures += "$case: I2 硬断言——把 srcOriginXpt/srcOriginYpt 置零后 ctm.e/f 没变化（Σ|Δe|=${sci(sumE)} Σ|Δf|=${sci(sumF)}），说明 ctm 没承载原点偏移"
                hardOk = false
            } else {
                rep.hard += "I2 origin probe：${originProbe.size} 个非零原点 placement，Σ|Δe|=${sci(sumE)} Σ|Δf|=${sci(sumF)}（${deltas.joinToString("; ")}）"
            }
        }

        // ---- I6 的显式期望值（不只依赖"与基准相等"，红的时候能直接指出页序反了）
        val expectSeq = mapOf("G01" to listOf(0, 1, 2, 3), "G02" to listOf(0, 2, 1, 3))
        expectSeq[case]?.let { want ->
            if (slotPageSeq != want) {
                rep.failures += "$case: I6 期望 slot→pageIndex=$want，实到 $slotPageSeq（order=${spec.order}）"
                hardOk = false
            }
        }
        if (case == "G03") {
            val last = plan.sheets.last()
            if (last.placements.size != 1 || last.placements[0].slot != 0 || last.placements[0].page.pageIndex != 4) {
                rep.failures += "$case: I6 末版必须只有 1 个 placement（slot=0、pageIndex=4），实到 ${last.placements.map { "${it.slot}/${it.page.pageIndex}" }}"
                hardOk = false
            }
        }
        if (case == "G10" && plan.sheets.first().placements.first().scale != 1.0) {
            hardOk = false
        }

        rep.hard.add(0, "I2/I3/I5 硬断言 ${if (hardOk) "全过" else "有红"}")
        return rep.ok()
    }

    /**
     * r6 的实测校准（brief §6.4）：`BigDecimal(HALF_EVEN)` 必须与 Python `round(v, 6)` 一致，
     * 而 `Math.round(v·1e6)/1e6`（HALF_UP）会在 `.5` 上错一位。
     * 取值 `j·2⁻⁷`（j ≡ 1 mod 4）在十进制第 6 位上是**精确的 .5 平局**——HALF_UP 与 HALF_EVEN 必然分叉。
     * verify.sh 的 `r6_rounding_calibration` 会把这里的输入与 `halfEven` 输出交给 python3 的 round() 复算。
     */
    private fun r6Calibration(): Map<String, Any?> {
        val tieValues = (1..17).filter { it % 4 == 1 }.map { it * 0.0078125 }     // j·2⁻⁷
        val realValues = listOf(2.065e-4, 4.093034330708661, 300.24509803921566, 11.338582677165356, -0.0, 0.4811747572815533)
        val rows = ArrayList<Map<String, Any?>>()
        var halfUpMismatches = 0
        for (v in tieValues + realValues) {
            val halfEven = r6(v)
            val halfUp = Math.round(v * 1e6) / 1e6
            if (halfUp != halfEven) halfUpMismatches++
            rows += linkedMapOf<String, Any?>("in" to v, "halfEven" to halfEven, "halfUp" to halfUp, "differs" to (halfUp != halfEven))
        }
        return linkedMapOf<String, Any?>(
            "mode" to "BigDecimal.setScale(6, HALF_EVEN)",
            "count" to rows.size,
            "halfUpWouldDiffer" to halfUpMismatches,
            "values" to rows,
        )
    }

    fun run(fixturesDir: String, goldenDir: String): Pair<Map<String, Any?>, Boolean> {
        val cases = (1..12).map { "G%02d".format(it) }
        val reports = ArrayList<CaseReport>()
        var passed = 0
        for (case in cases) {
            val rep = CaseReport(case)
            val ok = try {
                runCase(case, fixturesDir, goldenDir, rep)
            } catch (e: Exception) {
                rep.failures += "${case}: runner 自身失败 ${e::class.simpleName}: ${e.message}"
                false
            }
            if (ok) passed++
            reports += rep
        }
        val allOk = passed == cases.size
        val out = linkedMapOf<String, Any?>(
            "sprint" to "S2-P0",
            "runner" to "kotlin_engine_golden",
            "cases" to cases.size,
            "passedCases" to passed,
            "passed" to allOk,
            "tolerances" to linkedMapOf<String, Any?>(
                "sheetPt" to Tolerances.SHEET_PT,
                "scale" to Tolerances.SCALE,
                "ctmABCD" to Tolerances.CTM_ABCD,
                "ctmEF" to Tolerances.CTM_EF,
                "cell" to Tolerances.CELL,
                "rectSrc" to Tolerances.RECT_SRC,
            ),
            "caseDetails" to reports.map { it.toMap() },
            "r6Calibration" to r6Calibration(),
        )
        return out to allOk
    }
}

fun main(args: Array<String>) {
    var fixturesDir = "tests/fixtures"
    var goldenDir = "tests/golden"
    var jsonOut: String? = null
    var i = 0
    while (i < args.size) {
        when (args[i]) {
            "--fixtures" -> { fixturesDir = args[++i] }
            "--golden" -> { goldenDir = args[++i] }
            "--json" -> { jsonOut = args[++i] }
            else -> {
                System.err.println("未知参数 ${args[i]}（用法：--fixtures DIR --golden DIR --json OUT）")
                kotlin.system.exitProcess(2)
            }
        }
        i++
    }
    val (out, ok) = GoldenRunner.run(fixturesDir, goldenDir)
    val text = Json.write(out)
    if (jsonOut != null) File(jsonOut).writeText(text + "\n")
    println(text)
    // 人读摘要（verify.sh 的 detail 从 JSON 里取，这里只给人看）
    val details = out["caseDetails"].asList()
    for (d in details) {
        val m = d.asMap()
        println(String.format(
            Locale.ROOT, "%-5s ok=%-5s %s", m["case"].asString(), m["ok"].asBool().toString(),
            (m["failures"].asList().ifEmpty { listOf("ok") }.joinToString(" | ")).take(160),
        ))
    }
    kotlin.system.exitProcess(if (ok) 0 else 1)
}
