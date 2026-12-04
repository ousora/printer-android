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

/** `--fixtures / --golden / --json` 跑完用例清单里的全部用例后的契约输出（brief §6.1 / §6.7）。 */
object GoldenRunner {

    private fun readJson(path: String): Map<String, Any?> = Json.parse(File(path).readText()).asMap()

    /**
     * 跑哪些用例**不写在代码里**（S2-P0b §R-3）：唯一权威是 `tools/gen_golden.sh` 的 `^gen ` 行，
     * 机械派生的 `manifest.txt`（每行 `GNN <TAB> 参数串`）躺在基准目录里，runner 只读它。
     * 清单缺失/为空/有重复一律抛：退化成「硬编码 12 条」正是本 runner 要防的那类假绿。
     */
    private fun caseListFromManifest(goldenDir: String): List<String> {
        val manifest = File(goldenDir, "manifest.txt")
        if (!manifest.isFile) {
            throw IllegalStateException(
                "$goldenDir/manifest.txt 不存在：用例清单只有一个权威（tools/gen_golden.sh 的 ^gen 行），不许回退到写死的用例序号"
            )
        }
        val cases = manifest.readLines().filter { it.isNotBlank() }.map { it.split('\t')[0].trim() }
        if (cases.isEmpty()) {
            throw IllegalStateException("$goldenDir/manifest.txt 是空的：零用例不许被当成「跑过了」")
        }
        if (cases.size != cases.distinct().size) {
            throw IllegalStateException("$goldenDir/manifest.txt 有用例 id 重复：${cases.groupBy { it }.filterValues { it.size > 1 }.keys}")
        }
        val idPattern = Regex("G\\d{2}")
        val bad = cases.filterNot { idPattern.matches(it) }
        if (bad.isNotEmpty()) {
            throw IllegalStateException("$goldenDir/manifest.txt 里有不合命名的用例 id：$bad")
        }
        return cases.sorted()
    }

    /** `Paper` → JSON 里的纸名字符串（基准侧的 `paper` 字段是名，`Paper.Custom` 没有名）。 */
    private fun paperLabel(paper: Paper): String = when (paper) {
        is Paper.Named -> paper.name
        is Paper.Custom -> "custom-${paper.widthMm}x${paper.heightMm}"
    }

    private fun fixtureToSpec(fx: Map<String, Any?>): Pair<LayoutSpec, List<SourcePage>> {
        val s = fx.req("layoutSpec").asMap()
        val spec = LayoutSpec(
            paper = Paper.Named(s.req("paper").asString()),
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
        rep.checkExact("$case/paper", paperLabel(spec.paper), gold.req("paper").asString(), "paper")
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

        val paper = Papers.resolve(spec.paper)
        // I1：页尺寸必须是该纸张的两个取向之一。强制方向时它只包含**选定的那一个**
        // （layout-spec §3.1 的 2026-12-04 修正）；「选的是哪一个」由判据 orientation_forced_literals 锁。
        val wantSizes = LayoutEngine.paperSizes(paper, spec.orientation)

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
            val asPaper = wantSizes.firstOrNull { it.first == sh.widthPt && it.second == sh.heightPt }
            if (asPaper == null) {
                rep.failures += "$tag: 页尺寸 (${sh.widthPt}, ${sh.heightPt}) 不在纸张 ${paperLabel(spec.paper)} 按 orientation=${spec.orientation.name.lowercase(Locale.ROOT)} 选定的尺寸里（I1）"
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

        // ---- 硬断言 C'（I2 ①）：把 srcOrigin 置零 ⇒ **每一条** placement 的 ctm.e/f 都必须变化
        // （2026-12-04 BL-9 裁定：旧的 Σ|Δe| 判法会被一条大 Δ 洗掉其余的小 Δ——只对 page0 丢原点的注入
        // 今天会被 Σ 判「过」。Σ 只留作 detail 汇总。）
        if (originProbe.isNotEmpty()) {
            val zeroed = pages.map { it.copy(originXpt = 0.0, originYpt = 0.0) }
            val plan0 = LayoutEngine.plan(zeroed, spec)
            val flat0 = plan0.sheets.flatMap { it.placements }
            var sumE = 0.0
            var sumF = 0.0
            var minAbsE = Double.POSITIVE_INFINITY
            var minAbsF = Double.POSITIVE_INFINITY
            var probed = 0
            var probeRed = 0
            val deltas = ArrayList<String>()
            for (sh in plan.sheets) {
                for (pl in sh.placements) {
                    if (pl.page.originXpt == 0.0 && pl.page.originYpt == 0.0) continue
                    val other = flat0.firstOrNull { it.page.docIndex == pl.page.docIndex && it.page.pageIndex == pl.page.pageIndex }
                    if (other == null) {
                        rep.failures += "$case: I2 硬断言——origin 置零后页 ${pl.page.pageIndex} 没被放置，无法比对"
                        hardOk = false
                        continue
                    }
                    val de = pl.ctm.e - other.ctm.e
                    val df = pl.ctm.f - other.ctm.f
                    val ptag = "$case/sheet${sh.sheetIndex}/slot${pl.slot}/page${pl.page.pageIndex}"
                    probed++
                    sumE += kotlin.math.abs(de)
                    sumF += kotlin.math.abs(df)
                    minAbsE = minOf(minAbsE, kotlin.math.abs(de))
                    minAbsF = minOf(minAbsF, kotlin.math.abs(df))
                    deltas += "$ptag: Δe=${sci(de)} Δf=${sci(df)}"
                    if (kotlin.math.abs(de) <= 1e-9 || kotlin.math.abs(df) <= 1e-9) {
                        probeRed++
                        rep.failures += "$ptag: I2 硬断言——该 placement 的 ctm.e/f 不随 srcOrigin 变化（Δe=${sci(de)} Δf=${sci(df)}，阈值 1e-9），ctm 没承载原点偏移"
                        hardOk = false
                    }
                }
            }
            if (probeRed == 0) {
                rep.hard += "I2 origin probe：$probed 个非零原点 placement 逐条通过（${deltas.joinToString("; ")}）；汇总 Σ|Δe|=${sci(sumE)} Σ|Δf|=${sci(sumF)} min|Δe|=${sci(minAbsE)} min|Δf|=${sci(minAbsF)}"
            } else {
                rep.hard += "I2 origin probe：$probed 个非零原点 placement 里 $probeRed 条不随 srcOrigin 变化（逐条判定，Σ 只作汇总：Σ|Δe|=${sci(sumE)} Σ|Δf|=${sci(sumF)} min|Δe|=${sci(minAbsE)} min|Δf|=${sci(minAbsF)}）"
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

    // ==================== 行为字面量（2026-12-04 裁定：verify r1 的 BL-1/2/3/4/5/6/7/8 修法）====================
    //
    // 12 条老基准的 `gutterMm` 全 = 0、纸名只有 a4；基准 v2（S2-P0b）把**强制方向 / rotate=auto / cap=+∞**
    // 补成了端到端用例（G18 / G18 / G13），但 gutter≠0 / 非 a4 纸名 / 枚举顺序 / 并列方向 / 放大侧的具体数值
    // 在基准上仍然只到「跑过了」而不到「数值对不对」。这些分支以前在端到端比对上结构上不可观测
    // （verify r1 注入 b1/b3/b4/b4b/b5/o1/o2/o3 全部仍全绿；verify r2 的 B4-1 又证了 `cap=+∞` 分支同样零覆盖）。
    // 这一段用**固定合成输入**把引擎的这些分支跑一遍，结果原样吐进 JSON；**期望字面量不在这里**——
    // 它们由 verify.sh 按 `docs/layout-spec.md` §0.1（纸名表）/ §2.1（格子公式）/ §3.1（枚举顺序）/ §3.2（extras）
    // 手算持有，因此 `tests/golden` 不是这些数字的来源（效力：锁引擎行为，不是锁基准语义）。
    // 数值一律 `r6` 量化（与基准侧同一把尺子），verify.sh 按 1e-6 档比。

    /** 合成源页：n 张 `w×h` pt 的页，原点 (0,0)、无 `/Rotate`（不模拟 trim，原点偏移由 G08/G09 的基准覆盖）。 */
    private fun synthPages(w: Double, h: Double, n: Int): List<SourcePage> =
        (0 until n).map { SourcePage(0, it, "synth-${it + 1}", w, h, 0.0, 0.0, 0) }

    private fun synthSpec(
        paper: String, up: Int, orientation: PaperOrientation, rotate: RotateMode,
        marginMm: Double = 4.0, gutterMm: Double = 0.0, order: PageOrder = PageOrder.ACROSS,
    ): LayoutSpec = LayoutSpec(
        paper = Paper.Named(paper), up = up, order = order, orientation = orientation, rotate = rotate,
        trim = false, trimInsetMm = 1.0, reverse = false, oneToOne = false, allowUpscale = false,
        marginMm = marginMm, gutterMm = gutterMm,
    )

    /** 跑一遍 `plan()`：抛错也是**可断言的行为**，所以记 `threw` 而不是让 runner 挂掉。 */
    private fun planCase(id: String, pages: List<SourcePage>, spec: LayoutSpec): Map<String, Any?> {
        val head = linkedMapOf<String, Any?>(
            "id" to id,
            "paper" to paperLabel(spec.paper),
            "up" to spec.up,
            "order" to spec.order.name.lowercase(Locale.ROOT),
            "orientation" to spec.orientation.name.lowercase(Locale.ROOT),
            "rotate" to spec.rotate.name.lowercase(Locale.ROOT),
            "allowUpscale" to spec.allowUpscale,          // 开关必须回显：否则“同一开关跑两次”也能凑出两个结果
            "marginMm" to spec.marginMm,
            "gutterMm" to spec.gutterMm,
            "srcPages" to "${pages.size}x${r6(pages.first().widthPt)}x${r6(pages.first().heightPt)}",
        )
        val plan = try {
            LayoutEngine.plan(pages, spec)
        } catch (e: LayoutFailure) {
            return head + linkedMapOf<String, Any?>("threw" to true, "exception" to "${e::class.simpleName}: ${e.message}")
        }
        val sh = plan.sheets.first()
        return head + linkedMapOf<String, Any?>(
            "threw" to false,
            "sheets" to plan.sheets.size,
            "cols" to sh.cols,
            "rows" to sh.rows,
            "widthPt" to r6(sh.widthPt),
            "heightPt" to r6(sh.heightPt),
            "landscape" to sh.landscape,
            "cellWPt" to r6(sh.cellWPt),
            "cellHPt" to r6(sh.cellHPt),
            "minScale" to r6(sh.minScale ?: Double.NaN),
            // cells 按物理格号升序，下标 == slot（§2.1）
            "cells" to sh.cells.map { listOf(r6(it.x), r6(it.y), r6(it.w), r6(it.h)) },
            "placements" to sh.placements.map { pl ->
                linkedMapOf<String, Any?>(
                    "slot" to pl.slot,
                    "pageIndex" to pl.page.pageIndex,
                    "rotateCw" to pl.rotateCw,
                    "scale" to r6(pl.scale),
                )
            },
        )
    }

    /** 直接断言 `layoutOptions()` 的候选序列（§3.1 的规范顺序是规范的一部分，不是实现细节）。 */
    private fun optionSequence(
        id: String, paperLabel: String, up: Int, paper: Pair<Double, Double>, orientation: PaperOrientation,
    ): Map<String, Any?> {
        val cands = LayoutEngine.layoutOptions(up, paper, orientation)
        return linkedMapOf<String, Any?>(
            "id" to id,
            "paper" to paperLabel,
            "up" to up,
            "orientation" to orientation.name.lowercase(Locale.ROOT),
            "count" to cands.size,
            "cands" to cands.map { listOf(it.cols, it.rows, r6(it.sheetW), r6(it.sheetH)) },
        )
    }

    private fun behaviourExpectations(): Map<String, Any?> {
        val a4 = Papers.byName.getValue("a4")
        val a4Pages = synthPages(595.276, 841.890, 9)

        // orientation_forced_literals（BL-3 + BL-7）：强制方向必须选定尺寸，且**不许抛错**
        val orientationForced = listOf(
            planCase("OF-P4", a4Pages.take(4), synthSpec("a4", 4, PaperOrientation.PORTRAIT, RotateMode.NONE)),
            planCase("OF-L4", a4Pages.take(4), synthSpec("a4", 4, PaperOrientation.LANDSCAPE, RotateMode.NONE)),
            planCase("OF-A4", a4Pages.take(4), synthSpec("a4", 4, PaperOrientation.AUTO, RotateMode.NONE)),
        )
        // gutter_literals（BL-1/2）：gutter=5mm 的格子坐标必须带 gutter；基准里 gutter 恒 0
        val gutter = listOf(
            planCase("GU-4", a4Pages.take(4), synthSpec("a4", 4, PaperOrientation.AUTO, RotateMode.NONE, gutterMm = 5.0)),
            planCase("GU-9", a4Pages, synthSpec("a4", 9, PaperOrientation.AUTO, RotateMode.NONE, gutterMm = 5.0)),
        )
        // rotate_auto_literals（BL-4/5）：FR-208 的「为塞进而旋转」分支，auto 必须与 none 分叉
        val slide = listOf(synthSpec("a4", 1, PaperOrientation.PORTRAIT, RotateMode.AUTO),
            synthSpec("a4", 1, PaperOrientation.PORTRAIT, RotateMode.NONE),
            synthSpec("a4", 4, PaperOrientation.PORTRAIT, RotateMode.AUTO),
            synthSpec("a4", 4, PaperOrientation.PORTRAIT, RotateMode.NONE))
        val rotateAuto = listOf(
            planCase("RA-1a", synthPages(720.0, 540.0, 1), slide[0]),
            planCase("RA-1n", synthPages(720.0, 540.0, 1), slide[1]),
            planCase("RA-4a", synthPages(720.0, 540.0, 4), slide[2]),
            planCase("RA-4n", synthPages(720.0, 540.0, 4), slide[3]),
        )
        // paper_table_literals（BL-6）：§0.1 纸名表是闭集，8 个纸名今天在基准上零覆盖
        val paperTable = Papers.byName.keys.sorted().map { name ->
            val wh = Papers.byName.getValue(name)
            linkedMapOf<String, Any?>("name" to name, "widthPt" to r6(wh.first), "heightPt" to r6(wh.second))
        }
        // layout_options_sequence（BL-8）：长度 + (cols,rows) + 每个候选的纸张尺寸（纵向块整体在前）
        // up=3 也在这一列：它是 §0.1 合法档位 {1,2,4,6,9} 之外的档位，整除筛探针只活在**合成轨**
        // （S2-P0b verify r1 的 B-2 裁定 + layout-spec §0.4）：入库基准不收非规格输入，但探针不丢。
        val sequences = ArrayList<Map<String, Any?>>()
        for (up in listOf(2, 3, 4, 6, 9)) sequences += optionSequence("LO-$up", "a4", up, a4, PaperOrientation.AUTO)
        sequences += optionSequence("LO-P4", "a4", 4, a4, PaperOrientation.PORTRAIT)
        sequences += optionSequence("LO-L4", "a4", 4, a4, PaperOrientation.LANDSCAPE)
        sequences += optionSequence("LO-SQ4", "synth-612x612", 4, 612.0 to 612.0, PaperOrientation.AUTO)   // 正方形 ⇒ 两向去重
        // tie_prefers_first_candidate（BL-8）：两个候选 key 相等（都被 100% 封顶）时必须取枚举里先出现的那个
        val tie = planCase("TIE-L2", synthPages(300.0, 300.0, 2), synthSpec("letter", 2, PaperOrientation.AUTO, RotateMode.NONE))
        // upscale_literals（verify r2 的 B4-1 裁定）：`cap = allowUpscale ? +∞ : 1.0` 的 +∞ 分支在
        // 12 基准 + 原六条字面量上恒为 false ⇒ 把 cap 写死 1.0 或删掉 upscale 分支今天零红。
        // 同一份合成输入跑两次（开关 off/on），期望字面量在 verify.sh 按 §2.1/§I3 手算持有。
        val up1 = synthSpec("a4", 1, PaperOrientation.AUTO, RotateMode.NONE)
        val up2 = synthSpec("a4", 2, PaperOrientation.AUTO, RotateMode.NONE)
        val upscale = listOf(
            planCase("UP1-off", synthPages(300.0, 300.0, 1), up1),
            planCase("UP1-on", synthPages(300.0, 300.0, 1), up1.copy(allowUpscale = true)),
            planCase("UP2-off", synthPages(100.0, 100.0, 2), up2),
            planCase("UP2-on", synthPages(100.0, 100.0, 2), up2.copy(allowUpscale = true)),
            // UP3：非正方形源页 ⇒ 两候选的 uncapped key 不再相等（纵 1.908663 < 横 2.730709）。
            // 只有这一对能抓「cap 只在产出阶段裁剪、没在每个候选上应用」（I3 原文）：那样 off 侧会选到横向。
            planCase("UP3-off", synthPages(300.0, 200.0, 1), up1),
            planCase("UP3-on", synthPages(300.0, 200.0, 1), up1.copy(allowUpscale = true)),
        )

        return linkedMapOf<String, Any?>(
            "note" to "输入是合成值，不读 tests/golden；期望字面量在 verify.sh 里按 docs/layout-spec.md 手算持有（效力 = 锁引擎行为，不是锁基准语义）",
            "orientationForced" to orientationForced,
            "gutter" to gutter,
            "rotateAuto" to rotateAuto,
            "paperTable" to paperTable,
            "layoutOptionsSequence" to sequences,
            "tieFirstCandidate" to tie,
            "upscale" to upscale,
        )
    }

    // ==================== S2-P1a 契约字面量（brief §6.1–§6.4）====================
    //
    // 判据 2–8 的**实测值通道**。期望值不在这里（workflow.md §9.y）：`tools/verify.sh` 的 S2-P1a 分支
    // 按 docs/layout-spec.md §0.1 / §1 第 3/6/8 条 / §7.2 + `tools/nup.py:157-163` 的公式手算持有。
    // 这一段的数值一律 **raw double**（不走 r6）：§6.1–§6.4 的档是 1e-9 / 1e-12，量化到 6 位会把
    // 1e-7 级的偏差藏起来。输入全是合成的，不读 tests/golden（效力 = 锁字面量行为，第四类）。

    /**
     * 抛错也是可断言的行为：把「抛了什么 + code + message」吐成 JSON，而不是让 runner 挂掉。
     * `message` 也进产物：verify.sh 比的是**哪一句 `require` 炸的**，不是「有个 IllegalArgumentException」——
     * 否则 `up=0` 会被 `chunked(0)` 的偶发 IAE 假装成绿（brief §8 ⑧ 的反面）。四个字段永远齐在。
     */
    private fun probe(id: String, block: () -> Unit): Map<String, Any?> =
        try {
            block()
            linkedMapOf<String, Any?>(
                "id" to id, "threw" to false, "exception" to null, "code" to null, "message" to null,
            )
        } catch (e: LayoutFailure) {
            // `cause` 是契约的一部分（brief §6 判据 2：推导校验的 no-layout 不许被吞）：内层 LayoutFailure
            // 的 code 必须能被 gate 读到，否则「保留了 cause」只是一句注释。
            val cause = e.cause as? LayoutFailure
            linkedMapOf<String, Any?>(
                "id" to id, "threw" to true, "exception" to "LayoutFailure", "code" to e.code,
                "message" to e.message,
                "causeClass" to if (e.cause == null) null else e.cause!!::class.simpleName,
                "causeCode" to cause?.code,
            )
        } catch (e: IllegalArgumentException) {
            // brief §7 第 2 条：调用方 bug 走 IllegalArgumentException，没有 code，不许被降级成 warning
            linkedMapOf<String, Any?>(
                "id" to id, "threw" to true, "exception" to "IllegalArgumentException", "code" to null,
                "message" to e.message,
            )
        }

    /** 墨迹盒按 `nup.py: gs_bboxes()` 的四元组 `(x0, y0, x1, y1)` 给（brief §6.1 的 ink 列同一形状）。 */
    private fun inkRect(x0: Double, y0: Double, x1: Double, y1: Double): RectPt = RectPt(x0, y0, x1 - x0, y1 - y0)

    private fun rectCase(id: String, media: RectPt, ink: RectPt?, insetPt: Double): Map<String, Any?> {
        val got = resolveSourceRect(media, ink, insetPt)
        return linkedMapOf<String, Any?>(
            "id" to id,
            "media" to listOf(media.x, media.y, media.w, media.h),
            "ink" to (if (ink == null) null else listOf(ink.x, ink.y, ink.x + ink.w, ink.y + ink.h)),
            "insetPt" to insetPt,
            "rect" to (if (got == null) null else listOf(got.x, got.y, got.w, got.h)),
        )
    }

    private fun printerMaxCase(id: String, wPt: Double, hPt: Double): Map<String, Any?> = linkedMapOf<String, Any?>(
        "id" to id, "widthPt" to wPt, "heightPt" to hPt, "ok" to checkPrinterMax(wPt, hPt),
    )

    /** 手建 Plan（判据 7 不经过求解器：`equivalentFontSize` 是 [Plan] 自己的方法，layout-spec §11 第 10 条）。 */
    private fun planWithScales(scales: List<Double>): Plan {
        val sheets = scales.mapIndexed { i, s ->
            val page = SourcePage(0, i, "eq-$i", 100.0, 100.0, 0.0, 0.0, 0)
            val cell = RectPt(4.0, 4.0, 108.0, 108.0)
            val (rect, ctm) = LayoutEngine.centeredInCell(page, cell, s, 0)
            Sheet(
                sheetIndex = i + 1, cols = 1, rows = 1, widthPt = 116.0, heightPt = 116.0,
                cells = listOf(cell),
                placements = listOf(Placement(page, 0, 0, s, 0, cell, rect, ctm)),
            )
        }
        return Plan(sheets, emptyList())
    }

    private fun fontCase(id: String, plan: Plan, bodyPt: Double): Map<String, Any?> = linkedMapOf<String, Any?>(
        "id" to id,
        "bodyPt" to bodyPt,
        "scales" to plan.sheets.flatMap { it.placements }.map { it.scale },
        "fontSizePt" to plan.equivalentFontSize(bodyPt),
    )

    private fun contractExpectations(): Map<String, Any?> {
        val oneA4 = synthPages(595.276, 841.890, 1)

        // 判据 2 `api_failure_codes`：§7.2 闭集的五个可达性（输入尺寸全部合法，红只能来自 code）
        val apiFailureCodes = listOf(
            probe("unknown-paper") { LayoutEngine.plan(oneA4, LayoutSpec(paper = Paper.Named("a3"))) },
            probe("empty-pages") { LayoutEngine.plan(emptyList(), LayoutSpec()) },
            probe("margin-200mm") { LayoutEngine.plan(oneA4, LayoutSpec(marginMm = 200.0)) },
            probe("one-to-one-throw") {
                LayoutEngine.plan(oneA4, LayoutSpec(up = 4, oneToOne = true), OneToOnePolicy.THROW)
            },
            // 第 5 格（review r2 第 3 条）：margin=200mm 时 1:1 的失败来自**推导校验**（格尺寸 ≤ 0），
            // 不是「页塞不下」⇒ code 必须是 no-layout，不许被 THROW 分支洗成 one-to-one-does-not-fit。
            probe("margin-200mm-one-to-one-throw") {
                LayoutEngine.plan(oneA4, LayoutSpec(up = 4, oneToOne = true, marginMm = 200.0), OneToOnePolicy.THROW)
            },
            // 第 6 格（backlog「S2-P1a 剩余债」第 2 条 / brief §7 H6）：**混合尺寸**——100×100mm 能塞进 up=4 的格,
            // A4 尾部单页塞不下。旧实现不在 planGroups 分诊，它到 solveSheet 才以「候选全灭」的名义抛
            // no-layout；H6 后必须与第 4 格同一个 code（cause 仍是内层 no-layout）。
            probe("mixed-size-tail-one-to-one-throw") {
                val mixed = synthPages(100.0 * MM, 100.0 * MM, 1) + oneA4
                LayoutEngine.plan(mixed, LayoutSpec(up = 4, oneToOne = true), OneToOnePolicy.THROW)
            },
        )

        // 判据 3 `one_to_one_policy_split`：**同一份输入**跑两条策略（A4 纵页放 A4 的 up=4 版，1:1）。
        // 两格都回显 `input`：verify.sh 逐字比两个 input 相等 ⇒ 「分叉来自策略，不是来自两份输入」是机械可验的。
        val splitSpec = LayoutSpec(paper = Paper.Named("a4"), up = 4, oneToOne = true)
        val splitInput = linkedMapOf<String, Any?>(
            "paper" to paperLabel(splitSpec.paper),
            "up" to splitSpec.up,
            "oneToOne" to splitSpec.oneToOne,
            "order" to splitSpec.order.name.lowercase(Locale.ROOT),
            "orientation" to splitSpec.orientation.name.lowercase(Locale.ROOT),
            "rotate" to splitSpec.rotate.name.lowercase(Locale.ROOT),
            "allowUpscale" to splitSpec.allowUpscale,
            "marginMm" to splitSpec.marginMm,
            "gutterMm" to splitSpec.gutterMm,
            "srcPages" to "1x595.276x841.89",
        )
        val policySplit = ArrayList<Map<String, Any?>>()
        for (policy in listOf(OneToOnePolicy.WARN, OneToOnePolicy.THROW)) {
            val label = policy.name.lowercase(Locale.ROOT)
            policySplit += try {
                val p = LayoutEngine.plan(oneA4, splitSpec, policy)
                linkedMapOf<String, Any?>(
                    "policy" to label, "threw" to false, "planProduced" to true, "input" to splitInput,
                    "sheets" to p.sheets.size,
                    "warningsSize" to p.warnings.size,
                    "warningCodes" to p.warnings.map { it.code },
                    "scales" to p.sheets.flatMap { s -> s.placements }.map { it.scale },
                )
            } catch (e: LayoutFailure) {
                linkedMapOf<String, Any?>(
                    "policy" to label, "threw" to true, "planProduced" to false, "input" to splitInput,
                    "exception" to "LayoutFailure", "code" to e.code,
                )
            } catch (e: IllegalArgumentException) {
                linkedMapOf<String, Any?>(
                    "policy" to label, "threw" to true, "planProduced" to false, "input" to splitInput,
                    "exception" to "IllegalArgumentException", "code" to null,
                )
            }
        }

        // 判据 4 `input_validation`：四格全部 IllegalArgumentException（brief §7 第 2 条：不是 LayoutFailure）
        val inputValidation = listOf(
            probe("widthPt=0") { LayoutEngine.plan(synthPages(0.0, 841.890, 1), LayoutSpec()) },
            probe("rotate=45") {
                LayoutEngine.plan(listOf(SourcePage(0, 0, "iv-rotate", 595.276, 841.890, 0.0, 0.0, 45)), LayoutSpec())
            },
            probe("up=0") { LayoutEngine.plan(oneA4, LayoutSpec(up = 0)) },
            probe("marginMm=-1") { LayoutEngine.plan(oneA4, LayoutSpec(marginMm = -1.0)) },
        )

        // 判据 5 `resolve_source_rect_literals`（§1 第 3 条；期望值按 nup.py 的公式手算）
        val a4Media = RectPt(0.0, 0.0, 595.276, 841.890)
        val smallMedia = RectPt(0.0, 0.0, 595.0, 841.0)
        val inset1mm = 1.0 * MM
        val sourceRect = listOf(
            rectCase("R1", a4Media, inkRect(10.0, 20.0, 110.0, 120.0), inset1mm),
            rectCase("R2", a4Media, null, inset1mm),
            rectCase("R3", a4Media, inkRect(10.0, 20.0, 10.0, 120.0), inset1mm),     // 退化：宽 0
            rectCase("R4", a4Media, inkRect(1000.0, 1000.0, 1100.0, 1100.0), inset1mm),  // 完全在页外
            rectCase("R5", smallMedia, inkRect(-1.0, 10.0, 100.0, 100.0), inset1mm),  // 超左边界 1pt < 2pt
            rectCase("R6", smallMedia, inkRect(-3.0, 10.0, 100.0, 100.0), inset1mm),  // 超 3pt ≥ 2pt → null
        )

        // 判据 6 `printer_max_literals`（§0.1 的 PRINTER_MAX，方向无关、闭区间）
        val printerMax = listOf(
            printerMaxCase("P1", 595.276, 841.890),
            printerMaxCase("P2", 841.890, 595.276),            // 横向 A4：方向无关的证据
            printerMaxCase("P3", 216.0 * MM, 355.6 * MM),     // 边界，闭区间 → true
            printerMaxCase("P4", 250.0 * MM, 250.0 * MM),     // min 边 250mm > 216mm → false
            printerMaxCase("P5", 300.0 * MM, 370.0 * MM),     // 长边 370mm > 355.6mm → false
        )

        // 判据 7 `equivalent_font_size_literals`（FR-225：bodyPt × min(scale)；空版按 1.0）
        val fontSize = listOf(
            fontCase("F1", planWithScales(listOf(0.284)), 24.0),
            fontCase("F2", planWithScales(listOf(1.0, 0.5)), 24.0),
            fontCase("F3", Plan(emptyList(), emptyList()), 24.0),
        )

        // 判据 8 `custom_paper_literals`（FR-205b：100×150mm 自定义纸 + 100×100mm 源页）
        val customSpec = LayoutSpec(paper = Paper.Custom(100.0, 150.0), up = 1, marginMm = 4.0, gutterMm = 0.0)
        val customResolve = Papers.resolve(customSpec.paper)
        val customSrcPt = 100.0 * MM
        val customPlan = LayoutEngine.plan(synthPages(customSrcPt, customSrcPt, 1), customSpec)
        val customSheet = customPlan.sheets.first()
        val customPaper = linkedMapOf<String, Any?>(
            // 输入回显（backlog「S2-P1a 剩余债」最后一行）：不回显时 gate 只能比「产物的数」，
            // 读不出「跑的是哪份输入」——custom 纸的任何改动都可能把输入一起换掉。
            "input" to linkedMapOf<String, Any?>(
                "paper" to paperLabel(customSpec.paper),
                "up" to customSpec.up,
                "order" to customSpec.order.name.lowercase(Locale.ROOT),
                "orientation" to customSpec.orientation.name.lowercase(Locale.ROOT),
                "rotate" to customSpec.rotate.name.lowercase(Locale.ROOT),
                "oneToOne" to customSpec.oneToOne,
                "allowUpscale" to customSpec.allowUpscale,
                "marginMm" to customSpec.marginMm,
                "gutterMm" to customSpec.gutterMm,
                "srcCount" to 1,
            ),
            "resolveWPt" to customResolve.first,
            "resolveHPt" to customResolve.second,
            "srcWPt" to customSrcPt,
            "srcHPt" to customSrcPt,
            "sheetWPt" to customSheet.widthPt,
            "sheetHPt" to customSheet.heightPt,
            "landscape" to customSheet.landscape,
            "cellWPt" to customSheet.cellWPt,
            "scale" to customSheet.placements.first().scale,
            "zeroWidth" to probe("custom-zero-width") {
                LayoutEngine.plan(oneA4, LayoutSpec(paper = Paper.Custom(0.0, 150.0)))
            },
        )

        return linkedMapOf<String, Any?>(
            "note" to "输入是合成值；期望字面量在 tools/verify.sh 的 S2-P1a 分支里按 layout-spec 手算持有（§9.y）。数值 raw double，不 r6 量化",
            "apiFailureCodes" to apiFailureCodes,
            "oneToOnePolicySplit" to policySplit,
            "inputValidation" to inputValidation,
            "sourceRect" to sourceRect,
            "printerMax" to printerMax,
            "fontSize" to fontSize,
            "customPaper" to customPaper,
        )
    }

    fun run(fixturesDir: String, goldenDir: String): Pair<Map<String, Any?>, Boolean> {
        val cases = caseListFromManifest(goldenDir)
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
            "caseList" to cases,                       // 回显读到的清单：gate 拿它与 manifest.txt 逐字比
            "caseListSource" to "$goldenDir/manifest.txt",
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
            "behaviourExpectations" to behaviourExpectations(),
            "contractExpectations" to contractExpectations(),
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
