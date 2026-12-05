// 并行评审 fanout —— 见 docs/workflow.md §0 硬约束 C4/C5
// 用法：
//   subagent({ workflow: "./.pi/workflows/fanout.js",
//              args: { profile, sprint: "S2-P1", target: "tmp/reports/S2-P1.review.0.md",
//                      angles: ["correctness", "tests"] }, async: true })
//
// 容量约束：本地推理服务只有有限 slot，云端 plan 并发额度低（具体见项目 profile 与
// docs/workflow.md C5）。所以本脚本最多 2 道，且**必须**是 1 本地 + 1 云端；
// 超过 2 个 angle 直接拒绝，不做排队轮转（那只会让第二道撞限额）。
// 只做只读评审/侦察，不写项目文件——并行写者需要 git worktree 隔离，见 workflow.md §0 C8 前置。
// 模型与项目信息一律走 args.profile，无云端模型（models.cloud 为 null）即 rejected。

const profile = args.profile || {};
const REQUIRED = ["repo", "project", "paths.verifyCmd", "paths.reportDir", "models.local"];
const missing = REQUIRED.filter(function (k) {
  return !k.split(".").reduce(function (o, p) { return o && o[p]; }, profile);
});
if (missing.length) return { state: "rejected", reason: "profile 缺字段：" + missing.join(", ") };
if (!profile.models.cloud) {
  return { state: "rejected", reason: "profile.models.cloud 缺失或为 null：fanout 必须 1 本地 + 1 云端，无云端请禁用 fanout" };
}

const LOCAL = profile.models.local;
const CLOUD = profile.models.cloud;

const sprint = args.sprint;
const target = args.target;
if (!sprint || !target) {
  return {
    state: "rejected",
    reason: "args 缺 sprint 或 target：请传 { profile, sprint, target: \"tmp/reports/<sprint>.<段>.md\", angles }"
  };
}
// 去重：runs.all 的 child key 必须唯一，重复 angle 会直接撞 key。
const angles = (args.angles || ["correctness", "simplicity"]).filter(function (a, i, all) {
  return all.indexOf(a) === i;
});
// 子级显式超时（workflow.md §9.z 规则 1：父级 deadline 不能是唯一闸门）
const caps = profile.caps || {};
const CH = Math.max(600000, (args.timeoutMs || caps.parentTimeoutMs || 1800000) - 300000);

if (angles.length > 2) {
  return {
    sprint: sprint,
    state: "rejected",
    reason: "并行上限 2 道（本地 1 slot + 云端限额）；收到 " + angles.length + " 个 angle。拆成两轮，或合并角度。"
  };
}

// 不变式（profile.invariants[]）渲染成一行；invariantsDoc 为 null 时不提锚点。
const INV_LINE = (profile.invariants || []).map(function (s) { return String(s); }).join("；");
const INV_DOC = profile.invariantsDoc ? "（" + profile.invariantsDoc + "）" : "";

const CONTRACT = {
  type: "object",
  properties: {
    angle: { type: "string" },
    verdict: { type: "string", enum: ["ok", "ok_with_notes", "block"] },
    blockers: { type: "array", items: { type: "string" } },
    notes: { type: "array", items: { type: "string" } },
    out_of_scope: { type: "array", items: { type: "string" } }
  },
  required: ["angle", "verdict", "blockers"],
  additionalProperties: false
};

const ANGLE_BRIEF = {
  correctness: "正确性与回归：逻辑是否成立、边界场景是否处理、"
    + "是否违反声明的不变式" + INV_DOC + "（逐条见 task 中的不变式清单）。每条 finding 给源码位置或命令证据。",
  tests: "测试与验证强度：断言是否真的能因行为改变而失败、有没有为了变绿而放宽期望值、"
    + "黄金用例是否覆盖了基准 manifest 声明的场景、机械验收命令（profile.paths.verifyCmd）是否可重复且确定性。",
  simplicity: "最小实现：有没有超出 brief 的抽象层、依赖、配置项、防御性代码；哪一段可以删掉而不丢正确性。",
  perf: "真实负载：大输入下的耗时与内存、有没有整档常驻、预览/渲染是否只处理需要的部分、主线程是否被阻塞。"
};

emit("fanout：" + sprint + "，" + angles.length + " 道只读评审，模型 1 本地 + 1 云端");

const results = await runs.all(angles.map(function (angle, index) {
  return {
    key: sprint + ".fanout." + angle,
    label: "并行评审：" + angle,
    agent: "reviewer",
    // 第一道走本地（唯一 slot），第二道强制云端 —— 两路本地会被服务端串行，纯负收益
    model: index === 0 ? LOCAL : CLOUD,
    timeoutMs: CH,
    outputSchema: CONTRACT,
    task: [
      "项目：" + profile.project + "。sprint：" + sprint,
      "你是独立评审，**只读**：不得修改项目文件，不得派 subagent，不得自行消耗受配额资源。",
      "评审对象（先完整读它，再按其中的证据入口去读源码/产物）：" + target,
      INV_LINE ? "逐条核对不变式" + INV_DOC + "：" + INV_LINE : "本项目未声明不变式（profile.invariants 为空）。",
      "若这个文件不存在或为空（上游段没落盘）：直接 verdict=block，blockers 写「评审对象缺失：" + target + "」，不要凭想象评审。",
      "你的角度是 **" + angle + "**，只管这个角度，别越界复述其他问题。",
      ANGLE_BRIEF[angle] || "自行从评审对象里找出该角度最要紧的三条契约，逐条给证据。",
      "verdict=block 只用于：具体失败、契约不符、可复现回归、或造假（放宽断言蒙过验收）。",
      "没有证据的怀疑写进 out_of_scope，不要写进 blockers。"
    ].join("\n\n")
  };
}));

const rows = results.map(function (res, index) {
  const out = (res && res.structuredOutput) || {};
  return {
    angle: angles[index],
    ok: !!(res && res.ok),
    model: index === 0 ? "local" : "cloud",
    verdict: out.verdict || "unknown",
    blockers: out.blockers || [],
    notes: out.notes || [],
    out_of_scope: out.out_of_scope || [],
    error: res && res.error ? res.error : null
  };
});

const failed = rows.filter(function (row) { return !row.ok; });
const blocked = rows.filter(function (row) { return row.verdict === "block"; });

return {
  sprint: sprint,
  state: failed.length > 0 ? "child_failed" : (blocked.length > 0 ? "review_blocked" : "clean"),
  lanes: rows,
  next: failed.length > 0
    ? "如实上报失败原因；不要换模型重试，也不要改用其它执行方式（workflow.md §5）"
    : (blocked.length > 0 ? "把 blockers 交给 fix 段 worker，只修 blocker" : "可进 retro"),
  // C9：上下文由 .pi/extensions/orchestrator-compact.ts 自动压缩，不需要人工
  context: "两路结论已返回（blocker 共 " + rows.reduce(function (n, row) { return n + row.blockers.length; }, 0) +
    " 条）；细节不必读进宿主上下文，压缩由扩展自动处理"
};