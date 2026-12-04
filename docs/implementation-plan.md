# NetworkPrint 实施文档（技术栈 + 架构 + 阶段计划）

版本：v1.0（2026-12-03）
配套：`docs/requirements.md`（v0.4，需求与实测记录）、`tools/nup.py`（算法参照实现）、
`tools/print_ipp.sh`（真打工具，带打印前闸门）、`tools/samples/build.sh`（样本 PDF 生成，产物落 `tmp/`）

**目录约定**：所有中间产物、样本、试打 PDF 一律放 **`<repo>/tmp/`**（不入库），
不要写散到系统 `/tmp`——`/tmp` 会被清，清了就等于实验没做过。
状态：**规划完成，未开工**。本文档回答"用什么、怎么切模块、按什么顺序、每步怎么算做完"。

---

## 0. 一句话结论

**最难的部分（版面几何 + 页序 + 矢量嵌入 + 打印机能吃下什么）已经在 Linux 侧用 Python 原型跑通并真机验证。**
所以实施顺序是：**先把算法冻结成规格并在 JVM 上重写（不需要 Android SDK、不需要手机）**，
再套 Android 壳（选文件/预览/系统打印），最后才做 IPP 直连。
风险最高的两条已排除：打印机接受我们生成的 PDF ✅、缩放/方向规则可复现 ✅。

---

## 1. 技术栈（含选型理由与被否掉的方案）

### 1.1 语言与构建

| 项 | 选择 | 理由 / 备注 |
|---|---|---|
| 语言 | **Kotlin**（全模块） | 唯一合理选择；原型是 Python，但目标平台是 Android |
| JDK | **21**（Arch `jdk21-openjdk` 21.0.13） | AGP 9.x 要求 JDK 17+；21 是当前 LTS 甜点 |
| Gradle | **wrapper 锁 8.14.2（S1-P0 r2 实钉，见 gradle/wrapper/gradle-wrapper.properties；系统里另装着 gradle 9.9.3，但 verify.sh 优先 ./gradlew，不参与 gate）**（Arch `gradle` 9.9.0 可作引导） | 版本以 wrapper 为准，不用系统 gradle 构建，避免 AGP/Gradle 兼容性漂移 |
| AGP | **8.13.2**（+ 独立 `org.jetbrains.kotlin.android` 2.4.21） | **S3-P2a 裁定**：AGP 9.1.0 的 module metadata 要求 Gradle 9（`createdBy.gradle.version=9.3.1`），而 wrapper 锁 8.14.2；能配 8.14.2 的最高线是 8.13.2。升 wrapper 到 9 是**独立决定（未做）**——它会连带改 `gradle_skeleton` 的判据口径，不许为了"版本好看"顺手升 |
| Kotlin | **2.4.x**（Arch 仓库 2.4.21） | Compose 编译器与 Kotlin 同版本（自 2.0 起） |
| Compose BOM | **2026.06.01**（Compose 1.11.4 / material3 1.4.0）+ `activity-compose 1.12.4` | **S3-P2a 回退**：2026.11.01 的 AAR metadata 要求 AGP ≥9.1，与「AGP 8.13.2 + wrapper 8.14.2」裁定互斥（`checkDebugAarMetadata` 11 条红）；2026.06.01 实测 rc=0 |
| compileSdk / targetSdk | **37.1 / 36** | 自用侧载，不受 Play 的 targetSdk 截止日约束，但跟新 SDK 能少踩坑 |
| minSdk | **24**（Android 7.0，约覆盖 99% 设备） | PdfBox-Android 要 19+；Compose 要 21+；`ipp-client` 的 DEX 反引号问题在 3.4 已修，故不必抬到 30 |
| 机型策略 | **通用 App，不写机型特化代码** | 实测机是**荣耀 GT80 / Android 15 / MagicOS**，但代码只用通用 API。荣耀带来的三条**测试清单**项（非设计分支）见 §4 风险 R6 |
| 依赖管理 | `gradle/libs.versions.toml` version catalog | 单一版本源 |
| 构建可复现 | **只用 wrapper + Maven Central**，不依赖 Android Studio | 侧载项目，命令行出 APK 即可 |

### 1.2 PDF 引擎（核心决策）

| 用途 | 选择 | 许可证 | 体积 | 理由 |
|---|---|---|---|---|
| **拼版（读源页 → 写成 Form XObject 嵌入新页）** | **PdfBox-Android `com.tom-roush:pdfbox-android:2.0.27.0`** | Apache-2.0 | AAR ~3.2 MB（+BouncyCastle，可 exclude 减体积） | 唯一"能改 PDF 结构 + 保矢量 + 许可证干净"的可选。**注意（S3-P2a 实测）：它不是同名空间移植**——978 个类全在 `com.tom_roush.*`，`org/apache/**` 0 个；所以 `:pdfbox` 的源码**不能**直接给 `:app` 用（§2 的"共享源码"前提已否证，见下） |
| 桌面侧同一份代码 | `org.apache.pdfbox:pdfbox:2.0.31` | Apache-2.0 | — | 用于 `:cli` 在 Linux 上端到端验证，无需模拟器/手机。**2.0.x 是唯一在 Android 上可用的线**（3.x 的 `Loader` 重构 + `java.awt` 依赖断掉 Android），所以桌面跟 2.0.31 的最新补丁、Android 侧 `pdfbox-android` 跟它自己的 2.0.x 版本线（S3 再定具体版本） |
| **预览渲染** | **框架自带 `android.graphics.pdf.PdfRenderer`**（API 21+） | 系统 | 0 | 只读渲染成 Bitmap 足够画预览网格；零依赖、零许可证风险。限制：不支持加密 PDF（我们生成的不加密） |
| 图片 → PDF | JPEG **原始字节直接封成 DCTDecode 图像 XObject**（自写 ~40 行）；非 JPEG 走 `BitmapFactory` + `LosslessFactory` | — | — | 不重编码手机拍的 JPEG，省内存且不掉质量 |

**被否掉的方案（记录以免有人重新论证一遍）**

- **iText 7 / AGPL**：许可证要求开源或付费，自用侧载虽不追责但不干净 → 否
- **MuPDF/fitz**：AGPL → 否
- **`androidx.pdf:pdf-viewer`**：到 2026-05 仍是 `1.0.0-alpha09`，API 会变、定制弱 → 预览用 `PdfRenderer` 更稳；等它 1.0 稳定可无痛替换（预览层单独封装，见 §2）
- **`barteksc/android-pdf-viewer`**：底层也是 Pdfium，已停更，且我们要的是"自己生成的 PDF 的预览"，框架类即可 → 否
- **纯手写 PDF 生成器（不依赖任何库）**：拼版输出本身简单，但**读任意源 PDF** 要解析对象树/xref/资源继承/字体子集，工作量与风险都不划算 → 否
- **`PdfDocument`（框架）画页面**：只能画，不能把已有 PDF 页作为 XObject 引入 → 否

### 1.3 打印通道

| 阶段 | 通道 | 说明 |
|---|---|---|
| **MVP（P2）** | **`android.print.PrintManager` + 自定义 `PrintDocumentAdapter`** | 系统对话框选打印机；App 把**拼好的 PDF** 原样写进 `destination` fd。理由：Q7 已确认系统打印在这台机器上可用，缺的只是 N-up，**不重建通道，只补版面** |
| **v0.2（P4）** | **IPP 直连 `de.gmuth:ipp-client:3.5.1`（MIT）+ `org.jmdns:jmdns:3.5.12`** | 为的是系统通道给不了的东西：job 状态、`print-quality`、绕过对话框、以及**万一系统通道把矢量栅格化**（EXP-1） |

✅ **EXP-1 已做完（2026-12-03）：结论 = 系统通道保矢量，A1 锁定。**
手机（荣耀 GT80，Android 15）用 PDF 阅读器打印同一份 `probe.pdf`，与电脑直连 IPP 打出的控制组（job 11）**基本完全一样**
→ 打印服务把 PDF **原样透传**，没有栅格化。所以 MVP 走 `PrintManager` 是对的，IPP 直连留在 v0.2
（它换来的只是 job 状态、参数控制、免对话框，不再是"保画质"的刚需）。

同时关闭 **R6a**：MagicOS **有系统打印服务，且已能正常连局域网打印机**（用户确认）。
→ P2 的主通道前提成立，不需要把 P4 提前。

> 这条实验的成本：一张纸 + 3 分钟。它否证的是整个架构里权重最高的假设。
> **纪律**：以后凡是"能决定架构走向"的问题，优先设计成这种一张纸就能判定的实验。

**IPP 直连的三条本机硬约束**（来自 §3.8 实测，写进代码规范）：

1. `requested-attributes` **一次只问一个属性**（多值请求会返回空响应，固件 bug）
2. 打印机**谎报成功**：`job-completed-successfully` ≠ 出纸；`printer-state-reasons` 恒为 `none`；`media-ready` 为空 → UI 只能说"已发送"，并给"纸出来了吗"的确认（FR-507）
3. **job 历史回收极快**（job-id 7 提交后几分钟就 `client-error-not-found`）→ 提交后**立刻轮询并当场落盘**，事后回查不可依赖（FR-502/505）

### 1.4 UI 与数据

| 项 | 选择 | 理由 |
|---|---|---|
| UI | **Jetpack Compose + Material 3** | 自用工具，界面就是"参数面板 + 预览网格 + 打印按钮"，Compose 迭代最快 |
| 状态 | `ViewModel` + `StateFlow`，**不引入 Hilt/DI 框架** | 单 Activity、两个屏幕，手写依赖注入足够 |
| 文件访问 | **SAF `ACTION_OPEN_DOCUMENT`（多选）+ persistable URI 授权** | 不需要 `READ_EXTERNAL_STORAGE` 权限，Android 17 下最干净 |
| 本地存储 | **`SharedPreferences`/DataStore 存参数与打印机档案；任务历史用 JSON 文件** | 不引入 Room（自用、量小、无查询需求） |
| 并发 | **Coroutines**（`Dispatchers.Default` 跑拼版，`Flow` 出进度） | 无 RxJava |
| 无网络 | 除 IPP 直连外不联网；**无遥测、无账号、无广告、无云** | 需求 Q4/Q5 已锁死 |

---

## 2. 模块划分（关键设计：让 90% 的逻辑在 Linux 上就能验收）

```
:core      纯 Kotlin JVM —— 版面模型、求解器、页序、约束。零 PDF 依赖，零 Android 依赖
:pdfbox    Kotlin/JVM 模块 —— loader + imposer（PDFBox 2.0 API），`:cli` 与 `:app` 都依赖它
:cli       JVM —— :core + :pdfbox + 桌面 pdfbox 2.0.31  →  Linux 命令行端到端验证、黄金用例比对
:app       Android —— :core + :pdfbox + pdfbox-android + Compose UI + 预览 + 打印通道
```

**`:pdfbox` 的形态（S2-P1b 裁定，2026-12-06）**：它是**真 Gradle 模块**（Kotlin/JVM），不是 `kotlin.srcDir` 拼源集——
`:cli` 用 `implementation(project(":pdfbox"))`。

**S3-P2a 实测否证（2026-12-06）**：`:app` **不能**依赖 `:pdfbox`——桌面 `pdfbox 2.0.31` 的 `importPageAsForm` 无条件走 `java.awt.geom.AffineTransform`（设备上没有该类），
而 `pdfbox-android` 是 `com.tom_roush.*` 命名空间（源码不兼容）。因此 `:app` 自带一份 **`app/pdf/` 的 loader/imposer 镜像实现**（语义对齐 `:pdfbox`），
**几何仍严格单源**（只调 `:core` 的 `plan()`/`resolveSourceRect()`/`checkPrinterMax()`）——靠判据 `app_no_geometry` + `ondevice_plan_matches` + `ondevice_pdf_valid` 三条锁住。理由是判据要能独立跑：`pdfbox_module` 检查依赖来自
`libs.versions.toml`、`java.awt` 零命中；拼源集的做法连"这个模块能不能编译"都没法单独问。
PdfBox-Android 就是 PDFBox 2.0.x 的 Android 移植，API 同源，所以同一模块的 JVM 产物可直接被 Android 消费。
收益不变：**拼版写入器在 P1 阶段就用桌面 PDFBox 在 Linux 上跑通、和 `nup.py` 逐字段比对**，
到 Android 上只剩"资源加载初始化 + 真机性能"两类问题。
约束（写进代码规范）：共享面里**只允许**用 `PDDocument`/`PDPage`/`PDPageContentStream`/
`LayerUtility.importPageAsForm`/`AffineTransform` 这些两端一致的类（今天只有 `java.awt`/`javax.imageio` 零命中被判据 3 机械锁住，
"只允许白名单类"本身是约定，不是判据）；
Android 专有的（`PDFBoxResourceLoader.init`、JPEG 嵌入、临时目录）留在 `:app`。

### 2.1 核心接口（P0 冻结，P1 实现；**S2-P1a 起以代码为准**）

> 2026-12-06 裁定（`docs/decisions.md` 同日 B3 行）：本节此前与交付代码有 8 处漂移，**一律采纳代码形状**。
> `Border`/`LabelMode` 不是引擎输入（S3 的打印作业属性；`nup.py` 里也走 gs 二次生成）；
> `NUp` 不复活（`up: Int`，档位限制落在 `:cli`/UI，decisions R-1）；`PageSize` 由 `Paper` sealed 取代
> （自定义纸是 FR-205b 的唯一表达）。**改代码必须同 commit 改本节。**

```kotlin
// :core
sealed class Paper {
    data class Named(val name: String) : Paper()                            // §0.1 纸名闭集（9 个）
    data class Custom(val widthMm: Double, val heightMm: Double) : Paper()  // FR-205b 自定义尺寸
}
data class RectPt(val x: Double, val y: Double, val w: Double, val h: Double)
data class Ctm(val a: Double, val b: Double, val c: Double, val d: Double, val e: Double, val f: Double)

enum class PageOrder { ACROSS, DOWN }
enum class PaperOrientation { AUTO, PORTRAIT, LANDSCAPE }
enum class RotateMode { NONE, AUTO }
enum class OneToOnePolicy { WARN, THROW }   // WARN = §7.1 目标行为；THROW = 原型 CLI 行为（:cli 对拍用）

data class SourcePage(
    val docIndex: Int, val pageIndex: Int, val srcLabel: String,
    val widthPt: Double, val heightPt: Double,      // 摆放矩形（裁白边后 = 墨迹盒 + inset）
    val originXpt: Double, val originYpt: Double,   // 摆放矩形左下角
    val rotate: Int,                                // /Rotate：0/90/180/270
)
data class LayoutSpec(
    val paper: Paper = Paper.Named("a4"),
    val up: Int = 4, val order: PageOrder = PageOrder.ACROSS,
    val orientation: PaperOrientation = PaperOrientation.AUTO, val rotate: RotateMode = RotateMode.NONE,
    val trim: Boolean = false, val trimInsetMm: Double = 1.0,
    val reverse: Boolean = false,                   // loader 面（:pdfbox 消费；引擎不读）
    val oneToOne: Boolean = false, val allowUpscale: Boolean = false,
    val marginMm: Double = 4.0, val gutterMm: Double = 0.0,
)

/** 用户可解释的失败（§7.2 闭集）：no-layout / unknown-paper / one-to-one-does-not-fit。 */
class LayoutFailure(val code: String, message: String, cause: Throwable? = null) : RuntimeException(message, cause)

object LayoutEngine {
    /** 唯一产品入口（:cli/:app 只准调它）。输入非法抛 IllegalArgumentException（调用方 bug，快炸）。
     *  THROW 下只对"1:1 真塞不下"报 `one-to-one-does-not-fit`（关掉 1:1 重解能出候选）；
     *  结构性无版面（关掉 1:1 也没候选）保留 `no-layout`，两者都带 `cause`。 */
    fun plan(pages: List<SourcePage>, spec: LayoutSpec, oneToOnePolicy: OneToOnePolicy = OneToOnePolicy.WARN): Plan
    // public：layoutOptions / paperSizes / placeMatrix / transformedBBox（诊断与字面量断言用）
    // internal：gridPositions / cellBox / physicalSlot / cellsFor / solveSheet /
    //           solveSheetForOneToOneGolden / planGroups / r6
}

data class Plan(val sheets: List<Sheet>, val warnings: List<Warning>) {
    /** FR-225（M）：24pt 正文在最小缩放下的等效字号；空版按 1.0（即不缩放）。 */
    fun equivalentFontSize(bodyPt: Double = 24.0): Double
}

/** §1 第 3 条的越界保护：`ink == null` = 不裁 → 返回 media 本身；ink 非空但越界/退化 → null（调用方退回 MediaBox 并发 trim-inactive）。 */
fun resolveSourceRect(media: RectPt, ink: RectPt?, insetPt: Double): RectPt?

/** 纸名 → 纵向 (w,h) pt；闭集外的名字由 `plan()` 转成 `unknown-paper`。 */
fun Paper.resolve(): Pair<Double, Double>

/** FR-508：方向无关比较（min 边 ≤216mm 且 max 边 ≤355.6mm）；:cli/:app 送打前调用，引擎几何不消费。 */
fun checkPrinterMax(widthPt: Double, heightPt: Double): Boolean

// :pdfbox（S2-P1b）
class SourceBundle : AutoCloseable            // 不外泄 PDFBox 类型
fun PdfBoxLoader.load(files: List<Path>, pages: String?, reverse: Boolean, trim: Boolean, insetPt: Double): SourceBundle
fun PdfBoxImposer.impose(src: SourceBundle, plan: Plan, out: OutputStream)
fun normalizeRotate(r: Int): Int              // ((r % 360) + 360) % 360；∉ {0,90,180,270} → IllegalArgumentException

// :cli（S2-P1b）：main() 只调 plan() + impose()；退出码 0 / 1(LayoutFailure) / 2(用法错)；
// --plan-json 是诊断输出（H2），:core 不加公开 API
```

### 2.2 必须守住的 7 条不变式（全部来自原型实测踩坑）

| # | 不变式 | 来源 |
|---|---|---|
| I1 | 输出页尺寸**严格等于目标纸张**（A4 纵 595.276×841.890pt / 横 841.890×595.276pt），不许"源页尺寸+边距" | 原型 v1 打歪 |
| I2 | `ctm` 必须一次性含四步：**平移(-inkRect 原点) → 缩放 → 旋转 → 平移到格子**。漏掉第一步，裁白边时内容整体飞出页面（纸上=空白格） | 2026-12-03 事故 |
| I3 | `scale ≤ 1.0`，除非 `allowUpscale`。裁白边后格子比内容大时会冲到 240% | FR-205c |
| I4 | 目标函数优先级：**方向保真 > 缩放最大化**。纯最大化缩放会把 16:9 幻灯片全转成竖条 | FR-222 |
| I5 | **`/Rotate` 必须手动乘进矩阵**——pypdf 和 PDFBox 都不会在把页当 XObject 合并时自动应用它 | 原型验证 |
| I6 | 页序映射：页序序号 `indexInGroup` → **物理格号** `slot = r*cols + c`（row-major，从左上数）；`across` 行优先、`down` 列优先。**两种序号不许混**（layout-spec §2.1）。末版不回填、不重排 | S1-P0 r1 起由 verify.sh 的 order_case + rect_slot_formula 机械执行 |
| I7 | 4/6 页版在 `orientation=AUTO` 时**自动切横向纸**（纵 A4 格子只给 29.8%，横向 42.7%/35.3%——可读与不可读的差别） | §3.6 |

---

## 3. 阶段计划

> 工时口径：**有效小时**（不含等待、编译、试纸）。自用项目，按"晚上能推进多少"估，给的是区间。

### P0 环境 + 规格冻结 —— 约 4–6 h（**不需要 Android SDK**）

| 交付物 | 验收 |
|---|---|
| `sudo pacman -S jdk21-openjdk gradle` | `java -version` = 21；`gradle -v` 可跑 |
| Gradle 骨架：`settings.gradle.kts` + `libs.versions.toml` + `:core`/`:cli` 模块 | `gradle :core:test` 绿（哪怕空测试） |
| `docs/layout-spec.md`：把 §2.2 的 7 条不变式 + 求解器伪码 + 页序公式写成正式规格 | 人工评审：能照着写出 Kotlin 而不用再问 Python |
| `nup.py` 加 `--golden out.json`：导出每页的 sheet 尺寸/cell 矩形/placement 的 scale+rot+ctm | `tools/gen_golden.sh` 产出 12 个用例的 JSON |

**黄金用例集（P0 定，P1 用来断言）**

| # | 场景 | 断言重点 |
|---|---|---|
| G1 | 4 页 A4 纵，2 页版 | cell 尺寸、页序 across |
| G2 | 4 页 A4 纵，**4 页版** + `order=down`（2026-12-03 偏离原表：2×1 档下 across/down 重合，测不出映射） | 按物理格号升序读 `pageIndex` = `[0,2,1,3]`（列主序，0-based）**且必须与 G1 的 `[0,1,2,3]` 不同** |
| G3 | 5 页 4 页版 | 末版只放 1 页、不重排 |
| G4 | 16:9 幻灯片 960×540，4 页版 | **自动切横向纸**（I7）、scale=42.7% |
| G5 | 同上 6 页版 | 3×2 横排、scale=35.3% |
| G6 | 混合尺寸（A4+Letter+横版），**每版独立求解**（2026-12-03 裁定：原型即 per-sheet，「统一比例取最小」无基准） | 三版 `minScale` 互不相同且各自 `fitsInCell`；跨版比例**不做**统一断言，待 FR-207 真实现后再补基准 |
| G7 | 含 `/Rotate 90` 页 | I5：几何转横向、内容顺时针 |
| G8 | 发票 + `--trim` | scale=71.3%、ctm 含原点偏移（I2） |
| G9 | 发票 + `--trim` + 2 页版 | scale≈99.6%（不越 100%，I3） |
| G10 | 内容小于格子且未开 `--allow-upscale` | scale 恰好 1.0 |
| G11 | `--one-to-one` 且放不下 | 返回 warning 而非静默缩放 |
| G12 | 多文件（PDF+PDF）合并 | docIndex 顺序、页序连续 |

### P1 引擎（Linux 可验收）—— 约 12–20 h

| 交付物 | 验收 |
|---|---|
| **P1a** `:core` 契约收敛 | ✅ done：`verify.sh S2-P1a` 12/12（= `EXPECTED_S2P1A` 11 + `gate_contract`，契约段与基准红解耦），S2-P0 仍 22/22（= 21 + 1） |
| **P1b** `:pdfbox` 模块 + `:cli` 对拍 | ✅ done（2026-12-06）：`verify.sh S2-P1b` 12/12（= `EXPECTED_S2P1B` 11 + `gate_contract`）；对拍 **6 组**（C1–C4 + A1 + R90）+ C5 失败码格，**0 差异、最大 \|Δ\|=0**（1e-6 档，CTM 逐分量也比）；**0 纸** |
| **P1c** 3 张样张 | ✅ **done（2026-12-06，含纸面）**：`verify.sh S2-P1c` 6/6、job 13/14/15 出纸（68.0% / 42.7% / 71.3%），**用户目视四问全部通过**（方向/页序/缩放/无空白格；I7 纸面半边成立、`--trim` 纸面生效）。S2 额度 3/3 用满，下一段可花额度 = S3 ≤5 |
| 基准（已 done） | 19 条，清单 `tests/golden/manifest.txt`；数值按 layout-spec §2.1 分档，不比像素 |
| 打印前闸门沿用 | 空白页拒绝送打 |

**P1b 交付的机械口径（别按字面重写）**：

- 「每页内容流 ≥200 B」在 PDFBox 保矢量拼版下 = **页内容流 + 它引用的 Form XObject 流**（C2 的页流只有 106 B：`q/cm/Do/Q`）；
  只算页流会把合法的 2 页版判红（`verify.sh` 的判据 6）。
- 判据 6 的页数/MediaBox/流长度走 **pypdf**（与 `nup.py` 同源），`pdfinfo` 不是必需依赖。
- **`LayerUtility.importPageAsForm` 会把 `/Rotate` 烘进 form 的 `/Matrix` 并对 BBox 做各向异性缩放**（`rot90.pdf` 实测
  `/Matrix=[0,-1.41513,0.70665,0,0,842]`）⇒ 共享面必须 `removeItem(COSName.MATRIX)` + `bBox = 源页 MediaBox`（`PdfBoxImposer.kt:43-48`）。
  这是 **I5 的第二个陷阱位**：删掉它，判据 5–9 全不变，只有渲图能看见「转两次」。**这条不删**。
- 已知与原型分歧（不进对拍表）：`--margin 200` → `nup.py` rc=0 且产负 scale vs `:core` 抛 `no-layout`（H8）；
  混合尺寸尾部单页 → `nup.py` 报「无法为 1 页找到可用版面(up=1)」vs `:cli` 报 `one-to-one-does-not-fit`（H6）。
  对拍口径：**只比成功路径 + Kotlin 侧失败码**。

**风险**：PdfBox 桌面版与 Android 版行为差异（字体子集、色彩空间）——用**保矢量、不重编码字体**的路径规避，若出问题只在 `:app` 侧降级（FR-216 光栅化）。

### P2 Android 最小闭环 —— 约 12–18 h（**需要 Android SDK + 一台能 adb 的手机**）

**前置（已完成，2026-12-06）**：`~/android-sdk`（cmdline-tools latest + `platforms;android-37.1` + `build-tools;37.0.0`，739 MB）；
`local.properties` 写 `sdk.dir`；荣耀 GT80 走**无线调试**（`adb connect 203.0.113.110:38813`，端口每次重开都会变，mDNS 在这台机器收不到）；
**开发者选项里「监控 ADB 安装应用」必须关掉**（开着就每次弹确认并默认拒：`INSTALL_FAILED_ABORTED: User rejected permissions`）。

**S3-P2a 已交付（2026-12-06）**：`:app` 骨架 + 参数面板 + 等效字号 + 失败文案 + `DEBUG_SELFTEST`（debug-only 广播，`exported=false` + `BuildConfig.DEBUG` 双闸）；
设备侧走 `pdfbox-android`（`com.tom_roush.*`）的镜像 loader/imposer，**几何严格单源**（`app_no_geometry` 判据禁一切几何算式）。
验收：`verify.sh S3-P2a` 8/8；设备端 `plan.json` 与 Linux 端 **226 字段 0 差异**；已装 APK 的 sha256 必须等于本轮构建的 APK。

**S3-P2a 的两条实现事实（别踩回去）**：
- `am broadcast` 的 `result` 在 `goAsync()` 下**不可靠**（输入不存在时仍回 `result=0`）⇒ 自检结论靠 logcat 里本轮 `selftest rc=` 行绑定；
- 设备端产物必须**先删后拉**（否则会拉到 UI 走同一管线留下的旧 `plan.json`——真实发生过，量成了 28 分钟前的 APK）。

> **关于"开了 adb 是不是就不用装 APK 就能真机测"——不行，两件事是绑死的：**
>
> | 环节 | 需要什么 | adb 能替你省什么 |
> |---|---|---|
> | **产出 APK** | **必须有 Android SDK**（AGP 要 `platforms` + `build-tools` + SDK 许可） | 省不掉，adb 不参与构建 |
> | 装到手机 | adb（或手动拷 APK 点安装） | 省掉"拷文件 + 确认安装 + 找入口"，`adb install -r` 一条命令 |
> | 看日志/崩溃 | adb logcat | 省掉装第三方日志工具 |
> | 传测试文件 | `adb push` 或局域网 http | 省掉微信传文件 |
>
> 换句话说：**adb 省的是"来回拷贝和点击"，省不掉"编译 APK"这一步，而编译 APK 就要 SDK。**
> 好消息是装 APK 本身零门槛：debug keystore 自动签名，`adb install -r` 覆盖装、随手卸载，
> 不需要开发者账号、不需要上架、不需要 Mopria 认证。
>
> **不装 SDK 也能在真机上验证的事**（P0/P1 期间可以顺手做的）：EXP-1 那类打印实验、
> 系统打印对话框长什么样、打印机在 MagicOS 里怎么被发现（mDNS 是否正常）、
> 手机浏览器直连 `http://203.0.113.100:631/ipp/print` 的行为。这些都不需要一行代码。

> **SDK 装不装的建议：现在不装，P1 结束再装。**
> 理由：① P0/P1 的 16–26 h 全部在 JVM 上完成，SDK 一行都用不上；
> ② 引擎若在 Linux 上就和 `nup.py` 对不上，装了 SDK 也只是把同一个 bug 挪到手机上调，
> 而手机端的调试回路（编译 APK → 装机 → 传文件 → 打印 → 看纸）比 Linux 慢一个数量级；
> ③ SDK 一装就是 AGP/Gradle/build-tools 三者版本匹配的坑，值得留到"下一步必须用它"时集中处理。
> 唯一例外：如果你想**先做 EXP-1 的手机那半张纸**（不需要写任何代码），也不需要 SDK。

| 交付物 | 验收 |
|---|---|
| `:app` 骨架：单 Activity + Compose，两个界面（选文件/参数 → 预览/打印） | 侧载 APK 能起 |
| SAF 多选 → `SourcePage` 读取（PDFBox） | 100 页文档不 ANR（后台协程 + 进度） |
| 参数面板：**档位 1/2/4/6/9**、页序、边距、裁白边、纸张 | 改动即时反映到预览 |
| **FR-225 等效字号提示**：面板上显示"正文 24pt → 约 Xpt" | 选 9 档时能一眼看出会小到没法读（这是用户唯一的决策依据） |
| **预览**：`PdfRenderer` 渲染拼版产物 → 网格缩略图 | 预览与纸上所见一致（同一份 PDF，天然一致） |
| **打印**：`PrintDocumentAdapter` 写出拼版 PDF + `PrintManager.print()` | 手机 → 对话框 → 出纸，**EXP-1 结论同时拿到** |
| 失败路径：文件被删/加密 PDF/内存不足 → 人话提示 | 不崩、不静默 |

**P2 结束 = 可用的 MVP**（讲义/幻灯片 N-up 场景闭环）。

### P3 发票主线 —— 约 8–14 h

| 交付物 | 验收 |
|---|---|
| 跨文件合并（多 PDF + 多图片混排成一个任务，FR-105） | 12 张发票 → 3 张 A4（4 页版裁白边） |
| 图片 → PDF：JPEG 原始字节 DCTDecode（EXP-3 spike）；其他格式 BitmapFactory 解码 | 手机照片打出不掉质量、不 OOM |
| 1:1 模式 + 放不下告警（FR-221） | 明确"塞不进"而不是偷偷缩放 |
| 模板"发票"：A4 4 页版 裁白边 细框 页码，一键套 | 二次使用零调参 |
| 导出拼版 PDF（分享/存档，FR-217） | 发给别人也能打 |

**S4-P3 已交付（2026-12-04）**：`verify.sh S4-P3` 6 条发射全绿（5 判据 + `gate_contract`），`s3p2b_gate` = 「5 绿 1 红（`paper_log` 超额）」= brief §8 #1 要的形状。交付的是 Linux/cli 腿四项：混排输入按扩展名分流（顺序 = 给出顺序）、1:1 塞不下必 `rc 1` + `one-to-one-does-not-fit`（不缩放）、JPEG 原始字节直嵌 `/DCTDecode`（产物内层流与源逐字节相等）、`--preset invoice`（`up=4 / a4 / trim / order=across`，显式参数优先且在 stderr 点名）。
两条以后会反复踩到的事实：① **`plan.json` 的字节被 S2-P1c 判据 `paper_log` 的 sha256 绑死** ⇒ 往那份诊断输出里加顶层键会把三条真打记录全部打成红（「解析后的参数」因此走 `--resolved-json`，另开一份文件）；② `*/samples.tsv` 每轮 gate 都被重写（只记「本轮」），真正绑死历史真打的是 `*/print-jobs.tsv`。
本段**没做**（两条债已进 `docs/backlog.md`）：`:app` 的多选图片 + 「发票」模板按钮（与裁定 D3-A 的裁边限制冲突）；PNG 的「解码 → `/FlateDecode` 重编码」（`:pdfbox` 的 main 禁图像解码库，`pdfbox_module` 在守）。

### P4 IPP 直连（v0.2）—— 约 10–16 h（**已作废，见下**）

| 交付物 | 验收 |
|---|---|
| `ipp-client 3.5.1` + jmDNS 发现；手输 IP 兜底（本机固件 mDNS 名 `Lenovo07CDE6.local` 可用但别指望） | 能发现并选中 LJ2268W |
| **逐属性探测**（一次一个 `requested-attributes`，§1.3 硬约束） | 拿到 `document-format-supported`/`media-size-supported` 不返空 |
| 直连提交 `Print-Job(application/pdf, media=iso_a4_210x297mm)` | 与 `print_ipp.sh` 等价 |
| **提交后立即轮询** job 状态并当场落盘（历史回收快） | 能看到 processing→completed；事后查不到也不影响 UI |
| 本地任务历史（JSON）+ "纸出来了吗？"确认（FR-507） | 永不宣称"已打印成功" |
| 通道切换开关：系统打印 ⇄ IPP 直连 | 同一份拼版 PDF 两条通道都能走 |

**S5-P4 已交付（2026-12-06）**：D1–D5（自写 IPP/jmDNS）**作废** —— 系统打印服务本来就 IPP 直连 203.0.113.100，CUPS 不在路径，EXP-4 不必再做。
实际交付 = 手机端多选 PDF+照片（JPG `/DCTDecode` 原字节、PNG/WebP `/FlateDecode` 无损）+「发票」模板（up4/a4/across/trim=true、显式参数优先）+ 照片 dpi 提示（<200 dpi 只提示不阻断）+ 设备侧裁白边（200dpi 墨迹盒 + 2pt 安全带 + 退化退回整页）。
数字：`minScale 0.7158/0.7158/0.7224`（trim 后 3 版 A4 横、逐版 4 格）、混排 parity 431 字段 0 差异、`verify.sh S5-P4` 9/9 发射全绿、纸 3 张（交付样张，用户目视「打印出来了，正常」）。

**S6-P5 界面打磨（进行中）**：
- **S6-P5a 已交付（2026-12-05）**：应用图标（自适应 + monochrome 主题图标 + 5 档旧版回退），概念 A；`verify.sh S6-P5a` 4 发射全绿，0 纸。
- **S6-P5b 已交付（2026-12-05）**：token 三文件（light/dark 10 行/套、不启 dynamicColor）+ `Scaffold` 骨架（打印按钮进 `bottomBar`，D8 结构解）+ 卡片化 + `strings.xml` 四条契约文案；`verify.sh S6-P5b` 5 发射全绿，0 纸。
- **S6-P5c 已交付（2026-12-08）**：档位/页序 `SegmentedButton`、模板 `FilterChip`、纸名 9 项下拉、裁白边 `ListItem`+`Switch`、空态、内联提示、≥48dp；并补 edge-to-edge 三处 insets（底灰条/按钮贴底/标题压状态栏）。`verify.sh S6-P5c` **8 发射**全绿，0 纸。

### P5 打磨（按需，无排期）

分隔线/裁切标记、页码标注、对比度增强、版面模板库、更多纸张、~~8/16 页版~~（已移出）、~~装订边~~（已确认不需要）、
（若换支持双面的机器）双面矩阵——**双面明确不做**，当前机器 `sides-supported=one-sided`。

---

## 4. 风险清单

| 风险 | 影响 | 概率 | 缓解 |
|---|---|---|---|
| **系统打印把矢量栅格化** | 小字号发虚，N-up 卖点打折 | 中 | **EXP-1 尽早做**（一次打印即可判定）；成立则 P4 提前并升为 MVP 通道 |
| PdfBox-Android 停更（2.0.27.0 已 3 年） | 遇 bug 无人修 | 中 | 只依赖 2.0.x 稳定子集；`:pdfbox` 共享源码让问题在 Linux 侧先暴露；备选=自写最小 XObject 嵌入器（拼版输出结构简单，可行） |
| 大文档内存（手机 2–4 GB 可用） | OOM / ANR | 中 | 逐页流式处理、不整档常驻；预览只渲染需要的页；上限告警（如 >300 页分批） |
| 厂商 ROM 的打印对话框差异 | 选项名/行为不一致 | 中 | 参数全部由 App 决定，对话框只当"选打印机"用；直连模式绕开 |
| Android 16/17 **本地网络权限**收紧 | IPP/mDNS 被拦 | 中 | P4 前做 EXP-4；必要时引导用户授予本地网络权限，或退回系统通道 |
| 打印机谎报成功（已实测） | 用户以为打了其实没打 | 高（已确认存在） | UI 只说"已发送"+ 出纸确认；永不写"打印成功" |
| 共享源码两端 API 漂移 | 桌面过、手机挂 | 低 | CI 同时跑 `:cli` 测试与 `:app` 的 instrumentation 冒烟；共享面收窄到 §2 白名单类 |
| 没有可用手机/SDK 装不上 | P2 起不来 | 低 | P0/P1 完全不依赖 Android，可先做完；最坏情况用 `adb` 借一台 |
| ~~R6a~~ MagicOS 阉割系统打印服务 | ~~P2 主通道不通~~ | **已排除**（2026-12-03：有系统打印服务，且已能正常连本机打印） | 无需缓解 |
| **R6b** adb 安装被"仅充电/USB 安装"开关挡住 | 装不上 APK，误判为构建问题 | 中 | P2 前置检查清单里显式列出；失败时先查开关再查签名 |
| **R6c** 省电策略后台杀拼版任务 | 大文档拼到一半没结果 | 中 | 拼版放前台服务 + 通知进度；P2 用 100 页文档实测一次后台存活 |

---

### 4.1 试纸预算（用户明确要求：页数不多，别浪费纸）

| 阶段 | 真打预算上限 | 说明 |
|---|---|---|
| P0 | **0 张** | 纯规格，不打 |
| P1 引擎 | **3 张** | 2 页版 / 4 页版横 / 发票裁白边，各 1 张 |
| P2 Android | **5 张** | 首次出纸 1 张 + 预览一致性 2 张 + 回归 2 张 |
| P3 发票 | **5 张** | 合并 12 页→3 张，留 2 张余量 |
| P4 直连 | **3 张** | 状态轮询与参数各验一次 |
| **合计** | **≤ 16 张** | |

**省纸的三条硬纪律**（都是这次踩坑换来的）：

1. **渲图优先**：`pdftoppm` 能判定的（页序、方向、大小、空白格、内容丢失）**一律不打纸**——
   今天 job 5 那张空白纸，本来渲图就能发现，是我跳过了这一步
2. **闸门必过**：`print_ipp.sh` 的空白页拒绝 + `pdfinfo` 可解析检查，不许 `-f` 绕过（除非明确在测空白行为）
3. **一次打印验多件事**：样张要设计成"一张纸回答多个问题"（`probe.pdf`、`calib2.pdf` 都是这个思路）

内存/分批策略随之简化：用户明确"一个任务页数不多" → **不做分批、不做流式复杂度**，
按"整档读入、逐页拼版、单任务上限 200 页硬告警"实现即可（ponytail：先不写没有需求的那部分）。

---

## 5. 明确不做（防止范围膨胀）

账号 / 云同步 / 遥测 / 广告 / 内购 / Office 文档渲染（引导"先导出 PDF"）/ OFD（Q11 已确认用不到）/
双面打印 / PDF 编辑（改文字、删页以外的）/ 扫描 / 多打印机管理矩阵 / 后台批量队列 /
Web 前端 / 跨平台（iOS）/ 国际化（中文 UI 即可）/ 主题与动效。

---

## 6. 决策记录（ADR 摘要）

| # | 决策 | 备选 | 理由 |
|---|---|---|---|
| A1 | MVP 用系统 `PrintManager`，IPP 直连放 v0.2 | 一上来就直连 | 通道已验证可用，缺的只是版面；直连的收益（状态/参数）不阻塞 MVP |
| A2 | 引擎 = PdfBox-Android | iText(AGPL)、MuPDF(AGPL)、手写 | 许可证干净 + 能改结构 + 与桌面 PDFBox 同源（可 Linux 先验证） |
| A3 | 版面目标函数：方向保真 > 缩放最大化 | 纯缩放最大化 | 纯缩放会把 16:9 全转竖条，实测不可用 |
| A4 | 4/6 页版默认自动切横向纸 | 恒纵向 | 29.8% vs 42.7%——可读与不可读的差别 |
| A5 | 缩放默认封顶 100% | 允许填满格子 | 裁白边后曾放大到 240%，无意义且糊 |
| A6 | 裁白边按墨迹包围盒摆放，不做裁剪路径 | 加 clip | 包围盒外本就空白，省掉 clip 的复杂度 |
| A7 | **不做打印机标定** | FR-235 向导 | 实测缩放 1:1、0–15mm 均可印，没有要补偿的量（用户裁定"不用那么精确"） |
| A8 | 预览用框架 `PdfRenderer`，不用 `androidx.pdf` | androidx.pdf alpha | alpha API 会变；预览只需位图缩略图 |
| A9 | `:pdfbox` 共享源码 + `:cli` 桌面验证 | 只在 Android 上开发 | 把"算法对不对"和"手机能不能跑"两个问题解耦，前者在 Linux 上闭环 |
| A10 | 不引入 Hilt/Room/RxJava | 全家桶 | 单 Activity 两屏工具，手写足够；少一层依赖少一层坑 |

---

## 7. 需要用户回答的开放问题（影响 P0 起点）

| # | 问题 | 回答（2026-12-03） | 落到的决策 |
|---|---|---|---|
| 1 | 手机型号/Android 版本 | **荣耀 GT80 / Android 15 / MagicOS** | minSdk 定 **24**；**不写机型特化**，只加 3 条测试项（R6） |
| 2 | 现在装不装 SDK | 待答，**建议：P1 结束再装**（理由见 P2 前置） | P0/P1 完全不依赖 Android SDK |
| 3 | 一次最多拼多少页 | 档位 **1/2/4/6/9**（单张最多 9 页） | `NUp` 枚举收窄；8/16 移出；**新增 FR-225 等效字号提示（M）** |
| 4 | 贴票留不留装订/手写区 | **不留** | FR-213 → C（不做），不进 `LayoutSpec` |
| 5 | EXP-1 何时做 | **已做完**：手机打的与电脑控制组基本完全一样 | **A1 锁定**，直连留 v0.2（§1.3） |
| 6 | 一个任务通常多少页 | **"一般不会那么多"** | 不做分批/流式；单任务 200 页硬告警；**新增试纸预算**（§4.1） |

**仍然缺的一个数**（不阻塞 P0/P1）：

- ~~荣耀 GT80 的 Android 版本~~ → **Android 15**（已确认），EXP-4 按 Android 15 的本地网络权限行为验证
- **一个任务通常多少页**（不是每页张数）：12 张发票 = 12 页，一学期讲义可能 60–200 页。
  内存/分批策略按此定；当前按 **≤200 页/任务** 设计（逐页处理、不整档常驻、预览只渲需要的页）

---

## 8. 立即可执行的下一步（等一句"开干"）

```bash
# P0，约 4–6h，全程不需要 Android SDK
sudo pacman -S --needed jdk21-openjdk gradle
cd /home/colin/workspace/printer-android
gradle init --type basic --dsl kotlin          # 骨架 + :core / :cli 模块
python3 tools/nup.py --help                    # 先加 --golden 导出 JSON 基准
# 然后：docs/layout-spec.md（把 §2.2 七条不变式展开成可实现规格）
```

## 9. EXP-1 的具体做法（已经准备好了，只差你 3 分钟）

`/tmp/probe.pdf`（1 页 A4，全矢量）已生成，**控制组 A 已从电脑直连 IPP 打出（job-id 11）**。
页面上有：12→4pt 递减字号、0.25/0.5/1/2pt 发丝线、0.3pt 45° 排线、1/1…1/8 线对每毫米标尺。

1. 把它传到手机：`cd /tmp && python3 -m http.server 8000`，手机浏览器开 `http://203.0.113.120:8000/probe.pdf` 下载
   （或微信文件传输助手发给自己）
2. 用手机上的 **PDF 阅读器**（WPS / 系统自带阅读器 / Adobe 都行）打开 → 打印 → 选 LJ2268W → 1 页
3. 两张纸并排，只看两处：**5pt 和 4pt 那两行字**、**0.25pt 和 0.5pt 那两条线**

判读：

| 手机那张 | 结论 | 架构影响 |
|---|---|---|
| 和电脑那张一样锐 | 系统通道保矢量 | A1 不变：MVP 走 `PrintManager`，IPP 直连留在 v0.2 |
| 字发灰/有线状网点/摩尔纹，或细线断裂 | 系统通道**栅格化** | **A1 反转**：IPP 直连提前成为 MVP 主通道，P2/P4 合并 |
| 打不出来 / 列表里根本没有这台打印机 | MagicOS 无系统打印服务（R6a） | 同上，且 P4 变成 P2 的前置 |

顺带这一张纸还能白捡两个信息：手机通道有没有偷偷再缩一遍（对比两张纸的版面位置）、
以及荣耀的打印对话框长什么样（P2 UI 要给它留什么位置）。
