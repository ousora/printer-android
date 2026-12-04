# S3-P2b brief —— 手机上真打（预览 + PrintManager，`≤5` 纸）

> 前情：S3-P2a 已让"同一份引擎在手机上产出与 Linux 226 字段 0 差异的结果"。
> 本段把最后两步接上：**预览**（看得见）与 **打印**（出得来纸）。
> 这是 S3 的收尾，也是"可用的 MVP"（讲义/幻灯片 N-up 闭环）。

## 0. 预授权（写死）

- **纸张：最多 5 张**（S3 剩余额度 5，S1/S2 已用完 0/3）。计划 3 张实质样张 + 2 张余量；
  **每张必须先渲图核对再打**；打坏可重打，但**总张数超过 5 必须 `contact_supervisor`**。
- **打印机**：只允许 `203.0.113.100`，只经手机的系统打印服务（`PrintManager`）出纸——
  **不许**用 `tools/print_ipp.sh` 的直连 IPP 顶替（那验的不是本段的东西）。
- **可跑**：`./gradlew`、`adb`（install/install -r/shell/pm/logcat/pull/push/screencap/am）、
  `pdftoppm`/`pdfinfo`/`gs`、`python3`、`timeout`。设备：`adb connect 203.0.113.110:38813`（端口会变）。
- **要 `contact_supervisor`**：需要用户点按（打印对话框/系统打印插件选择）、设备不可用超过 3 次、
  打印被系统拒、色彩/比例异常且原因不明、必须改 `:core`/`:pdfbox`/`:cli` 才能推进。
- **输出纪律**：报告 ≤120 行；终态回复只给结论 + 指针 + 条数。

## 1. 目标（可演示的增量）

```
手机上手点三次：选 PDF → 选 4 页版 → 打印 → 出纸
```
纸上：4 页并排、页序对、无空白格、矢量清晰（不是截图）；APP 内的预览网格与纸面一致。
`tools/verify.sh S3-P2b` 证明"预览/打印拿到的就是引擎产出的那份 PDF"，纸面本身由用户目视。

## 2. 范围（in scope）

| # | 内容 |
|---|---|
| E-1 | **预览**：`PdfRenderer` 渲染拼版产物的第 1 页 → 网格缩略图（每格的槽位与实际 cell 对齐），参数改动 300ms 内重算（防抖） |
| E-2 | **打印**：`PrintDocumentAdapter` 把拼版 PDF 写进 `onWrite` → `PrintManager.print(jobName, adapter, attrs)`；`PrintAttributes` 用 A4 + 纵向默认，**不指定**自定义 media |
| E-3 | **多选 + 进度**（C2 欠账）：SAF 多选，`>10` 页时显示进度（页数/已处理），后台协程，不 ANR |
| E-4 | **真打 ≥3 张**：4 页版（a4doc p1–4）、2 页版（a4doc p1–2）、发票裁白边 4 页版（inv p1–4 `--trim`） |
| E-5 | 打印失败路径：系统打印服务未启用/被取消 → 人话提示，不崩 |

## 3. 不改什么（out of scope）

- 不动 `:core` 几何、不动 `:pdfbox`/`:cli` 行为、不动 S1-P0…S3-P2a 六个 gate 分支（逐字）；
- 不做双面/装订/纸盒选择/多打印机管理；不做云打印；不做 PDF 加密；
- 不加第三方打印库；不用直连 IPP 顶替系统打印；
- 不为让 gate 变绿放宽期望（尤其 `ondevice_*` 与 fresh 断言）。

## 4. owned files

```
app/**                          （含 androidTest/ 如需 instrumented 断言）
gradle/libs.versions.toml       （只加缺的 androidx 库，版本单源）
tools/verify.sh                 （只加 S3-P2b 分支）
docs/paper-budget.md            （只加 ≤5 个表格行）
```

## 5. 证据锚点

- `docs/implementation-plan.md §3 P2`（C4/C5 的验收句）；`§1.1` 版本表；
- S3-P2a 的 `EngineRun.run()` 与 `DEBUG_SELFTEST`（复用管线，不另写一条）；
- `docs/requirements.md §14.3`（EXP-1：系统打印服务保矢量，A1 已锁定）；
- 打印属性：`PrintAttributes.Builder` + `MediaSize.ISO_A4`；
- 用户点按：打印对话框必须由**用户**点，worker 只负责"到这一步了"的通知（`contact_supervisor`）。

## 6. 机械验证（`tools/verify.sh S3-P2b`）

6 条，`EXPECTED_S3P2B` = 5 名 + `gate_contract` = 6 条发射。**本分支禁用 `add_skipped`**（设备不可用 = 红）。

| # | 名称 | 判据 |
|---|---|---|
| 1 | `s3p2a_gate` | 子进程 `tools/verify.sh S3-P2a` 8/8（红只记本条） |
| 2 | `preview_matches_pdf` | 自检广播新增 `--ez preview true`：把预览位图写到 `files/S3a/preview.png`；`adb pull` 后与 `pdftoppm -r 72` 渲同一份 `out.pdf` **逐格比对**（每格的像素均值/标准差比值在 1±0.06 内、格间相对位置偏差 ≤2%），并且每格非空 |
| 3 | `print_adapter_writes` | 自检广播 `--ez printdump true`：走 `PrintDocumentAdapter.onWrite` 把 PDF 写到 `files/S3a/print.pdf`；`adb pull` 后核：与 `out.pdf` 的 **plan-json sha256 同值**（plan 侧）、页数=1、MediaBox=plan、无 `/Matrix`、`/BBox`=源页 MediaBox（沿用 S2-P1b/P2a 三条） |
| 4 | `print_job_dispatched` | 用户点按后从 `adb shell dumpsys print` 抓本次 job（名称含时间戳/输入名），把 job 状态原文写进 detail；**没有 job = 红**（不许拿"用户说打了"当证据） |
| 5 | `paper_log` | `docs/paper-budget.md` 的 S3-P2b 行 ≤5、每行有 job 名与样张 label、合计 = 实际出纸张数；>5 = 红 |
| 6 | `gate_contract` | `EXPECTED_S3P2B` 恰 5 名且与发射集合相等；`skipped` 算红 |

### 6.1 注入格（先 commit → `cp` 备份 → 改 → 跑 → 记红集合原文 → `cp` 还原 + `cmp` → `git status` 空；禁 `git checkout/reset/stash`）

| 格 | 动作 | 期望红集合 |
|---|---|---|
| a | 预览渲染改成只画第一格（其余格留白） | `{preview_matches_pdf}` |
| b | `PrintDocumentAdapter.onWrite` 里写未拼版的原始 PDF | `{print_adapter_writes}` |
| c | 打印后不产生 job（把 `PrintManager.print` 改成 `startActivity(Intent(ACTION_VIEW))`） | `{print_job_dispatched}` |
| d | 删 `EXPECTED_S3P2B` 一个名字 | `{gate_contract}` |

## 7. 宿主裁定（已定）

- **H1 预览与打印必须用同一份 PDF**：预览渲染 `out.pdf`，打印 `onWrite` 写同一个字节流；不允许"预览用渲染图、打印重新拼一遍"。
- **H2 打印走系统打印服务**（EXP-1 路径），不直连 IPP；`PrintAttributes` 不指定自定义 media（S5 才碰直连）。
- **H3 用户点按是设计的一部分**：worker 到"需要点打印"时 `contact_supervisor`，宿主转达；**不许**用 `input tap` 盲点（坐标不可靠，且会把"人确认过"变成假的）。
- **H4 打印张数**：3 张实质样张（4 页版 / 2 页版 / 发票裁白边）；余 2 张用于重打，逐张记账。
- **H5 进度条只在 `>10` 页时显示**（少于 10 页一闪而过反而像卡住）。
- **H6 系统打印服务可能未装**（MagicOS 自带 Print Service 可能没打印机插件）：若 `dumpsys print` 里没有可用 print service，`contact_supervisor`，不要自己去装第三方打印 App。

## 8. 硬验收（缺一格即未完成）

1. `tools/verify.sh S3-P2b` rc=0、6 条发射全绿；`S3-P2a` 8/8、`S2-P1c` 6/6、`S2-P1b` 12/12、`S2-P1a` 12/12、`S2-P0` 22/22、`S1-P0` 24/24。
2. 三张样张的 job 原文（`dumpsys print`）+ 台账 3 行 + 渲图文件名。
3. `preview_matches_pdf` 的逐格数字（均值/标准差/位置偏差）与 `print_adapter_writes` 的 pypdf 摘要。
4. 四格注入红集合原文（`tmp/S3-P2b.inj/`）。
5. 用户目视结论登记为"待用户目视"（worker 不许自判纸面对）。
6. `git status` 空；`git diff --stat` 每个文件都在 §4 内。

## 9. 报告要求

`tmp/reports/S3-P2b.<stage>.md` ≤120 行：`§1 预览/打印的实现与复用点`、`§2 gate 6 条证据`、`§3 四格注入`、
`§4 三张纸的 job 与台账`、`§5 与 brief 的偏离`、`§6 未做项（人眼判定）`。