package com.networkprint.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * E-1 的预览腿：用平台的 `PdfRenderer` 渲「引擎产出的那份 PDF」（[EngineRun.outDir] 的 `out.pdf`）的
 * **第 1 页** → PNG。UI 显示的缩略图与判据 2 读的那张 PNG 是同一条腿、同一个文件。
 *
 * 实现形状由两条约束决定，都不是这里的自由发挥：
 *  · **H1（预览与打印同一份 PDF，brief §7）**：预览不许自己再拼一遍版面，只把那份字节画出来
 *    ⇒ 网格槽位天然与 `plan.json` 的 `cells[]` 对齐（版面是 `:core` 算的、`pdf/AppPdfImposer` 写的）。
 *    因此这里也不画额外的格线：画格线要在 app 里把 pt 换算成像素 = 第二个几何来源（判据 7 的口径）。
 *  · **app 侧零几何（宿主裁定 B1-2，判据 7 `app_no_geometry`）**：位图尺寸取 `PdfRenderer.Page.width/height`
 *    原样（单位 = pt）⇒ 1 px = 1 pt = 72 dpi，与判据 2 的参照（`pdftoppm -r 72`）同一把尺，
 *    app 里不出现任何换算常数、格子或缩放算式。
 */
object AppPreview {

    /** 判据 2 的 `adb pull` 路径 = `getExternalFilesDir(null)/S3a/preview.png`（与 `out.pdf` 同目录）。 */
    fun pngFile(context: android.content.Context): File = File(EngineRun.outDir(context), "preview.png")

    /**
     * 渲 [pdf] 的第 1 页到 [png]，返回位图像素尺寸（数值上 = 该页 MediaBox 的 pt 尺寸，见类注释）。
     *
     * @throws IOException 文件不在盘上 / 没有页 / 压不成 PNG（调用方给文案，不静默）
     */
    fun renderFirstPage(pdf: File, png: File): Pair<Int, Int> {
        if (!pdf.isFile) throw IOException("预览只吃引擎产出的那份 PDF，但盘上没有它：${pdf.path}")
        val fd = ParcelFileDescriptor.open(pdf, ParcelFileDescriptor.MODE_READ_ONLY)
        var renderer: PdfRenderer? = null
        var page: PdfRenderer.Page? = null
        try {
            renderer = PdfRenderer(fd)
            if (renderer.pageCount == 0) throw IOException("这份 PDF 一页都没有：${pdf.path}")
            page = renderer.openPage(0)
            val pxW = page.width
            val pxH = page.height
            if (pxW <= 0 || pxH <= 0) throw IOException("第 1 页的尺寸读不出来：${pxW}×${pxH}")
            val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(Color.WHITE) // 纸白底：判据 2 的「每格非空」以白底为基准
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            png.parentFile?.mkdirs()
            FileOutputStream(png).use { out ->
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                    throw IOException("位图压不成 PNG：${png.path}")
                }
            }
            bitmap.recycle()
            return pxW to pxH
        } finally {
            page?.close()
            renderer?.close()
            fd.close()
        }
    }
}
