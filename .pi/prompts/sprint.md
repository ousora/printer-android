---
description: 按 docs/workflow.md 跑一个 sprint（clarify→implement→verify→review→fix→retro），每步一个 subagent，串行
---

启动 sprint `$@`（形如 `S1-P0 docs/briefs/S1-P0.md`）。

我是编排者，不亲自实现。按 `docs/workflow.md` 执行：

1. 先确认 DoR：brief 文件存在且七节齐全；`tools/verify.sh` 契约可用；工作树干净；试纸预算有余量。
   不满足就**先补 brief/前置**，不要启动工作流。
2. 用工作流脚本跑（一次一个 subagent，模型固定本地 llama.cpp，见 workflow.md §0 C2/C3）：

   ```
   subagent({
     workflow: "./workflows/sprint.js",
     args: { sprint: "<sprint>", brief: "<brief 路径>" },
     async: true,
     options: { timeoutMs: 2700000 }
   })
   ```

   不要给写者设 `toolBudget` 硬上限（读/搜工具会被卡住），只给外层 `timeoutMs`。
3. 需要并行评审时才用 `./workflows/fanout.js`，严格 1 本地 + 1 云端、最多 2 道（C4/C5）。
4. 后台运行期间**不要 sleep 轮询**：完成会自动唤醒；查状态用 `subagent({action:"status"})` 一次性查。
5. 工作流返回后由我处置：
   - `state:"needs_decision"` → 把 blockers 原样交给我决定，不硬做
   - `state:"verify_failed"` / `"review_blocked"` → 看 blockers，分类（valid blocker / stale / invalid / out of scope）后再决定要不要追加一轮
   - `state:"failed"`（模型或配额问题）→ **如实上报，不换模型、不改执行方式**（C6）
6. `state:"done"` 之后：按 retro 的 `doc_updates` 回填 `docs/requirements.md` / `docs/implementation-plan.md`
   （含被否证的假设），更新 `docs/backlog.md` 状态，核对 `docs/paper-budget.md`，然后一次提交：
   `S<n>: <结论>`。
