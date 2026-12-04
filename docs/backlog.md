# NetworkPrint 待办清单（Agile backlog）

上游：`docs/implementation-plan.md`（阶段）、`docs/requirements.md` v0.4（需求与实测）
执行协议：`docs/workflow.md`　状态更新：每个 sprint 的 retro 之后由主会话改这里

规模口径：**有效小时**（不含等待/试纸）。1 个 sprint ≈ 1 个阶段，串行推进（WIP=1）。

---

## Epic A：版面引擎（核心价值）

| ID | Story | FR | Sprint | 估算 | 验收（机械可判） | 状态 |
|---|---|---|---|---|---|---|
| A1 | 把版面算法写成可实现规格（7 条不变式 + 页序公式 + 求解器伪码） | FR-2xx | S1 | 2–3 h | `verify.sh S1`：spec 覆盖 I1–I7 与 G1–G12 | **ready** |
| A2 | `nup.py --golden` 导出 12 个基准 JSON | FR-2xx | S1 | 1–2 h | 12 个 JSON 存在、schema 合法、可重跑一致 | **ready** |
| A3 | `tools/verify.sh` 机械验收骨架 | — | S1 | 1 h | 输出契约 JSON、退出码正确 | **ready** |
| A4 | Gradle 骨架（`:core`/`:cli`）+ version catalog | — | S1 | 1 h | `gradle :core:test` 绿（空测试也算） | blocked：需 JDK21+Gradle |
| A5 | `LayoutEngine`（Kotlin 直译 `:core`） | FR-201~219 | S2-P0 | 6–10 h | 黄金 19/19 数值一致（**分层容差**，layout-spec §2.1） | ✅ 完成（S2-P0，19/19） |
| A6 | `:pdfbox` 共享源码 + `:cli` 矢量拼版 | FR-215 | S2-P1b | 4–6 h | CLI 产物页数/页尺寸/placement 与 `nup.py` 一致 | ready（依赖 A5） |
| A7 | 真机样张 3 张（2 页版 / 4 页版横 / 发票裁白边） | FR-205d,222 | S2-P1c | 1 h | 纸上方向、页序、大小正确；台账记 3 张 | ✅ done（用户目视通过） |
| A8 | 8/16 页版 | FR-219 | — | — | — | **删除**（用户定档 1/2/4/6/9） |
| A9 | 装订边留白 | FR-213 | — | — | — | **删除**（用户确认不需要） |

## Epic B：发票贴票主线

| ID | Story | FR | Sprint | 估算 | 验收 | 状态 |
|---|---|---|---|---|---|---|
| B1 | 跨文件合并（多 PDF + 图片混排为一个任务） | FR-105 | S4 | 3–4 h | 12 张发票 → 3 张 A4（4 页版裁白边） | ready（依赖 S3） |
| B2 | 裁白边（墨迹包围盒） | FR-205d | S2/S4 | 2 h | 黄金 G8/G9 + 纸上票面尺寸符合 §15.1 | 引擎侧已在原型验证 |
| B3 | 缩放封顶 100% + 允许放大开关 | FR-205c | S2 | 1 h | 黄金 G10：scale 恰为 1.0 | 引擎侧已验证 |
| B4 | 1:1 模式 + 塞不下告警 | FR-221 | S4 | 1 h | 黄金 G11：返回 warning 不静默缩放 | ready |
| B5 | 图片 → PDF（JPEG 原始字节 DCTDecode） | FR-102 | S4 | 2–3 h | 手机照片打印不掉质量、不 OOM | 需 spike（EXP-3） |
| B6 | 模板"发票"一键套用 | FR-223 | S4 | 1 h | 二次使用零调参 | ready |

## Epic C：Android 壳

| ID | Story | FR | Sprint | 估算 | 验收 | 状态 |
|---|---|---|---|---|---|---|
| C1 | `:app` 骨架 + Compose 两屏 | FR-3xx | S3 | 3–4 h | 侧载能起、能选文件 | ✅ S3-P2a |
| C2 | SAF 多选 + persistable 授权 | FR-101 | S3 | 2 h | 100 页文档不 ANR，有进度 | 🟡 单选可用；多选/进度归 P2b |
| C3 | 参数面板 + **等效字号提示** | FR-225 | S3 | 2–3 h | 选 9 档时显示"24pt→6.8pt" | ✅ S3-P2a |
| C4 | `PdfRenderer` 预览网格 | FR-301 | S3 | 2 h | 预览与纸面一致 | ready |
| C5 | `PrintDocumentAdapter` + `PrintManager` | FR-4xx | S3 | 2–3 h | 手机 → 对话框 → 出纸 | ready（EXP-1 已确认保矢量） |
| C6 | 失败路径人话提示 | FR-503 | S3 | 1 h | 文件被删/加密 PDF/内存不足不崩 | ✅ S3-P2a（LayoutFailure → 中文） |

## Epic D：IPP 直连（v0.2）

| ID | Story | FR | Sprint | 估算 | 验收 | 状态 |
|---|---|---|---|---|---|---|
| D1 | `ipp-client 3.5.1` + jmDNS 发现 | FR-401 | S5 | 3 h | 能发现并选中 LJ2268W | 作废（S5-P4：系统通道已 IPP 直连 182） |
| D2 | **逐属性探测**（一次一个 `requested-attributes`） | §1.3 | S5 | 2 h | 关键属性不返空（固件 bug 规避） | 作废（同上） |
| D3 | 提交后**立即轮询** + 当场落盘 | FR-502 | S5 | 2 h | 能看到 processing→completed | 作废（同上） |
| D4 | 本地任务历史 + 出纸确认 | FR-505,507 | S5 | 2 h | UI 永不宣称"打印成功" | 作废（同上） |
| D5 | 通道切换（系统 ⇄ 直连） | FR-402 | S5 | 1 h | 同一份 PDF 两条通道都能走 | 作废（同上） |

## Epic E：实验与验证

| ID | 实验 | 结论 | 状态 |
|---|---|---|---|
| EXP-1 | 系统打印是否保矢量 | **保矢量**（手机打的与电脑控制组基本一致）→ A1 锁定 | ✅ 完成 |
| EXP-2 | PdfBox-Android 真机读写 200 页耗时/内存 | — | pending（S3） |
| EXP-3 | JPEG 原始字节 DCTDecode spike | — | pending（S4） |
| EXP-4 | Android 15/16 本地网络权限对 IPP/mDNS 的影响 | — | pending（S5；GT80 = Android 15） |

---

## Sprint 队列

| Sprint | 包含 story | 增量（Demo） | 试纸 | 前置 |
|---|---|---|---|---|
| **S1-P0** | A1 A2 A3 A4 | `layout-spec.md` + 12 黄金基准 + `verify.sh` 绿 | 0 | `git init`；装 JDK21+Gradle |
| **S2-P0b** | 基准 v2（G13–G19） | 19 条基准 + 清单单一来源 | 0 | ✅ done（2026-12-06，hash v3 `8a0fdee9…`）|
| **S2-P1a** | 接口契约收敛（review B3/B4/B5/C2/C7/N2） | `:core` 失败/校验/自定义纸/策略四件齐，S2-P0 gate 仍 22/22 | 0 | ✅ done（2026-12-06，`verify.sh S2-P1a` 12/12；注入 ①–⑪ 见 `tmp/S2-P1a.inj*/`）|
| **S2-P1b** | A6 + loader 面 | `nupcli --up 4 --trim` 产物与 `nup.py` 页数/页尺寸/placement 一致 | 0 | ✅ done（2026-12-06，12/12；对拍 6 组 0 差异，档 1e-6）|
| **S2-P1c** | A7 | 3 张样张（2 页版 / 4 页版横 / 发票裁白边）纸上正确 | ≤3 | ✅ **done**（2026-12-06，6/6，job 13/14/15，用户目视四问通过）；S2 额度 3/3 用满 |
| **S3-P2a** | C1 C2 C3 C6（+设备侧 PDF 管道） | `adb install` 后自检广播：设备端 `plan.json` 与 Linux 端 **226 字段 0 差异** | 0 | ✅ done（2026-12-06，`verify.sh S3-P2a` 8/8）|
| **S3-P2b** | C4 C5 | 手机上点打印 → 出纸；「选 PDF → 选版 → 点按钮 → 出纸」整链成立 | ≤5（**实打 6，超 1**）| ✅ done（2026-12-06，`verify.sh S3-P2b` 6 发射 5 绿 1 红，红=纸超额）|
| **S4-P3** | B1 B4 B5 B6 | 12 张发票 → 3 张 A4 贴票 | ≤5 | S3 done |
| **S5-P4** | D1–D5（作废）+ 多选 PDF/照片 + 发票模板 + dpi 提示 + 设备裁白边 | 手机多选 12 个文件 →「发票」→ 预览 → 系统打印服务 → 3 张 A4 | ≤3（实打 3）| ✅ done（2026-12-06，`verify.sh S5-P4` 9/9；D1–D5 自写 IPP/jmDNS 作废）|
| **S6-P5a** | 应用图标（自适应 + monochrome + 5 档旧版回退；概念 A「纸 + 2×2 四块、左下强调色」） | 桌面/最近任务/深色桌面都是新图标 | 0（屏幕侧）| ✅ done（2026-12-05，`verify.sh S6-P5a` 4 发射全绿 skipped 0；`S5-P4` 回归 9/9；commit 3544773 + a38e5d3）|
| **S6-P5b** | 主题 token（light/dark 两套）+ `Scaffold` 骨架（打印按钮进 `bottomBar`）+ 卡片化 + 四条契约文案抽 `strings.xml` | 深/浅色下都能一眼看清「选了什么/算出什么/下一步点哪」，且打印按钮不再靠滚 | 0（屏幕侧）| ✅ done（2026-12-05，`verify.sh S6-P5b` 5 发射全绿 skipped 0；`S6-P5a` 4/4、`S5-P4` 9/9 回归；commit 02320aa + 8316c03）|
| **S6-P5c** | 控件重排：档位/页序 `SegmentedButton`、发票 `FilterChip`、纸名 `ExposedDropdownMenuBox`（9 项）、裁白边 `ListItem`+`Switch`、空态、内联提示、≥48dp、edge-to-edge insets | 主流程三次手点、一眼看清当前选择，底部不再有灰条/按钮不再贴屏幕底 | 0（屏幕侧）| ✅ done（2026-12-08，`verify.sh S6-P5c` **8 发射**全绿 skipped 0；上游 `S6-P5b` 5、`S6-P5a` 4、`S5-P4` 9/9 回归；commit 5ee3f46 + cdc281d + ed916ee）|

**待确认（不阻塞）**：Q12 已关闭（文件用共享目录 copy 到手机，不做 App 内传输）；
EXP-4 需要 GT80 的 Android 小版本号（已知 Android 15）。

## S1 遗留 → S2 开工前处理（verify r2 登记，2026-12-04）

| # | 事项 | 出处 | 归属 |
|---|---|---|---|
| 1 | `output_given` 手工嗅探 argv 有低危误报：文件名以 `-o` 开头且写在 `--golden` 之前会误判"给了 -o"（fail-loud，不产生半截基准）。改 `ap.parse_known_args()` 或只检查 `--golden` 之前的 token | `nup.py:678`；`tmp/vr3/` 探针 2 | S2-P1b（与 `:cli` 的 argparse 等价物同批）|
| 2 | `--label slot` 打印 `slot {i+1}`（枚举序号），与 `--golden` 导出的物理格号 `r*cols+c` 不一致 | r1 裁定遗留 | S3（UI 前统一） |
| 3 | `:cli:compileKotlin` 现为 `NO-SOURCE`（`cli/` 无源码），判据只要求该行存在；`:cli` 真写代码后自然变真执行 | verify r2 §4 | S2（无需动作） |
| 4 | 规格效力类型表（`锁基准语义` / `锁引擎行为` / `锁基准未被编辑`）是 S2 Kotlin 单测的复用依据，照表实现，不许照抄"已机械执行"这句笼统话 | brief §6.1；layout-spec §6-I6/§9.5-3 | S2-P1a（补第四类「锁字面量行为」）|

## S2-P0b 基准 v2（锚点升版，verify r2 的选题；纸张 0）—— ✅ **已交付**（2026-12-06，hash v3 `8a0fdee9…`，gate 22/22）

> 收尾说明：本段无 `S2-P0b.retro.md`（DoD 的 retro 形状未产出），结论已在 `tmp/reports/S2-P0b.ledger.md`
> 与 `docs/decisions.md` 逐条落盘；缺口登记为流程债，**不再补跑 retro**（补跑只会在结论已固化后再派一个 child）。
> 下面第 2 条 `--up 3` 已被 verify r1 的 B-2 换掉（非规格档位不入库基准），实际入库的是 `a4doc.pdf --pages 1-6 --up 6 --order down`。

加这些端到端用例**必然打穿** `golden_baseline_hash`（v1 `bdc49f87…` → v2 `17a2d818…` → **v3 `8a0fdee9…`**，见 decisions 2026-12-06），所以单独成段：
同一 commit 里改 `tools/verify.sh` 的写死常量 + `docs/decisions.md` 记升版理由 + 旧值留档。

1. `--paper a4 --up 1 --allow-upscale`（`cap=+∞` 路径，scale>1）
2. `--paper a4 --up 3 --order down`（奇质数 ⇒ 只允许 1×3/3×1，最能证伪整除判据写错）
3. `--paper a4 --up 4 --margin 0`（顶格退化；`2·margin` 漏乘只在 0 上暴露）
4. `--paper a4 --up 2 --reverse`（loader 页序面，S2-P1 复用同一派生逻辑）
5. `--paper a4 --up 4 --orientation landscape --rotate auto --trim`（非零原点×横排×旋转叠加）
6. `--paper a4 --up 4 --orientation landscape --gutter 6`（gutter × 强制方向）
7. `a.pdf b.pdf c.pdf --up 6`（3 文档跨文档分块；现有最多 2 doc）

---

## S2-P0 review 带出的债（2026-12-06，verdict=request-changes；B1/B2/N4 已在收尾内修完）

**归 S2-P0b（基准 v2，加用例之前）—— ✅ B6/N1 已在 S2-P0b 交付**
- ~~**B6**~~：把"恰好 12"从散落的 ≥8 处硬编码收成**单一来源**（`GoldenRunner.kt:536`、`verify.sh` 多处、
  `gen_fixtures.sh:71`、`nupgeom.py:381`）。不收：加一条基准要改 8 处，漏任一处即**假绿**。
- **N1**（比"扩 SYNTH 纸名"更省的一条）：`nupgeom_parity` 合成轨从 `{letter}` 扩到全 9 纸名，
  约 15s 门禁时间；否则纸名表 5 份里 `nup.py`/`nupgeom.py` 的 7 个纸名改了不红。

**归 S2-P1（开工第一个 commit 之前必须裁定，否则 `:cli` 会被迫现编胶水层）—— ✅ 2026-12-06 全部裁定，见 `docs/decisions.md` 同日行 + `docs/briefs/S2-P1a.md**
- **B4**：`LayoutEngine.plan()` 恒传非空 warnings ⇒ §7.1 的 CLI 抛错分支**产品不可达**；
  `--one-to-one` 塞不下时 Kotlin 出 PDF+warning、`nup.py` `exit 1` 无产物 ⇒ 对拍必撞一次结构分歧。
  二选一：`plan(..., oneToOnePolicy: OneToOnePolicy = WARN)`，或把决策移给 `:cli`（那就要把
  `trim/reverse/oneToOne` 从 `LayoutSpec` **搬出去**）。
- **C2/B4**：`NoLayoutException` 一型装三义（未知纸名 / 候选全灭 / 1:1 放不下）且是未受检异常、
  消息不可判别 ⇒ 改 `LayoutFailure(code, message, cause)`，三个 code 需在 §7.2 闭集里登记。
- **B5/C6**：`:core` **零输入校验**（`grep require` = 0）。`widthPt=0` 时 `nup.py` 崩、
  **Kotlin 静默产出"成功"的 0 尺寸空白版面**（§13.2 空白纸事故同族）；`rotate=45` 两份静默。
  另：§1.3 越界保护在 Kotlin 侧**无处安放**（`SourcePage` 只带已决策矩形），`spec.trim/trimInsetMm/reverse`
  是引擎永不消费的字段，`trim-inactive` code 因此**不可能被产生** —— 建议写成 `:core` 纯函数
  `resolveSourceRect(mediaBox, inkBox, insetPt)`，好让现有 runner + 字面量机制直接锁它。
  `PRINTER_MAX` 校验规格里写"必须被校验"但三份实现全无，且按字面会**拒掉引擎自己产出的每个横向版面**
  （A4 横 x=297mm > 216mm）⇒ 要人裁定：按 pt 还是按纸名、横向是否豁免。
- **B3**：`implementation-plan.md §2.1` 标着「**P0 冻结**」的接口与交付代码有 **8 处漂移**，
  无 decision、无判据。最贵的一处：`PageSize(widthMm,heightMm)` 被 `paper: String` 取代 ⇒
  **自定义纸张（FR 里 32K 的唯一出路）在三份实现里既无表达也无 oracle**；`Plan.equivalentFontSize`
  （**FR-225 = M**）未实现。裁定方式：逐条"采纳代码形状"写进 decisions，或按文档补代码，**不许两套并存**。
- **C7/N2**：harness + `main()` 在 `core/src/main/`（现状 GoldenRunner 913 行 / Json 205 行，含 contract 段；568/709 都是旧数）（`core_purity` 的 import 白名单因此
  从不断言"`:core` main 零 I/O"），且与 `LayoutEngine.kt:8` 的"没有 CLI 壳"KDoc 打脸；
  新建 `core/src/gate/kotlin/` source set，`core_purity` 的 root 保持审 main。`r6` 降 `internal`
  或改名 `GoldenQuantizer`（它是基准侧量化器，S3 很可能被顺手拿去四舍五入 mm 显示值）。
- `:cli` 只准调 `plan()`；`solveSheet/planGroups/cellsFor/physicalSlot` 降 `internal`
  （`solveSheet` 返回的 `sheetIndex` 是内部约定的 0，1-based 由 `plan()` 统一加）。
- 效力表加**第四类**：「锁字面量行为（合成输入）」——7 条新判据的效力正是这一类，
  现在只活在 `verify.sh` 注释里；不写进文档，下一段就会把 `gutter_literals` 读成"基准已覆盖"。（S2-P1a）

**S2-P1b 剩余债（review.1 的 P2，全部不修，理由：0 blocker 且都属加固）**
- 判据 6 有 10 行重复执行（`verify.sh:3227-3236` 与 `:3244-3253` 逐字相同，第一对被覆盖）→ 删前者。
- `launcher_gate` 自身 fail-open：python 只有 `json.load` 有 try，`int()`/`getmtime()` 抛异常 → 空串 → 判据 5–9 照跑（当前不可达，属加固）。
- mtime 取整留「同一秒」假绿窗口（`:2872/:2881` 的 `int()` + 严格 `<`）→ 改 float 比较。
- 判据 6 绿 detail 说「两边都恰好 6 分量」，实际 `CM_RE` 固定 6 组、只有 plan 侧那条会咬 → 文案收口。
- CBOX 组只覆盖 CropBox≠MediaBox，**没覆盖 MediaBox 原点非零**（`PdfBoxImposer.kt:44` 的注释断言无样本）→ 生成样本时把 MediaBox 平移到 `[10,10,605,852]`。
- 加密 PDF（`InvalidPasswordException`→rc 2，无中文说明）、`--up 3/8/16` 被 `:cli` 拒（照规格办）、gs 无 `%%BoundingBox:` 时 rc 2 的归类：归 S3/P1c 再论。

**S2-P1a 剩余债（P2/P3，本段不修，P1b 开工时处置）**
- `internal_decl_check` 仍有声明匹配绕过口：`private inline fun plan(` / 修饰符独占一行都不产生 hit；`MUST_PUBLIC` 缺 absent 检查（删入口不红，只靠编译断裂间接红）。修法：先找 `\b(fun|val)\s+name\b` 再查该行/前一行任意修饰符，且要求恰好 1 个声明命中。
- THROW 的 code 分类只覆盖 `planGroups` 的 `buf.isEmpty()` 一个抛出点：混合尺寸（`[100×100mm, A4]` + `up=4` + 1:1 + THROW）尾部单页落 `solveSheet` → `no-layout`，而用户可见条件同一个。P1b 收成共用 helper 并补判据 2 第 6 格。
- `core_main_purity_io` 的 ④ 不含 Kotlin `print(`（brief §6 清单未列，detail 已收敛措辞）；`verify.sh:1956/2424` 块注释仍写"main 零 I/O"。
- KDoc 错字「桦不下」（`LayoutModel.kt:122-124`、`LayoutEngine.kt:386`）；`custom_paper_literals` 不回显输入 spec。

**归 S2-P1b**
- `gradle_skeleton` 要给 `:cli:compileKotlin` 加**非 NO-SOURCE** 要求（现在只要有一行就放过"没源码"）。
- loader 面（§10 已登记引擎零覆盖）：`LayoutSpec.reverse` 与 `--pages` 必须被 `:pdfbox` 消费，否则 `reverse` 是死字段（S2-P1b 的判据里点它）。
- **`/Rotate` 归一化**：`:core` 只收 0/90/180/270（闭集），loader 必须先 `((r % 360) + 360) % 360`（`nup.py:153` 做 `% 360`，否则 450/−90 会炸）。
- **`ink == null` = 不裁** → `resolveSourceRect` 返回 media 本身；只有 ink 非空但越界/退化才 `null` + `trim-inactive`（decisions 2026-12-06）。
- 上面「S2-P1a 剩余债」前两条在 P1b 一并处置（它新建的 `:cli` 判据就建在这两把锁上）。

**归 S3（含一条要问用户的 D 级）**
- **N3**：UI **不**按 FR-204 字面给三值方向按钮——强制方向在目标函数上被 AUTO 弱支配
  （候选集包含 + 严格 `>` ⇒ 字号永远赢不了），对发票/文档 4 档是 48.1%→34.0% 纯负收益；
  改「只用纵向纸」开关 + FR-225 等效字号读数。**引擎三值与 `OF-*/LO-*` 判据全部保留**（隐藏控件 ≠ 删能力）。
  **该决策的真值是 S2-P2 对 §8「横向 MediaBox → 转 90°/被裁（高）」那行的纸上确认** ⇒ 把这个依赖写进 `implementation-plan.md` 的 S3 段。

**只做记录不修（R1①–⑥）**：正方形纸去重在产品可达输入上永不到达（9 纸名无一为正方形，S2-P1 的自定义尺寸会第一次让它可达）；
`plan()` 从未在非 a4/letter 纸上被任何判据跑过；`:core` 文案硬编码中文+`mm`+`%.1f`（HALF_UP）而 Python 是 HALF_EVEN；
`r6(NaN/Inf)` 抛异常而 `Json.write` 把 NaN 写成 `null`；`LayoutModel.kt:24-28` 那句"换写法会在 1e-9 档抖位"是**未经证实的数值断言**
（字面量层比对档 1e-6，比它声称的危险档粗三个数量级 ⇒ 该保护在字面量层不存在）；`nup.py:683` 行号已漂 + 文件名以 `-o` 开头会假阳。


**S2-P1c 遗留债（review.0 的 P2，全部不修）**
- 判据 4 的闸门负控制不自证：`verify.sh:4033-4034` 丢弃 gs 的 rc/输出、`:4081-4087` 只要求"被拒" ⇒ gs 崩了也能绿（本轮不是假绿，`print-gate.tsv` 第 4 行是真空白页拒绝）。修：先断言 blank.pdf 非空且 1 页，并要求拒绝文案含"墨迹"。
- 嵌套超时额度自上而下递减：`:3726/:3741` 300s 包 S2-P1b，而 S2-P1b 的 gradle 用 600s、其内层又 300s 包 P1a → 慢而合法的一轮会在最外层被 124 砍（fail-loud）。修：子 gate 抬到 900s。
- 判据 5 的 job↔台账行匹配松：`:4165-4168` 只要求 job 数字出现在任意一条 S2-P1c 行，不比对 `rec[1]` 与样张路径（真正的锁是 plan-json sha256，可靠）。修：匹配行须含样张 label 且路径相等。
- 逐格 `std>8` 只否证"整格全白"，不能证明内容对；必须配 `fitsInCell=True` + `scale ≤ 1.0`（已配）。
- 台账 `已用` 总数与表格求和差 2 张（早期 job 1–3 那次 0 张未出纸的写法）。

**S3-P2a 剩余债（review.2 的 P2，全部不修）**
- `verify.sh:4462` 新鲜度第二条只挡空串：设备 `date` 吐非数字时 `[ -lt ]` 返回 2 ⇒ fail-open（同函数别处都做了数字严校）。修：加 `grep -qE '^[0-9]+$'`。
- 时钟比较无 slack：绿轮余量仅 2 s（装机距构建 4 s），设备慢 1 s 就误红。修：`-lt` 改 `-lt (mtime - 5)` 或按 |skew| 放宽。
- 判据 6 的页数断言是自指（"页数 = 本轮 plan 版数"），brief 字面写的是"页数=1"。修：两者都断。
- `installed_path` 只取 `pm path` 首条（今天 `installed_n=1`）；split APK 会漏。
- 亚秒窗口：Receiver 先写文件再 `Log.i`，gate 先 poll 再 `logcat -d` ⇒ 极短窗口误红（fail-closed）。

**S3-P2b 交付与债（2026-12-06）**
- 交付：`:app` 预览（PdfRenderer，限高 360dp）+ `PrintDocumentAdapter`（按 `pages` 真切页）+ `PrintManager` 真打；演示路径由用户在真机点出纸确认（job `S3P2b-out-20261204-204935`）。
- **纸超额 1 张**：实打 6（校准 1 + S1 1 + 用户自测自选文件 3 + S3 样张 1），额度 5；责任在宿主（按钮自测阶段未先锁额度）。判据 5 因此**永久红**，是诚实的红。
- 判据 4 = 对账型（label 存在 / `creation_time` 逐字相等 / 未出纸行 `paper=false`）；**不做活体探针**（D9）。环境前置两次尝试均撤回（D10）——依赖"屏幕亮着/界面在前台"的证据不可机械化。
- 债：① 用户自选文件路径上判据 4 绑不到字节（产物被后续引擎跑覆写，只能用 `dumpsys` 的 `document_info` 声明）；② 残留 queued job 无法机械清理（`getPrintJobs()` @hide、无 `cmd print`）；③ `c1/d` 注入轮出现设备侧间歇红（残留 job 与 `am broadcast` 争前台），已记原因未修；④ D8 的 `uiautomator dump` 自证未补（用户实机点出纸已确认，无新信息）。

**S4-P3 的债（2026-12-04）**
- **app 侧的「多选图片 + 发票模板」没做**：模板要写 `trim=true`，与裁定 D3-A（设备侧没有裁白边的尺、`AppPdfLoader` 对 trim 抛 IOException）直接冲突 ⇒ 现在做出来是个必失败的按钮。要么先给设备侧一把裁边尺（`pdfbox_module` 那条禁令只挡 `java.awt`/图像 IO，gs 在设备上不存在 ⇒ 需要自己的 ink 盒实现），要么让模板在设备上只套 `up/paper/order` 三个字段并明确告诉用户裁边不可用。
- **PNG 的「解码 → `/FlateDecode` 重编码」腿没做**（H3 的另一半）：`:pdfbox` 的 main 不许图像解码库。桌面侧要做得先决定「用哪个解码器、算不算违反 pdfbox_module」；设备侧对应物是 `BitmapFactory`（属于 `:app`）。现状 = 认得 PNG 但 `rc 2` 人话拒绝（不静默）。
- **注入格 b 的单名期望做不到**（brief §6.1）：把 1:1 改成缩放 ⇒ `S2-P1b` 的 `plan_json_parity`（C5 格）与 `cli_exit_codes` 同时红 ⇒ 一路传导到本分支的 `s3p2b_gate`。下一段若还要注入 1:1，期望红集合要预先写成两个名（原文：`tmp/S4-P3.inj/b.redset.txt`）。
- **`Android/data/<pkg>/` 下现造子目录再 `adb push` ⇒ app 读不到**（S4-P3 纸腿现场）：新目录属 `shell`、mode 2770，自检广播当场 `selftest rc=2「文件不在盘上」`；推到已在用的 `…/files/in/` 就正常。修法：脚本一律推 `files/in/`（或先让 app 自己建目录）；别在 `Android/data` 下现造目录再 push。
- **注入还原后必须立刻重编 launcher**（S4-P3 注入轮）：`cp` 还原源码但没重跑 `:cli:installDist` ⇒ 之后的手测读到的是**注入版二进制**（今晚 `--preset invoice` 打出 `up=2`，被当成代码 bug 追了一轮）。修法：还原 = `cp` + `cmp` + `./gradlew --rerun-tasks :cli:installDist` 三步连做；`verify.sh` 的 S4-P3 分支已经在 gate 开头自己重编（判据 2/4/5 前的 launcher 新鲜度闸门），但**分支外**的手测没人守。
- **产品级改进（不是 bug）：某格有效分辨率低时要提示**（S4-P3 纸面 2026-12-04）：12 张发票 → 3 张 A4 的纸面结论是「都可以，3、6、9、12 稍微不清楚，不过字能认清」——点名的四张正是图片输入（源图 0.16–0.19 MP），版面后有效分辨率只有 **92.8…99.7 dpi**（算法：`px→pt 1:1` 记源页 ⇒ 原生 72 dpi 假设，缩放 s 后 = 72/s dpi），而矢量那 8 张没有这个上限。要做的不是修管线（直嵌 `ratio=1.0000`、字节一个没丢），而是**在排版结果里把「这格是照片，原图只有 X×Y，放大/缩小后约 Z dpi，可能要换高分辨率原图」告诉用户**（阈值建议 200 dpi，与 layout-spec 的字号可读性并列成为第二个「能不能看」的提示）。做在哪一面：`:core` 已有 scale/eff 尺寸 ⇒ 数字现成，缺的是提示文案与 UI 位置；判据怎么写（断言什么才算「提示到位」）还没想好 ⇒ 先记账不动手。

**设备/桌面两条裁白边尺的旋转盲（2026-12-06，S5-P4 修复轮实测，不修只登记）**
- 症状：gs 的 `%%BoundingBox:` 对 `/Rotate≠0` 的页报的是**显示方向**坐标（A4 纵页 rot90 时宽高变成 841.89×595.28），而 `:pdfbox` 的 `gsBBoxes()` 把它当页用户空间用 ⇒ 桌面 `nupcli --trim` 在旋转页上**不可信**：rot90 的盒越出 MediaBox ⇒ `resolveSourceRect` 判退化 ⇒ 退回整页 + `trim-inactive`；rot180/270 的盒恰好落在 MediaBox 内 ⇒ **不报警、静默裁错区域**（实测 inv-01 的 rot180/270 件：源矩形取成 10.17,10.17 那一块，正确应是 13.68,487.06 那一块）。
- 影响面：桌面产物（`:cli`/`nupcli` 的 `--trim`）在带 `/Rotate` 的页上要么没裁、要么裁错；设备侧不受影响（`AppInkTrim` 渲的是显示方向位图、按同一个 `/Rotate` 折回用户空间，评审 B1 修复后已换轴）。
- 附带：`verify.sh S5-P4` 的 trim 轮因此**不能**拿 linux plan 的同页格作 rot90 的对照（只能拿同内容的 rot0 孪生格旁证），判据里已写明原因。
- 修法（下一段再动，不在 S5-P4 范围）：`gsBBoxes()` 读页 `/Rotate`，把显示方向盒按 90/180/270 转回用户空间再交给 `resolveSourceRect`；或改用与旋转无关的尺。

**S5-P4 交付与债（2026-12-06）**
- 交付：手机端多选 PDF+照片（JPG `/DCTDecode` 原字节、PNG/WebP `/FlateDecode` 无损）+「发票」模板（up4/a4/across/trim=true、显式参数优先）+ 照片 dpi 提示 + 设备侧裁白边；`verify.sh S5-P4` 9/9，交付样张 3 张（用户目视正常）。
- 债：① HEIC 未在本机验证（分流已接 `heic/heif`，能不能解由机型决定，解不出走人话拒绝）；② 每版渲染 200 dpi 位图约 15 MB，未做流式/限页优化；③ `S3P2b-` 历史 label 已改成 `NetworkPrint-`（旧 job 仍留在 dumpsys 里，历史事实不改）；④ 设备 trim 与桌面 gs 两把尺差 0.003，只由 `device_trim_no_content_cut` 兜底。

**S6-P5a 交付与债（2026-12-05）**
- 交付：`mipmap-anydpi-v26` 自适应图标（foreground/background/**monochrome**）+ 纯 vector 前景 + 5 档 PNG 回退（48/72/96/144/192，圆版同）+ `tools/gen-icon.sh`（唯一 SVG 源 → 产物；宿主重渲 5 档与入库产物逐字节相同）+ manifest `icon`/`roundIcon` 两行；`verify.sh S6-P5a` 3 名 + `gate_contract`，两格注入均只红 `{ui_icon_set}`。
- 债：① **深色桌面不翻墨是产品决定**（`#131413` 底 + `#1F2422` 墨实测对比 1.17:1，四块中三块糊掉 ⇒ 纸面在两种模式下都取 `#FBFAF8`，对比 ≈15:1）；将来若要深纸，**必须同时出 `drawable-night/ic_launcher_foreground.xml` 浅墨前景**，只改背景色不行。② 桌面/最近任务的**人眼证据未能机械取得**（Termux 前台、抽屉首页不含该图标），只剩 `aapt2 badging` 5 档非空 + 像素预览。③ 判据教训：裸词 `"monochrome" in txt` 会被注释假绿 ⇒ 已收紧为查 `<monochrome` 元素。

**S6-P5b 交付与债（2026-12-05）**
- 交付：`ui/theme/{Color,Type,Theme}.kt`（token 逐值对 `ui-plan` §3.1 的 10 行/套；不启 dynamicColor）+ `Scaffold`（topBar 标题/副标题、bottomBar 打印按钮 + printNote、内容区滚动卡片）+ `strings.xml` 四条契约文案逐字搬迁 + `themes.xml` `windowBackground`。判据 4 名（+gate = 5 发射），三格注入红集合均精确命中。
- 债：① **截图判据口径**：`light-idle`/`dark-idle` 两张实际是 Termux/桌面，不是 app（宿主机检发现），人眼证据只有 result 两张可信；下次取证要先断言前台包名再截。② `dynamicColor` 扫描面只有 3 个 theme 文件 + `MainActivity.kt`，别处引入抓不到。③ `ui-plan` §3.1 提的 `statusBar`/`navigationBar` 色未加（brief 未要求），留 P5c。④ 本轮 child **自己修了 3 处新判据的自身 bug**（trailing-lambda 括号、bottomBar 注释首命中、strings.xml 注释假绿）——判据与实现同批诞生时，这种自咬几乎必然发生，注入格是唯一兜底。

**S6-P5c 交付与债（2026-12-08）**
- 交付：`Button(onClick = { })` 假装选中 **0 处**（档位/页序 `SingleChoiceSegmentedButtonRow`、模板 `FilterChip`，都用 `selected` 参数）；9 个纸名进 `ExposedDropdownMenuBox`（名字唯一来源 `PAPER_NAMES`，选完自动关）；裁白边 `ListItem` + `Switch` 真回写 `trim`；空态只渲染文件卡；`notice`/`printNote` 包 `Surface`；`enableEdgeToEdge()` + `contentWindowInsets = safeDrawing` + `bottomBar.navigationBarsPadding()` + `topBar.statusBarsPadding()`（**D-1**）；`bottomBar` 上 8/下 12dp、滚动区收口 8dp（**D-2**）。
- 真机反馈闭环：用户报「底部灰条 + 按钮贴底 + 按钮上方留白宽」→ 判定 `targetSdk 36` 强制 edge-to-edge 的系统 scrim（截图底部主导色 `#979695`）→ 三处 insets 修复后同位置变 `#FBFAF8`/`#FFFFFE`（dark `#0B0C0B`）；标题压状态栏（`topBar` 不吃 Scaffold inset）一并修，深色行段实测标题起点 y=138px（状态栏 90px + 12dp）。
- 债：① `ui_dropdown_closes` 是**同行子串匹配**，lambda 内放 token 或多行写法会假红/薄弱（当前代码正确）；② `ui_paper_dropdown` 的 9 项是**逐条写下标**（判据要求源码内 `DropdownMenuItem(` 计数 == 9），item 多的控件这种写法会退化；③ 本轮截图仍只有 `light-result`/`paper-open`/`dark-result` 三张可用，idle 两张未重拍；④ 设备 `MANAGE_EXTERNAL_STORAGE` 被系统收回 ⇒ `/sdcard/Download` 变 EACCES，child 改走 app 内部目录；以后推样本要先重新授权。
