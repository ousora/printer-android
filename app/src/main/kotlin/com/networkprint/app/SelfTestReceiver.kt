package com.networkprint.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.print.PageRange
import android.util.Log
import com.networkprint.core.PageOrder
import java.io.File
import kotlin.concurrent.thread

/**
 * D-3 的自检入口。H2 把它钉成**调试入口，不是产品功能**，两条一起满足：
 *  · 注册只在 debug 变体的合并清单里（`app/src/debug/AndroidManifest.xml`，`exported="false"`）
 *    ⇒ release 的清单里根本没有这个 receiver；
 *  · `onReceive` 开头再挡一次 `BuildConfig.DEBUG` ⇒ 即使有人把清单改回来，release 也不做事。
 *
 * IO 走后台线程：`onReceive` 在主线程，`PDDocument.load` + 求解 100 页文档会 ANR。
 * `goAsync()` 让 receiver 的 result（`setResultCode`/`setResultData`）能在后台线程里落，
 * 广播本身不被当场掐掉。
 *
 * S3-P2b 加的四条 extra（判据 2/3/4 的入口，仍走 [EngineRun] 那条管线，不另开一条）：
 *  · `--ez preview true` → 渲本轮 `out.pdf` 的第 1 页到 `S3a/preview.png`（判据 2）；
 *  · `--ez printdump true` → 直调 `ByteCopyPrintAdapter.onWrite` 落 `S3a/print.pdf`（判据 3；不造 print job、
 *    不弹系统打印界面、不出纸）；
 *  · `--ez print true` [+ `--es jobname <名>`] → 真送打（判据 4；界面上的「打印」仍由**用户**点，H3）；
 *  · `--es directpdf <设备上的路径>` → 跳过引擎，直接对这份**已经拼好**的 PDF 做上面三条腿。
 *    这条是宿主裁定 D3-A 的直打腿（桌面 `nupcli --trim` 产物推上来只预览 + 送打；设备侧自己的裁白边
 *    走 `--ez trim true`，见 `AppInkTrim`）。
 *
 * S5-P4 加的两条（判据 3/4/5 的入口，仍走同一条 [EngineRun] 管线）：
 *  · `--es input <a,b,c,…>` → **多文件**（逗号分隔，顺序 = 给出的顺序，不排序；裁定 H2）。单值照旧有效
 *    （S3-P2a/S3-P2b/S4-P3 的单输入判据语义逐字不变）；
 *  · `--es preset invoice` → 模板（[PrintParams.withPreset]）；**显式 extra 压模板**（`--es up 2 --es preset invoice` ⇒ up=2）。
 *    解析结果落 `S3a/resolved.json`，不进 plan.json。
 */
class SelfTestReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (!BuildConfig.DEBUG) {
            setResultCode(RC_DISABLED)
            setResultData(RC_DISABLED.toString())
            Log.w(TAG, "DEBUG_SELFTEST 被忽略：这不是 debug 构建（H2）")
            return
        }
        val pending = goAsync()
        val inputs = inputsFrom(intent)
        val directPdf = extra(intent, EXTRA_DIRECT_PDF)
        val preset = paramsFrom(intent)
        val params = preset.params
        thread(name = "selftest") {
            val rc = try {
                when {
                    !directPdf.isNullOrBlank() -> {
                        // D3-A 的腿：这份 PDF 已经在 Linux 侧拼好（含 --trim），设备只预览 + 送打
                        val artifact = File(directPdf)
                        if (!artifact.isFile) {
                            Log.e(TAG, "selftest rc=${EngineRun.RC_INPUT}：--es directpdf 指的文件不在盘上：$directPdf")
                            EngineRun.RC_INPUT
                        } else {
                            Log.i(TAG, "selftest direct=1 artifact=${artifact.path}（跳过引擎，不算裁边尺）")
                            legs(context, artifact, intent)
                        }
                    }
                    inputs.isEmpty() -> {
                        Log.e(TAG, "selftest rc=${EngineRun.RC_INPUT}：缺 --es input <pdf/jpg 路径（多个用逗号分隔）")
                        EngineRun.RC_INPUT
                    }
                    else -> {
                        if (preset.presetName != null) Log.i(TAG, "selftest ${preset.note()}")
                        val result = EngineRun.run(context, inputs, params)
                        val pdf = (result as? RunResult.Ok)?.outPdfFile
                        val runRc = report(result)
                        if (pdf == null || runRc != EngineRun.RC_OK) runRc
                        else legs(context, pdf, intent)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "selftest rc=${EngineRun.RC_UNEXPECTED}：${e::class.java.simpleName} ${e.message}", e)
                EngineRun.RC_UNEXPECTED
            }
            // PendingResult 而不是 `this`：实测（tmp/reports/S3-P2a.impl.md §1.5）在后台线程里调
            // BroadcastReceiver.setResultCode 会抛 IllegalStateException("Call while result is not pending")
            // 把进程当场砸掉（FATAL EXCEPTION: selftest）。goAsync() 给的就是这个口。
            pending.setResultCode(rc)
            pending.setResultData(rc.toString())
            pending.finish()
        }
    }

    /**
     * P2b 的三条腿（预览 / `onWrite` 落盘 / 送打）。都吃**同一份** [pdf]：判据 2 与判据 3 因此量的是
     * 同一轮、同一份字节（H1）。没给任何 flag 时什么都不做 ⇒ S3-P2a 的判据语义不变。
     * 失败一律记 rc（不静默）：文案进 logcat，判据靠 logcat 的本轮 `selftest rc=` 绑定。
     */
    private fun legs(context: Context, pdf: File, intent: Intent): Int {
        val outDir = EngineRun.outDir(context)
        if (flag(intent, EXTRA_PREVIEW)) {
            val png = AppPreview.pngFile(context)
            val (pxW, pxH) = AppPreview.renderFirstPage(pdf, png)
            Log.i(TAG, "selftest preview ${png.path} ${pxW}x${pxH} src=${pdf.path}")
        }
        if (flag(intent, EXTRA_PRINTDUMP)) {
            // 宿主裁定 D6：允许自检传页范围（1-based，与 pdfinfo / pdftoppm / pdftotext 同口径）⇒
            // 没传 = 整份照拍（落 `print.pdf`，字节 sha256 必须与 out.pdf 同值）；
            // 传了 = 只交那些页（落 `print.cut.pdf`，页数必须等于范围里的页数）。
            val rangesText = extra(intent, EXTRA_RANGES)
            val ranges = pageRanges(rangesText)
            if (ranges == null) {
                Log.e(TAG, "selftest rc=${EngineRun.RC_INPUT}：--es ranges 读不出页范围（要的是「2-2」这种 a-b，1-based）：${rangesText}")
                return EngineRun.RC_INPUT
            }
            val cut = !rangesText.isNullOrBlank()
            val dump = File(outDir, if (cut) "print.cut.pdf" else "print.pdf")
            val (bytes, note) = AppPrint.dumpOnWrite(pdf, dump, ranges.toTypedArray())
            Log.i(TAG, "selftest printdump ${dump.path} ${bytes}B $note src=${pdf.path} ranges=${rangesText ?: "ALL"}")
        }
        if (flag(intent, EXTRA_PRINT)) {
            val job = extra(intent, EXTRA_JOB) ?: AppPrint.jobName(pdf)
            val problem = AppPrint.dispatchPrint(context, pdf, job)
            if (problem != null) {
                Log.e(TAG, "selftest rc=${EngineRun.RC_INPUT} $problem")
                return EngineRun.RC_INPUT
            }
            // 判据 4 的绑定行：job 名必须在这里出现过一次，才算「本轮送出去的」
            Log.i(TAG, "selftest print job=$job src=${pdf.path}")
        }
        return EngineRun.RC_OK
    }

    private fun report(result: RunResult): Int = when (result) {
        is RunResult.Ok -> {
            val plan = result.plan
            val first = plan.sheets.firstOrNull()
            Log.i(
                TAG,
                "selftest rc=${EngineRun.RC_OK} 源页数=${plan.sheets.sumOf { it.placements.size }}" +
                    " 版数=${plan.sheets.size} 每版=${first?.cols ?: 0}x${first?.rows ?: 0}" +
                    " minScale=${first?.minScale} 等效字号=${plan.equivalentFontSize()}pt" +
                    " plan=${result.planJsonFile.path} out=${result.outPdfFile.path}",
            )
            // S5-P4 A4 的判据腿：UI 预览下方那一行，这里同时进 logcat（同一份 photoDpiHints 结果，不是两套实现）。
            // 没有照片格需要提示时**不打含 dpi 的行**：判据 5 的另一半（PDF 格不许出提示）量的就是这条 absence。
            for ((i, hint) in result.dpiHints.withIndex()) {
                Log.i(TAG, "selftest 照片提示 ${i + 1}/${result.dpiHints.size}：${hint.text()}")
            }
            // S5-P4 §2b：加载期 warning（trim-inactive）也进 logcat：勾了裁白边却没生效时，不能只在 plan.json 里
            for (w in result.loaderWarnings) Log.i(TAG, "selftest 提示 ${w.code}：${w.srcLabel} ${w.message}")
            EngineRun.RC_OK
        }
        is RunResult.Fail -> {
            Log.e(TAG, "selftest rc=${result.rc} ${result.text}")
            result.rc
        }
    }

    /**
     * 参数全部按「extras 的字符串形式」读（`am broadcast --ei up 6` 与 `--es up 6` 都能读到同一个值），
     * 读不到就用 [PrintParams] 默认值 = `nupcli` 默认值：判据 5 要「同一输入同一参数」，
     * 默认值不一致会让对拍变成比两份不同的任务。
     *
     * S5-P4 A3：`--es preset <名>` 走 [PrintParams.withPreset]。「哪个字段算显式」看的是
     * **这一轮有没有把这个 extra 写出来**（`extras.containsKey`），不是「值像不像默认值」
     * ——照 `:cli` 的 `explicitFlags` 同一条口径（位置无关，显式写在模板前后都算显式）。
     */
    private fun paramsFrom(intent: Intent): PresetResolution {
        val defaults = PrintParams()
        val given = defaults.copy(
            up = extra(intent, EXTRA_UP)?.toIntOrNull() ?: defaults.up,
            order = when (extra(intent, EXTRA_ORDER)) {
                "down" -> PageOrder.DOWN
                "across" -> PageOrder.ACROSS
                else -> defaults.order
            },
            paper = extra(intent, EXTRA_PAPER) ?: defaults.paper,
            marginMm = extra(intent, EXTRA_MARGIN)?.toDoubleOrNull() ?: defaults.marginMm,
            trim = extra(intent, EXTRA_TRIM)?.toBoolean() ?: defaults.trim,
        )
        return given.withPreset(extra(intent, EXTRA_PRESET), explicitPresetFields(intent))
    }

    /**
     * 本轮被**显式写出来**的模板字段名（[PRESET_FIELDS] 的子集）。extra 名与字段名逐字相同
     * （[EXTRA_UP] / [EXTRA_PAPER] / [EXTRA_TRIM] / [EXTRA_ORDER]），所以这里不多一层映射。
     */
    private fun explicitPresetFields(intent: Intent): Set<String> =
        PRESET_FIELDS.filter { intent.extras?.containsKey(it) == true }.toSet()

    /**
     * `--es input` 的**多值**读法（S5-P4 A2）：逗号分隔，顺序 = 给出的顺序，不排序（裁定 H2）。
     * 单值时与 S3 的旧行为逐字一致（一个元素、同一个路径）。
     */
    private fun inputsFrom(intent: Intent): List<String> =
        extra(intent, EXTRA_INPUT)?.split(',')?.map { it.trim() }?.filter { it.isNotEmpty() } ?: emptyList()

    private fun extra(intent: Intent, key: String): String? = intent.extras?.get(key)?.toString()

    private fun flag(intent: Intent, key: String): Boolean = extra(intent, key)?.toBoolean() == true

    /**
     * 宿主裁定 D6：把 `--es ranges "2-2"`（**1-based**，与 `pdfinfo` / `pdftoppm` / `pdftotext` 同口径）转成框架的
     * 0-based [PageRange]。不传 = 全份（[PageRange.ALL_PAGES]）；写歪了 = `null`（调用方记 rc，不静默当成「全份」）。
     */
    private fun pageRanges(text: String?): List<PageRange>? {
        if (text.isNullOrBlank()) return listOf(PageRange.ALL_PAGES)
        val out = mutableListOf<PageRange>()
        for (part in text.split(",")) {
            val piece = part.trim()
            if (piece.isEmpty()) continue
            if (piece.equals("all", ignoreCase = true)) {
                out += PageRange.ALL_PAGES
                continue
            }
            val m = Regex("^(\\d+)(?:-(\\d+))?$").matchEntire(piece) ?: return null
            val from = m.groupValues[1].toInt()
            val to = (if (m.groupValues[2].isBlank()) m.groupValues[1] else m.groupValues[2]).toInt()
            if (from < 1 || to < from) return null
            out += PageRange(from - 1, to - 1)
        }
        return if (out.isEmpty()) listOf(PageRange.ALL_PAGES) else out
    }

    companion object {
        /** logcat 过滤口径：`adb logcat -d -s NetworkPrint:*`（brief §5）。 */
        const val TAG = "NetworkPrint"
        const val ACTION = "com.networkprint.app.DEBUG_SELFTEST"
        const val EXTRA_INPUT = "input"
        const val EXTRA_UP = "up"
        const val EXTRA_ORDER = "order"
        const val EXTRA_PAPER = "paper"
        const val EXTRA_MARGIN = "margin"
        const val EXTRA_TRIM = "trim"
        // S3-P2b（判据 2/3/4 + 裁定 D3-A）
        const val EXTRA_PREVIEW = "preview"
        const val EXTRA_PRINTDUMP = "printdump"
        const val EXTRA_PRINT = "print"
        const val EXTRA_JOB = "jobname"
        const val EXTRA_DIRECT_PDF = "directpdf"
        /** 宿主裁定 D6：`--es ranges "2-2"`（1-based） ⇒ `onWrite` 只交那些页。 */
        const val EXTRA_RANGES = "ranges"
        /** S5-P4 A3：`--es preset invoice`（模板 = 参数预设；显式 extra 压模板）。 */
        const val EXTRA_PRESET = "preset"
        /** release 构建里收到这个广播时的 rc（不是版面失败，是「这条路不存在」）。 */
        const val RC_DISABLED = 78
    }
}
