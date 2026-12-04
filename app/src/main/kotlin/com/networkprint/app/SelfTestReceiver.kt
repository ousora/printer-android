package com.networkprint.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.networkprint.core.PageOrder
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
        val input = extra(intent, EXTRA_INPUT)
        val params = paramsFrom(intent)
        thread(name = "selftest") {
            val rc = try {
                if (input.isNullOrBlank()) {
                    Log.e(TAG, "selftest rc=${EngineRun.RC_INPUT}：缺 --es input <pdf 路径>")
                    EngineRun.RC_INPUT
                } else {
                    report(EngineRun.run(context, listOf(input), params))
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
     */
    private fun paramsFrom(intent: Intent): PrintParams {
        val defaults = PrintParams()
        return defaults.copy(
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
    }

    private fun extra(intent: Intent, key: String): String? = intent.extras?.get(key)?.toString()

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
        /** release 构建里收到这个广播时的 rc（不是版面失败，是「这条路不存在」）。 */
        const val RC_DISABLED = 78
    }
}
