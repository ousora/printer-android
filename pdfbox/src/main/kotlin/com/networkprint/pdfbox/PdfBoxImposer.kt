package com.networkprint.pdfbox

import com.networkprint.core.Plan
import java.io.OutputStream
import org.apache.pdfbox.cos.COSName
import org.apache.pdfbox.multipdf.LayerUtility
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.pdmodel.PDPage
import org.apache.pdfbox.pdmodel.PDPageContentStream
import org.apache.pdfbox.pdmodel.common.PDRectangle
import org.apache.pdfbox.pdmodel.graphics.form.PDFormXObject
import org.apache.pdfbox.util.Matrix

/**
 * 按 [Plan] 的 ctm 把源页当 Form XObject 画进版面页（implementation-plan §2、layout-spec §4）。
 *
 * 三条硬约束：
 *  · **保矢量、不重编码**：只做 `cm` + `Do`，不栅格化、不动字体资源（原型 `merge_transformed_page` 同理）；
 *  · **I5**：`/Rotate` 已经在 [Plan] 的 `ctm` 里（引擎的 `rotateCw`），这里**不再**乘第二遍；
 *  · 不用 `java.awt` / `javax.imageio`：矩阵走 `org.apache.pdfbox.util.Matrix(a,b,c,d,e,f)`（PDFBox 自己的
 *    六元组类，`Matrix(float…)` 的入参就是 `cm` 的 a b c d e f），两端一致；`:app` 将来直接消费同一份源码。
 */
object PdfBoxImposer {

    /** 同一页被多版复用时只导入一次 form（`importPageAsForm` 每次都建一个新的 XObject）。 */
    private fun formFor(layer: LayerUtility, src: SourceBundle, cache: HashMap<Pair<Int, Int>, PDFormXObject>,
                        docIndex: Int, pageIndex: Int): PDFormXObject =
        cache.getOrPut(docIndex to pageIndex) {
            normalizeForm(layer.importPageAsForm(src.document(docIndex), pageIndex),
                          src.document(docIndex).getPage(pageIndex))
        }

    /**
     * 把 form 清成「内容坐标原样输出」：`/Matrix` 删掉（默认 = 单位阵）、`/BBox` 换成源页 MediaBox 的原矩形。
     *
     * 为什么要手动清（S2-P1b 实测）：`LayerUtility.importPageAsForm` 对带 `/Rotate` 的源页会把旋转
     * **烘进 form 的 `/Matrix`**，还为了塞回原 BBox 做了各向异性缩放（rot90.pdf 上实测
     * `/Matrix = [0, -1.41513, 0.70665, 0, 0, 842]`，即 90° + x×0.707 / y×1.415）。而引擎的 `ctm`
     * 已经含 `/Rotate`（I5：`rotateCw = page.rotate + extra`）⇒ 不清就是转两次（输出里文字变成 180°）。
     * 清完之后几何完全来自 [Plan] 的 ctm，与 `nup.py` 的 `merge_transformed_page(..., expand=False)`
     * 同一口径（源页内容坐标原样进 form，只走一层变换），`BBox` 用原矩形是为了不错误裁剪非零原点的页。
     */
    private fun normalizeForm(form: PDFormXObject, page: PDPage): PDFormXObject {
        form.bBox = page.mediaBox     // PDRectangle → COS 时带上 lowerLeft，非零原点的页不会被错裁
        form.cosObject.removeItem(COSName.MATRIX)   // 缺省 = 单位阵（PDF 32000 §8.10.1）
        return form
    }

    fun impose(src: SourceBundle, plan: Plan, out: OutputStream) {
        val doc = PDDocument()
        try {
            val layer = LayerUtility(doc)
            val cache = HashMap<Pair<Int, Int>, PDFormXObject>()
            for (sheet in plan.sheets) {
                val page = PDPage(PDRectangle(sheet.widthPt.toFloat(), sheet.heightPt.toFloat()))
                doc.addPage(page)
                PDPageContentStream(doc, page).use { cs ->
                    for (pl in sheet.placements) {
                        val form = formFor(layer, src, cache, pl.page.docIndex, pl.page.pageIndex)
                        val m = pl.ctm
                        cs.saveGraphicsState()
                        // 行向量约定 [x y 1]·[a b; c d] + (e,f)：与 Ctm / placeMatrix 同一套（layout-spec §0.3）
                        cs.transform(Matrix(m.a.toFloat(), m.b.toFloat(), m.c.toFloat(), m.d.toFloat(), m.e.toFloat(), m.f.toFloat()))
                        cs.drawForm(form)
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
