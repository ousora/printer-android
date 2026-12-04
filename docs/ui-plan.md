# 图标 + 界面改版计划（UI plan）

版本：v1.0（2026-12-05）｜**来源更正**：本文件由 subagent 在工作间隙起草、原头部误写「宿主起草」；
宿主未逐条审阅，内容按「提案」对待，未经批准不排期、不实施。
上游：`docs/requirements.md` §15（UI 验收口径）、`docs/briefs/S3-P2b.md` D8（布局可达性是判据）、
`docs/workflow.md`（sprint 协议）、`docs/backlog.md` Epic C

> 目标一句话：**给 app 一个自己的脸（图标），把「一列硬邦邦的按钮」变成一张能一眼看懂的参数卡 + 常驻打印按钮**，
> 且不动引擎、不动判据、不动 device 侧自检链路。

---

## 0. 现状（实测，2026-12-05）

| 项 | 现状 | 证据 |
|---|---|---|
| 图标 | **没有**。`AndroidManifest.xml` 的 `<application>` 既无 `android:icon` 也无 `android:roundIcon`，`res/` 下只有 `values/themes.xml`（无 mipmap/drawable）⇒ 桌面上是系统默认绿机器人 | `app/src/main/AndroidManifest.xml`、`find app/src/main/res` |
| 主题 | `@style/Theme.NetworkPrint` = `Theme.Material.Light.NoActionBar`，没有颜色/字体定义；Compose 侧直接 `MaterialTheme { }` = M3 默认紫 | `res/values/themes.xml:4`、`MainActivity.kt:68` |
| 布局 | 单个可滚 `Column`，16dp padding，8dp 间距，所有选项都是「实心 Button = 选中 / OutlinedButton = 未选中」；9 个纸名平铺、档位与页序平铺、边距是裸 `OutlinedTextField`、「打印」按钮在滚动区最末尾 | `MainActivity.kt:196-425` |
| 已被判据绑住的点 | ① 打印按钮文案 `打印（系统打印服务）`（D8 用 `uiautomator dump` 抓原文）；② 预览限高 360dp（D8：不顶走按钮）；③ `--es debug-input` 直进「有结果」态；④ 自检广播 `SelfTestReceiver` 与 `S3a/resolved.json` | `MainActivity.kt:71-92`、`docs/decisions.md` S3-P2b D8/D9 |

所以这不只是"美化"，**默认图标就等于 app 没有品牌**，而现在的参数面板在 1080×2400 上要滚两屏多。

---

## 1. 不做（out of scope）

- 不引入导航库/DI/图片加载库（`androidx.navigation`、Hilt、Coil 一律不加）。仍是**单 Activity + 一个 Composable 文件拆几个私有 Composable**。
- 不改引擎、不改 `:core`/`:cli`/`:pdfbox`、不改 plan.json 形状、不碰 `docs/paper-budget.md` 口径。
- 不加设置页、历史页、主题切换开关（系统深色自动跟随即可）。
- 不自造字体文件（CJK 字体动辄几 MB，且许可证要单独核）——用系统字族 + M3 字号/字重调整。
- 不动 `app_no_geometry` 守的任何东西（见 §5 红线）。

---

## 2. 图标方案

### 2.1 概念（三选一，建议 A）

| # | 描述 | 为什么 | 风险 |
|---|---|---|---|
| **A（建议）** | **纸张 + 2×2 分成四格**：近白圆角纸面，四块墨色圆角方块，其中**左下块换成强调色**（=「多页压成一版」的可视化；强调色块同时是记忆点） | 与产品「N-up 拼版」是一一对应，缩小到 48dp 仍可辨；单色图层天然成立（四个方块同一墨色即可） | 四块等大略"像计算器"，靠圆角与间距拉开 |
| B | 单张纸 + 右下折角 + 一道强调色横线 | 更"文档"，但缩小后折角消失，只剩白纸 | 白纸在白底桌面上容易糊 |
| C | 抽象 N 字形（两条竖 + 一道斜杠） | 最极简，品牌感强 | 与"N-up"关联要靠解释；单色层好看但易与字体图标混淆 |

**A 的构成（数字即契约，供矢量重画时对齐）**：108×108dp 画布（自适应图标标准），
安全区 72dp 居中；四块 = 20×20dp、圆角 5dp、间距 6dp（2×2 整体 46×46dp，居中）；
纸面 = 背景图层（纯色，不是图形），安全区外由系统裁切；强调色块只在四块中的一块。

### 2.2 交付物（三层，缺一层就会在某个 Android 版本上掉回默认图标）

| 层 | 文件 | 说明 |
|---|---|---|
| 自适应（API 26+，本机是 API 35） | `res/mipmap-anydpi-v26/ic_launcher.xml` + `ic_launcher_round.xml` → `<adaptive-icon>` 的 `foreground` 指 `drawable/ic_launcher_foreground.xml`、`background` 指 `@color/ic_launcher_background`、**`monochrome` 指 `drawable/ic_launcher_monochrome.xml`** | `monochrome` 是 API 33+ 主题图标的开关；不写就永远是彩色图标，与"现代简约"的系统级主题化不兼容 |
| 矢量前景 | `drawable/ic_launcher_foreground.xml`（108dp viewport，图形按 §2.1 居中） | 纯 `<vector>`，**不用位图**：任何 dpi 都不糊，APK 也小 |
| 旧版（API 24–25，minSdk=24 必须给） | `res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher.png`（48/72/96/144/192 px）+ 同名 `_round.png` | AGP 不会为 `mipmap-anydpi-v26` 生成回退图，缺了 API 24/25 设备上装完没有图标 |

**唯一矢量源 + 生成脚本**（保证以后改形状只改一处）：`tools/icon/ic_launcher_foreground.svg`、
`tools/icon/ic_launcher_monochrome.svg` → `tools/gen-icon.sh` 用 `rsvg-convert`（本机 2.63.4 已有）
渲出 5 档 PNG（圆形版由脚本加圆遮罩），并可选渲一张 `tmp/icon-preview-512.png` 供人眼核。

**manifest 增两行**：`android:icon="@mipmap/ic_launcher"`、`android:roundIcon="@mipmap/ic_launcher_round"`。

### 2.3 配色（与界面同一套 token，见 §3.1）

纸面 `#FBFAF8`（浅）/ `#131413`（深）→ 用 `values/colors.xml` + `values-night/colors.xml` 两份给背景色，
四块墨色 `#1F2422`/`#E8E6E1`，强调块 `#2F6B62`/`#8FBFB4`。**`<adaptive-icon>` 的 background 必须是颜色/纯色图层**，
换 token 时图标与界面一起变，不会出现"图标是紫色、界面是绿色"。

---

## 3. 界面改版

### 3.1 设计 token（`ui/theme/`，三个新文件）

`Color.kt` / `Type.kt` / `Theme.kt`，「纸 + 墨 + 一个强调色」，深色跟随系统：

| token | Light | Dark | 用在哪 |
|---|---|---|---|
| `primary` | `#2F6B62` | `#8FBFB4` | 选中态、主按钮、强调 |
| `onPrimary` | `#FFFFFF` | `#10312C` | 主按钮文字 |
| `primaryContainer` | `#CFE5DF` | `#23433C` | 选中 chip/segment 底 |
| `background` | `#FBFAF8` | `#131413` | 页面底（= 图标的纸面，同一 token） |
| `surface` | `#FFFFFF` | `#1B1C1B` | 卡片 |
| `surfaceVariant` | `#EFECE7` | `#2A2B2A` | 分组底、未选中控件 |
| `onSurface` | `#1C1B1A` | `#E8E6E1` | 正文 |
| `onSurfaceVariant` | `#5D5A57` | `#B9B5AE` | 说明文字 |
| `outline` | `#D6D1C9` | `#4A4A47` | 边框/描边 |
| `error` | `#B3261E` | `#F2B8B5` | 失败文案（原 `colorScheme.error` 语义不变） |

`Theme.kt`：`MaterialTheme(colorScheme = …, typography = …, content)`，**关掉 dynamicColor**（品牌一致性 >
跟随壁纸，等用户要再开）。Typography 只覆写 5 个角色：`titleLarge` 22sp/SemiBold、`titleMedium` 16sp/Medium、
`bodyMedium` 14sp、`bodySmall` 12sp、`labelLarge` 13sp（其余用 M3 默认，别整表重写）。

`themes.xml` 补 `android:windowBackground` = 上面的 background（避免 Compose 首帧前的一闪白/闪黑），
`Theme.NetworkPrint` 的 parent **不动**（仍不用 AppCompat），只加 `windowBackground` + `statusBar`/`navigationBar` 色。

### 3.2 结构（当前 → 改版，一屏内完成主流程）

```
Scaffold
├─ TopAppBar    "NetworkPrint" + 副标题「PDF / 照片 → N-up 拼版」        ← 目前是一个 titleMedium 长句
├─ LazyColumn
│   ① 文件卡   选文件按钮（主操作）+ 已选文件列表（每行一个文件名，可长按移除=以后）+ 一行格式说明（默认收起成 bodySmall）
│   ② 版式卡   档位 SegmentedButton(1/2/4/6/9) · 「发票」FilterChip · 页序 SegmentedButton(→↓ / ↓→)
│   ③ 纸张行   下拉（ExposedDropdownMenu）9 个纸名，右侧边距输入（后缀 "mm"）—— 9 个纸名不再平铺
│   ④ 裁白边行 ListItem：标题 + 一行说明 + 尾部 Switch（说明从原来整段 TRIM_HINT_TEXT 折叠成两行）
│   ⑤ 结果卡   「3 版 · 每版 2×2 格 · 正文 24pt → 约 12.0pt」+ 产物路径（bodySmall，可长按复制=以后）+ warning 用 surfaceVariant 底的内联条
│   ⑥ 预览卡   缩略图（heightIn(max=360.dp)，点击看大图=以后）+ 照片 dpi 提示
└─ bottomBar   仅当有结果：整宽主按钮「打印（系统打印服务）」+ 一行状态（printNote）
```

改版要点：

1. **打印按钮离开滚动区**（`Scaffold.bottomBar`）—— D8 的原始问题（按钮在屏幕外）从「靠滚到底」变成「结构上够得到」；
   预览限高 360dp 保留作为双保险。主流程 = 选文件 → 选 4 页版 → 点打印，仍然三次手点。
2. **选中态用 segmented/chip，不用实心/空心 Button 硬编码**；`SingleChoiceSegmentedButtonRow` 直接给 `selected` 参数，
   去掉 `if (selected) Button(onClick={}) else OutlinedButton` 这种"空 onClick 假装选中"的写法。
3. **信息分层**：参数（要改的）在上，结果（要看的）在下，诊断（产物路径/warning/dpi 提示）折进 bodySmall，
   不再和参数同权重并排——现在 12 档说明文字与参数是同一字号，视觉上噪音很大。
4. **空态**：未选文件时只留文件卡 + 一句「选一个 PDF 或照片，这里会出现参数与预览」，不再显示整屏参数。
5. **提示不再裸 Text**：`state.notice`（选文件失败）与 `printNote` 用内联 error/普通条，字不丢、可被 uiautomator 读到。
6. **无障碍**：所有可点控件 ≥48dp、`contentDescription` 给预览图与图标按钮、字号放大 1.3× 不截断（用 `maxLines` 而不写死高度）。

### 3.3 交互/行为的"必须保持"

| 行为 | 保持方式 |
|---|---|
| 参数改动 → 120ms 防抖 → 重算 → 渲预览 | `LaunchedEffect(inputs, state.params)` 段**原样搬**，只换外层容器 |
| 预览渲的是 `out.pdf` 第一页；打印送同一份字节 | `AppPreview` / `AppPrint` 调用点不动 |
| `--es debug-input` 直进有结果态 | `debugInputPaths()` / `seedDebugInputs()` 原样保留（release 不生效） |
| 自检广播 `SelfTestReceiver` + `S3a/resolved.json` | 完全不动（`device_preset_button` 读的是它写出的文件，不是 UI） |
| 判据文案 | 下面 4 条字符串**逐字不动**：`打印（系统打印服务）`、`选文件`、`发票（up=4 · A4 · →↓）`、`预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）` |

---

## 4. sprint 切分（0 张纸）

| Sprint | 内容 | 估时 | 演示 |
|---|---|---|---|
| **S6-P5a 图标** | §2 全部（SVG 源 + gen-icon.sh + 5 档 PNG + anydpi-v26 三件套 + manifest 两行 + colors） | 1.5–2 h | 桌面/最近任务/设置里都是新图标；主题图标（API 33+）切换后仍是它 |

doD：§6 判据 `ui_icon_set` 绿 + 人眼核 512px 预览（`read` 图片一次，确认四块不糊、安全区内）。

| Sprint | 内容 | 估时 | 演示 |
|---|---|---|---|
| **S6-P5b 主题 + 骨架** | `ui/theme/*` 三件 + `Scaffold`/`TopAppBar`/`bottomBar` + 文件卡与结果卡搬进卡片 + 文案字符串抽 `strings.xml`（值逐字不变） | 3–4 h | 深/浅色下都能一眼看清"选了什么、算出了什么、下一步点哪" |
| **S6-P5c 控件重排** | 档位/页序 SegmentedButton、纸名下拉、裁白边 ListItem、空态、内联提示条、无障碍与 1.3× 字号 | 2–3 h | 主流程三次手点在 6.1" 以下机型仍一屏内够得到 |

三段的 DoD 都用同一组判据（§6），且每段结束跑一次 `tools/verify.sh S3-P2a`（不许把上游判据弄红）。

---

## 5. 红线（改了就等于绕门禁）

1. **`app_no_geometry`**（`tools/verify.sh:4835`）扫 `app/src/main/kotlin/**/*.kt` 的禁词：不许出现
   `72.0` / `25.4` / `MM` / 纸尺寸字面量 `595|841|842|612|792|1008|720` / `Math.` / `cols|rows` 的乘除 /
   自己声明 `scale|cellW|cellH|...`。**UI 侧只读 plan 的 `cols/rows` 显示，不许算**；
   写 dp/sp 常量没问题（`360.dp`、`16.dp`），但**别写 `612.dp` 之类的"看着像纸尺寸"的魔数**——判据按词边界匹配，撞上就是红。
2. **`MaterialTheme { }` 换自定义主题后**，`device_image_passthrough` / `device_mixed_parity` 等设备腿仍要求
   `S3a/resolved.json`/plan.json 字节口径不变 ⇒ 参数面板重排**不许改 `PrintParams` 的值语义**。
3. **不许新增依赖**（`libs.versions.toml` 与 `app/build.gradle.kts` 的 dependencies 块 diff 为空，除非宿主单独裁定）。
   Compose 版本被 AGP 8.13.2 锁死在 BOM 2026.06.01 —— 想用新组件先查它在这个 BOM 里存不存在
   （`SingleChoiceSegmentedButtonRow` / `ExposedDropdownMenuBox` 在 material3 1.4.0 内有；`PullToRefresh` 之类不稳的先不用）。
4. **不加第二个 Activity**、不动 `AndroidManifest.xml` 除 `icon`/`roundIcon` 两行以外的内容。

---

## 6. 机械验证（新增判据，进 `tools/verify.sh` 的 S6 分支）

| # | 判据 | 判法 |
|---|---|---|
| 1 | `ui_icon_set` | 文件齐全：`mipmap-anydpi-v26/ic_launcher{,_round}.xml`、三份 drawable（foreground/monochrome）、5 档 PNG ×2；PNG 尺寸逐档 == 48/72/96/144/192（python 读 IHDR，不猜）；`anydpi-v26` 两份 XML 都含 `monochrome`；manifest 含 `android:icon="@mipmap/ic_launcher"` 且 `roundIcon` |
| 2 | `ui_apk_icon` | `./gradlew :app:assembleDebug` rc=0 后 `unzip -l` 里能看到 5 档 mipmap 且 `aapt2 dump badging` 的 `application-icon-*` 指向 `ic_launcher`（不是空） |
| 3 | `ui_theme_wired` | `MainActivity.kt` 里 `MaterialTheme(` 的参数含 `colorScheme`（不是裸 `MaterialTheme { }`）；`ui/theme/Color.kt` 同时给 light/dark 两套（文本断言 `darkColorScheme` + `lightColorScheme`） |
| 4 | `ui_critical_strings` | §3.3 那 4 条字符串在 `app/src/main/**` 内存在（逐字，允许搬去 `strings.xml`）；`debug-input` 与 `SelfTestReceiver` 的引用仍在 |
| 5 | `app_no_geometry`（既有） | 保持绿，0 新增命中 |
| 6 | 人眼证据（非判据） | `adb exec-out screencap -p > tmp/ui-after/{home,result,dark}.png` + 512px 图标预览；报告里给路径，宿主看图签字 |

跳过 ≠ 通过：判据 2 在没装机/没 SDK 时记 **红**（写"缺设备/SDK"），不许 silently skip —— 与本项目 `verify.sh` 既有口径一致。

---

## 7. 风险

| 风险 | 影响 | 处置 |
|---|---|---|
| `monochrome` 层忘写 | Android 13+ 主题图标失效，看着"不够现代" | 判据 1 断言两份 XML 都有 `monochrome` |
| 旧版 PNG 漏档 | API 24/25 设备装完无图标 | 判据 1 逐档断言尺寸 |
| SegmentedButton 在 material3 1.4.0 的签名 | 编译红 | clarify 阶段先 `rg` 本地 AAR/文档确认；不确定就退回 `FilterChip` 行（视觉差别可接受） |
| 深色模式下强调块对比不足 | 图标在深色壁纸下糊 | token 表已给 dark 变体；人眼核对 512px 深浅两张 |
| 布局改造把"打印"按钮藏起来（D8 复发） | 主流程跑不通 | 按钮进 `bottomBar`（结构保证），判据 6 的 result 截图必须能看到按钮 |
| 抽 `strings.xml` 时手抖改了文案 | 判据 4 红 / 用户认不出按钮 | 判据 4 逐字断言，值不许"优化" |

---

## 8. owned files（S6 三段共用；其余只读）

```
app/src/main/res/values/colors.xml                      （新）
app/src/main/res/values-night/colors.xml                （新）
app/src/main/res/values/strings.xml                     （新，仅搬字符串）
app/src/main/res/values/themes.xml                      （加 windowBackground）
app/src/main/res/drawable/ic_launcher_foreground.xml     （新）
app/src/main/res/drawable/ic_launcher_monochrome.xml     （新）
app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml       （新）
app/src/main/res/mipmap-anydpi-v26/ic_launcher_round.xml （新）
app/src/main/res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher{,_round}.png（新，生成产物入库）
app/src/main/kotlin/com/networkprint/app/ui/theme/*.kt   （新，3 个文件）
app/src/main/kotlin/com/networkprint/app/MainActivity.kt （只改 UI 层；UiState/引擎调用/自检入口语义不动）
app/src/main/AndroidManifest.xml                        （只加 icon/roundIcon 两行）
tools/icon/*.svg、tools/gen-icon.sh                      （新）
tools/verify.sh                                        （新增 S6 分支，不改既有判据）
```

`app/src/main/kotlin/com/networkprint/app/pdf/**`、`PrintParams.kt`、`SelfTestReceiver.kt`、`:core`、`:cli`、`:pdfbox` 一律只读。

---

## 9. 预算与回滚

- **纸张 0 张**：本轮全部是屏幕/APK 侧，不送打（`docs/paper-budget.md` 不动）。
- 回滚单位 = 一个 sprint：三段各自一次 commit；图标是全新增文件，回滚只需撤 manifest 两行。
- 需要用户过目的只有三件事：图标概念（§2.1 A/B/C）、配色（§3.1）、主流程是否仍是"三次手点"。
