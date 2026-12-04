package com.networkprint.app.pdf

import com.networkprint.core.Ctm
import com.networkprint.core.Plan
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.multipdf.LayerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import com.tom_roush.pdfbox.util.Matrix
import java.io.OutputStream

/**
 * **语义镜像 `:pdfbox` 的 `PdfBoxImposer.impose()` + 它的 `normalizeForm()`**（文件
 * `pdfbox/src/main/kotlin/com/networkprint/pdfbox/PdfBoxImposer.kt`）。理由同 [AppPdfLoader]：
 * pdfbox-android 的类在 `com.tom_roush.*`，`:pdfbox` 那份源码在它上面链接不上（宿主裁定 B1 路线 2）。
 *
 * 这一份是设备侧唯一的「结构锁」，锁它的两条判据逐字照 S2-P1b 判据 6：
 *  · 判据 6 `ondevice_pdf_valid`：`out.pdf` 页数 = 1（本轮任务）、每页 MediaBox = plan 的 w/h（1e-3）、
 *    每个 Form XObject **没有 `/Matrix`**、`/BBox` **= 来源页 MediaBox**；
 *  · 判据 5 `ondevice_plan_matches`：矩阵本身的数值来自 `:core` 的 `ctm`（与 Linux 端逐字段 1e-6）。
 *
 * 三条硬约束与 `:pdfbox` 一致（layout-spec §4、§11 的 I2/I3/I5）：
 *  · 保矢量、不重编码：只做 `cm` + `Do`，不栅格化、不动字体资源；
 *  · **I5**：`/Rotate` 已经在 plan 的 ctm 里，这里不再乘第二遍 ⇒ 必须把 `importPageAsForm`
 *    烘进 form 的 `/Matrix` 剥掉，并把 `/BBox` 换成源页 MediaBox（否则 I5 转两次）；
 *  · 矩阵只用 `com.tom_roush.pdfbox.util.Matrix(a,b,c,d,e,f)`（六元组顺序 = PDF 的 `cm` = `Ctm`）。
 *
 * app 侧零几何（宿主裁定 B1-2，判据 7 `app_no_geometry`）：这里不出现 mm/pt 换算、不出现纸尺寸、
 * 不出现格子/缩放算式；版面数值全部来自 [Plan]（`:core` 的产物）。
 *
 * S5-P4 A1 加的图片腿 = 同一份 [Plan] 的 ctm 前接 `scale(W, H)`（[imageMatrix]，语义镜像 `:pdfbox` 的
 * `PdfBoxImposer.imageMatrix()`）；PDF 腿的 `formFor` / `normalizeForm` / `drawForm` 一行没改。
 */
internal object AppPdfImposer {

    /** 同一页被多版复用时只导入一次 form（与 `:pdfbox` 的 `formFor()` 同一条缓存）。 */
    private fun formFor(
        layer: LayerUtility,
        src: AppSourceBundle,
        cache: HashMap<Pair<Int, Int>, PDFormXObject>,
        docIndex: Int,
        pageIndex: Int,
    ): PDFormXObject =
        cache.getOrPut(docIndex to pageIndex) {
            normalizeForm(
                layer.importPageAsForm(src.document(docIndex), pageIndex),
                src.document(docIndex).getPage(pageIndex),
            )
        }

    /** `:pdfbox` 的 `normalizeForm()` 同一条：`/Matrix` 删掉（缺省 = 单位阵）、`/BBox` = 源页 MediaBox。 */
    private fun normalizeForm(form: PDFormXObject, page: PDPage): PDFormXObject {
        form.bBox = page.mediaBox
        form.cosObject.removeItem(COSName.MATRIX)
        return form
    }

    /**
     * 图片腿的矩阵（S5-P4 A1，语义镜像 `:pdfbox` 的 `PdfBoxImposer.imageMatrix()`，S4-P3 B5）：
     * 图像 XObject 的内容空间是**单位正方形**，不是源页坐标 ⇒ 要在引擎的 ctm 前接一个 `scale(W, H)`。
     * 行向量约定（layout-spec §0.3）下 `p · S · Ctm`，`S = [W,0,0,H,0,0]` ⇒ `[a·W, b·W, c·H, d·H, e, f]`：
     * **`e/f` 不动** = I2 的原点偏移仍在那份 ctm 里（图片的 origin 恒 0，但缩放/旋转/居中与 PDF 腿走同一个求解）。
     * 不这么接会得到 1pt 见方的一格，或把 rect 撑到 W×H pt。
     * 这里的 W/H 是 [ImageSource] 的像素尺寸当 pt（px→pt 1:1，与 loader 同一条口径），不是新的几何。
     */
    private fun imageMatrix(m: Ctm, pxW: Double, pxH: Double): Matrix = Matrix(
        (m.a * pxW).toFloat(), (m.b * pxW).toFloat(),
        (m.c * pxH).toFloat(), (m.d * pxH).toFloat(),
        m.e.toFloat(), m.f.toFloat(),
    )

    fun impose(src: AppSourceBundle, plan: Plan, out: OutputStream) {
        val doc = PDDocument()
        try {
            val layer = LayerUtility(doc)
            val cache = HashMap<Pair<Int, Int>, PDFormXObject>()
            val imageCache = HashMap<Int, PDImageXObject>()
            for (sheet in plan.sheets) {
                val page = PDPage(PDRectangle(sheet.widthPt.toFloat(), sheet.heightPt.toFloat()))
                doc.addPage(page)
                PDPageContentStream(doc, page).use { cs ->
                    for (pl in sheet.placements) {
                        // 分流看 docIndex（与 :pdfbox 同一条）：图片源没有 PDDocument，也没有 Form XObject
                        val image = src.image(pl.page.docIndex)
                        cs.saveGraphicsState()
                        if (image != null) {
                            val xobject = imageCache.getOrPut(image.docIndex) { image.toXObject(doc) }
                            cs.drawImage(xobject, imageMatrix(pl.ctm, image.widthPx.toDouble(), image.heightPx.toDouble()))
                        } else {
                            val form = formFor(layer, src, cache, pl.page.docIndex, pl.page.pageIndex)
                            val m = pl.ctm
                            // 行向量约定 [x y 1]·[a b; c d] + (e,f)：与 Ctm / :pdfbox 同一套（layout-spec §0.3）
                            cs.transform(Matrix(m.a.toFloat(), m.b.toFloat(), m.c.toFloat(), m.d.toFloat(), m.e.toFloat(), m.f.toFloat()))
                            cs.drawForm(form)
                        }
                        cs.restoreGraphicsState()
                    }
                }
            }
            doc.save(out)
        } finally {
            doc.close()
        }
    }
}
