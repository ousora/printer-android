package com.networkprint.core

import java.math.BigDecimal
import java.math.RoundingMode

/** 版面坐标里的轴对齐矩形（pt，原点左下、y 向上；layout-spec §0.2）。 */
data class RectPt(val x: Double, val y: Double, val w: Double, val h: Double)

/**
 * PDF `cm` 六元组 `[a b c d e f]`，作用于**行向量** `[x y 1]`（layout-spec §0.3）。
 * 六元组顺序与 PDF 一致，不许自己换排法。
 */
data class Ctm(val a: Double, val b: Double, val c: Double, val d: Double, val e: Double, val f: Double) {
    fun mapX(x: Double, y: Double): Double = a * x + c * y + e
    fun mapY(x: Double, y: Double): Double = b * x + d * y + f
}

/** pt/mm（layout-spec §0.1）：所有对外参数用 mm，内部几何一律用 pt。 */
const val MM: Double = 72.0 / 25.4

/** 纸名 → (宽pt, 高pt)，纵向定义、横向由交换得到（layout-spec §0.1）。 */
object Papers {
    /**
     * 数值写法与 `tools/nup.py:PAPERS` 逐字同式（`595.276 * MM / MM` 而不是直接写常量）：
     * 基准里的 `sheets[].widthPt/heightPt` 就是这些表达式算出来的，换一种写法会在 1e-9 档（I1）上抖位。
     */
    val byName: Map<String, Pair<Double, Double>> = mapOf(
        "a4" to (595.276 * MM / MM to 841.890 * MM / MM),   // 210x297
        "a5" to (419.528 to 595.276),                        // 148x210
        "a6" to (297.638 to 419.528),                        // 105x148
        "b5" to (515.906 to 728.504),                        // JIS B5 182x257
        "b6" to (362.268 to 515.906),                        // JIS B6 128x182
        "letter" to (612.0 to 792.0),
        "legal" to (612.0 to 1008.0),
        "executive" to (540.0 to 720.0),
        "16k" to (185 * MM to 260 * MM),                     // 国产 16 开
    )
}

/**
 * 基准侧的浮点量化器：固定 6 位小数（layout-spec §9.6）。
 * 与 Python `round(v, 6)` 对齐 = **HALF_EVEN**（brief §6.4）。`Math.round` 是 HALF_UP，
 * 在 `.5` 上会错一位——`GoldenRunner` 的 `r6Calibration` 就是这条的实测校准证据。
 */
fun r6(v: Double): Double = BigDecimal(v).setScale(6, RoundingMode.HALF_EVEN).toDouble()

/** 一页源文档的摆放几何（layout-spec §1）。值来自 fixture 快照，`:core` 不读 PDF。 */
data class SourcePage(
    val docIndex: Int,
    val pageIndex: Int,
    val srcLabel: String,
    val widthPt: Double,
    val heightPt: Double,
    val originXpt: Double,
    val originYpt: Double,
    val rotate: Int,
) {
    /** §0.6：`/Rotate` 折进去之后的显示尺寸（求解器比较格子用 eff，`transformedBBox` 用 raw + rotCw）。 */
    val effWidthPt: Double
        get() = if (rotate == 90 || rotate == 270) heightPt else widthPt

    val effHeightPt: Double
        get() = if (rotate == 90 || rotate == 270) widthPt else heightPt
}

/** 组内页序：`ACROSS` 先横后竖（→↓），`DOWN` 先竖后横（↓→）。 */
enum class PageOrder { ACROSS, DOWN }

/** 纸张纵横：`AUTO` 允许在候选里换向（I7）。 */
enum class PaperOrientation { AUTO, PORTRAIT, LANDSCAPE }

/** FR-208：是否允许为了放大而旋转源页（默认关，方向保真优先，I4）。 */
enum class RotateMode { NONE, AUTO }

/** 求解器输入（默认值 = layout-spec §0.5，与 `nup.py` 一致）。 */
data class LayoutSpec(
    val paper: String = "a4",
    val up: Int = 4,
    val order: PageOrder = PageOrder.ACROSS,
    val orientation: PaperOrientation = PaperOrientation.AUTO,
    val rotate: RotateMode = RotateMode.NONE,
    val trim: Boolean = false,
    val trimInsetMm: Double = 1.0,
    val reverse: Boolean = false,
    val oneToOne: Boolean = false,
    val allowUpscale: Boolean = false,
    val marginMm: Double = 4.0,
    val gutterMm: Double = 0.0,
)

/**
 * 一个放好的页。
 * `indexInGroup` 与 `slot` 是**两个不同的序号**（layout-spec §2.1，2026-12-03 裁定的核心）：
 * 前者是组内页序（`cellBox` 的入参），后者是物理格号 `r·cols + c`（基准 JSON 里的 `slot`）。
 */
data class Placement(
    val page: SourcePage,
    val indexInGroup: Int,
    val slot: Int,
    val scale: Double,
    val rotateCw: Int,
    val cell: RectPt,
    val rect: RectPt,
    val ctm: Ctm,
) {
    /** `rect` 是否完整落在 `cell` 内（G6 的"不裁剪"判据；`nup.py: sheet_to_json` 用 1e-9）。 */
    fun fitsInCell(eps: Double = 1e-9): Boolean =
        rect.x >= cell.x - eps && rect.y >= cell.y - eps &&
            rect.x + rect.w <= cell.x + cell.w + eps &&
            rect.y + rect.h <= cell.y + cell.h + eps
}

/** 一张版面（版）。`cells` 按**物理格号升序**（含空格子），`placements` 可以少于 `up`（末版）。 */
data class Sheet(
    val sheetIndex: Int,
    val cols: Int,
    val rows: Int,
    val widthPt: Double,
    val heightPt: Double,
    val cells: List<RectPt>,
    val placements: List<Placement>,
) {
    val up: Int get() = cols * rows
    val landscape: Boolean get() = widthPt > heightPt
    val cellWPt: Double get() = cells[0].w
    val cellHPt: Double get() = cells[0].h
    val minScale: Double? get() = placements.minOfOrNull { it.scale }
}

/** Warning 的最小契约（layout-spec §7.2）。 */
data class Warning(
    val code: String,
    val severity: String,
    val docIndex: Int,
    val pageIndex: Int,
    val srcLabel: String,
    val message: String,
)

/** 候选版面全灭（layout-spec §3.4 的 `NoLayout` / §7.2 的 `no-layout`）。 */
class NoLayoutException(message: String) : RuntimeException(message)

/** `LayoutEngine.plan` 的产物（layout-spec §10：warnings 从这里出去，不再靠 stderr）。 */
data class Plan(val sheets: List<Sheet>, val warnings: List<Warning>)
