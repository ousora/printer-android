package com.networkprint.app

import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.networkprint.app.ui.theme.NetworkPrintTheme
import com.networkprint.core.Papers
import com.networkprint.app.pdf.ImageKind
import com.networkprint.app.pdf.imageKindOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

/**
 * `:app` 的唯一 Activity（brief §2 D-1 + S3-P2b §2 E-1/E-2/E-3）：
 * 未选文件 → 已选文件（可多选）+ 参数面板 + 预览 + 「打印」按钮。
 *
 * 这里只有 UI 与 SAF/协程的编排；算法与产物都来自 [EngineRun] 那一条管线（S3-P2a 的复用点）：
 * 预览渲的是 `out.pdf`（[AppPreview]），打印送的是同一份 `out.pdf` 的字节（[AppPrint]）——
 * brief §7 H1「预览与打印同一份 PDF」在这一页里就是「两处都从同一个 [RunResult.Ok.outPdfFile] 出发」。
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // D-1（宿主 2026-12-08 追加裁定）：targetSdk = 36 ⇒ Android 15+ 强制 edge-to-edge，
        // 系统底部导航区没被 app 处理时会刷对比度 scrim（真机实测底部主导色 #979695）。
        // enableEdgeToEdge 来自 androidx.activity（已是依赖，不加新库）；
        // 配套：Scaffold 的 contentWindowInsets + bottomBar 的 navigationBarsPadding（见 NetworkPrintScreen）。
        enableEdgeToEdge()
        val debugInputs = debugInputPaths()
        setContent {
            // `remember` 的初始化块里种一次（不在组合过程中写状态）：release 走不到这里（[debugInputPaths] 先挡）
            val state = remember { UiState().also { seedDebugInputs(it, debugInputs) } }
            // S6-P5b：换成品牌主题（ui/theme/，ui-plan §3.1）；不启用 dynamicColor。
            NetworkPrintTheme { NetworkPrintScreen(state) }
        }
    }

    /**
     * 宿主裁定 D8 的证据半边：「打印（系统打印服务）」那一行只在**有版面结果**时渲染，而 D8 的验收写的是
     * 「`uiautomator dump` 出现这行原文，不能只看代码」⇒ 需要一条不用人点 SAF 就能到「有结果」状态的入口
     * （真打仍只有用户点打印按钮这一条路，brief §7 H3 没动）。
     *
     * 与 [SelfTestReceiver] 同一口径：只认 `BuildConfig.DEBUG`，release 构建里这条 extra 根本不被读。
     * 用法：`adb shell am start -n com.networkprint.app/.MainActivity --es debug-input <设备上的绝对路径>[,…]`
     * （路径与自检广播的 `--es input` 同一个口径 = [EngineRun.run] 收的文件路径，不新增第二条管线）。
     */
    private fun debugInputPaths(): List<String>? {
        if (!BuildConfig.DEBUG) return null
        val text = intent.getStringExtra(EXTRA_DEBUG_INPUT) ?: return null
        val paths = text.split(',').map { it.trim() }.filter { it.isNotEmpty() }
        return paths.ifEmpty { null }
    }
}

private fun seedDebugInputs(state: UiState, paths: List<String>?) {
    if (paths == null) return
    state.inputs = paths
    state.inputLabels = paths.joinToString(" + ") { File(it).name }
}

/** 页内状态。Compose 直接观察这些字段（`by mutableStateOf`），参数一改就重算（H6 + E-1 的防抖）。 */
private class UiState {
    var inputs: List<String> by mutableStateOf(emptyList())
    var inputLabels: String by mutableStateOf("")
    var params by mutableStateOf(PrintParams())
    var marginText by mutableStateOf("4")
    var notice: String? by mutableStateOf(null)
    var result: RunResult? by mutableStateOf(null)
    /** E-3 的进度面：SAF 返回的 URI / 已复制进 cache 几个（>1 个文件或 >10 页时才显示，H5）。 */
    var pickedUris: List<Uri> by mutableStateOf(emptyList())
    var copiedCount: Int by mutableStateOf(0)
    var busy: Boolean by mutableStateOf(false)
    var previewBitmap: ImageBitmap? by mutableStateOf(null)
    var previewNote: String? by mutableStateOf(null)
    var printRequested: Boolean by mutableStateOf(false)
    var printNote: String? by mutableStateOf(null)
    /** 上一轮版面吃掉的源页数 = H5 那个「>10 页」门槛的读数。 */
    var sourcePages: Int by mutableStateOf(0)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NetworkPrintScreen(state: UiState) {
    val context = LocalContext.current
    // D-4「选文件」走 SAF（不是 ACTION_VIEW）：不额外开 exported 的 intent-filter，也不要求「所有文件访问」权限。
    // SAF 给的是 content:// ⇒ 复制到 cache 后交给 loader（设备侧那份 load 收文件路径，不收 URI）。
    // E-3（C2 欠账）：GetContent → OpenMultipleDocuments = 一次能选多个 PDF。
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        state.copiedCount = 0
        state.pickedUris = uris
    }

    // 复制这活儿在 LaunchedEffect 里跑（key = 这次选中的 URI 列表）：IO 在 Dispatchers.IO，
    // 一次选几十份时主线程不排队（E-3 的「不 ANR」），状态回写留在主线程。
    LaunchedEffect(state.pickedUris) {
        val uris = state.pickedUris
        if (uris.isEmpty()) return@LaunchedEffect
        state.busy = true
        val picked = ArrayList<Pair<String, String>>()
        var failure: String? = null
        for ((index, uri) in uris.withIndex()) {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val copied = copyToCache(context, uri)
                    // 持久授权：这份文件下次还能在同一页里选到（SAF 的默认授权只活过一次启动）
                    runCatching {
                        context.contentResolver.takePersistableUriPermission(
                            uri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    }
                    copied
                }
            }
            outcome
                .onSuccess { (label, path) ->
                    picked += label to path
                    state.copiedCount = index + 1
                }
                .onFailure { e ->
                    failure = "选文件失败（第 ${index + 1} 个）：${e::class.java.simpleName}：${e.message}"
                }
        }
        state.inputLabels = picked.joinToString(" + ") { it.first }
        state.inputs = picked.map { it.second }
        state.notice = failure
        state.result = null
        state.previewBitmap = null
        state.previewNote = null
        state.busy = false
    }

    // E-2 的打印腿：按钮只置一个请求位，真正的派发（要主线程 + 等回执）在 LaunchedEffect 的 IO 线程里跑
    LaunchedEffect(state.printRequested) {
        if (!state.printRequested) return@LaunchedEffect
        val printable = (state.result as? RunResult.Ok)?.outPdfFile
        if (printable == null) {
            state.printRequested = false
            state.printNote = "先算出一版版面，再点打印（现在没有可打印的 PDF）"
            return@LaunchedEffect
        }
        val job = AppPrint.jobName(printable)
        state.printNote = "送打中…（job=$job）"
        // dispatchPrint 把派发投到 main looper 再等回执 ⇒ 必须在后台线程调（在主线程调 = 自己等自己）
        val problem = withContext(Dispatchers.IO) { AppPrint.dispatchPrint(context, printable, job) }
        state.printRequested = false
        state.printNote = problem
            ?: "已送进系统打印服务（job=$job）：请在弹出的打印界面里点「打印」"
    }

    // S6-P5b（ui-plan §3.2）：Scaffold 骨架 —— topBar 标题+副标题；打印按钮离开滚动区进 bottomBar
    // （宿主裁定 D8 的「按钮在屏幕外」从「靠滚到底」变成「结构上够得到」）；
    // 内容区仍是单个滚动容器（Column+verticalScroll），按 文件卡 / 版式卡 / 结果卡 / 预览卡 分卡；
    // 预览限高 360.dp 保留作双保险。
    Scaffold(
        // D-1：显式声明内容区的窗口 inset 策略（safeDrawing：状态栏/导航栏都让位）；
        // 导航区由 bottomBar 的 navigationBarsPadding 接住（判据 ui_insets_handled 咬这三处）。
        contentWindowInsets = WindowInsets.safeDrawing,
        topBar = {
            Column(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp)) {
                Text(stringResource(R.string.app_title), style = MaterialTheme.typography.titleLarge)
                Text(
                    stringResource(R.string.app_subtitle),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        },
        bottomBar = {
            // E-2 的打印按钮：PrintManager → 系统打印服务；界面上的「打印」由**用户**点（H3）。
            // 只在有版面结果时渲染（原滚动区里的同一道门槛），printNote 跟着进 bottomBar。
            if ((state.result as? RunResult.Ok) != null) {
                Column(
                    // D-1：navigationBarsPadding 把按钮顶出系统导航区（灰条消失）；
                    // D-2：上 8dp / 下 12dp（原四周 16dp 的留白偏宽）。
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 16.dp, top = 8.dp, end = 16.dp)
                        .navigationBarsPadding()
                        .padding(bottom = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Button(onClick = { state.printRequested = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                        Text(stringResource(R.string.print_button))
                    }
                    state.printNote?.let {
                        // S6-P5c §3.6：内联提示条包一层 Surface（字不丢；printNote 跟着打印按钮留在 bottomBar）
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceVariant,
                            shape = MaterialTheme.shapes.small,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(8.dp))
                        }
                    }
                }
            }
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier.fillMaxWidth().padding(innerPadding).padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // ① 文件卡：选文件按钮（主操作）+ 一行格式说明
            Card {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedButton(
                        // S5-P4 A1（2026-12-06 更正后的口径）：SAF 收 application/pdf + image/*——JPG 走原字节直嵌，
                        // PNG / WebP / HEIC 走 BitmapFactory + 无损重嵌（手机解不出来的那份才被拦）
                        onClick = { picker.launch(arrayOf("application/pdf", "image/*")) },
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Text(if (state.inputLabels.isEmpty()) stringResource(R.string.file_pick_button) else "已选：${state.inputLabels}")
                    }
                    // 裁定 H5（新口径）：JPG 不重编码；PNG/WebP 无损重嵌；只有手机解不出来的格式才明确拒绝、给人话，
                    // 不静默跳过、不悄悄转码。真送进来一个解不出的文件会被 loader 拦成 rc=2，原文见页内的失败文案。
                    Text(
                        "这一轮收 PDF、JPG、PNG、WebP（HEIC 看机型）：JPG 原字节直嵌，PNG/WebP 无损重嵌（不转码）；" +
                            "手机解不出来的会明确报错，不会静默跳过那一张",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            val inputs = state.inputs
            if (inputs.isEmpty()) {
                Text("还没选文件。选一个 PDF 之后，这里会出现「几版 / 每版几格 / 等效字号」与预览。")
            } else {
                // ② 版式卡：档位 / 发票模板 / 页序 / 纸张 / 边距 / 裁白边。
                // S6-P5c（ui-plan §3.2 第 2/3/4/5/6 点）：选中状态一律由 `selected` 参数表达
                // （不再有 `Button(onClick = { })` 的「假装选中」——空 onClick 是对无障碍的谎报可点击）；
                // 纸名进 ExposedDropdownMenuBox（9 项，名字唯一来源 = PAPER_NAMES）；裁白边进 ListItem + Switch。
                Card {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("档位（FR-219 只有 1/2/4/6/9）")
                        SingleChoiceSegmentedButtonRow {
                            LEGAL_UP.forEachIndexed { index, up ->
                                SegmentedButton(
                                    selected = state.params.up == up,
                                    onClick = { state.params = state.params.copy(up = up) },
                                    shape = SegmentedButtonDefaults.itemShape(index = index, count = LEGAL_UP.size),
                                    modifier = Modifier.heightIn(min = 48.dp),
                                    label = { Text("$up") },
                                )
                            }
                        }

                        // S5-P4 A3：「发票」模板（一键 up=4 / a4 / 先横后竖 / 裁白边 = PRESETS["invoice"]）。
                        // 与桌面 `--preset invoice` 同一语义（trim=true，设备侧 trim 自 2026-12-06 §2b 可用）；
                        // 下面的裁白边 Switch 仍可手动取消。
                        // 模板之后的手动改动（上面的档位 / 下面的页序、纸张）仍然是**显式参数** ⇒ 压过模板（照 :cli 的 H4）。
                        val invoicePreset = PRESETS.getValue("invoice")
                        FilterChip(
                            selected = presetMatches(state.params, invoicePreset),
                            onClick = {
                                state.params = state.params.copy(
                                    up = invoicePreset.up,
                                    paper = invoicePreset.paper,
                                    order = invoicePreset.order,
                                    trim = invoicePreset.trim,
                                )
                            },
                            modifier = Modifier.heightIn(min = 48.dp),
                            label = { Text(stringResource(R.string.invoice_preset)) },
                        )

                        Text("页序")
                        SingleChoiceSegmentedButtonRow {
                            ORDER_LABELS.forEachIndexed { index, (order, label) ->
                                SegmentedButton(
                                    selected = state.params.order == order,
                                    onClick = { state.params = state.params.copy(order = order) },
                                    shape = SegmentedButtonDefaults.itemShape(index = index, count = ORDER_LABELS.size),
                                    modifier = Modifier.heightIn(min = 48.dp),
                                    label = { Text(label) },
                                )
                            }
                        }

                        Text("纸张（layout-spec §0.1 的 9 个名字）")
                        var paperMenuExpanded by remember { mutableStateOf(false) }
                        ExposedDropdownMenuBox(
                            expanded = paperMenuExpanded,
                            onExpandedChange = { paperMenuExpanded = it },
                        ) {
                            OutlinedTextField(
                                value = state.params.paper,
                                onValueChange = { },
                                readOnly = true,
                                singleLine = true,
                                label = { Text("纸张") },
                                trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = paperMenuExpanded) },
                                modifier = Modifier.fillMaxWidth().menuAnchor(),
                            )
                            ExposedDropdownMenu(
                                expanded = paperMenuExpanded,
                                onDismissRequest = { paperMenuExpanded = false },
                            ) {
                                // 9 项逐条写（brief §4 #2：源码内 DropdownMenuItem( 计数 == 9）；
                                // 纸名只从 PAPER_NAMES 这一处声明取（唯一权威 = :core 的 Papers.byName）。
                                DropdownMenuItem(text = { Text(PAPER_NAMES[0]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[0]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[1]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[1]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[2]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[2]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[3]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[3]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[4]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[4]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[5]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[5]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[6]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[6]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[7]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[7]); paperMenuExpanded = false })
                                DropdownMenuItem(text = { Text(PAPER_NAMES[8]) }, onClick = { state.params = state.params.copy(paper = PAPER_NAMES[8]); paperMenuExpanded = false })
                            }
                        }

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
                        if (state.marginText.toDoubleOrNull() == null || state.marginText.toDoubleOrNull()!! < 0.0) {
                            Text("边距要非负数字（mm）", color = MaterialTheme.colorScheme.error)
                        }

                        // S5-P4 §2b A5（宿主 2026-12-06 裁定、用户批准）：裁白边在设备侧可用——PDF 页按 200dpi
                        // 墨迹盒 + 2pt 安全带参与排版，图片不裁（整张即内容），墨迹盒退化时退回整页并报 trim-inactive。
                        // S6-P5c §3.4：换成 ListItem（标题 + 说明压到两行 + 尾部 Switch）；开关直接写 trim
                        // （H4：手选仍是显式参数，压过发票模板）。打开后 LaunchedEffect 的 key 变了就重跑一轮。
                        ListItem(
                            headlineContent = { Text("裁白边（PDF 页自动裁，照片不裁）") },
                            supportingContent = { Text(TRIM_HINT_TEXT, maxLines = 2) },
                            trailingContent = {
                                Switch(
                                    checked = state.params.trim,
                                    onCheckedChange = { state.params = state.params.copy(trim = it) },
                                )
                            },
                        )

                        if (state.busy && (state.pickedUris.size > 1 || state.sourcePages > PROGRESS_PAGE_THRESHOLD)) {
                            // H5：只有多文件 / >10 页才显示进度（一闪而过的进度条反而像卡住）
                            Text("进度：已读入 ${state.copiedCount}/${state.pickedUris.size} 个文件 · 上一轮版面 ${state.sourcePages} 页")
                        }
                    }
                }

                // 参数一改就重算（H6）：key 变化会取消上一次没跑完的计算 ⇒ 只算最后一次改动；
                // 改动后先等 DEBOUNCE_MS 再开算 = E-1 的防抖（边距逐字输入不会每敲一个字重算一遍）。
                // S6-P5b：这段原样搬（brief §1），只换了外层容器（从滚动区直接子级变成版式卡之后的同级）。
                LaunchedEffect(inputs, state.params) {
                    state.busy = true
                    delay(DEBOUNCE_MS)
                    val result = withContext(Dispatchers.IO) { EngineRun.run(context, inputs, state.params) }
                    state.result = result
                    (result as? RunResult.Ok)?.plan?.let { plan ->
                        state.sourcePages = plan.sheets.sumOf { it.placements.size }
                    }
                    // E-1 的预览腿：渲这一轮 out.pdf 的第 1 页（与打印送出去的同一份字节）
                    var bitmap: ImageBitmap? = null
                    var note: String? = null
                    if (result is RunResult.Ok) {
                        val png = AppPreview.pngFile(context)
                        val outcome = withContext(Dispatchers.IO) {
                            runCatching {
                                AppPreview.renderFirstPage(result.outPdfFile, png)
                                BitmapFactory.decodeFile(png.path)
                            }
                        }
                        bitmap = outcome.getOrNull()?.asImageBitmap()
                        note = outcome.exceptionOrNull()?.let { "预览失败：${it.message}" }
                            ?: if (outcome.isSuccess && bitmap == null) "预览失败：渲出来了但读不回位图（${png.path}）" else null
                    }
                    state.previewBitmap = bitmap
                    state.previewNote = note
                    state.busy = false
                }

                when (val result = state.result) {
                    null -> Text("计算中…")
                    is RunResult.Ok -> {
                        // ⑤ 结果卡：版数/格数/等效字号 + 产物路径 + warning（ResultLine 内部）
                        Card {
                            Column(
                                modifier = Modifier.fillMaxWidth().padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                ResultLine(result)
                                state.previewNote?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                            }
                        }
                        state.previewBitmap?.let {
                            // ⑥ 预览卡：限高 360.dp 保留（宿主裁定 D8 的双保险）+ 照片 dpi 提示
                            Card {
                                Column(
                                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Text(stringResource(R.string.preview_caption))
                                    Image(bitmap = it, contentDescription = "拼版预览", modifier = Modifier.fillMaxWidth().heightIn(max = 360.dp))
                                    // S5-P4 A4：预览**下方**的照片 dpi 提示（只提示不阻断，裁定 H6）。
                                    // 与自检 logcat 那几行同一份 photoDpiHints 结果：两条腿读同一个算法。
                                    result.dpiHints.forEach { hint ->
                                        Text(hint.text())
                                    }
                                }
                            }
                        }
                    }
                    is RunResult.Fail -> Text("失败：${result.text}", color = MaterialTheme.colorScheme.error)
                }

                // 宿主裁定 D8 的底部留白：打印按钮已在 bottomBar（D-1 后 nav inset 也由它接住），
                // D-2：这里只留 8dp 收口，不再与 bottomBar 的 padding 叠加出大空白（原 28dp）。
                Spacer(modifier = Modifier.fillMaxWidth().height(8.dp))
            }

            state.notice?.let {
                // S6-P5c §3.6：内联提示条（选文件失败）包一层 Card（字不丢）
                Card {
                    Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.fillMaxWidth().padding(12.dp))
                }
            }
        }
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
    // 加载期 warning（trim-inactive）与 plan.warnings 统一显示：勾了裁白边却没生效时用户要看得见
    val warnings = result.loaderWarnings + plan.warnings
    if (warnings.isNotEmpty()) {
        Text("提示：${warnings.joinToString(" ｜ ") { "${it.code}：${it.message}" }}")
    }
}

/** 「发票」模板是不是已经生效（S6-P5c：FilterChip 的 `selected` 参数，不再用实心/描边 Button 之分）。 */
private fun presetMatches(params: PrintParams, preset: Preset): Boolean =
    params.up == preset.up && params.paper == preset.paper &&
        params.order == preset.order && params.trim == preset.trim

/** content:// → `cacheDir/in/<displayName>`（设备侧那份 load 只收文件路径）。 */
private fun copyToCache(context: Context, uri: Uri): Pair<String, String> {
    val name = queryDisplayName(context, uri) ?: fallbackName(context, uri)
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

/** 没有 displayName 时按 mime 补一个扩展名：loader 的图片腿 / PDF 腿分流看的就是扩展名（S5-P4 A1）。 */
private fun fallbackName(context: Context, uri: Uri): String {
    val mime = context.contentResolver.getType(uri)
    val ext = when (imageKindOf(mime.orEmpty().substringAfterLast('/', ""))) {
        ImageKind.JPEG -> "jpg"
        ImageKind.BITMAP -> mime?.substringAfterLast('/', "")?.lowercase(Locale.ROOT) ?: "bin"
        null -> if (mime == "application/pdf") "pdf" else "bin"
    }
    return "picked.$ext"
}

/**
 * E-1 的防抖窗口（毫秒）。取 120 而不是 300：300 是 brief 给「参数改动后多久重算」的上限，
 * 把合流窗口设在其内 ⇒ 最后一次改动后 120 ms 开算，仍在 300 ms 内；
 * 逐字输入边距时，中间的每一次改动都会被下一次取消（`LaunchedEffect` 的 key 语义）。
 */
private const val DEBOUNCE_MS = 120L

/** 宿主裁定 D8 的证据入口（debug-only，见 [MainActivity.debugInputPaths]）。 */
private const val EXTRA_DEBUG_INPUT = "debug-input"

/** H5：进度只在「多文件」或「>10 页」时出现。 */
private const val PROGRESS_PAGE_THRESHOLD = 10

/** S5-P4 §2b 的文案半边：裁白边在设备侧可用，但退化的那一页会退回整页（结果行里可见 trim-inactive）。
 * S6-P5c §3.4：说明压到两行（ListItem 的 supportingText，maxLines = 2）。 */
private const val TRIM_HINT_TEXT =
    "PDF 页按 200dpi 墨迹盒自动裁，四周留 2pt 安全带；照片整张不裁。墨迹盒退化时退回整页并报 trim-inactive。"

/** 纸名闭集的**唯一声明**（brief S6-P5c §4 #2）：唯一权威 = :core 的 `Papers.byName`，UI 层不再抄第二份纸名。 */
private val PAPER_NAMES: List<String> = Papers.byName.keys.sorted()
