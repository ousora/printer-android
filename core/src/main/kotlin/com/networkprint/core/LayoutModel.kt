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

/**
 * 纸张（implementation-plan §2.1，2026-12-06 B3 裁定：`PageSize` 由 `Paper` sealed 取代）。
 * `Named` 只接受 layout-spec §0.1 的 9 个纸名；自定义尺寸是 FR-205b 的唯一表达（`Custom`）。
 */
sealed class Paper {
    data class Named(val name: String) : Paper()
    data class Custom(val widthMm: Double, val heightMm: Double) : Paper()
}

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

    /**
     * [Paper] → **纵向** `(宽pt, 高pt)`（取向交给 `LayoutEngine.paperSizes` / `layoutOptions`，这里不换向）。
     * 名字不在 §0.1 闭集里 → [LayoutFailure] `unknown-paper`（§7.2：直接报错，不猜默认纸）；
     * `Custom` 的边长不是有限正数 → [IllegalArgumentException]（调用方 bug，§7.2 的分工）。
     */
    fun resolve(paper: Paper): Pair<Double, Double> = when (paper) {
        is Paper.Named -> byName[paper.name]
            ?: throw LayoutFailure(
                "unknown-paper",
                "未知纸张 ${paper.name}（可选：${byName.keys.sorted().joinToString()}）",
            )
        is Paper.Custom -> {
            require(isFinitePositive(paper.widthMm) && isFinitePositive(paper.heightMm)) {
                "Paper.Custom 的边长必须是有限正数：widthMm=${paper.widthMm} heightMm=${paper.heightMm}"
            }
            (paper.widthMm * MM to paper.heightMm * MM)
        }
    }

    private fun isFinitePositive(v: Double): Boolean = v.isFinite() && v > 0.0
}

/** 目标机 media-supported 上限（layout-spec §0.1 的 `PRINTER_MAX` = 216 × 355.6 mm）。 */
const val PRINTER_MAX_SHORT_PT: Double = 216.0 * MM
const val PRINTER_MAX_LONG_PT: Double = 355.6 * MM

/**
 * FR-508 / layout-spec §1 第 8 条：送打前的输入约束，**方向无关**
 * （`min(w,h) ≤ 216mm 且 max(w,h) ≤ 355.6mm`，闭区间）。
 * 判法必须是方向无关的：否则引擎自己产出的每个横向 A4（297×210）都会被拒（§0.1 的 S2-P1a 裁定）。
 * 纯函数，`:cli`/`:app` 送打前调用；引擎几何不消费它。
 */
fun checkPrinterMax(widthPt: Double, heightPt: Double): Boolean {
    val lo = minOf(widthPt, heightPt)
    val hi = maxOf(widthPt, heightPt)
    return lo <= PRINTER_MAX_SHORT_PT && hi <= PRINTER_MAX_LONG_PT
}

/**
 * 基准侧的浮点量化器：固定 6 位小数（layout-spec §9.6）。
 * 与 Python `round(v, 6)` 对齐 = **HALF_EVEN**（brief §6.4）。`Math.round` 是 HALF_UP，
 * 在 `.5` 上会错一位——`GoldenRunner` 的 `r6Calibration` 就是这条的实测校准证据。
 */
internal fun r6(v: Double): Double = BigDecimal(v).setScale(6, RoundingMode.HALF_EVEN).toDouble()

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

/**
 * 1:1 塞不下时的策略（layout-spec §7.1/§7.2 的两种语义）：
 * `WARN` = 目标行为（独占一版 + `one-to-one-does-not-fit` warning，不抛）；
 * `THROW` = 原型 CLI 语义（抛 [LayoutFailure] `one-to-one-does-not-fit` 且不产出 Plan，`:cli` 对拍用）。
 */
enum class OneToOnePolicy { WARN, THROW }

/** 求解器输入（默认值 = layout-spec §0.5，与 `nup.py` 一致）。 */
data class LayoutSpec(
    val paper: Paper = Paper.Named("a4"),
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

/**
 * 用户可解释的失败（layout-spec §7.2 的 code 闭集）：
 * `no-layout` / `unknown-paper` / `one-to-one-does-not-fit`。
 * 与 [IllegalArgumentException] 的分工（brief §7 第 2 条）：用户能看懂的失败走这里，
 * 调用方传错参数走 `IllegalArgumentException`，不许为了「统一」把后者降级成 warning。
 */
class LayoutFailure(val code: String, message: String, cause: Throwable? = null) : RuntimeException(message, cause)

/** `LayoutEngine.plan` 的产物（layout-spec §10：warnings 从这里出去，不再靠 stderr）。 */
data class Plan(val sheets: List<Sheet>, val warnings: List<Warning>) {
    /**
     * FR-225：`bodyPt` 正文在**最小缩放**下的等效字号（pt）= `bodyPt × min(所有 placement 的 scale)`。
     * 空版（`sheets` 为空或某版没有 placement）按 1.0 计，即不缩放——「没有内容」不是「缩到 0」。
     */
    fun equivalentFontSize(bodyPt: Double = 24.0): Double {
        val minScale = sheets.flatMap { it.placements }.minOfOrNull { it.scale } ?: 1.0
        return bodyPt * minScale
    }
}
