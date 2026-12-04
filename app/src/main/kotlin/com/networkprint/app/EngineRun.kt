package com.networkprint.app

import android.content.Context
import com.networkprint.app.pdf.AppPdfImposer
import com.networkprint.app.pdf.AppPdfLoader
import com.networkprint.core.LayoutEngine
import com.networkprint.core.LayoutFailure
import com.networkprint.core.OneToOnePolicy
import com.networkprint.core.Papers
import com.networkprint.core.Plan
import com.networkprint.core.Warning
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * 一次「load → plan → impose」的结果（UI 的状态行与自检广播的 rc 都从这里出去）。
 * `Fail.rc` 用 `:cli` 的退出码口径（`Main.kt` 的 1=LayoutFailure / 2=用法或输入错）；
 * 多出来的 3 只给「没预料到的异常」：UI 要有文案、logcat 要有 rc，不许静默。
 */
sealed class RunResult {
    /**
     * `dpiHints` = 本轮需要提示的照片格（S5-P4 A4）：UI 渲在预览下方，自检把它送进 logcat（判据 5 的原文），
     * 两边读的是同一份计算结果（不是两条实现）。计算本身在 [photoDpiHints]，只读现成的 plan。
     * `loaderWarnings` = 加载期的 warning（S5-P4 §2b 的 `trim-inactive`）：与 plan.warnings 一起写进 plan.json，
     * UI 的结果行也把两边拼起来显示——「不静默」在设备侧就是这三处（文件 / 页面 / logcat）。
     */
    data class Ok(
        val plan: Plan,
        val planJsonFile: File,
        val outPdfFile: File,
        val dpiHints: List<DpiHint> = emptyList(),
        val loaderWarnings: List<Warning> = emptyList(),
    ) : RunResult()
    data class Fail(val rc: Int, val text: String) : RunResult()
}

/**
 * UI 与 `DEBUG_SELFTEST` 广播共用的**同一条管线**：差别只在「谁触发、在哪个线程」，不在算法或参数默认值。
 *
 * 几何只有一份 = `:core` 的 [LayoutEngine.plan]（宿主裁定 B1-2「app 侧零几何」，判据 7 `app_no_geometry`）；
 * PDF 读写走设备侧那一份 [AppPdfLoader] / [AppPdfImposer]（与 `:pdfbox` 同语义，理由见那两个文件的头注释）。
 * `OneToOnePolicy.THROW` 与 `:cli` 一致（decisions 2026-12-06 B4：THROW 才能与 `nup.py` 的 exit 1 对拍），
 * 判据 5 比的是同一份 plan，所以这里不能换成 WARN。
 */
object EngineRun {

    const val RC_OK = 0
    const val RC_LAYOUT = 1
    const val RC_INPUT = 2
    const val RC_UNEXPECTED = 3

    /** D-3 的输出目录：`getExternalFilesDir(null)/S3a`（brief §1 的 `adb pull` 路径）。 */
    fun outDir(context: Context): File {
        val root = context.getExternalFilesDir(null) ?: context.filesDir
        return File(root, "S3a")
    }

    fun run(context: Context, inputs: List<String>, params: PrintParams): RunResult =
        try {
            require(params.paper in Papers.byName) {
                // 纸名先判（与 Main.kt 同一条）：闭集外的名字是用法错（rc=2），不是版面失败（rc=1）。
                "unknown-paper：未知纸张 ${params.paper}（可选：${Papers.byName.keys.sorted().joinToString()}）"
            }
            val src = AppPdfLoader.load(context, inputs, params.trim)
            try {
                val plan = LayoutEngine.plan(src.sources, params.spec(), OneToOnePolicy.THROW)
                val outDir = outDir(context)
                outDir.mkdirs()
                val jsonFile = File(outDir, "plan.json")
                jsonFile.writeText(PlanJsonWriter.planJson(plan, src.warnings))
                // S5-P4 A3：模板到底套上了什么（解析后的实际值）。另开一份文件，plan.json 一个字节不动
                // （那份被 S2-P1c 判据 paper_log 绑死，理由见 PrintParams.kt 里 resolvedJson 的文件头）。
                File(outDir, "resolved.json").writeText(resolvedJson(params))
                val pdfFile = File(outDir, "out.pdf")
                BufferedOutputStream(FileOutputStream(pdfFile)).use { AppPdfImposer.impose(src, plan, it) }
                RunResult.Ok(plan, jsonFile, pdfFile, photoDpiHints(plan, src.allImages()), src.warnings)
            } finally {
                src.close()
            }
        } catch (e: LayoutFailure) {
            RunResult.Fail(RC_LAYOUT, failureText(e))
        } catch (e: IllegalArgumentException) {
            RunResult.Fail(RC_INPUT, "参数不对：${e.message}")
        } catch (e: IOException) {
            // D-5：文件被删 / 加密 / 损坏（PDFBox 的 InvalidPasswordException 也是 IOException 的子类），
            // 以及裁白边渲页时 pdfbox-android 报错——同一条出口，都有原文，都不静默。
            RunResult.Fail(RC_INPUT, "读不了这个文件（被删／加密／损坏）：${e.message}")
        } catch (e: Exception) {
            RunResult.Fail(RC_UNEXPECTED, "失败：${e::class.java.simpleName}：${e.message}")
        }

    /**
     * `LayoutFailure.code` → 中文页内文案（D-5；layout-spec §7.2 的闭集，decisions 2026-12-06 C2）。
     * 闭集外的 code 原样带出消息，不套一层「未知错误」把线索抹掉。
     */
    fun failureText(e: LayoutFailure): String = when (e.code) {
        "no-layout" -> "这个参数组合排不出版面：${e.message}"
        "unknown-paper" -> "不认识这个纸张名：${e.message}"
        "one-to-one-does-not-fit" -> "1:1 也塞不进这张纸（换档位或换纸张）：${e.message}"
        else -> "${e.code}：${e.message}"
    }
}
