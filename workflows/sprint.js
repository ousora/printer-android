// NetworkPrint sprint runner（整段跑）—— 见 docs/workflow.md
// **默认模式**（docs/workflow.md §4.1）：一次启动跑完六段，宿主只被唤醒一次，
// 全程无人值守——上下文由 .pi/extensions/orchestrator-compact.ts 自动压（真实上限 256k），
// 需要拍板时 child 走 contact_supervisor，主会话按 §11 授权表当场答复。
// 续跑/单段隔离才用 ./workflows/stage.js。
// 用法：
//   subagent({ workflow: "./workflows/sprint.js",
//              args: { sprint: "S1-P0", brief: "docs/briefs/S1-P0.md" },
//              async: true,
//              options: { timeoutMs: 2700000 } })
// 不给写者设 toolBudget 硬上限（docs/workflow.md §4.1：预算卡的是读/搜工具，不是写工具）。
//
// 硬约束（用户策略）：一次一个 subagent（全程串行 await）；模型固定本地 llama.cpp；
// 需要并行请改用 workflows/fanout.js（1 本地 + 1 云端），本脚本内不得出现 runs.all。

const LOCAL = "llama.cpp/qwen3.8-flash-next-iq3_xxs";
// 报告必须写**绝对路径**：runs.run 的 output 传相对路径会被重定向到
// subagent-artifacts/outputs/<runId>/ 里，仓库拿不到（2026-12-03 踩过）。
const REPO = args.repo || "/home/colin/workspace/printer-android";
// 子级超时：留 5 分钟余量给收尾落盘；下限 10 分钟。父级启动时须给 CH + 余量，
// 否则父级 timeoutMs 会把子级期限压到剩余时间内（workflow.md §9.z 规则 1）。
const CH = Math.max(600000, (args.timeoutMs || 1800000) - 300000);

const sprint = args.sprint;
const brief = args.brief;

// runs.run 的 key 必须匹配 /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/（2026-12-06 实测：
// 下划线开头会被 validate 拒，整段 workflow 起不来）。key = sprint + ".<stage>"，
// 所以在入口就校验 sprint 名，而不是等第一个 runs.run 炸。
if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,125}$/.test(String(sprint))) {
  return { state: "rejected", reason: "sprint 名不能用作 runs.run key 前缀（需以字母/数字开头，只含字母数字 . _ -）：" + sprint };
}
if (!sprint || !brief) {
  return { state: "rejected", reason: "args 缺 sprint 或 brief：请传 { sprint, brief }，否则 verifyCmd/报告路径会变成 tools/verify.sh undefined" };
}
const maxFixRounds = args.maxFixRounds || 2;
const verifyCmd = args.verifyCmd || "tools/verify.sh " + sprint;
// 不再传 cwd：runs.run 拒绝 undefined，child 一律继承本工作流的 cwd
// （需要换目录请在 subagent 启动处传 options.cwd）

function report(name) {
  return REPO + "/tmp/reports/" + sprint + "." + name + ".md";
}

const RECON_SCHEMA = {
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

const IMPL_SCHEMA = {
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

// 注意：gate 的 output:"json" 与 outputSchema 互斥（preflight 会拒），
// 所以 verify 这一步只挂 gate，不传 outputSchema；它的 JSON 就是 structuredOutput。

const REVIEW_SCHEMA = {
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

const RETRO_SCHEMA = {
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

const COMMON = [
  "项目：NetworkPrint（Android N-up 拼版打印，自用侧载）。sprint：" + sprint + "，brief：" + brief,
  // C11（2026-12-06）：旧版这句是「先读 docs/workflow.md 与 implementation-plan.md」，
  // 每 child 白烧 ~16k token（34KB + 29KB），六段一个 sprint ≈ 96k。规则细节用 rg 查即可。
  "读 brief 全文（任务契约）。**不要整读 docs/workflow.md / implementation-plan.md**（C11）；" +
    "需要某条规则时先 rg -n 定位，只读命中的行区间。",
  "纸张：只用 brief 第 7 节预授权的额度（见 docs/paper-budget.md）；额度内直接打并记台账，超额度就跳过真打改用渲图核验并在报告里写明，不要中途请示。",
  "约束：不得派 subagent，不得提议工作流；只做分给你的这一步。",
  '最终必须调用 structured_output，且**整体入参包在 value 里**：{"value": {…}}；顶层不要再加 acceptanceReport 或其他字段（envelope 的 additionalProperties=false，多一个字段就拒一次）。',
  "需要产品/范围决策时用 contact_supervisor({reason:'need_decision'})，不要猜。",
  "输出纪律（C10）：细节写进自己的报告文件，最终回复只给结论与指针，不要长篇复述。"
].join("\n");

// 与 stage.js 同步的三条机制（每一条都对应一次事故，别在整段模式里少掉）：
// ① 边做边写：父级超时会把子进程连坐停掉，只有已落盘的部分能存活（§9.z）；
// ② args.notes：上一段之后宿主新裁的事必须能注入，否则 child 只看到旧报告；
// ③ 显式子级 timeoutMs：父级 deadline 不能是唯一闸门（§9.z 规则 1）。
const RESILIENT = "\n\n【边做边写（硬性）】上面指定的报告绝对路径**先创建、每完成一项就覆盖重写一次**，" +
  "不要留到最后一次性写。父级 workflow 超时会把子进程一起停掉（workflow.md §9.z），" +
  "只有已经落盘的部分能在超时后存活。若你时间不够：**先写已完成部分的报告，再结束**，" +
  "并在报告里标明哪些项未做完。";

const NOTES = args.notes
  ? "\n【主会话补充裁定 —— 优先级高于你自己的判断，不要再请示】\n" + String(args.notes)
  : "";
const BRIEFING = COMMON + NOTES + RESILIENT;

function mergeFiles(base, extra) {
  const out = (base || []).slice();
  (extra || []).forEach(function (f) { if (out.indexOf(f) < 0) { out.push(f); } });
  return out;
}

// ── 1. clarify ───────────────────────────────────────────────
emit("1/6 clarify：检查 DoR 并产出执行清单");
const recon = await runs.run(sprint + ".recon", {
  label: "检查 DoR 并产出执行清单",
  agent: "scout",
  model: LOCAL,
  output: report("recon"),
  outputMode: "file-only",
  timeoutMs: CH,
  outputSchema: RECON_SCHEMA,
  task: [
    BRIEFING,
    "任务：只做侦察与就绪检查，不要实现任何东西。",
    "1) 读 brief 全文，以及它引用的 docs/requirements.md / docs/implementation-plan.md 相关小节。",
    "2) 按 DoR 五条逐条核对（内联，不要去读协议文档）：① brief 七节齐全；② 本 sprint 的验收命令已存在，或它本身就是交付物；" +
      "③ 上游文档已回填本轮结论；④ 工作树干净或已声明 worktree；⑤ 试纸预算有余量。" +
      "不满足的写进 blockers（要具体：缺哪一节、哪条命令不存在、哪个假设未回填）。",
    "3) 若 DoR 满足，产出 worker 能照着做的有序执行清单（checklist），每条是可验证的动作，不要写成口号。",
    "4) dod_gaps 里写：brief 的验收标准有哪些目前无法机械判定。",
    "ok=true 仅当 blockers 为空。"
  ].join("\n\n")
});

if (!recon.ok) {
  return { sprint: sprint, state: "failed", step: "recon", error: recon.error };
}
const plan = recon.structuredOutput || {};
if (plan.ok !== true || (plan.blockers || []).length > 0) {
  return {
    sprint: sprint, state: "needs_decision", step: "recon",
    blockers: plan.blockers || [], dod_gaps: plan.dod_gaps || [],
    report: recon.outputReference
  };
}

// ── 2. implement ─────────────────────────────────────────────
emit("2/6 implement：单写者实施增量");
const impl = await runs.run(sprint + ".impl", {
  label: "实施 sprint 增量",
  agent: "worker",
  model: LOCAL,
  output: report("impl"),
  outputMode: "file-only",
  timeoutMs: CH,
  outputSchema: IMPL_SCHEMA,
  task: [
    BRIEFING,
    "你是本 sprint 的唯一写者（single writer）。只碰 brief 里 owned files 声明的文件；其余只读。",
    "侦察结论（含执行清单）在这个文件里，先完整读它：",
    String(recon.outputReference || report("recon")),
    "要求：",
    "1) 按 checklist 顺序实施；每完成一项就自己跑一遍可跑的验证，不要攒到最后。",
    "2) 遵守 docs/implementation-plan.md §2.2 的 7 条不变式（尤其 I2 ctm 含源矩形原点偏移、I3 缩放封顶 100%、I5 /Rotate 手动乘矩阵）。",
    "3) 判定不了的事情不要靠猜——写进 notes 并 status=blocked。",
    "4) 不要新增 brief 范围外的功能、依赖或抽象层（最小能用的改动）。",
    "5) 结束前跑一次 " + verifyCmd + "（若还不存在，就在 notes 里说明）。",
    "files_changed 用相对路径列出你实际改动的文件。"
  ].join("\n\n")
});

if (!impl.ok) {
  return { sprint: sprint, state: "failed", step: "impl", error: impl.error, report: impl.outputReference };
}
const implOut = impl.structuredOutput || {};
if (implOut.status === "blocked") {
  return {
    sprint: sprint, state: "needs_decision", step: "impl",
    reason: implOut.notes || "worker 报告 blocked", report: impl.outputReference
  };
}

// ── 3..N. verify → review → fix 循环 ─────────────────────────
let round = 0;
let lastVerify = null;
let lastReview = null;
let lastFix = null;
let v = {};
let r = {};
const history = [];
// 改动文件集跨 fix 轮累加：fix 轮会把 impl 没碰过的文件也改了，
// 只拿 implOut.files_changed 会让 round>0 的 review 评一个缩水的范围。
let touched = (implOut.files_changed || []).slice();

while (round <= maxFixRounds) {
  emit("3/6 verify：机械验收 " + verifyCmd + "（round " + round + "）");
  lastVerify = await runs.run(sprint + ".verify." + round, {
    label: "机械验收 gate",
    // gate 由 host 执行、JSON 直接成为 structuredOutput ⇒ child 不产生任何判定（C11）：
    // 不给它读协议文档，也不要它复述 checks。agent `verify` 是极简只读档案（.pi/agents/verify.md）。
    agent: "verify",
    model: LOCAL,
    gate: { command: verifyCmd, output: "json" },
    timeoutMs: CH,
    task: "只做一件事：确认 `" + verifyCmd + "` 在本仓库可执行（缺脚本就如实报告，禁止伪造 passed），然后结束。" +
      "不要读协议文档、不要修改任何文件、不要复述 checks。"
  });

  v = (lastVerify && lastVerify.structuredOutput) || {};
  history.push({ round: round, verify_passed: v.passed === true });
  if (!lastVerify.ok || v.passed !== true) {
    if (round >= maxFixRounds) {
      // 与正常结束、review_blocked 保持同一形状：条数 + 短名字 + 指针，不回整包 checks（6 KB）
      return {
        sprint: sprint, state: "verify_failed", rounds: round,
        failedChecks: ((v || {}).checks || []).filter(function (c) { return !c.ok; }).map(function (c) { return c.name; }),
        report: lastVerify ? lastVerify.outputReference : null,
        fullReport: "tmp/verify." + sprint + ".json", history: history
      };
    }
    emit("验收未过，进入修复轮 " + (round + 1));
    // 只把**红的**判据交给 fix child：gate stdout 已经瘦到 6 KB，整包再塞回去等于把省下的字节还给下一个 child
    // （2026-12-06 审计第 5 条）。没有 checks（例如 verify.sh 还不存在）就退回原样，但要短。
    const red = ((v || {}).checks || []).filter(function (c) { return !c.ok; });
    const redText = red.length
      ? "共 " + red.length + " 条失败（红的 detail 未截断；全量 tmp/verify." + sprint + ".json）：\n" +
        JSON.stringify(red).slice(0, 4000)
      : JSON.stringify(v).slice(0, 2000);
    lastFix = await runs.run(sprint + ".fix-verify." + round, {
      label: "修复失败的验收项",
      agent: "worker",
      model: LOCAL,
      output: report("fix-verify." + round),
      outputMode: "file-only",
      timeoutMs: CH,
      outputSchema: IMPL_SCHEMA,
      task: [
        BRIEFING,
        "机械验收 " + verifyCmd + " 未通过。" + redText,
        "要求：读失败日志，指出是哪个断言/契约失败，最小改动修好它，然后重跑 " + verifyCmd + " 直到通过。",
        "若 " + verifyCmd + " 本身还不存在：按 docs/workflow.md §6 的契约创建它（只 rg 那一节，不要整读；S1 的交付物之一就是 tools/verify.sh），",
        "但绝不允许把检查写成永远返回 passed 来蒙过——那会在 review 阶段被判定造假。",
        "禁止：为了让它变绿而删除/放宽断言或改期望值——那是造假，会在 review 阶段被拦下。"
      ].join("\n\n")
    });
    history.push({ round: round, fix: "verify", status: (lastFix.structuredOutput || {}).status });
    touched = mergeFiles(touched, (lastFix.structuredOutput || {}).files_changed);
    round = round + 1;
    continue;
  }

  emit("4/6 review：独立上下文只读评审（round " + round + "）");
  lastReview = await runs.run(sprint + ".review." + round, {
    label: "独立评审本 sprint 增量",
    agent: "reviewer",
    model: LOCAL,
    output: report("review." + round),
    outputMode: "file-only",
    timeoutMs: CH,
    outputSchema: REVIEW_SCHEMA,
    task: [
      BRIEFING,
      "你是独立评审，只读，不许改项目文件（写评审报告文件可以）。",
      "评审对象：本 sprint 的改动。证据入口：",
      "- 实施报告：" + String(impl.outputReference || report("impl")),
      "- 改动文件：" + JSON.stringify(touched),
      "- 用 git diff 核验工作树当前状态：报告里的自述不能当证据（尤其 fix 轮之后）。",
      "- 机械验收输出：" + JSON.stringify(v).slice(0, 3000),
      "评审重点（按 docs/implementation-plan.md §2.2 的 7 条不变式逐条查）：",
      "1) 不变式有没有被违反（尤其 I2 ctm 原点偏移、I3 缩放封顶、I5 /Rotate、I7 4/6 页版自动切横向）；",
      "2) 断言是不是被删弱或造假（对比期望值变更历史）；",
      "3) 有没有超出 brief 范围的添加（过度设计、多余抽象、无用依赖）；",
      "4) 边界：末版不满、混合尺寸、/Rotate、加密 PDF、0 页文档、超大页；",
      "5) 每条 finding 必须给源码位置或命令证据，没有证据的写进 out_of_scope 而不是 blockers。",
      "verdict=block 只用于：具体失败、契约不符、可复现回归、造假。"
    ].join("\n\n")
  });

  r = (lastReview && lastReview.structuredOutput) || {};
  history.push({ round: round, review_verdict: r.verdict || "unknown" });
  if (!lastReview.ok) {
    // runs.run 的结果里**没有 error 字段**（§9.η：旧 no_run_error 断言就是这么恒真的），失败原因在 asyncDir/报告里
    return { sprint: sprint, state: "failed", step: "review", rounds: round,
             reason: "review child 未成功返回（ok=false）",
             report: lastReview.outputReference || null, jobDir: lastReview.asyncDir || null, history: history };
  }
  if (r.verdict !== "block") {
    break;
  }
  if (round >= maxFixRounds) {
    // 只回条数 + 短标题 + 指针：blockers 全文动辄几 KB，宿主读它只为分派（2026-12-06 审计第 5 条）
    const blockerTitles = (r.blockers || []).map(function (b) {
      return String((b && (b.title || b.issue || b.description)) || b).slice(0, 90);
    });
    return {
      sprint: sprint, state: "review_blocked", rounds: round,
      blockerCount: blockerTitles.length, blockerTitles: blockerTitles.slice(0, 8),
      report: lastReview.outputReference, history: history
    };
  }

  emit("5/6 fix：处置 blocker（轮 " + (round + 1) + "）");
  lastFix = await runs.run(sprint + ".fix." + round, {
    label: "只修 blocker",
    agent: "worker",
    model: LOCAL,
    output: report("fix." + round),
    outputMode: "file-only",
    timeoutMs: CH,
    outputSchema: IMPL_SCHEMA,
    task: [
      BRIEFING,
      "独立评审判定 block。blocker 清单：",
      JSON.stringify(r.blockers || []).slice(0, 6000),
      "完整评审报告：" + String(lastReview.outputReference || report("review." + round)),
      "要求：只修这些 blocker，不做顺手优化、不动范围外文件。",
      "若某条你认为不成立，不要争论也不要改——在 notes 里给出源码/命令证据，交给主会话分类。",
      "改完重跑 " + verifyCmd + "。"
    ].join("\n\n")
  });
  touched = mergeFiles(touched, (lastFix.structuredOutput || {}).files_changed);
  round = round + 1;
}

// ── 6. retro ─────────────────────────────────────────────────
emit("6/6 retro：回填文档与台账");
const retro = await runs.run(sprint + ".retro", {
  label: "产出回填条目与下轮调整",
  agent: "scout",
  model: LOCAL,
  output: report("retro"),
  outputMode: "file-only",
  timeoutMs: CH,
  outputSchema: RETRO_SCHEMA,
  task: [
    BRIEFING,
    "本 sprint 的关键事实：",
    "- 实施改动：" + JSON.stringify(touched),
    "- 验收：" + JSON.stringify(v).slice(0, 2000),
    "- 评审结论：" + JSON.stringify(r).slice(0, 2000),
    "- 循环历史：" + JSON.stringify(history),
    "任务（只读项目文件，产出待回填清单，不要自己改 docs/）：",
    "1) doc_updates：应写进 docs/requirements.md 或 docs/implementation-plan.md 的具体条目（写清哪一节、结论是什么）。",
    "2) disproved_assumptions：本轮被实测/实做**否证**的假设——这类必须记，否则下轮会重猜。",
    "3) next_adjustments：对下一 sprint 的调整（范围、顺序、风险）。",
    "4) paper_sheets：本轮实际消耗的纸张数（没打就填 0），并核对 docs/paper-budget.md 是否已记。",
    "5) 核对 Definition of Done 六条，逐条给证据；不满足的写进 next_adjustments。"
  ].join("\n\n")
});

// 返回体只给指针与计数（C10/C12）：notes / out_of_scope / retro 的正文都在报告文件里，
// 全量回传只是把同一段内容再灌一遍宿主的唤醒通知（实测单条通知 3.1 KB、30 条 92 KB）。
return {
  sprint: sprint,
  state: "done",
  rounds: round,
  verdict: r.verdict,
  blockerCount: (r.blockers || []).length,
  noteCount: (r.notes || []).length,
  outOfScopeCount: (r.out_of_scope || []).length,
  paperSheets: (retro.structuredOutput || {}).paper_sheets,
  reports: {
    recon: recon.outputReference,
    impl: impl.outputReference,
    review: lastReview ? lastReview.outputReference : null,
    retro: retro.outputReference
  }
};
