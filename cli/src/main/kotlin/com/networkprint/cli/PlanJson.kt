package com.networkprint.cli

import com.networkprint.core.Plan
import com.networkprint.core.Warning
import java.math.BigDecimal
import java.math.RoundingMode

/**
 * `--plan-json` 的写出面（brief §7 H2：**诊断输出，不是产品功能**）。
 *
 * schema = `tests/golden/G01.json`（= `tools/nup.py: sheet_to_json()`）的字段全集 + `warnings`；
 * 数值一律 **先 r6 量化再写**：H3 的 1e-6 容差只在同为 r6 产物之间成立，写全精度等于把量化噪声
 * 灌进对拍。`:core` 的 `r6` 是 internal（跨模块看不见），所以这里自带一份同式的 6 位量化器
 * —— 与 Python `round(v, 6)` 一样是 HALF_EVEN（`LayoutModel.kt` 的注释就是这条的出处）。
 */
internal fun r6(v: Double): Double = BigDecimal.valueOf(v).setScale(6, RoundingMode.HALF_EVEN).toDouble()

/** 固定 6 位小数的写法（`0.712769` / `-0.000000`）：写出去的每一位都是 r6 的结果。 */
private fun num(v: Double): String = BigDecimal.valueOf(r6(v)).toPlainString()

private fun str(s: String): String {
    val sb = StringBuilder("\"")
    for (c in s) {
        when {
            c == '"' -> sb.append("\\\"")
            c == '\\' -> sb.append("\\\\")
            c == '\n' -> sb.append("\\n")
            c == '\r' -> sb.append("\\r")
            c == '\t' -> sb.append("\\t")
            c < ' ' -> sb.append("\\u").append(String.format(java.util.Locale.ROOT, "%04x", c.code))
            else -> sb.append(c)
        }
    }
    return sb.append("\"").toString()
}

private fun rect(x: Double, y: Double, w: Double, h: Double): String =
    "{\"x\": ${num(x)}, \"y\": ${num(y)}, \"w\": ${num(w)}, \"h\": ${num(h)}}"

private fun cell(slot: Int, x: Double, y: Double, w: Double, h: Double): String =
    "{\"slot\": $slot, \"x\": ${num(x)}, \"y\": ${num(y)}, \"w\": ${num(w)}, \"h\": ${num(h)}}"

private fun warningJson(w: Warning): String = "{" +
    "\"code\": ${str(w.code)}, \"severity\": ${str(w.severity)}, " +
    "\"docIndex\": ${w.docIndex}, \"pageIndex\": ${w.pageIndex}, " +
    "\"srcLabel\": ${str(w.srcLabel)}, \"message\": ${str(w.message)}}"

/**
 * 与 `nup.py: sheet_to_json()` 同构：`sheets[]`（含 `cells[]` / `placements[]`）+ `warnings[]`。
 * `minScale` 空版写 `null`（`nup.py` 的 `if placements else None`）。
 */
internal fun planJson(plan: Plan, loaderWarnings: List<Warning>): String {
    val sb = StringBuilder("{\n  \"sheets\": [")
    plan.sheets.forEachIndexed { si, sheet ->
        sb.append(if (si == 0) "\n" else ",\n")
        sb.append("    {\"sheetIndex\": ").append(sheet.sheetIndex)
            .append(", \"widthPt\": ").append(num(sheet.widthPt))
            .append(", \"heightPt\": ").append(num(sheet.heightPt))
            .append(", \"cols\": ").append(sheet.cols)
            .append(", \"rows\": ").append(sheet.rows)
            .append(", \"up\": ").append(sheet.up)
            .append(", \"landscape\": ").append(sheet.landscape)
            .append(", \"cellWPt\": ").append(num(sheet.cellWPt))
            .append(", \"cellHPt\": ").append(num(sheet.cellHPt))
            .append(", \"minScale\": ").append(sheet.minScale?.let { num(it) } ?: "null")
            .append(", \"cells\": [")
        sheet.cells.forEachIndexed { ci, c ->
            if (ci > 0) sb.append(", ")
            sb.append(cell(ci, c.x, c.y, c.w, c.h))
        }
        sb.append("], \"placements\": [")
        sheet.placements.forEachIndexed { pi, pl ->
            if (pi > 0) sb.append(",\n")
            val p = pl.page
            sb.append("      {\"slot\": ").append(pl.slot)
                .append(", \"docIndex\": ").append(p.docIndex)
                .append(", \"pageIndex\": ").append(p.pageIndex)
                .append(", \"srcLabel\": ").append(str(p.srcLabel))
                .append(", \"srcWidthPt\": ").append(num(p.widthPt))
                .append(", \"srcHeightPt\": ").append(num(p.heightPt))
                .append(", \"srcOriginXpt\": ").append(num(p.originXpt))
                .append(", \"srcOriginYpt\": ").append(num(p.originYpt))
                .append(", \"pageRotate\": ").append(p.rotate)
                .append(", \"effWidthPt\": ").append(num(p.effWidthPt))
                .append(", \"effHeightPt\": ").append(num(p.effHeightPt))
                .append(", \"scale\": ").append(num(pl.scale))
                .append(", \"rotateCw\": ").append(pl.rotateCw)
                .append(", \"cell\": ").append(cell(pl.slot, pl.cell.x, pl.cell.y, pl.cell.w, pl.cell.h))
                .append(", \"rect\": ").append(rect(pl.rect.x, pl.rect.y, pl.rect.w, pl.rect.h))
                .append(", \"ctm\": [").append(listOf(pl.ctm.a, pl.ctm.b, pl.ctm.c, pl.ctm.d, pl.ctm.e, pl.ctm.f)
                    .joinToString(", ") { num(it) }).append("]")
                .append(", \"fitsInCell\": ").append(pl.fitsInCell())
                .append("}")
        }
        sb.append("]}")
    }
    sb.append("\n], \"warnings\": [")
    (loaderWarnings + plan.warnings).forEachIndexed { i, w ->
        if (i > 0) sb.append(", ")
        sb.append(warningJson(w))
    }
    sb.append("]\n}\n")
    return sb.toString()
}
