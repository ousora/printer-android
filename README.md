# NetworkPrint

Android 上的 N-up 拼版打印工具：选一批 PDF / 照片，拼成「一版多格」交给系统打印服务出纸。
典型用途：**12 张电子发票 → 3 张 A4**（4 页版 + 裁白边），省纸且字还认得出。

引擎是纯 Kotlin，桌面端和手机端各跑一份**同一语义**的实现：

| 模块 | 是什么 |
|---|---|
| `:core` | 版面模型 + 求解器 + 页序。零 PDF 依赖、零 Android 依赖，**几何唯一来源** |
| `:pdfbox` | 桌面 PDF 读取/写入（PDFBox 2.0.31）：`PdfBoxLoader`（含 Ghostscript 裁白边）/ `PdfBoxImposer` |
| `:cli` | `nupcli`：桌面端到端（Linux 上验证版面、出 PDF） |
| `:app` | Android 壳（Compose 单 Activity）。PDF 侧用 pdfbox-android 的**镜像实现**（`app/.../pdf/`），裁白边用位图墨迹盒 |

手机与桌面的版面一致性由判据守着：12 个输入 → `plan.json` **431 个字段 0 差异**（容差 1e-6）。

## 现在能干什么

- **手机端一条龙**（S5）：多选 PDF + 照片（JPG 原字节 `/DCTDecode` 直嵌；PNG/WebP 走 `BitmapFactory` 无损重嵌）→ 点「发票」→ 预览 → 系统打印服务出纸。全程不碰电脑。
- **裁白边**：设备侧 200 dpi 渲图求墨迹盒、四周留 2 pt 安全带；墨迹盒退化（太少/贴边/几乎整页/单页渲染失败）自动**退回整页**并报 `trim-inactive`，绝不静默切内容。
- **1:1 模式不偷偷缩放**：塞不下就失败（`one-to-one-does-not-fit`），由你换纸或换档位。
- **照片清晰度提示**：某格是照片且缩放后 < 200 dpi 时提示"原图 W×H，缩放后约 Z dpi"（只提醒不阻断）。
- **界面**（S6）：自适应图标（含 Android 13+ 主题图标单色层）、纸墨配色深浅两套（**跟随系统深色模式**）、打印按钮常驻底部（不随滚动跑掉）、档位/页序用分段控件、9 种纸张收进下拉、edge-to-edge 正确避让系统栏。

用法（含失败提示怎么读）：**`docs/usage.md`**。

## 构建与验证

```bash
./gradlew :app:assembleDebug            # APK：app/build/outputs/apk/debug/app-debug.apk
./gradlew :cli:installDist              # nupcli：cli/build/install/cli/bin/nupcli（改完必须重编，别用旧 launcher）

# 样本与端到端
bash tools/samples/build.sh             # 生成 tmp/ 下的样本 PDF（a4doc / slides / inv / rot90 …）
nupcli --preset invoice --plan-json p.json tmp/inv-01.pdf … tmp/inv-12.jpg -o out.pdf
```

### 门禁（每段冲刺一条，机械验收）

```bash
tools/verify.sh <sprint-id>     # S1-P0 · S2-P0 · S2-P1a · S2-P1b · S2-P1c · S3-P2a · S3-P2b · S4-P3 · S5-P4 · S6-P5a · S6-P5b · S6-P5c
bash tools/wfcheck.sh           # 工作流文件自检
bash tools/doc-budget.sh        # 文档固定块体积上限（防上下文膨胀）
```

当前状态（2026-12-05）：

| gate | 结果 |
|---|---|
| `S1-P0` 24/24 · `S2-P0` 22/22 · `S2-P1a` 12/12 · `S2-P1b` 12/12 · `S2-P1c` 6/6 · `S3-P2a` 8/8 · `S4-P3` 6/6 · `S5-P4` 9/9 · `S6-P5a` 4/4 · `S6-P5b` 5/5 · `S6-P5c` 8/8 | 全绿 |
| `S3-P2b` | **5 绿 1 红**：`paper_log` 红（S3 实打 6 张 > 额度 5）。**这条红是诚实的**，不为变绿改上限或删台账 |

## 真机

> 本节与 `docs/` 里出现的 `203.0.113.x` / `198.51.100.x` 是 RFC 5737 保留的**示例地址**（本仓库公开，内网真值不入库）。要在自己的网络上跑 `tools/verify.sh` 与 `tools/print_ipp.sh`，见 `docs/usage.md` 的 `tools/env.local.sh.example`。

- 设备：荣耀 GT80（AGT-AN00，Android 15 / API 35），`adb connect <ip>:<port>`（无线调试端口会变）。
- 打印机：Lenovo LJ2268W @ `203.0.113.100`，经 **MagicOS 自带打印服务**（`com.hihonor.printservice`）发现并 **IPP 直连**。app 不自己发 IPP，也不需要 CUPS——CUPS（`203.0.113.120`）只是早期桌面直连实验的遗留。
- 装机注意：Honor「监控 ADB 安装应用」必须关闭，否则 `INSTALL_FAILED_ABORTED`。
- 往手机推测试文件：推到 `/sdcard/Download/<dir>/` 后**必须触发媒体库扫描**，否则系统选文件器看不到（推到 app 私有目录同理，且现造子目录会读不到）。

## 文档地图

| 文件 | 内容 |
|---|---|
| `docs/requirements.md` | 需求（FR-xxx）与 UI 验收口径 |
| `docs/layout-spec.md` | 版面规格（纸张闭集、格位、页序、裁边、失败闭集）——**几何的唯一契约** |
| `docs/implementation-plan.md` | 模块划分、阶段计划、技术选型与否决理由 |
| `docs/briefs/` | 每个冲刺的任务书（预授权、范围、判据、注入格） |
| `docs/decisions.md` | 全部宿主裁定与代价（含我裁错又改口的记录） |
| `docs/paper-budget.md` | 试纸台账：每张纸的来路、谁授权、目视结论 |
| `docs/backlog.md` | 待办、已完成、**剩余债** |
| `docs/usage.md` | 自己用的操作说明 |
| `docs/workflow.md` / `workflow-lessons.md` | 工作流协议 / 实测教训归档 |
| `docs/ui-plan.md` | 图标与界面改版**提案**（未批准、未排期） |

## 诚实的账

- **试纸预算 ≤16 张，实际已打 32 张**。构成：项目早期探索 17 张（其中 12 张是浪费：误把 8 页文档当样本、重复校准、空白页、残缺页）、S2 3 张、S3 6 张（**超 1**，责任在宿主）、S4 3 张、S5 3 张。S4/S5 都在各自额度内。明细逐行在 `docs/paper-budget.md`。
- **已知债**（明细在 `docs/backlog.md`）：桌面 `nupcli --trim` 对 `/Rotate≠0` 的页**不可信**（Ghostscript 报的是显示方向坐标：rot90 退回整页、rot180/270 静默裁错区域）；HEIC 未在本机验证；每版渲 200 dpi 位图约 15 MB、未做流式/限页优化；`paper_log` 类判据历史上被文档措辞误导过一次（已改成按台账行形状判定）。

## 开发纪律（这个仓库自己定的规矩）

1. **判据不许为变绿放宽**；期望值是契约。红着交付比绿着撒谎安全。
2. **判据里照抄实现算式 = 两份代码一起错**。拿渲染位图反推几何的地方，必须有与位图无关的第三方对照。
3. **真打纸只有人能触发**，每张纸要记账（`docs/paper-budget.md`）。
4. 改动前先查**谁在按字节对账**（`plan.json` 已被 `paper_log` 的 sha256 绑死）。
5. 还原注入源码后**立刻重编**，别让旧二进制冒充新产物。

## 许可

MIT（见 `LICENSE`），© 2026 colin。三方依赖各自保留其许可证，随构建产物分发时须一并保留其声明：

| 依赖 | 许可证 | 怎么用 |
|---|---|---|
| Apache PDFBox 2.0.31 | Apache-2.0 | 桌面端 PDF 读写（`:pdfbox`） |
| pdfbox-android 2.0.27.0（`com.tom_roush.*`） | Apache-2.0 | 手机端 PDF 读写镜像实现 |
| Kotlin / Compose / AndroidX | Apache-2.0 | 语言与运行时 |
| Ghostscript | AGPLv3 或商业 | **仅作为外部命令调用**（`gs`/`pdftoppm` 渲图、裁白边），不链接、不随本仓库分发——因此不改变本仓库源码的许可，但你若二次分发含 gs 的成品需自行遵守其条款 |