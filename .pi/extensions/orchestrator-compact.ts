import fs from "node:fs";
import path from "node:path";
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
 *	  tokens >= min(triggerTokens, window * smallWindowPercent)
 *
 * 后面那个比例只在窗口远小于触发线的模型上兼价用，免得绝对阈值永远够不到而上限先撞。
 *
 * 四个阈值不是写死的真相：扩展跑在 pi 进程里（**有 fs**，不同于沙箱里的 workflow 脚本），
 * 所以按 (当前模型, mtime) 缓存读 `.pi/workflow.json` 的 `compaction.default` / `compaction.perModel`
 * （路径可用 `PI_WF_PROFILE` 覆盖），逐字段回退到下面的默认常量。
 * 见 docs/implementation-plan.md §5 P2.3：字段缺失或填错 → **退回下面的默认常量 + stderr 告警一行**，
 * 绝不静默降级（填错不报错、只是永不触发，是本项目最贵的一类 bug，与 §9.y「跳过 ≠ 通过」同源）。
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

// 下面四个常量是**配置缺失/填错时的默认值**，不是唯一真相：真值在项目的
// `.pi/workflow.json` → `compaction.{windowTokens,triggerTokens,hardLimitPercent,smallWindowPercent}`。
// 保留它们 = 「profile 没填时行为等于 P2.3 之前」，所以配置化是纯增量改动。
const PLAN_TOKEN_LIMIT = 256_000; // 默认窗口：token plan 的真实上下文上限（目录申报 1M 是假的，2026-12-03 用户订正）
const COMPACT_AT_TOKENS = 200_000; // 默认触发线（2026-12-04 用户定）
const SMALL_WINDOW_FALLBACK_PERCENT = 0.92; // 默认小窗口比例：窗口远小于触发线时改用比例，不让绝对阈值够不到
const HARD_LIMIT_PERCENT = 0.95; // 默认硬上限：压缩没能把上下文降下来时的兜底，过线就再开枪，不等装填
const TRIGGER_WINDOW_RATIO = 0.88; // triggerTokens >= windowTokens 时的救回比例（那是永不触发的静默失效）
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

// ── 阈值配置层（P2.3）────────────────────────────────────────
// profile 形状：`compaction.default` + `compaction.perModel`（键 = "provider/id" 或裸 id）。
// **逐字段**回退：perModel["provider/id"] → perModel["id"] → default → 下面的硬编码默认值
// （所以 perModel 里只写一个 triggerTokens 时，其余字段仍继承 default，不是整对象覆盖）。
// 为什么必须 perModel：同一台机器上宿主模型窗口差 2–4 倍，共用一个 triggerTokens 必然
// 要么切到本地模型过早压缩、要么切回云端 429。
type CompactionConfig = {
	windowTokens: number;
	triggerTokens: number;
	hardLimitPercent: number;
	smallWindowPercent: number;
	instructions: string | null; // null = 用下面的引擎内置通用文本
	project: string | null; // profile.project，只用来给通用文本第一句加项目名
};

type RawProfile = { section: Record<string, unknown> | null; project: string | null };
type Source = { label: string; value: unknown };

// 缓存键 = modelKey + profile mtime。profile 会边跑边改，模型也会中途换（/model、恢复会话），
// 所以不能每次 hook 都读盘、不能只按 mtime 缓存、更不许 import 时解析一次。
// 注意：**不靠 model_select 事件**刷新 —— 恢复会话不触发它。
let profileCache: { mtimeMs: number; profile: RawProfile } | null = null;
let resolvedCache: { key: string; config: CompactionConfig } | null = null;
const warned = new Set<string>();

const warnOnce = (key: string, message: string) => {
	if (warned.has(key)) return;
	warned.add(key);
	log(message);
};

const objectAt = (value: unknown) =>
	value && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null;

const readProfile = (): RawProfile | null => {
	// R3：读文件与解析全部包起来，任何异常都退回默认值
	try {
		const file = process.env.PI_WF_PROFILE || path.join(process.cwd(), ".pi", "workflow.json");
		let mtimeMs: number;
		try {
			mtimeMs = fs.statSync(file).mtimeMs;
		} catch {
			warnOnce("profile-file", `读不到 profile（${file}）→ 阈值全用默认值`);
			return null;
		}
		if (profileCache && profileCache.mtimeMs === mtimeMs) return profileCache.profile;
		warned.clear(); // profile 变了 → 告警重发一轮（每字段每次变更一行，不是每个 turn 一行）

		let parsed: unknown;
		try {
			parsed = JSON.parse(fs.readFileSync(file, "utf8"));
		} catch (error) {
			warnOnce(
				"profile-json",
				`profile 解析失败（${file}）：${(error as Error)?.message ?? String(error)} → 阈值全用默认值`
			);
			const empty: RawProfile = { section: null, project: null };
			profileCache = { mtimeMs, profile: empty };
			return empty;
		}

		const raw = objectAt(parsed) ?? {};
		const section = objectAt(raw.compaction);
		if (!section) warnOnce("profile-compaction", "profile.compaction 缺失 → 阈值全用默认值");
		const profile: RawProfile = {
			section,
			project: typeof raw.project === "string" && raw.project.trim() ? raw.project.trim() : null
		};
		profileCache = { mtimeMs, profile };
		return profile;
	} catch (error) {
		log(`读 profile 配置异常，已退回默认阈值：${(error as Error)?.message ?? String(error)}`);
		return null;
	}
};

// 数字字段：按来源链取第一个"正数"；非法值告警后继续往下一级找，全都没有就退回硬编码默认值。
// 绝不静默降级 —— 填错不报错、只是永不触发，是本项目最贵的一类 bug（与 §9.y「跳过 ≠ 通过」同源）。
const pickNumber = (modelKey: string, field: string, chain: Source[], fallback: number) => {
	let sawInvalid = false;
	for (const source of chain) {
		if (source.value === undefined || source.value === null) continue;
		const parsed = typeof source.value === "number" ? source.value : Number.NaN;
		if (!Number.isFinite(parsed) || parsed <= 0) {
			sawInvalid = true;
			warnOnce(
				`${modelKey}|${field}|invalid`,
				`profile.compaction.${source.label} 不是正数（${String(source.value)}）→ 继续往下一级找，最终用默认 ${fallback}`
			);
			continue;
		}
		return parsed;
	}
	// 有非法值时不说"缺失"（字段明明在，只是不能用）—— 文案错会让人去查错的地方
	warnOnce(
		`${modelKey}|${field}|missing`,
		sawInvalid
			? `profile.compaction 的 ${field} 全链路都没有效值（非法值见上一条），用默认 ${fallback}`
			: `profile.compaction.default.${field} 缺失，用默认 ${fallback}`
	);
	return fallback;
};

// instructions 的 null 是合法值（= 用引擎内置通用文本），所以不告警
const pickString = (chain: Source[]) => {
	for (const source of chain) {
		if (typeof source.value === "string" && source.value.trim()) return source.value.trim();
	}
	return null;
};

// 当前模型键。pi 的 ctx.model 真实形状是**对象** `{ id, provider, ... }`（见 docs/extensions.md
// §ctx.modelRegistry / ctx.model），只有部分宿主会给字符串。
// ⚠ 2026-12-05 实测事故：第一版只取 `id`，于是 perModel 的「provider/id」键永远命不中，
// 全部静默走 default —— 而单测用的假 ctx.model 恰好是字符串 "provider/id"，所以全绿。
// 教训：fixture 不像真实调用时，断言会把坏判成好（与 selftest 那次 grep 漏锚点同源）。
// 所以这里返回两个键：full = "provider/id"（perModel 的首选键），bare = id（跨 provider 的兜底键）。
const modelKeysOf = (ctx: ExtensionContext) => {
	try {
		const model = (ctx as unknown as { model?: unknown }).model;
		if (typeof model === "string") {
			const slash = model.lastIndexOf("/");
			return { full: model, bare: slash >= 0 ? model.slice(slash + 1) : model };
		}
		const info = objectAt(model);
		const id = info ? ["id", "model", "name"].map((k) => info[k]).find((v) => typeof v === "string") : undefined;
		const provider = info && typeof info.provider === "string" ? info.provider : "";
		if (typeof id !== "string") return { full: "", bare: "" };
		return { full: provider ? `${provider}/${id}` : id, bare: id };
	} catch {
		/* R3 */
	}
	return { full: "", bare: "" };
};

const resolveConfig = (keys: { full: string; bare: string }): CompactionConfig => {
	const modelKey = keys.full || keys.bare;
	try {
		const profile = readProfile();
		const cacheKey = `${modelKey}|${profileCache?.mtimeMs ?? "no-profile"}`;
		if (resolvedCache && resolvedCache.key === cacheKey) return resolvedCache.config;

		const section = profile?.section ?? null;
		const fallbacks: CompactionConfig = {
			windowTokens: PLAN_TOKEN_LIMIT,
			triggerTokens: COMPACT_AT_TOKENS,
			hardLimitPercent: HARD_LIMIT_PERCENT,
			smallWindowPercent: SMALL_WINDOW_FALLBACK_PERCENT,
			instructions: null,
			project: profile?.project ?? null
		};
		// 没有 compaction 段（或整个 profile 读不到）时不 special-case：照样逐字段走一遍链，
		// 让"整段缺失"也打出 1 行段告警 + 4 行字段告警（计划 §5 P2.3 验收要的就是那 5 行）
		const def = objectAt(section?.default) ?? {};
		const perModel = objectAt(section?.perModel) ?? {};
		const bare = keys.bare;
		const full = keys.full;
		// 逐字段回退链：perModel["provider/id"] → perModel["id"] → default → 硬编码默认值。
		// full === bare 时（模型只有 id）只留一级，避免同一个键查两遍、告警重复。
		const chain = (field: string): Source[] => {
			const rows: Source[] = [];
			if (full) rows.push({ label: `perModel["${full}"].${field}`, value: objectAt(perModel[full])?.[field] });
			if (bare && bare !== full) rows.push({ label: `perModel["${bare}"].${field}`, value: objectAt(perModel[bare])?.[field] });
			rows.push({ label: `default.${field}`, value: def[field] });
			return rows;
		};

		const config: CompactionConfig = {
			windowTokens: pickNumber(modelKey, "windowTokens", chain("windowTokens"), fallbacks.windowTokens),
			triggerTokens: pickNumber(modelKey, "triggerTokens", chain("triggerTokens"), fallbacks.triggerTokens),
			hardLimitPercent: pickNumber(modelKey, "hardLimitPercent", chain("hardLimitPercent"), fallbacks.hardLimitPercent),
			smallWindowPercent: pickNumber(
				modelKey,
				"smallWindowPercent",
				chain("smallWindowPercent"),
				fallbacks.smallWindowPercent
			),
			instructions: pickString(chain("instructions")),
			project: profile?.project ?? null
		};

		// triggerTokens >= windowTokens ⇒ 永不触发，属于静默失效，必须挡住：退回 window*0.88 并告警一行
		if (config.triggerTokens >= config.windowTokens) {
			const rescued = Math.floor(config.windowTokens * TRIGGER_WINDOW_RATIO);
			warnOnce(
				`${modelKey}|trigger-vs-window`,
				`profile.compaction：triggerTokens ${config.triggerTokens.toLocaleString()} ≥ windowTokens ${config.windowTokens.toLocaleString()}（永不触发）→ 改用 window*${TRIGGER_WINDOW_RATIO} = ${rescued.toLocaleString()}`
			);
			config.triggerTokens = rescued;
		}

		resolvedCache = { key: cacheKey, config };
		return config;
	} catch (error) {
		log(`解析 profile.compaction 异常，已退回默认阈值：${(error as Error)?.message ?? String(error)}`);
		return {
			windowTokens: PLAN_TOKEN_LIMIT,
			triggerTokens: COMPACT_AT_TOKENS,
			hardLimitPercent: HARD_LIMIT_PERCENT,
			smallWindowPercent: SMALL_WINDOW_FALLBACK_PERCENT,
			instructions: null,
			project: null
		};
	}
};

// profile.compaction.instructions 为空时用这段通用文本（不提任何具体项目）；
// 能拿到 profile.project 时把项目名写进第一句。
const genericInstructions = (project: string | null) => [
	project
		? `这是 ${project} 编排会话的例行压缩（协议见项目的工作流文档）。`
		: "这是编排会话的例行压缩（协议见项目的工作流文档）。",
	"必须保留：当前 sprint 号与各阶段进度（recon/impl/verify/review/fix/retro 的 verdict）、",
	"未处置的 blocker（每条一行）、主会话已做的决策与理由、受配额资源的累计消耗、待回填文档条目、git 提交号。",
	"可以丢弃：子代理报告原文、diff、构建/测试日志、被否证假设的推导过程。",
	"细节都在文件里，不要靠摘要保存：tmp/reports/<sprint>.ledger.md（段状态）、",
	"决策台账与资源台账（路径见 .pi/workflow.json）。压缩后继续自己推进，不要停下来问人。"
].join(" ");

const compactInstructions = (config: CompactionConfig) => config.instructions ?? genericInstructions(config.project);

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
				customInstructions: `${why}。${compactInstructions(resolveConfig(modelKeysOf(ctx)))}`,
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
		const config = resolveConfig(modelKeysOf(ctx));
		const usage = ctx.getContextUsage();
		const tokens = usage?.tokens ?? null;
		if (tokens === null) return null;
		// 目录申报值可能虚高（本例 1M），一律以 profile.compaction.windowTokens（或默认计划上限）为准
		const window = Math.min(usage?.contextWindow ?? config.windowTokens, config.windowTokens);
		const trigger = Math.min(config.triggerTokens, Math.floor(window * config.smallWindowPercent));
		return { tokens, window, trigger, overHard: tokens >= Math.floor(window * config.hardLimitPercent) };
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
