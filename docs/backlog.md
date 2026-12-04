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
| A5 | `LayoutEngine`（Kotlin 直译 `:core`） | FR-201~219 | S2 | 6–10 h | 黄金 12/12 数值一致（**分层容差**，layout-spec §2.1：`scale`/`ctm[0..3]` 1e-6、`rect`/`src*` 5e-6、cell 几何 1e-5、**`ctm[4]/ctm[5]` 1e-4**、`-0.0` 按数值比） | ready（依赖 A4） |
| A6 | `:pdfbox` 共享源码 + `:cli` 矢量拼版 | FR-215 | S2 | 4–6 h | CLI 产物页数/页尺寸/placement 与 `nup.py` 一致 | ready（依赖 A5） |
| A7 | 真机样张 3 张（2 页版 / 4 页版横 / 发票裁白边） | FR-205d,222 | S2 | 1 h | 纸上方向、页序、大小正确；台账记 3 张 | ready（依赖 A6） |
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
| C1 | `:app` 骨架 + Compose 两屏 | FR-3xx | S3 | 3–4 h | 侧载能起、能选文件 | blocked：需 Android SDK |
| C2 | SAF 多选 + persistable 授权 | FR-101 | S3 | 2 h | 100 页文档不 ANR，有进度 | ready（依赖 C1） |
| C3 | 参数面板 + **等效字号提示** | FR-225 | S3 | 2–3 h | 选 9 档时显示"24pt→6.8pt" | ready |
| C4 | `PdfRenderer` 预览网格 | FR-301 | S3 | 2 h | 预览与纸面一致 | ready |
| C5 | `PrintDocumentAdapter` + `PrintManager` | FR-4xx | S3 | 2–3 h | 手机 → 对话框 → 出纸 | ready（EXP-1 已确认保矢量） |
| C6 | 失败路径人话提示 | FR-503 | S3 | 1 h | 文件被删/加密 PDF/内存不足不崩 | ready |

## Epic D：IPP 直连（v0.2）

| ID | Story | FR | Sprint | 估算 | 验收 | 状态 |
|---|---|---|---|---|---|---|
| D1 | `ipp-client 3.5.1` + jmDNS 发现 | FR-401 | S5 | 3 h | 能发现并选中 LJ2268W | ready |
| D2 | **逐属性探测**（一次一个 `requested-attributes`） | §1.3 | S5 | 2 h | 关键属性不返空（固件 bug 规避） | ready |
| D3 | 提交后**立即轮询** + 当场落盘 | FR-502 | S5 | 2 h | 能看到 processing→completed | ready |
| D4 | 本地任务历史 + 出纸确认 | FR-505,507 | S5 | 2 h | UI 永不宣称"打印成功" | ready |
| D5 | 通道切换（系统 ⇄ 直连） | FR-402 | S5 | 1 h | 同一份 PDF 两条通道都能走 | ready |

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
| **S2-P1** | A5 A6 A7 | `nupcli` 产物与 `nup.py` 一致 + 3 张样张 | ≤3 | S1 done |
| **S3-P2** | C1–C6 | 手机侧载 APK 完成一次 4 页版打印 | ≤5 | S2 done；装 Android SDK |
| **S4-P3** | B1 B4 B5 B6 | 12 张发票 → 3 张 A4 贴票 | ≤5 | S3 done |
| **S5-P4** | D1–D5 | 关掉 CUPS 也能打，且能看到 job 状态 | ≤3 | S4 done；EXP-4 |

**待确认（不阻塞）**：Q12 已关闭（文件用共享目录 copy 到手机，不做 App 内传输）；
EXP-4 需要 GT80 的 Android 小版本号（已知 Android 15）。

## S1 遗留 → S2 开工前处理（verify r2 登记，2026-12-04）

| # | 事项 | 出处 | 归属 |
|---|---|---|---|
| 1 | `output_given` 手工嗅探 argv 有低危误报：文件名以 `-o` 开头且写在 `--golden` 之前会误判"给了 -o"（fail-loud，不产生半截基准）。改 `ap.parse_known_args()` 或只检查 `--golden` 之前的 token | `nup.py:678`；`tmp/vr3/` 探针 2 | S2 |
| 2 | `--label slot` 打印 `slot {i+1}`（枚举序号），与 `--golden` 导出的物理格号 `r*cols+c` 不一致 | r1 裁定遗留 | S3（UI 前统一） |
| 3 | `:cli:compileKotlin` 现为 `NO-SOURCE`（`cli/` 无源码），判据只要求该行存在；`:cli` 真写代码后自然变真执行 | verify r2 §4 | S2（无需动作） |
| 4 | 规格效力类型表（`锁基准语义` / `锁引擎行为` / `锁基准未被编辑`）是 S2 Kotlin 单测的复用依据，照表实现，不许照抄"已机械执行"这句笼统话 | brief §6.1；layout-spec §6-I6/§9.5-3 | S2 |

## S2-P0b 基准 v2（锚点升版，verify r2 的选题；纸张 0）

加这些端到端用例**必然打穿** `golden_baseline_hash`（现值 `bdc49f87…`），所以单独成段：
同一 commit 里改 `tools/verify.sh` 的写死常量 + `docs/decisions.md` 记升版理由 + 旧值留档。

1. `--paper a4 --up 1 --allow-upscale`（`cap=+∞` 路径，scale>1）
2. `--paper a4 --up 3 --order down`（奇质数 ⇒ 只允许 1×3/3×1，最能证伪整除判据写错）
3. `--paper a4 --up 4 --margin 0`（顶格退化；`2·margin` 漏乘只在 0 上暴露）
4. `--paper a4 --up 2 --reverse`（loader 页序面，S2-P1 复用同一派生逻辑）
5. `--paper a4 --up 4 --orientation landscape --rotate auto --trim`（非零原点×横排×旋转叠加）
6. `--paper a4 --up 4 --orientation landscape --gutter 6`（gutter × 强制方向）
7. `a.pdf b.pdf c.pdf --up 6`（3 文档跨文档分块；现有最多 2 doc）

