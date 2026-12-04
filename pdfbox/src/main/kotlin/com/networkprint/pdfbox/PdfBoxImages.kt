package com.networkprint.pdfbox

import java.io.File
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.pdmodel.graphics.image.PDImageXObject

/**
 * 图片输入的半边（S4-P3 B1 + B5，FR-102 / FR-105，宿主裁定 H3）。
 *
 * 三条硬约束：
 *  · **JPEG 直嵌**：`PDImageXObject.createFromByteArray` 把**原始字节**包成 `/Filter /DCTDecode` 的图像 XObject，
 *    不解码、不重编码（判据 4 量的就是「产物里那条流与源文件逐字节相等」）；
 *  · **图像解码库不许进 `:pdfbox` 的 main**（S2-P1b 判据 `pdfbox_module` 机械守着 `java.awt` / 图像 IO 这两个
 *    import，理由 = `:app` 要能直接消费同一份源码）⇒ H3 的另一半「PNG 解码后走 `/FlateDecode` 重编码」
 *    本轮**没做**：判据里没有它，而做它就要引进被禁的解码器 ⇒ 只认得 PNG、并给人话的拒绝（[PNG_NO_LEG]），不静默；
 *  · **几何口径 px→pt 1:1**：一页 = 一张图，页面尺寸 = 像素数当 pt。图片没有 MediaBox，也没有 DPI 元数据
 *    参与版面（样本是 72 dpi 生成 ⇒ 像素数 == 票面 pt 数）；「缩放到纸张」是求解器的活（I3 封顶 100%），
 *    loader 不预缩一次，否则等于两处各算一遍缩放。
 *
 * 图片**不参与裁白边**：`--trim` 的尺是 Ghostscript 的 `%%BoundingBox:`（内容盒），图片没有内容盒
 * （整张都是墨迹），所以图片不调 gs，由 loader 发一条既有的 `trim-inactive` 说明它没生效。
 */
internal enum class ImageKind {
    JPEG,

    /** 认得 PNG 只为了给人话的拒绝，不是一条产出腿。 */
    PNG,
}

/** 扩展名 → 图片种类（大小写不敏感）。`null` = 走 PDF 腿（`PDDocument.load`）。 */
internal fun imageKindOf(path: String): ImageKind? =
    when (path.substringAfterLast('.', "").lowercase(java.util.Locale.ROOT)) {
        "jpg", "jpeg" -> ImageKind.JPEG
        "png" -> ImageKind.PNG
        else -> null
    }

/** PNG 缺口的那一句人话（loader 分流处用；不静默当成 0 尺寸，也不把它当 PDF 去 load）。 */
internal const val PNG_NO_LEG =
    "PNG 输入没有可用的产出腿（本轮没做）：PNG 要「解码 + /FlateDecode 重编码」（H3 的另一半），而图像解码库 " +
        "被 S2-P1b 判据 pdfbox_module 禁在 :pdfbox 的 main 里（:app 要直接消费同一份源码；手机那半边走 BitmapFactory）。" +
        "本轮可用的图片输入 = jpg/jpeg："

/**
 * 一张图片输入：像素尺寸从**头部**读（不跑解码器 ⇒ H3 的「不 OOM」），字节留在磁盘侧（嵌的时候才读）。
 * 只有 JPEG 一条腿：[PdfBoxLoader.load] 已经在分流处把 PNG 挡掉，这里不留第二条静默路径。
 */
internal class ImageSource(val docIndex: Int, val file: File, val widthPx: Int, val heightPx: Int) {

    /** 版面侧的页面尺寸 = 像素数当 pt（见文件头的口径）。 */
    val widthPt: Double get() = widthPx.toDouble()
    val heightPt: Double get() = heightPx.toDouble()

    /**
     * 挂到 [doc] 上的图像 XObject：原始 JPEG 字节 + `/DCTDecode`。
     * 每个输出文档一份（XObject 属于那份 PDF）；同一张图被多版复用时由 [PdfBoxImposer] 的缓存去重。
     */
    fun toXObject(doc: PDDocument): PDImageXObject =
        PDImageXObject.createFromByteArray(doc, file.readBytes(), file.name)
}

/**
 * 像素尺寸从 JPEG 标记段读：取第一个 SOFn（`0xC0..0xCF`，排除 `C4/C8/CC` = DHT / JPEG-LS / codec 扩展）。
 * 读不出来就 [IllegalArgumentException]（用法错：这张图不该被送进来），不静默当 0×0。
 */
internal fun jpegDims(file: File): Pair<Int, Int> {
    val bytes = file.readBytes()
    val path = file.path
    require(bytes.size > 4 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte()) {
        "不是 JPEG（缺 SOI 标记）：$path"
    }
    var i = 2
    while (i + 9 < bytes.size) {
        if (bytes[i] != 0xFF.toByte()) { i++; continue }
        var marker = bytes[i + 1].toInt() and 0xFF
        while (marker == 0xFF && i + 2 < bytes.size) { i++; marker = bytes[i + 1].toInt() and 0xFF }
        if (marker in 0xC0..0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
            val height = u16(bytes, i + 5)
            val width = u16(bytes, i + 7)
            require(width > 0 && height > 0) { "JPEG 的 SOF 段给出 0 尺寸：$path" }
            return width to height
        }
        // 独立标记（SOI/EOI/RSTn）没有长度字段；SOFn 上面已接住，其余按「2 字节长度 + 载荷」跳。
        if (marker == 0x01 || (marker in 0xD0..0xD9)) { i += 2; continue }
        val segment = u16(bytes, i + 2)
        require(segment > 0) { "JPEG 标记段长度非法（marker=0x${marker.toString(16)}）：$path" }
        i += 2 + segment
    }
    throw IllegalArgumentException("JPEG 里找不到 SOF0/SOF1/SOF2/SOF3（读不出宽高）：$path")
}

private fun u16(b: ByteArray, at: Int): Int =
    ((b[at].toInt() and 0xFF) shl 8) or (b[at + 1].toInt() and 0xFF)
