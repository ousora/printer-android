# S6-P5a brief —— 应用图标（自适应 + 单色 + 旧版回退，`0` 纸）

> 上游：`docs/ui-plan.md` §2（提案，宿主 2026-12-05 批准按 **概念 A** 实施）、`docs/requirements.md` §15。
> 现状实测：`AndroidManifest.xml` 既无 `android:icon` 也无 `roundIcon`，`res/` 下无 mipmap/drawable
> ⇒ 桌面/最近任务里是**系统默认绿机器人**。

## 0. 预授权

- **纸：0 张**（纯屏幕/资源）。
- 可跑：`./gradlew :app:assembleDebug`、`rsvg-convert`（本机 2.63.4）、`python3`、`adb`、`timeout`。
- 要 `contact_supervisor`：要改 `libs.versions.toml`/依赖、要动 manifest 除 `icon`/`roundIcon` 以外任何行、要改判据期望。
- 纪律：报告 ≤60 行；每条命令带 `timeout`；**禁 `sleep` 轮询**；先跑完再写报告。

## 1. 概念（A，已定）

108×108dp 画布的自适应图标：**近白纸面 + 2×2 四块墨色圆角方块，左下块用强调色**（=「多页压成一版」）。
四块 20×20dp、圆角 5dp、间距 6dp，2×2 整体 46×46dp 居中；图形全部落在 72dp 安全区内。

## 2. 交付物（三层，缺一层就会在某个 Android 版本掉回默认图标）

| 层 | 文件 |
|---|---|
| 自适应（API 26+） | `res/mipmap-anydpi-v26/ic_launcher.xml`、`ic_launcher_round.xml`：`<adaptive-icon>` 的 `foreground`→`@drawable/ic_launcher_foreground`、`background`→`@color/ic_launcher_background`、**`monochrome`→`@drawable/ic_launcher_monochrome`**（API 33+ 主题图标） |
| 矢量源 | `res/drawable/ic_launcher_foreground.xml`、`ic_launcher_monochrome.xml`（纯 `<vector>`，**不用位图**） |
| 旧版回退（minSdk=24 必须有） | `res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher.png` + `_round.png`，尺寸 **48/72/96/144/192**（圆版由脚本加遮罩渲） |
| 颜色 | `res/values/colors.xml` + `values-night/colors.xml`：`ic_launcher_background`（浅 `#FBFAF8` / 深 `#131413`） |
| manifest | 只加两行：`android:icon="@mipmap/ic_launcher"`、`android:roundIcon="@mipmap/ic_launcher_round"` |
| 生成脚本（唯一矢量源） | `tools/icon/ic_launcher_foreground.svg`、`tools/icon/ic_launcher_monochrome.svg`、`tools/gen-icon.sh`（rsvg-convert 渲 5 档 + 圆版 + `tmp/icon-preview-512.png`） |

PNG 是**生成产物，入库**（AGP 不会为 `mipmap-anydpi-v26` 生成 API 24/25 的回退图）。

## 3. 不改什么

- 不动 `MainActivity.kt` 的 UI 结构与任何行为（那是 P5b/P5c）；
- 不动 `PrintParams.kt`、`SelfTestReceiver.kt`、`app/.../pdf/**`、`:core`/`:cli`/`:pdfbox`；
- 不加依赖、不动 `themes.xml` 的 parent（可加 `windowBackground`，也可留到 P5b）；
- 不碰 `tools/verify.sh` 的既有分支。

## 4. 机械验证（新增 `tools/verify.sh S6-P5a` 分支）

**3 名 + `gate_contract` = 4 发射**，零 `add_skipped`。

| # | 名称 | 判据 |
|---|---|---|
| 1 | `ui_icon_set` | ① 上表全部文件存在；② 5 档 PNG **逐档读 IHDR 断言 48/72/96/144/192**（不猜，`struct.unpack` 读，`_round` 同样）；③ 两份 `anydpi-v26` XML 都含 `monochrome`；④ 两份 XML 的 `foreground/background/monochrome` 指向的资源文件真实存在；⑤ manifest 含 `android:icon="@mipmap/ic_launcher"` 与 `android:roundIcon="@mipmap/ic_launcher_round"` |
| 2 | `ui_apk_icon` | `./gradlew :app:assembleDebug` rc=0；`unzip -l` 里能数到 5 档 mipmap（`mipmap-mdpi-v4/ic_launcher.png` 等，名字以 APK 实际为准）；`aapt2 dump badging` 的 `application-icon-160/240/320/480/640` 指向 `ic_launcher`（**不许为空**） |
| 3 | `ui_critical_strings` | 回归：`app/src/main/**` 内**逐字**存在 `打印（系统打印服务）`、`选文件`、`发票（up=4 · A4 · →↓）`；`debug-input` 与 `SelfTestReceiver` 的引用仍在（这条防改 UI 时手抖把 D8/自检入口删掉） |
| 4 | `gate_contract` | `EXPECTED_S6P5A` 恰 3 名且 == 发射集合；`skipped` 算红 |

### 4.1 注入格（先 commit → `cp` 备份 → 改 → 跑 → 记红集合原文 → `cp` 还原 + `cmp` → 重编 → `git status` 空；禁 `checkout/reset/stash`）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | 删掉两份 `anydpi-v26` 里的 `monochrome` 行 | `{ui_icon_set}` |
| b | 把 `mipmap-xxxhdpi/ic_launcher.png` 换成 144px 的图 | `{ui_icon_set}` |

## 5. 硬验收

1. `tools/verify.sh S6-P5a` 4 发射全绿、`skipped 0`；
2. `tools/verify.sh S5-P4` 仍 9/9（改动不许伤上游）；
3. 人眼证据（**不是判据**，宿主签字用）：`tmp/ui-after/icon-512.png`（浅色 512px）、`icon-dark-512.png`、`tmp/ui-after/home.png`（手机桌面截图）、`tmp/ui-after/recents.png`；
4. 报告写：PNG 逐档尺寸、APK 里 mipmap 条目、`application-icon-*` 取值、两格注入红集合、commit 号。

## 6. 报告

`tmp/reports/S6-P5a.md` ≤60 行：§1 交付物清单（含脚本）、§2 判据 3 条 detail、§3 两格注入、§4 人眼证据路径、§5 偏离与债。