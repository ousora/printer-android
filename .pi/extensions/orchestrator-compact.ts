import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

/**
 * 编排会话的自动压缩（见 docs/workflow.md §10 C9）
 *
 * 背景：宿主跑在 qwen-token-plan-individual-cn/qwen3.8-flash。目录里该模型的
 * contextWindow 写的是 **1,000,000**，但 token plan 实际只给 ~256k，超限报 429。
 * 所以这里按 **计划的真实上限 256k** 判定，不信目录值（见 PLAN_TOKEN_LIMIT）。
 *
 * 策略（用户 2026-12-03 指示）：**贴着上限压，不要提前卡小额度**——
 * 超过 256k 也不是必死，pi 有 overflow 恢复（压缩后重试一次），所以留一点余量即可。
 *
 * 触发线（先过冷却闸，再看任一命中）：
 *   冷却：距上次压缩基线新增 < MIN_GAP_TOKENS 就不压（防空转）
 *   A) 占用：tokens >= effectiveWindow * COMPACT_AT_PERCENT（256k × 0.88 ≈ 225k）
 *   B) 增量：距基线新增 >= COMPACT_ON_GROWTH_TOKENS（一段大结果灌进来）
 * 兜底：pi 内置阈值压缩（.pi/settings.json 的 compaction.reserveTokens）
 */

const PLAN_TOKEN_LIMIT = 256_000; // token plan 的真实上下文上限（目录里那个 1M 是假的，2026-12-03 用户订正为 256k）
const COMPACT_AT_PERCENT = 0.88; // ≈176k 起压，留 ~24k 余量给请求本身
const COMPACT_ON_GROWTH_TOKENS = 60_000; // 单段结果常见量级
const MIN_GAP_TOKENS = 20_000; // 冷却

const INSTRUCTIONS = [
	"这是 NetworkPrint sprint 编排会话的例行压缩（docs/workflow.md §10）。",
	"必须保留：当前 sprint 号与各阶段进度（recon/impl/verify/review/fix/retro 的 verdict）、",
	"未处置的 blocker（每条一行）、主会话已做的决策与理由、试纸累计张数、待回填文档条目、git 提交号。",
	"可以丢弃：子代理报告原文、diff、构建/测试日志、被否证假设的推导过程。",
	"细节都在文件里，不要靠摘要保存：tmp/reports/<sprint>.ledger.md（段状态）、",
	"docs/decisions.md（决策）、docs/paper-budget.md（纸张）。压缩后继续自己推进，不要停下来问人。"
].join(" ");

export default function (pi: ExtensionAPI) {
	let lowWater: number | null = null; // 上次压缩后的上下文基线
	let pendingBaseline = false; // 压缩刚结束，等第一个已知 usage 设基线
	let inFlight = false;

	const compact = (ctx: ExtensionContext, why: string) => {
		if (inFlight) return;
		inFlight = true;
		if (ctx.hasUI) ctx.ui.notify(`自动压缩（${why}）`, "info");
		ctx.compact({
			customInstructions: `${why}。${INSTRUCTIONS}`,
			onComplete: () => {
				inFlight = false;
				pendingBaseline = true;
				lowWater = null;
				if (ctx.hasUI) ctx.ui.notify("自动压缩完成，继续推进", "info");
			},
			onError: (error) => {
				inFlight = false;
				pendingBaseline = true;
				lowWater = null;
				if (ctx.hasUI) ctx.ui.notify(`自动压缩失败：${error.message}`, "warning");
			}
		});
	};

	pi.on("turn_end", (_event, ctx) => {
		if (inFlight) return;
		const usage = ctx.getContextUsage();
		const tokens = usage?.tokens ?? null;
		if (tokens === null) return; // 数值未知就不动

		// 目录值可能虚高（本例 1M），一律以计划上限（256k）为准
		const window = Math.min(usage?.contextWindow ?? PLAN_TOKEN_LIMIT, PLAN_TOKEN_LIMIT);

		if (pendingBaseline) {
			pendingBaseline = false;
			lowWater = tokens;
			return;
		}
		if (lowWater === null) lowWater = tokens;
		const growth = tokens - lowWater;
		if (growth < MIN_GAP_TOKENS) return; // 冷却

		if (tokens >= window * COMPACT_AT_PERCENT) {
			compact(ctx, `占用 ${((tokens / window) * 100).toFixed(0)}%（${tokens}/${window}，计划上限）`);
			return;
		}
		if (growth >= COMPACT_ON_GROWTH_TOKENS) {
			compact(ctx, `较上次压缩新增 ${growth} tokens`);
		}
	});

	// 可选手动入口，不需要它流程也能自走
	pi.registerCommand("compact-now", {
		description: "立刻压缩编排会话上下文（保留 sprint 状态与决策，丢弃子代理报告原文）",
		handler: async (args, ctx) => {
			const extra = args.trim();
			lowWater = null;
			compact(ctx, extra ? `手动触发：${extra}` : "手动触发");
		}
	});
}
