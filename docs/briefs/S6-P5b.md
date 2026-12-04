# S6-P5b brief —— 主题 token + 骨架（打印按钮离开滚动区，`0` 纸）

> 上游：`docs/ui-plan.md` §3.1 / §3.2 / §3.3（宿主 2026-12-05 批准）。前置：S6-P5a ✅。
> 本段只做**主题 + 骨架 + 卡片化**；控件换 segmented/chip、纸名下拉、空态属 P5c。

## 0. 预授权

- **纸 0 张**。
- 可跑：`./gradlew :app:assembleDebug`、`adb -s <serial> install -r`、`screencap`、`timeout`。
- 要 `contact_supervisor`：加/改依赖、改 `PrintParams` 值语义、改判据期望、动 `app/.../pdf/**`。
- 纪律：报告 ≤60 行；命令带 `timeout`；**禁 `sleep`** 轮询（等设备用短轮询 ≤30s）。

## 1. 必须保持（改了就是复发旧 bug）

| 行为 | 承载点 |
|---|---|
| 参数改动 → 120ms 防抖 → 重算 → 渲预览 | `LaunchedEffect(inputs, state.params)` 段**原样搬**，只换外层容器 |
| 预览渲 `out.pdf` 第 1 页；打印送同一份字节 | `AppPreview` / `AppPrint` 调用点不动 |
| `--es debug-input` 直进有结果态 | `debugInputPaths()` / `seedDebugInputs()` 原样 |
| 自检广播 `SelfTestReceiver` → `S3a/resolved.json` | 完全不动 |
| 四条文案逐字不变 | `打印（系统打印服务）`、`选文件`、`发票（up=4 · A4 · →↓）`、`预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）` |
| `app_no_geometry` 禁词 | 不写 `72.0`/`25.4`/`595`/`841`/`612`/`792`/`1008`/`720`/`Math.`/`cols*rows`；dp 常量如 `360.dp` 可写 |

## 2. 交付物

1. **`app/src/main/kotlin/com/networkprint/app/ui/theme/{Color.kt,Type.kt,Theme.kt}`**（新，3 个文件）
   - `Color.kt`：`ui-plan` §3.1 的 token 表**照抄**（light/dark 两套，light `background #FBFAF8` / `primary #2F6B62` / `surface #FFFFFF` / `onSurface #1C1B1A` / `outline #D6D1C9` …；dark `#131413` / `#8FBFB4` / `#1B1C1B` / `#E8E6E1` …）。
   - `Theme.kt`：`lightColorScheme(...)` + `darkColorScheme(...)`，`isSystemInDarkTheme()` 选择；**不启用 dynamicColor**；`NetworkPrintTheme(content)` 包 `MaterialTheme(colorScheme=…, typography=…)`。
   - `Type.kt`：只覆写 5 个角色（`titleLarge 22sp/SemiBold`、`titleMedium 16sp/Medium`、`bodyMedium 14sp`、`bodySmall 12sp`、`labelLarge 13sp`），其余留 M3 默认。
2. **`MainActivity.kt` 骨架改造**
   - `Scaffold(topBar = …「NetworkPrint」+ 副标题「PDF / 照片 → N-up 拼版」, bottomBar = 仅在有结果时整宽主按钮「打印（系统打印服务）」+ `printNote`)`。
   - 内容区仍是**单个滚动容器**（`LazyColumn` 或 `Column+verticalScroll` 都行）；**文件卡 / 版式卡（先保持现有控件不动，P5c 才换）/ 结果卡 / 预览卡** 按 `ui-plan` §3.2 顺序分卡。
   - 打印按钮**从滚动区移进 `bottomBar`**（D8 的"按钮在屏幕外"由结构解决）；预览 `heightIn(max=360.dp)` 保留作双保险。
   - 把 `MaterialTheme { ... }` 换成 `NetworkPrintTheme { ... }`。
3. **`res/values/strings.xml`**（新）：四条契约文案 + 标题/副标题抽进去；代码用 `stringResource` 或 `context.getString`；**值逐字不变**（判据 3 逐字断言）。
4. **`res/values/themes.xml`**：加 `android:windowBackground` = 纸面色（`@color/…`，两套），parent 不动。

## 3. 不改什么

- 不动 `PrintParams.kt`、`SelfTestReceiver.kt`、`app/.../pdf/**`、`:core`/`:cli`/`:pdfbox`；
- 不加依赖（`SingleChoiceSegmentedButtonRow` 等 P5c 再说）；
- 不动 `AndroidManifest.xml`、图标资源、既有判据分支。

## 4. 机械验证（`tools/verify.sh S6-P5b`，4 名 + `gate_contract` = 5 发射，零 skipped）

| # | 名称 | 判据 |
|---|---|---|
| 1 | `ui_theme_wired` | `ui/theme/` 三文件存在且在 `MainActivity.kt` 中被使用（`NetworkPrintTheme` 调用点存在）；`Color.kt` 同时含 `lightColorScheme`/`darkColorScheme`（或 Theme.kt 里两者搭出）；断言 light/dark 各 ≥8 个 token 赋值（`primary =` 之类）；**断言不启用 `dynamicColor`**（`dynamicLightColorScheme`/`dynamicDarkColorScheme` 不得出现） |
| 2 | `ui_print_button_in_bottom_bar` | 结构断言：`Scaffold(` 存在且其 `bottomBar` 块内（从 `bottomBar` 到该块闭合的文本范围）含 `打印（系统打印服务）`；**且滚动内容块里不再有**该文案（防双份/防漏搬） |
| 3 | `ui_strings_verbatim` | `values/strings.xml` 里四条契约文案的值**逐字**存在；代码里不再有这四条的裸字面量（用 `stringResource`/`getString`）；`debug-input`、`SelfTestReceiver` 引用仍在 |
| 4 | `app_no_geometry` | 复用既有 app 侧禁词扫描（与 S5-P4 同一份逻辑/同一禁词表），本分支**0 命中** |
| 5 | `gate_contract` | 4 名 == 发射集合、无重复、detail ≥8 字、skipped 0 |

### 4.1 注入格（先 commit → `cp` 备份 → 改 → 跑 → 原文记红集合 → `cp` 还原 + `cmp` → `--rerun-tasks :app:assembleDebug` → `git status` 空；**禁 `git checkout/reset/stash`**）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | 在 `Theme.kt` 里改用 `dynamicDarkColorScheme` | `{ui_theme_wired}` |
| b | 把 `bottomBar` 里的打印按钮搬回滚动区（顶部） | `{ui_print_button_in_bottom_bar}` |
| c | 把 `strings.xml` 里按钮文案改成 `打印`（少括号） | `{ui_strings_verbatim}` |

## 5. 硬验收

1. `tools/verify.sh S6-P5b` 5 发射全绿、skipped 0；
2. `tools/verify.sh S6-P5a` 4 发射全绿；`tools/verify.sh S5-P4` 仍 9/9（真装 + 跑一次设备腿）；
3. 人眼证据（**非判据**）：`tmp/ui-after/{light-idle,light-result,dark-idle,dark-result}.png`（`cmd uimode night yes|no` 切深色；`--es debug-input` 直进结果态）；报告给路径；
4. 报告写：token 表实值、`bottomBar` 结构断言原文、三格注入红集合、四条文案在 `strings.xml` 的行号。

## 6. 报告

`tmp/reports/S6-P5b.md` ≤60 行：§1 交付物、§2 判据 detail、§3 注入三格、§4 截图路径、§5 偏离与债。