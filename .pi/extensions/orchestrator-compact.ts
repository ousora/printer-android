import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

/**
 * 编排会话的自动压缩（见 docs/workflow.md §10 C9）
 *
 * 背景：宿主自己跑在 qwen-token-plan-individual-cn/qwen3.8-flash，上下文 200k，
 * 逼近上限时 provider 直接 429（不是干净的 overflow 恢复）。而 /compact 是用户命令 ——
 * 人不不在键盘前都不该影响 sprint 能否继续，所以这里自动触发，不需要人工。
 *
 * 触发线（先过冷却闸，再看任一条件命中）：
 *   冷却：距上次压缩后的基线至少新增 MIN_GAP_TOKENS（防"压完立刻再压"的空转）
 *   A) 绝对占用：tokens / contextWindow >= COMPACT_AT_PERCENT
 *   B) 单轮增量：距基线新增 >= COMPACT_ON_GROWTH_TOKENS（子代理结果正在快速灌进来）
 *
 * 不是每段都压：压缩自身要发一次摘要请求，六段全压等于自己制造限流。
 * 兜底还有 .pi/settings.json 的 compaction.reserveTokens（pi 内置阈值压缩）。
 */

const COMPACT_AT_PERCENT = 0.45; // 200k 窗口 ≈ 90k 起压，留一半余量给后续几段
const COMPACT_ON_GROWTH_TOKENS = 24_000; // 一段 subagent 结果的常见量级
const MIN_GAP_TOKENS = 12_000; // 冷却：新增不足这个数就不再压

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
	let pendingBaseline = false; // 压缩刚结束，等第一个已知 usage 来设基线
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
				if (ctx.hasUI) ctx.ui.notify(`自动压缩失败：${error.message}`, "warning");
			}
		});
	};

	pi.on("turn_end", (_event, ctx) => {
		if (inFlight) return;
		const usage = ctx.getContextUsage();
		const tokens = usage?.tokens ?? null;
		if (tokens === null || !usage?.contextWindow) return; // 数值未知就不动

		if (pendingBaseline) {
			pendingBaseline = false;
			lowWater = tokens;
			return;
		}

		const growth = lowWater === null ? tokens : tokens - lowWater;
		if (lowWater === null) lowWater = tokens;

		if (growth < MIN_GAP_TOKENS) return; // 冷却

		const percent = tokens / usage.contextWindow;
		if (percent >= COMPACT_AT_PERCENT) {
			compact(ctx, `占用 ${(percent * 100).toFixed(0)}%（${tokens}/${usage.contextWindow}）`);
			return;
		}
		if (growth >= COMPACT_ON_GROWTH_TOKENS) {
			compact(ctx, `较上次压缩新增 ${growth} tokens`);
		}
	});

	// 手动入口（可选，不依赖它）：需要立刻清场时 /compact-now
	pi.registerCommand("compact-now", {
		description: "立刻压缩编排会话上下文（保留 sprint 状态与决策，丢弃子代理报告原文）",
		handler: async (args, ctx) => {
			const extra = args.trim();
			lowWater = null;
			compact(ctx, extra ? `手动触发：${extra}` : "手动触发");
		}
	});
}
