package com.networkprint.app.pdf

import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import java.io.File
import java.util.Locale

/**
 * **语义镜像 `:pdfbox` 的 `PdfBoxImages.kt`**（S4-P3 的桌面图片腿，`pdfbox/src/main/kotlin/com/networkprint/pdfbox/PdfBoxImages.kt`）
 * 的设备侧那一份（S5-P4 A1）。分两份的理由与 [AppPdfLoader] 一样：`com.tom-roush:pdfbox-android` 的类全在
 * `com.tom_roush.*` 包下，桌面那份 `org.apache.pdfbox.*` 在设备上链接不上（宿主裁定 B1 路线 2）。
 *
 * 与桌面那份**逐字同语义**的三条：
 *  · **JPEG 直嵌不重编码**：[ImageSource.toXObject] 用 `PDImageXObject.createFromByteArray` 把**原始文件字节**
 *    包成 `/Filter /DCTDecode` 的图像 XObject ⇒ 判据 `device_image_passthrough` 量的是「产物里那条流与源文件逐字节相等」；
 *  · **像素尺寸只读头部**（[jpegDims] 取第一个 SOFn），不跑解码器 ⇒ 大照片不会因为读尺寸而 OOM；
 *  · **px→pt 1:1**：一张图 = 一页，页面尺寸 = 像素数当 pt（图片没有 MediaBox，也没有 DPI 元数据参与版面）；
 *    「缩放到纸张」是 `:core` 求解器的活（I3 封顶 100%），loader 不预缩一次。
 *
 * 与桌面那份**故意不同**的一条（写明白，不藏着）：PNG。
 * 桌面侧 `:pdfbox` 的 main 被 S2-P1b 判据 `pdfbox_module` 禁了图像解码库 ⇒ 只认 PNG、给人话拒绝；
 * 设备侧同样只产出 JPEG 这一条腿，PNG 走 [PNG_REJECTED_TEXT]（S5-P4 brief §7 H5：明确拒绝、不静默忽略、不转码）。
 */
internal enum class ImageKind {
    JPEG,

    /** 认得 PNG 只为了给人话的拒绝，不是一条产出腿（H5）。 */
    PNG,
}

/** 扩展名 → 图片种类（大小写不敏感）。`null` = 走 PDF 腿（`PDDocument.load`）。与 `:pdfbox` 的 `imageKindOf` 同一条。 */
internal fun imageKindOf(path: String): ImageKind? =
    when (path.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
        "jpg", "jpeg" -> ImageKind.JPEG
        "png" -> ImageKind.PNG
        else -> null
    }

/**
 * PNG 的那一句人话（S5-P4 A1 + 裁定 H5）。走 [IllegalArgumentException] ⇒ [EngineRun] 记 rc=2 并把这句原文
 * 送到 logcat / 页内文案：既不是「静默跳过这一张」，也不是「当 PDF 去 load」。
 */
internal const val PNG_REJECTED_TEXT =
    "本轮只支持 JPG 照片：PNG 在手机上没有可用的产出腿（不解码、不转码，也不静默跳过这一张）。" +
        "请把这个 PNG 先转成 JPG，或改用 PDF 输入："

/**
 * 一张图片输入（与 `:pdfbox` 的 `ImageSource` 同形状）：像素尺寸在加载时读好，字节留在磁盘侧（嵌的时候才读）。
 * 只有 JPEG 一条腿：[AppPdfLoader.load] 已经在分流处把 PNG 挡掉，这里不留第二条静默路径。
 */
internal class ImageSource(val docIndex: Int, val file: File, val widthPx: Int, val heightPx: Int) {

    /** 版面侧的页面尺寸 = 像素数当 pt（见文件头的口径）。 */
    val widthPt: Double get() = widthPx.toDouble()

    val heightPt: Double get() = heightPx.toDouble()

    /**
     * 挂到 [doc] 上的图像 XObject：原始 JPEG 字节 + `/DCTDecode`（不重编码）。
     * 每个输出文档一份；同一张图被多版复用时由 [AppPdfImposer] 的缓存去重。
     */
    fun toXObject(doc: PDDocument): PDImageXObject =
        PDImageXObject.createFromByteArray(doc, file.readBytes(), file.name)
}

/**
 * 像素尺寸从 JPEG 标记段读（照 `:pdfbox` 的 `jpegDims`）：取第一个 SOFn（`0xC0..0xCF`，排除
 * `C4/C8/CC` = DHT / JPEG-LS / codec 扩展）。读不出来就 [IllegalArgumentException]（这张图不该被送进来），
 * 不静默当 0×0 —— 0 尺寸会让求解器算出一个「塞得下的空格子」。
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
