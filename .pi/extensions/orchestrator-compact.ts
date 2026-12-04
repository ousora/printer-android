import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

/**
 * 编排会话的自动压缩（见 docs/workflow.md §10 C9）
 *
 * 背景：宿主跑在 qwen-token-plan-individual-cn/qwen3.8-flash。目录里该模型的
 * contextWindow 写的是 **1,000,000**，但 token plan 实际只给 ~256k，超限报 429。
 * 所以这里按 **计划的真实上限 256k** 判定，不信目录值（见 PLAN_TOKEN_LIMIT）。
 *
 * 触发线（2026-12-04 改成**单一绝对阈值**，用户定的 200k）：
 *
 *	  tokens >= min(COMPACT_AT_TOKENS, window * 0.92)
 *
 * 后面那个 0.92 只在窗口小于 ~217k 的模型上兼价用，免得 200k 永远够不到而上限先撞。
 *
 * 原先还有一条「较上次压缩基线新增 ≥ 60k 就压」的增量闸，**已删除**。原因有实测数据：
 * 摘要本身会逐轮变大（11.7k → 24.4k 字符），压完留下的基线升到 ~50-60k，于是增量闸
 * 总比 88% 占用闸先撞，触发点一路往低漂 —— 本会话 7 次压缩分别发生在
 * 208k / 201k / 132k / 126k / 107k / 108k / 116k。在 256k 的真实计划上限下 110k 起压
 * 等于白丢一半上下文，摘要轮次越多早期细节丢得越狠，对无人值守 sprint 纯负收益。
 *
 * **触发点必须是"run 已结束"（2026-12-06 实测事故）**：pi 的 turn_end 是**每个模型回合**都发
 * （run 还在跑，后面还有工具/后续回复），此时调 ctx.compact() 会**打断正在跑的 turn**：
 * 会话里留下 `content:[] / stopReason:"aborted" / errorMessage:"Operation aborted"` 的空 assistant
 * 消息，用户看到的就是"自动压缩之后会话被打断"，得手打"继续"。证据：10 次压缩里 4 次前面紧跟
 * 这种空 aborted 消息，且全库 aborted 消息 100% 后面就是 compaction（0 例外）。
 * 所以：到线只置 pending，真正压缩放到 `agent_settled`（"no automatic retry, compaction, or queued
 * continuation will run"）；只有撞硬上限（run 里再涨一轮就会 429）才允许当场压 —— 被打断也比 429 强。
 *
 * 兜底：pi 内置阈值压缩（`.pi/settings.json` 的 compaction.reserveTokens）。
 * 注意它算出来是 1M − 30k = 970k，在本模型上**兜不到**，所以这条扩展就是主闸。
 *
 * ⚠ 三条保命规则（2026-12-03 事故：本扩展在后台子进程里崩溃，把整个 sprint 打挂）：
 *   R1 **子进程一律不启用**：项目扩展会被 pi-subagents 的后台 child 一起加载，
 *      headless 里 ctx.compact() 失败 → 回调抛异常 → child 进程 exit 1 → run failed。
 *      用 PI_SUBAGENT_CHILD / PI_SUBAGENT_RUNNER_PID 判定并直接 return。
 *   R2 **回调里绝不碰 ctx**：压缩会替换 session，捕获的 ctx 会变 stale，
 *      访问 ctx.hasUI 会 throw（就是那次事故的栈）。回调只用模块状态 + stderr。
 *   R3 **任何异常都不许外抛**：整个 handler 包 try/catch。扩展崩 = 会话进程崩。
 */

const PLAN_TOKEN_LIMIT = 256_000; // token plan 的真实上下文上限（目录申报 1M 是假的，2026-12-03 用户订正）
const COMPACT_AT_TOKENS = 200_000; // 触发线（2026-12-04 用户定）
const SMALL_WINDOW_FALLBACK_PERCENT = 0.92; // 窗口 < ~217k 时改用比例，不让 200k 够不到
const HARD_LIMIT_PERCENT = 0.95; // 压缩没能把上下文降下来时的兜底：过线就再开枪，不等装填
const SKIP_FOR_CHILDREN = true;

const log = (msg: string) => {
	try {
		process.stderr.write(`[orchestrator-compact] ${msg}\n`);
	} catch {
		/* 没什么比再抛异常更糟 */
	}
};

const isSubagentChild = () =>
	Boolean(process.env.PI_SUBAGENT_CHILD || process.env.PI_SUBAGENT_RUNNER_PID || process.env.PI_SUBAGENT_PARENT_SESSION);

const INSTRUCTIONS = [
	"这是 NetworkPrint sprint 编排会话的例行压缩（docs/workflow.md §10）。",
	"必须保留：当前 sprint 号与各阶段进度（recon/impl/verify/review/fix/retro 的 verdict）、",
	"未处置的 blocker（每条一行）、主会话已做的决策与理由、试纸累计张数、待回填文档条目、git 提交号。",
	"可以丢弃：子代理报告原文、diff、构建/测试日志、被否证假设的推导过程。",
	"细节都在文件里，不要靠摘要保存：tmp/reports/<sprint>.ledger.md（段状态）、",
	"docs/decisions.md（决策）、docs/paper-budget.md（纸张）。压缩后继续自己推进，不要停下来问人。"
].join(" ");

export default function (pi: ExtensionAPI) {
	// R1：后台子进程里彻底不装这个钩子
	if (SKIP_FOR_CHILDREN && isSubagentChild()) {
		log("检测到 PI_SUBAGENT_* → 子进程模式，跳过自动压缩钩子");
		return;
	}
	if (process.env.PI_NO_AUTOCOMPACT === "1") {
		log("PI_NO_AUTOCOMPACT=1 → 已禁用");
		return;
	}

	let armed = true; // 触发后置 false，等到 token 真的降下来（压缩生效）才重新装填
	let pending = false; // 已到线，但等 run 结束（agent_settled）再压，避免打断正在跑的 turn
	let hardShot = false; // 硬上限兜底每一轮只允许开一次，避免在 243k 上方逐轮重跑摘要
	let inFlight = false;

	const startCompact = (ctx: ExtensionContext, why: string) => {
		// R2：把唯一需要 ctx 的判断提前做完，回调里不再碰它
		let canNotify = false;
		try {
			canNotify = Boolean(ctx.hasUI);
		} catch {
			canNotify = false;
		}
		if (inFlight) return;
		inFlight = true;
		if (canNotify) {
			try {
				ctx.ui.notify(`自动压缩（${why}）`, "info");
			} catch {
				/* UI 可能已经换了 */
			}
		}
		log(`触发自动压缩：${why}`);
		try {
			ctx.compact({
				customInstructions: `${why}。${INSTRUCTIONS}`,
				onComplete: () => {
					inFlight = false;
					log("压缩完成，继续推进");
				},
				onError: (error: unknown) => {
					inFlight = false;
					log(`压缩失败（交给 pi 内置阈值兜底）：${(error as Error)?.message ?? String(error)}`);
				}
			});
		} catch (error) {
			inFlight = false;
			log(`compact() 调用即抛错，放弃：${(error as Error)?.message ?? String(error)}`);
		}
	};

	// 读 token / 窗口 / 触发线；数值未知返回 null（不动）
	const measure = (ctx: ExtensionContext) => {
		const usage = ctx.getContextUsage();
		const tokens = usage?.tokens ?? null;
		if (tokens === null) return null;
		// 目录值可能虚高（本例 1M），一律以计划上限（256k）为准
		const window = Math.min(usage?.contextWindow ?? PLAN_TOKEN_LIMIT, PLAN_TOKEN_LIMIT);
		const trigger = Math.min(COMPACT_AT_TOKENS, Math.floor(window * SMALL_WINDOW_FALLBACK_PERCENT));
		return { tokens, window, trigger, overHard: tokens >= Math.floor(window * HARD_LIMIT_PERCENT) };
	};

	pi.on("turn_end", (_event, ctx) => {
		// R3：整段包起来，扩展绝不允许把进程带崩
		try {
			if (inFlight) return;
			if (!ctx.hasUI) return; // 只在交互式编排会话里做
			const m = measure(ctx);
			if (!m) return;
			const { tokens, window, trigger, overHard } = m;

			if (tokens < trigger) {
				armed = true; // 压缩已生效（或还没到线），随时可以再开枪
				pending = false;
				hardShot = false;
				return;
			}
			if (overHard) {
				// run 里再涨一轮就会 429：宁可打断这一轮也要压（429 是整轮白跑，还没有摘要）
				if (hardShot) return;
				hardShot = true;
				armed = false;
				pending = false;
				startCompact(
					ctx,
					`已到 ${tokens.toLocaleString()} tokens，撞硬上限 ${Math.floor(window * HARD_LIMIT_PERCENT).toLocaleString()}（窗口 ${window.toLocaleString()}）`
				);
				return;
			}
			if (!armed) return; // 未看到回落就再置一次 pending 只会刷日志
			armed = false;
			pending = true;
			log(`已到 ${tokens.toLocaleString()} tokens（触发线 ${trigger.toLocaleString()}）→ 等 run 结束后压缩`);
		} catch (error) {
			inFlight = false;
			log(`turn_end 内部异常，已吞掉：${(error as Error)?.message ?? String(error)}`);
		}
	});

	// 只有在 run 完全结束（不会再有重试/压缩/排队的续跑）时压缩，才不会打断任何 turn
	pi.on("agent_settled", (_event, ctx) => {
		try {
			if (!pending || inFlight) return;
			pending = false;
			const m = measure(ctx);
			if (!m || m.tokens < m.trigger) return; // 期间上下文已回落，不压
			startCompact(
				ctx,
				`run 结束，已到 ${m.tokens.toLocaleString()} tokens（触发线 ${m.trigger.toLocaleString()} / 窗口 ${m.window.toLocaleString()}）`
			);
		} catch (error) {
			inFlight = false;
			log(`agent_settled 内部异常，已吞掉：${(error as Error)?.message ?? String(error)}`);
		}
	});

	// 可选手动入口，不需要它流程也能自走
	pi.registerCommand("compact-now", {
		description: "立刻压缩编排会话上下文（保留 sprint 状态与决策，丢弃子代理报告原文）",
		handler: async (args, ctx) => {
			try {
				const extra = (args ?? "").trim();
				armed = false; // 手动触发不等回落，直接开枪
				startCompact(ctx, extra ? `手动触发：${extra}` : "手动触发");
			} catch (error) {
				log(`compact-now 失败：${(error as Error)?.message ?? String(error)}`);
			}
		}
	});
}
