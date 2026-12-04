// NetworkPrint 单段执行器 —— 上下文预算模式，见 docs/workflow.md §10（C9/C10）
// 用途：断点续跑与高风险段隔离（不是用来停下来等按键）。宿主自己也在
// qwen-token-plan（qwen3.8-flash，真实上限 256k，目录申报 1M），
// 一次 sprint 的六段如果连跑，六份结果全落在宿主上下文里 → 容易 429。
// 上下文由 .pi/extensions/orchestrator-compact.ts 自动压缩；默认整段跑用 ./sprint.js。
//
// 用法（stage 顺序：recon → impl → verify → review → fix? → retro）：
//   subagent({ workflow: "./workflows/stage.js",
//              args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md", stage: "recon" },
//              async: true, options: { timeoutMs: 1500000 } })
//
// 仍然只有 1 个 child（C2），模型仍是本地 llama.cpp（C3）。

const LOCAL = "llama.cpp/qwen3.8-flash-next-iq3_xxs";
// 报告必须写**绝对路径**：runs.run 的 output 传相对路径会被重定向到
// subagent-artifacts/outputs/<runId>/ 里，仓库拿不到（2026-12-03 踩过）。
const REPO = args.repo || "/home/colin/workspace/printer-android";
// 子级超时：留 5 分钟余量给收尾落盘；下限 10 分钟。父级启动时须给 CH + 余量，
// 否则父级 timeoutMs 会把子级期限压到剩余时间内（workflow.md §9.z 规则 1）。
const CH = Math.max(600000, (args.timeoutMs || 1800000) - 300000);

const sprint = args.sprint;
const brief = args.brief;
const stage = args.stage || "recon";
const round = args.round === undefined ? 0 : args.round;
if (!sprint || !brief) {
  return { state: "rejected", reason: "args 缺 sprint 或 brief：请传 { sprint, brief, stage }，否则 verifyCmd/报告路径会变成 tools/verify.sh undefined" };
}
// runs.run 的 key 必须匹配 /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/（2026-12-06 实测：
// 下划线开头会被 validate 拒，整段 workflow 起不来）。key = sprint + ".<stage>"，
// 所以在入口就校验 sprint 名，而不是等第一个 runs.run 炸。
if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,125}$/.test(String(sprint))) {
  return { state: "rejected", reason: "sprint 名不能用作 runs.run key 前缀（需以字母/数字开头，只含字母数字 . _ -）：" + sprint };
}

const verifyCmd = args.verifyCmd || "tools/verify.sh " + sprint;
const rep = function (name) {
  return REPO + "/tmp/reports/" + sprint + "." + name + ".md";
};
// impl 段的报告名必须随 round 走：round>0 的 impl 实为修复轮，若恒定写 impl.md，
// review/retro 就会读回上一轮的旧报告（2026-12-04 前的实际行为）。
const implRep = function (r) {
  return rep(r ? "impl.r" + r : "impl");
};

const COMMON = [
  "项目：NetworkPrint（Android N-up 拼版打印，自用侧载）。sprint：" + sprint + "，brief：" + brief,
  // C11（2026-12-06）：旧版要求「先读 workflow.md」= 每 child 白烧 ~10k token。
  // 规则细节用 rg 查，只读命中的行区间；brief 仍要读全文（它是任务契约）。
  "读 brief 全文（任务契约）。**不要整读 docs/workflow.md**（C11）；需要某条规则时先 rg -n 定位，只读命中的行区间。",
  "输出纪律（C10）：细节写进自己的报告文件，最终回复只给结论与指针，不要长篇复述——宿主上下文真实上限 256k（自动压缩见 §10）。",
  "需要拍板时用 contact_supervisor({reason:'need_decision'})：主会话按 docs/workflow.md §11 授权表当场答复并记 docs/decisions.md，**不要停等用户输入**。",
  "不得派 subagent。",
  '最终必须调用 structured_output，且**整体入参包在 value 里**：{"value": {…}}；顶层不要再加 acceptanceReport 或其他字段（envelope 的 additionalProperties=false，多一个字段就拒一次、白烧一轮）。'
].join("\n");

// 主会话补充裁定：逐段模式下我在上一段之后可能又裁了新事，必须能注入，
// 否则 child 只能看到旧报告（本次就是：G6 断言在 recon 报告成稿之后才被否证）。
// 韧性（2026-12-04 教训）：父 workflow 超时会连坐停掉子进程，44 分钟的复核成果只剩一个桩。
// 所以报告必须边做边写，且先落盘再收尾。
const RESILIENT = "\n\n【边做边写（硬性）】上面指定的报告绝对路径**先创建、每完成一项就覆盖重写一次**，" +
  "不要留到最后一次性写。父级 workflow 超时会把子进程一起停掉（workflow.md §9.z 规则 1），" +
  "只有已经落盘的部分能在超时后存活。若你时间不够：**先写已完成部分的报告，再结束**，" +
  "并在报告里标明哪些复核项未做完。";

const NOTES = args.notes
  ? "\n【主会话补充裁定 —— 优先级高于你自己的判断，不要再请示】\n" + String(args.notes)
  : "";
const BRIEFING = COMMON + NOTES + RESILIENT;

const RECON = {
  type: "object",
  properties: {
    ok: { type: "boolean" },
    blockers: { type: "array", items: { type: "string" } },
    checklist: { type: "array", items: { type: "string" } },
    dod_gaps: { type: "array", items: { type: "string" } }
  },
  required: ["ok", "blockers", "checklist"],
  additionalProperties: false
};

const IMPL = {
  type: "object",
  properties: {
    status: { type: "string", enum: ["done", "blocked"] },
    files_changed: { type: "array", items: { type: "string" } },
    self_validation: { type: "string" },
    notes: { type: "string" }
  },
  required: ["status", "files_changed"],
  additionalProperties: false
};

const REVIEW = {
  type: "object",
  properties: {
    verdict: { type: "string", enum: ["ok", "ok_with_notes", "block"] },
    blockers: { type: "array", items: { type: "string" } },
    notes: { type: "array", items: { type: "string" } },
    out_of_scope: { type: "array", items: { type: "string" } }
  },
  required: ["verdict", "blockers"],
  additionalProperties: false
};

const RETRO = {
  type: "object",
  properties: {
    paper_sheets: { type: "number" },
    doc_updates: { type: "array", items: { type: "string" } },
    disproved_assumptions: { type: "array", items: { type: "string" } },
    next_adjustments: { type: "array", items: { type: "string" } }
  },
  required: ["doc_updates", "next_adjustments"],
  additionalProperties: false
};

emit("stage=" + stage + " round=" + round + "（单 child，本地模型）");

let child = null;

if (stage === "recon") {
  child = await runs.run(sprint + ".recon", {
    label: "检查 DoR 并产出执行清单",
    agent: "scout",
    model: LOCAL,
    output: rep("recon"),
    outputMode: "file-only",
    timeoutMs: CH,   // 父 workflow 的 timeoutMs 会把子级压到剩余时间内（workflow.md §9.z 规则 1）→ 启动时父级给子级 + 余量
    outputSchema: RECON,
    task: [
      BRIEFING,
      "本轮只做侦察与就绪检查，不实现任何东西。",
      "1) 按 DoR 五条逐条核对 brief（内联，不要去读协议文档）：① 七节齐全；② 验收命令已存在或本身就是交付物；" +
        "③ 上游文档已回填本轮结论；④ 工作树干净或已声明 worktree；⑤ 试纸预算有余量。不满足就写进 blockers（具体到缺哪一节、哪条命令不存在）。",
      "2) DoR 满足则产出 worker 能照着做的有序 checklist，每条是可验证的动作。",
      "3) dod_gaps：brief 的验收标准里有哪些目前无法机械判定。",
      "ok=true 仅当 blockers 为空。"
    ].join("\n\n")
  });
} else if (stage === "impl") {
  child = await runs.run(sprint + ".impl", {
    label: "实施 sprint 增量（唯一写者）",
    agent: "worker",
    model: LOCAL,
    output: implRep(round),
    outputMode: "file-only",
    timeoutMs: CH,   // 父 workflow 的 timeoutMs 会把子级压到剩余时间内（workflow.md §9.z 规则 1）→ 启动时父级给子级 + 余量
    outputSchema: IMPL,
    task: [
      BRIEFING,
      "你是本 sprint 的唯一写者，只碰 brief 第 4 节 owned files；其余只读。",
      "先读侦察结论（执行清单在里面）：" + rep("recon"),
      "要求：",
      "1) 按 checklist 顺序实施，每完成一项就自己跑能跑的验证，不要攒到最后。",
      "2) 遵守 docs/implementation-plan.md §2.2 的 7 条不变式（I2 ctm 含源矩形原点偏移、I3 缩放封顶 100%、I5 /Rotate 手动乘矩阵）。",
      "3) 不做 brief 范围外的功能、依赖或抽象层。",
      "4) 判定不了的不要猜，写进 notes 并 status=blocked。",
      "5) 结束前跑一次 " + verifyCmd + "（尚不存在就在 notes 说明）。"
    ].join("\n\n")
  });
} else if (stage === "verify") {
  // gate 的 output:"json" 与 outputSchema 互斥，这一步只挂 gate
  child = await runs.run(sprint + ".verify." + round, {
    label: "机械验收 gate",
    // gate 由 host 执行、JSON 直接成为 structuredOutput ⇒ child 不产生判定（C11）：只给一行任务。
    agent: "verify",
    model: LOCAL,
    gate: { command: verifyCmd, output: "json" },
    task: "只做一件事：确认 `" + verifyCmd + "` 在本仓库可执行（缺脚本就如实报告，禁止伪造 passed），然后结束。" +
      "不要读协议文档、不要修改任何文件、不要复述 checks。"
  });
} else if (stage === "review") {
  child = await runs.run(sprint + ".review." + round, {
    label: "独立只读评审",
    agent: "reviewer",
    model: LOCAL,
    output: rep("review." + round),
    outputMode: "file-only",
    timeoutMs: CH,   // 父 workflow 的 timeoutMs 会把子级压到剩余时间内（workflow.md §9.z 规则 1）→ 启动时父级给子级 + 余量
    outputSchema: REVIEW,
    task: [
      BRIEFING,
      "你是独立评审，只读，fresh 上下文。",
      "评审对象：brief 第 4 节 owned files 的改动；实施报告 " + implRep(round) + "；用 git diff 看实际改动。",
      "重点：7 条不变式有无违反；断言是否被放宽/造假（对比期望值改动）；有无超出 brief 的添加；",
      "边界（末版不满、混合尺寸、/Rotate、加密、0 页、超大页）。",
      "每条 finding 必须带源码位置或命令证据；没证据的怀疑写进 out_of_scope。",
      "verdict=block 只用于：具体失败、契约不符、可复现回归、造假。"
    ].join("\n\n")
  });
} else if (stage === "fix") {
  child = await runs.run(sprint + ".fix." + round, {
    label: "只修 blocker",
    agent: "worker",
    model: LOCAL,
    output: rep("fix." + round),
    outputMode: "file-only",
    timeoutMs: CH,   // 父 workflow 的 timeoutMs 会把子级压到剩余时间内（workflow.md §9.z 规则 1）→ 启动时父级给子级 + 余量
    outputSchema: IMPL,
    task: [
      BRIEFING,
      "只修上一轮的 blocker，不做顺手优化，不动 owned files 之外的文件。",
      "依据：" + rep("review." + round) + "（评审 blocker 清单）与上一轮 gate 输出。",
      "若 verify 脚本本身缺失：按 docs/workflow.md §6 的契约创建它（只 rg 那一节，S1 的交付物之一），但不得把检查写成恒真来蒙过。",
      "若某条 blocker 你认为不成立：不要争论也不要改，在 notes 里给源码/命令证据，交主会话分类。",
      "改完重跑 " + verifyCmd + "。"
    ].join("\n\n")
  });
} else if (stage === "retro") {
  child = await runs.run(sprint + ".retro", {
    label: "回填清单与下轮调整",
    agent: "scout",
    model: LOCAL,
    output: rep("retro"),
    outputMode: "file-only",
    timeoutMs: CH,   // 父 workflow 的 timeoutMs 会把子级压到剩余时间内（workflow.md §9.z 规则 1）→ 启动时父级给子级 + 余量
    outputSchema: RETRO,
    task: [
      BRIEFING,
      "只读项目文件，产出**待回填清单**（不要自己改 docs/）。",
      "依据文件：" + implRep(round) + "、" + rep("review." + round) + "、" + rep("recon"),
      "1) doc_updates：该写进 requirements.md / implementation-plan.md 的具体条目（哪一节、结论是什么）。",
      "2) disproved_assumptions：本轮被实测或实做否证的假设——这类必须记，否则下轮重猜。",
      "3) next_adjustments：对下一 sprint 的范围/顺序/风险调整，并核对 DoD 六条逐条给证据。",
      "4) paper_sheets：本轮实际纸张消耗（没打填 0），并核对 docs/paper-budget.md 是否已记。"
    ].join("\n\n")
  });
} else {
  return { sprint: sprint, state: "rejected", reason: "未知 stage: " + stage + "（可选 recon/impl/verify/review/fix/retro）" };
}

if (!child || !child.ok) {
  return {
    sprint: sprint, stage: stage, round: round, state: "failed",
    error: child ? child.error : "child 未启动",
    hint: "如实上报，不要换模型或改用其它执行方式（workflow.md §5）"
  };
}

const out = child.structuredOutput || {};
let next = "";
if (stage === "recon") next = out.ok === true ? "impl" : "host_decides:补 DoR 后重跑 recon（blockers 见报告）";
if (stage === "impl") next = out.status === "blocked" ? "host_decides:worker 报 blocked，按 §11 裁定后起 fix" : "verify";
if (stage === "verify") next = out.passed === true ? "review" : "fix";
if (stage === "review") next = out.verdict === "block" ? "fix" : "retro";
if (stage === "fix") next = "verify(round " + (round + 1) + ")";
if (stage === "retro") next = "DONE:提交并回填文档";

return {
  sprint: sprint,
  stage: stage,
  round: round,
  state: "ok",
  verdict: out.verdict || out.status || out.passed || (out.ok === true ? "ready" : "blocked"),
  blockerCount: (out.blockers || []).length,
  filesChangedCount: (out.files_changed || []).length,
  report: child.outputReference || rep(stage),
  reused: child.reused === true,
  next: next,
  // C9：上下文由 .pi/extensions/orchestrator-compact.ts 自动压缩，无需人工
  context: "宿主占用由扩展自动处理（≥200k 触发）；结论已落 " + rep(stage) + "，细节不必进上下文"
};
