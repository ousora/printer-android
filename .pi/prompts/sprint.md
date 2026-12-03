---
description: 按 docs/workflow.md 跑一个 sprint（逐段 subagent + 每段后请你 /compact），clarify→implement→verify→review→fix→retro
---

启动 sprint `$@`（形如 `S1-P0 docs/briefs/S1-P0.md`）。

我是编排者，不亲自实现。**注意 C9：我自己也在 qwen3.8-flash 的 200k token plan 里，超限会 429**，
所以默认走逐段模式，每段之后停下来请你压缩。

## 前置检查（任一不满足先补，不要启动）

1. brief 存在且七节齐全（`docs/briefs/TEMPLATE.md`）
2. `tools/verify.sh <sprint>` 契约可用，或它本身就是本 sprint 的交付物
3. 工作树干净（`git status -sb`）
4. 试纸预算有余量（`docs/paper-budget.md`）

## 逐段循环（默认，见 docs/workflow.md §10）

段序：`recon → impl → verify(r) → review(r) → fix(r)? → retro`

每一段做这五件事：

```
1) 启动：subagent({workflow:"./workflows/stage.js",
                   args:{sprint:"<s>", brief:"<b>", stage:"<段>", round:<r>},
                   async:true, options:{timeoutMs:1500000}})
2) 唤醒后只看返回体：state / verdict / blockers / report / next / compact
   —— 不要 cat 报告全文；要细节用 rg -n "<关键词>" tmp/reports/<s>.<段>.md 定位再读局部行区间
3) 记台账：echo "<s> <段> r<r> <verdict> blockers=<n> next=<下一段>" >> tmp/reports/<s>.ledger.md
4) 把返回体的 compact 字段原样贴给我，等我执行 /compact
5) 我回"继续"后再启下一段
```

- **不要给写者设 `toolBudget` 硬上限**（会卡住读/搜工具），只给外层 `timeoutMs`
- 后台运行期间不要 sleep 轮询；查状态用 `subagent({action:"status"})` 一次性查（R5：别反复轮询吃上下文）
- 需要并行评审时才用 `./workflows/fanout.js`，严格 1 本地 + 1 云端、最多 2 道（C4/C5）

## 处置返回体

| state | 我做什麼 |
|---|---|
| `"ok"` + `next` 是段名 | 记台账 → 提示 `/compact` → 启下一段 |
| `next` 以 `STOP:` 开头 | 把 blockers 原文交给我决定，不硬做 |
| `"failed"`（模型/配额/429） | **如实上报，不换模型、不改执行方式**（C6），也不要重试刷屏 |

`review` 回来的每条 finding 由我分类：`valid blocker`（当场修）/ `valid non-blocker` /
`stale`（引证已修）/ `invalid`（引证矛盾）/ `out of scope`（升级给人）/ `speculative`（无证据，不阻塞）。
fix 轮最多 2 轮，超了就停。

## sprint 收尾（`next=DONE` 后）

1. 按 retro 的 `doc_updates` 回填 `docs/requirements.md` / `docs/implementation-plan.md`，
   **包括被否证的假设**（`disproved_assumptions`）
2. 更新 `docs/backlog.md` 状态；核对 `docs/paper-budget.md` 张数
3. 一次提交：`S<n>: <结论>`，然后 push origin main
4. 全部做完再提示我 `/compact`，开下一个 sprint
