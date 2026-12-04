package com.networkprint.app.pdf

import android.graphics.BitmapFactory
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import java.io.File
import java.util.Locale

/**
 * **语义镜像 `:pdfbox` 的 `PdfBoxImages.kt`**（S4-P3 的桌面图片腿，`pdfbox/src/main/kotlin/com/networkprint/pdfbox/PdfBoxImages.kt`）
 * 的设备侧那一份（S5-P4 A1）。分两份的理由与 [AppPdfLoader] 一样：`com.tom-roush:pdfbox-android` 的类全在
 * `com.tom_roush.*` 包下，桌面那份 `org.apache.pdfbox.*` 在设备上链接不上（宿主裁定 B1 路线 2）。
 *
 * 与桌面那份**同语义**的三条：
 *  · **JPEG 直嵌不重编码**：[ImageKind.JPEG] 那一条用 `PDImageXObject.createFromByteArray` 把**原始文件字节**
 *    包成 `/Filter /DCTDecode` 的图像 XObject ⇒ 判据 `device_image_passthrough` 量的是「产物里那条流与源文件逐字节相等」；
 *  · **像素尺寸只读头部**（JPEG 走 [jpegDims] 取第一个 SOFn；其余走 [bitmapDims] 的 `inJustDecodeBounds`），
 *    不跑完整解码器 ⇒ 大照片不会因为读尺寸而 OOM；
 *  · **px→pt 1:1**：一张图 = 一页，页面尺寸 = 像素数当 pt（图片没有 MediaBox，也没有 DPI 元数据参与版面）；
 *    「缩放到纸张」是 `:core` 求解器的活（I3 封顶 100%），loader 不预缩一次。
 *
 * 与桌面那份**故意不同**的一条（2026-12-06 宿主更正，写明白不藏着）：PNG / WebP / HEIC。
 * 桌面 `:pdfbox` 的 main 被 S2-P1b 判据 `pdfbox_module` 禁了图像解码库 ⇒ 那条路只认 PNG、给人话拒绝（本轮不动它）；
 * 设备侧有 `android.graphics.BitmapFactory` ⇒ PNG/WebP/HEIC 走 [ImageKind.BITMAP]：解码一次 +
 * `LosslessFactory.createFromImage`（pdfbox-android 自己的无损编码器 ⇒ `/FlateDecode`，带透明时另挂 `/SMask`）。
 * 于是**判据也不同**：JPEG 比字节，其它格式比**像素**（判据 `device_image_other_formats`）。
 * 只有手机解不出来的才拒绝，且给人话（[bitmapDecodeRejectedText]）—— 不静默跳过、不猜尺寸、不转成 JPEG。
 */
internal enum class ImageKind {
    /** 原始字节直接就是 PDF 里的 `/DCTDecode` 流（零转码）。 */
    JPEG,

    /** 需要先解码成位图再无损重嵌（`/FlateDecode`）：png / webp / heic / heif。 */
    BITMAP,
}

/**
 * 扩展名 → 图片种类（大小写不敏感）。`null` = 走 PDF 腿（`PDDocument.load`）。
 * 种类划分与 `:pdfbox` 的 `imageKindOf` 同名同形，**产出能力不同**（见文件头那条「故意不同」）。
 */
internal fun imageKindOf(path: String): ImageKind? =
    when (path.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
        "jpg", "jpeg" -> ImageKind.JPEG
        "png", "webp", "heic", "heif" -> ImageKind.BITMAP
        else -> null
    }

/**
 * 手机解不出来时的哪一句人话（裁定 H5 的新口径：平台解不出来的格式才明确拒绝）。
 * 走 [IllegalArgumentException] ⇒ [EngineRun] 记 rc=2 并把这句原文送到 logcat / 页内文案：
 * 既不是「静默跳过这一张」，也不是「换个格式再试一次」。
 */
internal fun bitmapDecodeRejectedText(path: String) =
    "这张图片手机解不出来（这一轮认 JPG / PNG / WebP / HEIC）：$path —— 不静默跳过、不猜尺寸、也不转成别的格式。"

/**
 * 一张图片输入（与 `:pdfbox` 的 `ImageSource` 同形状）：像素尺寸在加载时读好，字节留在磁盘侧（嵌的时候才读）。
 */
internal class ImageSource(
    val docIndex: Int,
    val file: File,
    val kind: ImageKind,
    val widthPx: Int,
    val heightPx: Int,
) {

    /** 版面侧的页面尺寸 = 像素数当 pt（见文件头的口径）。 */
    val widthPt: Double get() = widthPx.toDouble()

    val heightPt: Double get() = heightPx.toDouble()

    /**
     * 挂到 [doc] 上的图像 XObject：
     *  · [ImageKind.JPEG]：原始文件字节 + `/DCTDecode`（不重编码）；
     *  · [ImageKind.BITMAP]：`BitmapFactory` 解码一次 + `LosslessFactory`（`/FlateDecode` 无损；带透明时 `/SMask`）。
     * 每个输出文档一份；同一张图被多版复用时由 [AppPdfImposer] 的缓存去重。
     */
    fun toXObject(doc: PDDocument): PDImageXObject = when (kind) {
        ImageKind.JPEG -> PDImageXObject.createFromByteArray(doc, file.readBytes(), file.name)
        ImageKind.BITMAP -> {
            val bitmap = BitmapFactory.decodeFile(file.path)
                ?: throw IllegalArgumentException(bitmapDecodeRejectedText(file.path))
            LosslessFactory.createFromImage(doc, bitmap)
        }
    }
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

/**
 * 非 JPEG 图片的像素尺寸：`inJustDecodeBounds = true` 只读文件头（不分配像素），读不出来 = 手机解不出这个格式
 * ⇒ [IllegalArgumentException]（[bitmapDecodeRejectedText]，rc=2）。HEIC 能不能解由机型决定（Honor/Huawei 的
 * `BitmapFactory` 认 HEIF，别家不一定）⇒ 解不出来就走这一句，不猜尺寸。
 */
internal fun bitmapDims(file: File): Pair<Int, Int> {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, options)
    val width = options.outWidth
    val height = options.outHeight
    if (width <= 0 || height <= 0) throw IllegalArgumentException(bitmapDecodeRejectedText(file.path))
    return width to height
}

private fun u16(b: ByteArray, at: Int): Int =
    ((b[at].toInt() and 0xFF) shl 8) or (b[at + 1].toInt() and 0xFF)
