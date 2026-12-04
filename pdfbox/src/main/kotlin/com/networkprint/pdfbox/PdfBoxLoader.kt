package com.networkprint.pdfbox

import com.networkprint.core.RectPt
import com.networkprint.core.SourcePage
import com.networkprint.core.Warning
import com.networkprint.core.resolveSourceRect
import java.io.File
import org.apache.pdfbox.cos.COSName
import org.apache.pdfbox.cos.COSNumber
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.pdmodel.PDPage

/**
 * 一次加载的源文档（implementation-plan §2.1 的 loader 半边）。
 *
 * `documents` 是 internal 的：`:cli` 只需要 `sources`（引擎输入）与 `warnings`，不该拿到 PDDocument
 * —— 那样 `:cli` 就被迫直接依赖 PDFBox 类，`:app` 消费同一份源码时的边界就糊了。
 */
class SourceBundle internal constructor(
    val sources: List<SourcePage>,
    val warnings: List<Warning>,
    private val documents: Map<Int, PDDocument>,
    private val images: Map<Int, ImageSource> = emptyMap(),
) : AutoCloseable {
    /**
     * 按 [SourcePage.docIndex] 取回源文档（只有 [PdfBoxImposer] 用得上）。
     *
     * 键控而不是列表下标（S4-P3 B1）：混排时图片占一个 `docIndex` 但**不占一个 PDDocument**，
     * 「第 n 个文档 == 第 n 个源」在混排输入上就不成立了（实测：拿图片的 docIndex 去取会错拿到下一份 PDF）。
     */
    internal fun document(docIndex: Int): PDDocument = documents.getValue(docIndex)

    /**
     * 按 [SourcePage.docIndex] 取回图片输入（S4-P3 B1）：`null` = 这一路是 PDF。
     * 两个取法互斥：一个 docIndex 要么在 [document] 里、要么在 [image] 里（[PdfBoxLoader.load] 按扩展名分流）。
     */
    internal fun image(docIndex: Int): ImageSource? = images[docIndex]

    /** public：`:cli`/`:app` 必须能释放 PDDocument，但不必看见 PDFBox 类型本身（方法签名里没有 PDFBox）。 */
    override fun close() {
        for (doc in documents.values) runCatching { doc.close() }
    }
}

/**
 * PDF → `List<SourcePage>`（`tools/nup.py: load_sources()` 的移植面）。
 *
 * 三条规格（docs/layout-spec.md §1 第 2/3 条 + decisions 2026-12-06）：
 *  · `/Rotate` 先归一化成 0/90/180/270 再交给 `:core`（I5：矩阵由引擎手动乘，PDFBox 不会替你做）；
 *  · 裁白边用 **Ghostscript 的 `%%BoundingBox:`**（与原型同一把尺；PDFBox 自己的文本/图像合并盒
 *    与 gs 的 ink bbox 不是同一个东西，换尺子对拍必先改基准）；
 *  · `resolveSourceRect` 返回 `null`（墨迹盒退化/越界）→ 退回 MediaBox 并发 `trim-inactive`。
 */
object PdfBoxLoader {

    /** layout-spec §1 第 2 条的合法 `/Rotate` 闭集。 */
    private val ROTATE_CW_VALUES = setOf(0, 90, 180, 270)

    /**
     * 页面上的 `/Rotate` 原值（`nup.py:153` 的 `pg.get("/Rotate", 0)` 同一个口径：只看这一页、不沿页树继承；
     * 不是数字就当非法输入当场报错，不静默当 0）。
     */
    private fun rawRotate(page: PDPage, label: String): Int {
        val base = page.cosObject.getItem(COSName.ROTATE) ?: return 0
        if (base !is COSNumber) throw IllegalArgumentException("/Rotate 不是数字：$base（$label）")
        return base.intValue()
    }

    /**
     * `nup.py:153` 的 `int(...) % 360` 语义 + Kotlin 侧的负角修正（backlog「归 S2-P1b」第 3 条）：
     * `((r % 360) + 360) % 360`。归一化后仍不在闭集里（45/100…）就是文档本身非法 →
     * [IllegalArgumentException]（`:core` 的 `requireValidInput` 也会拒，但报错要落在能解释它的一层）。
     *
     * 为什么不用 `PDPage.getRotation()`（S2-P1b 实测，`javap -c pdfbox-2.0.31 PDPage.getRotation`）：
     * 它对**不是 90 倍数**的 `/Rotate` 直接返回 0，即静默把 45° 折成「没转」。归一化必须发生在
     * 能看见原值的一层，否则判据 8 的「45° 必须报错」这一格在 PDFBox 侧根本不存在。
     * 读取口径因此与 `nup.py: load_sources()` 一致：只看页面上的 `/Rotate`，没有就当 0。
     */
    fun normalizeRotate(raw: Int): Int {
        val norm = ((raw % 360) + 360) % 360
        require(norm in ROTATE_CW_VALUES) {
            "/Rotate 归一化后仍不是 0/90/180/270：raw=$raw → $norm（layout-spec §1 第 2 条）"
        }
        return norm
    }

    /**
     * @param pagesSpec `--pages` 的 `1-5,8,10-` 语法；**只在单文件输入时生效**（`nup.py:149`）。
     * @param trimInsetPt 裁切保留边（pt；`nup.py` 传的是 `trim_inset_mm × MM`）。
     * @throws IllegalArgumentException 选页为空（H7：「没有可用页面」是用法错，不是版面失败）或 `/Rotate` 非法。
     * @throws java.io.IOException gs / 读文件失败。
     */
    fun load(
        files: List<String>,
        pagesSpec: String?,
        reverse: Boolean,
        trim: Boolean,
        trimInsetPt: Double,
    ): SourceBundle {
        require(files.isNotEmpty()) { "至少一个输入文件" }
        val documents = HashMap<Int, PDDocument>()
        val sources = ArrayList<SourcePage>()
        val warnings = ArrayList<Warning>()
        val images = HashMap<Int, ImageSource>()
        try {
            for ((docIndex, path) in files.withIndex()) {
                val file = File(path)
                if (!file.isFile) throw IllegalArgumentException("输入文件不存在：$path")
                // S4-P3 B1：按扩展名分流。docIndex 在两条腿上是同一个序号 ⇒ 「选择顺序」不因为混排而变。
                val kind = imageKindOf(path)
                if (kind != null) {
                    require(kind != ImageKind.PNG) { PNG_NO_LEG + path }
                    val (widthPx, heightPx) = jpegDims(file)
                    images[docIndex] = ImageSource(docIndex, file, widthPx, heightPx)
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
                        // 图片没有「内容盒」这回事（裁白边的尺是 gs 的 %%BoundingBox）⇒ 整张都是墨迹。
                        // 照 §1 第 3 条的退化口径发同一条 code，不静默：用户勾了 --trim 就该看见它没生效。
                        warnings += Warning(
                            code = "trim-inactive",
                            severity = "warning",
                            docIndex = docIndex,
                            pageIndex = 0,
                            srcLabel = "${file.name} p1",
                            message = "图片输入没有内容盒（裁白边要的是 Ghostscript 的 %%BoundingBox），这页按整张图算：${file.name}",
                        )
                    }
                    continue
                }
                val doc = PDDocument.load(file)
                documents[docIndex] = doc
                val n = doc.numberOfPages
                // 与 nup.py:149 同式：多文件时 --pages 不适用（页序语义会变成「每个文件都选同一批」）
                val indices = if (files.size == 1) parsePages(pagesSpec, n) else (0 until n).toList()
                if (indices.isEmpty()) {
                    throw IllegalArgumentException("没有可用页面：--pages ${pagesSpec ?: ""} 在 ${n} 页的 $path 上选出 0 页")
                }
                val boxes = if (trim) gsBBoxes(path) else emptyList()
                for (i in indices) {
                    val page = doc.getPage(i)
                    val label = "${file.name} p${i + 1}"
                    val mediaBox = page.mediaBox
                    val media = RectPt(
                        mediaBox.lowerLeftX.toDouble(), mediaBox.lowerLeftY.toDouble(),
                        mediaBox.width.toDouble(), mediaBox.height.toDouble(),
                    )
                    val rotate = normalizeRotate(rawRotate(page, label))
                    // nup.py:150 用 **页号** 索引 gs 的每页输出（不是选页序号），所以越界时当「没有墨迹盒」
                    val ink = if (trim && i < boxes.size) boxes[i] else null
                    val resolved = resolveSourceRect(media, ink, trimInsetPt)
                    if (resolved == null) {
                        warnings += Warning(
                            code = "trim-inactive",
                            severity = "warning",
                            docIndex = docIndex,
                            pageIndex = i,
                            srcLabel = label,
                            message = "墨迹盒退化或越出 MediaBox，这页退回 MediaBox（裁白边没生效）：$label",
                        )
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
        if (reverse) sources.reverse()      // nup.py:171-172：整表反转（不是按组反转）
        return SourceBundle(sources, warnings, documents, images)
    }

    /**
     * `nup.py: parse_pages()` 的逐字移植：`1-5,8,10-` / `*` / 乱序保留 / 越界丢弃。
     * 保留用户给的顺序（页序语义在引擎侧，这里只做「选哪些、什么顺序」）。
     */
    internal fun parsePages(spec: String?, n: Int): List<Int> {
        if (spec.isNullOrEmpty()) return (0 until n).toList()
        val out = ArrayList<Int>()
        for (rawPart in spec.split(",")) {
            val part = rawPart.trim()
            if (part.isEmpty()) continue
            if (part == "*") {
                out += 0 until n
            } else if (part.contains('-')) {
                val a: String
                val b: String
                if (part.endsWith("-")) {
                    a = part.dropLast(1); b = ""
                } else {
                    val halves = part.split("-", limit = 2)
                    a = halves[0]; b = halves[1]
                }
                val start = if (a.isNotEmpty()) a.toInt() - 1 else 0
                val end = if (b.isNotEmpty()) b.toInt() else n
                out += start until minOf(end, n)
            } else {
                out += part.toInt() - 1
            }
        }
        return out.filter { it in 0 until n }
    }

    /**
     * Ghostscript 的 bbox 设备（`nup.py: gs_bboxes()` 同一把尺）。
     * 依赖 gs 是**有意的**：对拍的参照值就是 gs 的 `%%BoundingBox:`，换 PDFBox 的合并盒等于换基准。
     * gs 不可用 → IOException（不静默退回 MediaBox：那会让 `--trim` 看起来生效而其实没生效）。
     */
    private fun gsBBoxes(path: String): List<RectPt> {
        val boxes = ArrayList<IntArray>()
        val process = try {
            ProcessBuilder("gs", "-o", "/dev/null", "-sDEVICE=bbox", "-dBATCH", "-dNOPAUSE", path)
                .redirectErrorStream(true).start()
        } catch (e: Exception) {
            throw java.io.IOException("跑 gs（裁白边需要 ghostscript）失败：${e.message}", e)
        }
        val text = process.inputStream.bufferedReader().use { it.readText() }
        val rc = process.waitFor()
        for (line in text.lineSequence()) {
            if (!line.startsWith("%%BoundingBox:")) continue
            val nums = line.split(Regex("\\s+")).drop(1)
            if (nums.size < 4) continue
            val v = try { IntArray(4) { i -> nums[i].toInt() } } catch (e: NumberFormatException) { continue }
            boxes += intArrayOf(v[0], v[1], v[2], v[3])
        }
        if (boxes.isEmpty()) throw java.io.IOException("gs 没给出任何 %%BoundingBox:（exit $rc）→ 无法裁白边")
        return boxes.map { (x0, y0, x1, y1) ->
            // nup.py 的原型口径：退化盒（x1 ≤ x0 或 y1 ≤ y0）不当「没有墨迹」，而是交给
            // resolveSourceRect 判退 → 退回 MediaBox + trim-inactive（与原型同一条路径）
            RectPt(x0.toDouble(), y0.toDouble(), (x1 - x0).toDouble(), (y1 - y0).toDouble())
        }
    }
}
