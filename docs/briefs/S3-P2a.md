# S3-P2a brief —— `:app` 骨架 + 手机上跑通引擎（0 纸）

> 前情：S2 收尾（引擎 19/19、对拍 12/12 0 差异、3 张纸用户目视通过）。
> 本段只做"**同一份引擎在手机上跑出与 Linux 逐字段一致的结果**"，**不打印**。
> 真打（含用户点按打印对话框）归 S3-P2b，纸额度 ≤5 留给那一段。

## 0. 预授权（写死）

- **纸张：0 张。** 本段不许连打印机（含 `203.0.113.100`）。
- **设备**：`adb connect 203.0.113.110:38813`（AGT-AN00 / Android 15 / API 35 / arm64）。
  **连接端口会变**：若 `adb devices` 显示 offline/空，先 `adb disconnect` 再重新探测端口（30000–50000），
  或让宿主要配对码重新 `adb pair`——**端口变了不是失败**，报告里记明。
- **可跑**：`./gradlew`（含从 mavenCentral/google 下依赖）、`adb`（install/uninstall/shell/pull/logcat/push）、
  `java`、`python3`、`bash tools/samples/build.sh`、`timeout`。
- **可改**：§4 owned files。`docs/**` 只读；报告写 `tmp/reports/S3-P2a.<stage>.md`。
- **要 `contact_supervisor`**：AGP/Gradle/Kotlin 版本必须升级才能推进、设备不可用超过 3 次尝试、
  需要新增不可审计的仓库、任何"改引擎算法才能让手机端对上"的念头。
- **输出纪律**：报告 ≤120 行；终态回复只给结论 + 指针 + 条数。

## 1. 目标（可演示的增量）

```
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.networkprint.app/.MainActivity
adb shell am broadcast -a com.networkprint.app.DEBUG_SELFTEST --es input /sdcard/Download/a4doc.pdf
adb pull /sdcard/Android/data/com.networkprint.app/files/S3a/plan.json tmp/S3a/device-plan.json
```
`tmp/S3a/device-plan.json` 与 Linux 侧 `nupcli --plan-json` 的 **placements/ctm/scale 逐字段一致（1e-6）**，
且手机上产出的拼版 PDF 页数/MediaBox 自洽。**同一份 `:core` / `:pdfbox` 源码，两个平台，同一个答案。**

## 2. 范围（in scope）

| # | 内容 |
|---|---|
| D-1 | **`:app` 模块**：Compose 单 Activity，两个状态（未选文件 / 已选文件），`settings.gradle.kts` 加 `include(":app")`；`google()` 仓库**只加在 settings 的 `dependencyResolutionManagement`**（唯一仓库声明处） |
| D-2 | **引擎上手机**：`:app` 依赖 `:core` + `:pdfbox`（`implementation`），PDFBox 用 **`pdfbox-android`（TomRoush）** 或桌面 `pdfbox 2.0.31` 二者之一，**recon 必须先实测哪个能在设备上跑通**（这就是本段第一件要验的事，不许靠猜） |
| D-3 | **自检入口（调试用，不算产品功能）**：`DEBUG_SELFTEST` 广播 → 在 IO 线程读 PDF → `plan()` → `impose()` 写到 app 外部文件目录 `files/S3a/`（`out.pdf` + `plan.json`），广播结果用 `setResultData` 回 rc；`--plan-json` 的 schema 与 `:cli` 同构 |
| D-4 | **UI 最小面**：选文件（SAF 或 `Intent.ACTION_VIEW`）、档位 1/2/4/6/9、页序、边距、裁白边、纸张、**等效字号提示**（FR-225，`plan.equivalentFontSize()`）；不做预览渲染（那是 P2b/S4），但参数改动要立刻重算并显示"几版/每版几格/等效字号" |
| D-5 | **失败路径人话提示**：文件被删/加密/损坏 → 页内文案，不崩、不静默（`LayoutFailure` 的 code 映射成中文） |

## 3. 不改什么（out of scope）

- **不打印**（`PrintManager`/`PrintDocumentAdapter` 归 S3-P2b）；
- 不动 `:core` 的几何与 19 条基准、不动 `:pdfbox` 的 loader/imposer 行为（发现必须改 → `contact_supervisor`）；
- 不加预览渲染、不加打印属性（Border/Label/双面）、不做多文件合并 UI（引擎支持，UI 留后）；
- 不为了让 gate 变绿放宽任何期望；不动 `tools/verify.sh` 的 S1-P0/S2-P0/S2-P1a/S2-P1b/S2-P1c 五个分支；
- 不引入 Compose 之外的 UI 框架、不引第三方打印库。

## 4. owned files

```
app/**                          （新模块；含 app/src/main/kotlin/com/networkprint/app/pdf/ 镜像实现）
gradle.properties               （只加两行：android.useAndroidX=true / org.gradle.jvmargs=-Xmx3072m -XX:MaxMetaspaceSize=768m）
settings.gradle.kts             （只加 include(":app") + google() 仓库）
gradle/libs.versions.toml       （加 AGP / compose / pdfbox-android / androidx 版本，单源）
build.gradle.kts（根，如无则新建）  （只放 plugins { ... apply false }）
tools/verify.sh                 （只加 S3-P2a 分支）
```

## 5. 证据锚点

- `docs/implementation-plan.md §1.1`（JDK/Gradle/AGP/Compose 版本表）、`§2`（模块划分）、`§3 P2`（6 条交付物的原文）；
- `docs/layout-spec.md §7.1`（WARN/THROW）、`§11`（不变式）；
- `:cli` 的 `--plan-json` 输出格式：`cli/src/main/kotlin/com/networkprint/cli/PlanJson.kt`；
- `tmp/S2-P1c/S1.json`（一份已对过的 plan-json，当 schema 参照）；
- 设备：`adb -s 203.0.113.110:38813 shell getprop ro.build.version.sdk`（=35）、`adb install -r`、`adb logcat -d -s NetworkPrint:*`。

## 6. 机械验证（`tools/verify.sh S3-P2a`）

7 条，名字进 `EXPECTED_S3P2A`；**设备不可用 = 红**（不记 skipped，本分支禁用 `add_skipped`）。

| # | 名称 | 判据 |
|---|---|---|
| 1 | `s2p1c_gate` | 子进程 `tools/verify.sh S2-P1c` 6/6（红只记本条） |
| 2 | `app_builds` | `./gradlew :app:assembleDebug --rerun-tasks` rc=0，且日志有 `> Task :app:assembleDebug` 非 UP-TO-DATE；APK 在 `app/build/outputs/apk/debug/app-debug.apk` 且 `aapt2 dump badging` 能读出 package/launchable-activity |
| 3 | `device_online` | `adb devices` 里有 `203.0.113.110:38813` 且 state=device；`getprop ro.product.model` == `AGT-AN00`；SDK==35；否则红并给原始行 |
| 4 | `app_installs` | `adb install -r` rc=0；`pm list packages` 含包名；`am force-stop` 后 `am start` 回 `Starting:` 且 3 s 内 `dumpsys activity activities` 有该包 |
| 5 | `ondevice_plan_matches` | 自检广播跑完后 `adb pull` 的 `plan.json`：`sheets[].placements[]` 的 `{slot,scale,ctm,rect,fitsInCell,docIndex,pageIndex}` 与 Linux 侧 `nupcli --plan-json`（同一输入同一参数）**逐字段 1e-6**；`minScale`/`landscape` 也必须等 |
| 6 | `ondevice_pdf_valid` | `adb pull` 的 `out.pdf`：页数=1、MediaBox=plan 的 w/h（1e-3）、Form XObject 无 `/Matrix`、`/BBox`=源页 MediaBox（沿用 S2-P1b 判据 6 的三条，pypdf 读） |
| 7 | `gate_contract` | `EXPECTED_S3P2A` 恰 7 名且与发射集合相等；`skipped` 在本分支算红 |

### 6.1 注入格（先 commit → `cp` 备份 → 改 → 跑 → 记红集合原文 → `cp` 还原 + `cmp` → `git status` 空；禁 `git checkout/reset/stash`）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | `:app` 里把 `up` 写死 4（忽略 UI 参数） | `{ondevice_plan_matches}` |
| b | `:app` 的 `impose()` 调用改成 `PdfBoxImposer.impose(src, plan, out)` 后再写一个 `/Rotate 90` 到页 | `{ondevice_pdf_valid}` |
| c | `device_online` 的端口常量改错（模拟"端口变了"） | `{device_online, app_installs, ondevice_*}`（证明不是静默跳过） |
| d | 删 `EXPECTED_S3P2A` 一个名字 | `{gate_contract}` |

## 7. 宿主裁定（已定）

- **H1 先验 PDFBox 在设备上的可行性**（D-2）：`pdfbox-android` vs 桌面 `pdfbox 2.0.31` 二选一由 recon 实测决定——
  判据是"设备上 `PDDocument.load` + `LayerUtility.importPageAsForm` 能跑通且输出与 Linux 一致"，
  不是"能编译"。选桌面版就必须解释 BouncyCastle/AWT 依赖怎么避开。
- **H2 `DEBUG_SELFTEST` 是**调试入口**，不是产品功能**：它只 `adb` 可达（`exported=false` + 只接受 debug 包内广播），
  release 构建里必须消失（`if (BuildConfig.DEBUG)`）。
- **H3 SDK 已装好**：`platforms;android-37.1` + `build-tools;37.0.0`（`~/android-sdk`，`local.properties` 已写）。
  `compileSdk` 用 37.1；`minSdk` 按 plan §1.1 的 24；`targetSdk` 跟 plan（36）。
- **H4 AGP/Gradle 版本冲突由 recon 实测解决**：若 AGP 9.x 强制 Gradle 9，**先 `contact_supervisor`**（升 wrapper 会连带 `gradle_skeleton` 判据），不许悄悄升。
- **H5 设备端口会变**：`S3A_DEVICE` 环境变量可覆盖默认端口；报告里写实际用的端口。
- **H6 等效字号必须可见**（FR-225 是用户唯一决策依据）：参数面板改任一档位，提示行必须跟着变。

## 8. 硬验收（缺一格即未完成）

1. `tools/verify.sh S3-P2a` rc=0、7 条全绿；`S2-P1c` 6/6、`S2-P1b` 12/12、`S2-P1a` 12/12、`S2-P0` 22/22、`S1-P0` 24/24。
2. 四格注入的红集合原文（`tmp/S3-P2a.inj/`）与期望逐格对照。
3. 设备端 `plan.json` 与 Linux 端的差异表（空表要写"0 差异"）；`adb pull` 的 `out.pdf` 的 pypdf 摘要。
4. `aapt2 dump badging` 的 package/launchable-activity 原文；`pm list packages | grep networkprint`。
5. `git status` 空；`git diff --stat` 每个文件都在 §4 内。
6. 报告写清"设备上跑的是哪一份 PDFBox、为什么"（H1）。

## 9. 报告要求

`tmp/reports/S3-P2a.<stage>.md` ≤120 行：`§1 模块与依赖选择（含 H1 的实测依据）`、`§2 gate 7 条证据`、
`§3 四格注入`、`§4 设备端与 Linux 端差异表`、`§5 与 brief 的偏离`、`§6 未做项（打印/预览归 P2b）`。