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
}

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
            "--up" -> o.up = intValue(t)
            "--cols" -> o.cols = intValue(t)
            "--rows" -> o.rows = intValue(t)
            "--paper" -> o.paper = value(t)
            "--margin" -> o.marginMm = doubleValue(t)
            "--gutter" -> o.gutterMm = doubleValue(t)
            "--order" -> o.order = enumValue(t, setOf("across", "down"))
            "--rotate" -> o.rotate = enumValue(t, setOf("auto", "none"))
            "--orientation" -> o.orientation = enumValue(t, setOf("auto", "portrait", "landscape"))
            "--pages" -> o.pages = value(t)
            "--trim-inset" -> o.trimInsetMm = doubleValue(t)
            "--reverse" -> o.reverse = true
            "--one-to-one" -> o.oneToOne = true
            "--trim" -> o.trim = true
            "--allow-upscale" -> o.allowUpscale = true
            "-h", "--help" -> throw IllegalArgumentException("用法：nupcli [--up N] [--cols C --rows R] [--paper 名] [--margin mm] [--gutter mm] [--order across|down] [--rotate auto|none] [--orientation auto|portrait|landscape] [--pages 1-5,8,10-] [--reverse] [--one-to-one] [--trim --trim-inset mm] [--allow-upscale] [--plan-json OUT.json] -o OUT.pdf 输入.pdf …")
            else -> {
                require(!t.startsWith("-")) { "未知参数：$t" }
                o.files += t
            }
        }
        i++
    }
    return o
}

private fun run(argv: Array<String>) {
    val o = parseArgs(argv)
    require(o.files.isNotEmpty()) { "至少一个输入 PDF（nupcli --up 4 in.pdf -o out.pdf）" }
    require(o.output != null || o.planJson != null) { "需要 -o/--output 或 --plan-json（两者可以给同一个任务）" }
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
    val src = PdfBoxLoader.load(o.files, o.pages, o.reverse, o.trim, o.trimInsetMm * MM)
    try {
        val plan = LayoutEngine.plan(src.sources, spec, OneToOnePolicy.THROW)
        for (w in src.warnings) System.err.println("warning ${w.code}: ${w.message}")
        val jsonPath = o.planJson
        if (jsonPath != null) {
            FileOutputStream(jsonPath).use { it.write(planJson(plan, src.warnings).toByteArray(Charsets.UTF_8)) }
        }
        val pdfPath = o.output
        if (pdfPath != null) {
            BufferedOutputStream(FileOutputStream(pdfPath)).use { PdfBoxImposer.impose(src, plan, it) }
        }
        println("输出 ${pdfPath ?: jsonPath}：源 ${src.sources.size} 页 → 版 ${plan.sheets.size} 张（up=$up，纸 ${o.paper}）")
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
