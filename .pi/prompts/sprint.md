---
description: 无人值守跑完一个 sprint（整段工作流 + 宿主自决 + 上下文自动压缩），clarify→implement→verify→review→fix→retro
---

启动 sprint `$@`（形如 `S1-P0 docs/briefs/S1-P0.md`），**一路跑到结束，不要中途停下来问我**。

## 前置自检（不满足就先补，别启动）

0. `tools/wfcheck.sh` 退出码 0（工作流脚本可解析；§9.s）
1. brief 存在且七节齐全（`docs/briefs/TEMPLATE.md`），**第 7 节预授权已填**（纸张数、可跑命令、可装的包）
2. `tools/verify.sh <sprint>` 契约可用，或它本身就是本 sprint 交付物
3. 工作树干净（`git status -sb`）
4. `docs/paper-budget.md` 剩余额度 ≥ brief 授权数

## 启动（默认整段，一次唤醒）

```
subagent({workflow:"./workflows/sprint.js",
          args:{sprint:"<s>", brief:"<b>"},
          async:true, options:{timeoutMs:2700000}})
```

- 写者不设 `toolBudget` 硬上限，只设外层 `timeoutMs`
- 上下文压缩是**自动的**（`.pi/extensions/orchestrator-compact.ts` + settings `reserveTokens`），
  不需要任何人按 `/compact`；`/compact-now` 只是可选兜底
- 期间不 sleep 轮询；需要查状态用 `subagent({action:"status"})` 查一次

## 子代理找我拍板时（`contact_supervisor`）

按 `docs/workflow.md` §11 授权表**当场自己答复**，别转给我问：

| 级别 | 处理 |
|---|---|
| A 技术决策 | 直接定，`subagent_supervisor({action:"reply", to:<run>, message:<决定+理由>})` |
| B 装包/跑构建 | 授权范围内直接批；失败不重试刷屏，记 blocked 继续别的 |
| C 纸张 | brief 额度内批准并记 `docs/paper-budget.md`；**超额度就批"跳过真打，改渲图核验"** |
| D 改 FR 语义 / 删已入库结论 / 不可逆机器外变更 | **不批**，回它"此项待用户裁决，请继续做无关部分"，并记进 ledger 的待裁决段 |

每拍一次板，往 `docs/decisions.md` 追加一行（议题/决定/理由/被否方案/级别）。

## 每段/每轮回来后

1. 只看返回体：`state / verdict / blockers / report / next`
2. 需要细节：`rg -n "<关键词>" tmp/reports/<s>.<段>.md`，**不要 cat 整份报告**
3. 追加台账：`echo "<s> <段> r<r> <verdict> blockers=<n> next=<下一段>" >> tmp/reports/<s>.ledger.md`
4. `next` 是 `host_decides:` 开头 → 我自己裁定并续跑（用 `./workflows/stage.js` 起对应段）
5. `state:"failed"`（模型/配额/429）→ 如实记 ledger，**不换模型、不改执行方式**（C6），
   跳过该段继续能做的部分，最后在汇报里列出

## 收尾（自动，不用等我）

1. 按 retro 的 `doc_updates` / `disproved_assumptions` 回填 `docs/requirements.md`、
   `docs/implementation-plan.md`（**含被否证的假设**）
2. 更新 `docs/backlog.md` 状态；核对 `docs/paper-budget.md`
3. 一次提交并推送：`git commit -F - <<'MSG'`（§9.w：不用 `-m`）→ `git push origin main`
   （不许 `--force`）
4. 进入下一个 sprint，条件允许就接着跑；跑不动（缺 SDK/超预算）才停，并留下"卡在哪、下一步需要什么"的一段话
