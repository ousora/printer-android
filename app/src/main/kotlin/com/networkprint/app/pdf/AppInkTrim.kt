package com.networkprint.app.pdf

import android.graphics.Bitmap
import com.networkprint.core.RectPt
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.rendering.ImageType
import com.tom_roush.pdfbox.rendering.PDFRenderer
import java.util.Locale

/**
 * 设备侧裁白边的**墨迹盒**（S5-P4 §2b A5，宿主 2026-12-06 裁定）：把一页渲成 ≥200 dpi 位图 →
 * 找「比阈值暗」的像素包 → 折回**页的用户空间**（未旋转的 CropBox 坐标，y 向上，与 `:pdfbox` 的
 * `gs -sDEVICE=bbox` 的 `%%BoundingBox:` 同一个坐标系）。
 *
 * 两头不是同一个方向，别混：位图是**显示方向**（`PDFRenderer` 已按 `/Rotate` 转好），所以 90/270 时
 * 位图的横轴对应 `cropBox.height`、纵轴对应 `cropBox.width` ⇒ 像素↔pt 的分母要跟着换轴，折回时再按
 * 同一个 `/Rotate` 转回用户空间（评审 B1：不换轴 = 长宽比被当成 1，A4 上差 1.414 倍，盒会越出 MediaBox）。
 *
 * 为什么不是 ghostscript：桌面 `:pdfbox` 的裁边尺是 gs 的 bbox 设备；Android 上没有 gs 进程。
 * 这里换的是**另一把尺**（200 dpi 位图 + 灰度阈值），所以设备 trim 与桌面 gs 口径的差由
 * `device_trim_gain` 的 detail 报备、由 `device_trim_no_content_cut`（宿主 300 dpi、更严阈值 250、
 * 断言设备矩形四边各包住 ≥1pt）兜底；`device_mixed_parity` 只覆盖 trim=false，**容差一个字节没动**。
 *
 * 这不是几何（宿主裁定 B1-2）：这里只把**渲出来的像素**折回页面自己的坐标，供 `:core` 的
 * [com.networkprint.core.resolveSourceRect] 判退化与加安全带；纸尺寸、格子、缩放仍然只在 `:core`。
 */
internal object AppInkTrim {

    /** brief §2b：每页渲 ≥200 dpi。一页 A4 约 3.9 M 像素（ARGB 约 15 MB），单页处理完立刻回收。 */
    const val RENDER_DPI = 200f

    /** 「算内容」的灰度阈值：`<235` 即墨迹（淡底纹/浅章也算）。注入格 f 会把它改成 120。 */
    const val INK_LUMA_THRESHOLD = 235

    /** brief §2b 的 2pt 安全带。注入格 f 会把它改成 0。 */
    const val SAFETY_PT = 2.0

    /** 退化保护：墨迹盒占页面面积 <2% 或 >99% ⇒ 退回整页。 */
    private const val MIN_AREA_RATIO = 0.02
    private const val MAX_AREA_RATIO = 0.99

    /**
     * 退化保护：墨迹盒任一边离页面边界 <[SAFETY_PT]（贴边）⇒ 退回整页（宁可不裁，也不许裁掉内容）。
     * 为什么是 SAFETY_PT 而不是 1pt（评审 N4）：源矩形 = 墨迹盒 ± 安全带 ⇒ 贴边判据若比安全带松，
     * 结果能比 MediaBox 外扩 1pt，与「贴边即退回整页」自相矛盾。
     */
    private const val EDGE_MARGIN_PT = SAFETY_PT

    /** 一次判定的结果：`ink` 为 null = 退化 / 没墨迹，`note` 是给 `trim-inactive` 的人话原因。 */
    data class Outcome(val ink: RectPt?, val note: String)

    /**
     * 渲一页求墨迹盒。退化/没墨迹都返回 [Outcome.ink] = null（调用方退回 MediaBox 并发 `trim-inactive`，不静默）。
     * [rotate] 是已归一化的 `/Rotate`（0/90/180/270，与 pdfbox 渲染时用的是同一个值）；
     * [media] 用来判面积比与贴边（渲染走 CropBox，退化按页面的 MediaBox 判）。
     */
    fun inkBox(renderer: PDFRenderer, pageIndex: Int, page: PDPage, rotate: Int, media: RectPt, label: String): Outcome =
        try {
            measure(renderer, pageIndex, page, rotate, media, label)
        } catch (e: Exception) {
            unmeasurablePage(e, label)
        } catch (e: OutOfMemoryError) {
            unmeasurablePage(e, label)
        }

    /**
     * 渲一页失败（pdfbox-android 抛错或 200 dpi 位图把堆吃光）只作废**这一页**的裁白边（评审 N5）：
     * 退成「没有墨迹盒」⇒ 调用方退回 MediaBox + 一条 `trim-inactive`。不许把整份工作流打死成 rc=2：
     * 其余页照旧按同一把尺裁，用户看到的是一份打了的文档 + 一行「这页没裁」。
     */
    private fun unmeasurablePage(e: Throwable, label: String): Outcome =
        Outcome(null, "这一页渲不出位图（${e.javaClass.simpleName}: ${e.message}），裁白边跳过：$label")

    private fun measure(renderer: PDFRenderer, pageIndex: Int, page: PDPage, rotate: Int, media: RectPt, label: String): Outcome {
        val crop: PDRectangle = page.cropBox
        val bitmap = renderer.renderImageWithDPI(pageIndex, RENDER_DPI, ImageType.RGB)
        try {
            val box = inkPixelBox(bitmap) ?: return Outcome(null, "整页没有墨迹（阈值 <$INK_LUMA_THRESHOLD）：$label")
            // 位图尺寸是 floor(边*scale)（pdfbox 的实现），所以像素↔pt 用**实际位图尺寸**反推，不自己假设 dpi 取整。
            // 90/270 的位图是横过来的（显示方向的宽 = cropBox 的高）⇒ 分母跟着换轴（评审 B1）。
            val swap = rotate == 90 || rotate == 270
            val pxPerPtX = bitmap.width.toDouble() / (if (swap) crop.height else crop.width).toDouble()
            val pxPerPtY = bitmap.height.toDouble() / (if (swap) crop.width else crop.height).toDouble()
            val ink = pageRect(box, rotate, crop, pxPerPtX, pxPerPtY)
            val areaRatio = (ink.w * ink.h) / (media.w * media.h)
            if (areaRatio < MIN_AREA_RATIO) {
                return Outcome(null, "墨迹只占页面 ${pct(areaRatio)}（<${pct(MIN_AREA_RATIO)}）：$label")
            }
            if (areaRatio > MAX_AREA_RATIO) {
                return Outcome(null, "墨迹占页面 ${pct(areaRatio)}（>${pct(MAX_AREA_RATIO)}，几乎整页都是内容）：$label")
            }
            val gaps = listOf(
                ink.x - media.x,
                ink.y - media.y,
                (media.x + media.w) - (ink.x + ink.w),
                (media.y + media.h) - (ink.y + ink.h),
            )
            if (gaps.min() < EDGE_MARGIN_PT) {
                val nearestGap = gaps.min()
                return Outcome(
                    null,
                    String.format(Locale.ROOT, "墨迹盒贴页边（最小间隙 %.2fpt < %.1fpt）：%s", nearestGap, EDGE_MARGIN_PT, label),
                )
            }
            return Outcome(ink, "")
        } finally {
            bitmap.recycle()
        }
    }

    /** 逐行扫描找「有墨迹」的像素包围盒（含端点）；整页没有 = null。 */
    private fun inkPixelBox(bitmap: Bitmap): IntArray? {
        val w = bitmap.width
        val h = bitmap.height
        val row = IntArray(w)
        var x0 = w
        var x1 = -1
        var y0 = -1
        var y1 = -1
        for (y in 0 until h) {
            bitmap.getPixels(row, 0, w, 0, y, w, 1)
            var lo = -1
            var hi = -1
            for (x in 0 until w) {
                if (luma(row[x]) < INK_LUMA_THRESHOLD) {
                    if (lo < 0) lo = x
                    hi = x
                }
            }
            if (lo < 0) continue
            if (y0 < 0) y0 = y
            y1 = y
            if (lo < x0) x0 = lo
            if (hi > x1) x1 = hi
        }
        if (x1 < 0) return null
        return intArrayOf(x0, y0, x1, y1)
    }

    /** ITU-R BT.601 的亮度（0..255），与「灰阶渲图」同一把尺的近似；阈值只作用在这个数上。 */
    private fun luma(argb: Int): Int =
        (299 * ((argb shr 16) and 0xFF) + 587 * ((argb shr 8) and 0xFF) + 114 * (argb and 0xFF)) / 1000

    /**
     * 像素包围盒 → 页面用户空间矩形。位图像素坐标是**显示方向**（pdfbox 渲染时已按 `/Rotate` 转好，
     * 并用 CropBox 的左上角当 (0,0)），这里按同一个约定折回去；四个角都映射一次再取轴对齐包围盒
     * （90/270 会让 x/y 互换）。像素边取 `[i, i+1)` ⇒ 取整误差 ≤1 像素，且方向朝外（宁可多包）。
     * [pxPerPtX]/[pxPerPtY] 必须是**显示方向**的两个比例尺（90/270 时分子是位图宽、分母是 crop 的高），
     * 与下面的 when 分支成对：换轴只换分母、不换公式（评审 B1 的四种 rot 自查见 tmp/reports/S5-P4.fix.1.md）。
     */
    private fun pageRect(box: IntArray, rotate: Int, crop: PDRectangle, pxPerPtX: Double, pxPerPtY: Double): RectPt {
        val u0 = box[0] / pxPerPtX
        val u1 = (box[2] + 1) / pxPerPtX
        val v0 = box[1] / pxPerPtY
        val v1 = (box[3] + 1) / pxPerPtY
        val bx = crop.lowerLeftX.toDouble()
        val by = crop.lowerLeftY.toDouble()
        val bw = crop.width.toDouble()
        val bh = crop.height.toDouble()
        var minX = Double.POSITIVE_INFINITY
        var minY = Double.POSITIVE_INFINITY
        var maxX = Double.NEGATIVE_INFINITY
        var maxY = Double.NEGATIVE_INFINITY
        for ((u, v) in listOf(u0 to v0, u1 to v0, u0 to v1, u1 to v1)) {
            val x: Double
            val y: Double
            when (rotate) {
                90 -> { x = bx + v; y = by + u }
                180 -> { x = bx + bw - u; y = by + v }
                270 -> { x = bx + bw - v; y = by + bh - u }
                else -> { x = bx + u; y = by + bh - v }
            }
            if (x < minX) minX = x
            if (y < minY) minY = y
            if (x > maxX) maxX = x
            if (y > maxY) maxY = y
        }
        return RectPt(minX, minY, maxX - minX, maxY - minY)
    }

    private fun pct(v: Double): String = String.format(Locale.ROOT, "%.1f%%", v * 100)
}