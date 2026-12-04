package com.networkprint.app

import com.networkprint.core.LayoutSpec
import com.networkprint.core.PageOrder
import com.networkprint.core.Paper
import com.networkprint.core.PaperOrientation
import com.networkprint.core.RotateMode

/**
 * UI / 自检广播能改的参数面（brief §2 D-4 列的五项：档位、页序、边距、裁白边、纸张）。
 * 默认值与 `nupcli` 的默认值逐字对齐（brief §6 #5 要「同一输入同一参数」两侧可比）：
 * up=4 / order=across / paper=a4 / margin=4mm / trim off。
 * UI 面不开放的项（gutter、reverse、--pages、rotate、orientation、allowUpscale）留 `:core` 的默认值，
 * 与 `:cli` 的默认一致 —— 不是为了以后加，是为了现在能对拍。
 *
 * **app 侧零几何**（宿主 2026-12-06 裁定 B1-2，判据 7 `app_no_geometry` 机械守着）：
 * 这里只有「用户给的数」，没有任何 mm→pt 换算、格子、缩放或纸尺寸算式；换算全在 `:core` 里。
 * 所以连 `trimInset` 都不出现在这里：设备侧的 2pt 安全带在 [com.networkprint.app.pdf.AppInkTrim] 里是尺子的属性，
 * 不是用户可调的版面参数。
 */
data class PrintParams(
    val up: Int = 4,
    val order: PageOrder = PageOrder.ACROSS,
    val paper: String = "a4",
    val marginMm: Double = 4.0,
    val trim: Boolean = false,
) {
    /** 与 `cli/.../Main.kt: run()` 里那份 `LayoutSpec(...)` 同构（只列本 UI 面会改的字段）。 */
    fun spec(): LayoutSpec = LayoutSpec(
        paper = Paper.Named(paper),
        up = up,
        order = order,
        orientation = PaperOrientation.AUTO,
        rotate = RotateMode.NONE,
        trim = trim,
        marginMm = marginMm,
    )
}

/**
 * S5-P4 A3：「发票」模板 = **参数预设**（语义镜像 `:cli` 的 `Main.PRESETS` + `applyPreset()`，S4-B6/FR-223）。
 *
 * 桌面与设备**同一语义**：桌面 `invoice` 是 `trim=true`，设备侧也是 `trim=true`——设备侧 trim 自
 * 2026-12-06（S5-P4 §2b：200dpi 墨迹盒 + 2pt 安全带 + 退化退回整页）可用，模板不再需要保守地关掉它；
 * 用户仍可用裁白边复选框手动取消（显式参数赢，照 H4）。
 * 四个字段都是「用户给的数」，不含几何（B1-2）。
 */
data class Preset(val up: Int, val paper: String, val order: PageOrder, val trim: Boolean)

/** 设备侧的模板表（与 `:cli` 的 `PRESETS` 同名同项同值：四个字段逐字相等）。 */
val PRESETS: Map<String, Preset> = mapOf("invoice" to Preset(up = 4, paper = "a4", order = PageOrder.ACROSS, trim = true))

/** 模板能改的四个字段名（与 `:cli` 的 `explicitFlags` 同一套语义：显式给过的赢）。 */
val PRESET_FIELDS = listOf("up", "paper", "trim", "order")

/** 模板套用后的结果：参数 + 模板名 + **被显式参数顶回去**的那几个字段名（赢了要看得见，照 `:cli` 的 stderr）。 */
data class PresetResolution(val params: PrintParams, val presetName: String?, val overridden: List<String>) {
    /** logcat / 页内的那一行（模板到底套上了什么）。 */
    fun note(): String {
        val p = params
        val base = "preset $presetName: up=${p.up} paper=${p.paper} trim=${p.trim} order=${if (p.order == PageOrder.DOWN) "down" else "across"}"
        return if (overridden.isEmpty()) base else "$base；显式参数优先：" + overridden.joinToString(" ")
    }
}

/**
 * 把模板套到已解析的参数上（[explicit] = 用户/广播**显式给过**的字段名，[PRESET_FIELDS] 的子集）。
 * 与 `:cli` 的 `applyPreset()` 同一条：模板只填**没被显式给过**的字段，位置无关（显式写在前面还是后面都算显式）。
 * 模板名不认识 = [IllegalArgumentException]（用法错，rc=2），不静默当「没有模板」。
 */
fun PrintParams.withPreset(name: String?, explicit: Set<String>): PresetResolution {
    if (name.isNullOrBlank()) return PresetResolution(this, null, emptyList())
    val preset = PRESETS[name] ?: throw IllegalArgumentException(
        "不认识这个模板：$name（可用的：${PRESETS.keys.sorted().joinToString()}）",
    )
    val overridden = ArrayList<String>()
    val params = this.copy(
        up = if ("up" in explicit) up.also { overridden += "up=$up" } else preset.up,
        paper = if ("paper" in explicit) paper.also { overridden += "paper=$paper" } else preset.paper,
        trim = if ("trim" in explicit) trim.also { overridden += "trim($trim)" } else preset.trim,
        order = if ("order" in explicit) {
            overridden += "order=${if (order == PageOrder.DOWN) "down" else "across"}"
            order
        } else {
            preset.order
        },
    )
    return PresetResolution(params, name, overridden)
}

/**
 * `S3a/resolved.json` 的写出面（判据 `device_preset_button` 读它）：**形状与 `:cli` 的
 * `ResolvedParams.resolvedJson()` 逐字同构**（四个字段、同一串词表），写的是**解析后的实际值**。
 *
 * 为什么不放进 `plan.json`（与 `:cli` 同一个理由，见 `cli/.../ResolvedParams.kt` 文件头）：
 * `plan.json` 的字节被 S2-P1c 判据 `paper_log` 的真打记录绑死 ⇒ 往那份诊断输出里加顶层键
 * 会把三条历史真打记录全部打成红。
 */
fun resolvedJson(params: PrintParams): String =
    "{\n  \"up\": ${params.up},\n  \"paper\": \"${params.paper}\",\n" +
        "  \"trim\": ${params.trim},\n  \"order\": \"${if (params.order == PageOrder.DOWN) "down" else "across"}\"\n}\n"

/** `--order across|down` 的 UI 文案（layout-spec §2.1 的两条页序）。 */
val ORDER_LABELS = listOf(PageOrder.ACROSS to "先横后竖（→↓）", PageOrder.DOWN to "先竖后横（↓→）")

/** FR-219：档位闭集（与 `Main.kt` 的 `LEGAL_UP` 同一条：layout-spec §0.4 把定义域限制交给 `:cli`/UI）。 */
val LEGAL_UP = listOf(1, 2, 4, 6, 9)

/** 等效字号的显示口径（一位小数）。判定用的是 plan.json 里的 r6 数字，不是这里的字符串。 */
fun ptText(v: Double): String = String.format(java.util.Locale.ROOT, "%.1f", v)
