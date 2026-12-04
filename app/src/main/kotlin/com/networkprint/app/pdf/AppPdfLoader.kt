package com.networkprint.app.pdf

import android.content.Context
import com.networkprint.core.RectPt
import com.networkprint.core.SourcePage
import com.networkprint.core.Warning
import com.networkprint.core.resolveSourceRect
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNumber
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.rendering.PDFRenderer
import java.io.File
import java.io.IOException

/**
 * 一次加载的源文档（设备侧那份）。**语义镜像 `:pdfbox` 的 `SourceBundle` + `PdfBoxLoader.load()`**
 * （`pdfbox/src/main/kotlin/com/networkprint/pdfbox/PdfBoxLoader.kt`）。
 *
 * 为什么是镜像而不是同一份源码 —— 宿主 2026-12-06 裁定 B1（路线 2）：
 * `com.tom-roush:pdfbox-android:2.0.27.0` 的 978 个类**全部**在 `com.tom_roush 包下` 下，
 * `org/apache 前缀` 前缀 0 个（实测 AAR 的 classes.jar）⇒ `:pdfbox` 那份 `import org.apache.pdfbox.*`
 * 在它上面既编译不过也链接不上。桌面 `org.apache.pdfbox:pdfbox:2.0.31` 能被 D8 dex 进 APK，
 * 但它的 `LayerUtility.importPageAsForm` 无条件调 `java.awt.geom.AffineTransform`
 * （字节码 offset 92 `Matrix.createAffineTransform` / 155 `AffineTransform.translate`），
 * 而设备运行时没有 `java.awt.*`（实测 `adb pull` AGT-AN00 的 `/apex/com.android.art/javalib/core-libart.jar`
 * 与 `core-oj.jar`：`java/awt` 条目 0 个）。⇒ 两端各一份 PDF 管道，**几何仍只有一份（`:core`）**。
 *
 * 这份镜像与 `:pdfbox` 分不分歧，不靠注释保证，由判据机械抓：
 *  · 判据 5 `ondevice_plan_matches`：设备端 `plan.json` 的 `placements[]`（`srcLabel/srcWidthPt/srcHeightPt/
 *    srcOriginXpt/srcOriginYpt/pageRotate/effWidthPt/effHeightPt/scale/rotateCw/cell/rect/ctm/fitsInCell`）
 *    与 Linux 端 `nupcli --plan-json` 逐字段 1e-6 ⇒ 本文件的 MediaBox 读法或 `/Rotate` 归一化一偏就红；
 *  · 判据 6 `ondevice_pdf_valid`：`out.pdf` 的每个 Form XObject 无 `/Matrix`、`/BBox` = 来源页 MediaBox；
 *  · 判据 7 `app_no_geometry`：本文件里不许出现 mm/pt 换算、纸尺寸、格子或缩放算式（几何只在 `:core`）。
 *
 * 与 `:pdfbox` **故意不同**的一条（写明白，不藏着）：裁白边的**尺**。`:pdfbox` 的墨迹盒来自 ghostscript 的
 * `%%BoundingBox:`（与原型同一把尺，layout-spec §1 第 3 条）；Android 上没有 `gs` 进程 ⇒ 设备侧改用
 * [AppInkTrim]（200 dpi 位图 + 灰度阈值 235）求墨迹盒，再交给**同一份** `:core` 的 `resolveSourceRect`
 * （退化/越界/这一页渲不出来 ⇒ 退回 MediaBox + `trim-inactive` warning，与桌面同一条路径）。两把尺的差只由
 * `device_trim_no_content_cut`（300 dpi、阈值 250、四边各 ≥1pt 的反证）兜底，**不放宽 parity 的容差**
 * （parity 只覆盖 trim=false）。图片输入**不裁**（整张即内容），勾了 trim 时发一条 `trim-inactive` 说明。
 *
 * S5-P4 A1 加的图片腿（[image] / [images]）镜像的是 `:pdfbox` 的 `SourceBundle.image()` +
 * `PdfBoxLoader.load()` 里那段按扩展名分流的代码：`docIndex` 在两条腿上是**同一个序号** ⇒
 * 「选择顺序 = 版面顺序」（裁定 H2）不会因为混排而变。documents 因此从 List 改成 `Map<Int, PDDocument>`
 * （S4-P3 在桌面侧踩过同一个坑：图片占一个 docIndex 但不占一个 PDDocument，下标取法会错拿下一份 PDF）。
 */
internal class AppSourceBundle(
    val sources: List<SourcePage>,
    /** `trim=true` 时这里会有 `trim-inactive`（墨迹盒退化/贴边/越界或图片输入）：字段形状与 `:pdfbox` 的 SourceBundle 一致。 */
    val warnings: List<Warning>,
    private val documents: Map<Int, PDDocument>,
    private val images: Map<Int, ImageSource> = emptyMap(),
) : AutoCloseable {

    /** 按 [SourcePage.docIndex] 取回源文档（只有 [AppPdfImposer] 的 PDF 腿用得上）。 */
    fun document(docIndex: Int): PDDocument = documents.getValue(docIndex)

    /** 按 [SourcePage.docIndex] 取回图片输入（[AppPdfImposer] 的图片腿 + [EngineRun] 的 dpi 提示用得上）；`null` = 这一路是 PDF。 */
    fun image(docIndex: Int): ImageSource? = images[docIndex]

    /** 本轮加载到的全部图片（dpi 提示遍历用；键 = docIndex，与 [image] 同一份）。 */
    fun allImages(): Map<Int, ImageSource> = images

    override fun close() {
        for (doc in documents.values) runCatching { doc.close() }
    }
}

internal object AppPdfLoader {

    /** 与 `:pdfbox` 的 `ROTATE_CW_VALUES` 同一条：layout-spec §1 第 2 条的合法 `/Rotate` 闭集。 */
    private val ROTATE_CW_VALUES = setOf(0, 90, 180, 270)

    /** 与 `:pdfbox` 的 `rawRotate()` 同一条：只看这一页的 `/Rotate`，不沿页树继承；不是数字就当场报错。 */
    private fun rawRotate(page: PDPage, label: String): Int {
        val base = page.cosObject.getItem(COSName.ROTATE) ?: return 0
        if (base !is COSNumber) throw IllegalArgumentException("/Rotate 不是数字：$base（$label）")
        return base.intValue()
    }

    /**
     * 与 `:pdfbox` 的 `normalizeRotate()` 同一条：`((raw % 360) + 360) % 360`，归一化后仍不在闭集里
     * （45°/100°…）就是文档非法 → [IllegalArgumentException]。
     * 不用 `PDPage.getRotation()`：它对不是 90 倍数的 `/Rotate` 静默返回 0（`:pdfbox` 的注释是出处）。
     */
    fun normalizeRotate(raw: Int): Int {
        val norm = ((raw % 360) + 360) % 360
        require(norm in ROTATE_CW_VALUES) {
            "/Rotate 归一化后仍不是 0/90/180/270：raw=$raw → $norm（layout-spec §1 第 2 条）"
        }
        return norm
    }

    /**
     * 每个输入 → `List<SourcePage>`：设备侧 UI 没有 `--pages` / `--reverse`（brief §3「不做多文件合并 UI」），
     * 所以取每个文件的全部页、原顺序 —— 与 `nupcli` 不带这两个 flag 时的行为一致（判据 5 的前提）。
     *
     * S5-P4 A1：按扩展名分流（与 `:pdfbox` 的 `PdfBoxLoader.load()` 同一条）——jpg/jpeg 走 [ImageSource] 的
     * [ImageKind.JPEG]（原始字节 + `/DCTDecode`，像素尺寸当 pt）；png/webp/heic/heif 走 [ImageKind.BITMAP]
     * （`BitmapFactory` 读尺寸 + 无损重嵌，2026-12-06 宿主更正后的口径：手机解不出来的才拒绝，给人话）；
     * 其余走 `PDDocument.load`。输入顺序就是 `files` 的顺序，不排序（裁定 H2）。
     *
     * 裁白边的退化（没墨迹/贴边/越界）与**这一页渲不出位图**都只是这一页退回整页 + 一条 `trim-inactive`
     * （不静默）：渲页失败是**按页**降级（评审 N5），不会把整份工作流打死成 rc=2——rc=2 只留给用法错。
     *
     * @throws IllegalArgumentException 输入文件不存在 / `/Rotate` 非法 / 手机解不出的图片格式（用法错，rc=2）
     * @throws IOException 文件读不了或加密
     */
    fun load(context: Context, files: List<String>, trim: Boolean): AppSourceBundle {
        require(files.isNotEmpty()) { "至少一个输入文件" }
        // pdfbox-android 的 cmap/字体资源在 APK 的 assets 里，不 init 就读不到（implementation-plan §2：
        // 「Android 专有的（PDFBoxResourceLoader.init、临时目录）留在 :app」）。
        if (!PDFBoxResourceLoader.isReady()) PDFBoxResourceLoader.init(context)

        val documents = HashMap<Int, PDDocument>()
        val images = HashMap<Int, ImageSource>()
        val sources = ArrayList<SourcePage>()
        val warnings = ArrayList<Warning>()
        try {
            for ((docIndex, path) in files.withIndex()) {
                val file = File(path)
                if (!file.isFile) throw IllegalArgumentException("输入文件不存在：$path")
                // S5-P4 A1 的分流点（照 :pdfbox：docIndex 两条腿共用一个序号 ⇒ 顺序不因混排而变）
                val kind = imageKindOf(path)
                if (kind != null) {
                    val (widthPx, heightPx) = when (kind) {
                        ImageKind.JPEG -> jpegDims(file)
                        // 解不出这个格式就在这里抛 IllegalArgumentException（rc=2 + 人话，裁定 H5）
                        ImageKind.BITMAP -> bitmapDims(file)
                    }
                    images[docIndex] = ImageSource(docIndex, file, kind, widthPx, heightPx)
                    // srcLabel 与 PDF 腿同口径（`<文件名> p1`）：判据 3 的逐字段对拍比的就是这一串
                    sources += SourcePage(
                        docIndex = docIndex,
                        pageIndex = 0,
                        srcLabel = "${file.name} p1",
                        widthPt = widthPx.toDouble(),
                        heightPt = heightPx.toDouble(),
                        originXpt = 0.0,
                        originYpt = 0.0,
                        rotate = 0,
                    )
                    if (trim) {
                        // 图片没有「内容盒」这回事（整张都是墨迹）⇒ 整张参与排版，不裁。照 §1 第 3 条的
                        // 退化口径发同一条 code（不静默：用户勾了裁白边就该看见这张没裁，与 :pdfbox 同一条）。
                        warnings += trimInactive(
                            docIndex, 0, "${file.name} p1",
                            "图片输入没有内容盒（整张即内容），这张不裁白边：${file.name}",
                        )
                    }
                    continue
                }
                val doc = PDDocument.load(file)
                documents[docIndex] = doc
                // 只有 trim=true 才建渲染器（trim=false 的字节路径与 S5-P4 之前逐字一致，parity 不受影响）
                val renderer = if (trim) PDFRenderer(doc) else null
                for (i in 0 until doc.numberOfPages) {
                    val page = doc.getPage(i)
                    val label = "${file.name} p${i + 1}"
                    val mediaBox = page.mediaBox
                    // 与 nup.py:153 / :pdfbox 同口径：源矩形 = 页的 MediaBox（trim 时换成墨迹盒）
                    val media = RectPt(
                        mediaBox.lowerLeftX.toDouble(), mediaBox.lowerLeftY.toDouble(),
                        mediaBox.width.toDouble(), mediaBox.height.toDouble(),
                    )
                    val rotate = normalizeRotate(rawRotate(page, label))
                    val ink = if (renderer != null) {
                        // 渲页失败/OOM 已经在 [AppInkTrim.inkBox] 里按页降级成 Outcome(null, …)（评审 N5）：
                        // 这里只负责把它落成一条 trim-inactive，其余页照旧裁。
                        val outcome = AppInkTrim.inkBox(renderer, i, page, rotate, media, label)
                        if (outcome.ink == null) {
                            warnings += trimInactive(docIndex, i, label, "墨迹盒退化，这页退回 MediaBox（裁白边没生效）：" + outcome.note)
                        }
                        outcome.ink
                    } else {
                        null
                    }
                    // 出口走 :core 的 resolveSourceRect（同一份判定，app 侧不自己判越界）：
                    // 无墨迹盒 ⇒ MediaBox；有墨迹盒 ⇒ 墨迹盒 + 2pt 安全带（= resolveSourceRect 的 inset）。
                    val resolved = resolveSourceRect(media, ink, if (trim) AppInkTrim.SAFETY_PT else 0.0)
                    if (trim && ink != null && resolved == null) {
                        warnings += trimInactive(docIndex, i, label, "墨迹盒越出 MediaBox（±2pt 容差外），这页退回 MediaBox（裁白边没生效）")
                    }
                    val rect = resolved ?: media
                    sources += SourcePage(
                        docIndex = docIndex,
                        pageIndex = i,
                        srcLabel = label,
                        widthPt = rect.w,
                        heightPt = rect.h,
                        originXpt = rect.x,
                        originYpt = rect.y,
                        rotate = rotate,
                    )
                }
            }
        } catch (e: Exception) {
            documents.values.forEach { runCatching { it.close() } }
            throw e
        }
        return AppSourceBundle(sources, warnings, documents, images)
    }

    /** `trim-inactive` 的唯一说法（照 `:pdfbox` 的 code/severity）：墨迹盒不可用时代价最小的是退回整页，但不是静默。 */
    private fun trimInactive(docIndex: Int, pageIndex: Int, label: String, message: String): Warning =
        Warning(code = "trim-inactive", severity = "warning", docIndex = docIndex, pageIndex = pageIndex, srcLabel = label, message = message)
}
