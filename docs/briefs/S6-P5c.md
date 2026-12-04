# S6-P5c brief —— 控件重排（去掉「假装选中」，`0` 纸）

> 上游：`docs/ui-plan.md` §3.2 第 2/3/4/5/6 点 + §3.3。前置：S6-P5a/P5b ✅。
> 本段只动**控件形态与信息分层**：不新增功能、不改 `PrintParams` 值语义、不加依赖。

## 0. 预授权

- **纸 0 张**。
- 可跑：`./gradlew :app:assembleDebug`、`adb -s <serial> install -r`、`screencap`、`timeout`。
- 要 `contact_supervisor`：加/改依赖（尤其 material3 组件在当前 BOM 里不存在时）、改判据期望、动 `app/.../pdf/**`、动 `PrintParams`。
- 纪律：命令带 `timeout`；**禁 `sleep`** 轮询；报告 ≤60 行。

## 1. 现状病灶（要修的具体三处）

1. **「假装选中」**：`MainActivity.kt:265/279/294/305` 等处用 `Button(onClick = { })` 表示"当前值"、`OutlinedButton` 表示"可点"——空 `onClick` 是**谎报可点击**（无障碍会念成按钮，点下去没反应）。⇒ 全部换成 `SingleChoiceSegmentedButtonRow`/`FilterChip` 的 `selected` 参数。
2. **9 个纸名平铺**：`FlowRow` 里 9 个 `OutlinedButton`，占三四行 ⇒ 换 `ExposedDropdownMenuBox` + `DropdownMenuItem`（9 项）。
3. **裁白边是两行说明 + 复选框**：换成 `ListItem`（标题 + 一行说明 + 尾部 `Switch`），说明压到两行。

## 2. 必须保持（同 P5b，判据会咬）

- 四条契约文案逐字不变（`strings.xml` 里的值）：`打印（系统打印服务）`、`选文件（可多选：PDF + 照片 JPG/PNG/WebP）`、`发票（up=4 · A4 · →↓）`、`预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）`。
- 打印按钮仍在 `Scaffold.bottomBar`、滚动区里没有副本。
- `LaunchedEffect` 120ms 防抖 / `AppPreview` / `AppPrint` / `debug-input` / `SelfTestReceiver` 承载点不动。
- **参数写回语义不变**：档位/页序/纸张/裁白边的手选仍是**显式参数**（压过模板，H4）。
- `app_no_geometry` 禁词不越界（dp/sp 常量可写）。

## 3. 交付物

1. 档位 1/2/4/6/9、页序 `→↓ / ↓→`：`SingleChoiceSegmentedButtonRow`（material3 1.4.0 内有）或退 `FilterChip` 行（若签名不符就退，并在报告写明选哪条路）。
2. 「发票」模板继续用一个 `FilterChip`（`selected = presetMatches(...)`），仍显示四条契约文案之一。
3. 纸名：`ExposedDropdownMenuBox`，9 项；触发区显示当前纸名。
4. 裁白边：`ListItem` + `Switch`；开关直接写 `trim`。
5. 空态：未选文件时只渲染文件卡 + 一句说明（`ui-plan` §3.2 第 4 点），不再显示整屏参数。
6. 内联提示条：`state.notice`（选文件失败）与 `printNote` 用 `Surface`/`Card` 包一层，字不丢。
7. 无障碍与字号：可点控件 ≥48dp；预览图给 `contentDescription`；文本用 `maxLines` 而非写死高度（1.3× 字号不截断）。
8. `themes.xml` 补 `statusBar`/`navigationBar` 色（`ui-plan` §3.1 顺带项，P5b 债）。

## 4. 机械验证（`tools/verify.sh S6-P5c`，**7 名** + `gate_contract` = **8 发射**，零 skipped）

> 第 5 名 `ui_insets_handled` 是 2026-12-08 宿主按用户真机反馈追加的（底部灰条 / 打印按钮贴屏幕底）：
> `targetSdk = 36` ⇒ Android 15+ 强制 edge-to-edge，未处理导航区 inset 时系统刷对比度 scrim（实测底部主导色 `#979695`）。
> 第 6/7 名是评审确认的两条真 bug（B1 下拉选完不关 / B2 标题压状态栏），2026-12 追加。

| # | 名称 | 判据 |
|---|---|---|
| 1 | `ui_no_fake_selected_button` | 全 `app/src/main/kotlin/**` 内**不得出现** `Button(onClick = { })` / `Button(onClick = {})`（含空格变体，正则规范化后匹配）；且档位/页序/模板三处的选中状态必须由 `selected` 参数表达（断言 `selected =` 出现 ≥3 次） |
| 2 | `ui_paper_dropdown` | `ExposedDropdownMenuBox` 存在；`DropdownMenuItem` 的个数（源码里该块内 `DropdownMenuItem(` 计数）== **9**；纸名列表只在一处定义（`PAPERS`/`paperNames` 之类的单一声明，断言出现次数 ==1） |
| 3 | `ui_trim_switch` | `Switch(` 存在于裁白边行；其 `onCheckedChange` 内写回 `trim`（断言该块内出现 `trim`）；且**不再有** `Checkbox(`（P5c 前的实现形态） |
| 4 | `ui_critical_strings` | 同 S6-P5a 口径：四条契约文案逐字仍在 `strings.xml`；`debug-input` 与 `SelfTestReceiver` 引用仍在；打印按钮文案在 `bottomBar` 块内且不在滚动区（复用 P5b 的切片逻辑） |
| 5 | `ui_insets_handled` | ① `MainActivity.kt` 有 `enableEdgeToEdge()`；② `bottomBar` 切片内含 `navigationBarsPadding()` 或 `WindowInsets.navigationBars`；③ `Scaffold(` 切片内含 `contentWindowInsets` |
| 6 | `ui_dropdown_closes` | 逐个检查 9 行 `DropdownMenuItem(`（剥注释后）：每行必须同时含 `paperMenuExpanded = false` 与 `copy(paper =`；不足 9 行全中即红（评审 B1：选完菜单还开着） |
| 7 | `ui_topbar_status_inset` | `topBar = {` 的括号配平切片内必须出现 `statusBarsPadding()`（不许全文搜；Scaffold 的 topBar 槽不吃 `contentWindowInsets`，评审 B2：标题压状态栏） |
| 8 | `gate_contract` | 7 名 == 发射集合、无重复、detail ≥8 字、skipped 0 |

### 4.1 注入格（先 commit → `cp` 备份 → 改 → 跑 → 原文记红集合 → `cp` 还原 + `cmp` → `--rerun-tasks :app:assembleDebug` → `git status` 空；**禁 `checkout/reset/stash`**）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | 把档位选中态改回 `Button(onClick = { })` | `{ui_no_fake_selected_button}` |
| b | 把纸名下拉摊回 `FlowRow` + 9 个 `OutlinedButton` | `{ui_paper_dropdown}` |
| c | 把 `Switch` 换成 `Checkbox` | `{ui_trim_switch}` |
| d | 删掉 `bottomBar` 里的 `.navigationBarsPadding()` | `{ui_insets_handled}` |
| e | 删掉某个 `DropdownMenuItem` onClick 里的 `paperMenuExpanded = false` | `{ui_dropdown_closes}` |
| f | 删掉 `topBar` 的 `.statusBarsPadding()` | `{ui_topbar_status_inset}` |

## 5. 硬验收

1. `tools/verify.sh S6-P5c` 8 发射全绿、skipped 0；
2. `S6-P5b` 5 绿、`S6-P5a` 4 绿、`S5-P4` 9/9（真装真跑设备腿）；
3. 人眼证据（**非判据**）：`tmp/ui-after/p5c-{light-idle,light-result,paper-open,dark-result}.png`。**截图前必须 `dumpsys window | grep mCurrentFocus` 断言前台是 `com.networkprint.app`**（P5b 的 idle 两张废在这上面）；报告给路径 + 每张的前台包名证据；
4. 报告写：三条病各自修法、四判据 detail、三格注入红集合、选 `SegmentedButton` 还是 `FilterChip` 及理由。

## 6. 报告

`tmp/reports/S6-P5c.md` ≤60 行：§1 交付物、§2 判据 detail、§3 注入三格、§4 截图与前台断言、§5 偏离与债。