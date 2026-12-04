package com.networkprint.cli

import com.networkprint.core.LayoutEngine
import com.networkprint.core.LayoutFailure
import com.networkprint.core.LayoutSpec
import com.networkprint.core.MM
import com.networkprint.core.OneToOnePolicy
import com.networkprint.core.PageOrder
import com.networkprint.core.Paper
import com.networkprint.core.PaperOrientation
import com.networkprint.core.Papers
import com.networkprint.core.RotateMode
import com.networkprint.pdfbox.PdfBoxImposer
import com.networkprint.pdfbox.PdfBoxLoader
import java.io.BufferedOutputStream
import java.io.FileOutputStream
import java.io.IOException
import kotlin.system.exitProcess

/**
 * `nupcli` —— `:cli` 的命令行壳（brief §1 / §2 B-2）：`main()` 只做 **load → plan → impose**，
 * 参数面照 `tools/nup.py: main()`（不含原型的 `--border/--label/--report-max`；`--golden` 换成 `--plan-json`）。
 *
 * 退出码（brief §2 B-5，判据 9 只比 `:cli` 自己）：
 * `1` = [LayoutFailure]（用户可解释的版面失败，stderr 一行 `code: message`，**不 printStackTrace**）；
 * `2` = 用法错 / 输入错（[IllegalArgumentException]，含闭集外的纸名与档位，见 [run] 里的分诊）。
 *
 * [LEGAL_UP] 是这个壳自己的合法档位 = layout-spec §0.4（FR-219）；§0.4 末行把这条定义域限制明确
 * 交给 `:cli`/UI（`:core` 只查 up ≥ 1）。
 */
private val LEGAL_UP = setOf(1, 2, 4, 6, 9)

private class CliOptions {
    val files = ArrayList<String>()
    var output: String? = null
    var planJson: String? = null
    /** `--resolved-json`：解析后的参数（S4-P3 判据 5）。与 `--plan-json` 分开一份文件，理由见 [resolvedJson]。 */
    var resolvedJson: String? = null
    var up = 4
    var cols: Int? = null
    var rows: Int? = null
    var paper = "a4"
    var marginMm = 4.0
    var gutterMm = 0.0
    var order = "across"
    var rotate = "none"
    var orientation = "auto"
    var pages: String? = null
    var reverse = false
    var oneToOne = false
    var trim = false
    var trimInsetMm = 1.0
    var allowUpscale = false

    /**
     * S4-B6（FR-223）：`--preset invoice` = 参数预设（H4：**不含几何**）。
     * [explicitFlags] = 用户在命令行上**显式给过**的**模板字段**（只有 `--up/--paper/--trim/--order` 四个）
     * ⇒ 与模板冲突时显式优先（H4「用户手改的永远赢」），且覆盖关系必须能在 stderr 里看见（判据 5 的另一半）。
     */
    var preset: String? = null
    val explicitFlags = HashSet<String>()
}

/**
 * 模板表（FR-223）。只有一个名字 = brief §2 B6 的「发票」：`up=4 / a4 / --trim / order=across`。
 * 这里的 `order` 用 `:cli`/`:core` 的词表（`across|down`，`LayoutSpec.order` 的闭集）；
 * brief §2/§6 写的 `order=fwd` 是**同一件事的另一个说法** ⇒ 映射在 gate 侧（`tools/verify.sh` S4-P3 判据 5），
 * 不在 `:cli` 扩闭集（宿主裁定 2026-12-04：为一条判据扩公共面是本末倒置）。
 */
private class Preset(val up: Int, val paper: String, val trim: Boolean, val order: String)

private val PRESETS = mapOf("invoice" to Preset(up = 4, paper = "a4", trim = true, order = "across"))

private fun parseArgs(argv: Array<String>): CliOptions {
    // `--paper=a4` 与 `--paper a4` 同义（原型 argparse 两者都收）
    val tokens = ArrayList<String>()
    for (a in argv) {
        if (a.startsWith("--") && a.contains('=')) {
            val k = a.substringBefore('=')
            val v = a.substringAfter('=')
            tokens += k; if (v.isNotEmpty()) tokens += v
        } else {
            tokens += a
        }
    }

    val o = CliOptions()
    var i = 0
    fun value(flag: String): String {
        require(i + 1 < tokens.size) { "$flag 缺参数值" }
        return tokens[++i]
    }
    fun doubleValue(flag: String): Double = value(flag).toDoubleOrNull()
        ?: throw IllegalArgumentException("$flag 需要数字（实到 ${tokens[i]}）")
    fun intValue(flag: String): Int = value(flag).toIntOrNull()
        ?: throw IllegalArgumentException("$flag 需要整数（实到 ${tokens[i]}）")
    fun enumValue(flag: String, allowed: Set<String>): String {
        val v = value(flag)
        require(v in allowed) { "$flag 只接受 $allowed（实到 $v）" }
        return v
    }

    while (i < tokens.size) {
        val t = tokens[i]
        when (t) {
            "-o", "--output" -> o.output = value(t)
            "--plan-json" -> o.planJson = value(t)
            "--resolved-json" -> o.resolvedJson = value(t)
            "--up" -> { o.up = intValue(t); o.explicitFlags += "--up" }
            "--cols" -> o.cols = intValue(t)
            "--rows" -> o.rows = intValue(t)
            "--paper" -> { o.paper = value(t); o.explicitFlags += "--paper" }
            "--margin" -> o.marginMm = doubleValue(t)
            "--gutter" -> o.gutterMm = doubleValue(t)
            "--order" -> { o.order = enumValue(t, setOf("across", "down")); o.explicitFlags += "--order" }
            "--rotate" -> o.rotate = enumValue(t, setOf("auto", "none"))
            "--orientation" -> o.orientation = enumValue(t, setOf("auto", "portrait", "landscape"))
            "--pages" -> o.pages = value(t)
            "--trim-inset" -> o.trimInsetMm = doubleValue(t)
            "--reverse" -> o.reverse = true
            "--one-to-one" -> o.oneToOne = true
            "--trim" -> { o.trim = true; o.explicitFlags += "--trim" }
            // 模板套完之后还能把裁白边**关回去**（H4「用户手改的永远赢」对布尔开关同样成立）：
            // 没有这一条，`--preset invoice` 的 trim 就是四个字段里唯一改不掉的。
            "--no-trim" -> { o.trim = false; o.explicitFlags += "--trim" }
            "--allow-upscale" -> o.allowUpscale = true
            "--preset" -> {
                val name = enumValue(t, PRESETS.keys)
                o.preset = name
            }
            "-h", "--help" -> throw IllegalArgumentException("用法：nupcli [--up N] [--cols C --rows R] [--paper 名] [--margin mm] [--gutter mm] [--order across|down] [--rotate auto|none] [--orientation auto|portrait|landscape] [--pages 1-5,8,10-] [--reverse] [--one-to-one] [--trim --trim-inset mm | --no-trim] [--allow-upscale] [--preset ${PRESETS.keys.sorted().joinToString()}] [--plan-json OUT.json] [--resolved-json OUT.json] -o OUT.pdf 输入.pdf|输入.jpg …（图片按扩展名 jpg/jpeg/png 分流，顺序 = 给出顺序）")
            else -> {
                require(!t.startsWith("-")) { "未知参数：$t" }
                o.files += t
            }
        }
        i++
    }
    return o
}

/**
 * 模板套用（H4）：**没被显式给过**的字段才吃模板值；显式给过的字段原样保留，并逐条打到 stderr
 * ⇒ 「模板到底被什么盖掉了」是可读的（判据 5 的「显式优先 + stderr 提示」半边）。
 */
private fun applyPreset(o: CliOptions) {
    val name = o.preset ?: return
    val preset = PRESETS.getValue(name)
    val overridden = ArrayList<String>()
    if ("--up" !in o.explicitFlags) o.up = preset.up else overridden += "--up ${o.up}"
    if ("--paper" !in o.explicitFlags) o.paper = preset.paper else overridden += "--paper ${o.paper}"
    if ("--trim" !in o.explicitFlags) o.trim = preset.trim else overridden += "--trim(${o.trim})"
    if ("--order" !in o.explicitFlags) o.order = preset.order else overridden += "--order ${o.order}"
    System.err.println(
        "preset $name: up=${preset.up} paper=${preset.paper} trim=${preset.trim} order=${preset.order}" +
            if (overridden.isEmpty()) "（全部套用）" else "；显式参数优先：${overridden.joinToString(" ")}"
    )
}

private fun run(argv: Array<String>) {
    val o = parseArgs(argv)
    applyPreset(o)
    require(o.files.isNotEmpty()) { "至少一个输入（PDF 或图片 jpg/jpeg/png）：nupcli --up 4 in.pdf -o out.pdf" }
    require(o.output != null || o.planJson != null || o.resolvedJson != null) {
        "需要 -o/--output、--plan-json 或 --resolved-json（同一个任务可以给好几个）"
    }
    // 纸名在送进 plan() 之前先判：闭集外的名字是**用法错**（判据 9 要 rc=2），不是版面失败。
    // `:core` 的 Papers.resolve 抛的是 LayoutFailure(unknown-paper) → 会被分诊成 rc=1。
    require(o.paper in Papers.byName) {
        "unknown-paper：未知纸张 ${o.paper}（可选：${Papers.byName.keys.sorted().joinToString()}）"
    }
    // nup.py: `up = cols*rows if (cols and rows) else up` —— 只给一个时不生效，照搬
    val up = if (o.cols != null && o.rows != null) o.cols!! * o.rows!! else o.up
    require(up in LEGAL_UP) { "up 只接受档位 $LEGAL_UP（layout-spec §0.4，实到 $up）" }

    val spec = LayoutSpec(
        paper = Paper.Named(o.paper),
        up = up,
        order = if (o.order == "down") PageOrder.DOWN else PageOrder.ACROSS,
        orientation = when (o.orientation) {
            "portrait" -> PaperOrientation.PORTRAIT
            "landscape" -> PaperOrientation.LANDSCAPE
            else -> PaperOrientation.AUTO
        },
        rotate = if (o.rotate == "auto") RotateMode.AUTO else RotateMode.NONE,
        trim = o.trim,
        trimInsetMm = o.trimInsetMm,
        reverse = o.reverse,
        oneToOne = o.oneToOne,
        allowUpscale = o.allowUpscale,
        marginMm = o.marginMm,
        gutterMm = o.gutterMm,
    )

    // THROW = 原型 CLI 语义（layout-spec §7.1、H6）：1:1 塞不下 → LayoutFailure(one-to-one-does-not-fit) → rc 1。
    // 输入分流按扩展名（B1）：jpg/jpeg/png 走图片腿，其余交给 `PDDocument.load`（PDF 腿一行没改）。
    val src = PdfBoxLoader.load(o.files, o.pages, o.reverse, o.trim, o.trimInsetMm * MM)
    try {
        val plan = LayoutEngine.plan(src.sources, spec, OneToOnePolicy.THROW)
        for (w in src.warnings) System.err.println("warning ${w.code}: ${w.message}")
        val jsonPath = o.planJson
        if (jsonPath != null) {
            FileOutputStream(jsonPath).use { it.write(planJson(plan, src.warnings).toByteArray(Charsets.UTF_8)) }
        }
        // 解析后的参数走另一份文件（不往 plan.json 里加顶层键：那份字节被 S2-P1c 台账绑死）
        o.resolvedJson?.let {
            FileOutputStream(it).use { out -> out.write(resolvedJson(spec).toByteArray(Charsets.UTF_8)) }
        }
        val pdfPath = o.output
        if (pdfPath != null) {
            BufferedOutputStream(FileOutputStream(pdfPath)).use { PdfBoxImposer.impose(src, plan, it) }
        }
        val produced = listOfNotNull(pdfPath, jsonPath, o.resolvedJson).joinToString(" + ")
        println("输出 $produced：源 ${src.sources.size} 页 → 版 ${plan.sheets.size} 张（up=$up，纸 ${o.paper}）")
    } finally {
        src.close()
    }
}

fun main(argv: Array<String>) {
    val rc = try {
        run(argv)
        0
    } catch (e: LayoutFailure) {
        // 一行 code + message：判据 9 断言 stderr 里没有堆栈
        System.err.println("${e.code}: ${e.message}")
        1
    } catch (e: IllegalArgumentException) {
        System.err.println("用法错：${e.message}")
        2
    } catch (e: IOException) {
        System.err.println("用法错（输入/输出）：${e.message}")
        2
    }
    exitProcess(rc)
}
