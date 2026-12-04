package com.networkprint.app

import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.networkprint.core.Papers
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * `:app` 的唯一 Activity（brief §2 D-1）：两个状态 —— 未选文件 / 已选文件 + 参数面板。
 * 不做预览渲染、不做打印（brief §3：那是 P2b/S4）。
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            val state = remember { UiState() }
            MaterialTheme { NetworkPrintScreen(state) }
        }
    }
}

/** 页内状态。Compose 直接观察这些字段（`by mutableStateOf`），参数一改就重算（H6）。 */
private class UiState {
    var inputPath: String? by mutableStateOf(null)
    var inputLabel: String by mutableStateOf("")
    var params by mutableStateOf(PrintParams())
    var marginText by mutableStateOf("4")
    var notice: String? by mutableStateOf(null)
    var result: RunResult? by mutableStateOf(null)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NetworkPrintScreen(state: UiState) {
    val context = LocalContext.current
    // D-4「选文件」走 SAF（不是 ACTION_VIEW）：不额外开 exported 的 intent-filter，
    // 也不要求「所有文件访问」权限。SAF 给的是 content:// ⇒ 复制到 cache 后交给 loader
    // （`:pdfbox` 的 load 收文件路径，不收 URI；这是 plan §2「Android 专有的留在 :app」那一半）。
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        runCatching { copyToCache(context, uri) }
            .onSuccess { (label, path) ->
                state.inputLabel = label
                state.inputPath = path
                state.notice = null
                state.result = null
            }
            .onFailure { e ->
                state.inputPath = null
                state.notice = "选文件失败：${e::class.java.simpleName}：${e.message}"
            }
    }

    Column(
        modifier = Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text("NetworkPrint —— N-up 拼版（S3-P2a：只算不印）", style = MaterialTheme.typography.titleMedium)
        OutlinedButton(onClick = { picker.launch("application/pdf") }) {
            Text(if (state.inputLabel.isEmpty()) "选 PDF 文件" else "已选：${state.inputLabel}")
        }

        val input = state.inputPath
        if (input == null) {
            Text("还没选文件。选一个 PDF 之后，这里会出现「几版 / 每版几格 / 等效字号」。")
        } else {
            Text("档位（FR-219 只有 1/2/4/6/9）")
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                LEGAL_UP.forEach { up ->
                    if (state.params.up == up) {
                        Button(onClick = { }) { Text("$up") }
                    } else {
                        OutlinedButton(onClick = { state.params = state.params.copy(up = up) }) { Text("$up") }
                    }
                }
            }

            Text("页序")
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                ORDER_LABELS.forEach { (order, label) ->
                    if (state.params.order == order) {
                        Button(onClick = { }) { Text(label) }
                    } else {
                        OutlinedButton(onClick = { state.params = state.params.copy(order = order) }) { Text(label) }
                    }
                }
            }

            Text("纸张（layout-spec §0.1 的 9 个名字）")
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Papers.byName.keys.sorted().forEach { name ->
                    if (state.params.paper == name) {
                        Button(onClick = { }) { Text(name) }
                    } else {
                        OutlinedButton(onClick = { state.params = state.params.copy(paper = name) }) { Text(name) }
                    }
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = state.marginText,
                    onValueChange = { v ->
                        state.marginText = v
                        val mm = v.toDoubleOrNull()
                        if (mm != null && mm >= 0.0) state.params = state.params.copy(marginMm = mm)
                    },
                    label = { Text("边距 mm") },
                    singleLine = true,
                    modifier = Modifier.width(180.dp),
                )
                Column {
                    Switch(
                        checked = state.params.trim,
                        onCheckedChange = { state.params = state.params.copy(trim = it) },
                    )
                    Text("裁白边")
                }
            }
            if (state.marginText.toDoubleOrNull() == null || state.marginText.toDoubleOrNull()!! < 0.0) {
                Text("边距要非负数字（mm）", color = MaterialTheme.colorScheme.error)
            }
            if (state.params.trim) {
                // 设备侧的裁白边需要 ghostscript（`:pdfbox` 的 gsBBoxes），本机没有这条路（brief §3 不许改 :pdfbox）：
                // 文案提前说明，实际失败仍然由 EngineRun 的 IOException 分支给原文（D-5：不崩、不静默）。
                Text("裁白边在手机上还没实现（需要 ghostscript）：打开会得到下面那条错误。")
            }

            // 参数一改就重算（H6）：算在 Dispatchers.IO，主线程只拿结果（100 页文档不 ANR）。
            LaunchedEffect(input, state.params) {
                state.result = withContext(Dispatchers.IO) { EngineRun.run(context, listOf(input), state.params) }
            }
            when (val result = state.result) {
                null -> Text("计算中…")
                is RunResult.Ok -> ResultLine(result)
                is RunResult.Fail -> Text("失败：${result.text}", color = MaterialTheme.colorScheme.error)
            }
        }

        state.notice?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    }
}

/** H6 + FR-225：这一行必须随任一档位/边距/纸张/页序的变化而变（判据没有覆盖它，报告 §5 里写明靠这段代码 + 目视）。 */
@Composable
private fun ResultLine(result: RunResult.Ok) {
    val plan = result.plan
    val sheet = plan.sheets.firstOrNull()
    val equivalentPt = plan.equivalentFontSize()     // :core 的唯一口径（默认 bodyPt=24.0）
    Text(
        "${plan.sheets.size} 版 · 每版 ${sheet?.cols ?: 0}×${sheet?.rows ?: 0} 格（up=${sheet?.up ?: 0}） · " +
            "正文 24pt → 约 ${ptText(equivalentPt)}pt（等效字号，FR-225）",
    )
    Text("产物：${result.outPdfFile.path} ｜ ${result.planJsonFile.path}")
    val warnings = plan.warnings
    if (warnings.isNotEmpty()) {
        Text("提示：${warnings.joinToString(" ｜ ") { "${it.code}：${it.message}" }}")
    }
}

/** content:// → `cacheDir/in/<displayName>`（`:pdfbox` 的 load 只收文件路径）。 */
private fun copyToCache(context: Context, uri: Uri): Pair<String, String> {
    val name = queryDisplayName(context, uri) ?: "picked.pdf"
    val dir = File(context.cacheDir, "in").apply { mkdirs() }
    val target = File(dir, name)
    context.contentResolver.openInputStream(uri).use { input ->
        requireNotNull(input) { "打不开这个 content:// ：$uri" }
        target.outputStream().use { output -> input.copyTo(output) }
    }
    return name to target.path
}

private fun queryDisplayName(context: Context, uri: Uri): String? =
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        if (!cursor.moveToFirst()) return null
        val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
        if (index < 0) null else cursor.getString(index)
    }
