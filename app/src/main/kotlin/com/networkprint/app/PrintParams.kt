package com.networkprint.app

import com.networkprint.core.LayoutSpec
import com.networkprint.core.PageOrder
import com.networkprint.core.Paper
import com.networkprint.core.PaperOrientation
import com.networkprint.core.RotateMode

/**
 * UI / 自检广播能改的参数面（brief §2 D-4 列的五项：档位、页序、边距、裁白边、纸张）。
 * 默认值与 `nupcli` 的默认值逐字对齐（brief §6 #5 要「同一输入同一参数」两侧可比）：
 * up=4 / order=across / paper=a4 / margin=4mm / trim off。
 * UI 面不开放的项（gutter、reverse、--pages、rotate、orientation、allowUpscale）留 `:core` 的默认值，
 * 与 `:cli` 的默认一致 —— 不是为了以后加，是为了现在能对拍。
 *
 * **app 侧零几何**（宿主 2026-12-06 裁定 B1-2，判据 7 `app_no_geometry` 机械守着）：
 * 这里只有「用户给的数」，没有任何 mm→pt 换算、格子、缩放或纸尺寸算式；换算全在 `:core` 里。
 * 所以连 `trimInset` 都不出现在这里：设备侧的裁白边在 [EngineRun] 就被拒（没有 ghostscript）。
 */
data class PrintParams(
    val up: Int = 4,
    val order: PageOrder = PageOrder.ACROSS,
    val paper: String = "a4",
    val marginMm: Double = 4.0,
    val trim: Boolean = false,
) {
    /** 与 `cli/.../Main.kt: run()` 里那份 `LayoutSpec(...)` 同构（只列本 UI 面会改的字段）。 */
    fun spec(): LayoutSpec = LayoutSpec(
        paper = Paper.Named(paper),
        up = up,
        order = order,
        orientation = PaperOrientation.AUTO,
        rotate = RotateMode.NONE,
        trim = trim,
        marginMm = marginMm,
    )
}

/** `--order across|down` 的 UI 文案（layout-spec §2.1 的两条页序）。 */
val ORDER_LABELS = listOf(PageOrder.ACROSS to "先横后竖（→↓）", PageOrder.DOWN to "先竖后横（↓→）")

/** FR-219：档位闭集（与 `Main.kt` 的 `LEGAL_UP` 同一条：layout-spec §0.4 把定义域限制交给 `:cli`/UI）。 */
val LEGAL_UP = listOf(1, 2, 4, 6, 9)

/** 等效字号的显示口径（一位小数）。判定用的是 plan.json 里的 r6 数字，不是这里的字符串。 */
fun ptText(v: Double): String = String.format(java.util.Locale.ROOT, "%.1f", v)
