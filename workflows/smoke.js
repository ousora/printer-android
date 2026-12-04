// 工作流**运行时**冒烟测 —— 不是解析测（解析测是 tools/wfcheck.sh）。
//
// 为什么需要它（2026-12-06 实证）：5fecc44 修完 sprint.js 的语法后，我自己在 S2-P0b
// 整段里一次都没走 workflow 入口，全是手派单条 subagent。于是「脚本能不能跑」这件事
// 只有 parse 层的证据，`runs.run` / `emit` / `outputSchema` / 绝对路径落盘 这些运行时
// 契约没有任何一次真实调用背书 —— 正是 wfcheck 注释里骂的那种「文档说验证过但没人再跑」。
//
// 用法：
//   subagent({ workflow: "./workflows/smoke.js", async: true, options: { timeoutMs: 600000 } })
// 期望返回：state=ok，且 checks 全 true。任何一条 false 就是工作流坏了，别去派真活。

const REPO = args.repo || "/home/colin/workspace/printer-android";
const OUT = REPO + "/tmp/reports/_smoke.md";   // 必须绝对路径，见 stage.js 头注

const SCHEMA = {
  type: "object",
  properties: {
    ok: { type: "boolean" },
    first_line: { type: "string" },
    files_read: { type: "number" }
  },
  required: ["ok", "first_line"],
  additionalProperties: false
};

emit("smoke: 派一个本地 scout 做最小真实调用（读 docs/workflow.md 第一行）");

const r = await runs.run("smoke.probe", {
  label: "工作流运行时冒烟探针",
  agent: "scout",
  model: "llama.cpp/qwen3.8-flash-next-iq3_xxs",
  output: OUT,
  outputMode: "file-only",
  timeoutMs: 300000,
  outputSchema: SCHEMA,
  task: [
    "仓库：" + REPO,
    "唯一任务：读 docs/workflow.md，把它的**第一行原文**放进 first_line，ok=true，然后结束。",
    "不要读别的文件、不要改任何文件、不要跑构建。报告文件写一行「smoke ok」即可。"
  ].join("\n")
});

const so = (r && r.structuredOutput) || {};
const checks = {
  run_returned_object: !!(r && typeof r === "object"),
  // 2026-12-06 实测 run 返回的字段名（第一版回传的 run_keys 照出来的）：
  //   key ok asyncDir agent runId output structuredOutput resolvedContext
  //   outputReference outputArtifactPath resumability continuation artifactPaths results
  // ⇒ 成功标志是 **r.ok**，没有 r.error 这个字段（第一版查的是不存在的键 = 永远为真）
  run_ok_true: r && r.ok === true,
  run_key_matches: r && r.key === "smoke.probe",
  run_id_present: !!(r && r.runId),
  structured_output_present: !!r && !!r.structuredOutput,
  first_line_nonempty: typeof so.first_line === "string" && so.first_line.length > 0,
  child_ok_true: so.ok === true,
  // 2026-12-06 实测：runs.run 的返回里**没有 outputPath**，落盘路径在 **outputReference**
  // （stage.js 用的就是它）。第一版 smoke 断言了 r.outputPath → 唯一失败项，而文件其实
  // 已按绝对路径写对 —— 断言写错也会把"正常"判成"坏了"，所以这里同时回传 keys 供对账。
  output_file_at_abs_path: String(r && r.outputReference || "").indexOf(REPO + "/tmp/reports/_smoke.md") === 0
};
const bad = Object.keys(checks).filter(function (k) { return !checks[k]; });

return {
  state: bad.length ? "broken" : "ok",
  failed_checks: bad,
  checks: checks,
  first_line: so.first_line || null,
  run_id: (r && (r.runId || r.id)) || null,
  output_reference: (r && r.outputReference) || null,
  run_keys: r ? Object.keys(r) : [],
  note: bad.length ? "工作流运行时契约有问题，先别派真活" : "运行时链路（emit/runs.run/outputSchema/落盘路径）全部通"
};
