package com.networkprint.cli

import com.networkprint.core.LayoutSpec
import com.networkprint.core.Paper

/**
 * `--resolved-json` 的写出面（S4-P3 判据 5，FR-223）。
 *
 * 为什么不放进 `--plan-json`（宿主 2026-12-04 裁定，原文 tmp/reports/S4-P3.impl.md §5）：
 * `plan.json` 的**字节**被 S2-P1c 判据 `paper_log` 绑死（它把「本轮生成的 plan-json sha256」与
 * 「真打记录 `tmp/S2-P1c/print-jobs.tsv` 记的 plan_sha」逐字对账）⇒ 往那份诊断输出里加一个顶层键，
 * 三条真打记录全部对不上，等于把上游的证据链打断。所以「模板到底套上了什么」另开一个文件，
 * `plan.json` 一个字节都不动。
 *
 * 写的是**解析后的实际值**（模板套完、`--cols*--rows` 合完），不是用户敲的原始串：
 * `--preset invoice` 展开成 `{up:4, paper:a4, trim:true, order:across}`。
 * 词表沿用 `:cli`/`:core` 的 `across|down`（brief 写的 `fwd` 由 gate 侧映射，见 `tools/verify.sh` S4-P3）。
 */
private fun paperName(paper: Paper): String = when (paper) {
    is Paper.Named -> paper.name
    is Paper.Custom -> "custom-${paper.widthMm}-${paper.heightMm}mm"
}

internal fun resolvedJson(spec: LayoutSpec): String =
    "{\n  \"up\": ${spec.up},\n  \"paper\": \"${paperName(spec.paper)}\",\n" +
        "  \"trim\": ${spec.trim},\n  \"order\": \"${if (spec.order.name == "DOWN") "down" else "across"}\"\n}\n"
