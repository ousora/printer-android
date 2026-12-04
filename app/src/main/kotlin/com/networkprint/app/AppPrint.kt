package com.networkprint.app

import android.app.Activity
import android.content.Context
import android.graphics.pdf.PdfRenderer
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintJob
import android.print.PrintManager
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * E-2 的打印腿（适配器半边）：把「引擎产出的那份 PDF」**按字节**交给系统打印服务。
 *
 * 三条约束决定了这里只做一次字节复制：
 *  · **H1（brief §7）**：预览与打印必须吃同一份 PDF ⇒ 适配器不许重新拼版、不许重新排版、不许改字节；
 *  · **H2**：通道 = [PrintManager] → 已启用的系统 print service（requirements §15.2 EXP-1 实测这条通道保矢量，
 *    A1 因此锁定）；不直连 IPP、不做自定义 media；
 *  · brief §3：不引第三方打印库。
 *
 * [dumpTo] 不再用于判据 3（判据 3 直调 `onWrite`，见下面 [AppPrint] 的类注释），但真打腿上留了一个可选的
 * tee 目标：把框架实际拿走的同一份字节再落一份到盘上，供事后核（默认 null = 不 tee）。
 */
internal class ByteCopyPrintAdapter(
    private val source: File,
    private val dumpTo: File? = null,
) : PrintDocumentAdapter() {

    /** onWrite 的失败原文 / 它报的页范围（进 logcat 与报告）。 */
    var writeError: String? = null
        private set
    var writtenRanges: String = ""
        private set

    /** 页数只用于 `onLayout` 的 [PrintDocumentInfo]；判据 3 核页数读的是本轮 plan，不是这个数。 */
    private fun pageCount(): Int {
        if (!source.isFile) return 0
        val fd = ParcelFileDescriptor.open(source, ParcelFileDescriptor.MODE_READ_ONLY)
        return try {
            val renderer = PdfRenderer(fd)
            try {
                renderer.pageCount
            } finally {
                renderer.close()
            }
        } catch (e: Exception) {
            0
        } finally {
            fd.close()
        }
    }

    override fun onLayout(
        oldAttributes: PrintAttributes,
        newAttributes: PrintAttributes,
        cancellationSignal: CancellationSignal,
        callback: LayoutResultCallback,
        metadata: android.os.Bundle?,
    ) {
        if (cancellationSignal.isCanceled) {
            callback.onLayoutCancelled()
            return
        }
        val pages = pageCount()
        if (pages == 0) {
            // E-5：这份文件打不出来 ⇒ 人话文案，不抛异常砸 UI
            callback.onLayoutFailed("要打印的 PDF 没有页或读不了：${source.name}")
            return
        }
        // 用户在系统打印界面里选的纸张/分辨率照原样接受（H2：app 不指定自定义 media）
        callback.onLayoutFinished(PrintDocumentInfo.Builder(source.name).setPageCount(pages).build(), true)
    }

    override fun onWrite(
        pages: Array<PageRange>,
        destination: ParcelFileDescriptor,
        cancellationSignal: CancellationSignal,
        callback: WriteResultCallback?,
    ) {
        if (!source.isFile) {
            writeError = "要打印的那份文件不在盘上了：${source.path}"
            callback?.onWriteFailed(writeError)
            return
        }
        val ranges = if (pages.isEmpty()) arrayOf(PageRange.ALL_PAGES) else pages
        try {
            // 框架 owns 这个 fd（它在 onWrite 返回后关掉）；这里只写不关 ⇒ 用 FileDescriptor 构造（不会把 fd 一起关）
            FileOutputStream(destination.fileDescriptor).use { out -> source.inputStream().use { it.copyTo(out) } }
            dumpTo?.let { tee ->
                tee.parentFile?.mkdirs()
                FileOutputStream(tee).use { out -> source.inputStream().use { it.copyTo(out) } }
            }
            writtenRanges = ranges.joinToString(",") { "${it.start}-${it.end}" }
            callback?.onWriteFinished(ranges)
        } catch (e: Exception) {
            writeError = "把 PDF 写给打印服务时失败：${e::class.java.simpleName}：${e.message}"
            callback?.onWriteFailed(writeError)
        }
    }
}

/**
 * E-2 的打印腿（派发半边）。
 *
 * 两条腿共用同一个 [ByteCopyPrintAdapter]，但只有真打那条经 `PrintManager`：
 *  · [dumpOnWrite] = 判据 3 的 `--ez printdump true`：直接调 `onWrite`（自己开目标 fd、callback 传 `null`）
 *    ⇒ **不造 print job、不弹系统打印界面、不会误出纸**（宿主 2026-12-04 裁定：判据 3 不许再走 `PrintManager.print`，
 *    因为 `PrintJob.cancel()` 是异步的而界面是真人能点的 ⇒ 今晚已经误出过一张）；
 *  · [dispatchPrint] = 真打（弹系统打印界面，**由用户点打印**，brief §7 H3）。
 *
 * `WriteResultCallback` 的构造函数在 SDK 里是 package-private（javap android-37.1 实证）⇒ 不能自己子类化一个桩；
 * 所以 `onWrite` 的 callback 参数在 Kotlin 里声明为可空，自检腿传 `null`（框架腿永远传真 callback）。
 */
object AppPrint {

    private val stampFormat = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT)

    /**
     * job 名的形状（判据 4 靠它从 `dumpsys print` 里认出本次 job）：`S3P2b-<输入名>-<时间戳>`
     * = brief §6 #4 要的「名称含时间戳/输入名」。判据 3 的那条腿用 `S3P2b-onwrite-<时间戳>`，
     * 名字里带 `onwrite` ⇒ 台账/判据 4 一眼能分清「测 onWrite 的 job」与「真出纸的 job」。
     */
    fun jobName(source: File): String = "S3P2b-${source.nameWithoutExtension}-${stampFormat.format(Date())}"

    /**
     * 判据 3：直接调 [ByteCopyPrintAdapter.onWrite]，目标 = 自己开的 [target]，callback = `null`（见类注释）。
     * 返回（写出的字节数，onWrite 报的页范围）。**不走 PrintManager ⇒ 不弹界面、不出纸。**
     *
     * @throws IOException 源文件不在 / `onWrite` 自己报了失败 / 目标没落地
     */
    fun dumpOnWrite(source: File, target: File): Pair<Long, String> {
        if (!source.isFile) throw IOException("要打印的那份文件不在盘上了：${source.path}")
        target.parentFile?.mkdirs()
        if (target.exists() && !target.delete()) throw IOException("删不掉旧的 ${target.path}")
        val adapter = ByteCopyPrintAdapter(source)
        val fd = ParcelFileDescriptor.open(
            target,
            ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_TRUNCATE,
        )
        adapter.onWrite(arrayOf(PageRange.ALL_PAGES), fd, CancellationSignal(), null)
        adapter.writeError?.let { throw IOException("onWrite 失败：$it") }
        if (!target.isFile) throw IOException("onWrite 没有把字节写到 ${target.path}")
        return target.length() to "ranges=${adapter.writtenRanges}（直调 onWrite，无 print job）"
    }

    /**
     * 真打：送进系统打印服务，界面上的「打印」按钮由**用户**点（H3）。
     * 返回 `null` = 已送出；非空 = 一句人话文案（E-5：系统打印服务没启用 / 被拦 / 被取消都不许崩）。
     *
     * **必须从后台线程调用**：派发投到 main looper 再等回执，在主线程调 = 自己等自己。
     */
    fun dispatchPrint(context: Context, source: File, jobName: String): String? {
        if (!source.isFile) return "要打印的那份文件不在盘上了：${source.path}"
        val dispatch = dispatchOnMain(context, ByteCopyPrintAdapter(source), jobName)
        return dispatch.problem
            ?: if (dispatch.job == null) "系统打印服务没回 job 对象（可能被系统拦下）：job=$jobName" else null
    }

    private class Dispatch(val job: PrintJob?, val problem: String?)

    private fun dispatchOnMain(context: Context, adapter: ByteCopyPrintAdapter, jobName: String): Dispatch {
        // 实测：application context 调 PrintManager.print 被拒（IllegalStateException: Can print only from an activity）
        // ⇒ 只能借 app 自己记着的 Activity（[AppActivities]）；没有就明说，不静默换个 context 硬试。
        val host: Activity? = (context as? Activity) ?: AppActivities.current()
        if (host == null) {
            return Dispatch(null, "送打失败：系统只允许从 Activity 打印，而 app 界面没开着（job=$jobName）")
        }
        val slot = arrayOfNulls<PrintJob>(1)
        var problem: String? = null
        val done = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post {
            val outcome = runCatching {
                val manager = host.getSystemService(PrintManager::class.java)
                    ?: error("这台机器上没有 PrintManager（系统打印服务不可用）")
                manager.print(jobName, adapter, attributes())
            }
            slot[0] = outcome.getOrNull()
            problem = outcome.exceptionOrNull()?.let {
                "送打失败（${it::class.java.simpleName}）：${it.message}；job=$jobName"
            }
            done.countDown()
        }
        if (!done.await(20, TimeUnit.SECONDS)) {
            return Dispatch(null, "系统打印服务 20 s 没有回应（可能被系统拦下）：job=$jobName")
        }
        return Dispatch(slot[0], problem)
    }

    /** brief §2 E-2 / §7 H2：A4 纵向 + 其余默认，**不指定**自定义 media（S5 才碰直连 IPP）。 */
    private fun attributes(): PrintAttributes =
        PrintAttributes.Builder().setMediaSize(PrintAttributes.MediaSize.ISO_A4).build()
}
