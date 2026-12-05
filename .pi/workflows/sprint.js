// sprint runner —— 见 docs/workflow.md
// 两种模式，同一个脚本：
//   args.stage 缺省 → 整段六段（clarify→implement→verify→review→fix→retro），
//     宿主只被唤醒一次，全程无人值守；上下文由 .pi/extensions/orchestrator-compact.ts 自动压。
//   args.stage = recon|impl|verify|review|fix|retro → 只跑这一段（可带 args.round，缺省 0），
//     用于断点续跑与高风险段隔离；返回体带 next。
// 用法：
//   subagent({ workflow: "./.pi/workflows/sprint.js",
//              args: { profile, sprint: "S1-P0", brief: "docs/briefs/S1-P0.md" },
//              async: true,
//              options: { timeoutMs: profile.caps.parentTimeoutMs } })
// 单段续跑在 args 里加 stage（与可选的 round）；需要注入新裁定时加 notes。
// 不给写者设 toolBudget 硬上限（docs/workflow.md §4.1：预算卡的是读/搜工具，不是写工具）。
//
// 硬约束（用户策略）：一次一个 subagent（全程串行 await）；模型用 profile.models.local；
// 需要并行请改用 workflows/fanout.js（1 本地 + 1 云端），本脚本内不得出现 runs.all。
// 项目专属信息一律走 args.profile（.pi/workflow.json，由 /sprint prompt 读入）；缺字段即 rejected，
// 不设任何兜底默认值。

// ── 入口校验（profile 必填字段 / sprint 名 / stage 名）────────────
const profile = args.profile || {};
const REQUIRED = ["repo", "project", "paths.verifyCmd", "paths.reportDir", "models.local"];
const missing = REQUIRED.filter(function (k) {
  return !k.split(".").reduce(function (o, p) { return o && o[p]; }, profile);
});
if (missing.length) return { state: "rejected", reason: "profile 缺字段：" + missing.join(", ") };

const sprint = args.sprint;
const brief = args.brief;
const stage = args.stage || null;               // 缺省 = 整段六段
const stageRound = args.round === undefined ? 0 : args.round;   // 仅单段模式使用（整段模式自带轮次循环）
if (!sprint || !brief) {
  return { state: "rejected", reason: "args 缺 sprint 或 brief：请传 { profile, sprint, brief[, stage, round, notes] }" };
}
// runs.run 的 key 必须匹配 /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/（下划线开头会被 validate 拒，
// 整段 workflow 起不来）。key = sprint + ".<段>"，所以在入口就校验 sprint 名。
if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,125}$/.test(String(sprint))) {
  return { state: "rejected", reason: "sprint 名不能用作 runs.run key 前缀（需以字母/数字开头，只含字母数字 . _ -）：" + sprint };
}
const STAGES = ["recon", "impl", "verify", "review", "fix", "retro"];
if (stage !== null && STAGES.indexOf(stage) < 0) {
  return { sprint: sprint, state: "rejected", reason: "未知 stage: " + stage + "（可选 recon/impl/verify/review/fix/retro）" };
}

const caps = profile.caps || {};
const maxFixRounds = caps.maxFixRounds || 2;
const LOCAL = profile.models.local;
// 报告必须写**绝对路径**：runs.run 的 output 传相对路径会被重定向到
// subagent-artifacts/outputs/<runId>/ 里，仓库拿不到。
// 子级超时：留 5 分钟余量给收尾落盘；下限 10 分钟。父级启动时须给 CH + 余量，
// 否则父级 timeoutMs 会把子级期限压到剩余时间内（workflow.md §9.z 规则 1）。
const CH = Math.max(600000, (args.timeoutMs || caps.parentTimeoutMs || 1800000) - 300000);
const verifyCmd = profile.paths.verifyCmd.replace("{sprint}", sprint);
// 不再传 cwd：runs.run 拒绝 undefined，child 一律继承本工作流的 cwd
// （需要换目录请在 subagent 启动处传 options.cwd）

function report(name) {
  return profile.repo + "/" + profile.paths.reportDir + "/" + sprint + "." + name + ".md";
}
// impl 段的报告名必须随 round 走：round>0 的 impl 实为修复轮，若恒定写 impl.md，
// review/retro 就会读回上一轮的旧报告。
function implRep(r) {
  return report(r ? "impl.r" + r : "impl");
}

// ── 4 个 output schema（两种模式共用一份）────────────────────────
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
    quota_used: { type: "number" },   // 受配额资源的本轮实测消耗（无该 feature 时不填）
    doc_updates: { type: "array", items: { type: "string" } },
    disproved_assumptions: { type: "array", items: { type: "string" } },
    next_adjustments: { type: "array", items: { type: "string" } }
  },
  required: ["doc_updates", "next_adjustments"],
  additionalProperties: false
};

// ── 项目差异（全部来自 profile，代码里不出现任何领域词；见 implementation-plan §5 P2.2）──
// 台账/回填目标文档：recon 让 scout 去读、retro 让 scout 产出回填条目、宿主收尾时回写。
const DOCS = (profile.docs || []).map(function (d) { return String(d); });
const DOCS_TEXT = DOCS.length ? DOCS.join(" / ") : "项目文档";
// 整读禁令面中的协议文档（这些文件只许 rg 定位后读行区间）。
const PROTOCOL_DOCS = (profile.paths.protocolDocs || []).map(function (d) { return String(d); });
const PROTOCOL_TEXT = PROTOCOL_DOCS.length ? PROTOCOL_DOCS.join(" / ") : "协议文档";
// 评审要逐条过的边界用例（领域相关），空则不注入这一行。
const BOUNDARY = (profile.boundaryCases || []).map(function (b) { return String(b); });
const BOUNDARY_LINE = BOUNDARY.length ? BOUNDARY.join("、") : "";
const PAPER = Boolean(profile.features && profile.features.paperBudget);
// DoR 第 5 条：受配额外部资源（纸张、真机、配额试用等）才有；没有就换成通用的“无越预算消耗”。
const DOR5 = PAPER
  ? "⑤ 受配额资源（见 profile.extraRules）预算有余量"
  : "⑤ 本轮不消耗受配额外部资源，或已获授权且有余额";

// ── 固定输入（BRIEFING = COMMON + NOTES + RESILIENT，两种模式共用一份）──
const COMMON = [
  "项目：" + profile.project + "。sprint：" + sprint + "，brief：" + brief,
  // C11：旧版这句是「先读 workflow.md 与实施计划」，每 child 白烧 ~16k token。
  "读 brief 全文（任务契约）。**不要整读 " + PROTOCOL_TEXT + "**（C11）；" +
    "需要某条规则时先 rg -n 定位，只读命中的行区间。",
  "约束：不得派 subagent，不得提议工作流；只做分给你的这一步。",
  "需要产品/范围决策时用 contact_supervisor({reason:'need_decision'})，不要猜；" +
    "宿主按协议文档的授权表现场答复并记入决策台账，**不要停等用户输入**。",
  '最终必须调用 structured_output，且**整体入参包在 value 里**：{"value": {…}}；顶层不要再加 acceptanceReport 或其他字段（envelope 的 additionalProperties=false，多一个字段就拒一次）。',
  "输出纪律（C10）：细节写进自己的报告文件，最终回复只给结论与指针，不要长篇复述。"
].join("\n");

// 领域规则块：受配额资源规则只在 features.paperBudget 为 true 时注入；
// 其余领域规则 = profile.extraRules 每条一行。独立小块（不塞进 COMMON），
// 保证 doc-budget 的固定输入块判据（≤ BLOCK_MAX）不被 profile 内容撑破。
const QUOTA_RULE = "受配额资源：只用 brief 第 7 节预授权的额度；额度内直接执行并记台账，" +
  "超额度就跳过执行、改用核验手段并在报告里写明，不要中途请示。";
const EXTRA_RULES = (profile.extraRules || []).map(function (s) { return "· " + s; }).join("\n");
const DOMAIN = [
  profile.features && profile.features.paperBudget ? QUOTA_RULE : "",
  EXTRA_RULES ? "领域规则（profile.extraRules，逐条遵守）：" : "",
  EXTRA_RULES
].join("\n");

const NOTES = args.notes
  ? "\n【主会话补充裁定 —— 优先级高于你自己的判断，不要再请示】\n" + String(args.notes)
  : "";
// 边做边写（硬性）：父级超时会把子进程连坐停掉，只有已落盘的部分能存活（§9.z）；
// args.notes：上一段之后宿主新裁的事必须能注入，否则 child 只看到旧报告。
const RESILIENT = "\n\n【边做边写（硬性）】上面指定的报告绝对路径**先创建、每完成一项就覆盖重写一次**，" +
  "不要留到最后一次性写。父级 workflow 超时会把子进程一起停掉（workflow.md §9.z），" +
  "只有已经落盘的部分能在超时后存活。若你时间不够：**先写已完成部分的报告，再结束**，" +
  "并在报告里标明哪些项未做完。";
const BRIEFING = COMMON + (DOMAIN ? "\n" + DOMAIN : "") + NOTES + RESILIENT;

// 不变式（profile.invariants[]）渲染成一行；invariantsDoc 为 null 时整句不提锚点。
const INV_LINE = (profile.invariants || []).map(function (s) { return String(s); }).join("；");
const INV_DOC = profile.invariantsDoc ? "（" + profile.invariantsDoc + "）" : "";
function invItem(n) {
  return n + ") 遵守不变式" + INV_DOC + (INV_LINE ? "：" + INV_LINE : "（profile.invariants 为空，无额外条目）") + "。";
}

// ── 整段模式的跨段状态（stagePlan 闭包读取；单段模式用报告文件路径当指针）──
let implRef = null;
let lastReviewRef = null;
let v = {};
let r = {};
let touched = [];
let history = [];

function mergeFiles(base, extra) {
  const out = (base || []).slice();
  (extra || []).forEach(function (f) { if (out.indexOf(f) < 0) { out.push(f); } });
  return out;
}

// ── 段配置：只返回**纯数据**（沙箱不允许嵌套 async 函数，顶层用 runs.run 去跑）──
// 返回 { key, label, agent, output, outputMode, schema, gate, task }；
// full（args.stage 缺省）与单段模式共用本函数，task 文案按模式取对应版本。
function stagePlan(name, round) {
  const full = stage === null;
  const plan = { label: "", agent: "", task: "" };

  if (name === "recon") {
    plan.key = sprint + ".recon";
    plan.label = "检查 DoR 并产出执行清单";
    plan.agent = "scout";
    plan.output = report("recon");
    plan.outputMode = "file-only";
    plan.schema = RECON_SCHEMA;
    plan.task = full ? [
      BRIEFING,
      "任务：只做侦察与就绪检查，不要实现任何东西。",
      "1) 读 brief 全文，以及它引用的 " + DOCS_TEXT + " 相关小节。",
      "2) 按 DoR 五条逐条核对（内联，不要去读协议文档）：① brief 七节齐全；② 本 sprint 的验收命令已存在，或它本身就是交付物；" +
        "③ 上游文档已回填本轮结论；④ 工作树干净或已声明 worktree；" + DOR5 + "。" +
        "不满足的写进 blockers（要具体：缺哪一节、哪条命令不存在、哪个假设未回填）。",
      "3) 若 DoR 满足，产出 worker 能照着做的有序执行清单（checklist），每条是可验证的动作，不要写成口号。",
      "4) dod_gaps 里写：brief 的验收标准有哪些目前无法机械判定。",
      "ok=true 仅当 blockers 为空。"
    ].join("\n\n") : [
      BRIEFING,
      "本轮只做侦察与就绪检查，不实现任何东西。",
      "1) 按 DoR 五条逐条核对 brief（内联，不要去读协议文档）：① 七节齐全；② 验收命令已存在或本身就是交付物；" +
        "③ 上游文档已回填本轮结论；④ 工作树干净或已声明 worktree；" + DOR5 + "。不满足就写进 blockers（具体到缺哪一节、哪条命令不存在）。",
      "2) DoR 满足则产出 worker 能照着做的有序 checklist，每条是可验证的动作。",
      "3) dod_gaps：brief 的验收标准里有哪些目前无法机械判定。",
      "ok=true 仅当 blockers 为空。"
    ].join("\n\n");
  } else if (name === "impl") {
    plan.key = sprint + ".impl";
    plan.label = full ? "实施 sprint 增量" : "实施 sprint 增量（唯一写者）";
    plan.agent = "worker";
    plan.output = implRep(round);
    plan.outputMode = "file-only";
    plan.schema = IMPL_SCHEMA;
    plan.task = full ? [
      BRIEFING,
      "你是本 sprint 的唯一写者（single writer）。只碰 brief 里 owned files 声明的文件；其余只读。",
      "侦察结论（含执行清单）在这个文件里，先完整读它：",
      String(implRef || report("recon")),
      "要求：",
      "1) 按 checklist 顺序实施；每完成一项就自己跑一遍可跑的验证，不要攒到最后。",
      invItem(2),
      "3) 判定不了的事情不要靠猜——写进 notes 并 status=blocked。",
      "4) 不要新增 brief 范围外的功能、依赖或抽象层（最小能用的改动）。",
      "5) 结束前跑一次 " + verifyCmd + "（若还不存在，就在 notes 里说明）。",
      "files_changed 用相对路径列出你实际改动的文件。"
    ].join("\n\n") : [
      BRIEFING,
      "你是本 sprint 的唯一写者，只碰 brief 第 4 节 owned files；其余只读。",
      "先读侦察结论（执行清单在里面）：" + report("recon"),
      "要求：",
      "1) 按 checklist 顺序实施，每完成一项就自己跑能跑的验证，不要攒到最后。",
      invItem(2),
      "3) 不做 brief 范围外的功能、依赖或抽象层。",
      "4) 判定不了的不要猜，写进 notes 并 status=blocked。",
      "5) 结束前跑一次 " + verifyCmd + "（尚不存在就在 notes 说明）。"
    ].join("\n\n");
  } else if (name === "verify") {
    plan.key = sprint + ".verify." + round;
    plan.label = "机械验收 gate";
    plan.agent = "verify";
    // gate 由 host 执行、JSON 直接成为 structuredOutput ⇒ child 不产生任何判定（C11）：
    // 不给它读协议文档，也不要它复述 checks。agent `verify` 是极简只读档案（.pi/agents/verify.md）。
    plan.gate = { command: verifyCmd, output: "json" };
    plan.task = "只做一件事：确认 `" + verifyCmd + "` 在本仓库可执行（缺脚本就如实报告，禁止伪造 passed），然后结束。" +
      "不要读协议文档、不要修改任何文件、不要复述 checks。";
  } else if (name === "review") {
    plan.key = sprint + ".review." + round;
    plan.label = full ? "独立评审本 sprint 增量" : "独立只读评审";
    plan.agent = "reviewer";
    plan.output = report("review." + round);
    plan.outputMode = "file-only";
    plan.schema = REVIEW_SCHEMA;
    plan.task = full ? [
      BRIEFING,
      "你是独立评审，只读，不许改项目文件（写评审报告文件可以）。",
      "评审对象：本 sprint 的改动。证据入口：",
      "- 实施报告：" + String(implRef || report("impl")),
      "- 改动文件：" + JSON.stringify(touched),
      "- 用 git diff 核验工作树当前状态：报告里的自述不能当证据（尤其 fix 轮之后）。",
      "- 机械验收输出：" + JSON.stringify(v).slice(0, 3000),
      "评审重点（按不变式逐条查" + INV_DOC + "）：",
      "1) 不变式有没有被违反" + (INV_LINE ? "（" + INV_LINE + "）" : "") + "；",
      "2) 断言是不是被删弱或造假（对比期望值变更历史）；",
      "3) 有没有超出 brief 范围的添加（过度设计、多余抽象、无用依赖）；",
      BOUNDARY_LINE ? "4) 边界：" + BOUNDARY_LINE + "；" : "4) 边界：profile.boundaryCases 未声明，跳过边界维度；",
      "5) 每条 finding 必须给源码位置或命令证据，没有证据的写进 out_of_scope 而不是 blockers。",
      "verdict=block 只用于：具体失败、契约不符、可复现回归、造假。"
    ].join("\n\n") : [
      BRIEFING,
      "你是独立评审，只读，fresh 上下文。",
      "评审对象：brief 第 4 节 owned files 的改动；实施报告 " + implRep(round) + "；用 git diff 看实际改动。",
      "重点：不变式有无违反" + INV_DOC + (INV_LINE ? "（" + INV_LINE + "）" : "") + "；" +
        "断言是否被放宽/造假（对比期望值改动）；有无超出 brief 的添加；",
      BOUNDARY_LINE ? "边界（" + BOUNDARY_LINE + "）。" : "边界：profile.boundaryCases 未声明，跳过该维度。",
      "每条 finding 必须带源码位置或命令证据；没证据的怀疑写进 out_of_scope。",
      "verdict=block 只用于：具体失败、契约不符、可复现回归、造假。"
    ].join("\n\n");
  } else if (name === "fix") {
    plan.key = sprint + ".fix." + round;
    plan.label = "只修 blocker";
    plan.agent = "worker";
    plan.output = report("fix." + round);
    plan.outputMode = "file-only";
    plan.schema = IMPL_SCHEMA;
    plan.task = full ? [
      BRIEFING,
      "独立评审判定 block。blocker 清单：",
      JSON.stringify(r.blockers || []).slice(0, 6000),
      "完整评审报告：" + String(lastReviewRef || report("review." + round)),
      "要求：只修这些 blocker，不做顺手优化、不动范围外文件。",
      "若某条你认为不成立，不要争论也不要改——在 notes 里给出源码/命令证据，交给主会话分类。",
      "改完重跑 " + verifyCmd + "。"
    ].join("\n\n") : [
      BRIEFING,
      "只修上一轮的 blocker，不做顺手优化，不动 owned files 之外的文件。",
      "依据：" + report("review." + round) + "（评审 blocker 清单）与上一轮 gate 输出。",
      "若 verify 脚本本身缺失：按 docs/workflow.md §6 的契约创建它（只 rg 那一节；若该脚本本身是本轮交付物也照此办），但不得把检查写成恒真来蒙过。",
      "若某条 blocker 你认为不成立：不要争论也不要改，在 notes 里给源码/命令证据，交主会话分类。",
      "改完重跑 " + verifyCmd + "。"
    ].join("\n\n");
  } else if (name === "fix-verify") {
    plan.key = sprint + ".fix-verify." + round;
    plan.label = "修复失败的验收项";
    plan.agent = "worker";
    plan.output = report("fix-verify." + round);
    plan.outputMode = "file-only";
    plan.schema = IMPL_SCHEMA;
    // 只把**红的**判据交给 fix child：gate stdout 已经瘦到 6 KB，整包再塞回去等于把省下的字节
    // 还给下一个 child。没有 checks（例如 verify.sh 还不存在）就退回原样，但要短。
    const red = ((v || {}).checks || []).filter(function (c) { return !c.ok; });
    const redText = red.length
      ? "共 " + red.length + " 条失败（红的 detail 未截断；全量 tmp/verify." + sprint + ".json）：\n" +
        JSON.stringify(red).slice(0, 4000)
      : JSON.stringify(v).slice(0, 2000);
    plan.task = [
      BRIEFING,
      "机械验收 " + verifyCmd + " 未通过。" + redText,
      "要求：读失败日志，指出是哪个断言/契约失败，最小改动修好它，然后重跑 " + verifyCmd + " 直到通过。",
      "若 " + verifyCmd + " 本身还不存在：按 docs/workflow.md §6 的契约创建它（只 rg 那一节，不要整读；若该脚本本身是本轮交付物也照此办），",
      "但绝不允许把检查写成永远返回 passed 来蒙过——那会在 review 阶段被判定造假。",
      "禁止：为了让它变绿而删除/放宽断言或改期望值——那是造假，会在 review 阶段被拦下。"
    ].join("\n\n");
  } else if (name === "retro") {
    plan.key = sprint + ".retro";
    plan.label = full ? "产出回填条目与下轮调整" : "回填清单与下轮调整";
    plan.agent = "scout";
    plan.output = report("retro");
    plan.outputMode = "file-only";
    plan.schema = RETRO_SCHEMA;
    plan.task = full ? [
      BRIEFING,
      "本 sprint 的关键事实：",
      "- 实施改动：" + JSON.stringify(touched),
      "- 验收：" + JSON.stringify(v).slice(0, 2000),
      "- 评审结论：" + JSON.stringify(r).slice(0, 2000),
      "- 循环历史：" + JSON.stringify(history),
      "任务（只读项目文件，产出待回填清单，不要自己改 docs/）：",
      "1) doc_updates：应写进 " + DOCS_TEXT + " 的具体条目（写清哪一节、结论是什么）。",
      "2) disproved_assumptions：本轮被实测/实做**否证**的假设——这类必须记，否则下轮会重猜。",
      "3) next_adjustments：对下一 sprint 的调整（范围、顺序、风险）。",
      PAPER ? "4) quota_used：本轮受配额资源的实测消耗（没消耗填 0），并核对该资源台账是否已记。" : "4) 台账：核对 profile.extraRules 里声明的台账是否已记；无台账则跳过。",
      "5) 核对 Definition of Done 六条，逐条给证据；不满足的写进 next_adjustments。"
    ].join("\n\n") : [
      BRIEFING,
      "只读项目文件，产出**待回填清单**（不要自己改 docs/）。",
      "依据文件：" + implRep(round) + "、" + report("review." + round) + "、" + report("recon"),
      "1) doc_updates：该写进 " + DOCS_TEXT + " 的具体条目（哪一节、结论是什么）。",
      "2) disproved_assumptions：本轮被实测或实做否证的假设——这类必须记，否则下轮重猜。",
      "3) next_adjustments：对下一 sprint 的范围/顺序/风险调整，并核对 DoD 六条逐条给证据。",
      PAPER ? "4) quota_used：本轮受配额资源的实测消耗（没消耗填 0），并核对该资源台账是否已记。" : "4) 台账：核对 profile.extraRules 里声明的台账是否已记；无台账则跳过。"
    ].join("\n\n");
  }
  return plan;
}

// stagePlan 只回纯数据；这里统一补上模型与子级超时后交给 runs.run。
// 只拷**存在**的键：runs.run 拒绝 undefined 值的键（cwd:undefined 事故）。
function planOpts(p) {
  const o = { label: p.label, agent: p.agent, model: LOCAL, timeoutMs: CH, task: p.task };
  if (p.gate) { o.gate = p.gate; }
  if (p.output) { o.output = p.output; o.outputMode = p.outputMode; }
  if (p.schema) { o.outputSchema = p.schema; }
  return o;
}

// ── 单段模式（args.stage 指定）─────────────────────────────────
if (stage !== null) {
  emit("stage=" + stage + " round=" + stageRound + "（单 child，本地模型）");
  const p = stagePlan(stage, stageRound);
  const child = await runs.run(p.key, planOpts(p));

  if (!child || !child.ok) {
    return {
      sprint: sprint, stage: stage, round: stageRound, state: "failed",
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
  if (stage === "fix") next = "verify(round " + (stageRound + 1) + ")";
  if (stage === "retro") next = "DONE:提交并回填文档";

  return {
    sprint: sprint,
    stage: stage,
    round: stageRound,
    state: "ok",
    verdict: out.verdict || out.status || out.passed || (out.ok === true ? "ready" : "blocked"),
    blockerCount: (out.blockers || []).length,
    filesChangedCount: (out.files_changed || []).length,
    report: child.outputReference || report(stage),
    reused: child.reused === true,
    next: next,
    // C9：上下文由 .pi/extensions/orchestrator-compact.ts 自动压缩，无需人工
    context: "宿主占用由扩展自动处理；结论已落 " + report(stage) + "，细节不必进上下文"
  };
}

// ── 整段模式（args.stage 缺省）：六段 + verify→review→fix 循环 ──

// ── 1. clarify ───────────────────────────────────────────────
emit("1/6 clarify：检查 DoR 并产出执行清单");
const reconPlan = stagePlan("recon", 0);
const recon = await runs.run(reconPlan.key, planOpts(reconPlan));

if (!recon.ok) {
  return { sprint: sprint, state: "failed", step: "recon", error: recon.error };
}
const reconOut = recon.structuredOutput || {};
if (reconOut.ok !== true || (reconOut.blockers || []).length > 0) {
  return {
    sprint: sprint, state: "needs_decision", step: "recon",
    blockers: reconOut.blockers || [], dod_gaps: reconOut.dod_gaps || [],
    report: recon.outputReference
  };
}

// ── 2. implement ─────────────────────────────────────────────
emit("2/6 implement：单写者实施增量");
const implPlan = stagePlan("impl", 0);
const impl = await runs.run(implPlan.key, planOpts(implPlan));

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
implRef = impl.outputReference;

// ── 3..N. verify → review → fix 循环 ─────────────────────────
let round = 0;
let lastVerify = null;
let lastReview = null;
let lastFix = null;
// 改动文件集跨 fix 轮累加：fix 轮会把 impl 没碰过的文件也改了，
// 只拿 implOut.files_changed 会让 round>0 的 review 评一个缩水的范围。
touched = (implOut.files_changed || []).slice();

while (round <= maxFixRounds) {
  emit("3/6 verify：机械验收 " + verifyCmd + "（round " + round + "）");
  const vp = stagePlan("verify", round);
  lastVerify = await runs.run(vp.key, planOpts(vp));

  v = (lastVerify && lastVerify.structuredOutput) || {};
  history.push({ round: round, verify_passed: v.passed === true });
  if (!lastVerify.ok || v.passed !== true) {
    if (round >= maxFixRounds) {
      // 与正常结束、review_blocked 保持同一形状：条数 + 短名字 + 指针，不回整包 checks
      return {
        sprint: sprint, state: "verify_failed", rounds: round,
        failedChecks: ((v || {}).checks || []).filter(function (c) { return !c.ok; }).map(function (c) { return c.name; }),
        report: lastVerify ? lastVerify.outputReference : null,
        fullReport: "tmp/verify." + sprint + ".json", history: history
      };
    }
    emit("验收未过，进入修复轮 " + (round + 1));
    const fp = stagePlan("fix-verify", round);
    lastFix = await runs.run(fp.key, planOpts(fp));
    history.push({ round: round, fix: "verify", status: (lastFix.structuredOutput || {}).status });
    touched = mergeFiles(touched, (lastFix.structuredOutput || {}).files_changed);
    round = round + 1;
    continue;
  }

  emit("4/6 review：独立上下文只读评审（round " + round + "）");
  const rp = stagePlan("review", round);
  lastReview = await runs.run(rp.key, planOpts(rp));

  r = (lastReview && lastReview.structuredOutput) || {};
  history.push({ round: round, review_verdict: r.verdict || "unknown" });
  if (!lastReview.ok) {
    // runs.run 的结果里**没有 error 字段**（§9.η），失败原因在 asyncDir/报告里
    return { sprint: sprint, state: "failed", step: "review", rounds: round,
             reason: "review child 未成功返回（ok=false）",
             report: lastReview.outputReference || null, jobDir: lastReview.asyncDir || null, history: history };
  }
  lastReviewRef = lastReview.outputReference;
  if (r.verdict !== "block") {
    break;
  }
  if (round >= maxFixRounds) {
    // 只回条数 + 短标题 + 指针：blockers 全文动辄几 KB，宿主读它只为分派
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
  const xp = stagePlan("fix", round);
  lastFix = await runs.run(xp.key, planOpts(xp));
  touched = mergeFiles(touched, (lastFix.structuredOutput || {}).files_changed);
  round = round + 1;
}

// ── 6. retro ─────────────────────────────────────────────────
emit("6/6 retro：回填文档与台账");
const retroPlan = stagePlan("retro", 0);
const retro = await runs.run(retroPlan.key, planOpts(retroPlan));

// 返回体只给指针与计数（C10/C12）：notes / out_of_scope / retro 的正文都在报告文件里，
// 全量回传只是把同一段内容再灌一遍宿主的唤醒通知。
return {
  sprint: sprint,
  state: "done",
  rounds: round,
  verdict: r.verdict,
  blockerCount: (r.blockers || []).length,
  noteCount: (r.notes || []).length,
  outOfScopeCount: (r.out_of_scope || []).length,
  quotaUsed: PAPER ? (retro.structuredOutput || {}).quota_used : undefined,
  reports: {
    recon: recon.outputReference,
    impl: impl.outputReference,
    review: lastReview ? lastReview.outputReference : null,
    retro: retro.outputReference
  }
};