package com.networkprint.core

import java.io.File
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * `docs/layout-spec.md §11` 的 I1–I7 + G6 / G11 断言（S2-P0 的**可选层**，brief §6.5）。
 *
 * 效力（照 §6 I6 的表，不许读成笼统话）：这一层锁的是**当前引擎的行为**（当场执行当场红）；
 * 「基准语义」由 `tools/verify.sh` 的入库轨判据锁；「基准未被编辑」由 `golden_baseline_hash` 的常量锚点锁。
 * 语义门禁仍是 `kotlin_engine_golden`（无依赖 runner）：JUnit artifact 不可解析时
 * `kotlin_unit_tests` 必须显式记 skipped，不许沿用旧结论（workflow.md §9.y）。
 *
 * 输入 = `tests/fixtures/Gxx.json`（与 runner 同一份快照，不手抄数字）。
 */
class LayoutEngineInvariantTest {

    private val repoRoot: File by lazy {
        var d = File(System.getProperty("user.dir"))
        while (!File(d, "tests/fixtures/G01.json").isFile && d.parentFile != null) d = d.parentFile
        d
    }

    private fun case(name: String): Pair<LayoutSpec, List<SourcePage>> {
        val fx = Json.parse(File(repoRoot, "tests/fixtures/$name.json").readText()).asMap()
        val s = fx.req("layoutSpec").asMap()
        val spec = LayoutSpec(
            paper = Paper.Named(s.req("paper").asString()),
            up = s.req("up").asInt(),
            order = PageOrder.valueOf(s.req("order").asString().uppercase(java.util.Locale.ROOT)),
            orientation = PaperOrientation.valueOf(s.req("orientation").asString().uppercase(java.util.Locale.ROOT)),
            rotate = RotateMode.valueOf(s.req("rotate").asString().uppercase(java.util.Locale.ROOT)),
            oneToOne = s.req("oneToOne").asBool(),
            allowUpscale = s.req("allowUpscale").asBool(),
            marginMm = s.req("marginMm").asDouble(),
            gutterMm = s.req("gutterMm").asDouble(),
        )
        val pages = fx.req("sourcePages").asList().map { raw ->
            val p = raw.asMap()
            SourcePage(
                p.req("docIndex").asInt(), p.req("pageIndex").asInt(), p.req("srcLabel").asString(),
                p.req("widthPt").asDouble(), p.req("heightPt").asDouble(),
                p.req("originXpt").asDouble(), p.req("originYpt").asDouble(), p.req("rotate").asInt(),
            )
        }
        return spec to pages
    }

    private fun planOf(name: String): Plan = LayoutEngine.plan(case(name).second, case(name).first)

    private fun close(tag: String, got: Double, want: Double, tol: Double) {
        assertTrue(kotlin.math.abs(got - want) <= tol, "$tag: |$got − $want| > $tol")
    }

    @Test
    fun i1SheetSizeEqualsPaper() {
        val a4 = Papers.byName.getValue("a4")
        for (name in listOf("G01", "G04", "G09")) {
            for (s in planOf(name).sheets) {
                val expected = if (s.landscape) a4.second to a4.first else a4.first to a4.second
                close("$name sheet${s.sheetIndex}.widthPt", s.widthPt, expected.first, 1e-9)
                close("$name sheet${s.sheetIndex}.heightPt", s.heightPt, expected.second, 1e-9)
                assertEquals(s.widthPt > s.heightPt, s.landscape, "$name landscape 必须等于 widthPt > heightPt")
            }
        }
    }

    @Test
    fun i2CtmCarriesSourceOrigin() {
        val (spec, pages) = case("G08")
        val withOrigin = LayoutEngine.plan(pages, spec)
        val zeroed = LayoutEngine.plan(pages.map { it.copy(originXpt = 0.0, originYpt = 0.0) }, spec)
        for (pl in withOrigin.sheets.first().placements) {
            val other = zeroed.sheets.flatMap { it.placements }
                .first { it.page.docIndex == pl.page.docIndex && it.page.pageIndex == pl.page.pageIndex }
            assertNotEquals(pl.ctm.e, other.ctm.e, 0.0, "srcOrigin 置零后 ctm.e 必须变化（I2）")
            assertNotEquals(pl.ctm.f, other.ctm.f, 0.0, "srcOrigin 置零后 ctm.f 必须变化（I2）")
            val px = pl.ctm.mapX(pl.page.originXpt, pl.page.originYpt)
            val py = pl.ctm.mapY(pl.page.originXpt, pl.page.originYpt)
            assertTrue(
                px >= pl.cell.x - 1e-4 && px <= pl.cell.x + pl.cell.w + 1e-4 &&
                    py >= pl.cell.y - 1e-4 && py <= pl.cell.y + pl.cell.h + 1e-4,
                "ctm 作用在 (ox,oy)=($px,$py) 必须落在 cell ${pl.cell} 内（I2 的「纸面空白格」防线）",
            )
        }
    }

    @Test
    fun i3ScaleCappedAndG10ExactlyOne() {
        for (name in listOf("G08", "G09", "G10", "G11")) {
            val (spec, _) = case(name)
            if (!spec.allowUpscale) {
                for (pl in planOf(name).sheets.flatMap { it.placements }) {
                    assertTrue(pl.scale <= 1.0, "$name slot${pl.slot} scale=${pl.scale} > 1.0（I3）")
                }
            }
        }
        assertEquals(1.0, planOf("G10").sheets.first().placements.first().scale, "G10 的 scale 必须恰好 1.0")
    }

    @Test
    fun i4OrientationFidelityBeatsScale() {
        val sheet = planOf("G04").sheets.first()
        assertTrue(sheet.landscape, "G4 必须自动切横向纸")
        for (pl in sheet.placements) assertEquals(0, pl.rotateCw, "G4 的幻灯片不许竖过来塞格（FR-222）")
        close("G4 minScale", sheet.minScale ?: 0.0, 0.426673, 1e-6)
    }

    @Test
    fun i5RotateIsMultipliedIntoCtm() {
        for (pl in planOf("G07").sheets.first().placements) {
            assertEquals(90, pl.rotateCw, "源页 /Rotate 90 必须写进 ctm（I5）")
            val want = LayoutEngine.placeMatrix(pl.rotateCw, pl.scale, pl.ctm.e, pl.ctm.f)
            assertEquals(r6(want.a), r6(pl.ctm.a), 1e-9, "ctm.a")
            assertEquals(r6(want.b), r6(pl.ctm.b), 1e-9, "ctm.b")
            assertEquals(r6(want.c), r6(pl.ctm.c), 1e-9, "ctm.c")
            assertEquals(r6(want.d), r6(pl.ctm.d), 1e-9, "ctm.d")
        }
    }

    @Test
    fun i6SlotMappingAndLastSheetNoBackfill() {
        fun seq(name: String) = planOf(name).sheets.flatMap { sh -> sh.placements.sortedBy { it.slot }.map { it.page.pageIndex } }
        assertEquals(listOf(0, 1, 2, 3), seq("G01"), "G1 across")
        assertEquals(listOf(0, 2, 1, 3), seq("G02"), "G2 down（列主序）")
        assertNotEquals(seq("G01"), seq("G02"), "两条 order 断言不许互相抵消（§6 I6 的反例）")

        for (name in listOf("G01", "G02", "G03", "G12")) {
            val (spec, _) = case(name)
            val margin = spec.marginMm * MM
            val gutter = spec.gutterMm * MM
            for (s in planOf(name).sheets) {
                for (k in s.cells.indices) {
                    val c = s.cells[k]
                    close("$name cells[$k].x", c.x, margin + (k % s.cols) * (s.cellWPt + gutter), 1e-5)
                    close("$name cells[$k].y", c.y, s.heightPt - margin - (k / s.cols + 1) * s.cellHPt, 1e-5)
                }
                for (pl in s.placements) {
                    close("$name slot${pl.slot}.cell.x", pl.cell.x, margin + (pl.slot % s.cols) * (s.cellWPt + gutter), 1e-5)
                    close("$name slot${pl.slot}.cell.y", pl.cell.y, s.heightPt - margin - (pl.slot / s.cols + 1) * s.cellHPt, 1e-5)
                }
            }
        }

        val g3 = planOf("G03")
        assertEquals(2, g3.sheets.size, "G3 应为 2 版")
        val last = g3.sheets.last()
        assertEquals(1, last.placements.size, "末版只许 1 个 placement（不回填）")
        assertEquals(0, last.placements.first().slot, "末版从左上格开始")
        assertEquals(4, last.placements.first().page.pageIndex, "末版放的是第 5 页（0-based 4）")
        assertEquals(listOf(0, 1, 2, 3, 4), g3.sheets.flatMap { it.placements.map { p -> p.page.pageIndex } }.sorted(), "不许从别的版借页")
    }

    @Test
    fun i7AutoOrientationSwitchesToLandscape() {
        for (name in listOf("G04", "G05")) assertTrue(planOf(name).sheets.first().landscape, "$name 必须横向（I7）")
    }

    @Test
    fun g6PerSheetSolveNoClipping() {
        val mins = planOf("G06").sheets.map { r6(it.minScale ?: 0.0) }
        assertTrue(mins.size >= 2 && mins.toSet().size == mins.size, "各版 minScale 必须互不相同：$mins")
        for (s in planOf("G06").sheets) {
            for (pl in s.placements) {
                assertTrue(pl.fitsInCell(), "G6 slot${pl.slot} 越格（有裁剪风险）")
            }
        }
    }

    @Test
    fun g11OneToOneMustWarnNotShrink() {
        val plan = planOf("G11")
        assertTrue(plan.warnings.isNotEmpty(), "1:1 放不下必须记 warning（FR-221 不许静默）")
        assertEquals("one-to-one-does-not-fit", plan.warnings.first().code, "warning code（§7.2）")
        for (pl in plan.sheets.flatMap { it.placements }) {
            assertEquals(1.0, pl.scale, "oneToOne=true 不许产出 scale≠1.0 的 placement")
        }
        assertTrue(plan.sheets.first().placements.first().fitsInCell().not(), "G11 的 rect 本来就出格，基准如实记录（§9.5-2）")
    }
}
