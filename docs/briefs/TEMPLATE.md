# Sprint brief 模板（七节，缺一节 clarify 就返回 blockers）

> brief 是**契约**不是脚本：给目标、边界、证据锚点和验收方式，让角色自己选路径。
> 必须写全，因为 child 是 fresh 上下文，**看不到主会话的历史**。

## sprint
`S<n>-<阶段>`，例如 `S2-P1`

## 1. 目标（可演示的增量）
一句话说清 sprint 结束时**能演示什么**。不写"完成引擎"，写"`nupcli --up 4 --trim` 的产物与 `nup.py` 黄金基准逐数值一致"。

## 2. 范围（in scope）
列 story ID（见 `docs/backlog.md`），每条一行。

## 3. 不改什么（out of scope）
**这一节最容易被省略，也最容易造成返工。** 明确写出：不许新增的功能/依赖/抽象、不许动的文件、
不许改的期望值（例："不得为了让 verify 变绿而放宽黄金用例的容差"）。

## 4. owned files
worker 唯一可写的路径清单（其余只读）。多个 story 有交叉时，先拆分再开工。

## 5. 证据锚点
child 该从哪儿读起：文档小节号、源文件路径、样本文件、命令。
例：`docs/implementation-plan.md §2.2（7 条不变式）`、`tools/nup.py` 的 `solve_sheet()`、`tmp/slides.pdf`。

## 6. 机械验证
`tools/verify.sh <sprint>` 必须检查哪些项，输出契约见 `docs/workflow.md §6`。
写清"哪一项失败算不过"。**没有机械验证的 story 不许进 sprint。**

## 7. 预授权 + 升级条件（C9b：无人值守）

**写 brief 时就把额度拍死，别留到运行中问**——中途请示 = 打断循环 = 违约。

- **纸张**：本 sprint 允许打印 ___ 张（默认 **0**）。额度内 worker 直接打，
  打完在 `docs/paper-budget.md` 记一行；**超出额度就跳过真打**，改用渲图核验并在报告里写明"因预算跳过"。
- **可跑的命令 / 可装的包**：列明白（例：`gradle`、`pdftoppm`、`adb -s <serial> shell pm list`、
  `sudo pacman -S jdk21-openjdk`）。没列的默认不能跑。
- **可改的文件区域**：见第 4 节 owned files。
- **仍需 `contact_supervisor`**（主会话会当场答复，不停等用户）：
  规格与需求冲突、上游假设被实测否证、发现必须改 out-of-scope 文件才能推进、
  以及 §11 的 **D 级**（改 FR 语义 / 删已入库结论 / 不可逆的机器外变更）。
- **输出纪律**（C9/C10）：细节写进自己的报告文件，最终回复只给结论 + 指针 + 条数，
  不复述文件内容。报告建议 ≤120 行，超长部分写进 `tmp/` 下的附属文件并在报告里指路。
- **输出纪律**（C9/C10）：细节写进自己的报告文件，最终回复只给结论 + 指针 + 条数，
  不复述文件内容——宿主自己也在 256k token plan 里，靠扩展自动压缩（docs/workflow.md §10）。
  报告文件建议 ≤120 行，超长部分写进 `tmp/` 下的附属文件并在报告里指路。
