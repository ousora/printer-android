package com.networkprint.app

import com.networkprint.app.pdf.ImageSource
import com.networkprint.core.Plan
import kotlin.math.roundToInt

/**
 * S5-P4 A4：照片格的有效 dpi 提示（FR-236 的那条「某格有效 dpi < 200 要提示」，本轮实现）。
 *
 * 这是**显示口径**，不是版面几何：它不进 `:core`、不影响求解、不影响 out.pdf 的一个字节
 * （宿主裁定 H6「只提示不阻断」+ B1-2「app 侧零几何」）。判据 `photo_dpi_hint` 读的是这份文本与数值。
 *
 * 数值口径与 brief §2 A4 写的 `dpi = 72 / scale` 是同一个数，只是这里用 plan 里**现成的两个长度**算：
 * 一条图有 `px` 像素、被印在 `rect` 的 `w` pt 宽上 ⇒ 纸面密度 = `px ÷ (w pt ÷ 每英寸 pt 数)`。
 * 对 `px→pt 1:1` 的图片源（[ImageSource] 的口径）它就是 `每英寸 pt 数 ÷ scale`，两者代数量相等；
 * 这里不出现 `scale` 的乘除（判据 7 `app_no_geometry` 把「app 对 plan 的几何做乘除」列为禁词）。
 *
 * 只统计**图片格**：`docIndex` 在 `AppSourceBundle.images` 里才是照片，PDF 格不出提示（判据 5 的另一半）。
 */

/** 每英寸的 pt 数（PDF 用户空间的固定单位：1pt = 1/72 英寸）。只是显示换算，不是 mm→pt 那把尺。 */
private const val PT_PER_INCH = 72

/** 提示阈值（brief §2 A4：低于它才提示）。H6：这是提醒，不是红线 —— 低于它照样能打。 */
private const val DPI_HINT_BELOW = 200

/** 一格照片的提示。`dpi` = 纸面有效分辨率（整数，四舍五入）。 */
data class DpiHint(val slot: Int, val srcLabel: String, val widthPx: Int, val heightPx: Int, val dpi: Int) {
    /** 页面上与 logcat 里的那一句（判据 5 要它含 `dpi`，数值 = `72/scale` 取整）。 */
    fun text(): String =
        "这格是照片：$srcLabel 原图 ${widthPx}×${heightPx}px，缩放后约 $dpi dpi" +
            "（照片低于 $DPI_HINT_BELOW dpi 的提醒，不影响能不能打）"
}

/**
 * 本轮 plan 里所有**需要提示**的照片格（`dpi < [DPI_HINT_BELOW]`），按 sheet / slot 顺序。
 *
 * `images` = 本轮加载到的图片（键 = `docIndex`，与 plan 的 `placements[].docIndex` 同一套编号）。
 * 旋转格（`rotateCw` 90/270）用另一条边的像素数：印出来的 `rect.w` 对应的是源图的**高**。
 */
internal fun photoDpiHints(plan: Plan, images: Map<Int, ImageSource>): List<DpiHint> {
    if (images.isEmpty()) return emptyList()
    val out = ArrayList<DpiHint>()
    for (sheet in plan.sheets) {
        for (pl in sheet.placements) {
            val image = images[pl.page.docIndex] ?: continue
            val pxAlongPrintedEdge = if (pl.rotateCw == 90 || pl.rotateCw == 270) image.heightPx else image.widthPx
            val printedEdgePt = pl.rect.w
            if (printedEdgePt <= 0.0) continue      // 退化格：不报数（版面那边自己有 fitsInCell 的判据）
            val dpi = (PT_PER_INCH * pxAlongPrintedEdge / printedEdgePt).roundToInt()
            if (dpi < DPI_HINT_BELOW) {
                out += DpiHint(pl.slot, pl.page.srcLabel, image.widthPx, image.heightPx, dpi)
            }
        }
    }
    return out
}
