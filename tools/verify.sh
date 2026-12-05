#!/usr/bin/env bash
# tools/verify.sh <sprint-id> —— 机械验证（docs/workflow.md §6 契约）
#
# stdout 最后一行必须是 JSON：
#   {"sprint":"S1-P0","passed":true,"checks":[{"name":"golden_count","ok":true,"detail":"12/12"}]}
# 退出码 0 = 过，非 0 = 不过。skipped 的检查记 ok:true + ok_skipped:true，不算失败。
#
# 判据逐字来自 docs/briefs/S1-P0.md §6；g6_per_sheet_solve 来自 docs/decisions.md
# 2026-12-03 S1-P0 裁定（G6 的判据改为"每版独立求解"）；
# last_sheet_no_backfill（G03）与 one_to_one_case（G11）来自 2026-12-04 review P1-2 的
# 主会话裁定（「加判据，不把措辞改软」）：规格 §6 I6 / §9.5-3 声称的这两条判据必须真存在。
# gradle_skeleton 按 2026-12-03 主会话补裁收紧（不放宽任何一项）：
#   优先 wrapper（./gradlew）→ 单条命令包 timeout（默认 600s，可用 GRADLE_TIMEOUT 临时改）
#   → 额外跑 :cli:compileKotlin（:core:test 不碰 :cli，只跑前者等于骨架只验了一半模块）。
#   2026-12-04 review P1-1 再收紧：必须真跑且必须拿出证据——不静默（去 -q）+ --rerun-tasks
#   + core 的 outputs.upToDateWhen { false }；rc=0 时日志里必须有一条非 UP-TO-DATE/FROM-CACHE/
#   NO-SOURCE/SKIPPED 的 `> Task :core:test` 行，原文写进 detail（docs/workflow.md §9.y）。
# 2026-12-04 宿主裁定（brief §6.1，依据 tmp/reports/S1-P0.verify.2.md §2）再加两条：
#   · golden_baseline_hash —— 入库基准的合并哈希必须等于**写死在本脚本里的常量**（来源提交 714a942，
#     时间线早于本判据，docs/workflow.md §9.y）。旧的 golden_deterministic 只比 before/after，
#     「脏基准 + 脏引擎」能自我合法化（verify r2 §2.2 run6：报「sha256=6c456dc7… 不变」而全绿）。
#   · golden_semantic_dual_track —— 同一份语义判据跑两轨：入库 tests/golden/（锁基准语义）与
#     隔离重生成目录 tmp/golden.regen/（锁引擎行为）；每条 detail 前缀标明轨道，汇总判据标明红在哪一轨。
# **不许为了让脚本变绿而放宽。**
set -uo pipefail

usage() { echo "用法: tools/verify.sh <sprint-id>（当前支持 S1-P0 / S2-P0 / S2-P1a / S2-P1b / S2-P1c / S3-P2a / S3-P2b / S4-P3 / S5-P4 / S6-P5a / S6-P5b / S6-P5c）" >&2; }

sprint=${1:-}
if [ -z "$sprint" ]; then usage; exit 2; fi

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"

# 机器相关的本地值（打印机内网地址、无线 adb 的 ip:port）不入库，见 tools/env.local.sh.example。
# 没配 tools/env.local.sh 时**不猜默认值**：下面三处 device 落到占位地址 127.0.0.1:1，
# `device_online` 一类判据会因为对不上 `adb devices` 而记红（红着交付比绿着撒谎安全）。
[ -f tools/env.local.sh ] && . tools/env.local.sh
printer_ip="${PRINTER_IP:-}"

spec=docs/layout-spec.md
golden_dir=tests/golden
regen_dir=tmp/golden.regen          # gate 专用的隔离重生成目录（tmp/ 不入库，见 .gitignore）

# golden_baseline_hash 的期望常量（brief §6.1，2026-12-04 宿主裁定；基准 v2 于 S2-P0b §6.5 升版，
# v3 于 S2-P0b fix r1 换掉 G15（verify r1 的 B-2，decisions 2026-12-06）后再升版）。
# v1 = bdc49f8749d8662b9c7eecb8e684a627a18059a3c1924a269706a99573c09551   ← 存档，不再作为期望值
#      来源提交 714a942（2026-12-03 23:54 “S1-P0 r1: slot 改物理格号 r*cols+c”）的 G01..G12 合并哈希。
# v2 = 17a2d818483835fa7a3ef9001fa10a98ff25162e422480c1bf614ef85a2c1466   ← 存档，不再作为期望值
#      来源提交 ccbb746（S2-P0b 「基准 v2 落地」）的 G01..G19 合并哈希（G15 = `--up 3 --order down`）。
# v3 = 8a0fdee930e80748ce0fc92b6a3b38d2cbb512fd5addd06e67f15c848bc21a32   ← 当前期望值
#      来源：本次换档的隔离重生成 tmp/golden.v3（G15 → `tmp/a4doc.pdf --pages 1-6 --up 6 --order down`）。
#      v3 同样不是“当场算出来就当过”：
#      ① 换档前后 `cmp tmp/golden.v3/GNN.json tmp/golden.bak.v2/GNN.json` 对 G01..G14 与 G16..G19 全 18 条
#         逐字节相同（§9.y 的「旧基准未被重写」），唯一变的是 G15 一个文件；
#      ② 新 G15 的语义由本脚本的 `baseline_v2_literals` 按 layout-spec §0.1/§2.1/§3.1–3.3/§4 手算锁住
#         （期望值 = 纸张常量 + 样张实测尺寸，不从 G1x.json 反拄），并由 tools/calc_v2_literals.py 独立重算对账；
#      ③ up=3 的整除筛探针从入库基准移进 `layout_options_sequence` 的合成输入（LO-3）⇒ 非规格档位不再
#         进入被锚点守着的基准（layout-spec §0.4）；
#      ④ 锚点提交的时间线早于本判据的本次修改（判据先写期望、后跑 gate），符合 workflow.md §9.y。
GOLDEN_BASELINE_SHA=8a0fdee930e80748ce0fc92b6a3b38d2cbb512fd5addd06e67f15c848bc21a32

# **用例清单单一来源**（S2-P0b §R-3）：权威 = tools/gen_golden.sh 的 `^gen ` 行，
# 派生物 = tests/golden/manifest.txt（每行 `GNN <TAB> 参数串`）。本脚本只从 manifest 取条数与 id，
# 再也不写“恰好 12”。
manifest_file=tests/golden/manifest.txt
n_cases=0
if [ -f "$manifest_file" ]; then
  n_cases=$(grep -c . "$manifest_file" 2> /dev/null || echo 0)
fi

# 容差档位表 = layout-spec §2.1 的六档（= brief §6.2）。全仓唯一权威在本脚本里只写这一处：
# 需要档位的判据段把这个变量当参数传进去，不许在自己的 heredoc 里另写一份数字（B2 裁定）。
tol_json='{"sheetPt": 1e-9, "scale": 1e-6, "ctmABCD": 1e-6, "ctmEF": 1e-4, "cell": 1e-5, "rectSrc": 5e-6}'

# 基准侧相对 HEAD 被改动的文件：两把锁基准的判据（golden_baseline_hash / nup_py_semantics_unchanged）
# 必须在 detail 里点名**同一个文件**——同时响但说的不是同一件事，等于两条无关的偶然红。
golden_edited=$(git diff --name-only HEAD -- tests/golden 2> /dev/null | tr '\n' ' ' || true)

checks_file=$(mktemp)
trap 'rm -f "$checks_file"' EXIT

# 追加一条检查结果（JSON 行）
add_check() { # name  ok(true/false)  detail
  python3 - "$1" "$2" "$3" <<'PY' >> "$checks_file"
import json, sys
print(json.dumps({"name": sys.argv[1], "ok": sys.argv[2] == "true",
                  "detail": sys.argv[3]}, ensure_ascii=False))
PY
}

# 环境不具备的跳过（brief §6：记 skipped 且不影响 passed）
add_skipped() { # name detail
  python3 - "$1" "$2" <<'PY' >> "$checks_file"
import json, sys
print(json.dumps({"name": sys.argv[1], "ok": True, "ok_skipped": True,
                  "detail": sys.argv[2]}, ensure_ascii=False))
PY
}

# 唯一的输出组装点（2026-12-06）：S1-P0 与 S2-P0 两个分支都必须走这里，
# 否则「绿 detail 截断 + 全量落盘 + 体积上限」只在一个分支生效（§9.t 的同类坑：两套实现 = 两条契约）。
emit_result() { # $1=sprint $2=checks_file → stdout 末行 JSON；退出码 0/1/3
  python3 - "$1" "$2" "tmp/verify.$1.json" <<'PY'
import json, sys

# 输出契约（C11，2026-12-06 实测）：一次 S2-P0 gate 的 stdout 是 16,623 字节 / 22 条，其中
# kotlin_engine_golden 单条 5,368 字节 —— 宿主每跑一次就被灌一次，且绿的细节没有信息量。
# 规则：绿判据 detail 截到 GREEN_LIMIT；红判据原样保留（那是证据）；全量 JSON 落文件。
# 总字节仍超 CAP 时**不**改写任何判据的结论（2026-12-06 审计 N1：曾经把 gate_contract 判红来"表示超限"，
# 结果一次真实红 + 一条胖绿就能把"判据有没有蒸发"这条契约结论从 stdout 抹掉，而全量文件在 tmp/ 会被清）。
# 超 CAP 的唯一合法来源是红判据（绿的已截到 40 字）：红是证据，宁可变长。
GREEN_LIMIT = 160
CAP = 8192   # 22 条判据实测 6.0 KB；留 ~2 KB 余量给新增判据，红判据永不截断
trunc = " …[全文 tmp/verify.<sprint>.json]"

try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []

if not checks:
    print(json.dumps({"sprint": sys.argv[1], "passed": False,
                      "checks": [{"name": "verify_internal", "ok": False,
                                  "detail": "没有任何检查结果：gate_contract 自己也没产出，门禁不许当绿"}]},
                     ensure_ascii=False))
    sys.exit(3)

full = {"sprint": sys.argv[1], "passed": all(c["ok"] for c in checks), "checks": checks}
open(sys.argv[3], "w", encoding="utf-8").write(json.dumps(full, ensure_ascii=False, indent=1) + "\n")


def slim(limit):
    out = []
    for c in checks:
        d = c.get("detail") or ""
        if c.get("ok") and len(d) > limit:
            d = d[:limit - len(trunc)].rstrip() + trunc if limit > len(trunc) else trunc.strip()
        out.append({"name": c.get("name"), "ok": c.get("ok"), **({"ok_skipped": True} if c.get("ok_skipped") else {}),
                    "detail": d})
    return out

# 逐步收紧绿的 detail，直到 stdout ≤ CAP；红的永不截断
for limit in (GREEN_LIMIT, 120, 80, 40):
    doc = {"sprint": sys.argv[1], "passed": all(c["ok"] for c in checks), "checks": slim(limit)}
    text = json.dumps(doc, ensure_ascii=False)
    if len(text.encode()) <= CAP:
        break

# 超 CAP 只影响可读性，不影响任何判据的 ok/detail：见块头注释（审计 N1）。

print(text)
sys.exit(0 if doc["passed"] else 1)
PY
}

# 判据段的缺席兜底（docs/workflow.md §9.t / verify r2 的 BL-12）：每段判据 heredoc 跑完**立刻**核对
# 「这一段应有的判据名是否都在 $checks_file 里」；缺席的一律以红补上（detail 标明是补记的）。
# 为什么必须显式调用而不是靠 shell：脚本头是 `set -uo pipefail`（**没有 -e**），而且这里的非零退出码
# 根本不会中断脚本；`pipefail` 也吞掉了 python 中途抛异常的后果。宿主裁定明确不接受「只加 set -e」。
guard_segment() { # 退出码  该段应有的判据名（空格分隔）  段名
  python3 - "$1" "$2" "$3" "$checks_file" <<'PY' >> "$checks_file"
import json, sys
rc_raw, want, label, checks_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw
want = [n for n in want.split() if n]
try:
    have = [json.loads(l).get("name") for l in open(checks_path, encoding="utf-8") if l.strip()]
except Exception:
    have = []          # 连结果文件都读不了：那更要补红，不许静默什么都不写
for name in want:
    if name not in have:
        cause = (f"该段 python 退出码 {rc}：中途抛异常被 pipefail 吞掉" if str(rc) != "0"
                 else "该段 python 退出码 0 却没产出这条判据：被改名？被注释掉？被 if 跳过？")
        print(json.dumps({"name": name, "ok": False,
                          "detail": f"补记的红（{label}）：这段判据没产出 {name}（{cause}；"
                                    "workflow.md §9.t / BL-12）。判据缺席 ≠ 判据通过"}, ensure_ascii=False))
PY
}

# ================================================================ S2-P0 分支（docs/briefs/S2-P0.md §6）
# 判据逐字来自 brief §6.0–§6.5 + §8 的三条宿主裁定；**不许为了让脚本变绿而放宽**。
# 2026-12-04 verify r1 后的裁定（docs/decisions.md 最后 6 行）在本分支加了 7 条：
#   · 六条**行为字面量**单元断言（orientation_forced_literals / gutter_literals / rotate_auto_literals /
#     paper_table_literals / layout_options_sequence / tie_prefers_first_candidate）——字面量来自规格，不来自基准；
#   · nupgeom_parity——归因参照实现与 `nup.py` 的对拍（BL-11）；`nupgeom_ref_only` 改成只扫 `git ls-files`（BL-10 / §9.u）。
# 容差档只有一张表（brief §6.2 = layout-spec §2.1）：sheet W/H 1e-9、scale/ctm[0..3] 1e-6、
# rect/src*/eff* 5e-6、cell 几何 1e-5、ctm[4]/ctm[5] 1e-4、-0.0 按数值相等比。
# 双档归因（§6.2）：runner 同时报 devExact 与 devFromGoldenCell；只有后者红 = 量化噪声，两档同红 = 引擎语义错。
if [ "$sprint" = "S2-P0" ]; then
  fixtures_dir=tests/fixtures
  regen_fx_dir=tmp/fixtures.regen          # fixture 的隔离重生成目录（不就地覆盖 tests/fixtures，同 S1 verify r2 的教训）
  regen_golden_dir=tmp/golden.regen.s2     # nup.py 重生产物的隔离目录（不许碰 tests/golden）
  runner_json=tmp/s2p0_runner.json
  runner_log=tmp/s2p0_runner.log
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-300}

  # ---- 1) golden_baseline_hash（brief §6.0 的 baseline_hash_unchanged：复用 S1 的同一条判据与常量）
  # 效力 = 锁基准未被编辑。runner 只读这份文件，所以它必须先绿。
  n_golden_json=$(ls "$golden_dir"/G??.json 2> /dev/null | wc -l)
  hash_commit=""          # 基准不全时不许引用未初始化变量（set -u）
  if [ "$n_golden_json" -ne "$n_cases" ]; then
    add_check "golden_baseline_hash" "false" "$golden_dir/ 有 $n_golden_json 个 G??.json（manifest 有 $n_cases 行），无法取合并哈希"
  else
    hash_commit=$(cat "$golden_dir"/G??.json | sha256sum | cut -d' ' -f1)
    if [ "$hash_commit" = "$GOLDEN_BASELINE_SHA" ]; then
      add_check "golden_baseline_hash" "true" "sha256=${hash_commit:0:16}… = 写死的常量（脚本头部的锚点升版链 v1 提交 714a942 → v2 提交 ccbb746 → v3 换 G15）→ 入库基准未被编辑（brief §6.0 的 baseline_hash_unchanged，复用 S1 的判据与常量，不另发明一条）"
    else
      add_check "golden_baseline_hash" "false" "sha256=${hash_commit:0:16}… ≠ 期望常量 ${GOLDEN_BASELINE_SHA:0:16}…（基准被编辑或重生成过；S2-P0 禁止重生成入库基准）；相对 HEAD 被改动的基准文件：${golden_edited:-git diff 没现形（改动已提交或来自未跟踪文件）}"
    fi
  fi

  # ---- 1b) golden_case_set（S2-P0b §7 / §R-3：拆掉“恰好 12”这个假事实）
  # 效力 = 锁“用例清单只有一份”。三方必须一致：
  #   ① tools/gen_golden.sh 里的 `^gen ` 行（唯一权威）
  #   ② tests/golden/manifest.txt（权威的行式派生物，入库、可比对）
  #   ③ tests/golden/G??.json（基准文件本身）
  # 缺/多/错位一律红，detail 点名差集——只改其中两处必红（brief §8 硬验收第 2 格，两个方向都要试）。
  python3 - tools/gen_golden.sh "$manifest_file" "$golden_dir" <<'PY' >> "$checks_file"
import json, os, re, sys

name = "golden_case_set"
script, manifest, golden_dir = sys.argv[1], sys.argv[2], sys.argv[3]
problems, notes = [], []

# ① 权威：gen_golden.sh 的 ^gen 行（与 gen_golden.sh 自己的 manifest 派生段同一份解析）
gen_ids, gen_args = [], {}
try:
    for line in open(script, encoding="utf-8"):
        code = line.split("#", 1)[0].rstrip()
        m = re.match(r"^gen\s+(\S+)\s+(.+)$", code)
        if not m:
            continue
        cid, args = m.group(1), " ".join(m.group(2).split())
        if cid in gen_args:
            problems.append(f"{script} 里 {cid} 出现两次（用例清单必须是集合）")
        gen_ids.append(cid)
        gen_args[cid] = args
except OSError as e:
    problems.append(f"读不了 {script}：{e} → 无法取权威清单，不判为绿")
if not gen_ids:
    problems.append(f"{script} 里没有 `^gen ` 行：零用例的权威不许被当成“全部绿”")

# ② manifest
man_ids, man_args = [], {}
try:
    for ln in open(manifest, encoding="utf-8"):
        if not ln.strip():
            continue
        parts = ln.rstrip("\n").split("\t")
        cid = parts[0]
        if cid in man_args:
            problems.append(f"{manifest} 里 {cid} 重复")
        man_ids.append(cid)
        man_args[cid] = parts[1] if len(parts) > 1 else ""
except OSError as e:
    problems.append(f"读不了 {manifest}：{e} → 没派生物就等于没单一来源，不判为绿")
if not man_ids:
    problems.append(f"{manifest} 是空的：零行不许当“清单在位”")

# ③ 基准文件
try:
    file_ids = sorted(f[:-5] for f in os.listdir(golden_dir) if re.fullmatch(r"G\d\d\.json", f))
except OSError as e:
    file_ids = []
    problems.append(f"读不了 {golden_dir}：{e}")


def diff_report(label_a, a, label_b, b):
    """两边都是集合；差集必须点名（detail 里只写“数量不对”等于没说）。"""
    sa, sb = set(a), set(b)
    if sa != sb:
        problems.append(f"{label_a} 有而 {label_b} 没有：{sorted(sa - sb) or '无'}；"
                        f"{label_b} 有而 {label_a} 没有：{sorted(sb - sa) or '无'}")


diff_report("gen_golden.sh 的 ^gen", gen_ids, "manifest", man_ids)
diff_report("manifest", man_ids, "tests/golden/*.json", file_ids)
for cid in sorted(set(gen_ids) & set(man_ids)):
    if gen_args[cid] != man_args[cid]:
        problems.append(f"{cid} 的参数串不一致：manifest={man_args[cid]!r} ≠ 脚本={gen_args[cid]!r}")
for label, ids in (("脚本", gen_ids), ("manifest", man_ids), ("文件", file_ids)):
    if len(ids) != len(set(ids)):
        problems.append(f"{label} 侧有重复 id：{sorted(ids)}")

if problems:
    print(json.dumps({"name": name, "ok": False,
                      "detail": "红（三方：脚本^gen / manifest / 基准文件）：" + "; ".join(problems[:8])
                                + f"（实到 脚本 {len(gen_ids)} 行、manifest {len(man_ids)} 行、文件 {len(file_ids)} 个）"},
                     ensure_ascii=False))
else:
    print(json.dumps({"name": name, "ok": True, "detail": (
        f"三方各 {len(gen_ids)} 个且 id 集合逐字相等（{len(file_ids)} 个基准 = manifest 行数 = gen_golden.sh 的 ^gen 行数）；"
        f"manifest 的参数串与脚本 ^gen 行逐字相同（例：{man_ids[0]} → {man_args[man_ids[0]]}）；"
        f"本脚本不写用例条数，条数从 {manifest} 来 → 只改三处清单里的两处必在这里现形（S2-P0b §R-3）")},
        ensure_ascii=False))
PY
  guard_segment $? "golden_case_set" "S2-P0 §1b 用例清单三方一致块"

  # ---- 1c) baseline_v2_literals（S2-P0b §7 + §R-2）
  # 效力 = 锁基准 v2 新七个用例的**数值语义**（不是锁引擎）。期望值全部由
  #   layout-spec §0.1（纸张常量/MM） + §0.5（默认 margin / --trim-inset） + §2.1（格子公式）
  #   + §3.1（候选枚举） + §3.2（每页 cand） + §3.3（key = max min） + §4（ctm 四步）
  # 加**样张实测尺寸**（pdfinfo 的 MediaBox、gs -sDEVICE=bbox 的墨迹盒）算出来；
  #   不从 G13..G19.json 里拄——那正是 §9.y 要打的「产物给自己发合格证」。
  # 每条期望都写成可复算的算式（下面的算式注释 + detail 里的「期望 ← 算式 ← 实到」三列）；
  # **第三实现 = tools/calc_v2_literals.py（已入库）**：它自己写一份 §2.1/§3.1/§3.2/§4 的公式，
  #   下面把它的 --dump-json 期望与本脚本的期望逐项对（两份独立手实现不一致 ⇒ 红并点名分歧字段）。
  #   「第三实现」只活在一次性目录里 = 空头支票（verify r1 的 m2），所以它必须在 `git ls-files` 里（§9.u）。
  # 容差档只用 §2.1 那张表（本脚本顶部 $tol_json，唯一权威）；本判据实际生效的档在下面 TIER 里派生，
  #   不另写数字（verify r1 的 B-3）。
  python3 - "$golden_dir" "$tol_json" <<'PY' >> "$checks_file"
import json, subprocess, sys

name = "baseline_v2_literals"
golden_dir = sys.argv[1]
TOL = json.loads(sys.argv[2])              # §2.1 六档表（顶部唯一权威），本判据不自带一套数字

MM = 72.0 / 25.4                          # §0.1 = 2.834645669291339
A4W, A4H = 595.276, 841.890               # §0.1：A4 纵；A4 横 = 交换得到（不是另一个常量）
MARGIN = 4 * MM                           # §0.5 --margin 默认 4mm = 11.338582677165356 pt
INSET = 1 * MM                            # §0.5 --trim-inset 默认 1mm
# 样张实测尺寸（tools/samples/build.sh 现生成 → pdfinfo / gs -sDEVICE=bbox 实测，报告 §3.0）：
SRC_A4 = (595.0, 842.0, 0.0, 0.0)              # a4doc / a4test / inv 的 MediaBox = 595×842
SRC_SLIDES = (960.0, 540.0, 0.0, 0.0)          # slides.pdf 的 MediaBox = 960×540
# a4test.pdf 的 gs bbox = 29 29 572 813 → --trim 后 w/h 各 +2·1mm、原点 −1mm（nup.py: load_sources）
SRC_A4TEST_TRIM = ((572 - 29) + 2 * INSET, (813 - 29) + 2 * INSET, 29 - INSET, 29 - INSET)
# inv.pdf 的 gs bbox = 13 424 582 766（票面 200×120mm 在上）
SRC_INV_TRIM = ((582 - 13) + 2 * INSET, (766 - 424) + 2 * INSET, 13 - INSET, 424 - INSET)

# 档位（从 §2.1 表派生，不发明新数字；verify r1 的 B-3 裁定）：
# 本判据的期望是**纯算式**（纸张常量 + 4·MM + 整数 gs 墨迹盒），**不读 golden 的 cell 坐标、不做 r6 重放**，
# 唯一误差源是 golden 的 6 位输出量化（≤ 5e-7）——与 scale 档同源 ⇒ cell / ctm[4-5] 都取 scale 档的值 1e-6。
# 旧写法 cell=1e-5 / ctmEF=1e-4 的理由是「cell 几何已被 r6 量化后再重放」，那条重放只存在于 GoldenRunner 的
# devFromGoldenCell（kotlin_engine_golden 侧），本判据没有 ⇒ 1e-5/1e-4 对这里是「等于没断」（实测余量 28×/203×）。
# 规则（decisions 2026-12-06）：tier ≥ 2× 实测最大偏差 且 tier ≥ 1 个量化步(1e-6)。
TIER = {"sheet": TOL["sheetPt"], "scale": TOL["scale"], "cell": TOL["scale"], "ctmEF": TOL["scale"]}
bad = []
deriv = []            # (kind, 文本)：kind ∈ spec / argv / xcheck（三段式报数用，m1）
hard_checks = []      # 裸 if 硬断言：不比对数值，但必须进账（m1：旧写法 7 条没被计进 159）
maxdev = {t: [0.0, 0, ""] for t in TIER}   # 档 -> [实测最大偏差, 比对次数, 出处]（B-3：detail 要报余量倍数）


def load(case):
    """§9.t：上游读不到就记红「没产出该用例」，不许抽异常把整块吞掉。"""
    try:
        with open(f"{golden_dir}/{case}.json", encoding="utf-8") as fh:
            return json.load(fh)
    except Exception as e:
        bad.append(f"{case}: 读不到基准 JSON（{e}）")
        return None


def cell_wh(sw, sh, cols, rows, margin=MARGIN, gutter=0.0):
    """§2.1 单乘式：cellW = (sheetW − 2·margin − (cols−1)·gutter)/cols（cellH 同理）。"""
    return ((sw - 2 * margin - (cols - 1) * gutter) / cols,
            (sh - 2 * margin - (rows - 1) * gutter) / rows)


def cand(src, cw, ch, rot=False):
    """§3.2：cand = min(cellW/ew, cellH/eh)；extra∈{0,180} 用 effW/effH，90/270 交换。"""
    ew, eh = (src[1], src[0]) if rot else (src[0], src[1])
    return min(cw / ew, ch / eh)


def cell_xy(sw, sh, cols, rows, slot, cw, ch, margin=MARGIN, gutter=0.0):
    """§2.1 格号→坐标：x = margin + (slot%cols)·(cellW+gutter)、y = sheetH − margin − (⌊slot/cols⌋+1)·cellH。"""
    return (margin + (slot % cols) * (cw + gutter),
            sh - margin - (slot // cols + 1) * ch)


def ctm_ef(src, cw, ch, cx, cy, s):
    """§4 四步的 tx/ty（rotCw=0 时 bx = s·ox、by = s·oy、bw = s·srcW、bh = s·srcH）。"""
    return (cx + (cw - s * src[0]) / 2 - s * src[2],
            cy + (ch - s * src[1]) / 2 - s * src[3])


def num(tag, got, want, tier, expr, kind="spec"):
    """绿也要记账：detail 里每格都是「期望 ← 算式 ← 实到」，并且按类别记账（m1 的三段式）。"""
    if not isinstance(got, (int, float)) or isinstance(got, bool):
        bad.append(f"{tag}: 基准里没这个键/不是数值（{got!r}）→ 缺键不判为绿")
        return
    deriv.append((kind, f"{tag} 期望 {want:.6f} ← {expr} ← 实到 {got}"))
    d, slot = abs(got - want), maxdev[tier]
    slot[1] += 1
    if d > slot[0]:
        slot[0], slot[2] = d, tag
    if d > TIER[tier]:
        bad.append(f"{tag}: 实到 {got} ≠ 期望 {want:.6f}（算式：{expr}；档 {TIER[tier]:g}）")


def eq(tag, got, want, kind="spec"):
    deriv.append((kind, f"{tag} 期望 {want!r} ← 手算（§3.1 枚举 + §3.3 目标函数） ← 实到 {got!r}"))
    if got != want:
        bad.append(f"{tag}: 实到 {got!r} ≠ 期望 {want!r}")


def hard_if(tag, cond, why):
    """裸 if 硬断言也进账：旧写法有 7 条不比对数值也不计数（m1），现在每条都记名。"""
    hard_checks.append(tag)
    if not cond:
        bad.append(f"{tag}：{why}")


def seq_slot(doc, sheet):
    """§6 I6 的唯一拼法：版内按格号升序读 pageIndex（0-based）。"""
    return [p["pageIndex"] for p in sorted(sheet["placements"], key=lambda p: p["slot"])]


# 本判据自己算出来的期望值（与 tools/calc_v2_literals.py 逐项对账用，见块尾的第三实现对账）。
mine = {}


def mine_expect(key, value):
    mine[key] = value


def head(case, doc, i, cols, rows, sw, sh, landscape, margin=MARGIN):
    """版头字段：cols/rows 是字面量期望（§3.1 因子筛 + §3.3），sheet 尺寸比纸张常量，cell 比 §2.1 公式。
    同时把这份期望写进 `mine`，供下面的第三实现对账（两份实现逐项不等 ⇒ 红）。"""
    sheets = sorted(doc["sheets"], key=lambda s: s["sheetIndex"])
    if len(sheets) <= i:
        bad.append(f"{case} 版{i + 1}: 基准只有 {len(sheets)} 版")
        return None
    s = sheets[i]
    eq(f"{case}/版{i + 1}.cols×rows", (s.get("cols"), s.get("rows")), (cols, rows))
    eq(f"{case}/版{i + 1}.landscape", s.get("landscape"), landscape)
    num(f"{case}/版{i + 1}.widthPt", s.get("widthPt"), sw, "sheet", f"§0.1 纸张常量（{'横' if landscape else '纵'}）")
    num(f"{case}/版{i + 1}.heightPt", s.get("heightPt"), sh, "sheet", "§0.1 纸张常量")
    cw, ch = cell_wh(sw, sh, cols, rows, margin)
    num(f"{case}/版{i + 1}.cellWPt", s.get("cellWPt"), cw, "cell",
        f"§2.1 ({sw} − 2·{margin:.6f} − {cols - 1}·0)/{cols}")
    num(f"{case}/版{i + 1}.cellHPt", s.get("cellHPt"), ch, "cell",
        f"§2.1 ({sh} − 2·{margin:.6f} − {rows - 1}·0)/{rows}")
    for fld, val in (("cols", cols), ("rows", rows), ("sheetW", sw), ("sheetH", sh),
                     ("cellW", cw), ("cellH", ch)):
        mine_expect(f"{case}.{i}.{fld}", val)
    return s


# ================================================================ G13：cap=+∞ 端到端（与 G10 只差一个开关）
# a4test --up 1 --trim --allow-upscale：§3.1 auto 的纵 1×1 vs 横 1×1：
#   纵：cell (595.276 − 2·11.338583) = 572.598835 × 819.212835 → key = min(572.598835/548.669291, 819.212835/789.669291)
#       = min(1.043614, 1.037413) = 1.037413（高是限制边）
#   横：cell 819.212835 × 572.598835 → key = min(819.212835/548.669291, 572.598835/789.669291) = 0.725112
#   §3.3 取最大 ⇒ 纵 1×1；cap=+∞（I3）不裁剪 ⇒ scale = 1.037413 > 1.0
d = load("G13")
if d:
    for k, want in (("paper", "a4"), ("up", 1), ("trim", True), ("allowUpscale", True),
                    ("orientation", "auto"), ("rotate", "none"), ("reverse", False),
                    ("order", "across"), ("marginMm", 4.0), ("gutterMm", 0.0)):
        eq(f"G13.{k}", d.get(k), want, "argv")
    s = head("G13", d, 0, 1, 1, A4W, A4H, False)
    if s:
        cw, ch = cell_wh(A4W, A4H, 1, 1)
        want = cand(SRC_A4TEST_TRIM, cw, ch)
        num("G13.minScale", s.get("minScale"), want, "scale",
            f"min({cw:.6f}/{SRC_A4TEST_TRIM[0]:.6f}={cand(SRC_A4TEST_TRIM, cw, ch):.6f} 高边) 且 cap=+∞ 不裁剪")
        mine_expect("G13.0.minScale", want)
        # 硬断言：这就是 allowUpscale=false 时会被削成 1.0 的那一个分支
        hard_if("G13.minScale > 1.0", (s.get("minScale") or 0) > 1.0,
                f"实到 {s.get('minScale')} ≤ 1.0 → cap=+∞ 分支没被跑到（G13 白加）")
        for p in s["placements"]:
            num(f"G13.slot{p['slot']}.scale", p.get("scale"), want, "scale", "同上（单页单格）")
            ex, ey = cell_xy(A4W, A4H, 1, 1, p["slot"], cw, ch)
            tx, ty = ctm_ef(SRC_A4TEST_TRIM, cw, ch, ex, ey, want)
            num(f"G13.slot{p['slot']}.ctm[4]", p["ctm"][4], tx, "ctmEF",
                f"§4 tx = {ex:.6f} + ({cw:.6f} − s·{SRC_A4TEST_TRIM[0]:.6f})/2 − s·{SRC_A4TEST_TRIM[2]:.6f}")
            num(f"G13.slot{p['slot']}.ctm[5]", p["ctm"][5], ty, "ctmEF",
                f"§4 ty = {ey:.6f} + ({ch:.6f} − s·{SRC_A4TEST_TRIM[1]:.6f})/2 − s·{SRC_A4TEST_TRIM[3]:.6f}")
            if p["slot"] == 0:
                mine_expect("G13.0.ctm4.slot0", tx)
                mine_expect("G13.0.ctm5.slot0", ty)
        # 宿主裁定的配对断言：G10 与 G13 只差 --allow-upscale ⇒ 版面/页序必须同（钉住「唯一变量是 cap」）
        # ——产物比产物（期望侧是 G10 的实到值），所以计进 xcheck 而不计进「手算期望」（m1）
        d10 = load("G10")
        if d10:
            s10 = sorted(d10["sheets"], key=lambda x: x["sheetIndex"])[0]
            eq("G10↔G13 版面", (s10["cols"], s10["rows"], s10["widthPt"], s10["heightPt"]),
               (s["cols"], s["rows"], round(s["widthPt"], 6), round(s["heightPt"], 6)), "xcheck")
            eq("G10↔G13 slot→pageIndex", seq_slot(d10, s10), seq_slot(d, s), "xcheck")
        else:
            bad.append("G10 读不到 → G10↔G13 的对照配对无法断言")

# ================================================================ G14：up=9 的整除筛
# slides --up 9：§3.1 里 9 的因子只有 1/3/9 ⇒ 候选只有 1×9 / 3×3 / 9×1 ×纵/横 共 6 个；
#   源页 960×540：纵 3×3 cell 190.866278×273.070945 → key 0.198819；横 3×3 cell 273.070945×190.866278
#   → key = min(273.070945/960, 190.866278/540) = min(0.284449, 0.353456) = 0.284449 ← 六个候选里最大
#   （其余：1×9 纵 0.168562、9×1 纵 0.066273、1×9 横 0.117819、9×1 横 0.094816）
d = load("G14")
if d:
    for k, want in (("up", 9), ("orientation", "auto"), ("rotate", "none"), ("trim", False),
                    ("reverse", False), ("order", "across"), ("marginMm", 4.0)):
        eq(f"G14.{k}", d.get(k), want, "argv")
    s = head("G14", d, 0, 3, 3, A4H, A4W, True)
    if s:
        cw, ch = cell_wh(A4H, A4W, 3, 3)
        want = cand(SRC_SLIDES, cw, ch)
        num("G14.minScale", s.get("minScale"), want, "scale",
            f"min({cw:.6f}/960={cw / 960:.6f}, {ch:.6f}/540={ch / 540:.6f})")
        mine_expect("G14.0.minScale", want)
        for p in s["placements"]:
            num(f"G14.slot{p['slot']}.scale", p.get("scale"), want, "scale", "同版同比例（§3.3）")
        eq("G14.页数/格数", (len(s["placements"]), s["cols"] * s["rows"]), (4, 9))
        eq("G14.slots", [p["slot"] for p in s["placements"]], [0, 1, 2, 3])
        eq("G14.slot→pageIndex", seq_slot(d, s), [0, 1, 2, 3])
        eq("G14.版数", len(d["sheets"]), 1)

# ================================================================ G15：up=6 的整除筛 + down 序（fix r1 换档，verify r1 的 B-2）
# a4doc --pages 1-6 --up 6 --order down：§3.1 的 `up % cols != 0` 把 cols 削到因子 {1,2,3,6} ⇒ 纵 1×6/2×3/3×2/6×1、
#   横同四列，共 8 个候选（源页 595×842，不 trim、原点 (0,0)，rotate=none ⇒ extra 只有 0）：
#     纵 1×6 cell 572.598835×136.535472 key min(0.962351, 0.162156) = 0.162156
#     纵 2×3 cell 286.299417×273.070945 key min(0.481175, 0.324312) = 0.324312
#     纵 3×2 cell 190.866278×409.606417 key min(0.320784, 0.486468) = 0.320784
#     纵 6×1 cell  95.433139×819.212835 key min(0.160392, 0.972937) = 0.160392
#     横 1×6 cell 819.212835× 95.433139 key min(1.376828, 0.113341) = 0.113341
#     横 2×3 cell 409.606417×190.866278 key min(0.688414, 0.226682) = 0.226682
#     横 3×2 cell 273.070945×286.299417 key min(0.458943, 0.340023) = 0.340023 ← 八个里最大（§3.3）
#     横 6×1 cell 136.535472×572.598835 key min(0.229471, 0.680046) = 0.229471
#   ⇒ 选中横 3×2（841.890×595.276）、scale = 286.29941732283464/842 = 0.340023；6 页恰好满 6 格。
#   down 序（§2.1）：c = ⌊i/rows⌋、r = i mod rows、slot = r·cols + c ⇒ cols=3/rows=2 时
#     i=0..5 → (c,r) = (0,0)(0,1)(1,0)(1,1)(2,0)(2,1) → slot = [0,3,1,4,2,5] ≠ across 的 [0,1,2,3,4,5]
#     ⇒ 格号升序读页 = [0,2,4,1,3,5]。旧 G15（up=3 ⇒ rows=1）下两序退化同值，插不插 down 都看不出来（§12.8）。
# 旧 G15 的两条死断言随之删掉（m1）：`G15.整除筛` 两侧都是本脚本自己的字面量（不读基准、不读引擎，
#   永远不红）；`G15.末版满（3==up）` 比的是 `len(placements)` 与 `d["up"]`，两边都从基准读回，而 `up` 已由
#   argv 面钉住。up=3 的整除筛探针现在在 `layout_options_sequence` 的 LO-3（合成轨，不进基准，§0.4）。
d = load("G15")
if d:
    for k, want in (("up", 6), ("order", "down"), ("orientation", "auto"), ("rotate", "none"),
                    ("reverse", False), ("trim", False), ("marginMm", 4.0), ("gutterMm", 0.0)):
        eq(f"G15.{k}", d.get(k), want, "argv")
    s = head("G15", d, 0, 3, 2, A4H, A4W, True)
    if s:
        cw, ch = cell_wh(A4H, A4W, 3, 2)
        want = cand(SRC_A4, cw, ch)
        num("G15.minScale", s.get("minScale"), want, "scale",
            f"min({cw:.6f}/595={cw / 595:.6f}, {ch:.6f}/842={ch / 842:.6f}) ← 高是限制边")
        mine_expect("G15.0.minScale", want)
        for p in s["placements"]:
            num(f"G15.slot{p['slot']}.scale", p.get("scale"), want, "scale", "同版同比例（§3.3）")
            ex, ey = cell_xy(A4H, A4W, 3, 2, p["slot"], cw, ch)
            tx, ty = ctm_ef(SRC_A4, cw, ch, ex, ey, want)
            num(f"G15.slot{p['slot']}.ctm[4]", p["ctm"][4], tx, "ctmEF",
                f"§4 tx = {ex:.6f} + ({cw:.6f} − s·{SRC_A4[0]:.6f})/2 − s·{SRC_A4[2]:.6f}")
            num(f"G15.slot{p['slot']}.ctm[5]", p["ctm"][5], ty, "ctmEF",
                f"§4 ty = {ey:.6f} + ({ch:.6f} − s·{SRC_A4[1]:.6f})/2 − s·{SRC_A4[3]:.6f}")
            if p["slot"] == 0:
                mine_expect("G15.0.ctm4.slot0", tx)
                mine_expect("G15.0.ctm5.slot0", ty)
        # 页序 → 格号（§2.1 的 down 公式，期望是算出来的序列，不是从基准读回）
        eq("G15.页序→slot（down：c=⌊i/rows⌋、r=i mod rows、slot=r·cols+c）",
           [(p["pageIndex"], p["slot"]) for p in sorted(s["placements"], key=lambda p: p["pageIndex"])],
           [(0, 0), (1, 3), (2, 1), (3, 4), (4, 2), (5, 5)])
        eq("G15.slot→pageIndex（格号升序读页）", seq_slot(d, s), [0, 2, 4, 1, 3, 5])
        eq("G15.满版（6 页 = 3·2 格）", (len(s["placements"]), s["cols"] * s["rows"]), (6, 6))
        eq("G15.版数（6 页 ÷ up 6 = 1 版）", len(d["sheets"]), 1)
        # 本用例存在的理由：down 必须与 across 不同序（rows>1 ⇒ 可观测）。写坏 DOWN 时这里与 G02 同红。
        hard_if("G15.down 不是退化的单行序",
                [p["slot"] for p in sorted(s["placements"], key=lambda p: p["pageIndex"])]
                != list(range(len(s["placements"]))),
                "页序→slot 与 across 相同 → rows=1 退化，这条用例测不了页序（§12.8）")

# ================================================================ G16：margin=0 顶格退化
# a4doc --pages 1-4 --up 4 --margin 0：margin=0 时 cellW 必须 == sheetW/cols 精确（2·margin 漏乘只在 0 上现形）；
#   候选 key（margin=0）：纵 1×4 0.249967、2×2 0.499935、4×1 0.250116、横 1×4 0.176745、2×2 0.353489、4×1 0.353735
#   ⇒ 选纵 2×2，scale = min(297.638/595, 420.945/842) = min(0.500232, 0.499935) = 0.499935
d = load("G16")
if d:
    eq("G16.marginMm", d.get("marginMm"), 0.0, "argv")
    eq("G16.up", d.get("up"), 4, "argv")
    s = head("G16", d, 0, 2, 2, A4W, A4H, False, margin=0.0)
    if s:
        cw, ch = cell_wh(A4W, A4H, 2, 2, 0.0)
        num("G16.cell·cols == sheetW", s["cols"] * s["cellWPt"], A4W, "cell", "margin=0 ⇒ cellW = sheetW/cols 精确")
        want = cand(SRC_A4, cw, ch)
        num("G16.minScale", s.get("minScale"), want, "scale",
            f"min({cw:.6f}/595={cw / 595:.6f}, {ch:.6f}/842={ch / 842:.6f})")
        mine_expect("G16.0.minScale", want)
        for k, c in enumerate(sorted(s["cells"], key=lambda c: c["slot"])):
            ex, ey = cell_xy(A4W, A4H, 2, 2, k, cw, ch, margin=0.0)
            num(f"G16.cells[{k}].x", c.get("x"), ex, "cell", "§2.1 x = margin(0) + (slot%2)·cellW")
            num(f"G16.cells[{k}].y", c.get("y"), ey, "cell", "§2.1 y = sheetH − margin(0) − (⌊slot/2⌋+1)·cellH")
        # 顶格退化：margin=0 ⇒ 每个格原点必须是 (cellW, cellH) 的整数倍（页边距项整项消失）。
        # 不是「除第一格外别的都不得在原点上」：2×2 本来就有四格，只有「是不是格尺寸的整数倍」能钉住漏乘 2·margin。
        for c in sorted(s["cells"], key=lambda c: c["slot"]):
            dx = min(abs(c["x"]) % cw, cw - abs(c["x"]) % cw)
            dy = min(abs(c["y"]) % ch, ch - abs(c["y"]) % ch)
            hard_if(f"G16.cell{c['slot']} 原点是格尺寸的整数倍",
                    dx <= TIER["cell"] and dy <= TIER["cell"],
                    f"dx={dx:.3e} dy={dy:.3e} → margin=0 的顶格退化没钉住")
        # 旧这里的 `G16.cells[0].(x,y)` 已删：上面四对 cells[k].x/.y 逐条断过同一批数字，它永远不可能单独红（m1）。

# ================================================================ G17：loader 页序面（reverse）
# a4doc --pages 1-4 --up 2 --reverse：nup.py: load_sources 整表反转 ⇒ 组内页序 (3,2) 然后 (1,0)；
#   版面与 G01 同一份候选（reverse 不改版面）：四个候选 key 0.486468/0.481175/0.340023/0.680046 ⇒ 横 2×1
d = load("G17")
if d:
    eq("G17.reverse", d.get("reverse"), True, "argv")
    eq("G17.up", d.get("up"), 2, "argv")
    sheets = sorted(d["sheets"], key=lambda s: s["sheetIndex"])
    hard_if("G17 版数 = 2", len(sheets) == 2, f"实到 {len(sheets)}（4 页 ÷ up 2 应两版）")
    s0 = head("G17", d, 0, 2, 1, A4H, A4W, True)
    s1 = head("G17", d, 1, 2, 1, A4H, A4W, True)
    if s0 and s1:
        cw, ch = cell_wh(A4H, A4W, 2, 1)
        want = cand(SRC_A4, cw, ch)
        for i, sh in enumerate((s0, s1)):
            num(f"G17.版{i + 1}.minScale", sh.get("minScale"), want, "scale",
                f"min({cw:.6f}/595={cw / 595:.6f}, {ch:.6f}/842={ch / 842:.6f})")
            mine_expect(f"G17.{i}.minScale", want)
        # 页序本身是 loader 面（nup.py 的 pages.reverse()）：期望 [3,2,1,0] 是手算的页序约定
        eq("G17.slot→pageIndex", seq_slot(d, s0) + seq_slot(d, s1), [3, 2, 1, 0])
        d01 = load("G01")
        if d01:
            seq01 = [p["pageIndex"] for sh in sorted(d01["sheets"], key=lambda x: x["sheetIndex"])
                     for p in sorted(sh["placements"], key=lambda p: p["slot"])]
            # 产物比产物（期望侧是 G01 的实到页序）⇒ 计进配对照，不计进手算期望（m1）
            eq("G17 页序与 G01 相反", seq_slot(d, s0) + seq_slot(d, s1), list(reversed(seq01)), "xcheck")
        else:
            bad.append("G01 读不到 → G17 的「与 G01 页序相反」无法断言")
        eq("G17 逐 placement (docIndex,pageIndex)",
           [(sh["sheetIndex"], p["slot"], p["docIndex"], p["pageIndex"]) for sh in (s0, s1) for p in sorted(sh["placements"], key=lambda p: p["slot"])],
           [(1, 0, 0, 3), (1, 1, 0, 2), (2, 0, 0, 1), (2, 1, 0, 0)])

# ================================================================ G18：trim × 强制方向 × 旋转
# inv --up 4 --orientation landscape --rotate auto --trim：§3.1 强制横向 ⇒ 只枚举横向块（BL-7）；
#   源页（trim）= gs bbox 13 424 582 766 加 2·1mm ⇒ 574.669291×347.669291，原点 (10.165354, 421.165354)；
#   横向候选 key（§3.2 取 cand 最大的 extra）：1×4 0.411741、2×2 0.712769、4×1 0.589075 ⇒ 2×2；
#   extra=90 给 min(409.606417/347.669291, 286.299417/574.669291) = 0.498199 < 0.712769 ⇒ rotateCw = 0
d = load("G18")
if d:
    for k, want in (("orientation", "landscape"), ("rotate", "auto"), ("trim", True), ("up", 4),
                    ("order", "across"), ("reverse", False), ("marginMm", 4.0)):
        eq(f"G18.{k}", d.get(k), want, "argv")
    s = head("G18", d, 0, 2, 2, A4H, A4W, True)
    if s:
        cw, ch = cell_wh(A4H, A4W, 2, 2)
        want = cand(SRC_INV_TRIM, cw, ch)
        num("G18.minScale", s.get("minScale"), want, "scale",
            f"min({cw:.6f}/{SRC_INV_TRIM[0]:.6f}={cw / SRC_INV_TRIM[0]:.6f}, {ch:.6f}/{SRC_INV_TRIM[1]:.6f}={ch / SRC_INV_TRIM[1]:.6f})")
        mine_expect("G18.0.minScale", want)
        for p in s["placements"]:
            eq(f"G18.slot{p['slot']}.rotateCw", p.get("rotateCw"), 0)
            # eff* 必须与 rotCw 一致（§5：rotCw∈{0,180} ⇒ eff = src；90/270 ⇒ 交换）——单份产物内部自洽
            # 的真不变式，但不是对外期望值 ⇒ 计进配对照（m1）
            eq(f"G18.slot{p['slot']} eff*/rotCw 一致",
               (round(p["effWidthPt"], 6), round(p["effHeightPt"], 6)),
               (round(p["srcWidthPt"], 6), round(p["srcHeightPt"], 6)), "xcheck")
            num(f"G18.slot{p['slot']}.scale", p.get("scale"), want, "scale", "同版同比例")
            ex, ey = cell_xy(A4H, A4W, 2, 2, p["slot"], cw, ch)
            tx, ty = ctm_ef(SRC_INV_TRIM, cw, ch, ex, ey, want)
            num(f"G18.slot{p['slot']}.ctm[4]", p["ctm"][4], tx, "ctmEF",
                f"§4 tx = {ex:.6f} + ({cw:.6f} − s·{SRC_INV_TRIM[0]:.6f})/2 − s·{SRC_INV_TRIM[2]:.6f}")
            num(f"G18.slot{p['slot']}.ctm[5]", p["ctm"][5], ty, "ctmEF",
                f"§4 ty = {ey:.6f} + ({ch:.6f} − s·{SRC_INV_TRIM[1]:.6f})/2 − s·{SRC_INV_TRIM[3]:.6f}")
            if p["slot"] == 0:
                mine_expect("G18.0.ctm4.slot0", tx)
                mine_expect("G18.0.ctm5.slot0", ty)
            # I2 的原点偏移必须真出现：这里的 1e-6 不是容差档，是「非零指纹」门槛（比档位宽、比 0 严）
            hard_if(f"G18.slot{p['slot']} ctm[4]/ctm[5] 非零（I2）",
                    not (abs(p["ctm"][4]) <= 1e-6 or abs(p["ctm"][5]) <= 1e-6),
                    f"ctm[4]/ctm[5] 有一个为 0（{p['ctm'][4]}/{p['ctm'][5]}）→ I2 的原点偏移没出现")

# ================================================================ G19：3 文档合并 + 每版独立求解
# inv(4) + a4test(1) + slides(4) --up 6 ⇒ 9 页 → 版1 满 6（doc0×4 + doc1 + doc2）、版2 只余 3（doc2）；
#   分组按 §2.2 的页序号切片，不按文档边界（brief §5.1 已裁定不断「文档边界」）；
#   版1 候选 key 最大 = 纵 2×3：min(A4 页 0.324312, 幻灯片 0.298229) = 0.298229；
#   版2 候选 key 最大 = 横 2×3：min(409.606417/960, 190.866278/540) = 0.353456 ⇒ 两版取向与比例都不同
d = load("G19")
if d:
    for k, want in (("up", 6), ("order", "across"), ("orientation", "auto"), ("rotate", "none"),
                    ("trim", False), ("reverse", False), ("marginMm", 4.0)):
        eq(f"G19.{k}", d.get(k), want, "argv")
    sheets = sorted(d["sheets"], key=lambda s: s["sheetIndex"])
    hard_if("G19 版数 = 2", len(sheets) == 2, f"实到 {len(sheets)}（9 页 ÷ up 6 应两版）")
    s0 = head("G19", d, 0, 2, 3, A4W, A4H, False)
    s1 = head("G19", d, 1, 2, 3, A4H, A4W, True)
    if s0 and s1:
        cw0, ch0 = cell_wh(A4W, A4H, 2, 3)
        cw1, ch1 = cell_wh(A4H, A4W, 2, 3)
        k0 = min(cand(SRC_A4, cw0, ch0), cand(SRC_SLIDES, cw0, ch0))
        k1 = cand(SRC_SLIDES, cw1, ch1)
        num("G19.版1.minScale", s0.get("minScale"), k0, "scale",
            f"min over 页：A4 页 {cand(SRC_A4, cw0, ch0):.6f}、幻灯片 {cand(SRC_SLIDES, cw0, ch0):.6f} ← 幻灯片是限制页")
        num("G19.版2.minScale", s1.get("minScale"), k1, "scale",
            f"min({cw1:.6f}/960={cw1 / 960:.6f}, {ch1:.6f}/540={ch1 / 540:.6f})")
        mine_expect("G19.0.minScale", k0)
        mine_expect("G19.1.minScale", k1)
        # 下面两条都被上面的两个常数期望蕴含（抓不到新事实），但它们是「每版独立求解」这句话的存照，
        # 所以保留并计进配对照，不再计进「手算期望」（m1）
        eq("G19 每版独立求解（版间 minScale 不同）", round(s0["minScale"], 6) != round(s1["minScale"], 6), True, "xcheck")
        eq("G19 分组", [len(sh["placements"]) for sh in sheets], [6, 3])
        eq("G19 版1 的 docIndex 列", [p["docIndex"] for p in sorted(s0["placements"], key=lambda p: p["slot"])],
           [0, 0, 0, 0, 1, 2])
        eq("G19.docIndex 集", sorted({p["docIndex"] for sh in sheets for p in sh["placements"]}), [0, 1, 2], "xcheck")
        eq("G19 页数", sum(len(sh["placements"]) for sh in sheets), 9)

# ---- 第三实现对账（verify r1 的 m2）：tools/calc_v2_literals.py 自己写一份 §2.1/§3.1/§3.2/§4 的公式，
#      把它的期望与本脚本的期望逐项比。两边都是纯算式 ⇒ 分歧就是实现写歪了，不是量化噪声（1e-9 只是浮点余量）。
CALC = "tools/calc_v2_literals.py"
calc_bad, calc_n = [], 0
try:
    r = subprocess.run([sys.executable or "python3", CALC, "--dump-json"], capture_output=True, text=True)
    if r.returncode != 0:
        calc_bad.append(f"{CALC} --dump-json rc={r.returncode}：{r.stderr.strip()[-200:]}")
    else:
        theirs = json.loads(r.stdout)
        only_mine = sorted(set(mine) - set(theirs))
        only_theirs = sorted(set(theirs) - set(mine))
        if only_mine:
            calc_bad.append(f"第三实现缺字段（本脚本有、它没有）：{only_mine}")
        if only_theirs:
            calc_bad.append(f"本脚本缺字段（它有、本脚本没有）：{only_theirs}")
        for key in sorted(set(mine) & set(theirs)):
            a, b = mine[key], theirs[key]
            if not isinstance(a, (int, float)) or isinstance(a, bool) \
                    or not isinstance(b, (int, float)) or isinstance(b, bool):
                calc_bad.append(f"{key}: 两边不全是数值（{a!r} vs {b!r}）")
            elif abs(a - b) > 1e-9:
                calc_bad.append(f"{key}: 两份独立手实现分歧 本脚本 {a!r} vs {CALC} {b!r}（差 {abs(a - b):.3e}）")
        calc_n = len(set(mine) & set(theirs))
except Exception as e:
    calc_bad.append(f"读不了 {CALC}：{e} → 「第三实现」不许是空头支票（verify r1 的 m2）")
bad += calc_bad


def bucket(kind):
    return sum(1 for k, _ in deriv if k == kind)


n_spec, n_argv, n_x = bucket("spec"), bucket("argv"), bucket("xcheck")
# 三段式报数（verify r1 的 m1：旧写法报一个笼统的 159，里面混着 argv 回声与配对照，虚高又虚低）
account = (f"{n_spec} 项规格锚定期望（§0.1/§2.1/§3.1–3.3/§4 手算）+ {n_argv} 项 argv 面（nup.py:627-632 直接从 argv "
           f"抄进产物，只锁「gen_golden 传对了 flag + 字段没改名」）+ {n_x} 项配对照（跨用例或同产物内部）；"
           f"另 {len(hard_checks)} 项硬断言（裸 if，不比对数值，也进账）")
tiers_note = " / ".join(f"{k}={TIER[k]:g}" for k in ("sheet", "scale", "cell", "ctmEF"))
margin_note = " ‖ ".join(
    (f"{t} 无字段落在这一档" if maxdev[t][1] == 0 else
     (f"{t} max=0（{maxdev[t][1]} 次比对，档 {TIER[t]:g}）" if maxdev[t][0] == 0 else
      f"{t} max={maxdev[t][0]:.2e}（{maxdev[t][1]} 次比对，档 {TIER[t]:g}，"
      f"{(TIER[t] / maxdev[t][0]):.1f}× margin，出处 {maxdev[t][2]}）"))
    for t in ("sheet", "scale", "cell", "ctmEF"))
calc_note = (f"第三实现 {CALC}（已入库，所以 §9.u 的「只扫跟踪文件」查得到它）的 {calc_n} 项期望与本脚本逐项一致（≤ 1e-9）"
             if not calc_bad else "第三实现对账红：" + "; ".join(calc_bad[:4]))

if bad:
    print(json.dumps({"name": name, "ok": False,
                      "detail": "红（期望 = §0.1/§2.1/§3.1–3.3/§4 公式 + 样张实测尺寸，不从基准反拄）："
                                + "; ".join(bad[:8]) + f"（账目：{account}；档位 {tiers_note}；{calc_note}）"},
                     ensure_ascii=False))
else:
    print(json.dumps({"name": name, "ok": True, "detail": (
        f"7 条新用例共 {len(deriv)} 项期望逐条落档，账目分三段：{account}；"
        f"档位从 §2.1 表派生（{tiers_note}，本判据不做 r6 重放 ⇒ cell/ctm[4-5] 取 scale 档，见块头注释）；"
        f"每档实测最大偏差与余量（§9.t：档位得自证守得住）：{margin_note}；{calc_note}；"
        f"样例三格（期望 ← 算式 ← 实到）：{deriv[0][1]} ‖ {deriv[8][1]} ‖ {deriv[-1][1]}；"
        "样张实测尺寸写在本脚本里（MediaBox 595×842 / 960×540；gs bbox a4test 29 29 572 813、inv 13 424 582 766）"
        "→ 期望值与 G13..G19.json 的字节无关（§9.y）")}, ensure_ascii=False))
PY
  guard_segment $? "baseline_v2_literals" "S2-P0 §1c 基准 v2 字面量块"

  # ---- 2) fixtures_present / fixtures_gen_deterministic / fixtures_derivation（brief §6.3）
  n_fx=$(ls "$fixtures_dir"/G??.json 2> /dev/null | wc -l)
  if [ "$n_fx" -ne "$n_cases" ]; then
    add_check "fixtures_present" "false" "$fixtures_dir/ 有 $n_fx 个 G??.json（manifest 有 $n_cases 行）"
    add_check "fixtures_derivation" "false" "入库 fixture 不全（$n_fx/$n_cases），无法逐字段回查基准"
  else
    hash_fx=$(cat "$fixtures_dir"/G??.json | sha256sum | cut -d' ' -f1)
    python3 - "$golden_dir" "$fixtures_dir" "$manifest_file" <<'PY' >> "$checks_file"
import json, os, sys
golden_dir, fixtures_dir = sys.argv[1], sys.argv[2]
out = []


def emit(name, ok, detail):
    out.append({"name": name, "ok": bool(ok), "detail": detail})


def load(d, case):
    """§9.t：读上游 JSON 不许崩块 —— 读不到就返回 None，由调用方把那条判据记红「上游没产出」。"""
    try:
        with open(os.path.join(d, f"{case}.json"), encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None


# 跑哪些用例：从 manifest 来（唯一派生物），本脚本不写 id 表（S2-P0b §R-3）
cases = [ln.split("\t")[0] for ln in open(sys.argv[3], encoding="utf-8") if ln.strip()]

SPEC_KEYS = ["paper", "up", "order", "orientation", "rotate", "trim", "trimInsetMm",
             "reverse", "oneToOne", "allowUpscale", "marginMm", "gutterMm"]
SRC_KEYS = {"widthPt": "srcWidthPt", "heightPt": "srcHeightPt",
            "originXpt": "srcOriginXpt", "originYpt": "srcOriginYpt", "rotate": "pageRotate"}

bad_present, bad_deriv, stats = [], [], []
total_pages = 0
for case in cases:
    fx, gold = load(fixtures_dir, case), load(golden_dir, case)
    if fx is None or gold is None:
        miss = " ".join(n for n, v in (("tests/fixtures", fx), ("tests/golden", gold)) if v is None)
        bad_present.append(f"{case}: {miss} 读不到该 JSON → 上游没产出，不判为通过")
        continue
    placements = [p for s in (gold.get("sheets") or []) for p in (s.get("placements") or [])]
    # present：sourcePages 数 == placement 数；layoutSpec 与 argv 在位
    for key in ("case", "schema", "argv", "layoutSpec", "sourcePages"):
        if key not in fx:
            bad_present.append(f"{case}: fixture 缺顶层字段 {key}")
    if fx.get("case") != case:
        bad_present.append(f"{case}: case={fx.get('case')}")
    if fx.get("argv") != gold.get("argv"):
        bad_present.append(f"{case}: argv 与基准不一致")
    spec = fx.get("layoutSpec", {})
    for k in SPEC_KEYS:
        if k not in spec:
            bad_present.append(f"{case}: layoutSpec 缺 {k}")
        elif spec[k] != gold.get(k):
            bad_present.append(f"{case}: layoutSpec.{k}={spec.get(k)} ≠ 基准 {gold.get(k)}")
    pages = fx.get("sourcePages", [])
    if len(pages) != len(placements):
        bad_present.append(f"{case}: sourcePages={len(pages)} ≠ placement 数 {len(placements)}")
    total_pages += len(pages)
    # derivation：每个 sourcePages[i] 逐字段等于基准里**同 (docIndex,pageIndex)** 的 placement（不许手抄）
    by_key = {(p.get("docIndex"), p.get("pageIndex")): p for p in placements}
    for sp in pages:
        k = (sp.get("docIndex"), sp.get("pageIndex"))
        gp = by_key.get(k)
        if gp is None:
            bad_deriv.append(f"{case}: sourcePage {k} 在基准里没有对应 placement")
            continue
        for fk, gk in SRC_KEYS.items():
            if sp.get(fk) != gp.get(gk):
                bad_deriv.append(f"{case}: sourcePage {k}.{fk}={sp.get(fk)} ≠ 基准 placement.{gk}={gp.get(gk)}")
        if sp.get("srcLabel") != gp.get("srcLabel"):
            bad_deriv.append(f"{case}: sourcePage {k}.srcLabel={sp.get('srcLabel')!r} ≠ 基准 {gp.get('srcLabel')!r}")
    if sorted({(p.get("docIndex"), p.get("pageIndex")) for p in pages}) != sorted(by_key):
        bad_deriv.append(f"{case}: fixture 的 (docIndex,pageIndex) 集与基准不同")

emit("fixtures_present", not bad_present,
     f"{len(cases)}/{len(cases)}，{total_pages} 个 sourcePages（每个用例 = 该基准的 placement 数）；layoutSpec/argv 与基准同值"
     + (f"；问题：{'; '.join(bad_present[:5])}" if bad_present else ""))
emit("fixtures_derivation",
     not bad_deriv,
     "每个 sourcePages[i] 逐字段回查 tests/golden 的 srcWidthPt/srcHeightPt/srcOriginXpt/srcOriginYpt/pageRotate/srcLabel"
     + (f"；红：{'; '.join(bad_deriv[:5])}" if bad_deriv else "（全等）→ fixture 不是手抄的，权威性由 golden_baseline_hash 锚住"))
for c in out:
    print(json.dumps(c, ensure_ascii=False))
PY
    guard_segment $? "fixtures_present fixtures_derivation" "S2-P0 §2 fixture 派生块"
  fi

  # fixtures_gen_deterministic：连跑两次到隔离目录，比两次的哈希，**并且**比入库产物
  # （brief §6.3 只要求「两次自一致」；这里多比一道入库产物：否则「入库 fixture 与当前派生逻辑不一致」永远看不见）
  rm -rf "$regen_fx_dir"
  hash1=""; hash2=""
  if FIXTURES_DIR="$regen_fx_dir" bash tools/gen_fixtures.sh > /dev/null 2> tmp/gen_fixtures.err \
     && [ "$(ls "$regen_fx_dir"/G??.json 2> /dev/null | wc -l)" -eq "$n_cases" ]; then
    hash1=$(cat "$regen_fx_dir"/G??.json | sha256sum | cut -d' ' -f1)
  fi
  rm -rf "$regen_fx_dir"
  if FIXTURES_DIR="$regen_fx_dir" bash tools/gen_fixtures.sh > /dev/null 2>> tmp/gen_fixtures.err \
     && [ "$(ls "$regen_fx_dir"/G??.json 2> /dev/null | wc -l)" -eq "$n_cases" ]; then
    hash2=$(cat "$regen_fx_dir"/G??.json | sha256sum | cut -d' ' -f1)
  fi
  rm -rf "$regen_fx_dir"
  if [ -z "$hash1" ] || [ -z "$hash2" ]; then
    add_check "fixtures_gen_deterministic" "false" "tools/gen_fixtures.sh 重生成失败或不足 $n_cases 个（FIXTURES_DIR=$regen_fx_dir 隔离跑两次）：$(tail -c 300 tmp/gen_fixtures.err | tr '\n' ' ')"
  elif [ "$hash1" != "$hash2" ]; then
    add_check "fixtures_gen_deterministic" "false" "连跑两次不一致：${hash1:0:16}… vs ${hash2:0:16}… → 生成脚本不确定"
  elif [ "$n_fx" -eq "$n_cases" ] && [ "$hash1" != "$hash_fx" ]; then
    add_check "fixtures_gen_deterministic" "false" "重生产物 ${hash1:0:16}… ≠ 入库 tests/fixtures ${hash_fx:0:16}… → 入库 fixture 与当前派生逻辑不一致（不许手工编辑 tests/fixtures）"
  else
    add_check "fixtures_gen_deterministic" "true" "连跑两次（隔离目录）sha256=${hash1:0:16}… 相同，且 == 入库 tests/fixtures；不硬编码期望哈希（brief §6.3：fixture 的权威性由 fixtures_derivation + golden_baseline_hash 提供）"
  fi

  # ---- 3) kotlin_engine_golden（brief §6.1：主判据，无依赖 main() runner）
  rm -f "$runner_json"        # 残留的上一轮 JSON 会让「runner 没跑」看起来像跑过
  gradle_runner=""; gradle_note=""
  if [ -x ./gradlew ]; then gradle_runner=./gradlew; gradle_note="wrapper"; fi
  if ! command -v java > /dev/null 2>&1; then
    add_check "kotlin_engine_golden" "false" "java 不在 PATH：主判据不许记 skipped（brief §8 Q3：runner 才是门禁）"
  elif [ -z "$gradle_runner" ] || ! command -v timeout > /dev/null 2>&1; then
    add_check "kotlin_engine_golden" "false" "缺 ./gradlew 或 timeout，不允许无上限地跑 gradle"
  else
    timeout "$ENGINE_TIMEOUT" "$gradle_runner" --console=plain --rerun-tasks :core:runGoldenRunner \
      --args="--fixtures $fixtures_dir --golden $golden_dir --json $runner_json" > "$runner_log" 2>&1
    rc=$?
    task_line=$(grep -E '^> Task :core:runGoldenRunner( |$)' "$runner_log" 2> /dev/null | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    if [ "$rc" -ne 0 ]; then
      # B-1（verify r1）：失败时必须点名「哪些用例红 + 每条的首个 failure」。信息本来在：
      # GoldenRunner.run() 跑完**全部**用例才汇总，main() 先 File(jsonOut).writeText(text) 再 exitProcess(1)，
      # 而 GoldenRunner.kt 的注释自己就写着「verify.sh 的 detail 从 JSON 里取」——旧写法只 tail 日志，
      # 400 字节全被 gradle 的失败模板吃掉，十一次注入点名 0 个用例（§9.r 的反面）。
      # 只有 JSON 不存在 / 不可解析才退回 tail -c 400，并在 detail 里明说退回了、为什么。
      gate_detail=$(python3 - "$runner_json" "$runner_log" "$rc" "$gradle_runner" <<'PY'
import json, sys
json_path, log_path, rc, runner = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
head = f"{runner} :core:runGoldenRunner 失败（exit {rc}）："


def log_tail(n):
    try:
        with open(log_path, encoding="utf-8", errors="replace") as fh:
            return fh.read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了日志 {log_path}：{e}）"


fallback_why = None
d = None
try:
    with open(json_path, encoding="utf-8") as fh:
        d = json.load(fh)
except Exception as e:
    fallback_why = f"{json_path} 不存在或不可解析（{e}）"
if not isinstance(d, dict) or not isinstance(d.get("caseDetails"), list) or not d.get("caseDetails"):
    fallback_why = fallback_why or f"{json_path} 里没有可用的 caseDetails（实到 {d.get('caseDetails') if isinstance(d, dict) else d!r}）"
if fallback_why:
    print(f"{head}退回了 tail -c 400，因为 JSON 读不到：{fallback_why}。日志尾：{log_tail(400)}")
    raise SystemExit

details = d["caseDetails"]
red = [c for c in details if not isinstance(c, dict) or c.get("ok") is not True]
if red:
    segs = []
    for c in red:
        fails = c.get("failures") or []
        segs.append(f"{c.get('case')} ← {fails[0] if fails else '（runner 没给 failure 文本）'}")
    body = (f"红用例 {len(red)}/{len(details)}：{sorted(str(c.get('case')) for c in red)}；"
            "逐条首个 failure：" + " ‖ ".join(segs))
else:
    body = (f"JSON 里 {len(details)} 个用例全 ok=true，但 runner 退出码 {rc}"
            f"（runner 的汇总与逐项自相矛盾：cases={d.get('cases')} "
            f"passedCases={d.get('passedCases')} passed={d.get('passed')}）")
print(f"{head}{body}（名单来自 {json_path}，与 manifest 的同名断见下方 caseList 校验；日志尾：{log_tail(200)}）")
PY
)
      drc=$?
      if [ "$drc" -ne 0 ] || [ -z "$gate_detail" ]; then
        # §9.t：detail 生成器自己崩了不许留空（空 detail 会被 gate_contract 当作“判据空转”）
        gate_detail="$gradle_runner :core:runGoldenRunner 失败（exit $rc）：红用例点名器自己崩了（rc=$drc），退回日志尾：$(tail -c 400 "$runner_log" | tr '\n' ' ')"
      fi
      add_check "kotlin_engine_golden" "false" "$gate_detail"
    elif [ -z "$task_line" ]; then
      add_check "kotlin_engine_golden" "false" "exit 0 但日志里没有真执行的 :core:runGoldenRunner（假绿）：要求一条非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED 的执行行；日志 task 行 [$(grep -E '^> Task ' "$runner_log" | tr '\n' ' ')]"
    elif [ ! -f "$runner_json" ]; then
      add_check "kotlin_engine_golden" "false" "runner 跑了但没产出 $runner_json（不许用 stdout 代替契约文件）"
    else
      summary=$(python3 - "$runner_json" "$task_line" "$runner_log" "$manifest_file" "$tol_json" <<'PY'
import json, sys
path, task_line, log_path, manifest_path, tol_json = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
try:
    d = json.load(open(path, encoding="utf-8"))
except Exception as e:
    print("false\nrunner JSON 读不了：%s" % e); raise SystemExit
# review B2（§9.y）：容差档**必须**是门禁侧的字面量契约（= brief §6.2 = layout-spec §2.1）。
# 修前写法是 `TOL = d["tolerances"]` —— 值来自被审 runner 自己的输出，等于让被测程序给自己定及格线：
# 把 GoldenRunner 的 CTM_EF 从 1e-4 改成 1e-1，门禁会跟着一起放宽，而 detail 里的名字还写着 ctmEF1e-4。
# 六档数字在本脚本里只写一份（顶部 $tol_json），nupgeom_parity / runner_keys_audit 读同一份。
EXPECTED_TOL = json.loads(tol_json)
TOL = EXPECTED_TOL


def _tex(v):
    s = "%g" % v
    return s.replace("e-0", "e-").replace("e+0", "e")


# 档位名由契约表派生，不再手抄数值：值一改名字自动跟着改，detail 不会说谎。
TIER_NAME = {k: pre + _tex(v) for (k, pre), v in zip(
    [("sheetPt", "sheet"), ("scale", "scale"), ("ctmABCD", "ctmABCD"),
     ("ctmEF", "ctmEF"), ("cell", "cell"), ("rectSrc", "rectSrc")], EXPECTED_TOL.values())}
problems = []
# 用例数与用例集合都是**门禁侧的契约**：从 manifest（= gen_golden.sh 的 ^gen 行派生物）来。
# 把 GoldenRunner 里的循环换回 (1..12) 在这里必红（S2-P0b §8 硬验收第 3 格）。
MAN = [ln.split("\t")[0] for ln in open(manifest_path, encoding="utf-8") if ln.strip()]
if not MAN:
    problems.append(f"{manifest_path} 是空的：门禁无法确定应该跑哪些用例")
if d.get("cases") != len(MAN):
    problems.append("cases=%s（要求 %d，来自 %s）" % (d.get("cases"), len(MAN), manifest_path))
if d.get("passedCases") != len(MAN):
    problems.append("passedCases=%s（要求 %d）" % (d.get("passedCases"), len(MAN)))
got_list = d.get("caseList")
if not isinstance(got_list, list):
    problems.append("上游没产出该键：runner JSON 里没有 caseList（runner 读了哪份清单必须可审计）")
elif sorted(got_list) != sorted(MAN):
    problems.append("runner 的 caseList 与 manifest 不一致：runner 只多了 %s；manifest 只多了 %s"
                    % (sorted(set(got_list) - set(MAN)) or '无', sorted(set(MAN) - set(got_list)) or '无'))


def dev_of(info, tier, tag, what):
    """§9.t / BL-12：runner JSON 缺字段 ⇒ 记红「上游没产出该键」，不许 KeyError 把整块带走。"""
    v = info.get("dev") if isinstance(info, dict) else None
    if not isinstance(v, (int, float)) or isinstance(v, bool):
        problems.append("%s %s（%s）缺 dev 键 → 上游没产出该字段，不判为绿" % (tag, what, tier))
        return None
    return v


details = d.get("caseDetails", [])
if len(details) != len(MAN):
    problems.append("caseDetails 长度=%s（要求 %d）" % (len(details), len(MAN)))
got_cases = [c.get("case") for c in details]
if sorted(got_cases) != sorted(MAN):
    problems.append("caseDetails 的用例集与 manifest 不一致：runner 只多了 %s；manifest 只多了 %s"
                    % (sorted(set(got_cases) - set(MAN)) or '无', sorted(set(MAN) - set(got_cases)) or '无'))
parts = []
for c in details:
    tag = c.get("case")
    if c.get("ok") is not True:
        problems.append("%s ok=false：%s" % (tag, " | ".join(c.get("failures", []))[:200]))
    segs, binding, binding_ratio = [], None, -1.0
    for tier, info in sorted((c.get("maxDevExact") or {}).items()):
        dev, tol = dev_of(info, tier, tag, "devExact"), TOL.get(tier)
        if tol is None:
            problems.append("%s 容差档 %s 不在门禁契约表里（§2.1 六档之外）→ 该档不会被比较，记红" % (tag, tier))
        if dev is None:
            continue
        if tol and dev > tol:
            problems.append("%s %s 超档：%s > %s" % (tag, tier, dev, tol))
        segs.append("%s=%s(<%s)" % (TIER_NAME.get(tier, tier), "%.1e" % dev, "%.0e" % tol))
        if tol and dev / tol > binding_ratio:
            binding_ratio, binding = dev / tol, tier
    g = c.get("maxDevFromGoldenCell") or {}
    if g:
        gsegs = ["%s=%s" % (TIER_NAME.get(t, t), "%.1e" % dev_of(v, t, tag, "devFromGoldenCell"))
                 for t, v in sorted(g.items()) if dev_of(v, t, tag, "devFromGoldenCell") is not None]
        segs.append("goldenCell{" + " ".join(gsegs) + "}")
    hard = [h for h in c.get("hard", []) if "全过" in h or "有红" in h]
    if any("有红" in h for h in hard):
        problems.append("%s 硬断言有红" % tag)
    segs.append("binding=%s(%s)" % (TIER_NAME.get(binding, binding), "%.2f%%上限" % (binding_ratio * 100)))
    parts.append(tag + " " + " ".join(segs))
# 双档归因（brief §6.2）：只有 devFromGoldenCell 红 = 量化噪声；两档同红 = 引擎语义错
for c in details:
    e = c.get("maxDevExact") or {}
    g = c.get("maxDevFromGoldenCell") or {}
    for tier, info in g.items():
        tol = TOL.get(tier)
        gd = info.get("dev") if isinstance(info, dict) else None
        if gd is None:
            continue                      # 已在上面记红，这里不再重复
        ed = (e.get(tier) or {}).get("dev") if isinstance(e.get(tier), dict) else None
        if tol and gd > tol and (ed is None or ed <= tol):
            problems.append("%s 只有 devFromGoldenCell 红（%s=%s>%s）→ 量化噪声，按 §6.2 容差判，不许因此放宽容差" % (c.get("case"), tier, gd, tol))
        if tol and gd > tol and ed is not None and ed > tol:
            problems.append("%s 两档同红（%s）→ 引擎语义错" % (c.get("case"), tier))
if problems:
    print("false")
    print("runner 真执行（\"%s\"）但判据红：%s" % (task_line, "; ".join(problems[:6])))
else:
    print("true")
    print("%d/%d 逐字段全绿（清单 %s，%d 个用例）；runner 真执行证据：\"%s\"（非 UP-TO-DATE/FROM-CACHE/NO-SOURCE，--rerun-tasks + outputs.upToDateWhen{false}）。每用例最大偏差（档=容差）： %s。归因：两档（devExact 与 devFromGoldenCell）全绿 ⇒ 既不是量化噪声也不是语义错。I2/I3/I5 硬断言全过。日志 %s、JSON %s" % (len(MAN), len(MAN), manifest_path, len(MAN), task_line, " || ".join(parts), log_path, path))
PY
)
      block_rc=$?          # 判据 python 自己的退出码（set -u 不会替我看它崩没崩，§9.t）
      ok_flag=$(printf '%s\n' "$summary" | head -1)
      detail=$(printf '%s\n' "$summary" | tail -n +2 | tr '\n' ' ')
      case "$ok_flag" in
        true)  add_check "kotlin_engine_golden" "true" "$detail" ;;
        false) add_check "kotlin_engine_golden" "false" "$detail" ;;
        *)     add_check "kotlin_engine_golden" "false" "判据自身跑失败（runner JSON=$runner_json，退出码 $block_rc）"
      esac
      guard_segment "$block_rc" "kotlin_engine_golden" "S2-P0 §3 kotlin_engine_golden 汇总块"
    fi
  fi

  # ---- 4) r6_rounding_calibration（brief §6.4：BigDecimal HALF_EVEN 必须与 Python round() 一致）
  python3 - "$runner_json" <<'PY' >> "$checks_file"
import json, sys
name = "r6_rounding_calibration"
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(json.dumps({"name": name, "ok": False, "detail": f"读不到 runner JSON（{e}）→ 记红，不猜"}, ensure_ascii=False))
    raise SystemExit
cal = d.get("r6Calibration")
if not isinstance(cal, dict):
    print(json.dumps({"name": name, "ok": False,
                      "detail": "上游没产出该键：runner JSON 里没有 r6Calibration（§9.t：缺键即该判据红，不许崩块也不许当绿）"},
                     ensure_ascii=False))
    raise SystemExit
rows = cal.get("values") or []
if not rows:
    print(json.dumps({"name": name, "ok": False, "detail": "r6Calibration 是空的：没校准就等于不知道 HALF_EVEN 对不对"}, ensure_ascii=False))
    raise SystemExit
mismatch = []
for r in rows:
    if not isinstance(r, dict) or "in" not in r or "halfEven" not in r:
        mismatch.append(f"校准行缺键（要 in/halfEven，实到 {sorted(r) if isinstance(r, dict) else r!r}）→ 上游没产出该键")
        continue
    want = round(float(r["in"]), 6)          # 基准侧的量化器：Python round()
    got = r["halfEven"]
    if abs(got - want) > 0 and not (got == 0.0 and want == 0.0):
        mismatch.append(f"round({r['in']!r},6)={want} 但 Kotlin r6={got}")
ties = [r for r in rows if isinstance(r, dict) and r.get("differs")]
if mismatch:
    print(json.dumps({"name": name, "ok": False,
                      "detail": f"Kotlin r6 与 Python round() 不一致：{'; '.join(mismatch[:5])}（r6 是基准侧量化器，不一致就会把判据绑在错误的舍入上）"}, ensure_ascii=False))
elif not ties:
    print(json.dumps({"name": name, "ok": False,
                      "detail": "校准集里没有任何 .5 平局（HALF_UP 与 HALF_EVEN 全同）→ 这条判据没测到要防的东西；取值必须是 j·2⁻⁷（j≡1 mod 4）这类精确平局"}, ensure_ascii=False))
else:
    print(json.dumps({"name": name, "ok": True,
                      "detail": f"{len(rows)} 个输入逐个与 python3 round(v,6) 相等（含 {len(ties)} 个十进制第 6 位上的精确 .5 平局，如 0.0078125→0.007812）；HALF_UP（Math.round(v·1e6)/1e6）在 {cal.get('halfUpWouldDiffer')} 个输入上会错一位 → 证明确实必须用 BigDecimal(HALF_EVEN)"}, ensure_ascii=False))
PY
  guard_segment $? "r6_rounding_calibration" "S2-P0 §4 r6 校准块"

  # ---- 4b) 七条**行为字面量**判据（2026-12-04 裁定：verify r1 的 BL-1/2/3/4/5/6/7/8 的修法；
  #          第 7 条 upscale_literals 是 verify r2 的 B4-1 裁定，不等基准 v2、现在补）
  # 效力 = **锁引擎行为（单元断言）**，不是锁基准语义：输入是 runner 里的合成值，`tests/golden` 不是这些数字的来源。
  # 期望字面量**手写在本脚本里**，来源逐条注明（docs/layout-spec.md §0.1 纸名表 / §2.1 格子公式 / §3.1 枚举顺序 /
  # §3.2 extras / §3.3 目标函数）；写死之前由 tmp/calc_literals.py 把规格公式机械执行一遍对账（报告 §1），
  # **不许从引擎输出或 tests/golden 反抄**。比较档 = §2.1 的 `scale` 档（从顶部 tol_json 取，不在此写数字）。
  python3 - "$runner_json" "$tol_json" <<'PY' >> "$checks_file"
import json, sys

# 档位从顶部那份 §2.1 表派生（verify r1 的 B-3：同类硬编码文案全仓抹平）。本块的期望与 runner 产物
# 都是 r6 量化值 ⇒ 吃 scale 档（1e-6）；不在块里另写一份数字，也不拿 ctmEF/cell 的宽档。
EXPECTED_TOL = json.loads(sys.argv[2])
TIER_NAME = "scale"
TOL = EXPECTED_TOL[TIER_NAME]
CRITERIA = ["orientation_forced_literals", "gutter_literals", "rotate_auto_literals",
            "paper_table_literals", "layout_options_sequence", "tie_prefers_first_candidate",
            "upscale_literals"]

try:
    RUNNER = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    for n in CRITERIA:
        print(json.dumps({"name": n, "ok": False,
                          "detail": f"读不到 runner JSON（{e}）→ 七条一起红：runner 没跑就等于没断言"},
                         ensure_ascii=False))
    raise SystemExit
# §9.t / BL-12：缺键不许崩块（崩块会把后面的判据一起静默吞掉），逐条记红「上游没产出该键」。
BE = RUNNER.get("behaviourExpectations")


def group(key):
    """读 behaviourExpectations 的一个子块：缺键 ⇒ 返回错误串（该判据红），而不是 BE[key] 那样
    抛 KeyError 把同一块里剩下的判据一起带走（BL-12 路径②）。"""
    v = BE.get(key) if isinstance(BE, dict) else None
    if v is None:
        return None, f"上游没产出 behaviourExpectations.{key}（runner 没吐这个键）"
    return v, None


def pick(lst, cid):
    return next((c for c in lst if c.get("id") == cid), None)


def emit(name, bad, detail_ok):
    print(json.dumps({"name": name, "ok": not bad,
                      "detail": (detail_ok if not bad else "红：" + "; ".join(bad[:6]))}, ensure_ascii=False))


def num(bad, tag, got, want):
    if got is None or abs(got - want) > TOL:
        bad.append(f"{tag}={got} ≠ 规格 {want}")


# ---- orientation_forced_literals（BL-3 + BL-7）
# (threw, cols, rows, widthPt, heightPt)：§0.1「A4 纵 595.276×841.890 / A4 横 841.890×595.276」
# + §2.1 参考行「4 → 2×2 纵」。LANDSCAPE 那行就是旧写法的死穴（候选恒空 ⇒ 必抛 NoLayoutException）。
EXPECT_ORIENT = {
    "OF-P4": ("PORTRAIT", False, 2, 2, 595.276, 841.890),
    "OF-L4": ("LANDSCAPE", False, 4, 1, 841.890, 595.276),
    "OF-A4": ("AUTO", False, 2, 2, 595.276, 841.890),
}
bad, seg = [], []
lst, gerr = group("orientationForced")
if gerr:
    bad.append(gerr)
for cid, (olabel, threw_want, cols, rows, wpt, hpt) in EXPECT_ORIENT.items():
    c = pick(lst, cid) if lst is not None else None
    if c is None:
        bad.append(f"{cid}：runner 没产出这个用例")
        continue
    if bool(c.get("threw")) != threw_want:
        bad.append(f"{cid}: threw={c.get('threw')} 期望 {threw_want}（{c.get('exception', '')}）")
        continue
    num(bad, f"{cid}.cols", c.get("cols"), cols)
    num(bad, f"{cid}.rows", c.get("rows"), rows)
    num(bad, f"{cid}.widthPt", c.get("widthPt"), wpt)
    num(bad, f"{cid}.heightPt", c.get("heightPt"), hpt)
    if cid == "OF-L4" and not (c.get("widthPt", 0) > c.get("heightPt", 0)):
        bad.append(f"{cid}: LANDSCAPE 产出的 sheet 不是横向（{c.get('widthPt')}×{c.get('heightPt')}）")
    if cid == "OF-P4" and not (c.get("heightPt", 0) > c.get("widthPt", 0)):
        bad.append(f"{cid}: PORTRAIT 产出的 sheet 不是纵向（{c.get('widthPt')}×{c.get('heightPt')}）")
    seg.append(f"{olabel}={c.get('cols')}×{c.get('rows')} {c.get('widthPt')}×{c.get('heightPt')}")
emit("orientation_forced_literals", bad,
     "a4/up=4/margin4mm（源页 4×595.276×841.890）：" + "、".join(seg)
     + "；都不抛错。旧写法（先给纵向尺寸再 LANDSCAPE 过滤）在 OF-L4 上候选恒空 ⇒ 必抛（BL-7）；"
       "AUTO 与修正前同序 ⇒ 这条修正不动任何既有基准")

# ---- gutter_literals（BL-1/2：基准里 gutterMm 恒 = 0 ⇒ 只有这条单元断言能看见 gutter 功能被桩掉）
# §2.1：cellW=(sheetW-2·margin-(cols-1)·gutter)/cols、x=margin+(slot%cols)·(cellW+gutter)，margin=4mm=11.338583pt、gutter=5mm=14.173228pt
EXPECT_GUTTER = {
    "GU-4": (2, 2, 279.212803, 402.519803,
             [(11.338583, 428.031614), (304.724614, 428.031614), (11.338583, 25.511811), (304.724614, 25.511811)]),
    "GU-9": (3, 3, 181.417459, 263.622126,
             [(11.338583, 566.929291), (206.92927, 566.929291), (402.519958, 566.929291),
              (11.338583, 303.307165), (206.92927, 303.307165), (402.519958, 303.307165),
              (11.338583, 39.685039), (206.92927, 39.685039), (402.519958, 39.685039)]),
}
bad, seg = [], []
lst, gerr = group("gutter")
if gerr:
    bad.append(gerr)
for cid, (cols, rows, cwpt, chpt, cellxy) in EXPECT_GUTTER.items():
    c = pick(lst, cid) if lst is not None else None
    if c is None:
        bad.append(f"{cid}：runner 没产出这个用例")
        continue
    num(bad, f"{cid}.cols", c.get("cols"), cols)
    num(bad, f"{cid}.rows", c.get("rows"), rows)
    num(bad, f"{cid}.cellWPt", c.get("cellWPt"), cwpt)
    num(bad, f"{cid}.cellHPt", c.get("cellHPt"), chpt)
    got = c.get("cells") or []
    if len(got) != len(cellxy):
        bad.append(f"{cid}.cells 长度={len(got)} ≠ {len(cellxy)}")
    for k, (wx, wy) in enumerate(cellxy):
        if k >= len(got):
            continue
        num(bad, f"{cid}.cells[{k}].x", got[k][0], wx)
        num(bad, f"{cid}.cells[{k}].y", got[k][1], wy)
    seg.append(f"{cid}({c.get('gutterMm')}mm)→{c.get('cols')}×{c.get('rows')} cell {c.get('cellWPt')}×{c.get('cellHPt')} cells[1].x={got[1][0] if len(got) > 1 else '?'}")
emit("gutter_literals", bad,
     "a4/up4 与 up9/margin4mm/gutter5mm（§2.1 单乘式）：" + "；".join(seg)
     + "。丢掉 `+gutter` 会给 GU-4 cells[1].x=290.551386（差 14.173228pt=5mm，物理可见）；"
       "基准用例的 gutterMm 全 0 ⇒ 只有这条断言能看见 gutter 功能被桩掉（BL-1/2）")

# ---- rotate_auto_literals（BL-4/5：基准里 rotate=auto 只有 G18 一例（其数值由 baseline_v2_literals 锁），
#      extras 序列与 auto/none 的分叉全靠这条单元断言）
# §3.2 extras=[0,90,180,270]；a4 纵 cell（§2.1 参考行）1×1=572.599×819.213、2×2=286.299×409.606；源页 720×540
EXPECT_ROTATE = {
    "RA-1a": (1, 1, 90, 1.0),
    "RA-1n": (1, 1, 0, 0.795276),
    "RA-4a": (2, 2, 90, 0.530184),
    "RA-4n": (2, 2, 0, 0.397638),
}
bad, seg = [], []
lst, gerr = group("rotateAuto")
if gerr:
    bad.append(gerr)
for cid, (cols, rows, rotcw, scale) in EXPECT_ROTATE.items():
    c = pick(lst, cid) if lst is not None else None
    if c is None:
        bad.append(f"{cid}：runner 没产出这个用例")
        continue
    num(bad, f"{cid}.cols", c.get("cols"), cols)
    num(bad, f"{cid}.rows", c.get("rows"), rows)
    pl = (c.get("placements") or [{}])[0]
    if pl.get("rotateCw") != rotcw:
        bad.append(f"{cid}.rotateCw={pl.get('rotateCw')} ≠ 规格 {rotcw}")
    num(bad, f"{cid}.scale", pl.get("scale"), scale)
    seg.append(f"{cid}={c.get('cols')}×{c.get('rows')} rotCw={pl.get('rotateCw')} scale={pl.get('scale')}")
emit("rotate_auto_literals", bad,
     "a4/PORTRAIT/margin4mm/源页 720×540：" + "；".join(seg)
     + "。auto 与 none 在 rotateCw 与 scale 上都必须分叉（FR-208 的『为塞进而旋转』分支今天不再是空覆盖）；"
       "90 与 270 的 scale 相同 ⇒ 顺序 [0,90,180,270] 不是自由参数（改成 [0,270,90,180] 会给 rotCw=270）")

# ---- paper_table_literals（BL-6：除 a4 外 8 个纸名在基准上零覆盖）
EXPECT_PAPERS = {
    "a4": (595.276, 841.890), "a5": (419.528, 595.276), "a6": (297.638, 419.528),
    "b5": (515.906, 728.504), "b6": (362.268, 515.906), "letter": (612.0, 792.0),
    "legal": (612.0, 1008.0), "executive": (540.0, 720.0),
    "16k": (524.409449, 737.007874),      # §0.1 要求写法 `185 × MM`（MM=72/25.4）：185×MM=524.409449、260×MM=737.007874
}
pt, pt_err = group("paperTable")
have = {p.get("name"): p for p in (pt or [])}
bad = []
if pt_err:
    bad.append(pt_err)
for pname, (wpt, hpt) in sorted(EXPECT_PAPERS.items()):
    p = have.get(pname)
    if p is None:
        bad.append(f"纸名 {pname} 在 Papers 表里不存在（§0.1 是闭集）")
        continue
    num(bad, f"{pname}.widthPt", p.get("widthPt"), wpt)
    num(bad, f"{pname}.heightPt", p.get("heightPt"), hpt)
extra = sorted(set(have) - set(EXPECT_PAPERS))
if extra:
    bad.append(f"表外纸名：{extra}")
emit("paper_table_literals", bad,
     f"§0.1 纸名表 {len(EXPECT_PAPERS)} 个纸名 × 2 值逐条相等（最大差 ≤{TOL:g}）："
     + " ".join(f"{k}={have[k].get('widthPt')}×{have[k].get('heightPt')}" for k in sorted(EXPECT_PAPERS) if k in have)
     + "；基准只用 a4 ⇒ 其余 8 个今天全靠这条锁")

# ---- layout_options_sequence（BL-8：ff5908b 裁定的「枚举序列断言」）
# §3.1：纵向块整体在前、cols 升序、只允许整除；正方形纸两向相同 ⇒ 去重
# LO-3 是基准 v3 换档后新加的（B-2）：up=3 不是 §0.1 的合法档位，不得进入库基准，但它是「cols 只能取
# 1/3 的奇质数」⇒ 非整除 cols（2）必须被筛掉的最强探针，所以放在合成轨（layout-spec §0.4）。
EXPECT_SEQ = {
    "LO-2": [(1, 2, 595.276, 841.890), (2, 1, 595.276, 841.890), (1, 2, 841.890, 595.276), (2, 1, 841.890, 595.276)],
    "LO-3": [(1, 3, 595.276, 841.890), (3, 1, 595.276, 841.890),
             (1, 3, 841.890, 595.276), (3, 1, 841.890, 595.276)],   # cols=2 必须被 `up % cols != 0` 筛掉
    "LO-4": [(1, 4, 595.276, 841.890), (2, 2, 595.276, 841.890), (4, 1, 595.276, 841.890),
             (1, 4, 841.890, 595.276), (2, 2, 841.890, 595.276), (4, 1, 841.890, 595.276)],
    "LO-6": [(1, 6, 595.276, 841.890), (2, 3, 595.276, 841.890), (3, 2, 595.276, 841.890), (6, 1, 595.276, 841.890),
             (1, 6, 841.890, 595.276), (2, 3, 841.890, 595.276), (3, 2, 841.890, 595.276), (6, 1, 841.890, 595.276)],
    "LO-9": [(1, 9, 595.276, 841.890), (3, 3, 595.276, 841.890), (9, 1, 595.276, 841.890),
             (1, 9, 841.890, 595.276), (3, 3, 841.890, 595.276), (9, 1, 841.890, 595.276)],
    "LO-P4": [(1, 4, 595.276, 841.890), (2, 2, 595.276, 841.890), (4, 1, 595.276, 841.890)],
    "LO-L4": [(1, 4, 841.890, 595.276), (2, 2, 841.890, 595.276), (4, 1, 841.890, 595.276)],
    "LO-SQ4": [(1, 4, 612.0, 612.0), (2, 2, 612.0, 612.0), (4, 1, 612.0, 612.0)],
}
bad, seg = [], []
lst, gerr = group("layoutOptionsSequence")
if gerr:
    bad.append(gerr)
for sid, want in EXPECT_SEQ.items():
    c = pick(lst, sid) if lst is not None else None
    if c is None:
        bad.append(f"{sid}：runner 没产出这个序列")
        continue
    if c.get("count") != len(want):
        bad.append(f"{sid}.count={c.get('count')} ≠ 规格 {len(want)}")
    # 回显的 up / 方向必须对得上 id：否则“拿另一个档位跑出来的序列”也能凑齐期望长度
    if sid.startswith("LO-") and sid[3:].isdigit() and c.get("up") != int(sid[3:]):
        bad.append(f"{sid}：runner 回显 up={c.get('up')} ≠ id 里的 {sid[3:]}")
    want_orient = {"LO-P4": "portrait", "LO-L4": "landscape"}.get(sid, "auto")
    if c.get("orientation") != want_orient:
        bad.append(f"{sid}：runner 回显 orientation={c.get('orientation')} ≠ {want_orient}")
    got = c.get("cands") or []
    for k, w in enumerate(want):
        if k >= len(got):
            bad.append(f"{sid}[{k}] 缺失（期望 {w}）")
            continue
        g = got[k]
        if (g[0], g[1]) != (w[0], w[1]):
            bad.append(f"{sid}[{k}] (cols,rows)={g[0]}×{g[1]} ≠ 规格 {w[0]}×{w[1]}")
        num(bad, f"{sid}[{k}].sheetW", g[2], w[2])
        num(bad, f"{sid}[{k}].sheetH", g[3], w[3])
    # 整除筛是负向断言：非因子 cols 不得出现（LO-3 拿的就是这个：cols=2 必须被筛掉）
    for g in got:
        if g[0] * g[1] != c.get("up"):
            bad.append(f"{sid}：候选 {g[0]}×{g[1]} 不是 up={c.get('up')} 的整除拆分（§3.1 的筛子没生效）")
    first = got[0] if got else ["?", "?", "?", "?"]
    seg.append(f"{sid}:{c.get('count')} 个，先 {first[2]}×{first[3]}")
# 档位与长度的文案从 EXPECT_SEQ 派生，不拿手抄的数字（verify r1 的 B-3：同类硬编码文案全仓抹平）
auto_ids = sorted((sid for sid in EXPECT_SEQ if sid[3:].isdigit()), key=lambda s: int(s[3:]))
emit("layout_options_sequence", bad,
     "up∈{" + ",".join(sid[3:] for sid in auto_ids) + "} 的候选序列长度 "
     + "/".join(str(len(EXPECT_SEQ[sid])) for sid in auto_ids) + " 且**纵向块整体在前**：" + " ".join(seg)
     + f"；强制方向时只给选定的那一向（LO-P4/LO-L4 各 {len(EXPECT_SEQ['LO-P4'])} 个）；"
       f"正方形 612×612 去重 ⇒ LO-SQ4 长度 {len(EXPECT_SEQ['LO-SQ4'])} 而不是 {2 * len(EXPECT_SEQ['LO-SQ4'])}；"
       "LO-3 只在合成轨（§0.4：非规格档位不进基准）：它把非整除 cols 筛掉这件事钉住，"
       "而入库基准里没有任何用例跑 up=3")

# ---- tie_prefers_first_candidate（BL-8：并列方向也是自由参数）
# §3.3「取 key 最大的候选；并列取枚举中先出现者」。构造：letter/2 页版/两张 300×300 源页 ——
# 枚举里第 1 个 (1,2) 与第 4 个 (2,1)（横向）的 key 都被 100% 封顶（1.282205→cap 1.0），必须取第 1 个。
EXPECT_TIE = {"cols": 1, "rows": 2, "widthPt": 612.0, "heightPt": 792.0, "minScale": 1.0}
c, terr = group("tieFirstCandidate")
bad = []
if terr:
    # BL-12 路径①的修法：runner 少一个键 ⇒ 本条记红，而不是在下面的 detail 里 `c.get(...)` 崩块
    bad.append(terr)
else:
    if bool(c.get("threw")):
        bad.append(f"TIE 用例抛错：{c.get('exception')}")
    for k, want in EXPECT_TIE.items():
        num(bad, f"tie.{k}", c.get(k), want)
tie_actual = (f"{c.get('cols')}×{c.get('rows')} sheet {c.get('widthPt')}×{c.get('heightPt')} minScale={c.get('minScale')}"
              if c is not None else "（无 actual）")
emit("tie_prefers_first_candidate", bad,
     "letter/up2/两张 300×300/margin4mm：并列（key 都被 100% 封顶 = 1.0）时必须取枚举里先出现的 "
     f"(1,2)，实到 {tie_actual}；"
     "把目标函数改成 `key >= bestKey`（并列取后者）会给 (2,1) 横向 792×612")

# ---- upscale_literals（verify r2 的 B4-1 裁定：`allowUpscale=true` 的 cap=+∞ 分支当初在全部基准
#      + 原 6 条字面量上恒为 false ⇒ 把 cap 写死 1.0 或删掉 upscale 分支零红。基准 v2 的 G13 也端到端盖它，
#      这条锁的是合成轨上的**数值**（1.908663 / 4.096064 / 2.730709），G13 锁的是基准侧的 1.037413）
# I3 / §3.2：`cap = allowUpscale ? +∞ : 1.0`，且 cap 在**每个候选**上都应用（不是只在最后裁剪）。
# 期望值由 §2.1 公式手算（margin=4mm=11.338583pt、a4 纵 595.276×841.890、gutter=0）+ §3.1 枚举序 +
# §3.3 取 key 最大并列取先者，逐项等于 tmp/calc_upscale_literals.py（把规格公式机械重算的第三实现），
# **不从引擎输出或 tests/golden 反拄**。比较档 = §2.1 的 `scale` 档（脚本顶部 tol_json 那份表派生，不在这块里写数字）。
#   UP1 a4/up1/300×300：cell 572.598835×819.212835（宽是限制边）→ off 封顶 1.0；on = 572.598835/300 = 1.908663
#   UP2 a4/up2/100×100：候选 (1,2)/(2,1)×两向，最大 key 落在纵 (1,2)，cell 572.598835×409.606417（高是限制边）
#         → on = 409.606417/100 = 4.096064；四候选全被 1.0 封顶 ⇒ off 取枚举里先出现的纵 (1,2)
#   UP3 a4/up1/300×200：非正方形源页 ⇒ 两候选的 uncapped key 不再相等（纵 572.598835/300=1.908663 <
#         横 819.212835/300=2.730709）。cap 只在产出阶段裁剪、不在每个候选上应用时，off 侧会被选到横向
#         ⇒ 只有这一对抓得到 I3 的「每个候选上都应用」；UP1/UP2 抓不到（两候选 key 相同）
EXPECT_UPSCALE = {
    "UP1": {"src": "300×300", "pages": 1,
            "off": (1, 1, 595.276, 841.890, 572.598835, 819.212835, 1.0),
            "on": (1, 1, 595.276, 841.890, 572.598835, 819.212835, 1.908663)},
    "UP2": {"src": "100×100", "pages": 2,
            "off": (1, 2, 595.276, 841.890, 572.598835, 409.606417, 1.0),
            "on": (1, 2, 595.276, 841.890, 572.598835, 409.606417, 4.096064)},
    "UP3": {"src": "300×200", "pages": 1,
            "off": (1, 1, 595.276, 841.890, 572.598835, 819.212835, 1.0),
            "on": (1, 1, 841.890, 595.276, 819.212835, 572.598835, 2.730709)},
}
bad, seg = [], []
lst, gerr = group("upscale")
if gerr:
    bad.append(gerr)
for cid, w in EXPECT_UPSCALE.items():
    off = pick(lst, f"{cid}-off") if lst is not None else None
    on = pick(lst, f"{cid}-on") if lst is not None else None
    if off is None or on is None:
        miss = " ".join(f"{cid}-{t}" for t, v in (("off", off), ("on", on)) if v is None)
        bad.append(f"{cid}：runner 没产出开关对里缺 {miss}")
        continue
    # 开关必须被 runner 回显：否则“同一个开关跑两次”也能凑出两个结果
    for tag, cc, want_flag in (("off", off, False), ("on", on, True)):
        if cc.get("allowUpscale") is not want_flag:
            bad.append(f"{cid}-{tag}.allowUpscale={cc.get('allowUpscale')} 应为 {want_flag}（runner 没把开关传进去）")
        if bool(cc.get("threw")):
            bad.append(f"{cid}-{tag} 抛错：{cc.get('exception')}")
    if any(bool(c.get("threw")) for c in (off, on)):
        continue                                    # 抛错已经记红，不再比数值
    scales = {}
    for tag, cc, want in (("off", off, w["off"]), ("on", on, w["on"])):
        cols, rows, sw, sh, cw, ch, scale = want
        if (cc.get("cols"), cc.get("rows")) != (cols, rows):
            bad.append(f"{cid}-{tag} 候选={cc.get('cols')}×{cc.get('rows')} ≠ 规格 {cols}×{rows}")
        num(bad, f"{cid}-{tag}.widthPt", cc.get("widthPt"), sw)
        num(bad, f"{cid}-{tag}.heightPt", cc.get("heightPt"), sh)
        num(bad, f"{cid}-{tag}.cellWPt", cc.get("cellWPt"), cw)
        num(bad, f"{cid}-{tag}.cellHPt", cc.get("cellHPt"), ch)
        num(bad, f"{cid}-{tag}.minScale", cc.get("minScale"), scale)
        got = [p.get("scale") for p in (cc.get("placements") or [])]
        scales[tag] = got
        if len(got) != w["pages"]:
            bad.append(f"{cid}-{tag} placement 数={len(got)} ≠ 合成输入页数 {w['pages']}")
        for k, v in enumerate(got):
            num(bad, f"{cid}-{tag}.placements[{k}].scale", v, scale)
        # 两条方向相反的硬断言：封顶侧必须 ≤ 1.0，放大侧必须 > 1.0
        if not all(isinstance(v, (int, float)) for v in got):
            bad.append(f"{cid}-{tag} 有 placement 缺 scale 键（上游没产出）：{got}")
        elif tag == "off" and any(v > 1.0 for v in got):
            bad.append(f"{cid}-off 存在 scale > 1.0：{got}（I3：allowUpscale=false ⇒ 必须封顶 100%）")
        elif tag == "on" and any(v <= 1.0 for v in got):
            bad.append(f"{cid}-on 存在 scale ≤ 1.0：{got}（cap=+∞ 分支被桩掉了？）")
    if all(scales["off"]) and all(scales["on"]) \
            and all(isinstance(v, (int, float)) for v in scales["off"] + scales["on"]) \
            and not (max(scales["on"]) > max(scales["off"])):
        bad.append(f"{cid}：allowUpscale 两边结果相同（on={scales['on']} off={scales['off']}）→ 开关是死的")
    seg.append(f"{cid}({w['src']}) off {off.get('cols')}×{off.get('rows')} scale={off.get('minScale')} "
               f"→ on {on.get('cols')}×{on.get('rows')} scale={on.get('minScale')}")
emit("upscale_literals", bad,
     f"同一合成输入在 allowUpscale=false / =true 下必须分叉（§2.1 公式手算、{TIER_NAME} 档 {TOL:g}）：" + "；".join(seg)
     + "。把 cap 写死 1.0（= 删掉 +∞ 分支）⇒ on 侧降到 1.0 红；"
       "把 `s = min(s, cap)` 只在产出阶段裁剪、不在每个候选上应用 ⇒ UP3-off 会被选到横向 841.890×595.276 红")
PY
  guard_segment $? "orientation_forced_literals gutter_literals rotate_auto_literals paper_table_literals layout_options_sequence tie_prefers_first_candidate upscale_literals" "S2-P0 §4b 行为字面量块（七条）"

  # ---- 4c) runner_keys_audit（§9.t 的第四格：**生产者侧**键契约，不依赖消费者良心）
  # 上面七条全部靠「消费者遇到缺键时选择记红」。把 `BE.get(k)` 的默认值改成「空即通过」，
  # 七条名字齐、gate_contract 绿，而「runner 少了一个键」这件事**没有任何机制知道**。
  # 所以期望键清单作为**字面量写在本脚本里**（独立于 runner 的输出），缺任一键 ⇒ 这条红。
  python3 - "$runner_json" "$tol_json" <<'PY' >> "$checks_file"
import json, sys
name = "runner_keys_audit"
runner_json = sys.argv[1]
# 与 GoldenRunner.behaviourExpectations() 的产出一一对应；期望值写在本脚本里，不是从产物现算（§9.y）。
EXPECTED_BE_KEYS = ["orientationForced", "gutter", "rotateAuto", "paperTable",
                    "layoutOptionsSequence", "tieFirstCandidate", "upscale"]
try:
    d = json.load(open(runner_json, encoding="utf-8"))
except Exception as e:
    print(json.dumps({"name": name, "ok": False,
                      "detail": f"读不到 {runner_json}（{e}）→ 无法审计 runner 的键集合，记红"}, ensure_ascii=False))
    raise SystemExit
# 容差表同样是 runner 的产出契约（GoldenRunner 显式 emit 它）。六档期望值 = 顶部 $tol_json（§2.1）。
EXPECTED_TOLERANCES = json.loads(sys.argv[2])
got_tol = d.get("tolerances")
tol_bad = []
if not isinstance(got_tol, dict):
    tol_bad.append("上游没产出 tolerances 对象（实到 %s）" % type(got_tol).__name__)
else:
    for k, want in EXPECTED_TOLERANCES.items():
        v = got_tol.get(k)
        if v is None:
            tol_bad.append("缺容差档 %s（契约值 %s）" % (k, "%g" % want))
        elif not isinstance(v, (int, float)) or abs(float(v) - want) > 0:
            tol_bad.append("%s=%s != 门禁契约 %s" % (k, v, "%g" % want))
    tol_bad += ["多出容差档 %s（不在 §2.1 六档表里 -> 下游会静默不比较）" % k
                for k in sorted(set(got_tol) - set(EXPECTED_TOLERANCES))]
tol_note = (" ".join("%s=%s" % (k, got_tol[k]) for k in EXPECTED_TOLERANCES)
            if isinstance(got_tol, dict) and not tol_bad else "（见红项）")

BE = d.get("behaviourExpectations")
if not isinstance(BE, dict):
    print(json.dumps({"name": name, "ok": False,
                      "detail": f"上游没产出该键：runner JSON 里没有 behaviourExpectations 对象（审计不了 {len(EXPECTED_BE_KEYS)} 个行为子块）"
                                + ("；容差表另红：" + " / ".join(tol_bad) if tol_bad else "")},
                     ensure_ascii=False))
    raise SystemExit
have = sorted(BE)
missing = sorted(set(EXPECTED_BE_KEYS) - set(have))
extra = sorted(set(have) - set(EXPECTED_BE_KEYS))


def shape(v):
    if isinstance(v, list):
        return f"list×{len(v)}"
    if isinstance(v, dict):
        return f"obj×{len(v)}"          # tieFirstCandidate 是单用例对象，不是数组
    return f"{type(v).__name__}({v!r})"


empty = sorted(k for k in EXPECTED_BE_KEYS if k in BE and not (isinstance(BE[k], (list, dict)) and BE[k]))
if missing or empty or tol_bad:
    print(json.dumps({"name": name, "ok": False,
                      "detail": "红：缺键 " + (str(missing) if missing else "无") +
                                "；空/不是对象或数组的键 " + (str(empty) if empty else "无") +
                                ("；容差表偏离契约：" + " / ".join(tol_bad) if tol_bad else "") +
                                f"（实到键 {have}）" +
                                ("——判据名齐但上游少键，就是 BL-12 那条失效通道" if (missing or empty)
                                 else "——键齐、无空值，但容差表偏离 §2.1 的门禁契约：放宽及格线必须走 decisions，不许改代码顺带改"),
                                }, ensure_ascii=False))
else:
    print(json.dumps({"name": name, "ok": True,
                      "detail": f"behaviourExpectations 的键集合 ⊇ 期望的 {len(EXPECTED_BE_KEYS)} 个（实到 {len(have)} 个："
                                + " ".join(f"{k}={shape(BE[k])}" for k in EXPECTED_BE_KEYS)
                                + f"）；额外键 {extra or '无'}（不红，但写出来）——期望键清单是本脚本里的字面量，"
                                  "所以删 runner 任一键都会被这里点名，而不是靠下游判据自觉；"
                                  f"容差表 {len(EXPECTED_TOLERANCES)} 档逐值等于门禁契约（{tol_note}）"
                                  "→ 门禁不用被测产物自己报的阈值"}, ensure_ascii=False))
PY
  guard_segment $? "runner_keys_audit" "S2-P0 §4c runner 键审计"

  # ---- 5) core_purity（brief §3 / §6.4：:core 零 PDF、零 ghostscript、零 Android、零测试框架）
  python3 - <<'PY' >> "$checks_file"
import os, re, json
bad = []
roots = ["core/src/main/kotlin"]
srcs = []


def code_only(text):
    '''只留代码：注释与字符串里的 ghostscript / pypdf 是**边界声明**（brief §6.4 明确它们不移植），
    判据锁的是 import 与调用，不是散文。剥掉块注释 / 行注释 / 字符串字面量后再扫。'''
    t = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    t = re.sub(r'^\s*//.*$', ' ', t, flags=re.M)
    t = re.sub(r'"[^"]*"', '""', t)
    return t

for root in roots:
    for dp, _d, fs in os.walk(root):
        for f in fs:
            if f.endswith(".kt"):
                srcs.append(os.path.join(dp, f))
if not srcs:
    bad.append(":core 没有 main 源码（LayoutEngine 未落地）")
imports = set()
for p in srcs:
    try:
        lines = open(p, encoding="utf-8").readlines()
    except OSError as e:
        bad.append(f"{p} 读不了：{e} → 无法审计 import，记红")
        continue
    for line in lines:
        if line.startswith("import "):
            imports.add(line.strip())
for imp in sorted(imports):
    if not re.match(r"^import (java\.|kotlin\.|com\.networkprint\.)", imp):
        bad.append(f"main 源码引了非 JDK 依赖：{imp}")
banned = ["pypdf", "pdfbox", "itext", "com.itextpdf", "android.", "ProcessBuilder",
          "Runtime.getRuntime", "org.junit", "ghostscript", " subprocess"]
for p in srcs:
    try:
        text = code_only(open(p, encoding="utf-8").read())
    except OSError as e:
        bad.append(f"{p} 读不了：{e}")
        continue
    for b in banned:
        if b in text:
            bad.append(f"{p} 出现禁止项 {b!r}（:core 不许读 PDF / 调 gs / 带 Android / 带测试框架）")
gradle = ""
try:
    gradle = open("core/build.gradle.kts", encoding="utf-8").read()
except OSError as e:
    bad.append(f"core/build.gradle.kts 读不了：{e} → 无法审计 main 侧依赖，记红")
for line in gradle.splitlines():
    s = line.strip()
    if re.match(r"^(implementation|api|compileOnly|runtimeOnly)\s*\(", s):
        bad.append(f"core/build.gradle.kts 给 main 侧加了依赖：{s}（brief §4 只允许加任务）")
print(json.dumps({"name": "core_purity", "ok": not bad,
                  "detail": (f"{len(srcs)} 个 main 源文件，import 只有 JDK/本包：{sorted(imports)}；build.gradle.kts 的 main 侧依赖零条"
                             if not bad else "红：" + "; ".join(bad[:6]))}, ensure_ascii=False))
PY
  guard_segment $? "core_purity" "S2-P0 §5 core 纯净度块"

  # ---- 6) nupgeom_ref_only（brief §8 Q2 裁定：它是归因参照实现，不是交付物）
  if [ ! -f tools/nupgeom.py ]; then
    add_check "nupgeom_ref_only" "false" "tools/nupgeom.py 不存在（Q2 裁定允许新增，但没有它红时无法当场归因）"
  else
    python3 - tools/nupgeom.py <<'PY' >> "$checks_file"
import json, os, re, subprocess, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
problems = []
for mod in ("pypdf", "subprocess", "ctypes", "gs", "ghostscript"):
    if re.search(r"^\s*(import|from)\s+%s\b" % mod, text, re.M):
        problems.append(f"nupgeom.py import 了 {mod}（它必须是纯几何、裸 PATH 可跑）")
# 身份：不许被 verify.sh 之外的构建 / 交付路径引用。
# **只扫 `git ls-files`，不扫工作树**（BL-10 + workflow §9.u）：`grep -rl .` 会把 §9.x 要求放在
# tmp/ 的实验副本当成引用方 —— 验证纪律与门禁互相打架，门禁因此不可重复（假红）。
SCAN_SUFFIX = (".kt", ".kts", ".gradle", ".sh", ".js", ".toml", ".py")
tracked = [p for p in subprocess.run(["git", "ls-files", "-z"], capture_output=True, text=True).stdout.split("\0") if p]
if not tracked:
    problems.append("git ls-files 没有输出：不许退化成扫工作树（§9.u）")
scanned, refs = 0, []
for p in tracked:
    if not p.endswith(SCAN_SUFFIX):
        continue
    scanned += 1
    try:
        if "nupgeom" in open(p, encoding="utf-8", errors="replace").read():
            refs.append("./" + p)
    except OSError as e:
        problems.append(f"跟踪文件 {p} 读不了：{e}")
refs = sorted(set(refs))
allowed = {"./tools/verify.sh", "./tools/nupgeom.py"}
extra = sorted(set(refs) - allowed)
if extra:
    problems.append(f"nupgeom.py 被交付/构建路径引用了：{extra}（它只是归因参照实现，判据不许读它）")
print(json.dumps({"name": "nupgeom_ref_only", "ok": not problems,
                  "detail": (f"纯几何（零 pypdf/gs/subprocess import）；只扫 git ls-files 的 {scanned} 个跟踪文件（工作树未跟踪文件不计，§9.u/BL-10），"
                             f"引用方只有 {' '.join(refs)} —— 不在任何构建/交付路径里；"
                             f"runner 红时用它做 B1 归因，不拿它当引擎" if not problems else "红：" + "; ".join(problems))}, ensure_ascii=False))
PY
    guard_segment $? "nupgeom_ref_only" "S2-P0 §6 nupgeom 身份块"
  fi

  # ---- 7) nup_py_semantics_unchanged（brief §8 Q2：搬代码不许改原型语义；红线 = nup.py 与基准零字节改动）
  git_dirty=$(git diff --name-only HEAD -- tools/nup.py tests/golden 2> /dev/null | tr '\n' ' ')
  rm -rf "$regen_golden_dir"
  if [ -n "$git_dirty" ]; then
    add_check "nup_py_semantics_unchanged" "false" "tools/nup.py 或 tests/golden 相对 HEAD 有改动：${git_dirty}（S2-P0 红线：两者零字节改动；nupgeom.py 是复制出来的参照，不改 nup.py）"
  elif ! GOLDEN_DIR="$regen_golden_dir" bash tools/gen_golden.sh > /dev/null 2> tmp/gen_golden_s2.err; then
    add_check "nup_py_semantics_unchanged" "false" "GOLDEN_DIR=$regen_golden_dir bash tools/gen_golden.sh 跑失败：$(tail -c 300 tmp/gen_golden_s2.err | tr '\n' ' ')"
  elif [ "$(ls "$regen_golden_dir"/G??.json 2> /dev/null | wc -l)" -ne "$n_cases" ]; then
    add_check "nup_py_semantics_unchanged" "false" "重生产物不足 $n_cases 个（$regen_golden_dir）"
  else
    hash_regen=$(cat "$regen_golden_dir"/G??.json | sha256sum | cut -d' ' -f1)
    if [ "$hash_regen" != "$hash_commit" ]; then
      add_check "nup_py_semantics_unchanged" "false" "nup.py 的重生产物 ${hash_regen:0:16}… ≠ 入库基准 ${hash_commit:0:16}… → 原型语义被改动（$n_cases 条 CLI 产物必须逐字节不变）"
    else
      add_check "nup_py_semantics_unchanged" "true" "tools/nup.py 与 tests/golden 相对 HEAD 零字节改动；nup.py 独立重跑 $n_cases 用例产物 ${hash_regen:0:16}… == 入库基准（写到 $regen_golden_dir，未覆盖 tests/golden）→ 把几何复制进 nupgeom.py 没有改动原型语义"
    fi
    rm -rf "$regen_golden_dir"
  fi

  # ---- 7b) nupgeom_parity（BL-11 裁定：归因通道必须有机械维护；`nupgeom.py` 的定位 = **镜像原型**，不是镜像规格）
  # 两轨：① 清单里的全部基准（S2-P0b 后 = 19 条）——`nup.py` 现跑一份到隔离目录 vs `nupgeom.py` 从 tests/fixtures 重放；
  # ② 合成输入——强制方向 / `--rotate auto` / gutter≠0 / trim / **全 9 个纸名**（S2-P0b N1）/ order=down：
  #   `nup.py` 现跑 → 按 `tools/gen_fixtures.sh` 的同一份映射机械派生 fixture → `nupgeom.py` 吃这份 fixture → 逐字段比。
  # 没有这一条，“原型 `nup.py` 自己错”这一支今天没有任何 detector（verify r1 §1 BL-11）；
  # 纸名合成轨以前只跑 letter ⇒ 改错 a5/a6/b5/b6/legal/executive/16k 不红（N1）。
  rm -rf tmp/parity
  if GOLDEN_DIR=tmp/parity/nup bash tools/gen_golden.sh > /dev/null 2> tmp/parity_gen.err \
     && python3 tools/nupgeom.py --fixtures tests/fixtures --out tmp/parity/nupgeom > /dev/null 2> tmp/parity_nupgeom.err; then
    python3 - tools/nupgeom.py "$manifest_file" "$tol_json" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

name = "nupgeom_parity"
manifest_path = sys.argv[2]
# 容差档位只有一个权威来源：layout-spec §2.1 的档位表（= brief §6.2；verify.sh 顶部一份变量，其它判据段读同一份）
TOL = json.loads(sys.argv[3])
CONTRACT_TIERS = {"sheetPt", "scale", "ctmABCD", "ctmEF", "cell", "rectSrc"}
if set(TOL) != CONTRACT_TIERS:
    problems = [f"容差档位表不等于 §2.1 的六档（实到 {sorted(TOL)}）→ 本判据不许自带一套数字"]
else:
    problems = []
# 本判据实际生效的档位（从 §2.1 表派生，不发明数字；verify r1 的 B-3）：
#   parity 里没有 GoldenRunner 那种「从 r6 化的 golden JSON 读回 cell 坐标再重放」的重放——nup.py 与 nupgeom.py
#   各自从纸张常量全精度算 cell 几何，ctm[4-5] 在这里就是「r6 量化输入的单步算术」，与 rect* 同一机理
#   ⇒ 取 rectSrc 档的值（5e-6），不吃 ctmEF 契约里的 1e-4（1e-4 只留给 devFromGoldenCell：那里才有重放）。
#   不收 1e-6：实测唯一非零偏差恰好是 1 个量化步（1.0e-6），离 1e-6 只剩 1e-14 ⇒ 下次必假红。
PARITY_TIER = dict(TOL)
PARITY_TIER["ctmEF"] = TOL["rectSrc"]
TIER_ORDER = ("sheetPt", "scale", "ctmABCD", "cell", "rectSrc", "ctmEF")
counts = {"placements": 0, "cells": 0, "warnings": 0}
maxdev = {t: [0.0, 0, ""] for t in CONTRACT_TIERS}   # 档位 -> [最大偏差, 比对次数, 出处]：六档全部记账，零偏差也要记账


def note_dev(tier, tag, d):
    slot = maxdev[tier]
    slot[1] += 1
    if abs(d) > slot[0]:
        slot[0], slot[2] = abs(d), tag


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception as e:
        problems.append(f"读不了 {path}：{e}")
        return {"sheets": [], "warnings": []}


def num_cmp(tag, va, vb, tier):
    """§9.t / BL-12：两边任一边缺该键 ⇒ 记红「上游没产出该键」，不许把 None 当 0.0 洗成相等。

    tier 是 §2.1 的档名（不是本判据自己发明的数字）。为什么要分档而不是 blanket 1e-9：
      nup.py 写 golden 时就把 srcWidthPt/srcHeightPt/srcOrigin* 量化到 6 位小数（§9），
      而 fixture 是逐字段拷 golden（fixtures_derivation 锁着）⇒ nupgeom 重放时的**输入**天然带 ≤5e-7 误差；
      这个误差只传进“经过源页尺寸推导”的量（scale / rect / ctm[4-5]），在 r6 舍入边界上可差 1 个量化步。
      不经源页的纯版面算术（纸名表 ± margin/gutter）传不进误差，那一批1e-9 必须继续站得住。
      推导在注释里，不是在实测里：下面 maxdev 只是证明推导没跑偏。"""
    if not isinstance(va, (int, float)) or isinstance(va, bool) \
            or not isinstance(vb, (int, float)) or isinstance(vb, bool):
        problems.append(f"{tag}: 上游没产出该键（{va!r} vs {vb!r}）→ 缺键不判为相等")
        return
    d = va - vb
    note_dev(tier, tag, d)
    if abs(d) > PARITY_TIER[tier]:
        problems.append(f"{tag}: {va} vs {vb}（差 {abs(d):.3e} > {tier} 档 {PARITY_TIER[tier]:g}）")


def diff(tag, a, b):
    """逐字段比两份 {sheets, warnings}：离散量精确相等，连续量按 §2.1 分档。"""
    sa = sorted(a.get("sheets", []), key=lambda s: s.get("sheetIndex", -1))
    sb = sorted(b.get("sheets", []), key=lambda s: s.get("sheetIndex", -1))
    if len(sa) != len(sb):
        problems.append(f"{tag}: 版数 {len(sa)} vs {len(sb)}")
        return
    for x, y in zip(sa, sb):
        for k in ("sheetIndex", "cols", "rows", "up", "landscape"):
            if x.get(k) != y.get(k):
                problems.append(f"{tag}: sheet.{k} {x.get(k)} vs {y.get(k)}")
        for k in ("widthPt", "heightPt", "cellWPt", "cellHPt"):
            num_cmp(f"{tag}: sheet.{k}", x.get(k), y.get(k), "sheetPt")   # 纯版面算术
        for k in ("minScale",):
            num_cmp(f"{tag}: sheet.{k}", x.get(k), y.get(k), "scale")     # 经源页尺寸
        if len(x.get("cells", [])) != len(y.get("cells", [])):
            problems.append(f"{tag}: cells 数 {len(x.get('cells', []))} vs {len(y.get('cells', []))}")
        for cx, cy in zip(x.get("cells", []), y.get("cells", [])):
            counts["cells"] += 1
            if cx.get("slot") != cy.get("slot"):
                problems.append(f"{tag}: cells.slot {cx.get('slot')} vs {cy.get('slot')}")
            for k in ("x", "y", "w", "h"):
                num_cmp(f"{tag}: cells[{cx.get('slot')}].{k}", cx.get(k), cy.get(k), "sheetPt")
        px = sorted(x.get("placements", []), key=lambda p: p.get("slot", -1))
        py = sorted(y.get("placements", []), key=lambda p: p.get("slot", -1))
        if len(px) != len(py):
            problems.append(f"{tag}: placement 数 {len(px)} vs {len(py)}")
            continue
        for u, v in zip(px, py):
            counts["placements"] += 1
            for k in ("slot", "docIndex", "pageIndex", "srcLabel", "pageRotate", "rotateCw", "fitsInCell"):
                if u.get(k) != v.get(k):
                    problems.append(f"{tag}: slot{u.get('slot')}.{k} {u.get(k)} vs {v.get(k)}")
            num_cmp(f"{tag}: slot{u.get('slot')}.scale", u.get("scale"), v.get("scale"), "scale")
            # src*/eff* 是 fixture 逐字段拷过来的量化值 ⇒ 两边必然是同一个数，0 偏差必须守
            for k in ("srcWidthPt", "srcHeightPt", "srcOriginXpt", "srcOriginYpt",
                      "effWidthPt", "effHeightPt"):
                num_cmp(f"{tag}: slot{u.get('slot')}.{k}", u.get(k), v.get(k), "sheetPt")
            num_cmp(f"{tag}: slot{u.get('slot')}.cell.x", (u.get("cell") or {}).get("x"),
                    (v.get("cell") or {}).get("x"), "sheetPt")
            num_cmp(f"{tag}: slot{u.get('slot')}.cell.y", (u.get("cell") or {}).get("y"),
                    (v.get("cell") or {}).get("y"), "sheetPt")
            for grp in ("cell", "rect"):
                gu, gv = u.get(grp) or {}, v.get(grp) or {}
                if grp not in u or grp not in v:
                    problems.append(f"{tag}: slot{u.get('slot')}.{grp} 缺失（上游没产出该键）")
                tier = "sheetPt" if grp == "cell" else "rectSrc"      # rect = ctm 作在源矩形上⇒吃量化误差
                for k in ("x", "y", "w", "h"):
                    num_cmp(f"{tag}: slot{u.get('slot')}.{grp}.{k}", gu.get(k), gv.get(k), tier)
            cu, cv = u.get("ctm") or [], v.get("ctm") or []
            if len(cu) != 6 or len(cv) != 6:
                problems.append(f"{tag}: slot{u.get('slot')}.ctm 长度 {len(cu)} vs {len(cv)}（要求 6）")
            for j in range(min(len(cu), len(cv))):
                num_cmp(f"{tag}: slot{u.get('slot')}.ctm[{j}]", cu[j], cv[j],
                        "ctmABCD" if j < 4 else "ctmEF")
    keyw = lambda w: (w.get("code"), w.get("severity"), w.get("docIndex"), w.get("pageIndex"), w.get("srcLabel"))
    wa = sorted(keyw(w) for w in a.get("warnings", []))
    wb = sorted(keyw(w) for w in b.get("warnings", []))
    if wa != wb:
        problems.append(f"{tag}: warnings {wa} vs {wb}")
    counts["warnings"] += len(wa)


# ---- 轨 ①：清单里的全部基准（id 从 manifest 来，不写死序号）
MAN = [ln.split("\t")[0] for ln in open(manifest_path, encoding="utf-8") if ln.strip()]
if not MAN:
    problems.append(f"{manifest_path} 是空的：对拍没用例可跑")
for case in MAN:
    diff(f"基准 {case}", load(f"tmp/parity/nup/{case}.json"), load(f"tmp/parity/nupgeom/{case}.json"))

# ---- 轨 ②：合成输入（全部在基准的参数之外；纸名必须跑满 §0.1 的 9 个——S2-P0b N1）
SYNTH = [
    ("S01", ["tmp/a4doc.pdf", "--up", "4", "--orientation", "landscape"]),                      # BL-7 修正后的强制横向
    ("S02", ["tmp/a4doc.pdf", "--up", "4", "--orientation", "portrait"]),
    ("S03", ["tmp/slides.pdf", "--up", "4", "--rotate", "auto"]),                                # FR-208
    ("S04", ["tmp/slides.pdf", "--up", "6", "--rotate", "auto", "--gutter", "6"]),
    ("S05", ["tmp/a4doc.pdf", "--up", "6", "--rotate", "auto", "--order", "down"]),
    ("S06", ["tmp/inv.pdf", "--up", "2", "--trim", "--rotate", "auto"]),                        # 非零源原点
    ("S07", ["tmp/a4doc.pdf", "--up", "9", "--paper", "letter", "--rotate", "auto"]),          # 非 a4 纸名 + up=9
    ("S08", ["tmp/a4doc.pdf", "--up", "4", "--orientation", "landscape", "--rotate", "auto", "--gutter", "8"]),
]
# §0.1 纸名表是**闭集**：8 个非 a4 纸名各跑两个合成用例（a4 已由轨 ① 盖）——S2-P0b N1。
# 改了 nup.py 里任何一个纸名数值都会在这里红：nup.py 产出的 sheet/cell/scale 变了，
# 而 nupgeom.py（自己那份复制来的纸名表）重放不会跟着变。
PAPERS_9 = ("letter", "legal", "executive", "a5", "a6", "b5", "b6", "16k")
for pname in PAPERS_9:
    SYNTH.append((f"P-{pname}", ["tmp/a4doc.pdf", "--up", "4", "--paper", pname]))
for pname in PAPERS_9:
    SYNTH.append((f"PA-{pname}", ["tmp/slides.pdf", "--up", "6", "--paper", pname, "--rotate", "auto"]))
# fixture 派生 = tools/gen_fixtures.sh 的同一份名字映射（不另发明字段）
SPEC_KEYS = ["paper", "up", "order", "orientation", "rotate", "trim", "trimInsetMm",
             "reverse", "oneToOne", "allowUpscale", "marginMm", "gutterMm"]
SRC_KEYS = {"widthPt": "srcWidthPt", "heightPt": "srcHeightPt", "originXpt": "srcOriginXpt",
            "originYpt": "srcOriginYpt", "rotate": "pageRotate", "srcLabel": "srcLabel"}

for cid, argv in SYNTH:
    gold = f"tmp/parity/synth-nup/{cid}.json"
    r = subprocess.run(["python3", "tools/nup.py"] + argv + ["--golden", gold], capture_output=True, text=True)
    if r.returncode != 0 or not os.path.exists(gold):
        problems.append(f"合成 {cid}（{' '.join(argv)}）：nup.py rc={r.returncode} {r.stderr.strip()[-160:]}")
        continue
    doc = load(gold)
    if not all(k in doc for k in ("sheets", "reverse", "argv", "ptPerMm", "argv")) or \
            not all(k in doc for k in SPEC_KEYS):
        problems.append(f"合成 {cid}：nup.py 产物缺顶层键（实到 {sorted(k for k in ('sheets', 'reverse', 'argv', 'ptPerMm', *SPEC_KEYS) if k not in doc)}）→ 缺键不判为过")
        continue
    placements = [p for s in sorted(doc["sheets"], key=lambda s: s.get("sheetIndex", -1)) for p in s.get("placements") or []]
    pages = sorted(placements, key=lambda p: (p.get("docIndex"), p.get("pageIndex")))
    if doc["reverse"]:
        pages = list(reversed(pages))
    source_pages = []
    miss_src = []
    for p in pages:
        sp = {"docIndex": p.get("docIndex"), "pageIndex": p.get("pageIndex"), "srcLabel": p.get("srcLabel")}
        for fk, gk in SRC_KEYS.items():
            if gk not in p:
                miss_src.append(gk)
            sp[fk] = p.get(gk)
        source_pages.append(sp)
    if miss_src:
        problems.append(f"合成 {cid}：nup.py 产物缺 placement 键 {sorted(set(miss_src))} → 缺键不判为过")
        continue
    fx = {"case": cid, "schema": 1, "argv": doc["argv"], "ptPerMm": doc["ptPerMm"],
          "layoutSpec": {k: doc[k] for k in SPEC_KEYS}, "sourcePages": source_pages}
    os.makedirs("tmp/parity/synth-fx", exist_ok=True)
    fx_path = f"tmp/parity/synth-fx/{cid}.json"
    with open(fx_path, "w", encoding="utf-8") as fh:
        json.dump(fx, fh, sort_keys=True, indent=2, ensure_ascii=False)
        fh.write("\n")
    r2 = subprocess.run(["python3", "tools/nupgeom.py", "--fixture", fx_path,
                         "--out", "tmp/parity/synth-nupgeom"], capture_output=True, text=True)
    if r2.returncode != 0:
        problems.append(f"合成 {cid}：nupgeom rc={r2.returncode} {r2.stderr.strip()[-160:]}")
        continue
    diff(f"合成 {cid}", doc, load(f"tmp/parity/synth-nupgeom/{cid}.json"))

tier_note = " ‖ ".join(
    (f"{t} 没字段落在这一档" if maxdev[t][1] == 0 else
     (f"{t} 最大 0（{maxdev[t][1]} 次比对，档 {PARITY_TIER[t]:g}，无余量问题）" if maxdev[t][0] == 0 else
      f"{t} 最大 {maxdev[t][0]:.1e}（{maxdev[t][1]} 次比对，档 {PARITY_TIER[t]:g}，"
      f"{PARITY_TIER[t] / maxdev[t][0]:.1f}× margin，出处 {maxdev[t][2]}）"))
    for t in TIER_ORDER)
untouched = [t for t in TIER_ORDER if maxdev[t][1] == 0]
nonzero = [t for t in TIER_ORDER if maxdev[t][0] > 0]
dev_note = ("六档实测偏差全为 0" if not nonzero else
            "非零偏差只落在 " + "、".join(f"{t}（最大 {maxdev[t][0]:.1e}，出处 {maxdev[t][2]}）" for t in nonzero)
            + "：这些字段都经过源页尺寸，而 fixture 是逐字段抄 r6 化的 golden ⇒ 1 个量化步（1e-6）是 §9 的量化下限，"
              "不是实现误差（机制推导写在 num_cmp 的注释里）")
if problems:
    print(json.dumps({"name": name, "ok": False,
                      "detail": "红：" + "; ".join(problems[:8])
                                + f"（已比对档位实测最大偏差：{tier_note or '无可比字段'}）"}, ensure_ascii=False))
else:
    print(json.dumps({"name": name, "ok": True, "detail": (
        f"nupgeom.py 与 nup.py 逐字段全等：{len(MAN)} 个基准 + {len(SYNTH)} 个合成输入（强制方向 / rotate=auto / gutter≠0 / trim / **§0.1 全部 9 个纸名** / order=down），"
        f"共 {counts['placements']} 个 placement、{counts['cells']} 个 cell、{counts['warnings']} 条 warning；"
        f"离散量精确相等，连续量按 §2.1 档位而非 blanket 常数（本判据实际生效的档："
        f"{'; '.join(f'{k}={PARITY_TIER[k]:g}' for k in TIER_ORDER)}；"
        "ctmEF 取的是 rectSrc 档的值，理由与实测余量见块头注释（B-3）："
        "parity 不做 cell 重放 ⇒ 1e-4 只留给 GoldenRunner 的 devFromGoldenCell）；"
        f"每档实测最大偏差与余量倍数（§2.1 六档逐档记账，零偏差也记）：{tier_note}"
        f"{'；cell 档没字段：两份产物的 cell 矩形都是纯版面算术，走更严的 sheetPt 档' if 'cell' in untouched else ''}；"
        f"{dev_note}；"
        f"纸名轨 {2 * len(PAPERS_9)} 条（§0.1 的 8 个非 a4 纸名 × 2 种源页/档位，外加 S07）→ 改错 nup.py 里任何一个纸名数值必红（S2-P0b N1）；"
        "两份产物只写 tmp/parity/，没写 tests/；nupgeom 评分阶段仍保留原型值 extras=[0,90,270]（Kotlin 用 [0,90,180,270]）——"
        "这条锁的是「参照没漂移」，不是「原型符合规格」")}, ensure_ascii=False))
PY
    guard_segment $? "nupgeom_parity" "S2-P0 §7b nupgeom 对拍块"
  else
    add_check "nupgeom_parity" "false" "nup.py 重生产物或 nupgeom 重放跑不起来：gen=$(tail -c 200 tmp/parity_gen.err | tr '\n' ' ') nupgeom=$(tail -c 200 tmp/parity_nupgeom.err | tr '\n' ' ')"
  fi

  # ---- 8) kotlin_unit_tests（brief §6.5：可选层。JUnit 不可解析时**显式记 skipped**并注明 runner 才是门禁）
  if ! command -v java > /dev/null 2>&1; then
    add_skipped "kotlin_unit_tests" "skipped: no JDK（java 不在 PATH）。语义门禁是 kotlin_engine_golden，不是这一层（brief §8 Q3）"
  else
    timeout "${GRADLE_TIMEOUT:-600}" ./gradlew --console=plain --rerun-tasks :core:test > tmp/s2p0_test.log 2>&1
    trc=$?
    tline=$(grep -E '^> Task :core:test( |$)' tmp/s2p0_test.log 2> /dev/null | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    if [ "$trc" -eq 0 ] && [ -n "$tline" ]; then
      unit_ids=$(grep -rhoE '"G[0-9]{2}"' core/src/test/kotlin 2> /dev/null | tr -d '"' | sort -u | tr '\n' ' ')
      [ -n "$unit_ids" ] || unit_ids="（单测源码里没有用例 id 字面量）"
      add_check "kotlin_unit_tests" "true" "真跑证据：\"$tline\"；这一层 = LayoutEngineInvariantTest 的 I1–I7 + G6/G11（layout-spec §11）+ SkeletonTest，**可选层**，语义门禁仍是 kotlin_engine_golden。单测源码里写死的用例 id（从 core/src/test/kotlin 现扫，不是手抄清单）：$unit_ids —— 本判据不断它跟 manifest 的一致性（那一层不在 S2-P0 的契约里），但读得出：没被这些 id 盖到的用例，引擎侧锁只有 kotlin_engine_golden 一条"
    elif grep -qiE 'Could not (resolve|download|find)|No cached version|Offline mode|dependencies could not be resolved' tmp/s2p0_test.log; then
      add_skipped "kotlin_unit_tests" "skipped: JUnit artifact 不可解析（离线且不许新增仓库，brief §4）。**runner 才是门禁**（kotlin_engine_golden 必须自己绿）；补好缓存必须重跑，不许沿用旧结论（workflow.md §9.y）。日志尾：$(tail -c 200 tmp/s2p0_test.log | tr '\n' ' ')"
    else
      failed_names=$(grep -E 'FAILED$' tmp/s2p0_test.log 2> /dev/null | sed -E 's/^.*> //' | tr '\n' ' ')
      add_check "kotlin_unit_tests" "false" ":core:test 失败（exit $trc）。红的测试：${failed_names:-（日志里没有 FAILED 行，看日志尾）}；日志尾：$(tail -c 300 tmp/s2p0_test.log | tr '\n' ' ')"
    fi
  fi

  # ---- 9) S2-P0 输出契约（brief §6.7）+ 判据名/条数守卫（workflow.md §9.t，BL-12 修法 a）
  # `gate_contract` 是**恒定可见**的判据（绿时也出现）。它只守 checks 清单：条数、名字集合、名字不重、
  # 每条 detail 非空（detail 是证据通道，空 detail 的绿等于没跑）；它**不读上游 JSON** ——
  # 上游键契约由 `runner_keys_audit` 管，两格各抓各的失效模式（2026-12-04 宿主裁定）。
  # 期望名集合**不含 gate_contract 自己**（自己守自己就是自指）。
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys
EXPECTED_S2P0 = {
    "golden_baseline_hash", "fixtures_present", "fixtures_derivation", "fixtures_gen_deterministic",
    "kotlin_engine_golden", "r6_rounding_calibration",
    "orientation_forced_literals", "gutter_literals", "rotate_auto_literals", "paper_table_literals",
    "layout_options_sequence", "tie_prefers_first_candidate", "upscale_literals", "runner_keys_audit",
    "core_purity", "nupgeom_ref_only", "nup_py_semantics_unchanged", "nupgeom_parity", "kotlin_unit_tests",
    "golden_case_set", "baseline_v2_literals",
}
MIN_DETAIL = 8      # detail 短于这个长度就等于没说：记红（§9.t 补格）
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception as e:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S2P0) - set(names))
extra = sorted(set(names) - set(EXPECTED_S2P0))
dupes = sorted({n for n in names if names.count(n) > 1})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S2P0)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）→ 没有判据被静默丢弃/改名/空转")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S2P0)} 条，实到 {len(names)} 条。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：`passed = all(...)` 只对**已存在**的判据求值，条数与名字本身是契约）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S2-P0 §9 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S2-P1a 分支（docs/briefs/S2-P1a.md §6）
# 判据名就是契约：**11 条 + gate_contract**，逐字来自 brief §6 的表。期望值全部写死在本脚本的字面量里
# （按 docs/layout-spec.md §0.1 / §1 第 3/6/8 条 / §7.2 + `tools/nup.py:157-163` 的公式手算），
# 实测值来自 `:core:runGoldenRunner` 的 `contractExpectations`（合成输入，不读 tests/golden）——
# runner 只报实测值，不许由它决定及格线（workflow.md §9.y）。
# 两种红要分开（brief §7 第 6 条，fix r1 §B-3）：runner 的退出码由 **19 条基准段** 决定，
# 基准红只记在判据 1 `s2p0_gate`；判据 2–8 读 JSON 里的 `contractExpectations` 段自己判定——
# 只有 JSON 不存在 / 该段不可解析时才记「无法判定」（runner 在 exitProcess(1) 之前已写完 JSON）。
# main 零 I/O 由本分支的新判据 11 `core_main_purity_io` 承担（brief §7 第 7 条：S2-P0 的 `core_purity` 一个字不动）。
# 判据 1 用**子进程**跑 `tools/verify.sh S2-P0`，不复制它的 22 条判据（brief §3：S2-P0 分支逐字不动）。
# 数值档：brief §6.1/§6.4 = 1e-9，§6.3 = 1e-12（与 §2.1 的基准侧六档无关：这一层不碰基准）。
if [ "$sprint" = "S2-P1a" ]; then
  runner_json=tmp/s2p1a_runner.json
  runner_log=tmp/s2p1a_runner.log
  s2p0_out=tmp/S2-P1a.s2p0.gate.out
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-300}

  # ---- 1) s2p0_gate（brief §6 #1）：子进程跑上游 gate，不复制判据
  if ! command -v timeout > /dev/null 2>&1 || [ ! -x tools/verify.sh ]; then
    add_check "s2p0_gate" "false" "缺 timeout 或 tools/verify.sh 不可执行：继承的 22 条判据无法判定（不许记绿）"
  else
    timeout "$ENGINE_TIMEOUT" tools/verify.sh S2-P0 > "$s2p0_out" 2>&1
    s2p0_rc=$?
    python3 - "$s2p0_rc" "$s2p0_out" <<'PY' >> "$checks_file"
import json, sys

rc_raw, log_path = sys.argv[1], sys.argv[2]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw


def tail(n):
    try:
        return open(log_path, encoding="utf-8", errors="replace").read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了 {log_path}：{e}）"


doc = None
try:
    for line in reversed([l for l in open(log_path, encoding="utf-8").read().splitlines() if l.strip()]):
        if line.lstrip().startswith("{"):
            doc = json.loads(line)
            break
except Exception:
    doc = None
if doc is None:
    print(json.dumps({"name": "s2p0_gate", "ok": False,
                      "detail": f"子进程 tools/verify.sh S2-P0（exit {rc}）的 stdout 里没有末行 JSON：继承的判据无法判定；日志尾：{tail(300)}"},
                     ensure_ascii=False))
    raise SystemExit
checks = doc.get("checks") or []
red = [c.get("name") for c in checks if not c.get("ok")]
ok = rc == 0 and doc.get("passed") is True and not red
detail = (f"子进程 tools/verify.sh S2-P0：{len(checks) - len(red)}/{len(checks)} 绿（passed={doc.get('passed')}、exit {rc}），"
          "判据未复制、未改上游一行代码" if ok else
          f"子进程 tools/verify.sh S2-P0 红：exit {rc}、passed={doc.get('passed')}、{len(checks)} 条里红 {len(red)} 条；"
          f"红名单 {red}（原文取自子进程末行 JSON 的 checks[].name）；日志尾：{tail(200)}")
print(json.dumps({"name": "s2p0_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "s2p0_gate" "S2-P1a §1 S2-P0 gate 继承块"
  fi

  # ---- 上游产物：跑一次 harness 拿 contractExpectations（判据 2–8 的实测值通道）
  # 与 kotlin_engine_golden 同一套防缓存假绿纪律：--rerun-tasks + outputs.upToDateWhen { false } + 必须有一条真执行行。
  rm -f "$runner_json"        # 上一轮的残留 JSON 会让「runner 没跑」看起来像跑过
  runner_note=""              # 只用于「contract 段无法判定」：环境不足 / 拿不到 contract 段
  baseline_note=""            # 基准段红（brief §7 第 6 条）：它由 s2p0_gate 报，不连坐判据 2–8
  task_line=""
  if [ ! -x ./gradlew ] || ! command -v timeout > /dev/null 2>&1; then
    runner_note="缺 ./gradlew 或 timeout：不许无上限地跑 gradle，判据 2–8 一律记红"
  else
    timeout "$ENGINE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :core:runGoldenRunner \
      --args="--fixtures tests/fixtures --golden tests/golden --json $runner_json" > "$runner_log" 2>&1
    runner_rc=$?
    task_line=$(grep -E '^> Task :core:runGoldenRunner( |$)' "$runner_log" 2> /dev/null | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    if [ "$runner_rc" -ne 0 ]; then
      # 基准红（19 条里任何一条死）⇒ exit 1；JSON 已在 exitProcess(1) 之前写完 ⇒ 不连坐判据 2–8
      baseline_note=":core:runGoldenRunner exit $runner_rc（基准段/编译段红）：$(tail -c 240 "$runner_log" | tr '\n' ' ')"
    elif [ -z "$task_line" ]; then
      baseline_note=":core:runGoldenRunner 没有一条非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED/FAILED 的执行行（§9.y 的缓存假绿）"
    fi
  fi

  # ---- 2..8) 七条契约字面量（brief §6 #2–#8）：一次 python 段产七条，guard_segment 兜底
  # 契约段自己判定（brief §7 第 6 条）：runner 退出码非 0 时照旧比对 contractExpectations 的值。
  python3 - "$runner_json" "$runner_note" "$task_line" "$baseline_note" <<'PY' >> "$checks_file"
import json, sys

runner_json, runner_note, task_line, baseline_note = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

CHECKS = ["api_failure_codes", "one_to_one_policy_split", "input_validation",
          "resolve_source_rect_literals", "printer_max_literals",
          "equivalent_font_size_literals", "custom_paper_literals"]
MM = 72.0 / 25.4                      # layout-spec §0.1（与 core 的 MM 同式）
T9, T12 = 1e-9, 1e-12                 # brief §6.1/§6.4 与 §6.3 的档
INSET = 1.0 * MM                      # §6.1 的 inset = 1mm
A4_MEDIA = [0.0, 0.0, 595.276, 841.890]      # §0.1 的 a4（写死，不从产物反查）


CAVEAT = ""          # 基准段红的说明：读到了 contract 段但 runner 退出码非 0 时贴到每条 detail 尾


def out(name, ok, detail):
    print(json.dumps({"name": name, "ok": bool(ok), "detail": detail + CAVEAT}, ensure_ascii=False))


def close(a, b, tol):
    return isinstance(a, (int, float)) and isinstance(b, (int, float)) and abs(a - b) <= tol


def list_close(got, want, tol):
    return isinstance(got, list) and len(got) == len(want) and all(close(g, w, tol) for g, w in zip(got, want))


evidence = f"实测值来自 :core:runGoldenRunner（执行行：{task_line or '无'}）"

try:
    doc = json.load(open(runner_json, encoding="utf-8"))
except Exception:
    doc = None
CE = doc.get("contractExpectations") if isinstance(doc, dict) else None
if not isinstance(CE, dict):
    why = (runner_note
           or (f"{baseline_note}；且 {runner_json} 里没有可解析的 contractExpectations 段（runner 没跑到写 JSON，或编译段就红了）"
               if baseline_note else f"读不到 {runner_json} 里的 contractExpectations 对象（runner 没产出这一键？）"))
    for name in CHECKS:
        out(name, False, f"无法判定：{why} → 这一条不许记绿（workflow.md §9.t）")
    raise SystemExit

# contract 段拿到了：runner 退出码非 0 也只说明 **基准段** 红（那条记在判据 1 s2p0_gate）。
# 这七条照契约值判定，绿/红都贴上这一句，读者能分清「契约自己红」与「基准红」。
if baseline_note:
    CAVEAT = (f"（基准红：{baseline_note}；这一条的红/绿只按 contract 段的值判定，基准那条记在 s2p0_gate）")


def by_id(key):
    v = CE.get(key)
    if not isinstance(v, list):
        return None
    return {r.get("id"): r for r in v if isinstance(r, dict)}


# ---- #2 api_failure_codes：§7.2 闭集的五个可达性（输入尺寸全合法 ⇒ 红只能来自 code/异常类/cause）
# 第 5 格是 review r2 第 3 条：marginMm=200 + 1:1 + THROW 的失败来自**推导校验**（格尺寸 ≤ 0），
# 不是「1:1 真塞不下」⇒ code 必须仍是 no-layout，且内层异常必须留在 cause 里。
want_codes = [("unknown-paper", "LayoutFailure", "unknown-paper"),
              ("empty-pages", "LayoutFailure", "no-layout"),
              ("margin-200mm", "LayoutFailure", "no-layout"),
              ("one-to-one-throw", "LayoutFailure", "one-to-one-does-not-fit"),
              ("margin-200mm-one-to-one-throw", "LayoutFailure", "no-layout")]
# THROW 的两格必须带 cause（内层 LayoutFailure 的 code 可见）：「保留了 cause」不能只是注释。
THROW_CELLS = {"one-to-one-throw", "margin-200mm-one-to-one-throw"}
rows = by_id("apiFailureCodes")
bad = []
got_desc = []
if rows is None:
    bad.append("runner 没产出 apiFailureCodes 数组")
else:
    for cid, exc, code in want_codes:
        r = rows.get(cid)
        if r is None:
            bad.append(f"缺格 {cid}")
            continue
        if not r.get("threw"):
            bad.append(f"{cid}：没抛错（期望 {code}）")
            continue
        if r.get("exception") != exc:
            bad.append(f"{cid}：异常类 {r.get('exception')!r} ≠ {exc}")
        if r.get("code") != code:
            bad.append(f"{cid}：code {r.get('code')!r} ≠ {code}")
        if cid in THROW_CELLS:
            if r.get("causeClass") != "LayoutFailure":
                bad.append(f"{cid}：cause 里没有内层 LayoutFailure（causeClass={r.get('causeClass')!r}）——吞码时连内层异常一起丢了")
            if code == "no-layout" and r.get("causeCode") != "no-layout":
                bad.append(f"{cid}：结构性 no-layout 的 cause.code 必须是 no-layout（实到 {r.get('causeCode')!r}）")
        got_desc.append(f"{cid}→{r.get('code')}(cause={r.get('causeCode') or '无'})")
out("api_failure_codes", not bad,
    (f"五个 code 各自可达：{' '.join(got_desc)}（闭集只有 no-layout / unknown-paper / one-to-one-does-not-fit；"
     f"THROW 只许在「1:1 真塞不下」时用 one-to-one-does-not-fit，推导校验的 no-layout 不许被吞；{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #3 one_to_one_policy_split：同一份输入的两条策略必须分叉（WARN = §7.1/§9.5，THROW = §7.1 的 CLI 语义）
want_input = {"paper": "a4", "up": 4, "oneToOne": True, "order": "across", "orientation": "auto",
              "rotate": "none", "allowUpscale": False, "marginMm": 4.0, "gutterMm": 0.0,
              "srcPages": "1x595.276x841.89"}
rows = CE.get("oneToOnePolicySplit")
bad = []
parts = []
if not isinstance(rows, list) or len(rows) != 2:
    bad.append(f"oneToOnePolicySplit 不是两格（实到 {rows if not isinstance(rows, list) else len(rows)}）")
else:
    byp = {r.get("policy"): r for r in rows if isinstance(r, dict)}
    if sorted(byp) != ["throw", "warn"]:
        bad.append(f"策略格不齐：{sorted(byp)}")
    inputs = [byp.get(p, {}).get("input") for p in ("warn", "throw")]
    if inputs[0] != want_input or inputs[1] != want_input:
        bad.append(f"两格必须用同一份输入且等于契约输入：{inputs} ≠ {want_input}")
    w = byp.get("warn") or {}
    if w.get("threw") or w.get("planProduced") is not True:
        bad.append(f"WARN 必须产出 Plan（实到 threw={w.get('threw')}、planProduced={w.get('planProduced')}）")
    if w.get("warningsSize") != 1:
        bad.append(f"WARN 的 warnings.size 必须 == 1（实到 {w.get('warningsSize')}）")
    if w.get("warningCodes") != ["one-to-one-does-not-fit"]:
        bad.append(f"WARN 的 warning code 必须是 ['one-to-one-does-not-fit']（实到 {w.get('warningCodes')}）")
    scales = w.get("scales")
    if not (isinstance(scales, list) and scales and max(scales) == 1.0 and min(scales) == 1.0):
        bad.append(f"WARN 的 scale 必须 max==1.0 且 min==1.0（不许静默缩放，实到 {scales}）")
    parts.append(f"WARN→warnings={w.get('warningsSize')}、scale={scales}")
    t = byp.get("throw") or {}
    if not t.get("threw") or t.get("planProduced") is not False:
        bad.append(f"THROW 必须不产出 Plan（实到 threw={t.get('threw')}、planProduced={t.get('planProduced')}）")
    if t.get("exception") != "LayoutFailure" or t.get("code") != "one-to-one-does-not-fit":
        bad.append(f"THROW 必须抛 LayoutFailure(one-to-one-does-not-fit)（实到 {t.get('exception')}/{t.get('code')}）")
    parts.append(f"THROW→{t.get('code')}")
out("one_to_one_policy_split", not bad,
    (f"同一输入（{want_input['paper']}/up={want_input['up']}/oneToOne）两条路径分叉：{'；'.join(parts)}（{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #4 input_validation：四格全部 IllegalArgumentException，且必须点名是哪一句 require 炸的
want_iv = [("widthPt=0", "widthPt 必须是有限正数"),
           ("rotate=45", "rotate 必须取"),
           ("up=0", "up 必须 ≥ 1"),
           ("marginMm=-1", "marginMm 必须是有限且 ≥ 0")]
rows = by_id("inputValidation")
bad = []
parts = []
if rows is None:
    bad.append("runner 没产出 inputValidation 数组")
else:
    for cid, prefix in want_iv:
        r = rows.get(cid)
        if r is None:
            bad.append(f"缺格 {cid}")
            continue
        if not r.get("threw"):
            bad.append(f"{cid}：没抛错（期望 IllegalArgumentException）")
            continue
        if r.get("exception") != "IllegalArgumentException":
            bad.append(f"{cid}：异常类 {r.get('exception')!r} ≠ IllegalArgumentException（brief §7 第 2 条：不许降级成 LayoutFailure/warning）")
        msg = r.get("message") or ""
        if not msg.startswith(prefix):
            bad.append(f"{cid}：message {msg!r} 不是「{prefix}…」开头的 require 文案（偶发 IAE 不算证明）")
        parts.append(f"{cid}→IAE")
out("input_validation", not bad,
    (f"四格全部 IllegalArgumentException，且 message 逐格对上 require 文案：{' '.join(parts)}（{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #5 resolve_source_rect_literals：期望值按 nup.py:157-163 的公式手算（ink 用 (x0,y0,x1,y1) 形状）
def want_rect(x0, y0, x1, y1):
    return [x0 - INSET, y0 - INSET, (x1 - x0) + 2 * INSET, (y1 - y0) + 2 * INSET]


want_sr = [("R1", A4_MEDIA, [10.0, 20.0, 110.0, 120.0], want_rect(10.0, 20.0, 110.0, 120.0)),
           ("R2", A4_MEDIA, None, A4_MEDIA),
           ("R3", A4_MEDIA, [10.0, 20.0, 10.0, 120.0], None),      # 退化：x1 == x0
           ("R4", A4_MEDIA, [1000.0, 1000.0, 1100.0, 1100.0], None),
           ("R5", [0.0, 0.0, 595.0, 841.0], [-1.0, 10.0, 100.0, 100.0], want_rect(-1.0, 10.0, 100.0, 100.0)),
           ("R6", [0.0, 0.0, 595.0, 841.0], [-3.0, 10.0, 100.0, 100.0], None)]
rows = by_id("sourceRect")
bad = []
parts = []
if rows is None:
    bad.append("runner 没产出 sourceRect 数组")
else:
    for cid, media, ink, want in want_sr:
        r = rows.get(cid)
        if r is None:
            bad.append(f"缺格 {cid}")
            continue
        if not list_close(r.get("media"), media, T9):
            bad.append(f"{cid}：media {r.get('media')} ≠ {media}")
        if not (ink is None and r.get("ink") is None or list_close(r.get("ink"), ink, T9)):
            bad.append(f"{cid}：ink {r.get('ink')} ≠ {ink}")
        if not close(r.get("insetPt"), INSET, T9):
            bad.append(f"{cid}：insetPt {r.get('insetPt')} ≠ 1mm={INSET}")
        got = r.get("rect")
        if want is None:
            if got is not None:
                bad.append(f"{cid}：期望 null（退回 MediaBox），实到 {got}")
        elif not list_close(got, want, T9):
            bad.append(f"{cid}：rect {got} ≠ {want}")
        parts.append(f"{cid}→{got if got is None else 'rect'}")
out("resolve_source_rect_literals", not bad,
    (f"六格逐字对上 nup.py 的公式/±2pt 越界保护（档 {T9}）：{' '.join(parts)}（R3 退化、R4 页外、R6 超 3pt 必须 null；{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #6 printer_max_literals（§0.1 的 PRINTER_MAX：方向无关、闭区间）
want_pm = [("P1", 595.276, 841.890, True), ("P2", 841.890, 595.276, True),
           ("P3", 216.0 * MM, 355.6 * MM, True), ("P4", 250.0 * MM, 250.0 * MM, False),
           ("P5", 300.0 * MM, 370.0 * MM, False)]
rows = by_id("printerMax")
bad = []
parts = []
if rows is None:
    bad.append("runner 没产出 printerMax 数组")
else:
    for cid, w, h, want in want_pm:
        r = rows.get(cid)
        if r is None:
            bad.append(f"缺格 {cid}")
            continue
        if not close(r.get("widthPt"), w, T9) or not close(r.get("heightPt"), h, T9):
            bad.append(f"{cid}：输入回显 ({r.get('widthPt')}, {r.get('heightPt')}) ≠ ({w}, {h})")
        if r.get("ok") is not want:
            bad.append(f"{cid}：checkPrinterMax 实到 {r.get('ok')}，期望 {want}")
        parts.append(f"{cid}={r.get('ok')}")
out("printer_max_literals", not bad,
    (f"五格全对（档 {T9}；P2 = 横向 A4 必须通过 = 方向无关的证据，P3 闭区间边界，P4 min 边 250mm>216mm，P5 长边 370mm>355.6mm）：{' '.join(parts)}（{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #7 equivalent_font_size_literals（FR-225：bodyPt × min(scale)；空版按 1.0）
want_fs = [("F1", [0.284], 24.0 * 0.284), ("F2", [1.0, 0.5], 24.0 * 0.5), ("F3", [], 24.0)]
rows = by_id("fontSize")
bad = []
parts = []
if rows is None:
    bad.append("runner 没产出 fontSize 数组")
else:
    for cid, scales, want in want_fs:
        r = rows.get(cid)
        if r is None:
            bad.append(f"缺格 {cid}")
            continue
        if not list_close(r.get("scales"), scales, T12):
            bad.append(f"{cid}：scales 回显 {r.get('scales')} ≠ {scales}")
        if not close(r.get("bodyPt"), 24.0, T12):
            bad.append(f"{cid}：bodyPt 回显 {r.get('bodyPt')} ≠ 24.0")
        if not close(r.get("fontSizePt"), want, T12):
            bad.append(f"{cid}：equivalentFontSize {r.get('fontSizePt')} ≠ {want}")
        parts.append(f"{cid}={r.get('fontSizePt')}")
out("equivalent_font_size_literals", not bad,
    (f"三格全对（档 {T12}，期望 = 表达式而非抄下来的小数）：{' '.join(parts)}（F3 空版必须 24.0 = min 按 1.0；{evidence}）"
     if not bad else "红：" + "；".join(bad)))

# ---- #8 custom_paper_literals（FR-205b：Paper.Custom(100,150) + 100×100mm 源页，up=1、margin 4mm、gutter 0）
cell_want = 100 * MM - 2 * 4 * MM
scale_want = (100 * MM - 2 * 4 * MM) / (100 * MM)
c = CE.get("customPaper")
bad = []
if not isinstance(c, dict):
    bad.append("runner 没产出 customPaper 对象")
else:
    checks8 = [("resolveWPt", c.get("resolveWPt"), 100 * MM), ("resolveHPt", c.get("resolveHPt"), 150 * MM),
               ("srcWPt", c.get("srcWPt"), 100 * MM), ("srcHPt", c.get("srcHPt"), 100 * MM),
               ("sheetWPt", c.get("sheetWPt"), 100 * MM), ("sheetHPt", c.get("sheetHPt"), 150 * MM),
               ("cellWPt", c.get("cellWPt"), cell_want), ("scale", c.get("scale"), scale_want)]
    for label, got, want in checks8:
        if not close(got, want, T9):
            bad.append(f"{label} 实到 {got}，期望 {want}")
    if c.get("landscape") is not False:
        bad.append(f"landscape 必须 false（AUTO 先纵向），实到 {c.get('landscape')}")
    z = c.get("zeroWidth")
    if not isinstance(z, dict) or not z.get("threw") or z.get("exception") != "IllegalArgumentException":
        bad.append(f"Paper.Custom(0.0, 150.0) 必须 IllegalArgumentException，实到 {z}")
    elif not (z.get("message") or "").startswith("Paper.Custom 的边长必须是有限正数"):
        bad.append(f"zeroWidth 的 message {z.get('message')!r} 不是 resolve 的 require 文案")
    if not bad:
        detail8 = (f"Custom(100,150) → sheet ({c.get('sheetWPt')}, {c.get('sheetHPt')})、cellW {c.get('cellWPt')}、"
                   f"scale {c.get('scale')}（档 {T9}，期望全是 ×MM 表达式：100·MM / 150·MM / 100·MM − 2·4·MM）；"
                   f"Custom(0,150) → IllegalArgumentException（I1 不许把自定义纸塞成 A4；{evidence}）")
    else:
        detail8 = "红：" + "；".join(bad)
out("custom_paper_literals", not bad, detail8)
PY
  guard_segment $? "api_failure_codes one_to_one_policy_split input_validation resolve_source_rect_literals printer_max_literals equivalent_font_size_literals custom_paper_literals" "S2-P1a §2–§8 契约字面量块（七条）"

  # ---- 9) gate_source_set（brief §6 #9）：harness 不在 main、main 里没有 fun main(
  python3 - <<'PY' >> "$checks_file"
import json, os, subprocess

MAIN_DIR = "core/src/main/kotlin"
TEST_DIR = "core/src/test/kotlin/com/networkprint/core"
want_main = {"LayoutModel.kt", "LayoutEngine.kt"}
want_test = {"GoldenRunner.kt", "Json.kt"}


def tracked(dir_):
    out = subprocess.run(["git", "ls-files", dir_], capture_output=True, text=True).stdout.split()
    return {p for p in out if p.endswith(".kt")}


def on_disk(dir_):
    found = set()
    for dp, _d, fs in os.walk(dir_):
        for f in fs:
            if f.endswith(".kt"):
                found.add(os.path.normpath(os.path.join(dp, f)))
    return found


def names(paths):
    # 比的是**文件名集合**（包目录只有一层，但判据不应该把包路径拼进期望值）
    return sorted(os.path.basename(p) for p in paths)


# 两把锁一起看：**入库集合（git ls-files）+ 工作树集合**。只读 git ls-files 的话，`cp` 进来的未跟踪 harness
# （brief §8 注入 ⑥；§9.x 不许用 git checkout 还原，所以工作树副本是真存在的）会被 gradle 编译进 main 却不被这里看见。
main_paths = tracked(MAIN_DIR) | on_disk(MAIN_DIR)
main_files = sorted(main_paths)
main_all = names(main_paths)
untracked_main = sorted(p for p in main_paths if p not in tracked(MAIN_DIR))
problems = []
if main_all != sorted(want_main):
    problems.append(f"main 的 .kt = {main_all}（期望恰好 {sorted(want_main)}；{main_files}）")
if untracked_main:
    problems.append(f"main 里有未跟踪的 .kt：{untracked_main}（gradle 会编译它们，等于 harness 又回了 main）")
main_fn_hits = []
for path in main_files:
    try:
        if "fun main(" in open(path, encoding="utf-8").read():
            main_fn_hits.append(os.path.basename(path))
    except OSError as e:
        problems.append(f"{path} 读不了：{e} → 无法断言 main 里没有 fun main(")
if main_fn_hits:
    problems.append(f"main 里出现 fun main(：{main_fn_hits}（A-8 把入口搬去 test，core_purity 才能断言 main 零 I/O）")
test_paths = tracked(TEST_DIR) | on_disk(TEST_DIR)
test_all = names(test_paths)
for name in want_test:
    if name not in test_all:
        problems.append(f"{name} 不在 {TEST_DIR}（实到 {test_all}）")
still_in_main = sorted(n for n in want_test if n in main_all)
if still_in_main:
    problems.append(f"harness 还在 main 里：{still_in_main}")
print(json.dumps({"name": "gate_source_set", "ok": not problems,
                  "detail": (f"main 的 .kt 恰好 {main_all}（入库 == 工作树，{main_files}）；{TEST_DIR} 里读到 {test_all}；main 零 fun main(" if not problems
                             else "红：" + "；".join(problems))}, ensure_ascii=False))
PY
  guard_segment $? "gate_source_set" "S2-P1a §9 源集位置块"

  # ---- 10) internal_decl_check（brief §6 #10）：**只是文本声明检查**，编译级证明在 S2-P1b（:cli 真调用时）
  python3 - <<'PY' >> "$checks_file"
import json, re

FILES = ["core/src/main/kotlin/com/networkprint/core/LayoutEngine.kt",
         "core/src/main/kotlin/com/networkprint/core/LayoutModel.kt"]
MUST_INTERNAL = ["solveSheet", "solveSheetForOneToOneGolden", "planGroups", "cellsFor",
                 "physicalSlot", "gridPositions", "cellBox", "r6"]
MUST_PUBLIC = ["plan", "layoutOptions", "paperSizes", "placeMatrix", "transformedBBox"]


def decls(name):
    # 只认声明行（`fun name(` / `val name =`），不认调用点
    pat = re.compile(r"^\s*(?P<mod>internal|private|protected|public)?\s*(fun|val)\s+" + re.escape(name) + r"\s*[<(=]", re.M)
    hits = []
    for path in FILES:
        for m in pat.finditer(open(path, encoding="utf-8").read()):
            hits.append((path.split("/")[-1], m.group("mod")))
    return hits


missing_internal, absent = [], []
for name in MUST_INTERNAL:
    hits = decls(name)
    if not hits:
        absent.append(name)
    elif any(mod != "internal" for _f, mod in hits):
        missing_internal.append(f"{name}({[m or '默认 public' for _f, m in hits]})")
too_internal = []
for name in MUST_PUBLIC:
    for f, mod in decls(name):
        # brief §6 #10（review r2 第 1 条）：入口要的是「不带任何修饰符」——
        # 旧写法只挡 internal，`private fun plan(` / `protected fun plan(` 不红（判据可绕过）。
        if mod:
            too_internal.append(f"{f}:{name}(带 {mod})")
ok = not (absent or missing_internal or too_internal)
if ok:
    detail = (f"声明检查（**只是文本声明**：编译级证明在 S2-P1b，:cli 真调用时）：{len(MUST_INTERNAL)} 个名字全带 internal、"
              f"{len(MUST_PUBLIC)} 个入口都不带任何修饰符（private/protected/internal/public 都算红；r6 只降不改名，brief §7 第 4 条）；"
              "今天 :cli 无源码，这一条不证明可见性")
else:
    detail = (f"声明检查红：缺声明 {absent}；没带 internal {missing_internal}；入口带了修饰符 {too_internal}"
              "（注意：这一条只是文本声明检查，编译级证明在 S2-P1b）")
print(json.dumps({"name": "internal_decl_check", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "internal_decl_check" "S2-P1a §10 internal 声明块"

  # ---- 11) core_main_purity_io（brief §6 #11，fix r1 §B-1；fix r3 补 review r2 第 2 条的绕过口）：main 零 I/O。
  # 为什么不能拿 S2-P0 的 core_purity 顶：它的 import 白名单是 `^import (java\.|…)`，`java.io.File` 正好在名单里，
  # banned 列表里没有任何一个字面量能匹文件 I/O（fix r1 §B-1 实测）。brief §7 第 7 条：core_purity 不改，新锁在本分支。
  python3 - <<'PY' >> "$checks_file"
import json, os, re, subprocess

MAIN_DIR = "core/src/main/kotlin"
BANNED_IMPORTS = ["java.io.", "java.nio."]
# ② 全限定用法（review r2 第 2 条）：`java.io.FileInputStream("p")` / `java.nio.file.Files.write(...)`
# 不带任何 import，也能飞过旧的「只看 import」扫描。
BANNED_QUALIFIED = [r"java\.io\.", r"java\.nio\."]
QUALIFIED_LABEL = "java.io./java.nio."          # detail 里给人看的写法（上面两个是真正的正则）
# ③ 字面量 + ④ stdout/stderr（brief §6 #11 的四类清单）
BANNED_TOKENS = ["File(", "readText(", "writeText(", "ProcessBuilder", "Runtime.getRuntime",
                 "System.out", "System.err", "println("]


def tracked(dir_):
    out = subprocess.run(["git", "ls-files", dir_], capture_output=True, text=True).stdout.split()
    return {p for p in out if p.endswith(".kt")}


def on_disk(dir_):
    found = set()
    for dp, _d, fs in os.walk(dir_):
        for f in fs:
            if f.endswith(".kt"):
                found.add(os.path.normpath(os.path.join(dp, f)))
    return found


# 两把锁（同 gate_source_set / §9.x）：`cp` 进来的未跟踪 harness 也会被 gradle 编译进 main，只看 ls-files 会漏。
paths = sorted(tracked(MAIN_DIR) | on_disk(MAIN_DIR))
scanned, all_imports, hits, unreadable = [], [], [], []
for path in paths:
    try:
        src = open(path, encoding="utf-8").read()
    except OSError as e:
        unreadable.append(f"{path} 读不了：{e} → 无法断言 main 零 I/O")
        continue
    imports = re.findall(r"^\s*import\s+([^\s]+)", src, re.M)
    short = os.path.basename(path)
    scanned.append(f"{short} import={sorted(imports)}")
    all_imports += imports
    for tok in BANNED_TOKENS:
        if tok in src:
            hits.append(f"{short} 出现 {tok}")
    for bad in BANNED_IMPORTS:
        hits += [f"{short} import {imp}" for imp in imports if imp.startswith(bad)]
    # 全量扫每一行（import 行已在 ① 里进过，不报两次）
    for lineno, line in enumerate(src.splitlines(), 1):
        if line.strip().startswith("import"):
            continue
        for pat in BANNED_QUALIFIED:
            m = re.search(pat, line)
            if m:
                hits.append(f"{short}:{lineno} 全限定用法 {m.group(0)}（无 import 也算）")
problems = hits + unreadable
detail = (f"按 §6 清单扫 main：{len(scanned)} 个 .kt（{scanned}）四类全零命中——① banned import {BANNED_IMPORTS}；"
          f"② 全限定 {QUALIFIED_LABEL}；③④ 字面量 {BANNED_TOKENS}。import 总清单 {sorted(set(all_imports))}。"
          f"措辞按清单说：这一条只断言「按 §6 清单零命中」，不主张穷尽证明 main 零 I/O（S2-P1a 的锁，S2-P0 的 core_purity 一字未改）"
          if not problems else
          f"红：{problems}（按 §6 清单扫的 main 源文件：{[os.path.basename(p) for p in paths]}；档：字面量存在性，不是数值）")
print(json.dumps({"name": "core_main_purity_io", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "core_main_purity_io" "S2-P1a §11 main 零 I/O 块"

  # ---- 12) gate_contract（brief §6 末行 + workflow.md §9.t）：11 条名字集合相等、无重名、detail 均 ≥8 字
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S2P1A = {
    "s2p0_gate", "api_failure_codes", "one_to_one_policy_split", "input_validation",
    "resolve_source_rect_literals", "printer_max_literals", "equivalent_font_size_literals",
    "custom_paper_literals", "gate_source_set", "internal_decl_check", "core_main_purity_io",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S2P1A) - set(names))
extra = sorted(set(names) - set(EXPECTED_S2P1A))
dupes = sorted({n for n in names if names.count(n) > 1})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S2P1A)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）→ 没有判据被静默丢弃/改名/空转")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S2P1A)} 条，实到 {len(names)} 条。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S2-P1a §11 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S2-P1b 分支（docs/briefs/S2-P1b.md §6）
# 12 条判据（名字进 EXPECTED_S2P1B，gate_contract 比对发射集合；brief §7 H9：条数 = add_check 实到数）：
#   1 s2p1a_gate  2 gradle_skeleton  3 pdfbox_module  4 cli_visibility_compile  5 plan_json_parity
#   6 cli_pdf_output  7 pages_reverse_consumed  8 rotate_normalize  9 cli_exit_codes
#   10 internal_decl_check  11 core_main_purity_io  12 gate_contract
# 本分支**零调用 add_skipped**（brief §7 H11）：缺 java / 缺 nupcli / 缺 pypdf 一律记红——旧分支里
# 「skipped 不算失败」是那条分支的契约，不适用于这里（workflow.md §9.y：环境不足不能被记成绿）。
# S1-P0 / S2-P0 / S2-P1a 三条分支一个字不动（brief §4）。本分支的 10/11 是 brief §2 B-4 要修的
# **新实现**（同名不同实现：补绕过口 / 补 print(），不是回头改 S2-P1a 分支里的同名判据。
if [ "$sprint" = "S2-P1b" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-300}     # 子 gate / gradle 单次调用的上限
  GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-600}
  nupcli_bin=cli/build/install/nupcli/bin/nupcli
  par_dir=tmp/S2-P1b.parity                 # 对拍产物（tmp/ 不入库）
  inj_dir=tmp/S2-P1b.inj                    # 注入格的红集合原文（brief §6.2）
  s2p1a_log=tmp/S2-P1b.s2p1a.gate.out
  gradle_log=tmp/S2-P1b.gradle.log
  gen_log=tmp/S2-P1b.gen.log
  probe_file=cli/src/main/kotlin/com/networkprint/cli/InternalProbe.kt
  launcher_manifest=tmp/S2-P1b.launcher.json   # 判据 2 写、判据 5–9 读（F1：产物新鲜度闸门）
  mkdir -p "$par_dir" "$inj_dir"
  # F1（review.0 P1 第 1 条）：闸门依据必须是**本轮**的。上一轮留下的 manifest 会给旧 launcher 背书，
  # 于是「:core 编译失败 → 没重装 → 判据 5–9 拿旧产物比新源码」这一条路径没人守。先删，只有判据 2 成功才写。
  rm -f "$launcher_manifest"

  # ---- 0) 样本现生成（brief §5「不许拿 tmp/ 的历史 PDF 当输入」）
  # tmp/rot90.pdf 不是 tools/samples/build.sh 的产物（layout-spec §0.7：由 gen_golden.sh 现生成），
  # 所以这里用 gen_golden.sh 的隔离目录模式（GOLDEN_DIR=tmp/…，同 S2-P0 分支的写法）：
  # 样本 + rot90 + manifest 一次生成齐，tests/golden 一个字节都不动。
  GOLDEN_DIR=tmp/golden.s2p1b timeout "$ENGINE_TIMEOUT" bash tools/gen_golden.sh > "$gen_log" 2>&1
  gen_rc=$?

  # ---- 1) s2p1a_gate（brief §6 #1）：子进程跑上游 gate，12 条全绿；红只记在本条 detail
  if ! command -v timeout > /dev/null 2>&1 || [ ! -x tools/verify.sh ]; then
    add_check "s2p1a_gate" "false" "缺 timeout 或 tools/verify.sh 不可执行：继承的 12 条判据无法判定（不许记绿，本分支也不记 skipped）"
  else
    timeout "$ENGINE_TIMEOUT" tools/verify.sh S2-P1a > "$s2p1a_log" 2>&1
    s2p1a_rc=$?
    python3 - "$s2p1a_rc" "$s2p1a_log" "$gen_rc" "$gen_log" <<'PY' >> "$checks_file"
import json, sys

rc_raw, log_path, gen_rc_raw, gen_log = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw
gen_rc = int(gen_rc_raw)


def tail(path, n):
    try:
        return open(path, encoding="utf-8", errors="replace").read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了 {path}：{e}）"


doc = None
for line in reversed([l for l in open(log_path, encoding="utf-8").read().splitlines() if l.strip()]):
    if line.lstrip().startswith("{"):
        doc = json.loads(line)
        break
gen_note = "" if gen_rc == 0 else f"（前置样本生成失败：tools/gen_golden.sh exit {gen_rc}，日志尾 {tail(gen_log, 200)}）"
if doc is None:
    print(json.dumps({"name": "s2p1a_gate", "ok": False,
                      "detail": f"子进程 tools/verify.sh S2-P1a（exit {rc}）的 stdout 里没有末行 JSON：继承的判据无法判定{gen_note}；日志尾：{tail(log_path, 300)}"},
                     ensure_ascii=False))
    raise SystemExit
checks = doc.get("checks") or []
red = [c.get("name") for c in checks if not c.get("ok")]
skipped = [c.get("name") for c in checks if c.get("ok_skipped")]
ok = rc == 0 and doc.get("passed") is True and not red and not skipped
detail = (f"子进程 tools/verify.sh S2-P1a：{len(checks) - len(red)}/{len(checks)} 绿（passed={doc.get('passed')}、exit {rc}、skipped {len(skipped)} 条），"
          f"判据未复制、上游一行未改{gen_note}" if ok else
          f"子进程 tools/verify.sh S2-P1a 红：exit {rc}、passed={doc.get('passed')}、{len(checks)} 条里红 {len(red)} 条{gen_note}；"
          f"红名单 {red}（原文取自子进程末行 JSON 的 checks[].name）；日志尾：{tail(log_path, 200)}")
print(json.dumps({"name": "s2p1a_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "s2p1a_gate" "S2-P1b §1 S2-P1a gate 继承块"
  fi

  # ---- 2) gradle_skeleton（brief §6 #2）
  # 「沿用 S2 口径」在脚本里只有一份可抄的实现：gradle_skeleton 只存在于 S1-P0 的 fall-through 分支
  # （S2-P0 / S2-P1a 分支都不跑它；recon dod_gap #1）。所以这里照抄它的**防假绿骨架**
  # （wrapper 优先 → 单条命令包 timeout → --console=plain 不静默 → --rerun-tasks → 读日志里的 task 执行行），
  # 再加本分支的新要求：`:cli:compileKotlin` 与 `:pdfbox:compileKotlin` 必须**真执行**（行内不许有 NO-SOURCE）。
  # 不含 :core:test：S2 的语义门禁是 :core:runGoldenRunner（brief §8 Q3），把 JUnit artifact 可达性拉进
  # 「模块骨架」这条只会让它测到别的东西，而本分支不许用 skipped 兜底。
  if ! command -v java > /dev/null 2>&1; then
    add_check "gradle_skeleton" "false" "no JDK（java 不在 PATH）：本分支不许记 skipped（brief §7 H11），判据直接红"
  elif ! command -v timeout > /dev/null 2>&1; then
    add_check "gradle_skeleton" "false" "没有 timeout 命令，不允许无上限地跑 gradle"
  elif [ ! -x ./gradlew ]; then
    add_check "gradle_skeleton" "false" "缺 ./gradlew：本分支不许退回系统 gradle（wrapper 是 implementation-plan §1.1 的选型）"
  else
    gradle_tasks=":core:compileKotlin :pdfbox:compileKotlin :cli:compileKotlin :cli:installDist"
    started=$SECONDS
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks $gradle_tasks > "$gradle_log" 2>&1
    rc=$?
    spent=$((SECONDS - started))
    all_task_lines=$(grep -E '^> Task ' "$gradle_log" 2> /dev/null | tr '\n' ' ' || true)
    exec_lines=$(grep -E '^> Task ' "$gradle_log" 2> /dev/null \
      | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' || true)
    core_line=$(printf '%s\n' "$exec_lines" | grep -E '^> Task :core:compileKotlin( |$)' | head -1)
    pdfbox_line=$(printf '%s\n' "$exec_lines" | grep -E '^> Task :pdfbox:compileKotlin( |$)' | head -1)
    cli_line=$(printf '%s\n' "$exec_lines" | grep -E '^> Task :cli:compileKotlin( |$)' | head -1)
    cli_any=$(printf '%s\n' "$all_task_lines" | tr ' ' '\n' | grep -E '^:cli:compileKotlin' | head -1)
    pdfbox_any=$(printf '%s\n' "$all_task_lines" | tr ' ' '\n' | grep -E '^:pdfbox:compileKotlin' | head -1)
    if [ "$rc" -ne 0 ]; then
      add_check "gradle_skeleton" "false" "./gradlew --rerun-tasks $gradle_tasks 失败（exit $rc，${spent}s）：$(tail -c 300 "$gradle_log" | tr '\n' ' ')"
    elif [ -z "$pdfbox_line" ] || [ -z "$cli_line" ] || [ -z "$core_line" ]; then
      add_check "gradle_skeleton" "false" \
        "exit 0 但没有三条真执行的 compileKotlin 行（§9.y 的假绿 / :cli 或 :pdfbox 没有源码）：要求非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED；实到 core=[${core_line}] pdfbox=[${pdfbox_line:-${pdfbox_any:-无}}] cli=[${cli_line:-${cli_any:-无}}]；日志全部 task 行 [${all_task_lines}]"
    elif [ ! -x "$nupcli_bin" ]; then
      add_check "gradle_skeleton" "false" ":cli:installDist 退出 0 但没有 $nupcli_bin（brief §1 的可演示入口不成立）；日志全部 task 行 [${all_task_lines}]"
    else
      # F1（review.0 P1 第 1 条）：installDist 成功后把「产物的新鲜度」写成可机械断言的契约。
      # max_src_mtime = core+pdfbox+cli 三个模块全部 .kt 的最新 mtime：那是「构建时看到的源码水位」，
      # 判据 5–9 拿它与 launcher mtime 做交叉检查（真正的判据在 launcher_gate 里现场重算，见下面）。
      launcher_note=$(python3 - "$nupcli_bin" "$launcher_manifest" <<'PY'
import hashlib, json, os, sys

bin_path, out = sys.argv[1], sys.argv[2]
MODS = ["core/src/main", "pdfbox/src/main", "cli/src/main"]
srcs = []
for d in MODS:
    for dp, _dirs, fs in os.walk(d):
        for f in fs:
            if f.endswith(".kt"):
                p = os.path.join(dp, f)
                srcs.append((int(os.path.getmtime(p)), p))
if not srcs:
    sys.stderr.write(f"{MODS} 里没有任何 .kt：max_src_mtime 无从谈起\n")
    raise SystemExit(1)
max_mtime, max_file = max(srcs)
doc = {
    "launcher": bin_path,
    "sha256": hashlib.sha256(open(bin_path, "rb").read()).hexdigest(),
    "mtime": int(os.path.getmtime(bin_path)),
    "max_src_mtime": max_mtime,
    "max_src_file": max_file,
    "src_kt_count": len(srcs),
    "built_from": ["core", "pdfbox", "cli"],
}
with open(out, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, ensure_ascii=False, indent=2)
print(f"新鲜度契约 {out}：sha256={doc['sha256'][:16]}… mtime={doc['mtime']} max_src_mtime={doc['max_src_mtime']}（{doc['max_src_file']}）built_from={','.join(doc['built_from'])}（{doc['src_kt_count']} 个 .kt）")
PY
)
      manifest_rc=$?
      if [ "$manifest_rc" -ne 0 ] || [ ! -s "$launcher_manifest" ]; then
        add_check "gradle_skeleton" "false" \
          ":cli:installDist 退出 0 但写不出 $launcher_manifest（exit $manifest_rc）：判据 5–9 的 launcher 新鲜度闸门没有本轮依据（F1），本分支不许记绿：$(tail -c 200 "$gradle_log" | tr '\n' ' ')"
      else
        add_check "gradle_skeleton" "true" \
          "真跑证据（三行原文）：\"$core_line\" / \"$pdfbox_line\" / \"$cli_line\"（无 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED；--console=plain + --rerun-tasks）；:cli:installDist 产出 $nupcli_bin；$launcher_note；判据 5–9 开头都重读这份 manifest 复算 sha256，并把新鲜度现场重算（三模块 .kt 最新 mtime vs launcher mtime）（F1）；wrapper 优先、单条命令包 timeout ${GRADLE_TIMEOUT}s，rc=0，${spent}s；不含 :core:test（S2 的门禁是 runGoldenRunner，brief §8 Q3）；日志 $gradle_log"
      fi
    fi
  fi

  # ---- 3) pdfbox_module（brief §6 #3）
  python3 - <<'PY' >> "$checks_file"
import json, os, re, subprocess

BUILD = "pdfbox/build.gradle.kts"
CATALOG = "gradle/libs.versions.toml"
MAIN_DIR = "pdfbox/src/main"
problems, evidence = [], []


def strip_comments(text):
    """注释里的 `java.awt` / `implementation(project(":core"))` 不是用法也不是依赖（同 S2-P0 分支
    对 nup.py 文档字符串里 ghostscript/pypdf 的口径：那是**边界声明**）。"""
    out, in_block = [], False
    for line in text.splitlines():
        s = line.strip()
        if in_block:
            if "*/" in s:
                in_block = False
            continue
        if s.startswith("/*"):
            if "*/" not in s:
                in_block = True
            continue
        if s.startswith("*") or s.startswith("//"):
            continue
        out.append(line)
    return "\n".join(out)


settings = strip_comments(open("settings.gradle.kts", encoding="utf-8").read())
if 'include(":pdfbox")' not in settings:
    problems.append("settings.gradle.kts 没有 include(\":pdfbox\")")
else:
    evidence.append('settings.gradle.kts 有 include(":pdfbox")')

if not os.path.isfile(BUILD):
    problems.append(f"{BUILD} 不存在")
    build = ""
else:
    build = strip_comments(open(BUILD, encoding="utf-8").read())
if build:
    if "implementation(project(\":core\"))" not in build:
        problems.append("pdfbox/build.gradle.kts 不依赖 :core")
    else:
        evidence.append("依赖 :core")
    if "libs.pdfbox" not in build:
        problems.append("pdfbox/build.gradle.kts 没有 implementation(libs.pdfbox)")
    else:
        evidence.append("implementation(libs.pdfbox)")
    hardcoded = re.findall(r"""["']2\.0\.[0-9]+["']""", build)
    if hardcoded:
        problems.append(f"pdfbox/build.gradle.kts 里写死了版本字面量 {hardcoded}（版本只能来自 catalog）")
    else:
        evidence.append("模块内无版本字面量")
    if "com.android.library" in build:
        problems.append("pdfbox/build.gradle.kts 用了 com.android.library（H5：:pdfbox 是 Kotlin/JVM 模块）")
    else:
        evidence.append("Kotlin/JVM（无 com.android.library）")

cat = strip_comments(open(CATALOG, encoding="utf-8").read())
m = re.search(r'^\s*pdfbox\s*=\s*"([^"]+)"', cat, re.M)
if not m:
    problems.append("gradle/libs.versions.toml 的 [versions] 里没有 pdfbox")
elif m.group(1) != "2.0.31":
    problems.append(f"catalog 的 pdfbox 版本 = {m.group(1)}，期望 2.0.31（brief §7 H10 / implementation-plan §1.2）")
else:
    evidence.append(f"catalog pdfbox={m.group(1)}")
if not re.search(r'pdfbox\s*=\s*\{\s*module\s*=\s*"org\.apache\.pdfbox:pdfbox"\s*,\s*version\.ref\s*=\s*"pdfbox"', cat):
    problems.append('catalog 的 [libraries] 里没有 pdfbox = { module = "org.apache.pdfbox:pdfbox", version.ref = "pdfbox" }')
else:
    evidence.append("[libraries] pdfbox → org.apache.pdfbox:pdfbox + version.ref")


def kt_files():
    out = []
    for dp, _d, fs in os.walk(MAIN_DIR):
        for f in fs:
            if f.endswith(".kt"):
                out.append(os.path.join(dp, f))
    return sorted(out)


files = kt_files()
if not files:
    problems.append(f"{MAIN_DIR} 里没有 .kt（模块骨架存在但没有实现）")
for path in files:
    src = strip_comments(open(path, encoding="utf-8").read())
    for pat, label in [(r"\bjava\.awt\b", "java.awt"), (r"\bjavax\.imageio\b", "javax.imageio")]:
        hits = [(lineno, line.strip()) for lineno, line in enumerate(src.splitlines(), 1) if re.search(pat, line)]
        if hits:
            problems.append(f"{path} 出现 {label}：{hits[:3]}（brief §3：:pdfbox 的 main 不许用 java.awt / javax.imageio，:app 要直接消费同一份源码）")
if files and not problems:
    evidence.append(f"{MAIN_DIR} 的 {len(files)} 个 .kt 零 java.awt / javax.imageio 命中（只扫非注释行）")
print(json.dumps({"name": "pdfbox_module", "ok": not problems,
                  "detail": ("红：" + "；".join(problems)) if problems else
                            f"模块检查通过：{'；'.join(evidence)}（文件 {files}）"
                            "——判据只断言「版本来自 catalog + 依赖形状 + 禁用 import 零命中」，不断言「选对了 2.0.x 这条线」之外的东西"},
                 ensure_ascii=False))
PY
  guard_segment $? "pdfbox_module" "S2-P1b §3 :pdfbox 模块块"

  # ---- 4) cli_visibility_compile（brief §6 #4 / H4）：编译级双向证明
  # ① `:cli` 正常编译（它真调 `plan()`）；② 临时写 InternalProbe.kt 调 `LayoutEngine.solveSheet(...)`
  #    → 必须编译失败且日志含 "cannot access"。落盘只 cp/rm（workflow.md §9.x 禁 git checkout/reset/stash）。
  pos_log=tmp/S2-P1b.cli_ok.log
  neg_log=tmp/S2-P1b.cli_probe.log
  if [ ! -x ./gradlew ] || ! command -v timeout > /dev/null 2>&1; then
    add_check "cli_visibility_compile" "false" "缺 ./gradlew 或 timeout：编译级证明无法执行（不许记绿）"
  else
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :cli:compileKotlin > "$pos_log" 2>&1
    pos_rc=$?
    pos_line=$(grep -E '^> Task :cli:compileKotlin( |$)' "$pos_log" 2> /dev/null \
      | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    cat > "$probe_file" <<'PROBE'
// S2-P1b 判据 4 的临时探针（tools/verify.sh 写入、跑完立刻 rm）：
// 唯一目的 = 让「`:core` 的 internal 跨不过模块边界」变成一条编译错误，而不是文本约定。
package com.networkprint.cli

import com.networkprint.core.LayoutEngine
import com.networkprint.core.PageOrder
import com.networkprint.core.PaperOrientation
import com.networkprint.core.SourcePage

fun internalProbe(): Any =
    LayoutEngine.solveSheet(
        listOf(SourcePage(0, 0, "probe", 595.276, 841.890, 0.0, 0.0, 0)),
        4, 595.276 to 841.890, 11.338583, 0.0, PageOrder.ACROSS, false, false, PaperOrientation.AUTO,
    )
PROBE
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :cli:compileKotlin > "$neg_log" 2>&1
    neg_rc=$?
    rm -f "$probe_file"
    probe_left=$([ -e "$probe_file" ] && echo yes || echo no)
    neg_line=$(grep -iE "cannot access" "$neg_log" 2> /dev/null | head -1)
    if [ "$pos_rc" -ne 0 ]; then
      add_check "cli_visibility_compile" "false" "① 正向半边红：`:cli` 正常编译失败（exit $pos_rc）——它调 plan() 的可见性都不成立：$(tail -c 300 "$pos_log" | tr '\n' ' ')"
    elif [ -z "$pos_line" ]; then
      add_check "cli_visibility_compile" "false" "① 正向半边红：:cli:compileKotlin 没有真执行行（NO-SOURCE/UP-TO-DATE 都不算）：日志 task 行 [$(grep -E '^> Task ' "$pos_log" | tr '\n' ' ')]"
    elif [ "$neg_rc" -eq 0 ]; then
      add_check "cli_visibility_compile" "false" "② 反向半边红：InternalProbe.kt 调 LayoutEngine.solveSheet(...) 居然**编译通过** ⇒ internal 没有守住模块边界（H4 的证明不成立）；探针已删（残留=$probe_left）"
    elif [ -z "$neg_line" ]; then
      add_check "cli_visibility_compile" "false" "② 反向半边红：探针编译失败（exit $neg_rc）但日志里没有 \"cannot access\" 类信息 ⇒ 红的原因不是可见性（写错了？入口改名了？）：$(tail -c 400 "$neg_log" | tr '\n' ' ')"
    elif [ "$probe_left" = "yes" ]; then
      add_check "cli_visibility_compile" "false" "两半边都对，但探针 $probe_file 没被删掉（工作树脏 = 后面的判据读到脏源码）"
    else
      add_check "cli_visibility_compile" "true" \
        "① 正向：$pos_line（:cli 真编译，它调 plan()）；② 反向：InternalProbe.kt 调 solveSheet → exit $neg_rc，编译器原文「$(printf '%s' "$neg_line" | tr -s ' ')」；探针已 rm（残留=no，git 未用 checkout/reset/stash）；日志 $pos_log / $neg_log"
    fi
  fi

  # ---- 判据 5–9 共用的 launcher 新鲜度闸门（review.0 P1 第 1 条 / fix r1 F1 + 宿主裁定）
  # 三条断言，命中任何一条都**记红**并写明是哪一条（不是「无法判定」、也不 continue 到后面的对拍）：
  #   ① manifest 不在（判据 2 的 :cli:installDist 没成功 ⇒ 本轮没有产物依据）；
  #   ② sha256 不匹配（当前 $nupcli_bin 不是那次 installDist 产出的那份文件）；
  #   ③ mtime < max_src_mtime：两边数字都现场重算 —— manifest 里那个 max_src_mtime 是“构建时看到的源码水位”，
  #      另加一份现场重算的 core+pdfbox+cli 全部 .kt 最新 mtime（否则判据 2 之后被改的源码看不见）。
  # 为什么要现场重算：`--rerun-tasks :cli:installDist` 每轮都会重写 launcher（实测），所以「本轮重装前被
  # touch 的源码」在闸门里看不见；只有现场重算能抦住「判据 2 绿了，然后源码又被改」这条路径。
  launcher_gate() { # stdout：空 = 绿；否则一条可直接拼进 detail 的红色原因
    if [ ! -f "$launcher_manifest" ]; then
      echo "launcher 非本轮产物：$launcher_manifest 不存在 ⇒ 判据 2 的 :cli:installDist 没成功，本轮没有记录过 launcher 的 sha256/mtime，旧 $nupcli_bin 不能当新产物用"
      return 0
    fi
    python3 - "$nupcli_bin" "$launcher_manifest" <<'PY'
import hashlib, json, os, sys, time

bin_path, manifest_path = sys.argv[1], sys.argv[2]


def stamp(t):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t))


try:
    m = json.load(open(manifest_path, encoding="utf-8"))
except Exception as e:
    print(f"launcher 非本轮产物：{manifest_path} 读不了（{e}）⇒ {bin_path} 的新鲜度没有依据")
    raise SystemExit
if not os.path.isfile(bin_path):
    print(f"launcher 非本轮产物：{bin_path} 不存在（{manifest_path} 记的是本轮 :cli:installDist 的产物，文件已经不在了）")
    raise SystemExit
sha = hashlib.sha256(open(bin_path, "rb").read()).hexdigest()
if sha != m.get("sha256"):
    print(f"launcher 非本轮产物：sha256 不匹配（当前 {bin_path} = {sha[:16]}…，判据 2 记下 = {str(m.get('sha256'))[:16]}…）⇒ 当前文件不是那次 installDist 产出的那份")
    raise SystemExit
mtime = int(os.path.getmtime(bin_path))
# 新鲜度一律**现场重算**（fix r1 裁定 2026-12-12）：manifest 只当“本轮装过”的凭据（sha256 必须对上），
# max_src_mtime 是“构建时看到的源码水位”，与现场重算互为交叉检查：任一边的水位高于 launcher mtime 都记红。
srcs = []
for d in ("core/src/main", "pdfbox/src/main", "cli/src/main"):
    for dp, _dirs, fs in os.walk(d):
        for f in fs:
            if f.endswith(".kt"):
                p = os.path.join(dp, f)
                srcs.append((int(os.path.getmtime(p)), p))
if not srcs:
    print(f"launcher 非本轮产物：core/pdfbox/cli 的 src/main 里没有任何 .kt ⇒ 无法重算 max_src_mtime（{bin_path}）")
    raise SystemExit
live_max, live_max_file = max(srcs)
rec_max = int(m.get("max_src_mtime", 0))
stamps = []
if mtime < rec_max:
    stamps.append(f"构建时水位：manifest 的 max_src_mtime={rec_max} {stamp(rec_max)}（{m.get('max_src_file')}）> launcher mtime={mtime} {stamp(mtime)}")
if mtime < live_max:
    stamps.append(f"现场重算：三模块 .kt 最新 mtime={live_max} {stamp(live_max)}（{live_max_file}）> launcher mtime={mtime} {stamp(mtime)} ⇒ 判据 2 的 :cli:installDist 之后源码又被改过")
if stamps:
    print("launcher 非本轮产物：mtime < max_src_mtime — " + "；".join(stamps)
          + f"（三模块 .kt 共 {len(srcs)} 个；本轮判据读的是旧 launcher，不得当新产物用）")
    raise SystemExit
PY
  }

  # ---- 5) plan_json_parity（brief §6 #5 + §6.1）：同一份参数跑 nupcli --plan-json 与 nup.py --golden
  lg=$(launcher_gate)
  python3 - "$par_dir" "$lg" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

par_dir = sys.argv[1]
launcher_gate_detail = sys.argv[2]
TOL = 1e-6          # brief §7 H3：对拍档（基准本身就是 r6 产物）
NUPCLI = "cli/build/install/nupcli/bin/nupcli"
if launcher_gate_detail:
    print(json.dumps({"name": "plan_json_parity", "ok": False,
                      "detail": f"红：{launcher_gate_detail}（F1 闸门：判据 2 没确认本轮产物 ⇒ 五组对拍不执行；这不是「无法判定」，是「读了旧 launcher 就对不上」的源头）"},
                     ensure_ascii=False))
    raise SystemExit

# 五组 = brief §6.1 逐字。A1 是**加法**不是替换：brief 的 C2 看点写「71.3% 量级」，
# 但那个量级属于 `--up 4 --trim`（与入库基准 G08 同参数；C2 字面参数实测 99.6%），
# 所以额外加一组 A1：与 `nup.py --golden` 的**同参数产物**比，把 scale=0.712769 / ctm e/f 钉住。
# 代码不读 tests/golden/G08.json —— G08 只是「71.3% 量级」这个锚点的参照，不是本判据的数据源。
GROUPS = [
    ("C1", ["--pages", "1-4", "--up", "4", "tmp/a4doc.pdf"], "页序 across、slot 映射"),
    ("C2", ["--pages", "1-4", "--up", "2", "--trim", "tmp/inv.pdf"], "裁白边：rect 原点偏移"),
    ("C3", ["--up", "6", "--order", "down", "tmp/slides.pdf"], "自动切横 + 多行 slot"),
    ("C4", ["--paper", "a5", "--up", "9", "--margin", "10", "--gutter", "5", "tmp/a4doc.pdf"], "非默认纸/边距/间距"),
    ("A1", ["--up", "4", "--trim", "tmp/inv.pdf"], "与 nup.py --golden 同参数产物比（裁白边 71.3% 量级；G08 只是锚点参照）"),
]
C5 = ["--one-to-one", "--up", "4", "--pages", "1-4", "tmp/a4doc.pdf"]

SHEET_F = ["sheetIndex", "widthPt", "heightPt", "cols", "rows", "up", "landscape", "cellWPt", "cellHPt", "minScale"]
RECT_F = ["x", "y", "w", "h"]
PL_F = ["slot", "docIndex", "pageIndex", "srcLabel", "srcWidthPt", "srcHeightPt", "srcOriginXpt",
        "srcOriginYpt", "pageRotate", "effWidthPt", "effHeightPt", "scale", "rotateCw", "fitsInCell"]
# brief §6 #5 列的 `colWPt` 在 G01.json / sheet_to_json() 里**不存在**（实到是 cellWPt/cellHPt）。
# 取并集 = 「G01.json 字段全集」：brief 列的字段全比，brief 没列的也全比（report §5 记这条选择）。


def cmp_scalar(path, got, want, diffs):
    if isinstance(want, bool) or isinstance(got, bool):
        if got != want:
            diffs.append((path, got, want, None))
    elif want is None:
        if got is not None:
            diffs.append((path, got, want, None))
    elif isinstance(want, (int, float)):
        if not isinstance(got, (int, float)):
            diffs.append((path, got, want, None))
        elif abs(got - want) > TOL:
            diffs.append((path, got, want, abs(got - want)))
    else:
        if got != want:
            diffs.append((path, got, want, None))


def cmp_rect(path, got, want, diffs):
    if not isinstance(got, dict):
        diffs.append((path, got, want, None))
        return
    for f in RECT_F:
        cmp_scalar(f"{path}.{f}", got.get(f), want[f], diffs)


def compare(got_doc, want_doc):
    diffs = []
    gs, ws = got_doc.get("sheets") or [], want_doc.get("sheets") or []
    if len(gs) != len(ws):
        diffs.append(("sheets.count", len(gs), len(ws), None))
    for i, wsh in enumerate(ws):
        if i >= len(gs):
            break
        gsh = gs[i]
        for f in SHEET_F:
            cmp_scalar(f"sheets[{i}].{f}", gsh.get(f), wsh[f], diffs)
        gc, wc = gsh.get("cells") or [], wsh.get("cells") or []
        if len(gc) != len(wc):
            diffs.append((f"sheets[{i}].cells.count", len(gc), len(wc), None))
        for j, wcell in enumerate(wc):
            if j < len(gc):
                cmp_rect(f"sheets[{i}].cells[{j}]", gc[j], wcell, diffs)
        gp, wp = gsh.get("placements") or [], wsh.get("placements") or []
        if len(gp) != len(wp):
            diffs.append((f"sheets[{i}].placements.count", len(gp), len(wp), None))
        for j, wpl in enumerate(wp):
            if j >= len(gp):
                break
            p = f"sheets[{i}].placements[{j}]"
            for f in PL_F:
                cmp_scalar(f"{p}.{f}", gp[j].get(f), wpl[f], diffs)
            cmp_rect(f"{p}.rect", gp[j].get("rect"), wpl["rect"], diffs)
            cmp_rect(f"{p}.cell", gp[j].get("cell"), wpl["cell"], diffs)
            gctm, wctm = gp[j].get("ctm") or [], wpl["ctm"]
            if len(gctm) != 6 or len(wctm) != 6:
                diffs.append((f"{p}.ctm.count", len(gctm), len(wctm), None))
            else:
                for k in range(6):
                    cmp_scalar(f"{p}.ctm[{k}]", gctm[k], wctm[k], diffs)
    return diffs


def run(cmd, json_out=None, golden_out=None):
    argv = list(cmd)
    if json_out:
        argv += ["--plan-json", json_out]
    if golden_out:
        argv = ["tools/nup.py", "--golden", golden_out] + argv
    p = subprocess.run(argv, capture_output=True, text=True, timeout=300)
    return p


problems, per_group, worst = [], [], (0.0, "")
if not os.path.exists(NUPCLI):
    problems.append(f"{NUPCLI} 不存在（先跑 ./gradlew :cli:installDist）→ 五组都无法判定")
else:
    for label, args, note in GROUPS:
        cli_json = f"{par_dir}/{label}.cli.json"
        py_json = f"{par_dir}/{label}.nup.json"
        for f in (cli_json, py_json):
            if os.path.exists(f):
                os.remove(f)
        a = run([NUPCLI] + list(args), json_out=cli_json)
        b = run(list(args), golden_out=py_json)
        if a.returncode != 0 or b.returncode != 0:
            problems.append(f"{label}：nupcli exit {a.returncode}（{(a.stderr or a.stdout).strip()[:120]}）/ nup.py exit {b.returncode}（{(b.stderr or b.stdout).strip()[:120]}）")
            continue
        try:
            g = json.load(open(cli_json, encoding="utf-8"))
            w = json.load(open(py_json, encoding="utf-8"))
        except Exception as e:
            problems.append(f"{label}：产物读不了（{e}）")
            continue
        diffs = compare(g, w)
        num = [d for d in diffs if d[3] is not None]
        mx = max([d[3] for d in num], default=0.0)
        if mx > worst[0]:
            worst = (mx, f"{label}:{num[0][0]}" if num else "")
        if diffs:
            problems.append(f"{label} {len(diffs)} 处不一致，前几个 {[d[0] for d in diffs][:4]}（got/want 例：{[ (d[0], d[1], d[2]) for d in diffs][:2]}）")
        per_group.append(f"{label} {len(diffs)} 差异（{note}）")

    # C5（brief §6.1 最后一行）：双方都失败 ⇒ 比 rc + code，不比内容
    a = run([NUPCLI] + C5, json_out=f"{par_dir}/C5.cli.json")
    b = run(["tools/nup.py"] + C5 + ["-o", f"{par_dir}/C5.nup.pdf"])
    a_err, b_err = (a.stderr or "").strip(), (b.stderr or "").strip()
    same_phrase = "1:1 模式下单页也放不下" in a_err and "1:1 模式下单页也放不下" in b_err
    if a.returncode != 1 or b.returncode != 1 or not same_phrase:
        problems.append(f"C5：rc=({a.returncode},{b.returncode}) 期望 (1,1)，文案一致={same_phrase}；cli stderr={a_err[:120]}；nup stderr={b_err[:120]}")
    else:
        per_group.append(f"C5 双方 rc=1 且同一句失败文案（cli「{a_err[:60]}」 ↔ nup「{b_err[:60]}」）")

ok = not problems
detail = (
    f"{len(GROUPS)} 组内容对拍逐字段一致 + 1 组失败码格（档 {TOL}，两边都是 r6 产物）：{'；'.join(per_group)}；"
    "口径：C1–C4、A1 是**内容对拍**（sheets/cells/placements/ctm 逐字段），C5 是**失败码格**——双方都 rc=1 时只比 rc 与失败文案，不比内容；"
    f"最大 |Δ| = {worst[0]:g} @ {worst[1] or '—（0 差异）'}；"
    "字段集 = brief §6 列表 ∪ G01.json 字段全集（sheets 10 项 + cells[] + placements 14 项 + rect/cell/ctm[6]；"
    "brief 写的 colWPt 在 sheet_to_json() 里不存在，实到 cellWPt/cellHPt → 按后者比，report §5 记这条）"
    if ok else "红：" + "；".join(problems) + f"；已比出的组：{'；'.join(per_group)}")
print(json.dumps({"name": "plan_json_parity", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "plan_json_parity" "S2-P1b §5 对拍块"

  # ---- 6) cli_pdf_output（brief §6 #6）：页数 = plan-json 的 sheets 数；每页 MediaBox = widthPt×heightPt（±1e-3）；
  #           每页内容流非空（≥200 B）；每个 Form XObject 无 /Matrix、/BBox = 来源页 MediaBox、form 流 ≥200 B。
  # 「每页内容流」按「这页真正被画出来的字节」算 = 页内容流 + 它引用的 Form XObject 流：PDFBox 把源页内容
  # 放进 Form XObject（brief §2 B-1 要求保矢量、不重编码），页流本身只剩 q/cm/Do/Q（C2 实测 106 B）。
  # 只比页流会让合法的 2 页版判红，所以两个数字都写进 detail，不藏。
  # F2（review.0 P1 第 2 条）：`PdfBoxImposer.normalizeForm` 的两个动作以前零覆盖 —— 删掉
  # `removeItem(COSName.MATRIX)` 后页数/MediaBox/字节/页流 cm↔ctm/plan_json_parity 全不变，gate 绿而渲染转
  # 两次（I5）。现在逐个 Form XObject 断言：① 没有 /Matrix；② /BBox == 来源页 MediaBox [x0,y0,x0+w,y0+h]
  # （x0/y0 从源页回读，不硬编码 0；来源页由 plan json 的 docIndex/pageIndex 定位）；③ form 自己的流 ≥200 B。
  # 另加两条弱一点但必要的约束：BBox 的 w/h ≥ placement 的 srcWidthPt/srcHeightPt，srcOrigin* 落在 BBox 内。
  # --trim 组的口径写进 detail：form 的 /BBox 是整页 MediaBox，trim 只进 ctm 平移与参与几何的源矩形，
  # 不裁 form 可视区（与 nup.py:424 `merge_transformed_page(..., expand=False)` 同口径）。
  lg=$(launcher_gate)
  python3 - "$par_dir" "$lg" <<'PY' >> "$checks_file"
import json, os, re, subprocess, sys

par_dir = sys.argv[1]
launcher_gate_detail = sys.argv[2]
NUPCLI = "cli/build/install/nupcli/bin/nupcli"
if launcher_gate_detail:
    print(json.dumps({"name": "cli_pdf_output", "ok": False,
                      "detail": f"红：{launcher_gate_detail}（F1 闸门：判据 2 没确认本轮产物 ⇒ 六组产物检查不执行）"},
                     ensure_ascii=False))
    raise SystemExit
GROUPS = [
    ("C1", ["--pages", "1-4", "--up", "4", "tmp/a4doc.pdf"], ["tmp/a4doc.pdf"]),
    ("C2", ["--pages", "1-4", "--up", "2", "--trim", "tmp/inv.pdf"], ["tmp/inv.pdf"]),
    ("C3", ["--up", "6", "--order", "down", "tmp/slides.pdf"], ["tmp/slides.pdf"]),
    ("C4", ["--paper", "a5", "--up", "9", "--margin", "10", "--gutter", "5", "tmp/a4doc.pdf"], ["tmp/a4doc.pdf"]),
    ("R90", ["--pages", "1-4", "--up", "4", "tmp/rot90.pdf"], ["tmp/rot90.pdf"]),
]
try:
    from pypdf import PdfReader, PdfWriter
    from pypdf.generic import ArrayObject, FloatObject, NameObject
except Exception as e:
    print(json.dumps({"name": "cli_pdf_output", "ok": False,
                      "detail": f"读不了 pypdf（{e}）：页数/MediaBox/内容流长度/Form 的 /Matrix 与 /BBox 都无法判定；本分支不许记 skipped（brief §7 H11）"},
                     ensure_ascii=False))
    raise SystemExit


def make_cropbox_sample(out_path, base="tmp/a4doc.pdf"):
    """现写一个 `CropBox ≠ MediaBox` 的样本（tmp/、不入库）：PDFBox 的 `importPageAsForm` 默认把 form 的
    /BBox 设成 **CropBox**（实测：CropBox=[40,40,555,802] 的源页会得到 /BBox=[40,40,555,802]），而
    `normalizeForm` 显式设成源页 MediaBox。四个现有样本都没有 /CropBox ⇒ 两条代码路径产出同一个 PDF、
    判据分不开（注入格 j invisible）。这一个样本把「显式设 /BBox」钉住，顺带补上 review.0 记的
    「CropBox ≠ MediaBox 这一格既无样本也无判据」缺口。→ 返回 None（成功）或错误原文。"""
    try:
        writer = PdfWriter()
        writer.append(PdfReader(base))
        for pg in writer.pages:
            pg[NameObject("/CropBox")] = ArrayObject([FloatObject(40), FloatObject(40),
                                                     FloatObject(555), FloatObject(802)])
        with open(out_path, "wb") as fh:
            writer.write(fh)
        page = PdfReader(out_path).pages[0]
        media, crop = [float(x) for x in page.mediabox], [float(x) for x in page.cropbox]
        if media == crop:
            return f"{out_path} 的 CropBox 与 MediaBox 相同（{media}）：『显式设 /BBox』与『不设』分不开"
        return None
    except Exception as e:
        return f"{type(e).__name__}: {e}"


cropbox_src = f"{par_dir}/src_cropbox.pdf"
cropbox_err = make_cropbox_sample(cropbox_src)
if cropbox_err is None:
    GROUPS.append(("CBOX", ["--pages", "1-2", "--up", "2", cropbox_src], [cropbox_src]))
    cropbox_problem = None
else:
    cropbox_problem = f"CBOX：CropBox ≠ MediaBox 的样本现生成失败（{cropbox_err}）⇒ 「源页有 /CropBox 时 form /BBox 仍必须是 MediaBox」这一格没人守（记红，不记 skipped）"


def stream_bytes(page):
    cont = page.get("/Contents")
    if cont is None:
        return 0, 0, b""
    items = cont if isinstance(cont, ArrayObject) else [cont]
    page_bytes = 0
    raw = b""
    for it in items:
        o = it.get_object() if hasattr(it, "get_object") else it
        try:
            data = o.get_data()
            page_bytes += len(data)
            raw += data
        except Exception:
            pass
    form_bytes = 0
    res = page.get("/Resources")
    res = res.get_object() if hasattr(res, "get_object") else res
    xo = res.get("/XObject") if res is not None else None
    xo = xo.get_object() if hasattr(xo, "get_object") else xo
    if xo is not None:
        for _name, ref in xo.items():
            o = ref.get_object()
            # Form XObject 本身就是内容流（PDFBox 把整页源内容写进这条流），没有 /Contents
            if str(o.get("/Subtype")) == "/Form":
                try:
                    form_bytes += len(o.get_data())
                except Exception:
                    pass
    return page_bytes, form_bytes, raw


# 内容流里的 `/Name Do`：画的是哪一个 Form XObject。顺序就是 placement 顺序（impose() 按
# sheet.placements 逐条 q/cm/Do/Q），所以可以把「第 j 个 form」与「第 j 个 placement」对到同一条
# 源页上，进而把 /BBox 与**源页 MediaBox** 直接比（F2）。
DO_RE = re.compile(rb"/([A-Za-z0-9_.]+)[ \t\n]+Do")


def nums(v):
    if v is None:
        return None
    try:
        return [round(float(x), 6) for x in v]
    except Exception:
        return None


def form_objects(page, raw):
    """→ (drawn, all_forms)：drawn = [(名字, form)] 按内容流里 `Do` 的出现顺序；
    all_forms = {名字: form} = /Resources/XObject 里所有 /Subtype /Form（form 本身就是内容流）。"""
    res = page.get("/Resources")
    res = res.get_object() if hasattr(res, "get_object") else res
    xo = res.get("/XObject") if res is not None else None
    xo = xo.get_object() if hasattr(xo, "get_object") else xo
    all_forms = {}
    if xo is not None:
        for name, ref in xo.items():
            obj = ref.get_object()
            if str(obj.get("/Subtype")) == "/Form":
                all_forms[str(name)] = obj
    drawn = []
    for m in DO_RE.finditer(raw):
        name = "/" + m.group(1).decode()
        obj = all_forms.get(name)
        if obj is not None:
            drawn.append((name, obj))
    return drawn, all_forms


# 内容流里的 `a b c d e f cm`：PDFBox 的 cs.transform 写的就是 plan ctm 的六元组（float32）。
# 这一层是判据 6 对「拼版几何真的进了 PDF」的断言 —— 注入格 c（impose() 把 ctm 的 e/f 置 0）必须被它抓到。
CM_RE = re.compile(rb"([-+0-9.eE]+)[ \t\n]+([-+0-9.eE]+)[ \t\n]+([-+0-9.eE]+)[ \t\n]+([-+0-9.eE]+)[ \t\n]+([-+0-9.eE]+)[ \t\n]+([-+0-9.eE]+)[ \t\n]+cm")


def cm_tuples(raw):
    out = []
    for m in CM_RE.finditer(raw):
        try:
            out.append([float(g) for g in m.groups()])
        except ValueError:
            pass
    return out


problems, evidence = ([cropbox_problem] if cropbox_problem else []), []
trim_note_groups = set()
for label, args, src_paths in GROUPS:
    pdf = f"{par_dir}/{label}.pdf"
    js = f"{par_dir}/{label}.json"
    for f in (pdf, js):
        if os.path.exists(f):
            os.remove(f)
    if not os.path.exists(NUPCLI):
        problems.append(f"{label}：{NUPCLI} 不存在")
        continue
    p = subprocess.run([NUPCLI] + list(args) + ["-o", pdf, "--plan-json", js], capture_output=True, text=True, timeout=300)
    if p.returncode != 0 or not os.path.exists(pdf):
        problems.append(f"{label}：nupcli exit {p.returncode}（{(p.stderr or p.stdout).strip()[:150]}）")
        continue
    try:
        doc = json.load(open(js, encoding="utf-8"))
        rd = PdfReader(pdf)
    except Exception as e:
        problems.append(f"{label}：产物读不了（{e}）")
        continue
    # F2：form 的 /BBox 要跟「来源页的 MediaBox」比，所以要把源 PDF 也开起来；
    # 来源页由 plan json 的 docIndex（输入文件序号）/ pageIndex（页序号）定位，不靠猜。
    try:
        src_docs = [PdfReader(path) for path in src_paths]
    except Exception as e:
        src_docs = None
        problems.append(f"{label}：源 PDF 读不了（{src_paths}：{e}）⇒ Form 的 /BBox 无法与来源页 MediaBox 对齐")
    p = subprocess.run([NUPCLI] + list(args) + ["-o", pdf, "--plan-json", js], capture_output=True, text=True, timeout=300)
    if p.returncode != 0 or not os.path.exists(pdf):
        problems.append(f"{label}：nupcli exit {p.returncode}（{(p.stderr or p.stdout).strip()[:150]}）")
        continue
    try:
        doc = json.load(open(js, encoding="utf-8"))
        rd = PdfReader(pdf)
    except Exception as e:
        problems.append(f"{label}：产物读不了（{e}）")
        continue
    sheets = doc.get("sheets") or []
    if len(rd.pages) != len(sheets):
        problems.append(f"{label}：pdfinfo/pypdf 页数 {len(rd.pages)} ≠ plan-json sheets {len(sheets)}")
    for i, pg in enumerate(rd.pages):
        if i >= len(sheets):
            break
        sh = sheets[i]
        w, h = float(pg.mediabox.width), float(pg.mediabox.height)
        if abs(w - sh["widthPt"]) > 1e-3 or abs(h - sh["heightPt"]) > 1e-3:
            problems.append(f"{label} 第 {i + 1} 页 MediaBox ({w}, {h}) ≠ plan ({sh['widthPt']}, {sh['heightPt']})（档 1e-3）")
        pb, fb, raw = stream_bytes(pg)
        if pb <= 0:
            problems.append(f"{label} 第 {i + 1} 页没有内容流")
        if pb + fb < 200:
            problems.append(f"{label} 第 {i + 1} 页内容流 {pb} B + form {fb} B < 200 B（看起来是空版）")
        cms = cm_tuples(raw)
        want = [pl["ctm"] for pl in sh.get("placements") or []]
        if len(cms) != len(want):
            problems.append(f"{label} 第 {i + 1} 页内容流里 {len(cms)} 个 cm，plan 的 placement 是 {len(want)} 个")
        # F3（review.0 P2 第 3 条）：分量数必须逐 placement 断言 —— zip(got_c, want_c) 会把多的分量静默截掉，
        # 「五分量 vs 六分量」在旧写法下不报（注入格 f 那一轮：plan_json_parity 报 got=5，判据 6 却绿）。
        for j, (got_c, want_c) in enumerate(zip(cms, want)):
            if len(got_c) != 6 or len(want_c) != 6:
                problems.append(f"{label} 第 {i + 1} 页第 {j + 1} 个分量数不对：内容流 cm 是 {len(got_c)} 个、plan ctm 是 {len(want_c)} 个（两边都必须恰好 6 个 a b c d e f）：{got_c} / {want_c}")
                continue
            dev = max([abs(gv - wv) for gv, wv in zip(got_c, want_c)] or [0.0])
            if dev > 1e-4:      # 内容流是 float32、plan 是 r6 双精度 ⇒ 1e-4 是量化下限不是宽容差
                problems.append(f"{label} 第 {i + 1} 页第 {j + 1} 个 cm {got_c} ≠ plan ctm {want_c}（最大偏离 {dev:.6g}）")
        # ---- F2：Form XObject 层（PdfBoxImposer.normalizeForm 的两个动作必须有判据读）----
        drawn, all_forms = form_objects(pg, raw)
        src_refs = [(pl["docIndex"], pl["pageIndex"], float(pl["srcWidthPt"]), float(pl["srcHeightPt"]),
                     float(pl["srcOriginXpt"]), float(pl["srcOriginYpt"])) for pl in sh.get("placements") or []]
        if len(drawn) != len(src_refs):
            problems.append(f"{label} 第 {i + 1} 页内容流里 {len(drawn)} 个 Form `Do`，plan 的 placement 是 {len(src_refs)} 个（不能一一对应就没法说「这个 form 来自哪一页」）")
        for name, form in sorted(all_forms.items()):
            if "/Matrix" in form:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 带 /Matrix={nums(form.get('/Matrix'))}：normalizeForm 没剥掉 PDFBox 烘进 form 的矩阵 ⇒ I5 转两次（引擎 ctm 已含 /Rotate；实测 rot90 会变成 [0,-1.41513,0.70665,0,0,842]）")
            try:
                fsz = len(form.get_data())
            except Exception as e:
                fsz = -1
            if fsz < 200:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 内容流 {fsz} B < 200 B（form 就是这页真正被画出来的内容）")
        for j, (name, form) in enumerate(drawn):
            if src_docs is None or j >= len(src_refs):
                continue
            doc_i, page_i, src_w, src_h, src_ox, src_oy = src_refs[j]
            try:
                src_page = src_docs[doc_i].pages[page_i]
                mb = nums(src_page.mediabox)
            except Exception as e:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 定位不到来源页 {src_paths[doc_i]} p{page_i + 1}（{e}）")
                continue
            crop = nums(src_page.get("/CropBox")) if "/CropBox" in src_page else None
            bb = nums(form.get("/BBox"))
            if bb is None or len(bb) != 4:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 没有合法 /BBox（值={form.get('/BBox')}）：normalizeForm 必须把 BBox 设成源页 MediaBox（不设就是 PDFBox 自己算的那一份）")
                continue
            dev = max(abs(bv - mv) for bv, mv in zip(bb, mb))
            if dev > 1e-3:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} /BBox={bb} ≠ 来源页 {src_paths[doc_i]} p{page_i + 1} 的 MediaBox {mb}（档 1e-3：form 的可视区必须原样是源页 MediaBox，不是 PDFBox 烘过矩阵/换过轴的那一份）")
                continue
            bw, bh = bb[2] - bb[0], bb[3] - bb[1]
            if bw + 1e-3 < src_w or bh + 1e-3 < src_h:
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 的 BBox {bw}×{bh} 装不下 placement 的源矩形 {src_w}×{src_h}")
            elif not (bb[0] - 1e-3 <= src_ox <= bb[2] + 1e-3 and bb[1] - 1e-3 <= src_oy <= bb[3] + 1e-3):
                problems.append(f"{label} 第 {i + 1} 页的 Form {name} 的 srcOrigin ({src_ox}, {src_oy}) 落在 BBox {bb} 之外")
            else:
                if "--trim" in args:
                    trim_note_groups.add(label)
                crop_txt = f"｜源 /CropBox={crop}（≠ MediaBox，PDFBox 默认会用它）" if crop is not None and crop != mb else ""
                evidence.append(f"{label} p{i + 1} {name}: 无 /Matrix｜/BBox={bb} = 源 MediaBox{crop_txt}（{bw}×{bh} ≥ src {src_w}×{src_h} @({src_ox},{src_oy})）｜流 {len(form.get_data())} B")
        evidence.append(f"{label} p{i + 1}: MediaBox {w}x{h} 页流 {pb} B + form 流 {fb} B cm×{len(cms)} form×{len(all_forms)}")
print(json.dumps({"name": "cli_pdf_output", "ok": not problems,
                  "detail": ("红：" + "；".join(problems)) if problems else
                            f"{len(evidence)} 行证据自洽（页数 / 页 MediaBox ±1e-3 / 页内容流 ≥200 B 按「页流 + Form XObject 流」计 / "
                            f"内容流里的 a b c d e f cm = plan ctm（档 1e-4，且逐 placement 断言两边都恰好 6 个分量）/ "
                            f"每个 Form XObject 无 /Matrix 且 /BBox = 来源页 MediaBox，form 流 ≥200 B）：{'；'.join(evidence)}"
                            "。口径说明一：PDFBox 的保矢量拼版把源页内容放进 Form XObject，页流只剩 q/cm/Do/Q —— 只比页流会把合法的 2 页版判红，故两个数字都列出来。"
                            "口径说明二：form 的 /BBox 比的是**来源页 MediaBox**（不是 srcWidthPt/srcHeightPt）。"
                            f"--trim 组 {'、'.join(sorted(trim_note_groups)) if trim_note_groups else '（本轮无 trim 组）'} 的 /BBox 仍是整页 MediaBox，而 srcWidthPt/srcHeightPt 是裁后的墨迹盒：trim 只进 ctm 平移与参与几何的源矩形，不裁 form 可视区（与 nup.py:424 merge_transformed_page(..., expand=False) 同口径）"},
                 ensure_ascii=False))
PY
  guard_segment $? "cli_pdf_output" "S2-P1b §6 CLI 产物块"

  # ---- 7) pages_reverse_consumed（brief §6 #7 / B-3）：--pages 与 --reverse 必须改变 plan-json 的页序
  lg=$(launcher_gate)
  python3 - "$lg" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

launcher_gate_detail = sys.argv[1]
NUPCLI = "cli/build/install/nupcli/bin/nupcli"
par = "tmp/S2-P1b.parity"
if launcher_gate_detail:
    print(json.dumps({"name": "pages_reverse_consumed", "ok": False,
                      "detail": f"红：{launcher_gate_detail}（F1 闸门：页序判据跑在未确认的 launcher 上不算证据）"},
                     ensure_ascii=False))
    raise SystemExit
problems, evidence = [], []
try:
    from pypdf import PdfReader
    n_pages = len(PdfReader("tmp/a4doc.pdf").pages)
except Exception as e:
    n_pages = None
    problems.append(f"读不了 tmp/a4doc.pdf 的页数（{e}）→ 「总页数 6→2」无法断言")
if n_pages is not None and n_pages != 6:
    problems.append(f"tmp/a4doc.pdf 页数 = {n_pages}，判据写死 6 页（brief §2 B-3 的 2026-12-06 实测）")


def plan_seq(args, tag):
    js = f"{par}/pages_{tag}.json"
    if os.path.exists(js):
        os.remove(js)
    p = subprocess.run([NUPCLI] + args + ["--up", "4", "--plan-json", js], capture_output=True, text=True, timeout=300)
    if p.returncode != 0:
        problems.append(f"{tag}：nupcli exit {p.returncode}（{(p.stderr or p.stdout).strip()[:150]}）")
        return None
    try:
        doc = json.load(open(js, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{tag}：{js} 读不了（{e}）")
        return None
    return [(pl["docIndex"], pl["pageIndex"]) for sh in doc.get("sheets") or [] for pl in sh.get("placements") or []]


if os.path.exists(NUPCLI):
    rev = plan_seq(["--pages", "2,5", "--reverse", "tmp/a4doc.pdf"], "rev")
    fwd = plan_seq(["--pages", "2,5", "tmp/a4doc.pdf"], "fwd")
    # 1-based 页号 2 与 5 → 0-based 1 与 4；[5,2] = [(0,4),(0,1)]
    if rev is not None and rev != [(0, 4), (0, 1)]:
        problems.append(f"--pages 2,5 --reverse 的 docIndex/pageIndex 序列 = {rev}，期望 [(0,4),(0,1)]（即页号 [5,2]）")
    if fwd is not None and fwd != [(0, 1), (0, 4)]:
        problems.append(f"--pages 2,5（无 --reverse）的序列 = {fwd}，期望 [(0,1),(0,4)]（即页号 [2,5]）")
    if rev is not None and fwd is not None:
        if rev == fwd:
            problems.append("加不加 --reverse 页序相同 ⇒ LayoutSpec.reverse 是死字段（backlog「归 S2-P1b」第 2 条）")
        if len(rev) != 2 or len(fwd) != 2:
            problems.append(f"选页后的 placement 数 = {len(fwd)}/{len(rev)}，期望 2（6 页 → 2 页）")
        evidence.append(f"a4doc {n_pages} 页 → 选 2 页：正序 {fwd}（页号 [2,5]）／--reverse {rev}（页号 [5,2]）")
else:
    problems.append(f"{NUPCLI} 不存在 → 页序判据无法判定")
print(json.dumps({"name": "pages_reverse_consumed", "ok": not problems,
                  "detail": ("红：" + "；".join(problems)) if problems else
                            f"{'；'.join(evidence)}；--pages / --reverse 真被 loader 消费（不是死字段）"},
                 ensure_ascii=False))
PY
  guard_segment $? "pages_reverse_consumed" "S2-P1b §7 页序块"

  # ---- 8) rotate_normalize（brief §6 #8）：450→90 / −90→270 / 720→0 / 45→IllegalArgumentException；
  #           另比 tmp/rot90.pdf 经 loader 后的 pageRotate 与 nup.py --golden 一致。
  # 四格走 CLI（--plan-json 的 pageRotate + rc），不是私有函数反射：`:pdfbox` 的 normalizeRotate 是
  # public，但 gate 断言的是「loader 对真 PDF 的行为」——反射测一个函数会漏掉「读的是哪个字段」。
  lg=$(launcher_gate)
  python3 - "$lg" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

launcher_gate_detail = sys.argv[1]
NUPCLI = "cli/build/install/nupcli/bin/nupcli"
par = "tmp/S2-P1b.parity"
if launcher_gate_detail:
    print(json.dumps({"name": "rotate_normalize", "ok": False,
                      "detail": f"红：{launcher_gate_detail}（F1 闸门：/Rotate 四格跑在未确认的 launcher 上不算证据）"},
                     ensure_ascii=False))
    raise SystemExit
problems, evidence = [], []
try:
    from pypdf import PdfReader, PdfWriter
    from pypdf.generic import NameObject, NumberObject
except Exception as e:
    print(json.dumps({"name": "rotate_normalize", "ok": False,
                      "detail": f"造不出带 /Rotate 的样本（pypdf 不可用：{e}）→ 四格无法判定；本分支不许记 skipped"},
                     ensure_ascii=False))
    raise SystemExit

for raw in (450, -90, 720, 45):
    path = f"{par}/rot_{raw}.pdf"
    w = PdfWriter()
    w.append(PdfReader("tmp/a4test.pdf"), pages=[0])
    for pg in w.pages:
        pg[NameObject("/Rotate")] = NumberObject(raw)
    with open(path, "wb") as fh:
        w.write(fh)
    js = f"{par}/rot_{raw}.json"
    if os.path.exists(js):
        os.remove(js)
    p = subprocess.run([NUPCLI, path, "--up", "1", "--plan-json", js], capture_output=True, text=True, timeout=300)
    if raw == 45:
        # 归一化后仍不在闭集 → IllegalArgumentException → rc=2（brief §2 B-5），且不许静默产出版面
        if p.returncode != 2 or os.path.exists(js):
            problems.append(f"/Rotate 45：rc={p.returncode}（期望 2）产物存在={os.path.exists(js)}；stderr={p.stderr.strip()[:150]}")
        else:
            evidence.append(f"/Rotate 45 → IllegalArgumentException（rc 2，stderr「{p.stderr.strip()[:80]}」）")
        continue
    if p.returncode != 0 or not os.path.exists(js):
        problems.append(f"/Rotate {raw}：nupcli exit {p.returncode}（{(p.stderr or p.stdout).strip()[:150]}）")
        continue
    got = [pl["pageRotate"] for sh in json.load(open(js, encoding="utf-8"))["sheets"] for pl in sh["placements"]]
    want = {450: 90, -90: 270, 720: 0}[raw]
    if got != [want]:
        problems.append(f"/Rotate {raw} → pageRotate {got}，期望 [{want}]")
    else:
        evidence.append(f"/Rotate {raw} → {got}")

# rot90.pdf：loader 的 pageRotate 必须与 nup.py 一致（整份 plan-json 也一起比，顺带证明 I5 只乘一次）
if os.path.exists(NUPCLI):
    for f in (f"{par}/rot90cli.json", f"{par}/rot90nup.json"):
        if os.path.exists(f):
            os.remove(f)
    a = subprocess.run([NUPCLI, "tmp/rot90.pdf", "--pages", "1-4", "--up", "4", "--plan-json", f"{par}/rot90cli.json"],
                       capture_output=True, text=True, timeout=300)
    b = subprocess.run(["tools/nup.py", "--golden", f"{par}/rot90nup.json", "--pages", "1-4", "--up", "4", "tmp/rot90.pdf"],
                       capture_output=True, text=True, timeout=300)
    if a.returncode != 0 or b.returncode != 0:
        problems.append(f"rot90 对拍跑不起来：cli exit {a.returncode} / nup exit {b.returncode}")
    else:
        gc = [pl["pageRotate"] for sh in json.load(open(f"{par}/rot90cli.json", encoding="utf-8"))["sheets"] for pl in sh["placements"]]
        gw = [pl["pageRotate"] for sh in json.load(open(f"{par}/rot90nup.json", encoding="utf-8"))["sheets"] for pl in sh["placements"]]
        gr = [pl["rotateCw"] for sh in json.load(open(f"{par}/rot90cli.json", encoding="utf-8"))["sheets"] for pl in sh["placements"]]
        if gc != gw:
            problems.append(f"rot90.pdf 经 loader 的 pageRotate {gc} ≠ nup.py 的 {gw}")
        elif len(set(gc)) != 1 or gc[0] != 90:
            problems.append(f"rot90.pdf 的 pageRotate 不全是 90：{gc}")
        else:
            evidence.append(f"rot90.pdf pageRotate {gc}（= nup.py）；rotateCw {gr} → I5 的手动矩阵只乘一次")
else:
    problems.append(f"{NUPCLI} 不存在 → rot90 一致性无法判定")
print(json.dumps({"name": "rotate_normalize", "ok": not problems,
                  "detail": ("红：" + "；".join(problems)) if problems else
                            "normalizeRotate 四格 + rot90 一致：" + "；".join(evidence)
                            + "。实测说明：PDFBox 的 PDPage.getRotation() 对**非 90 倍数**的 /Rotate 返回 0（javap -c pdfbox-2.0.31），所以 loader 读 COS 原值再归一化 —— 用 getRotation() 的话「45 必须报错」这一格在 PDFBox 侧不存在"},
                 ensure_ascii=False))
PY
  guard_segment $? "rotate_normalize" "S2-P1b §8 /Rotate 块"

  # ---- 9) cli_exit_codes（brief §6 #9 / B-5 / H7 / H8）：**一律比 :cli 自己的 rc**，不跟 nup.py 比。
  lg=$(launcher_gate)
  # 第 4 格是 brief §7 H6 要求「判据 9 钉住」的那格：混合尺寸的尾部单页（a4test 先成组、slides 塞不进）
  # 必须落在 one-to-one-does-not-fit，不许被 solveSheet 洗成 no-layout。
  python3 - "$lg" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

launcher_gate_detail = sys.argv[1]
NUPCLI = "cli/build/install/nupcli/bin/nupcli"
if launcher_gate_detail:
    print(json.dumps({"name": "cli_exit_codes", "ok": False,
                      "detail": f"红：{launcher_gate_detail}（F1 闸门：退出码是 launcher 的行为，跑在旧 launcher 上测到的不是本轮源码）"},
                     ensure_ascii=False))
    raise SystemExit
CELLS = [
    ("unknown-paper", ["--paper", "a3", "tmp/a4doc.pdf"], 2, None),
    ("margin-200mm", ["--margin", "200", "tmp/a4doc.pdf"], 1, "no-layout"),
    ("one-to-one-throw", ["--one-to-one", "--up", "4", "tmp/a4doc.pdf"], 1, "one-to-one-does-not-fit"),
    ("mixed-size-tail", ["--one-to-one", "--up", "1", "--paper", "legal", "--margin", "1",
                         "--orientation", "portrait", "tmp/a4test.pdf", "tmp/slides.pdf"], 1, "one-to-one-does-not-fit"),
    ("empty-pages", ["--pages", "9-", "tmp/a4doc.pdf"], 2, None),      # H7：选页为空 = 用法错
]
STACK_MARKS = ["\tat ", "Traceback", "Exception in thread", ".kt:"]
problems, evidence = [], []
if not os.path.exists(NUPCLI):
    problems.append(f"{NUPCLI} 不存在（先跑 ./gradlew :cli:installDist）→ 五格都无法判定")
else:
    for cid, args, want_rc, needle in CELLS:
        p = subprocess.run([NUPCLI] + args + ["-o", f"tmp/S2-P1b.parity/rc_{cid}.pdf"], capture_output=True, text=True, timeout=300)
        err = (p.stderr or "").strip()
        lines = [l for l in err.splitlines() if l.strip()]
        bad = []
        if p.returncode != want_rc:
            bad.append(f"rc={p.returncode} ≠ {want_rc}")
        if needle and needle not in err:
            bad.append(f"stderr 里没有 {needle!r}")
        if any(m in err for m in STACK_MARKS):
            bad.append("stderr 含堆栈")
        if len(lines) > 1:
            bad.append(f"stderr {len(lines)} 行（要求一行 code+message）")
        if bad:
            problems.append(f"{cid}：{'；'.join(bad)}；stderr={err[:200]!r}")
        else:
            evidence.append(f"{cid} → rc {p.returncode}，stderr 一行「{lines[0][:90] if lines else '（空）'}」")
    # 已裁的分歧（H8）：nup.py --margin 200 rc=0 且产负 scale —— 只登记，不比
    q = subprocess.run(["tools/nup.py", "--margin", "200", "tmp/a4doc.pdf", "-o", "tmp/S2-P1b.parity/margin200.pdf"],
                       capture_output=True, text=True, timeout=300)
    evidence.append(f"已裁分歧（decisions 2026-12-06 H8）：nup.py --margin 200 实测 rc={q.returncode}（原型静默产负格子），判据只比 :cli 的 rc")
print(json.dumps({"name": "cli_exit_codes", "ok": not problems,
                  "detail": ("红：" + "；".join(problems)) if problems else
                            f"五格全对（比的是 :cli 自己的 rc；LayoutFailure→1、用法错→2、stderr 一行、无堆栈）：{'；'.join(evidence)}"},
                 ensure_ascii=False))
PY
  guard_segment $? "cli_exit_codes" "S2-P1b §9 退出码块"

  # ---- 10) internal_decl_check（brief §6 #10，修 backlog「S2-P1a 剩余债」第 1 条的绕过口）
  # 旧写法：`^\s*(internal|private|protected|public)?\s*(fun|val)\s+NAME` —— 单槽 + `\s+`，
  # 于是 `private inline fun plan(` 与「修饰符独占一行」都不产生 hit；MUST_PUBLIC 也没有 absent 检查。
  # 本版：先定位 `\b(fun|val)\s+NAME\b`（声明本身），再看**同一行关键字之前** + **前一行**（跳过注释行）
  # 里的任意修饰符；每个名字要求**恰好 1 个声明命中**（删入口必红，不再只靠编译断裂间接红）。
  python3 - <<'PY' >> "$checks_file"
import json, re

FILES = ["core/src/main/kotlin/com/networkprint/core/LayoutEngine.kt",
         "core/src/main/kotlin/com/networkprint/core/LayoutModel.kt"]
MUST_INTERNAL = ["solveSheet", "solveSheetForOneToOneGolden", "planGroups", "cellsFor",
                 "physicalSlot", "gridPositions", "cellBox", "r6"]
MUST_PUBLIC = ["plan", "layoutOptions", "paperSizes", "placeMatrix", "transformedBBox"]
MODIFIERS = ["private", "internal", "protected", "public", "abstract", "open", "override",
             "final", "inline", "operator", "infix", "external", "suspend", "expect", "actual", "const"]


def declarations(name):
    """先只找声明（`fun NAME` / `val NAME`），修饰符另找：同一行关键字之前 + 前一行（注释行不算）。"""
    pat = re.compile(r"\b(fun|val)\s+" + re.escape(name) + r"\b")
    hits = []
    for path in FILES:
        src = open(path, encoding="utf-8").read()
        lines = src.splitlines()
        for m in pat.finditer(src):
            lineno = src.count("\n", 0, m.start()) + 1
            line = lines[lineno - 1]
            col = m.start() - (src.rfind("\n", 0, m.start()) + 1)
            stripped = line.strip()
            if stripped.startswith("*") or stripped.startswith("//") or stripped.startswith("/*"):
                continue          # KDoc / 行注释里的「fun plan」不是声明
            mods = [w for w in MODIFIERS if re.search(r"\b" + w + r"\b", line[:col])]
            prev = lines[lineno - 2].strip() if lineno >= 2 else ""
            if prev and not (prev.startswith("*") or prev.startswith("//") or prev.startswith("/*")):
                mods += [w for w in MODIFIERS if re.search(r"\b" + w + r"\b", prev)]
            hits.append({"file": path.split("/")[-1], "line": lineno, "mods": sorted(set(mods)),
                         "text": stripped[:70]})
    return hits


problems, evidence = [], []
for name in MUST_INTERNAL:
    hits = declarations(name)
    if len(hits) != 1:
        problems.append(f"{name} 的声明命中 {len(hits)} 个（期望恰好 1）：{hits}（删掉入口 / 加 overload 都必须被看见）")
        continue
    mods = hits[0]["mods"]
    if mods != ["internal"]:
        problems.append(f"{name} 的修饰符 = {mods}（期望恰好 [internal]）：{hits[0]['file']}:{hits[0]['line']} `{hits[0]['text']}`")
    else:
        evidence.append(f"{name}=internal×1")
for name in MUST_PUBLIC:
    hits = declarations(name)
    if len(hits) != 1:
        problems.append(f"{name} 的声明命中 {len(hits)} 个（期望恰好 1）：{hits}（MUST_PUBLIC 的 absent 检查是 P1a 遗留缺口）")
        continue
    mods = hits[0]["mods"]
    if mods:
        problems.append(f"{name} 带了修饰符 {mods}（入口必须不带任何修饰符）：{hits[0]['file']}:{hits[0]['line']} `{hits[0]['text']}`")
    else:
        evidence.append(f"{name}=无修饰符×1")
print(json.dumps({"name": "internal_decl_check", "ok": not problems,
                  "detail": (f"红：{'；'.join(problems)}" if problems else
                             f"声明检查（本版口径：先定位声明，再查同行/前一行任意修饰符，名字必须恰好 1 个命中）：{' '.join(evidence)}；"
                             "仍是**文本声明检查**，编译级证明在判据 4（:cli 真调用 + InternalProbe 必须编译失败）")},
                 ensure_ascii=False))
PY
  guard_segment $? "internal_decl_check" "S2-P1b §10 internal 声明块"

  # ---- 11) core_main_purity_io（brief §6 #11，修 backlog「S2-P1a 剩余债」第 3 条：补 Kotlin `print(`）
  # 措辞按清单说：这一条只断言「按 §6 清单零命中」，不主张穷尽证明 main 零 I/O（同 S2-P1a 的收敛口径）。
  python3 - <<'PY' >> "$checks_file"
import json, os, re, subprocess

MAIN_DIR = "core/src/main/kotlin"
BANNED_IMPORTS = ["java.io.", "java.nio."]
BANNED_QUALIFIED = [r"java\.io\.", r"java\.nio\."]
QUALIFIED_LABEL = "java.io./java.nio."
# ③ 字面量 + ④ stdout/stderr（§6 清单的四类）；P1a 遗留：④ 里没有 Kotlin 的 print(
BANNED_TOKENS = ["File(", "readText(", "writeText(", "ProcessBuilder", "Runtime.getRuntime",
                 "System.out", "System.err", "println(", "print("]


def paths_of(dir_):
    found = set()
    out = subprocess.run(["git", "ls-files", dir_], capture_output=True, text=True).stdout.split()
    found |= {p for p in out if p.endswith(".kt")}
    for dp, _d, fs in os.walk(dir_):
        for f in fs:
            if f.endswith(".kt"):
                found.add(os.path.normpath(os.path.join(dp, f)))
    return sorted(found)


paths = paths_of(MAIN_DIR)
scanned, all_imports, hits, unreadable = [], [], [], []
for path in paths:
    try:
        src = open(path, encoding="utf-8").read()
    except OSError as e:
        unreadable.append(f"{path} 读不了：{e}")
        continue
    imports = re.findall(r"^\s*import\s+([^\s]+)", src, re.M)
    short = os.path.basename(path)
    scanned.append(f"{short} import={sorted(imports)}")
    all_imports += imports
    for tok in BANNED_TOKENS:
        if tok in src:
            hits.append(f"{short} 出现 {tok}")
    for bad in BANNED_IMPORTS:
        hits += [f"{short} import {imp}" for imp in imports if imp.startswith(bad)]
    for lineno, line in enumerate(src.splitlines(), 1):
        if line.strip().startswith("import"):
            continue
        for pat in BANNED_QUALIFIED:
            m = re.search(pat, line)
            if m:
                hits.append(f"{short}:{lineno} 全限定用法 {m.group(0)}（无 import 也算）")
problems = hits + unreadable
detail = (f"按 §6 清单扫 :core 的 main：{len(scanned)} 个 .kt（{scanned}）四类全零命中——① banned import {BANNED_IMPORTS}；"
          f"② 全限定 {QUALIFIED_LABEL}；③④ 字面量 {BANNED_TOKENS}（本版比 S2-P1a 那条多了 Kotlin 的 print(）。"
          f"import 总清单 {sorted(set(all_imports))}。措辞按清单说：只断言「按 §6 清单零命中」，不主张穷尽证明 main 零 I/O"
          if not problems else
          f"红：{problems}（按 §6 清单扫的 main 源文件：{[os.path.basename(p) for p in paths]}）")
print(json.dumps({"name": "core_main_purity_io", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "core_main_purity_io" "S2-P1b §11 main 零 I/O 块"

  # ---- 12) gate_contract（brief §6 末行 + §7 H11）：12 条名字集合相等、无重名、detail 非空、零 skipped
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S2P1B = {
    "s2p1a_gate", "gradle_skeleton", "pdfbox_module", "cli_visibility_compile",
    "plan_json_parity", "cli_pdf_output", "pages_reverse_consumed", "rotate_normalize",
    "cli_exit_codes", "internal_decl_check", "core_main_purity_io",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S2P1B) - set(names))
extra = sorted(set(names) - set(EXPECTED_S2P1B))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S2P1B)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（brief §7 H11：旧分支合法、这里零调用）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S2P1B)} 条，实到 {len(names)} 条。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S2-P1b §12 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S2-P1c 分支（docs/briefs/S2-P1c.md §6）
# 5 条判据 + gate_contract（名字进 EXPECTED_S2P1C）：
#   1 s2p1b_gate  2 sample_pdfs_built  3 render_precheck  4 print_gate_passed  5 paper_log  6 gate_contract
# 零调用 add_skipped（brief §6 #6：skipped 在本分支算红；照 S2-P1b §7 H11 的口径）。
# **纸上的「对不对」机械判不了，机械只能守到送打前**（brief §6 抬头 + §7 H3）：判据 2 = PDF 壳（页数 /
# MediaBox / plan-json 的 sheets·placements·minScale）、判据 3 = 150dpi 渲图的逐格像素方差、
# 判据 4 = print_ipp.sh 的 gate() 段；判据 5 守的是「台账行 ↔ 真打记录 ↔ 盘上那三份 PDF 的字节」
# 这条对应关系，不是纸本身。四条 detail 里都要把这条口径写出来，不许假装 gate 能看纸。
# 本分支自己不打纸：判据 4 只跑 gate() 段（那段零 ipptool，判据 4 自己断言这一点）；真打在 gate 之外
# 由 worker 做（brief §0 的 3 张额度、各一次、禁 -f），job 记录落 tmp/S2-P1c/print-jobs.tsv 给判据 5 读。
# 样张清单的单一来源 = 判据 2 写出的 $sample_list；判据 3/4/5 都读它，不各写一份文件名。
# 样张必须由**本轮** launcher 生成：判据 1 的子 gate 每轮跑 `--rerun-tasks :cli:installDist`
# （S2-P1b 判据 2），所以判据 2 排在判据 1 之后（recon §3 前置 2「先 gradle 再产样张」）。
if [ "$sprint" = "S2-P1c" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-300}
  dir=tmp/S2-P1c
  nupcli_bin=cli/build/install/nupcli/bin/nupcli
  s2p1b_log=tmp/S2-P1c.s2p1b.gate.out
  print_log=$dir/print-jobs.tsv        # 真打记录（label/pdf/plan-sha/job/gate 行），判据 5 读它
  sample_list=$dir/samples.tsv         # 判据 2 写、判据 3/4/5 读（样张清单单一来源：label/pdf/plan-json/plan-sha/pdf-sha）
  pg_tsv=$dir/print-gate.tsv           # 判据 4 的闸门段输出
  pg_src=$dir/print-gate-src.txt       # 从 print_ipp.sh 抠出来、实际被执行的那一段
  blank_pdf=$dir/blank.pdf             # 判据 4 的负控制：全白 A4 必须被闸门拒
  mkdir -p "$dir"

  # ---- 1) s2p1b_gate（brief §6 #1）：子进程 tools/verify.sh S2-P1b 必须 12/12 全绿；红只记在本条
  if ! command -v timeout > /dev/null 2>&1 || [ ! -x tools/verify.sh ]; then
    add_check "s2p1b_gate" "false" "缺 timeout 或 tools/verify.sh 不可执行：继承的 12 条判据无法判定（本分支不记 skipped，brief §6 #6）"
  else
    timeout "$ENGINE_TIMEOUT" tools/verify.sh S2-P1b > "$s2p1b_log" 2>&1
    s2p1b_rc=$?
    python3 - "$s2p1b_rc" "$s2p1b_log" <<'PY' >> "$checks_file"
import json, sys

rc_raw, log_path = sys.argv[1], sys.argv[2]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw
WANT = 12          # brief §8 #1：S2-P1b 必须 12/12（11 条 + gate_contract）


def tail(path, n):
    try:
        return open(path, encoding="utf-8", errors="replace").read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了 {path}：{e}）"


doc = None
try:
    for line in reversed([l for l in open(log_path, encoding="utf-8").read().splitlines() if l.strip()]):
        if line.lstrip().startswith("{"):
            doc = json.loads(line)
            break
except Exception:
    doc = None
if doc is None:
    print(json.dumps({"name": "s2p1b_gate", "ok": False,
                      "detail": f"子进程 tools/verify.sh S2-P1b（exit {rc}）的 stdout 里没有末行 JSON：继承的判据无法判定；日志尾：{tail(log_path, 300)}"},
                     ensure_ascii=False))
    raise SystemExit
checks = doc.get("checks") or []
red = [c.get("name") for c in checks if not c.get("ok")]
skipped = [c.get("name") for c in checks if c.get("ok_skipped")]
ok = rc == 0 and doc.get("passed") is True and not red and not skipped and len(checks) == WANT
detail = (f"子进程 tools/verify.sh S2-P1b：{len(checks)}/{WANT} 绿（exit {rc}、passed=True、skipped 0 条），"
          f"判据未复制、上游一行未改；这一轮的 :cli:installDist 产出的 launcher 是判据 2 现生成三张样张的输入"
          if ok else
          f"子进程 tools/verify.sh S2-P1b 红：exit {rc}、passed={doc.get('passed')}、{len(checks)} 条里红 {len(red)} 条、skipped {skipped}；"
          f"红名单 {red}；日志尾：{tail(log_path, 200)}")
print(json.dumps({"name": "s2p1b_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "s2p1b_gate" "S2-P1c §1 S2-P1b gate 继承块"
  fi

  # ---- 2) sample_pdfs_built（brief §6 #2）：三张由 nupcli 现生成 + PDF 壳 + plan-json 数字
  python3 - "$nupcli_bin" "$dir" "$sample_list" <<'PY' >> "$checks_file"
import hashlib, json, os, subprocess, sys

NUPCLI, out_dir, list_path = sys.argv[1], sys.argv[2], sys.argv[3]
# 三张样张 = brief §1 表的逐字参数（C-1：只用 nupcli，不许拿 nup.py 的产物去打印）。
# 末列 = brief §6 #2 写死的 minScale 中心（±1e-3）。
SAMPLES = [
    ("S1", "tmp/a4doc.pdf", ["--pages", "1-2", "--up", "2"], "S1_2up.pdf", "S1.json", 2, 0.680),
    ("S2", "tmp/slides.pdf", ["--up", "4"], "S2_4up_land.pdf", "S2.json", 4, 0.427),
    ("S3", "tmp/inv.pdf", ["--pages", "1-4", "--up", "4", "--trim"], "S3_inv_trim.pdf", "S3.json", 4, 0.713),
]
# 锚点（brief §5）：不抄 impl 报告的小数，用入库基准与规格的字面值。
ANCHORS = {
    "S1": "layout-spec §8 G1 实测 0.680（§15.1 的 A4/2 档；入库基准 tests/golden/G01.json = 0.680046）",
    "S2": "tests/golden/G04.json 的 minScale = 0.426673（§8 G4 的 42.7%）",
    "S3": "layout-spec §8 G8 的 71.3%（入库基准 tests/golden/G08.json = 0.712769）",
}
A4 = {"portrait": (595.276, 841.89), "landscape": (841.89, 595.276)}   # I1：输出页严格等于目标纸
BRIEF_PINNED = {"S2": "landscape"}      # brief §6 #2 只把 S2 的 MediaBox 写死成 841.89×595.276
TOL_SCALE, TOL_PT = 1e-3, 1e-3

if not (os.path.isfile(NUPCLI) and os.access(NUPCLI, os.X_OK)):
    print(json.dumps({"name": "sample_pdfs_built", "ok": False,
                      "detail": f"缺可执行的 {NUPCLI}：三张样张只能由 nupcli 生成（brief §2 C-1）；判据 1 的子 gate 没产出本轮 launcher。本分支不记 skipped"},
                     ensure_ascii=False))
    raise SystemExit
try:
    from pypdf import PdfReader
except Exception as e:
    print(json.dumps({"name": "sample_pdfs_built", "ok": False,
                      "detail": f"读不了 pypdf（{e}）：页数与 MediaBox 无法判定；本分支不许记 skipped"},
                     ensure_ascii=False))
    raise SystemExit

problems, evidence, rows = [], [], []
for label, src, args, pdf_name, json_name, want_placements, want_scale in SAMPLES:
    bad_before = len(problems)
    pdf, js = os.path.join(out_dir, pdf_name), os.path.join(out_dir, json_name)
    for old in (pdf, js):
        if os.path.exists(old):
            os.remove(old)          # 不许拿 tmp/ 的历史 PDF 当输入（同 S2-P1b §5 的口径）
    if not os.path.isfile(src):
        problems.append(f"{label}：输入 {src} 不存在（先跑 bash tools/samples/build.sh）")
        continue
    cmd = [NUPCLI, src] + args + ["-o", pdf, "--plan-json", js]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    except Exception as e:
        problems.append(f"{label}：nupcli 调用失败（{e}）")
        continue
    if p.returncode != 0 or not os.path.isfile(pdf) or not os.path.isfile(js):
        problems.append(f"{label}：nupcli exit {p.returncode} 且产物不全（{(p.stderr or p.stdout).strip()[:160]}）")
        continue
    try:
        doc = json.load(open(js, encoding="utf-8"))
        rd = PdfReader(pdf)
    except Exception as e:
        problems.append(f"{label}：产物读不了（{e}）")
        continue
    sheets = doc.get("sheets") or []
    if len(sheets) != 1:
        problems.append(f"{label}：plan-json 的 sheets = {len(sheets)}，要求 1")
        continue
    sh = sheets[0]
    pls = sh.get("placements") or []
    if len(pls) != want_placements:
        problems.append(f"{label}：placements = {len(pls)}，要求 {want_placements}")
    ms = sh.get("minScale")
    scale_ok = isinstance(ms, (int, float)) and abs(ms - want_scale) <= TOL_SCALE
    if not scale_ok:
        problems.append(f"{label}：minScale = {ms}，要求 {want_scale}±{TOL_SCALE}（锚点 {ANCHORS[label]}）")
    # 判据不只看壳：I3 不许越 100%、内容不许飞出格子（fitsInCell）——这正是「大小对不对」的机械半边
    for pl in pls:
        if isinstance(pl.get("scale"), (int, float)) and pl["scale"] > 1.0 + TOL_SCALE:
            problems.append(f"{label} slot {pl.get('slot')}：scale={pl['scale']} > 1.0（I3 不许越 100%，没给 --allow-upscale）")
        if pl.get("fitsInCell") is not True:
            problems.append(f"{label} slot {pl.get('slot')}：fitsInCell=False（rect 出格 = 渲图方差抓不到的那类错位）")
    if len(rd.pages) != 1:
        problems.append(f"{label}：PDF 页数 {len(rd.pages)}，要求 1")
        continue
    w, h = float(rd.pages[0].mediabox.width), float(rd.pages[0].mediabox.height)
    if abs(w - sh["widthPt"]) > TOL_PT or abs(h - sh["heightPt"]) > TOL_PT:
        problems.append(f"{label}：MediaBox ({w}, {h}) ≠ plan ({sh['widthPt']}, {sh['heightPt']})（I1，档 {TOL_PT}）")
    orient = next((k for k, v in A4.items() if abs(w - v[0]) <= TOL_PT and abs(h - v[1]) <= TOL_PT), None)
    if orient is None:
        problems.append(f"{label}：MediaBox {w}×{h} 不是 A4 的任一方向（A4 纵 595.276×841.89 / 横 841.89×595.276）")
    elif bool(sh.get("landscape")) != (orient == "landscape"):
        problems.append(f"{label}：MediaBox 方向 {orient} 与 plan 的 landscape={sh.get('landscape')} 不一致")
    elif label in BRIEF_PINNED and orient != BRIEF_PINNED[label]:
        problems.append(f"{label}：brief §6 #2 写死 {BRIEF_PINNED[label]}（841.89×595.276），实到 {orient} {w}×{h}")
    if len(problems) == bad_before:
        # 绑样本身份用 **plan-json 的 sha256**（版面语义：cells/placements/ctm/scale），不用 PDF 文件哈希：
        # 实测 nupcli 两次生成的 PDF 差 56 字节，全在 /ID（随机文件标识），字节哈希每次不同 ⇒ 它不能把
        # 「盘上这一份」与「打出去的那一份」对上（report §5）。
        plan_sha = hashlib.sha256(open(js, "rb").read()).hexdigest()
        pdf_sha = hashlib.sha256(open(pdf, "rb").read()).hexdigest()
        rows.append("\t".join([label, pdf, js, plan_sha, pdf_sha]))
        evidence.append(f"{label} {pdf}: 1 页, MediaBox {w}×{h}（{orient}）, sheets=1, placements={len(pls)}, "
                        f"minScale={ms}（锚 {want_scale}±{TOL_SCALE} ← {ANCHORS[label]}）, landscape={sh.get('landscape')}, "
                        f"全部 fitsInCell=True 且 scale≤1.0, plan-json sha256={plan_sha[:12]}…")
if rows and not problems:
    open(list_path, "w", encoding="utf-8").write("\n".join(rows) + "\n")
else:
    try:
        os.remove(list_path)      # 清单只描述「这一轮三张都合格」的产物，否则下游判据会读旧行
    except OSError:
        pass
detail = (f"三张样张由 {NUPCLI.replace('cli/build/install/nupcli/bin/nupcli', 'nupcli')} 现生成（brief §1 逐字参数，未用 nup.py -o）："
          f"{'；'.join(evidence)}。口径：这条只断言 **PDF 壳 + plan-json 数字**（页数/MediaBox/sheets/placements/minScale/出格），"
          "纸上的方向·页序·大小·空白格要用户目视（brief §7 H3）"
          if not problems else "红：" + " ｜ ".join(problems))
print(json.dumps({"name": "sample_pdfs_built", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "sample_pdfs_built" "S2-P1c §2 样张生成与 PDF 壳块"

  # ---- 3) render_precheck（brief §6 #3 / §2 C-2）：150dpi 渲图 + 逐格像素方差（空白格必红）
  python3 - "$dir" "$sample_list" <<'PY' >> "$checks_file"
import glob, json, math, os, re, subprocess, sys
from collections import Counter

dir_, list_path = sys.argv[1], sys.argv[2]
DPI = 150
STD_MIN = 8.0                 # brief §6 #3 的阈值
PX_TOL = 1                    # 渲图尺寸 / 格框换算与 pt×150/72 的允许偏差（pdftoppm 向上取整）


def read_samples(path):
    if not os.path.isfile(path):
        return []
    out = []
    for line in open(path, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 2:
            out.append(f)
    return out


def pgm(path):
    """pdftoppm -gray 的 P5 → (w, h, 像素字节)。纯 python（本机没有 numpy/PIL）。"""
    data = open(path, "rb").read()
    if data[:2] != b"P5":
        raise ValueError(f"{path} 不是 P5 PGM（头 {data[:4]!r}）")
    i, vals = 2, []
    while len(vals) < 3:
        while i < len(data) and (data[i:i + 1] in b" \t\n\r" or data[i:i + 1] == b"#"):
            i = data.index(b"\n", i) + 1 if data[i:i + 1] == b"#" else i + 1
        m = re.match(rb"\d+", data[i:])
        if not m:
            raise ValueError(f"{path} 的 PGM 头不完整")
        vals.append(int(m.group()))
        i += m.end()
    w, h = vals[0], vals[1]
    i += 1                                   # 单个空白符
    return w, h, data[i:i + w * h]


samples = read_samples(list_path)
if not samples:
    print(json.dumps({"name": "render_precheck", "ok": False,
                      "detail": f"读不到 {list_path}（判据 2 没产出合格的三张样张）：渲图核验没有输入，送打前的最后一道防线无从执行"},
                     ensure_ascii=False))
    raise SystemExit
missing_tools = []
for t in ("pdftoppm",):
    try:
        if subprocess.run([t, "-v"], capture_output=True).returncode not in (0, 1):
            missing_tools.append(t)
    except Exception:
        missing_tools.append(t)
if missing_tools:
    print(json.dumps({"name": "render_precheck", "ok": False,
                      "detail": f"缺 {missing_tools}：渲图核验无法执行（brief §0 的「先渲图后送打」没有替代路径）；本分支不记 skipped"},
                     ensure_ascii=False))
    raise SystemExit

problems, evidence = [], []
for label, pdf, js, *_rest in samples:
    stem = os.path.splitext(pdf)[0]
    try:
        subprocess.run(["pdftoppm", "-png", "-r", str(DPI), pdf, stem], capture_output=True, timeout=180, check=True)
        subprocess.run(["pdftoppm", "-gray", "-r", str(DPI), pdf, stem], capture_output=True, timeout=180, check=True)
    except Exception as e:
        problems.append(f"{label}：pdftoppm 失败（{e}）")
        continue
    pngs = sorted(glob.glob(stem + "*.png"))
    pgms = sorted(glob.glob(stem + "*.pgm"))
    if not pngs or not pgms:
        problems.append(f"{label}：渲图产物缺失（png {pngs} / pgm {pgms}）")
        continue
    doc = json.load(open(js, encoding="utf-8"))
    sh = (doc.get("sheets") or [{}])[0]
    try:
        w, h, raw = pgm(pgms[0])
    except Exception as e:
        problems.append(f"{label}：{pgms[0]} 读不了（{e}）")
        continue
    exp_w, exp_h = math.ceil(sh["widthPt"] * DPI / 72.0), math.ceil(sh["heightPt"] * DPI / 72.0)
    if abs(w - exp_w) > PX_TOL or abs(h - exp_h) > PX_TOL:
        problems.append(f"{label}：渲图 {w}×{h}px ≠ A4 {sh['widthPt']}×{sh['heightPt']}pt @{DPI}dpi 的 {exp_w}×{exp_h}px（档 {PX_TOL}px）")
    short_edge = min(w, h)
    if abs(short_edge - 1240) > 2:
        problems.append(f"{label}：A4 短边渲图 {short_edge}px，离 brief §6 #3 的 ≈1240px 超过 2px（长边 {max(w, h)}px）")
    s = DPI / 72.0
    if not (sh.get("cells") or []):
        problems.append(f"{label}：plan-json 里没有 cells[]，无法把版面切成 cells×rows 的方块")
    stats = []
    for c in sh.get("cells") or []:
        # 格框 pt → 像素：PDF 的 y 轴向上，渲图的 y 轴向下（换算只有这一处）；亚像素取整 ≤ 1px
        x0, x1 = int(round(c["x"] * s)), int(round((c["x"] + c["w"]) * s))
        top = sh["heightPt"] - (c["y"] + c["h"])
        y0, y1 = int(round(top * s)), int(round((top + c["h"]) * s))
        if abs((x1 - x0) - c["w"] * s) > PX_TOL or abs((y1 - y0) - c["h"] * s) > PX_TOL:
            problems.append(f"{label} slot {c['slot']}：格框换算到像素的误差超过 {PX_TOL}px（{c['w']}×{c['h']}pt → {x1 - x0}×{y1 - y0}px）")
        x0, x1 = max(0, min(w, x0)), max(0, min(w, x1))
        y0, y1 = max(0, min(h, y0)), max(0, min(h, y1))
        cnt = Counter()
        for y in range(y0, y1):
            cnt.update(raw[y * w + x0:y * w + x1])
        n = sum(cnt.values())
        if n == 0:
            problems.append(f"{label} slot {c['slot']}：格框在渲图里零像素（{x0},{y0}–{x1},{y1}）")
            stats.append(f"格{c['slot']}=0px")
            continue
        mean = sum(v * k for v, k in cnt.items()) / n
        var = sum(k * (v - mean) ** 2 for v, k in cnt.items()) / n
        std = math.sqrt(var)
        ink = sum(k for v, k in cnt.items() if v < 200) / n
        if std <= STD_MIN:
            problems.append(f"{label} slot {c['slot']}：像素标准差 {std:.2f} ≤ {STD_MIN}（空白格/纯白格必红；均值 {mean:.1f}、墨迹占比 {ink:.4f}）")
        stats.append(f"格{c['slot']} std={std:.2f}（均值 {mean:.1f}/墨 {ink * 100:.2f}%）")
    evidence.append(f"{label} {os.path.basename(pngs[0])} {w}×{h}px（短边 {short_edge}）：" + "，".join(stats))

detail = (f"三张各有 pdftoppm -r {DPI} 的 png+pgm（纯 python 读 PGM 算方差：本机无 numpy/PIL）。逐格（按 plan-json 的 cells[]，"
          f"就是 cols×rows 的方块）像素标准差全部 > {STD_MIN}：" + "；".join(evidence) +
          "。口径：std 能抓「整格全白」，抓不住「内容偏移出格/半格/灰度极淡」，也抓不到纸（brief §6 #3）"
          if not problems else "红：" + " ｜ ".join(problems) + f"（实到证据 {evidence}）")
print(json.dumps({"name": "render_precheck", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "render_precheck" "S2-P1c §3 渲图逐格方差块"

  # ---- 4) print_gate_passed（brief §6 #4）：只跑 print_ipp.sh 的 gate() 段，零 ipptool（不许真送打两次）
  bash -n tools/print_ipp.sh > "${pg_tsv}.log" 2>&1
  pg_syntax=$?
  gate_src=$(awk '/^gate\(\) \{/,/^\}/' tools/print_ipp.sh)
  printf '%s\n' "$gate_src" > "$pg_src"
  : > "$pg_tsv"
  if [ "$pg_syntax" -eq 0 ] && [ -n "$gate_src" ] && [ -s "$sample_list" ]; then
    gs -q -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -sOutputFile="$blank_pdf" \
       -c "<</PageSize [595 842] /ImagingBBox null>> setpagedevice" -c "showpage" > /dev/null 2>&1
    while IFS=$'\t' read -r label pdf js plan_sha pdf_sha; do
      [ -n "$pdf" ] || continue
      out=$( ( set -uo pipefail; F="$pdf"; eval "$gate_src"; gate ) 2>&1 ); rc=$?
      printf '%s\t%s\t%s\t%s\n' "$label" "$pdf" "$rc" "$(printf '%s' "$out" | tr '\n' ' ')" >> "$pg_tsv"
    done < "$sample_list"
    out=$( ( set -uo pipefail; F="$blank_pdf"; eval "$gate_src"; gate ) 2>&1 ); rc=$?
    printf '%s\t%s\t%s\t%s\n' "BLANK" "$blank_pdf" "$rc" "$(printf '%s' "$out" | tr '\n' ' ')" >> "$pg_tsv"
  fi
  python3 - "$pg_tsv" "$pg_syntax" "$sample_list" "$blank_pdf" "$pg_src" <<'PY' >> "$checks_file"
import json, os, sys

pg_path, syntax_rc, list_path, blank_pdf, pg_src_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
syntax_rc = int(syntax_rc)
WANT_LABELS = [l.split("\t")[0] for l in open(list_path, encoding="utf-8")] if os.path.isfile(list_path) else ["S1", "S2", "S3"]
try:
    rows = [l.rstrip("\n").split("\t") for l in open(pg_path, encoding="utf-8") if l.strip()]
except Exception:
    rows = []
by_label = {r[0]: r for r in rows if r}

problems = []
if syntax_rc != 0:
    problems.append(f"bash -n tools/print_ipp.sh 退出 {syntax_rc}：闸门段的语法闸门先红")
gate_src = ""
if os.path.isfile(pg_src_path):
    gate_src = open(pg_src_path, encoding="utf-8", errors="replace").read()
if not gate_src.strip():
    problems.append(f"从 tools/print_ipp.sh 里抠不出 gate() 段（{pg_src_path} 是空的；函数名/大括号位置变了？）：判据只能自己重写闸门 = 两套契约")
elif "ipptool" in gate_src or "FILE " in gate_src:
    problems.append(f"被执行的那段 gate() 里出现了 ipptool/FILE（{pg_src_path}）：那不是「只跑闸门段」，那是真送打")
elif "pdfinfo" not in gate_src or "bbox" not in gate_src:
    problems.append(f"被执行的那段 gate() 里没有 pdfinfo/gs bbox 检查（{pg_src_path}）：抠出来的不是 brief §5 锚的那个闸门")

lines, blank_note = [], None
for label in WANT_LABELS:
    r = by_label.get(label)
    if r is None:
        problems.append(f"{label}：闸门段没有跑过它（{pg_path} 里没有这一行；判据 2 没产出合格样张？）")
        continue
    rc, line = int(r[2]), r[3]
    if rc != 0:
        problems.append(f"{label}：闸门拒绝（rc={rc}）：{line}")
    elif "页有墨迹" not in line:
        problems.append(f"{label}：闸门说通过但没给出「N 页，M 页有墨迹」：{line}")
    else:
        lines.append(f"{label} {line}")
blank = by_label.get("BLANK")
if blank is None:
    problems.append("负控制缺失：闸门段没在一张全白 A4 上跑过 ⇒ 无法证明这段不是空转（判据自己也会瞎）")
elif int(blank[2]) == 0:
    problems.append(f"负控制红：全白 A4 {blank_pdf} 没被闸门拒（rc=0，输出 {blank[3]}）：闸门段抓不住空白页")
else:
    blank_note = f"负控制 {blank[1]}（全白 A4）被拒：rc={blank[2]}「{blank[3][:60]}」"

ok = not problems
detail = (f"对三张各跑一次 print_ipp.sh 的 gate() 段（bash -n 通过；从脚本原文抠 gate() 逐字执行，不是另写一份等价检查："
          f"抠出来的段里零 ipptool/FILE ⇒ 这条判据不可能真送打，真打的次数不受本判据影响）："
          + "；".join(lines) + f"；{blank_note}。口径：闸门只证明「不是空白页、不是坏 PDF」，不证明纸对"
          if ok else "红：" + " ｜ ".join(problems))
print(json.dumps({"name": "print_gate_passed", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "print_gate_passed" "S2-P1c §4 送打闸门段块"

  # ---- 5) paper_log（brief §6 #5）：台账恰好 3 行 / 合计 3 张 / 每行有 job，并与真打记录对上
  python3 - "docs/paper-budget.md" "$print_log" "$sample_list" <<'PY' >> "$checks_file"
import hashlib, json, os, re, sys

budget, print_log, list_path = sys.argv[1], sys.argv[2], sys.argv[3]
MAX_ROWS, MAX_SHEETS = 3, 3     # brief §0 / §6 #5：>3 = 红（超预算）

samples = []
if os.path.isfile(list_path):
    for line in open(list_path, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 5:
            samples.append(f)          # label pdf plan-json plan_sha pdf_sha
printed = {}
if os.path.isfile(print_log):
    for line in open(print_log, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 5:
            printed[f[0]] = f          # label pdf plan_sha job gate_line

rows = []


def ledger_shaped(cols):
    """台账行的形状（宿主裁定 2026-12-06，S5-P4 判据 1 那一轮）：日期列以 2026 开头、列数 ≥6、且有 job 标识。
    上游 ff2e4ad 在 docs/paper-budget.md 里加的「构成与归属」汇总表不是真打记录，不该被本判据数进来。"""
    return len(cols) >= 6 and cols[0].startswith("2026") and re.search(r"\d+", cols[1]) is not None


for lineno, line in enumerate(open(budget, encoding="utf-8"), 1):
    if line.lstrip().startswith("|") and "S2-P1c" in line:
        cols = [c.strip() for c in line.strip().strip("|").split("|")]
        if not ledger_shaped(cols):
            continue
        rows.append((lineno, cols, line))

problems, evidence = [], []
if len(rows) != MAX_ROWS:
    problems.append(f"docs/paper-budget.md 的台账里含「S2-P1c」的行 {len(rows)} 行，要求恰好 {MAX_ROWS} 行（>{MAX_ROWS} = 超预算；只数台账形状的行：日期列以 2026 开头 + 列数 ≥6 + 有 job 标识）")
total = 0
for lineno, cols, _ in rows:
    job = cols[1] if len(cols) > 1 else ""
    sheets_txt = cols[3] if len(cols) > 3 else ""
    m = re.search(r"\d+", sheets_txt)
    if not m:
        problems.append(f"第 {lineno} 行的张数列读不出数字（{sheets_txt!r}）")
        continue
    total += int(m.group())
    if not job:
        problems.append(f"第 {lineno} 行没有 job 名（张数 {sheets_txt}）")
    evidence.append(f"第 {lineno} 行 job={job!r} 张数={int(m.group())} 内容={cols[2][:40]!r}")
if total > MAX_SHEETS:
    problems.append(f"S2-P1c 的张数合计 {total} > {MAX_SHEETS}（超预算，brief §0）")
elif rows and total != MAX_SHEETS:
    problems.append(f"S2-P1c 的张数合计 {total}，要求 {MAX_SHEETS}")

# 「行存在但没真打」必须在这里被抓：台账行 ↔ tmp/S2-P1c/print-jobs.tsv 的 job 记录 ↔ 盘上 PDF 的字节
if not samples:
    problems.append(f"读不到 {list_path}：无法把台账行对应到盘上的三份产物")
if not printed:
    problems.append(f"读不到 {print_log}（或它是空的）：台账里有行但没有真打记录 —— 这正是 brief §6 #5 要抓的那半边")
else:
    for label, pdf, js, plan_sha, pdf_sha in samples:
        rec = printed.get(label)
        if rec is None:
            problems.append(f"{label}：{print_log} 里没有它的真打记录（台账行没有对应的 job）")
            continue
        rec_plan_sha, job = rec[2], rec[3]
        if not job:
            problems.append(f"{label}：真打记录的 job 字段是空的（{print_log}）")
        if not os.path.isfile(js):
            problems.append(f"{label}：盘上没有 {js}，无法把版面与真打记录对齐")
            continue
        live_plan_sha = hashlib.sha256(open(js, "rb").read()).hexdigest()
        if live_plan_sha != rec_plan_sha:
            problems.append(f"{label}：本轮生成的 plan-json sha256={live_plan_sha[:12]}… ≠ 真打记录记的 {rec_plan_sha[:12]}… "
                            f"⇒ 台账守的那张纸不是本轮产物（版面变了；绑 plan-json 不绑 PDF 字节：nupcli 产物的 /ID 是随机的）")
        ids = re.findall(r"\d+", job)
        row_hit = next((c for _, c, _ in rows if any(i and i in " ".join(c) for i in ids)), None)
        if row_hit is None:
            problems.append(f"{label}：真打记录的 job（{job}）没有出现在任何一条台账行里（job 名没落账）")
        else:
            evidence.append(f"{label} 版面 sha256={live_plan_sha[:12]}… = 记录值（本轮 PDF 字节 sha256={pdf_sha[:12]}…：nupcli 产物的 /ID 随机，字节哈希每次不同，所以不作对账依据），job={job} 已落账")

detail = (f"台账恰好 {len(rows)} 行 / 合计 {total} 张（≤{MAX_SHEETS}）；真打记录 {len(printed)} 条；" + "；".join(evidence) +
          "。口径：这条守的是「台账行 ↔ job 记录 ↔ 本轮版面（plan-json sha256）」的对应关系，不证明纸本身（print_ipp.sh 自己写明 completed ≠ 出纸）"
          if not problems else "红：" + " ｜ ".join(problems) +
          f"（实到 {len(rows)} 行 / 合计 {total} 张；真打记录 {len(printed)} 条；行证据 {evidence}）")
print(json.dumps({"name": "paper_log", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "paper_log" "S2-P1c §5 台账与真打记录对账块"

  # ---- 6) gate_contract（brief §6 #6）：5 条名字集合相等、无重名、detail 非空、skipped 在本分支算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S2P1C = {
    "s2p1b_gate", "sample_pdfs_built", "render_precheck", "print_gate_passed", "paper_log",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S2P1C) - set(names))
extra = sorted(set(names) - set(EXPECTED_S2P1C))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S2P1C)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（brief §6 #6：skipped 在这里算红）。"
              "**纸上的「对不对」机械判不了，机械只能守到送打前**：本分支六条全是「PDF 壳 + 渲图像素方差 + 送打闸门 + 台账对账」，"
              "不是纸本身；纸上方向/页序/大小/无空白格由用户目视（brief §7 H3）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S2P1C)} 条，实到 {len(names)} 条。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S2-P1c §6 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S3-P2a 分支（docs/briefs/S3-P2a.md §6）
# 7 条判据 + gate_contract（名字进 EXPECTED_S3P2A）：
#   1 s2p1c_gate  2 app_builds  3 device_online  4 app_installs  5 ondevice_plan_matches
#   6 ondevice_pdf_valid  7 app_no_geometry      + gate_contract（第 8 条发射）
# 计数口径（宿主 2026-12-06 裁定，照 S2-P1c `tools/verify.sh` 的先例）：EXPECTED_S3P2A 列 **7 名**
# （不含 gate_contract 自己），发射总数 **8**；brief §8 #1 的「全绿」指发射总数。等式写进判据 8 的 detail。
# 零调用 add_skipped：brief §6 抬头写死「设备不可用 = 红」，判据 8 再把任何 skipped 算红（双保险）。
# 顺序不是随意的：判据 5/6 需要判据 1 的子 gate 现跑的 :cli:installDist（Linux 侧 nupcli）与
# 判据 3/4 的装机结果；装机没成时 5/6 记红而不是 skipped（注入格 c 就是来验这一条）。
# 宿主 2026-12-06 review r1 裁定（docs/decisions.md 末行）在本分支加两条**闸门**（判据条数不变，仍 8 发射）：
#   F1 新鲜度：判据 4 里断言「设备上已装的那份 == 本轮构建的那份」（sha256 + lastUpdateTime >= APK mtime），
#      且 installs_ok 成为判据 5/6 的前置 —— 判据 4 红时 5/6 直接记红（旧代码只在文案里这么写，没实现）。
#   F2 来源绑定：判据 5 里 push/mkdir/rm/logcat-clear/broadcast 的退出码全部参与判定，设备上那份输入要核
#      size+sha256，广播前产物必须删干净、广播后两文件必须都在，且清空后的 logcat 里必须有本轮的
#      `NetworkPrint: selftest rc=0` —— 绑不上就不比对（绿只能来自本轮产出）。
if [ "$sprint" = "S3-P2a" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-900}      # 判据 1 的子 gate 里要跑一整轮 S2-P1c（含 gradle + 渲图）
  GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-600}      # 与 S1-P0/S2-P1b 的 gradle_skeleton 同一档
  dir=tmp/S3-P2a
  mkdir -p "$dir"
  nupcli_bin=cli/build/install/nupcli/bin/nupcli
  s2p1c_log=tmp/S3-P2a.s2p1c.gate.out
  gradle_log=tmp/S3-P2a.gradle.log
  apk=app/build/outputs/apk/debug/app-debug.apk
  pkg=com.networkprint.app
  # brief §7 H5：无线 adb 的端口会变（30000–50000）。默认写死在这里，S3A_DEVICE 覆盖；
  # 「端口变了」不是失败，但**必须现形**（注入格 c 改这个常量，期望 device_online 与它下面的都红）。
  device=${S3A_DEVICE:-127.0.0.1:1}          # 真值在 tools/env.local.sh（未配 ⇒ 占位地址 ⇒ device_online 记红）
  input_pdf=tmp/a4doc.pdf                    # 判据 5 的「同一输入」：两侧同一个文件（入库 fixture）
  task_up=9
  task_order=across
  task_margin=4
  task_paper=a4                              # tmp/a4doc.pdf = 6 页 A4 竖版（实测 pypdf：6 页、MediaBox 0 0 595 842）× up 9 ⇒ 1 版 ⇒ brief §6 #6 的「页数=1」
  dev_in=/sdcard/Android/data/$pkg/files/in/a4doc.pdf
  dev_out=/sdcard/Android/data/$pkg/files/S3a
  dev_plan=$dir/device-plan.json
  dev_pdf=$dir/device-out.pdf
  linux_plan=$dir/linux-plan.json
  linux_pdf=$dir/linux-out.pdf
  parity=$dir/parity.tsv                     # 判据 5 写、报告 §4 读（差异表单一来源；空表 = 0 差异）
  install_log=$dir/install.txt
  bcast_log=$dir/broadcast.txt
  logcat_dump=$dir/logcat.txt
  adb_devices_txt=$dir/adb-devices.txt
  installed_apk=$dir/installed-base.apk      # F1-1 的备用路：设备侧 sha256sum 不通时 adb pull 下来本机算
  installs_ok="no"     # F1-3 的闸门：判据 4 绿（含两条新鲜度断言）才允许判据 5/6 真跑，否则直接记红
  binding_ok="no"      # F2 的闸门：产物来源绑上本轮广播，才允许判据 6 读 pull 回来的那两份
  fresh_note=""        # 判据 4 的新鲜度证据原文，写进判据 5 的绿 detail（两条判据必须说同一件事）

  # ---- 1) s2p1c_gate（brief §6 #1）：子进程 tools/verify.sh S2-P1c 必须 6/6 全绿；红只记在本条
  if ! command -v timeout > /dev/null 2>&1 || [ ! -x tools/verify.sh ]; then
    add_check "s2p1c_gate" "false" "缺 timeout 或 tools/verify.sh 不可执行：继承的 6 条判据无法判定（本分支不记 skipped，brief §6 抬头）"
  else
    timeout "$ENGINE_TIMEOUT" tools/verify.sh S2-P1c > "$s2p1c_log" 2>&1
    s2p1c_rc=$?
    python3 - "$s2p1c_rc" "$s2p1c_log" <<'PY' >> "$checks_file"
import json, sys

rc_raw, log_path = sys.argv[1], sys.argv[2]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw
WANT = 6           # brief §8 #1：S2-P1c 必须 6/6（5 条 + gate_contract）


def tail(path, n):
    try:
        return open(path, encoding="utf-8", errors="replace").read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了 {path}：{e}）"


doc = None
try:
    for line in reversed([l for l in open(log_path, encoding="utf-8").read().splitlines() if l.strip()]):
        if line.lstrip().startswith("{"):
            doc = json.loads(line)
            break
except Exception:
    doc = None
if doc is None:
    print(json.dumps({"name": "s2p1c_gate", "ok": False,
                      "detail": f"子进程 tools/verify.sh S2-P1c（exit {rc}）的 stdout 里没有末行 JSON：继承的判据无法判定；日志尾：{tail(log_path, 300)}"},
                     ensure_ascii=False))
    raise SystemExit
checks = doc.get("checks") or []
red = [c.get("name") for c in checks if not c.get("ok")]
skipped = [c.get("name") for c in checks if c.get("ok_skipped")]
ok = rc == 0 and doc.get("passed") is True and not red and not skipped and len(checks) == WANT
detail = (f"子进程 tools/verify.sh S2-P1c：{len(checks)}/{WANT} 绿（exit {rc}、passed=True、skipped 0 条）；"
          "判据未复制、上游五个分支一行未改；这一轮 :cli:installDist 产出的 nupcli 是判据 5 的 Linux 侧参照"
          if ok else
          f"子进程 tools/verify.sh S2-P1c 红：exit {rc}、passed={doc.get('passed')}、{len(checks)} 条里红 {len(red)} 条、skipped {skipped}；"
          f"红名单 {red}；日志尾：{tail(log_path, 200)}")
print(json.dumps({"name": "s2p1c_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "s2p1c_gate" "S3-P2a §1 S2-P1c gate 继承块"
  fi

  # ---- 2) app_builds（brief §6 #2）：真跑 :app:assembleDebug（--rerun-tasks + 非 UP-TO-DATE 的 task 行）
  #      + APK 存在 + aapt2 dump badging 读得出 package / launchable-activity（brief §8 #4）。
  # gradle 命令**不带 -P**：android.useAndroidX 在 gradle.properties 里（宿主裁定 B4）。
  if ! command -v java > /dev/null 2>&1; then
    add_check "app_builds" "false" "no JDK（java 不在 PATH）：本分支不许记 skipped（brief §6 抬头），判据直接红"
  elif ! command -v timeout > /dev/null 2>&1; then
    add_check "app_builds" "false" "没有 timeout 命令，不允许无上限地跑 gradle"
  elif [ ! -x ./gradlew ]; then
    add_check "app_builds" "false" "缺 ./gradlew：本分支不许退回系统 gradle（wrapper 是 implementation-plan §1.1 的选型）"
  else
    sdk_dir=$(sed -n 's/^sdk\.dir=//p' local.properties 2>/dev/null | tr -d '\r')
    [ -z "$sdk_dir" ] && sdk_dir=${ANDROID_HOME:-}
    aapt2=$(ls -1 "$sdk_dir"/build-tools/*/aapt2 2>/dev/null | sort | tail -1)
    started=$SECONDS
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :app:assembleDebug > "$gradle_log" 2>&1
    rc=$?
    spent=$((SECONDS - started))
    all_task_lines=$(grep -E '^> Task ' "$gradle_log" 2>/dev/null | tr '\n' ' ' || true)
    app_line=$(grep -E '^> Task :app:assembleDebug( |$)' "$gradle_log" 2>/dev/null \
      | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1 || true)
    dex_line=$(grep -E '^> Task :app:dexBuilderDebug( |$)' "$gradle_log" 2>/dev/null \
      | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1 || true)
    jvm_line=$(grep -E '^org\.gradle\.jvmargs=' gradle.properties 2>/dev/null | head -1)
    badging=""
    apk_note=""
    if [ -f "$apk" ]; then
      apk_note="$apk $(wc -c < "$apk" | tr -d ' ') B"
      if [ -n "$aapt2" ]; then
        badging=$("$aapt2" dump badging "$apk" 2>&1 | grep -E '^package: |^launchable-activity: ' | tr '\n' ' ')
      fi
    fi
    if [ "$rc" -ne 0 ]; then
      add_check "app_builds" "false" "./gradlew --rerun-tasks :app:assembleDebug 失败（exit $rc，${spent}s）：$(tail -c 400 "$gradle_log" | tr '\n' ' ')"
    elif [ -z "$app_line" ]; then
      add_check "app_builds" "false" "exit 0 但没有一条真执行的 :app:assembleDebug（§9.y 的假绿）：要求非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED；日志全部 task 行 [${all_task_lines}]"
    elif [ ! -f "$apk" ]; then
      add_check "app_builds" "false" "task 真执行了但没有 $apk（brief §1 的可演示入口不成立）；日志全部 task 行 [${all_task_lines}]"
    elif [ -z "$badging" ]; then
      add_check "app_builds" "false" "aapt2（${aapt2:-未找到，sdk.dir=$sdk_dir}）读不出 package/launchable-activity（brief §8 #4）：$apk_note"
    else
      add_check "app_builds" "true" "真跑证据：\"$app_line\"（非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED；--console=plain + --rerun-tasks）；\"$dex_line\"（设备侧那份 PDF 管道要 dex 进 APK，这一行是它真进场的证据）；$apk_note；aapt2 dump badging 原文：${badging}；rc=0，${spent}s（timeout ${GRADLE_TIMEOUT}s，日志 $gradle_log）；gradle 命令不带 -P、也不带内存旗标（android.useAndroidX 与构建内存都在 gradle.properties：B4 + D1(a)）；这一条存在的原因：默认 daemon 是 -Xmx512m/384m metaspace，判据 1 的整链之后再跑 :app 就在 mergeExtDexDebug 上 OOM（tmp/S3-P2a.gradle.log），内存写在 properties 里 ⇒ 手跑与 gate 跑同一个条件；gradle.properties 现值 [$jvm_line]"
    fi
  fi
  guard_segment 0 "app_builds" "S3-P2a §2 app 构建块"

  # ---- 3) device_online（brief §6 #3）：adb devices 里有这台机器且 state=device；model / SDK 都对
  if ! command -v adb > /dev/null 2>&1; then
    add_check "device_online" "false" "没有 adb（brief §0 的可跑清单里有 adb）：设备判据全部无法判定，本分支不许 skipped ⇒ 记红"
  else
    timeout 60 adb devices -l > "$adb_devices_txt" 2>&1
    state=$(awk -v d="$device" '$1==d {print $2}' "$adb_devices_txt" 2>/dev/null | head -1)
    reconnect_note=""
    if [ "$state" != "device" ]; then
      # brief §0：端口会变 ⇒ 先 disconnect 再 connect 一次（允许恢复动作；不是「端口变了就当绿」）。
      timeout 60 adb disconnect "$device" > /dev/null 2>&1
      reconnect_note=$(timeout 60 adb connect "$device" 2>&1 | tr '\n' ' ')
      timeout 60 adb devices -l > "$adb_devices_txt" 2>&1
      state=$(awk -v d="$device" '$1==d {print $2}' "$adb_devices_txt" 2>/dev/null | head -1)
    fi
    model=$(timeout 60 adb -s "$device" shell getprop ro.product.model 2>/dev/null | tr -d '\r\n')
    sdk=$(timeout 60 adb -s "$device" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n')
    if [ "$state" != "device" ]; then
      add_check "device_online" "false" "adb devices 里没有 state=device 的 $device（重连尝试：${reconnect_note:-无}）；原始行：$(tr '\n' ' ' < "$adb_devices_txt")（brief §7 H5 可用 S3A_DEVICE 覆盖端口；这里红，不静默跳过）"
    elif [ "$model" != "AGT-AN00" ] || [ "$sdk" != "35" ]; then
      add_check "device_online" "false" "$device 在线但属性不对：ro.product.model=$model（期望 AGT-AN00）、ro.build.version.sdk=$sdk（期望 35）；原始行：$(tr '\n' ' ' < "$adb_devices_txt")"
    else
      add_check "device_online" "true" "adb devices 原文行 [$(grep -F "$device" "$adb_devices_txt" 2>/dev/null | tr '\n' ' ' | tr -s ' ')]；getprop ro.product.model=$model、ro.build.version.sdk=$sdk（brief §5 的两条锚点）；设备串 = $device（S3A_DEVICE 可覆盖，brief §7 H5）"
    fi
  fi
  guard_segment 0 "device_online" "S3-P2a §3 设备在线块"

  # ---- 4) app_installs（brief §6 #4 + 宿主 2026-12-06 review r1 裁定 F1）：install -r rc=0 → pm list packages
  #      含包名 → force-stop → am start 回 Starting: 且 3 s 内 dumpsys activity activities 里出现该包，
  #      再加两条新鲜度硬断言（裁定 F1-1/F1-2：上一轮 app_installs 红与 ondevice_* 绿同轮出现，
  #      量的是 28 分钟前的旧 APK，因为设备端跑的是哪一份只进 detail 文本、不进判定）：
  #        ① 设备上已装的那份（pm path 的 base.apk）的 sha256 == 本机 sha256sum $apk；
  #        ② dumpsys package 的 lastUpdateTime >= 本轮 APK 的 mtime，两个值都换算到**设备自己的时钟**上比
  #           （本机 HKT / 设备 CST 同为 +08，实测差 2 s；用设备侧 date 渲染可把 TZ 差消掉）。
  installs_ok="no"
  if ! command -v adb > /dev/null 2>&1; then
    add_check "app_installs" "false" "没有 adb：装机判据无法判定（本分支不许 skipped）"
  elif [ ! -f "$apk" ]; then
    add_check "app_installs" "false" "没有 $apk（判据 2 已经红了）：装机判据无从谈起"
  else
    timeout 300 adb -s "$device" install -r "$apk" > "$install_log" 2>&1
    install_rc=$?
    pkgs=$(timeout 60 adb -s "$device" shell pm list packages 2>/dev/null | tr -d '\r' | grep -c "^package:$pkg\$")
    start_line=$(timeout 60 adb -s "$device" shell am force-stop "$pkg" 2>&1 | tr -d '\r')
    start_line=$(timeout 60 adb -s "$device" shell am start -n "$pkg/.MainActivity" 2>&1 | tr '\n' ' ' | tr -s ' ')
    sleep 3
    dump_hit=$(timeout 60 adb -s "$device" shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -c "$pkg")
    install_reason=""
    if grep -q "INSTALL_FAILED_ABORTED" "$install_log" 2>/dev/null; then
      install_reason=" 同一台机器上用 pm install-create/-write/-commit 流式装法也试过，回的同一条：INSTALL_FAILED_ABORTED: User rejected permissions（Honor 包安装器要用户在手机上点允许 / 开「通过 USB 安装」）。"
    fi

    # F1-1：已装 APK 的哈希（主路 = 设备侧 sha256sum；备用路 = adb pull 后本机算）
    apk_sha=$(sha256sum "$apk" 2>/dev/null | awk '{print $1}')
    apk_epoch=$(date -r "$apk" +%s 2>/dev/null)
    apk_stamp=$(date -r "$apk" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
    installed_paths=$(timeout 60 adb -s "$device" shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
    installed_path=$(printf '%s\n' "$installed_paths" | head -1)
    installed_n=$(printf '%s\n' "$installed_paths" | grep -c .)
    installed_sha=""
    installed_via="设备侧 sha256sum $installed_path"
    if [ -n "$installed_path" ]; then
      installed_sha=$(timeout 120 adb -s "$device" shell sha256sum "$installed_path" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
    fi
    if ! printf '%s' "$installed_sha" | grep -qE '^[0-9a-f]{64}$'; then
      installed_sha=""
      if [ -n "$installed_path" ]; then
        timeout 180 adb -s "$device" pull "$installed_path" "$installed_apk" > "$dir/pull-installed.txt" 2>&1
        if [ $? -eq 0 ] && [ -s "$installed_apk" ]; then
          installed_sha=$(sha256sum "$installed_apk" 2>/dev/null | awk '{print $1}')
          installed_via="adb pull $installed_path → $installed_apk 后本机 sha256sum"
        fi
      fi
    fi

    # F1-2：lastUpdateTime vs 本轮 APK mtime（两边都用设备侧 date 换算成 epoch 秒）
    last_update_line=$(timeout 60 adb -s "$device" shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' \
      | grep -oE 'lastUpdateTime=[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' | head -1)
    last_update=${last_update_line#lastUpdateTime=}
    last_update_epoch=""
    apk_stamp_dev=""; apk_epoch_dev=""
    if printf '%s' "$last_update" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'; then
      last_update_epoch=$(timeout 60 adb -s "$device" shell "date -d '${last_update}' +%s" 2>/dev/null | tr -d '\r\n ')
    fi
    if printf '%s' "$apk_epoch" | grep -qE '^[0-9]+$'; then
      apk_stamp_dev=$(timeout 60 adb -s "$device" shell "date -d '@${apk_epoch}' '+%Y-%m-%d %H:%M:%S'" 2>/dev/null | tr -d '\r\n')
      apk_epoch_dev=$(timeout 60 adb -s "$device" shell "date -d '@${apk_epoch}' +%s" 2>/dev/null | tr -d '\r\n ')
    fi
    dev_now=$(timeout 60 adb -s "$device" shell date +%s 2>/dev/null | tr -d '\r\n ')
    skew="n/a"
    printf '%s' "$dev_now" | grep -qE '^[0-9]+$' && skew=$((dev_now - $(date +%s)))

    fresh=""
    if [ -z "$apk_sha" ]; then
      fresh="$fresh 本机 $apk 的 sha256 算不出来 ⇒ 新鲜度第一条无从判定；"
    elif [ -z "$installed_sha" ]; then
      fresh="$fresh 读不出设备上已装 APK 的 sha256（pm path 原文 [${installed_paths:-空}]，设备侧 sha256sum 与 adb pull 两条路都没成）⇒ 无法证明设备上装的是本轮 APK；"
    elif [ "$installed_sha" != "$apk_sha" ]; then
      fresh="$fresh 设备上已装的那份 ≠ 本轮构建的那份：设备 $installed_sha（$installed_via）vs 本机 $apk_sha（$apk，构建于 $apk_stamp）；"
    fi
    if [ -z "$last_update_epoch" ] || [ -z "$apk_epoch_dev" ]; then
      fresh="$fresh 新鲜度第二条无从判定（dumpsys 原文 [$last_update_line]；本轮 APK mtime $apk_stamp 渲染到设备时钟 = [$apk_stamp_dev] / epoch [$apk_epoch_dev]）；"
    elif [ "$last_update_epoch" -lt "$apk_epoch_dev" ]; then
      fresh="$fresh lastUpdateTime 早于本轮 APK 的构建时间 ⇒ 设备上跑的是旧构建：设备 lastUpdateTime [$last_update]（epoch $last_update_epoch）< 本轮 APK [$apk_stamp] = 设备时钟上的 [$apk_stamp_dev]（epoch $apk_epoch_dev）；"
    fi

    if [ "$install_rc" -ne 0 ] || [ "$pkgs" -eq 0 ]; then
      add_check "app_installs" "false" "adb install -r 没成（exit $install_rc；$(tr '\n' ' ' < "$install_log" | tail -c 300)）；pm list packages 命中 $pkgs 条。$install_reason 本分支不许 skipped：installs_ok=no ⇒ 判据 5/6 由闸门直接记红（设备上不是本轮 APK）。"
    elif ! printf '%s' "$start_line" | grep -q "Starting:"; then
      add_check "app_installs" "false" "am start 没回 Starting:（原文：$start_line）；包已装（pm list packages 命中 $pkgs 条）；installs_ok=no ⇒ 判据 5/6 由闸门直接记红"
    elif [ "$dump_hit" -eq 0 ]; then
      add_check "app_installs" "false" "am start 后 3 s 内 dumpsys activity activities 里没有出现 $pkg（原文 am start：$start_line；dumpsys 命中 $dump_hit 条）；installs_ok=no ⇒ 判据 5/6 由闸门直接记红"
    elif [ -n "$fresh" ]; then
      add_check "app_installs" "false" "装机三截都过了，但设备上那份不是本轮构建的 APK（宿主裁定 F1）：$fresh 设备−本机时钟差 ${skew}s（所以 lastUpdateTime 与 APK mtime 只比设备自己时钟上的两个 epoch）；本轮 pull 回来的产物一律不算本轮证据 ⇒ 判据 5/6 由 installs_ok 闸门直接记红。"
    else
      installs_ok="yes"
      fresh_note="已装 APK 的 sha256 $installed_sha（$installed_via；pm path 条数 $installed_n）== 本机 sha256sum $apk = $apk_sha；lastUpdateTime [$last_update]（设备 epoch $last_update_epoch）>= 本轮 APK mtime [$apk_stamp] = 设备时钟 [$apk_stamp_dev]（epoch $apk_epoch_dev）；设备−本机时钟差 ${skew}s"
      add_check "app_installs" "true" "adb install -r rc=0（$(tr '\n' ' ' < "$install_log" | tail -c 120)）；pm list packages 命中 $pkgs 条 package:$pkg；am force-stop → am start 原文 [$start_line]；3 s 后 dumpsys 命中 $dump_hit 行（brief §6 #4 的三截全过）；**新鲜度两条（裁定 F1）**：$fresh_note"
    fi
  fi
  guard_segment 0 "app_installs" "S3-P2a §4 装机判据块"

  # ---- 5) ondevice_plan_matches（brief §6 #5 + 宿主 2026-12-06 review r1 裁定 F1-3 闸门 + F2 来源绑定）
  #      F1-3：判据 4 红 ⇒ 这条直接记红。旧代码只在判据 4 的文案里写「判据 5/6 因此也记红」，代码没实现；
  #      而 app_installs 红与 ondevice_* 绿确实同轮出现过（tmp/verify.S3-P2a.json 上一轮）。
  #      F2：mkdir/push 的 rc 不许丢（旧代码 `> /dev/null 2>&1` 直接丢掉）；设备上那份输入核 size + sha256；
  #      广播前产物必须删干净（rc 参与判定 + 用 ls 反证）；logcat 先清，广播后必须读到**本轮**的 selftest rc=0；
  #      广播的 adb 退出码与 `Broadcast completed: result=` 都必须为 0；广播后两文件必须都在（不在 = 本次没产出）。
  #      任一不成立 ⇒ 这条直接红，不进比对（旧代码 pull 的是固定路径，UI 遗留文件会被当本轮产物）。
  rm -f "$dev_plan" "$dev_pdf"
  if ! command -v adb > /dev/null 2>&1 || [ ! -f "$apk" ]; then
    add_check "ondevice_plan_matches" "false" "没有 adb 或没有 APK：设备端自检无从谈起（本分支不许 skipped，brief §6 抬头）"
  elif [ "$installs_ok" != "yes" ]; then
    add_check "ondevice_plan_matches" "false" "判据 4 红 ⇒ 设备上那份不是本轮构建的 APK（装机三截或两条新鲜度断言至少一条没成，原文见 app_installs 的 detail）：本轮不 pull、不比对，直接记红（裁定 F1-3：「判据 4 红 ⇒ 5/6 也红」从文案变成代码）"
  else
    f2=""
    timeout 120 adb -s "$device" shell mkdir -p "/sdcard/Android/data/$pkg/files/in" > "$dir/mkdir-in.txt" 2>&1
    mkdir_rc=$?
    if [ "$mkdir_rc" -ne 0 ]; then f2="$f2 adb shell mkdir -p 失败（exit $mkdir_rc：$(tr '\n' ' ' < "$dir/mkdir-in.txt" | tail -c 160)）；"; fi
    timeout 120 adb -s "$device" push "$input_pdf" "$dev_in" > "$dir/push-input.txt" 2>&1
    push_rc=$?
    if [ "$push_rc" -ne 0 ]; then f2="$f2 adb push $input_pdf → $dev_in 失败（exit $push_rc：$(tr '\n' ' ' < "$dir/push-input.txt" | tail -c 160)）——旧代码把这里的 rc 丢了，上一轮 result=2 的归因就分不清是 push 没成还是设备读不到；"; fi
    # 裁定 F2-3：push 完必须核「设备上那份 == 本机这份」（stat 的 size + 设备侧 sha256sum）
    local_in_size=$(wc -c < "$input_pdf" 2>/dev/null | tr -d ' \n')
    local_in_sha=$(sha256sum "$input_pdf" 2>/dev/null | awk '{print $1}')
    dev_in_size=$(timeout 60 adb -s "$device" shell stat -c "%s" "$dev_in" 2>/dev/null | tr -d '\r\n ')
    dev_in_sha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
    if [ "$local_in_size" != "$dev_in_size" ]; then f2="$f2 设备上的输入与本机不是同一份：size 本机 $local_in_size vs 设备 stat -c %s = $dev_in_size（$dev_in）；"; fi
    if [ -z "$dev_in_sha" ] || [ "$local_in_sha" != "$dev_in_sha" ]; then f2="$f2 设备上的输入与本机不是同一份：sha256 本机 [$local_in_sha] vs 设备 [$dev_in_sha]（读不出也算红）；"; fi
    # 裁定 F2-1：广播前删掉两个产物 + 反证删干净了；否则「本轮没产出」与「上一轮遗留」分不开
    timeout 120 adb -s "$device" shell rm -f "$dev_out/plan.json" "$dev_out/out.pdf" > "$dir/rm-artifacts.txt" 2>&1
    rm_rc=$?
    if [ "$rm_rc" -ne 0 ]; then
      f2="$f2 广播前删设备产物失败（exit $rm_rc：$(tr '\n' ' ' < "$dir/rm-artifacts.txt" | tail -c 200)）；"
    else
      # 反证：ls 同时读两个文件，rc=0 = 两个都还在（不能 grep 文本：`ls: … No such file` 里也含文件名）
      if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" > "$dir/rm-verify.txt" 2>&1; then
        f2="$f2 rm -f 的 rc=0 但设备上 $dev_out 里这两个产物还在（ls 原文 [$(tr '\n' ' ' < "$dir/rm-verify.txt")]）⇒ 产物不是本轮独占；"
      fi
    fi
    # 先清 logcat：之后读到的 NetworkPrint 行只能来自本轮（brief §5 的 -s NetworkPrint:* 口径；
    # 旧写法 `-t 800` + 不限 tag 在这台 Honor 上只覆盖 ~2 s，真正的 selftest 行会被安装器遥测顶出去）。
    timeout 60 adb -s "$device" shell logcat -c > "$dir/logcat-clear.txt" 2>&1
    clear_rc=$?
    if [ "$clear_rc" -ne 0 ]; then f2="$f2 adb logcat -c 失败（exit $clear_rc）⇒ 设备自报的 selftest rc 绑不到本轮；"; fi
    # 实测结论（tmp/reports/S3-P2a.impl.md §1.4）：adb（uid 2000）发不到 exported=false 的 manifest receiver
    # （`dumpsys activity broadcasts` 原文："skipped by policy at enqueue: Permission Denial: broadcasting Intent
    # { ... } from null (pid=..., uid=2000) to com.networkprint.app/.SelfTestReceiver is not exported from uid 10488"）。
    # 可行的写法是 run-as：广播以 app 自己的 uid 发出，receiver 保持 exported=false（H2 不变）。
    # `--user 0` 必需：run-as 里不带它会被 UserController 拒（SecurityException：
    # "broadcast asks to run as user -2 but is calling from uid u0a488"）。
    timeout 120 adb -s "$device" shell run-as "$pkg" am broadcast --user 0 \
      -a com.networkprint.app.DEBUG_SELFTEST -n "$pkg/.SelfTestReceiver" \
      --es input "$dev_in" --ei up "$task_up" --es order "$task_order" \
      --es paper "$task_paper" --es margin "$task_margin" > "$bcast_log" 2>&1
    bcast_rc=$?
    bcast_result_line=$(grep -oE 'Broadcast completed: result=[0-9-]+' "$bcast_log" 2>/dev/null | tail -1)
    if [ "$bcast_rc" -ne 0 ]; then f2="$f2 am broadcast 的 adb 退出码 $bcast_rc（原文 [$(tr '\n' ' ' < "$bcast_log" | tail -c 300)]）；"; fi
    if [ "$bcast_result_line" != "Broadcast completed: result=0" ]; then f2="$f2 广播没回 result=0（原文 [${bcast_result_line:-没有 Broadcast completed 行}]）；"; fi
    # 自检在后台线程跑（goAsync + thread）：轮询产物，最长 60 s。两文件必须**同时**在（裁定 F2-1）。
    pulled="no"
    pull_plan_rc=1
    pull_pdf_rc=1
    for _ in $(seq 1 20); do
      if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" > /dev/null 2>&1; then
        timeout 120 adb -s "$device" pull "$dev_out/plan.json" "$dev_plan" > /dev/null 2>&1
        pull_plan_rc=$?
        timeout 120 adb -s "$device" pull "$dev_out/out.pdf" "$dev_pdf" > /dev/null 2>&1
        pull_pdf_rc=$?
        if [ "$pull_plan_rc" -eq 0 ] && [ "$pull_pdf_rc" -eq 0 ] && [ -s "$dev_plan" ] && [ -s "$dev_pdf" ]; then pulled="yes"; break; fi
      fi
      sleep 3
    done
    timeout 60 adb -s "$device" shell "logcat -d -s 'NetworkPrint:*' 'AndroidRuntime:E'" > "$logcat_dump" 2>&1
    grep -E "NetworkPrint|AndroidRuntime|FATAL EXCEPTION|selftest" "$logcat_dump" > "$logcat_dump.filtered" 2>/dev/null || true
    selftest_line=$(grep -m1 -E "selftest rc=" "$logcat_dump.filtered" 2>/dev/null | tr -d '\r')
    if ! printf '%s' "$selftest_line" | grep -q "selftest rc=0"; then
      f2="$f2 本轮设备日志里没有 selftest rc=0 那一行（清过缓冲区后 logcat -s NetworkPrint:* 原文 [${selftest_line:-无}]）⇒ 产物没绑上这次广播（为什么不能只看 am broadcast：实测 goAsync 的 result 不会回到发送端，输入不存在时它照样打 result=0）；"
    fi
    if [ "$pulled" != "yes" ]; then f2="$f2 广播后 60 s 内 $dev_out/{plan.json,out.pdf} 没同时出现或没拉到非空文件（pull rc：plan=$pull_plan_rc out=$pull_pdf_rc）⇒ 本次没产出；"; fi
    binding_ok="no"
    [ -z "$f2" ] && binding_ok="yes"
    dev_build=$(timeout 60 adb -s "$device" shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -E "versionName=|lastUpdateTime=" | tr '\n' ' ')
    apk_stamp=$(date -r "$apk" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
    if [ -n "$f2" ]; then
      add_check "ondevice_plan_matches" "false" "产物来源绑定没成立（裁定 F2）：$f2 广播原文 [$(tr '\n' ' ' < "$bcast_log" | tail -c 200)]（broadcast exit $bcast_rc）；本轮设备日志尾 [$(tail -c 300 "$logcat_dump.filtered" | tr '\n' ' ')]；设备上那份构建 [$dev_build]，本轮 APK 构建于 $apk_stamp。口径：绑不上就不比对——绿只能来自「本轮删干净 → 本轮广播 rc=0 → 本轮两文件都在」这条链。"
    elif [ ! -x "$nupcli_bin" ]; then
      add_check "ondevice_plan_matches" "false" "Linux 侧参照 $nupcli_bin 不存在（判据 1 的子 gate 应当现跑 :cli:installDist）：没有参照就没有「逐字段一致」这回事"
    else
      timeout "$ENGINE_TIMEOUT" "$nupcli_bin" --up "$task_up" --order "$task_order" --margin "$task_margin" \
        --paper "$task_paper" -o "$linux_pdf" --plan-json "$linux_plan" "$input_pdf" > "$dir/nupcli.txt" 2>&1
      nup_rc=$?
      binding_note="push rc=$push_rc / 设备输入 sha256 $dev_in_sha / stat size $dev_in_size / rm rc=$rm_rc / logcat -c rc=$clear_rc / pull rc plan=$pull_plan_rc out=$pull_pdf_rc / broadcast rc $bcast_rc + [$bcast_result_line]"
      python3 - "$dev_plan" "$linux_plan" "$parity" "$nup_rc" "$input_pdf" "$task_up" "$task_order" "$task_margin" "$task_paper" "$dev_pdf" "$dev_in" "$dev_build" "$apk_stamp" "$(tail -c 300 "$logcat_dump.filtered" | tr '\n' ' ')" "$fresh_note" "$selftest_line" "$binding_note" <<'PY' >> "$checks_file"
import json, os, sys

dev_p, lin_p, parity_p, nup_rc_raw = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
input_pdf, up, order, margin, paper = sys.argv[5], sys.argv[6], sys.argv[7], sys.argv[8], sys.argv[9]
dev_pdf, dev_in = sys.argv[10], sys.argv[11]
dev_build, apk_stamp, log_tail = sys.argv[12], sys.argv[13], sys.argv[14]
fresh_note = sys.argv[15] if len(sys.argv) > 15 else ""        # 判据 4 的新鲜度两条原文（同一件事只能有一个说法）
selftest_line = sys.argv[16] if len(sys.argv) > 16 else ""      # 本轮设备自报的 rc（清空后的 logcat）
binding_note = sys.argv[17] if len(sys.argv) > 17 else ""       # 本轮 push/rm/pull/broadcast 的 rc 链
nup_rc = int(nup_rc_raw)
TOL = 1e-6          # brief §6 #5：逐字段 1e-6（比 layout-spec §2.1 的 ctmABCD 档更严：同一份 :core 没有理由差更多）

problems, rows = [], []


def cmp_row(path, a, b, tol=TOL):
    if isinstance(a, bool) or isinstance(b, bool):
        ok = a == b
        rows.append((path, repr(a), repr(b), "n/a", "ok" if ok else "DIFF"))
        if not ok:
            problems.append(f"{path}：设备端 {a!r} ≠ Linux 端 {b!r}")
        return
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        d = abs(float(a) - float(b))
        ok = d <= tol
        rows.append((path, repr(a), repr(b), f"{d:.1e}", "ok" if ok else "DIFF"))
        if not ok:
            problems.append(f"{path}：设备端 {a} ≠ Linux 端 {b}（|Δ|={d:.3e} > {tol}）")
        return
    ok = a == b
    rows.append((path, repr(a), repr(b), "n/a", "ok" if ok else "DIFF"))
    if not ok:
        problems.append(f"{path}：设备端 {a!r} ≠ Linux 端 {b!r}（字符串必须逐字等）")


if nup_rc != 0 or not os.path.exists(lin_p):
    problems.append(f"Linux 侧 nupcli exit {nup_rc}（见 tmp/S3-P2a/nupcli.txt）：没有参照产物")
else:
    try:
        dev = json.load(open(dev_p, encoding="utf-8"))
        lin = json.load(open(lin_p, encoding="utf-8"))
    except Exception as e:
        problems.append(f"两份 plan.json 读不了（{e}）")
    else:
        ds, ls = dev.get("sheets") or [], lin.get("sheets") or []
        cmp_row("sheets 数", len(ds), len(ls))
        if len(ds) != len(ls):
            problems.append(f"版数不同：设备 {len(ds)} vs Linux {len(ls)}（判据 6 的页数断言以设备端 plan 为准，见那条 detail）")
        for i in range(min(len(ds), len(ls))):
            d, l = ds[i], ls[i]
            for k in ("sheetIndex", "cols", "rows", "up", "landscape"):
                cmp_row(f"sheets[{i}].{k}", d.get(k), l.get(k))
            for k in ("widthPt", "heightPt", "cellWPt", "cellHPt"):
                cmp_row(f"sheets[{i}].{k}", d.get(k), l.get(k))
            dm, lm = d.get("minScale"), l.get("minScale")
            if (dm is None) != (lm is None):
                problems.append(f"sheets[{i}].minScale：设备 {dm} vs Linux {lm}（null 与非 null 不同）")
            else:
                cmp_row(f"sheets[{i}].minScale", dm if dm is not None else 0.0, lm if lm is not None else 0.0)
            for ci in range(max(len(d.get("cells") or []), len(l.get("cells") or []))):
                for k in ("slot", "x", "y", "w", "h"):
                    da = (d.get("cells") or [{}])[ci].get(k) if ci < len(d.get("cells") or []) else None
                    la = (l.get("cells") or [{}])[ci].get(k) if ci < len(l.get("cells") or []) else None
                    cmp_row(f"sheets[{i}].cells[{ci}].{k}", da, la)
            dp, lp = d.get("placements") or [], l.get("placements") or []
            cmp_row(f"sheets[{i}].placements 数", len(dp), len(lp))
            for pi in range(min(len(dp), len(lp))):
                a, b = dp[pi], lp[pi]
                for k in ("slot", "docIndex", "pageIndex", "srcLabel", "pageRotate", "rotateCw", "fitsInCell"):
                    cmp_row(f"sheets[{i}].placements[{pi}].{k}", a.get(k), b.get(k))
                for k in ("srcWidthPt", "srcHeightPt", "srcOriginXpt", "srcOriginYpt",
                          "effWidthPt", "effHeightPt", "scale"):
                    cmp_row(f"sheets[{i}].placements[{pi}].{k}", a.get(k), b.get(k))
                for k in ("x", "y", "w", "h"):
                    cmp_row(f"sheets[{i}].placements[{pi}].rect.{k}", (a.get("rect") or {}).get(k), (b.get("rect") or {}).get(k))
                    cmp_row(f"sheets[{i}].placements[{pi}].cell.{k}", (a.get("cell") or {}).get(k), (b.get("cell") or {}).get(k))
                ca, cb = a.get("ctm") or [], b.get("ctm") or []
                for ci2 in range(6):
                    cmp_row(f"sheets[{i}].placements[{pi}].ctm[{ci2}]",
                            ca[ci2] if ci2 < len(ca) else None, cb[ci2] if ci2 < len(cb) else None)
        dw, lw = dev.get("warnings") or [], lin.get("warnings") or []
        cmp_row("warnings 数", len(dw), len(lw))
        for wi in range(min(len(dw), len(lw))):
            cmp_row(f"warnings[{wi}].code", dw[wi].get("code"), lw[wi].get("code"))

with open(parity_p, "w", encoding="utf-8") as fh:
    fh.write("# 判据 5 的逐字段差异表（设备端 plan.json vs Linux 端 nupcli --plan-json，档 1e-6）\n")
    fh.write(f"# 输入 {input_pdf} 参数 --up {up} --order {order} --margin {margin} --paper {paper}\n")
    fh.write("field\tdevice\tlinux\tabsdiff\tverdict\n")
    for r in rows:
        fh.write("\t".join(str(x) for x in r) + "\n")
    if not problems:
        fh.write("0 差异\n")

diff_rows = sum(1 for r in rows if r[4] == "DIFF")
detail = (
    f"0 差异：{len(rows)} 个字段全部相等或 |Δ| ≤ {TOL}（brief §6 #5 要逐字段 1e-6）；"
    f"输入 {input_pdf}，参数 --up {up} --order {order} --margin {margin} --paper {paper}（两侧同一个文件、同一串参数）；"
    f"差异表 {parity_p}（{len(rows)} 行，DIFF 0 行）；设备端产物 {dev_p} + {dev_pdf}（设备上从 {dev_in} 读的输入）；"
    f"**产物来源绑定（裁定 F2）**：{binding_note}；本轮设备自报那一行 [{selftest_line}]（logcat 缓冲区已清空 ⇒ 只能来自这次广播）；"
    f"**新鲜度（裁定 F1，判据 4 原文）**：{fresh_note}；本轮设备日志尾 [{log_tail}]。"
    "比 brief 点名的字段多做的一层：sheets[] 的 cols/rows/cells/widthPt/heightPt 与 placements 的 src*/pageRotate —— "
    "设备侧那份 loader（app/pdf/AppPdfLoader.kt）与 :pdfbox 是两份实现，源矩形与 /Rotate 读法只有在这里比过才有依据"
    if not problems else
    f"红：{len(problems)} 处不一致（差异表 {parity_p} 里 {diff_rows}/{len(rows)} 行 DIFF）。前 12 条：{problems[:12]}"
)
print(json.dumps({"name": "ondevice_plan_matches", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
      guard_segment $? "ondevice_plan_matches" "S3-P2a §5 逐字段对拍块"
    fi
  fi

  # ---- 6) ondevice_pdf_valid（brief §6 #6 + 裁定 F1-3）：页数 / MediaBox / Form 无 /Matrix / /BBox = 源页 MediaBox
  #      三条沿用 S2-P1b 判据 6 的口径（pypdf 读）。另加一条「版面页不许带 /Rotate」：注入格 b 的捕手。
  #      裁定 F1-3/F2：判据 4 红（设备上不是本轮 APK）或判据 5 的来源绑定没成立 ⇒ 这条直接记红：
  #      上一轮就出现过「app_installs 红 + 这条绿」，量的却是旧 APK 的产物；只读「本轮绑定上的产物」才绿。
  if ! command -v adb > /dev/null 2>&1; then
    add_check "ondevice_pdf_valid" "false" "没有 adb：设备产物无从判定（本分支不许 skipped）"
  elif [ "$installs_ok" != "yes" ]; then
    add_check "ondevice_pdf_valid" "false" "判据 4 红 ⇒ 设备上那份不是本轮构建的 APK（原文见 app_installs 的 detail）：本轮 pull 回来的 PDF 不能算本轮产物，直接记红（裁定 F1-3，旧代码只写了文案）"
  elif [ "$binding_ok" != "yes" ]; then
    add_check "ondevice_pdf_valid" "false" "判据 5 的产物来源绑定没成立（裁定 F2：rm/push/broadcast/selftest rc 或两文件存在性至少一条没成，原文见 ondevice_plan_matches 的 detail）：不读 PDF，直接记红"
  elif [ ! -f "$dev_pdf" ] || [ ! -f "$dev_plan" ]; then
    add_check "ondevice_pdf_valid" "false" "没 pull 到 $dev_pdf / $dev_plan（判据 5 那一环没成）：本分支不许 skipped ⇒ 记红"
  else
    python3 - "$dev_pdf" "$dev_plan" "$input_pdf" <<'PY' >> "$checks_file"
import json, os, re, sys

try:
    from pypdf import PdfReader
    from pypdf.generic import ArrayObject
except Exception as e:
    print(json.dumps({"name": "ondevice_pdf_valid", "ok": False,
                      "detail": f"读不了 pypdf（{e}）：页数/MediaBox/Form 的 /Matrix 与 /BBox 都无法判定；本分支不许记 skipped"},
                     ensure_ascii=False))
    raise SystemExit

pdf_path, plan_path, src_pdf = sys.argv[1], sys.argv[2], sys.argv[3]
TOL_PT, MIN_FORM = 1e-3, 200
DO_RE = re.compile(rb"/([A-Za-z0-9_.]+)[ \t\n]+Do")
problems, evidence = [], []


def nums(v):
    try:
        return [round(float(x), 6) for x in v]
    except Exception:
        return None


try:
    plan = json.load(open(plan_path, encoding="utf-8"))
    rd = PdfReader(pdf_path)
except Exception as e:
    print(json.dumps({"name": "ondevice_pdf_valid", "ok": False,
                      "detail": f"{pdf_path} 或 {plan_path} 读不了（{e}）"}, ensure_ascii=False))
    raise SystemExit

sheets = plan.get("sheets") or []
pages = rd.pages
if len(pages) != len(sheets):
    problems.append(f"页数 {len(pages)} ≠ 本轮设备端 plan.json 的 sheets 数 {len(sheets)}（本轮任务 = {src_pdf} 的 {0 if src is None else len(src.pages)} 页 × up 9 ⇒ 1 版，即 brief §6 #6 写的「页数=1」；判据写成「页数 = 本轮 plan 的版数」这条自洽关系，注入格 a 才不会串扰到这条）")

src = PdfReader(src_pdf) if os.path.exists(src_pdf) else None
if src is None:
    problems.append(f"源 PDF {src_pdf} 读不了 ⇒ Form 的 /BBox 无法与来源页 MediaBox 对齐")

for i, page in enumerate(pages):
    if i >= len(sheets):
        problems.append(f"第 {i + 1} 页在 plan 里没有对应版")
        continue
    sh = sheets[i]
    box = page.get("/MediaBox")
    box = nums(box) if box is not None else None
    if box is None or abs(box[2] - sh["widthPt"]) > TOL_PT or abs(box[3] - sh["heightPt"]) > TOL_PT:
        problems.append(f"第 {i + 1} 页 MediaBox {box} ≠ plan ({sh['widthPt']}, {sh['heightPt']})（档 {TOL_PT}）")
    rot = page.get("/Rotate")
    if rot is not None and int(rot) % 360 != 0:
        problems.append(f"第 {i + 1} 页带 /Rotate={rot}：版面页的旋转必须已经在 ctm 里（I5），不能再带页级 /Rotate（注入格 b 写 /Rotate 90 就是这条抓的）")

    raw = b""
    cont = page.get("/Contents")
    if cont is None:
        problems.append(f"第 {i + 1} 页没有 /Contents（拼版页应该是空的 q/cm/Do/Q）")
    else:
        items = cont if isinstance(cont, ArrayObject) else [cont]
        for it in items:
            o = it.get_object() if hasattr(it, "get_object") else it
            try:
                raw += o.get_data()
            except Exception:
                pass
    res = page.get("/Resources")
    res = res.get_object() if hasattr(res, "get_object") else res
    xo = res.get("/XObject") if res is not None else None
    xo = xo.get_object() if hasattr(xo, "get_object") else xo
    forms = {}
    if xo is not None:
        for name, ref in xo.items():
            obj = ref.get_object()
            if str(obj.get("/Subtype")) == "/Form":
                forms[str(name)] = obj
    drawn = []
    for m in DO_RE.finditer(raw):
        obj = forms.get("/" + m.group(1).decode())
        if obj is not None:
            drawn.append(("/" + m.group(1).decode(), obj))
    placements = sh.get("placements") or []
    if len(drawn) != len(placements):
        problems.append(f"第 {i + 1} 页画了 {len(drawn)} 个 Form，plan 里有 {len(placements)} 个 placement")
    for j, (name, form) in enumerate(drawn):
        if "/Matrix" in form:
            problems.append(f"第 {i + 1} 页的 Form {name} 带 /Matrix={nums(form.get('/Matrix'))}：app 侧 imposer 没剥掉 PDFBox 烘进 form 的矩阵 ⇒ I5 转两次")
        bb = nums(form.get("/BBox"))
        if bb is None:
            problems.append(f"第 {i + 1} 页的 Form {name} 没有合法 /BBox（值={form.get('/BBox')}）")
            continue
        if j < len(placements) and src is not None:
            pl = placements[j]
            src_page = src.pages[pl["pageIndex"]]
            mb = nums(src_page.get("/MediaBox"))
            if mb is None or any(abs(bb[k] - mb[k]) > TOL_PT for k in range(4)):
                problems.append(f"第 {i + 1} 页的 Form {name} /BBox={bb} ≠ 来源页 p{pl['pageIndex'] + 1} 的 MediaBox {mb}（档 {TOL_PT}）")
        try:
            fb = len(form.get_data())
        except Exception:
            fb = 0
        if fb < MIN_FORM:
            problems.append(f"第 {i + 1} 页的 Form {name} 流只有 {fb} B（<{MIN_FORM}）：保矢量的源内容没进去")
        evidence.append(f"p{i + 1} {name}: 无 /Matrix｜/BBox={bb}｜流 {fb} B")
    try:
        pb = len(raw)
    except Exception:
        pb = 0
    evidence.append(f"p{i + 1}: MediaBox {box} 页流 {pb} B × form {len(drawn)} 个｜/Rotate={page.get('/Rotate')}")

detail = (
    f"{len(evidence)} 行证据自洽：页数 = 本轮 plan 的版数（本轮 = 1 版，即 brief §6 #6 的「页数=1」）、"
    f"每页 MediaBox = plan 的 widthPt/heightPt（±{TOL_PT}）、每个 Form XObject 无 /Matrix 且 /BBox = 来源页 MediaBox（±{TOL_PT}）、"
    f"form 流 ≥{MIN_FORM} B、版面页不带 /Rotate（I5：旋转只在 ctm 里；注入格 b 的捕手）。口径沿用 S2-P1b 判据 6："
    "PDFBox 把源页内容放进 Form XObject，页流只剩 q/cm/Do/Q，所以页流字节小不是问题。证据：" + "；".join(evidence)
    if not problems else
    "红：" + " ｜ ".join(problems[:10])
)
print(json.dumps({"name": "ondevice_pdf_valid", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "ondevice_pdf_valid" "S3-P2a §6 产物结构块"
  fi

  # ---- 7) app_no_geometry（宿主 2026-12-06 裁定 B1-2）：app 侧零几何 + 设备侧真的用 pdfbox-android
  python3 - <<'PY' >> "$checks_file"
import json, os, re

APP = "app/src/main/kotlin"
BUILD = "app/build.gradle.kts"
PDF_DIR = "app/src/main/kotlin/com/networkprint/app/pdf"
MIRROR = ["AppPdfLoader.kt", "AppPdfImposer.kt"]

# 禁词（代码行；注释按 S2-P0 / pdfbox_module 的口径剥掉 —— 那是边界声明，不是用法）
FORBID = [
    (r"72\.0", "pt/mm 常数自己写进 app（:core 的 MM 才是唯一来源）"),
    (r"25\.4", "同上"),
    (r"\bMM\b", "引用 :core 的单位常数 ⇒ app 侧在做 mm→pt 换算"),
    (r"\b(595|841|842|612|792|1008|720)\b", "纸尺寸字面量（纸名→pt 的表只在 :core 的 Papers 里）"),
    (r"\bMath\.", "app 自己算数学"),
    (r"\b(cols|rows)\s*[*/]", "app 自己算网格/格号"),
    (r"[*/]\s*(cols|rows)\b", "同上"),
    (r"\bval +(cellW|cellH|cols|rows|scale|ptPerMm|mmToPt)\b", "app 自己声明几何量（格子/格数/缩放/换算系数）"),
    (r"\b(cellWPt|cellHPt|cols|rows|scale|widthPt|heightPt)[A-Za-z0-9_]* *[*/]", "app 对 plan 的几何做乘除"),
    (r"[*/] *(cellWPt|cellHPt|cols|rows|scale)\b", "同上（反向写法）"),
    (r"java\.awt", "桌面 PDFBox 的 AWT 面：设备运行时里没有这类（实测设备核心库 java/awt 条目 0 个）"),
    (r"javax\.imageio", "同上"),
    (r"org\.apache\.pdfbox", "设备侧不许链接桌面 PDFBox（跑不通 importPageAsForm）"),
    (r"com\.networkprint\.pdfbox", "app 不许 import :pdfbox 模块（那份源码在设备上跑不通）"),
]
REQUIRE = [
    (r"LayoutEngine\.plan\(", "几何必须来自 :core 的 plan()"),
    (r"OneToOnePolicy\.THROW", "1:1 策略必须与 :cli 一致（THROW 才能与 nup.py 的 exit 1 对拍）"),
    (r"com\.tom_roush\.pdfbox", "设备侧必须真的用 pdfbox-android"),
]


def strip_comments(text):
    """注释里的 `org.apache.pdfbox` / `java.awt` 不是用法（与 pdfbox_module 判据同一口径）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            if "*/" in code:
                code = code.split("*/", 1)[1]
                in_block = False
            else:
                code = ""
        while "/*" in code:
            before, after = code.split("/*", 1)
            if "*/" in after:
                code = before + after.split("*/", 1)[1]
            else:
                code = before
                in_block = True
                break
        code = code.split("//", 1)[0]
        out.append(code)
    return "\n".join(out)


problems, evidence = [], []
files = []
for dp, _dirs, fs in os.walk(APP):
    for f in sorted(fs):
        if f.endswith(".kt"):
            files.append(os.path.join(dp, f))
if not files:
    problems.append(f"{APP} 里没有 .kt：app 侧零几何无从判定")
hits_total = 0
for path in files:
    code = strip_comments(open(path, encoding="utf-8").read())
    for pat, why in FORBID:
        for m in re.finditer(pat, code):
            hits_total += 1
            line = code[:m.start()].count("\n") + 1
            problems.append(f"{path}:{line} 命中禁词 /{pat}/ —— {why}")
joined = "\n".join(strip_comments(open(p, encoding="utf-8").read()) for p in files)
for pat, why in REQUIRE:
    if not re.search(pat, joined):
        problems.append(f"app 侧找不到 /{pat}/ —— {why}")
for name in MIRROR:
    p = os.path.join(PDF_DIR, name)
    if not os.path.exists(p):
        problems.append(f"缺 {p}（宿主裁定 B1-1：设备侧的 loader/imposer 要放在 app/src/main/kotlin/com/networkprint/app/pdf/）")
        continue
    head = open(p, encoding="utf-8").read(2000)
    if "语义镜像" not in head:
        problems.append(f"{p} 的头注释没写「语义镜像 :pdfbox 的哪个函数 + 由判据 5/6 抓分歧」（宿主裁定 B1-1）")
# 构建脚本也剥注释：那里的 project(":pdfbox") 出现在「为什么不依赖它」的说明里，不是依赖声明
build = strip_comments(open(BUILD, encoding="utf-8").read()) if os.path.exists(BUILD) else ""
if 'project(":pdfbox")' in build:
    problems.append(f"{BUILD} 还 implementation(project(\":pdfbox\"))：那份在设备上跑不通，设备侧管道是 app 里那两个文件")
if "libs.pdfbox.android" not in build:
    problems.append(f"{BUILD} 没有 implementation(libs.pdfbox.android)：设备侧那份 PDF 管道没有依赖来源")

detail = (
    f"扫 {len(files)} 个 app .kt × {len(FORBID)} 条禁词（注释按 pdfbox_module 的口径剥掉）：0 命中（没有 mm/pt 换算、没有纸尺寸字面量、"
    f"没有格子/缩放算式、没有 java.awt、没有 org.apache.pdfbox）；三个必存在项全在（LayoutEngine.plan( / OneToOnePolicy.THROW / "
    f"com.tom_roush.pdfbox）；{PDF_DIR} 的两个镜像文件都在且头注释写明镜像对象与抓分歧的判据；"
    f"{BUILD} 里 project(\":pdfbox\") 0 处 + libs.pdfbox.android 1 条（设备侧只链 pdfbox-android）。"
    "口径：几何只有一份在 :core，app 只传参数、只搬 plan 的 ctm（宿主裁定 B1-2）"
    if not problems else
    f"红：{len(problems)} 处（实到命中 {hits_total} 条禁词/缺失项）。前 10 条：{problems[:10]}"
)
print(json.dumps({"name": "app_no_geometry", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "app_no_geometry" "S3-P2a §7 app 侧零几何块"

  # ---- 8) gate_contract（brief §6 #7）：EXPECTED_S3P2A 恰 7 名且与发射集合相等；skipped 在本分支算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S3P2A = {
    "s2p1c_gate", "app_builds", "device_online", "app_installs",
    "ondevice_plan_matches", "ondevice_pdf_valid", "app_no_geometry",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S3P2A) - set(names))
extra = sorted(set(names) - set(EXPECTED_S3P2A))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S3P2A)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S3P2A)} + 1（gate_contract 自己）= {len(names) + 1} 条 —— "
              "brief §8 #1 的「全绿」指这个发射总数（宿主 2026-12-06 定口径，照 S2-P1c 的先例：期望名集合不把自己算进去）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（brief §6 抬头：设备不可用 = 红）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S3P2A)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S3P2A) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S3-P2a §8 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S3-P2b 分支（docs/briefs/S3-P2b.md §6）
# 5 条判据 + gate_contract（名字进 EXPECTED_S3P2B）：
#   1 s3p2a_gate  2 preview_matches_pdf  3 print_adapter_writes  4 print_job_dispatched  5 paper_log  6 gate_contract
# 计数口径（照 S2-P1c / S3-P2a 的先例；decisions 里「差 1」的坑踩过两次）：EXPECTED_S3P2B 列 **5 名**
# （不含 gate_contract 自己），发射总数 **6**；等式写进判据 6 的 detail。
# **本分支零调用 add_skipped**（brief §6 抬头：设备不可用 = 红）。
# 本分支自己不打纸：判据 2 = 自检广播的预览腿（`--ez preview true`）；判据 3 = 自检里**直调**
# `PrintDocumentAdapter.onWrite`（自己开目标 fd、callback 传 `null`；`WriteResultCallback` 的构造函数在 SDK 里是
# package-private ⇒ 不能子类化桩）**不造 print job、不弹系统打印界面、不出纸**——宿主 2026-12-04 裁定：旧写法
# （真 job + `cancel()`）会烧纸，详见 tmp/reports/S3-P2b.impl.md §2 更正。
# 真打在 gate 之外由 worker 做（brief §0 的 ≤5 张、每张先渲图核对、点按由用户 = H3），两份记录是判据 4/5 的唯一输入：
#   tmp/S3-P2b/samples.tsv    样张清单单一来源：label<TAB>pdf<TAB>plan-json<TAB>plan_sha<TAB>张数<TAB>说明
#   tmp/S3-P2b/print-jobs.tsv 真打记录：        label<TAB>job<TAB>plan_sha<TAB>张数<TAB>说明
# 判据 4 现读 `adb shell dumpsys print`；判据 5 做「台账行 ↔ 真打记录 ↔ 本轮版面(plan-json sha256)」三方对账。
# 纸上的「对不对」仍然机械判不了（brief §8 #5）：这六条守的是「预览/打印拿到的就是引擎产出的那份 PDF
# + job 真存在 + 台账对账」，不是纸本身。
if [ "$sprint" = "S3-P2b" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-1800}      # 判据 1 的子 gate 要跑一整轮 S3-P2a（里面又是一整轮 S2-P1c）
  dir=tmp/S3-P2b
  mkdir -p "$dir"
  s3p2a_log=tmp/S3-P2b.s3p2a.gate.out
  apk=app/build/outputs/apk/debug/app-debug.apk
  pkg=com.networkprint.app
  # brief §7 H5「端口会变」：默认写死在这里，S3P2B_DEVICE 覆盖；端口变了不是失败，但必须现形
  device=${S3P2B_DEVICE:-${S3A_DEVICE:-127.0.0.1:1}}   # 真值在 tools/env.local.sh
  input_pdf=tmp/a4doc.pdf                        # 与 S3-P2a 同一个输入（判据 1 的子 gate 量的也是它）：6 页 A4 竖版 × up 4 ⇒ 2 版
  task_up=4
  task_order=across
  task_margin=4
  task_paper=a4
  dev_in=/sdcard/Android/data/$pkg/files/in/a4doc.pdf
  dev_out=/sdcard/Android/data/$pkg/files/S3a
  round_tsv=$dir/round.tsv                    # 判据 2/3 各写一行：本轮产物与 sha256

  # 读设备自报日志的方式（本分支自己的发现，2026-12-04）：这台荣耀的主日志缓冲几秒就被 sensors-hal 刷爆，
  # 「广播完再 `adb logcat -d`」经常读不到我们那两行（今晚判据 2/3 的间歇红就是这么来的，手工立刻重跑就绿）。
  # 改成：广播前先把读者挂上（`adb logcat -s NetworkPrint` 写文件），跑完再停 ⇒ 读到的是本轮发的行。
  # 这不是放宽判据：要读的行一个字没少，读不到仍然红。
  log_pid=""
  start_log_capture() {
    : > "$1"
    timeout "${2:-180}" adb -s "$device" logcat -s NetworkPrint > "$1" 2>&1 &
    log_pid=$!
    sleep 2
  }
  stop_log_capture() {
    if [ -n "$log_pid" ]; then
      kill "$log_pid" 2>/dev/null || true
      wait "$log_pid" 2>/dev/null || true
    fi
    log_pid=""
  }
  sample_list=$dir/samples.tsv
  print_log=$dir/print-jobs.tsv
  cells_tsv=$dir/cells.tsv                    # 判据 2 的逐格数字（报告 §2 读这一份，不另写一份）
  dumpsys_print=$dir/dumpsys-print.txt

  # ---- 1) s3p2a_gate（brief §6 #1）：子进程 tools/verify.sh S3-P2a 必须 8/8 全绿；红只记在本条
  if ! command -v timeout > /dev/null 2>&1 || [ ! -x tools/verify.sh ]; then
    add_check "s3p2a_gate" "false" "缺 timeout 或 tools/verify.sh 不可执行：继承的 8 条判据无法判定（本分支不记 skipped，brief §6 抬头）"
  else
    timeout "$ENGINE_TIMEOUT" tools/verify.sh S3-P2a > "$s3p2a_log" 2>&1
    s3p2a_rc=$?
    python3 - "$s3p2a_rc" "$s3p2a_log" <<'PY' >> "$checks_file"
import json, sys

rc_raw, log_path = sys.argv[1], sys.argv[2]
rc = int(rc_raw) if rc_raw.lstrip("-").isdigit() else rc_raw
WANT = 8           # brief §8 #1：S3-P2a 必须 8/8（7 条 + gate_contract）


def tail(path, n):
    try:
        return open(path, encoding="utf-8", errors="replace").read()[-n:].replace("\n", " ")
    except Exception as e:
        return f"（读不了 {path}：{e}）"


doc = None
try:
    for line in reversed([l for l in open(log_path, encoding="utf-8").read().splitlines() if l.strip()]):
        if line.lstrip().startswith("{"):
            doc = json.loads(line)
            break
except Exception:
    doc = None
if doc is None:
    print(json.dumps({"name": "s3p2a_gate", "ok": False,
                      "detail": f"子进程 tools/verify.sh S3-P2a（exit {rc}）的 stdout 里没有末行 JSON：继承的判据无法判定；日志尾：{tail(log_path, 300)}"},
                     ensure_ascii=False))
    raise SystemExit
checks = doc.get("checks") or []
red = [c.get("name") for c in checks if not c.get("ok")]
skipped = [c.get("name") for c in checks if c.get("ok_skipped")]
ok = rc == 0 and doc.get("passed") is True and not red and not skipped and len(checks) == WANT
detail = (f"子进程 tools/verify.sh S3-P2a：{len(checks)}/{WANT} 绿（exit {rc}、passed=True、skipped 0 条）；"
          "判据未复制、上游六个分支一行未改；这一轮子 gate 真跑了 :app:assembleDebug 与装机 ⇒ 判据 2/3 读的设备产物"
          "有本轮构建可用（设备侧那份 APK 的新鲜度由子 gate 的 app_installs 守，本分支再核一次 sha256）"
          if ok else
          f"子进程 tools/verify.sh S3-P2a 红：exit {rc}、passed={doc.get('passed')}、{len(checks)} 条里红 {len(red)} 条、skipped {skipped}；"
          f"红名单 {red}；日志尾：{tail(log_path, 200)}")
print(json.dumps({"name": "s3p2a_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "s3p2a_gate" "S3-P2b §1 S3-P2a gate 继承块"
  fi

  # ---- 设备 / APK 绑定（不是判据，是判据 2/3/4 的闸门；照 S3-P2a 的 installs_ok/binding_ok 口径）
  adb_ok="no"
  apk_bound="no"
  bind_note=""
  if ! command -v adb > /dev/null 2>&1; then
    bind_note="没有 adb（brief §0 的可跑清单里有 adb）：设备腿无从判定，本分支不许 skipped"
  else
    timeout 60 adb devices -l > "$dir/adb-devices.txt" 2>&1
    state=$(awk -v d="$device" '$1==d {print $2}' "$dir/adb-devices.txt" 2>/dev/null | head -1)
    reconnect=""
    if [ "$state" != "device" ]; then
      timeout 60 adb disconnect "$device" > /dev/null 2>&1
      reconnect=$(timeout 60 adb connect "$device" 2>&1 | tr '\n' ' ')
      timeout 60 adb devices -l > "$dir/adb-devices.txt" 2>&1
      state=$(awk -v d="$device" '$1==d {print $2}' "$dir/adb-devices.txt" 2>/dev/null | head -1)
    fi
    if [ "$state" != "device" ]; then
      bind_note="adb devices 里没有 state=device 的 $device（重连尝试：${reconnect:-无}；原文 [$(tr '\n' ' ' < "$dir/adb-devices.txt")]）"
    else
      adb_ok="yes"
    fi
  fi
  if [ "$adb_ok" = "yes" ]; then
    if [ ! -f "$apk" ]; then
      bind_note="$bind_note 本机没有 $apk（判据 1 的子 gate 该产它）"
    else
      apk_sha=$(sha256sum "$apk" 2>/dev/null | awk '{print $1}')
      installed_path=$(timeout 60 adb -s "$device" shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1)
      installed_sha=$(timeout 60 adb -s "$device" shell sha256sum "$installed_path" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
      if [ -n "$installed_sha" ] && [ "$installed_sha" = "$apk_sha" ]; then
        apk_bound="yes"
        bind_note="设备在线（$device）；设备上已装 APK 的 sha256 = 本轮构建 $apk 的 sha256（pm path $installed_path）"
      else
        bind_note="$bind_note 设备上那份不是本轮构建的 APK：已装 sha256 [${installed_sha:-读不出}]（pm path ${installed_path:-空}）vs 本机 $apk_sha"
      fi
    fi
  fi

  # ---- 2) preview_matches_pdf（brief §6 #2）：`--ez preview true` 把预览位图落到 S3a/preview.png，
  #      adb pull 后与 pdftoppm -r 72 渲**同一轮 pull 回来的那份 out.pdf** 逐格比对。
  #      格框来自本轮 plan.json 的 cells[]（= 引擎自己声明的 cols×rows）；两图各自的 pt→px 比例分开算
  #      （PdfRenderer 向下取整、pdftoppm 向上取整 ⇒ 595×841 vs 596×842，同一把尺、不同取整）。
  if [ "$adb_ok" != "yes" ] || [ "$apk_bound" != "yes" ]; then
    add_check "preview_matches_pdf" "false" "闸门没过 ⇒ 不广播、不 pull、不比对，直接记红（$bind_note）。本分支不许 skipped（brief §6 抬头）。"
  else
    rm -rf "$dir/preview-round"; mkdir -p "$dir/preview-round"
    p2=""
    # 本轮输入：push + 核「设备上那份 == 本机这份」（照 S3-P2a 裁定 F2-3：size + 设备侧 sha256sum）
    timeout 120 adb -s "$device" shell mkdir -p "/sdcard/Android/data/$pkg/files/in" > "$dir/mkdir-in.txt" 2>&1
    mkdir_rc=$?
    if [ $mkdir_rc -ne 0 ]; then p2="$p2 adb shell mkdir -p 失败（exit $mkdir_rc：$(tr '\n' ' ' < "$dir/mkdir-in.txt" | tail -c 160)）；"; fi
    timeout 120 adb -s "$device" push "$input_pdf" "$dev_in" > "$dir/push-input.txt" 2>&1
    push_rc=$?
    if [ $push_rc -ne 0 ]; then p2="$p2 adb push $input_pdf → $dev_in 失败（exit $push_rc：$(tr '\n' ' ' < "$dir/push-input.txt" | tail -c 160)）；"; fi
    in_size=$(wc -c < "$input_pdf" 2>/dev/null | tr -d ' \n')
    in_sha=$(sha256sum "$input_pdf" 2>/dev/null | awk '{print $1}')
    dev_in_size=$(timeout 60 adb -s "$device" shell stat -c "%s" "$dev_in" 2>/dev/null | tr -d '\r\n ')
    dev_in_sha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
    if [ "$in_size" != "$dev_in_size" ]; then p2="$p2 设备上的输入与本机不是同一份：size 本机 $in_size vs 设备 $dev_in_size（$dev_in）；"; fi
    if [ -z "$dev_in_sha" ] || [ "$dev_in_sha" != "$in_sha" ]; then p2="$p2 设备上的输入与本机不是同一份：sha256 本机 [$in_sha] vs 设备 [${dev_in_sha:-读不出}]（$dev_in）；"; fi
    # 广播前把产物删干净 + 反证删成功了（照 S3-P2a 裁定 F2-1：否则「本轮没产出」与「上一轮遗留」分不开）
    timeout 120 adb -s "$device" shell rm -f "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/preview.png" "$dev_out/print.pdf" > "$dir/rm-preview.txt" 2>&1
    rm_rc=$?
    if [ $rm_rc -ne 0 ]; then p2="$p2 广播前删设备产物失败（exit $rm_rc：$(tr '\n' ' ' < "$dir/rm-preview.txt" | tail -c 200)）；"; fi
    if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/preview.png" > "$dir/rm-preview-verify.txt" 2>&1; then
      p2="$p2 rm -f 的 rc=0 但设备上三份产物还在（ls 原文 [$(tr '\n' ' ' < "$dir/rm-preview-verify.txt")]）⇒ 不是本轮独占；";
    fi
    start_log_capture "$dir/logcat.preview.txt" 300
    if [ ! -f "$dir/logcat.preview.txt" ]; then p2="$p2 日志捕获没启动（$dir/logcat.preview.txt 不存在）⇒ 设备自报的 selftest rc 绑不到本轮；"; fi
    timeout 120 adb -s "$device" shell run-as "$pkg" am broadcast --user 0 \
      -a com.networkprint.app.DEBUG_SELFTEST -n "$pkg/.SelfTestReceiver" \
      --es input "$dev_in" --ei up "$task_up" --es order "$task_order" --es paper "$task_paper" \
      --es margin "$task_margin" --ez preview true > "$dir/broadcast.preview.txt" 2>&1
    bcast_rc=$?
    bcast_line=$(grep -oE 'Broadcast completed: result=[0-9-]+' "$dir/broadcast.preview.txt" 2>/dev/null | tail -1)
    if [ $bcast_rc -ne 0 ]; then p2="$p2 am broadcast 的 adb 退出码 $bcast_rc（原文 [$(tr '\n' ' ' < "$dir/broadcast.preview.txt" | tail -c 200)]）；"; fi
    if [ "$bcast_line" != "Broadcast completed: result=0" ]; then p2="$p2 广播没回 result=0（原文 [${bcast_line:-没有 Broadcast completed 行}]）；"; fi
    pulled="no"
    pull_rc=1
    for _ in $(seq 1 20); do
      sleep 3
      timeout 120 adb -s "$device" pull "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/preview.png" "$dir/preview-round" > "$dir/pull-preview.txt" 2>&1
      pull_rc=$?
      if [ $pull_rc -eq 0 ] && [ -s "$dir/preview-round/plan.json" ] && [ -s "$dir/preview-round/out.pdf" ] && [ -s "$dir/preview-round/preview.png" ]; then
        pulled="yes"; break
      fi
    done
    if [ "$pulled" != "yes" ]; then p2="$p2 广播后 60 s 内 plan.json/out.pdf/preview.png 没同时拉到非空文件（最后一次 pull exit $pull_rc：$(tr '\n' ' ' < "$dir/pull-preview.txt" | tail -c 200)）；"; fi
    stop_log_capture
    selftest_line=$(grep -E 'selftest rc=0' "$dir/logcat.preview.txt" 2>/dev/null | tail -1 | tr -d '\r')
    preview_line=$(grep -E 'selftest preview ' "$dir/logcat.preview.txt" 2>/dev/null | tail -1 | tr -d '\r')
    if [ -z "$selftest_line" ]; then p2="$p2 本轮 logcat 里没有 selftest rc=0 那一行（清过缓冲区后原文尾 [$(tail -c 200 "$dir/logcat.preview.txt" | tr '\n' ' ')]）⇒ 产物没绑上这次广播；"; fi
    if [ -z "$preview_line" ]; then p2="$p2 本轮 logcat 里没有 selftest preview 那一行 ⇒ preview.png 不是这次广播产的；"; fi
    ref_pgm=""
    if [ -s "$dir/preview-round/out.pdf" ]; then
      timeout 300 pdftoppm -gray -r 72 "$dir/preview-round/out.pdf" "$dir/preview-round/reference72" > "$dir/pdftoppm.preview.txt" 2>&1
      pdftoppm_rc=$?
      ref_pgm=$(ls "$dir"/preview-round/reference72*.pgm 2>/dev/null | head -1)
      if [ $pdftoppm_rc -ne 0 ] || [ -z "$ref_pgm" ]; then p2="$p2 pdftoppm -gray -r 72 渲参照失败（exit $pdftoppm_rc：$(tr '\n' ' ' < "$dir/pdftoppm.preview.txt" | tail -c 160)）；"; fi
    else
      p2="$p2 本轮没有 out.pdf，参照无从渲起；"
    fi
    if [ -n "$p2" ]; then
      add_check "preview_matches_pdf" "false" "红（设备腿没成立，不进比对）：$p2 广播原文 [$(tr '\n' ' ' < "$dir/broadcast.preview.txt" | tail -c 160)]；本轮设备日志 [${preview_line:-无}]；闸门：$bind_note"
    else
      python3 - "$dir/preview-round/preview.png" "$ref_pgm" "$dir/preview-round/plan.json" "$cells_tsv" "$round_tsv" "$selftest_line" "$preview_line" "$bind_note" <<'PY' >> "$checks_file"
import hashlib, json, math, os, re, struct, sys, zlib
from collections import Counter

preview_p, ref_p, plan_p, cells_p, round_p = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
selftest_line, preview_line, bind_note = sys.argv[6], sys.argv[7], sys.argv[8]
RATIO_LO, RATIO_HI = 0.94, 1.06      # brief §6 #2：每格均值/标准差的比值在 1±0.06 内
POS_TOL = 0.02                       # brief §6 #2：格间相对位置偏差 ≤2%
STD_MIN = 8.0                        # 「每格非空」：照 S2-P1c render_precheck 的同一把尺
INK_MIN = 0.002                      # 墨迹占比下限（纯白格 = 0）
PX_TOL = 2                           # 位图尺寸 vs plan 的 pt（两种栅格取整方向不同，允许 2px）


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def png_gray(path):
    """8-bit RGB/RGBA PNG → (w, h, 灰度字节)。纯 python（本机无 numpy/PIL，也不引 brief §0 之外的工具）。"""
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} 不是 PNG（头 {data[:8]!r}）")
    i, idat = 8, b""
    w = h = depth = ctype = None
    while i < len(data):
        ln = struct.unpack(">I", data[i:i + 4])[0]
        typ = data[i + 4:i + 8]
        body = data[i + 8:i + 8 + ln]
        i += 12 + ln
        if typ == b"IHDR":
            w, h, depth, ctype = struct.unpack(">IIBB", body[:10])
        elif typ == b"IDAT":
            idat += body
        elif typ == b"IEND":
            break
    if depth != 8 or ctype not in (2, 6):
        raise ValueError(f"{path} 不是 8-bit RGB/RGBA（depth={depth} ctype={ctype}）：PdfRenderer 写的 PNG 应该是这个形状")
    ch = 3 if ctype == 2 else 4
    raw = zlib.decompress(idat)
    stride = w * ch
    out = bytearray(w * h)
    prev = bytearray(stride)
    pos = 0
    for y in range(h):
        ftype = raw[pos]
        pos += 1
        line = bytearray(raw[pos:pos + stride])
        pos += stride
        if ftype == 1:
            for x in range(ch, stride):
                line[x] = (line[x] + line[x - ch]) & 255
        elif ftype == 2:
            for x in range(stride):
                line[x] = (line[x] + prev[x]) & 255
        elif ftype == 3:
            for x in range(stride):
                a = line[x - ch] if x >= ch else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif ftype == 4:
            for x in range(stride):
                a = line[x - ch] if x >= ch else 0
                b, c = prev[x], (prev[x - ch] if x >= ch else 0)
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        elif ftype != 0:
            raise ValueError(f"未知 PNG filter {ftype}")
        for x in range(w):
            o = x * ch
            out[y * w + x] = (line[o] * 299 + line[o + 1] * 587 + line[o + 2] * 114) // 1000
        prev = line
    return w, h, out


def pgm(path):
    data = open(path, "rb").read()
    if data[:2] != b"P5":
        raise ValueError(f"{path} 不是 P5 PGM（头 {data[:4]!r}）")
    i, vals = 2, []
    while len(vals) < 3:
        while i < len(data) and (data[i:i + 1] in b" \t\n\r" or data[i:i + 1] == b"#"):
            i = data.index(b"\n", i) + 1 if data[i:i + 1] == b"#" else i + 1
        m = re.match(rb"\d+", data[i:])
        if not m:
            raise ValueError(f"{path} 的 PGM 头不完整")
        vals.append(int(m.group()))
        i += m.end()
    w, h = vals[0], vals[1]
    return w, h, data[i + 1:i + 1 + w * h]


def cell_stats(px, w, h, x0, x1, y0, y1):
    cnt = Counter()
    for y in range(max(0, y0), min(h, y1)):
        cnt.update(px[y * w + max(0, x0):y * w + min(w, x1)])
    n = sum(cnt.values())
    if n == 0:
        return None
    mean = sum(v * k for v, k in cnt.items()) / n
    var = sum(k * (v - mean) ** 2 for v, k in cnt.items()) / n
    ink = sum(k for v, k in cnt.items() if v < 200) / n
    return mean, math.sqrt(var), ink, n


problems, rows, sizes = [], [], []
try:
    plan = json.load(open(plan_p, encoding="utf-8"))
    dw, dh, dpx = png_gray(preview_p)
    rw, rh, rpx = pgm(ref_p)
except Exception as e:
    print(json.dumps({"name": "preview_matches_pdf", "ok": False,
                      "detail": f"产物读不了（{e}）：本轮预览腿无法判定；闸门证据：{bind_note}"}, ensure_ascii=False))
    raise SystemExit

sheets = plan.get("sheets") or []
if not sheets:
    problems.append("本轮 plan.json 里没有 sheets[]：没有版面就没有「逐格」")
    sh = {}
else:
    sh = sheets[0]      # 预览渲的是第 1 页 = 首版（AppPreview.renderFirstPage）
for name, W, H in (("设备预览", dw, dh), ("参照渲图", rw, rh)):
    if abs(W - sh.get("widthPt", 0)) > PX_TOL or abs(H - sh.get("heightPt", 0)) > PX_TOL:
        problems.append(f"{name} {W}×{H}px 与本轮 plan 的 {sh.get('widthPt')}×{sh.get('heightPt')}pt 对不上（档 {PX_TOL}px；1 px = 1 pt @72dpi）")
    sizes.append(f"{name} {W}×{H}px")

cells = sh.get("cells") or []
if sheets and not cells:
    problems.append("本轮 plan.json 的 sheets[0].cells[] 是空的：无从按 cols×rows 切格")
for c in cells:
    got = {}
    for name, W, H, px in (("dev", dw, dh, dpx), ("ref", rw, rh, rpx)):
        sx, sy = W / sh["widthPt"], H / sh["heightPt"]      # 各自的 pt→px 比例（取整方向不同 ⇒ 差 1px）
        x0, x1 = int(round(c["x"] * sx)), int(round((c["x"] + c["w"]) * sx))
        top = sh["heightPt"] - (c["y"] + c["h"])           # PDF 的 y 轴向上、位图的 y 轴向下（换算只有这一处）
        y0, y1 = int(round(top * sy)), int(round((top + c["h"]) * sy))
        st = cell_stats(px, W, H, x0, x1, y0, y1)
        if st is None:
            problems.append(f"slot {c['slot']}：{name} 里这一格零像素（{x0},{y0}–{x1},{y1}）")
            continue
        got[name] = (st, ((x0 + x1) / 2) / W, ((y0 + y1) / 2) / H)
    if "dev" not in got or "ref" not in got:
        continue
    (dm, ds, di, dn), dcx, dcy = got["dev"]
    (rm, rs, ri, rn), rcx, rcy = got["ref"]
    for label, a, b in (("均值", dm, rm), ("标准差", ds, rs)):
        if b <= 0:
            problems.append(f"slot {c['slot']}：参照的{label} = {b:.4f}（≤0 ⇒ 比值无从算）")
            continue
        ratio = a / b
        if not (RATIO_LO <= ratio <= RATIO_HI):
            problems.append(f"slot {c['slot']}：{label}比值 {ratio:.4f} 不在 {RATIO_LO}–{RATIO_HI}（设备 {a:.2f} vs 参照 {b:.2f}）")
    if abs(dcx - rcx) > POS_TOL or abs(dcy - rcy) > POS_TOL:
        problems.append(f"slot {c['slot']}：格心相对位置偏差 dx={abs(dcx - rcx):.4f} dy={abs(dcy - rcy):.4f} > {POS_TOL}（设备 ({dcx:.4f},{dcy:.4f}) vs 参照 ({rcx:.4f},{rcy:.4f})）")
    if ds <= STD_MIN or rs <= STD_MIN or di < INK_MIN:
        problems.append(f"slot {c['slot']}：这一格是空的（设备 std={ds:.2f}/墨 {di * 100:.2f}%；参照 std={rs:.2f}/墨 {ri * 100:.2f}%）")
    rows.append("\t".join([
        f"{c['slot']}", f"{dm:.4f}", f"{ds:.4f}", f"{di:.4f}", f"{rm:.4f}", f"{rs:.4f}", f"{ri:.4f}",
        f"{(dm / rm if rm else 0):.4f}", f"{(ds / rs if rs else 0):.4f}", f"{abs(dcx - rcx):.4f}", f"{abs(dcy - rcy):.4f}",
    ]))

plan_sha, out_sha, prev_sha = sha(plan_p), sha(os.path.join(os.path.dirname(plan_p), "out.pdf")), sha(preview_p)
with open(cells_p, "w", encoding="utf-8") as fh:
    fh.write("# 判据 2 的逐格数字（设备预览 vs pdftoppm -r 72 参照；比值列 = 设备/参照）\n")
    fh.write(f"# 输入 {os.path.basename(plan_p)} 的本轮 plan；预览 {dw}x{dh}px，参照 {rw}x{rh}px；格数 {len(rows)}\n")
    fh.write("slot\tdev_mean\tdev_std\tdev_ink\tref_mean\tref_std\tref_ink\tmean_ratio\tstd_ratio\tpos_dx\tpos_dy\n")
    for r in rows:
        fh.write(r + "\n")
with open(round_p, "w", encoding="utf-8") as fh:
    fh.write("# 本轮自检产物（判据 2/3 写；sha256 是「同一轮、同一份字节」的对账依据）\n")
    fh.write("round\tplan_sha\tout_sha\textra_sha\textra_name\n")
    fh.write(f"preview\t{plan_sha}\t{out_sha}\t{prev_sha}\tpreview.png\n")

evidence = f"{len(rows)} 格全部过：均值/标准差比值 ∈ [{RATIO_LO},{RATIO_HI}]、格心位置偏差 ≤{POS_TOL}、std > {STD_MIN}" + "（" + "；".join(sizes) + "）"
detail = (
    f"{evidence}；本轮 plan 共 {len(sheets)} 版，比的是第 1 页 = 首版（AppPreview.renderFirstPage），首版 {len(cells)} 格都有 placement；"
    f"尾版的空格不在本判据里（:core 的「末版不回填」政策，layout-spec §2.1）；本轮 plan-json sha256={plan_sha[:12]}… out.pdf sha256={out_sha[:12]}… preview.png sha256={prev_sha[:12]}…；"
    f"逐格数字 {cells_p}（{len(rows)} 行）；本轮设备自报两行 [{selftest_line}] / [{preview_line}]（logcat 已清空 ⇒ 只能来自这次广播）；"
    f"{bind_note}。口径：比的是「App 的预览位图」与「pdftoppm 渲同一份 out.pdf」——预览与纸面那一半仍靠用户目视（brief §8 #5）"
    if not problems else
    f"红：{len(problems)} 处。前 10 条：{problems[:10]}；逐格数字已落 {cells_p}"
)
print(json.dumps({"name": "preview_matches_pdf", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
      guard_segment $? "preview_matches_pdf" "S3-P2b §2 预览逐格块"
    fi
  fi

  # ---- 3) print_adapter_writes（brief §6 #3）：`--ez printdump true` 直调 PrintDocumentAdapter.onWrite → S3a/print.pdf
  #      宿主 2026-12-04 裁定：这条腿**不许走 PrintManager.print**——PrintJob.cancel() 是异步的、界面是真人能点的，
  #      今晚已经因此误出过一张纸。自检里自己开目标 fd、自己传 callback（SDK 里 WriteResultCallback 的构造函数是
  #      package-private ⇒ 不能子类化桩，只能把 onWrite 的 callback 参数声明为可空并传 null）。
  #      这条腿要证明的是「我们交给框架的字节是什么」；框架在场由判据 4（真 job + dumpsys print）与纸面负责。
  if [ "$adb_ok" != "yes" ] || [ "$apk_bound" != "yes" ]; then
    add_check "print_adapter_writes" "false" "闸门没过 ⇒ 不跑 printdump 腿，直接记红（$bind_note）。本分支不许 skipped（brief §6 抬头）。"
  else
    rm -rf "$dir/printdump-round"; mkdir -p "$dir/printdump-round"
    p3=""
    timeout 120 adb -s "$device" shell rm -f "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/preview.png" "$dev_out/print.pdf" > "$dir/rm-printdump.txt" 2>&1
    rm3_rc=$?
    if [ $rm3_rc -ne 0 ]; then p3="$p3 广播前删设备产物失败（exit $rm3_rc：$(tr '\n' ' ' < "$dir/rm-printdump.txt" | tail -c 200)）；"; fi
    if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/print.pdf" > "$dir/rm-printdump-verify.txt" 2>&1; then
      p3="$p3 rm -f 的 rc=0 但设备上那三份还在（ls 原文 [$(tr '\n' ' ' < "$dir/rm-printdump-verify.txt")]）⇒ 不是本轮独占；";
    fi
    start_log_capture "$dir/logcat.printdump.txt" 300
    if [ ! -f "$dir/logcat.printdump.txt" ]; then p3="$p3 日志捕获没启动（$dir/logcat.printdump.txt 不存在）⇒ 设备自报绑不到本轮；"; fi
    timeout 120 adb -s "$device" shell run-as "$pkg" am broadcast --user 0 \
      -a com.networkprint.app.DEBUG_SELFTEST -n "$pkg/.SelfTestReceiver" \
      --es input "$dev_in" --ei up "$task_up" --es order "$task_order" --es paper "$task_paper" \
      --es margin "$task_margin" --ez printdump true > "$dir/broadcast.printdump.txt" 2>&1
    bcast3_rc=$?
    bcast3_line=$(grep -oE 'Broadcast completed: result=[0-9-]+' "$dir/broadcast.printdump.txt" 2>/dev/null | tail -1)
    if [ $bcast3_rc -ne 0 ]; then p3="$p3 am broadcast 的 adb 退出码 $bcast3_rc（原文 [$(tr '\n' ' ' < "$dir/broadcast.printdump.txt" | tail -c 200)]）；"; fi
    if [ "$bcast3_line" != "Broadcast completed: result=0" ]; then p3="$p3 广播没回 result=0（原文 [${bcast3_line:-没有 Broadcast completed 行}]）；"; fi
    pulled3="no"
    pull3_rc=1
    for _ in $(seq 1 25); do
      sleep 3
      timeout 120 adb -s "$device" pull "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/print.pdf" "$dir/printdump-round" > "$dir/pull-printdump.txt" 2>&1
      pull3_rc=$?
      if [ $pull3_rc -eq 0 ] && [ -s "$dir/printdump-round/plan.json" ] && [ -s "$dir/printdump-round/out.pdf" ] && [ -s "$dir/printdump-round/print.pdf" ]; then
        pulled3="yes"; break
      fi
    done
    if [ "$pulled3" != "yes" ]; then p3="$p3 广播后 75 s 内 plan.json/out.pdf/print.pdf 没同时拉到非空文件（最后一次 pull exit $pull3_rc：$(tr '\n' ' ' < "$dir/pull-printdump.txt" | tail -c 200)）——print.pdf 没落地就是 onWrite 没被调或没写完；"; fi
    stop_log_capture
    selftest3_line=$(grep -E 'selftest rc=0' "$dir/logcat.printdump.txt" 2>/dev/null | tail -1 | tr -d '\r')
    dump_line=$(grep -E 'selftest printdump ' "$dir/logcat.printdump.txt" 2>/dev/null | tail -1 | tr -d '\r')
    if [ -z "$selftest3_line" ]; then p3="$p3 本轮 logcat 里没有 selftest rc=0 那一行（原文尾 [$(tail -c 200 "$dir/logcat.printdump.txt" | tr '\n' ' ')]）；"; fi
    if [ -z "$dump_line" ]; then p3="$p3 本轮 logcat 里没有 selftest printdump 那一行 ⇒ print.pdf 没绑上这次广播；"; fi
    if [ -n "$p3" ]; then
      add_check "print_adapter_writes" "false" "红（设备腿没成立，不进字节/结构核对）：$p3 广播原文 [$(tr '\n' ' ' < "$dir/broadcast.printdump.txt" | tail -c 160)]；本轮设备日志 [${dump_line:-无}]；闸门：$bind_note"
    else
      # 宿主裁定 D6（2026-12-04）的第二条腿：同一台机器上再跑一次「只交第 2 页」（`--es ranges 2-2`，1-based）
      # ⇒ 落 print.cut.pdf。这条腿不造 job、不弹界面（与主腿同机制），验的是「onWrite 按 pages 真切页」：
      # 旧写法整份照拍而声明页数按 plan 报 ⇒ 服务打第二页时拿不到页（用户实机捉到「2 页 job 只落一张、只显示第 2 页」）。
      rm -rf "$dir/printdump-cut-round"; mkdir -p "$dir/printdump-cut-round"
      timeout 120 adb -s "$device" shell rm -f "$dev_out/print.cut.pdf" > /dev/null 2>&1
      start_log_capture "$dir/logcat.printdump.cut.txt" 240
      timeout 120 adb -s "$device" shell run-as "$pkg" am broadcast --user 0 \
        -a com.networkprint.app.DEBUG_SELFTEST -n "$pkg/.SelfTestReceiver" \
        --es input "$dev_in" --ei up "$task_up" --es order "$task_order" --es paper "$task_paper" \
        --es margin "$task_margin" --ez printdump true --es ranges 2-2 > "$dir/broadcast.printdump.cut.txt" 2>&1
      cut_bcast_rc=$?
      cut_pull="no"
      for _ in $(seq 1 25); do
        sleep 3
        timeout 120 adb -s "$device" pull "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/print.cut.pdf" "$dir/printdump-cut-round" > "$dir/pull-printdump-cut.txt" 2>&1
        if [ $? -eq 0 ] && [ -s "$dir/printdump-cut-round/plan.json" ] && [ -s "$dir/printdump-cut-round/out.pdf" ] && [ -s "$dir/printdump-cut-round/print.cut.pdf" ]; then
          cut_pull="yes"; break
        fi
      done
      stop_log_capture
      cut_line=$(grep -E 'selftest printdump .*print\.cut\.pdf' "$dir/logcat.printdump.cut.txt" 2>/dev/null | tail -1 | tr -d '\r')
      cut_note="bcast_exit=$cut_bcast_rc pull=$cut_pull 广播原文 [$(tr '\n' ' ' < "$dir/broadcast.printdump.cut.txt" | tail -c 120)] 本轮日志 [${cut_line:-无}]"
      python3 - "$dir/printdump-round/print.pdf" "$dir/printdump-round/out.pdf" "$dir/printdump-round/plan.json" "$round_tsv" "$input_pdf" "$selftest3_line" "$dump_line" "$bind_note" "$dir/printdump-cut-round/print.cut.pdf" "$dir/printdump-cut-round/out.pdf" "$dir/printdump-cut-round/plan.json" "$cut_note" <<'PY' >> "$checks_file"
import hashlib, json, os, re, sys

try:
    from pypdf import PdfReader
    from pypdf.generic import ArrayObject
except Exception as e:
    print(json.dumps({"name": "print_adapter_writes", "ok": False,
                      "detail": f"读不了 pypdf（{e}）：页数/MediaBox/Form 的 /Matrix 与 /BBox 都无法判定；本分支不许记 skipped"},
                     ensure_ascii=False))
    raise SystemExit

print_p, out_p, plan_p, round_p, src_pdf = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
selftest_line, dump_line, bind_note = sys.argv[6], sys.argv[7], sys.argv[8]
cut_p, cut_out_p, cut_plan_p, cut_note = sys.argv[9], sys.argv[10], sys.argv[11], sys.argv[12]
TOL_PT, MIN_FORM = 1e-3, 200
DO_RE = re.compile(rb"/([A-Za-z0-9_.]+)[ \t\n]+Do")


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def nums(v):
    try:
        return [round(float(x), 6) for x in v]
    except Exception:
        return None


problems, evidence = [], []
print_sha, out_sha = sha(print_p), sha(out_p)
plan_sha = sha(plan_p)
if print_sha != out_sha:
    problems.append(f"print.pdf 与 out.pdf 不是同一份字节：sha256 {print_sha[:16]}… vs {out_sha[:16]}…（onWrite 只许复制，不许重拼）")
else:
    evidence.append(f"sha256(print.pdf) == sha256(out.pdf) = {print_sha[:16]}…（{os.path.getsize(print_p)} B）：预览腿与打印腿拿的是同一份字节（brief §7 H1）")

# 「plan 侧 sha256 同值」：本轮预览腿（判据 2）与本轮 printdump 腿必须读得到同一份版面
prev_round = ""
if os.path.isfile(round_p):
    for line in open(round_p, encoding="utf-8"):
        if line.startswith("preview\t"):
            prev_round = line.split("\t")[1]
            break
else:
    problems.append(f"读不到 {round_p}（判据 2 没产出本轮记录）：没法证明两条腿是同一轮")
if prev_round and prev_round != plan_sha:
    problems.append(f"本轮 plan-json sha256 {plan_sha[:12]}… ≠ 预览腿那一轮的 {prev_round[:12]}… ⇒ 打印拿的不是预览那一轮的版面")

try:
    plan = json.load(open(plan_p, encoding="utf-8"))
    rd = PdfReader(print_p)
    src = PdfReader(src_pdf) if os.path.exists(src_pdf) else None
except Exception as e:
    print(json.dumps({"name": "print_adapter_writes", "ok": False,
                      "detail": f"{print_p} / {plan_p} / {src_pdf} 读不了（{e}）"}, ensure_ascii=False))
    raise SystemExit

sheets = plan.get("sheets") or []
if len(rd.pages) != len(sheets):
    problems.append(f"print.pdf 页数 {len(rd.pages)} ≠ 本轮 plan 的版数 {len(sheets)}（本轮任务 = {src_pdf} 的 {len(src.pages) if src else '?'} 页 × up {sheets[0].get('up', '?') if sheets else '?'} ⇒ 恰好 1 版，也就是 brief §6 #3 写的「页数=1」；判据写成「页数 = 本轮 plan 的版数」这条自洽关系，照 S3-P2a 判据 6 同一口径）")
if src is None:
    problems.append(f"源 PDF {src_pdf} 读不了 ⇒ Form 的 /BBox 无法与来源页 MediaBox 对齐")

for i, page in enumerate(rd.pages):
    if i >= len(sheets):
        problems.append(f"第 {i + 1} 页在 plan 里没有对应版")
        continue
    sh = sheets[i]
    box = nums(page.get("/MediaBox")) if page.get("/MediaBox") is not None else None
    if box is None or abs(box[2] - sh["widthPt"]) > TOL_PT or abs(box[3] - sh["heightPt"]) > TOL_PT:
        problems.append(f"第 {i + 1} 页 MediaBox {box} ≠ plan ({sh['widthPt']}, {sh['heightPt']})（档 {TOL_PT}）")
    rot = page.get("/Rotate")
    if rot is not None and int(rot) % 360 != 0:
        problems.append(f"第 {i + 1} 页带 /Rotate={rot}：版面页的旋转只能在 ctm 里（I5）")
    raw = b""
    cont = page.get("/Contents")
    if cont is None:
        problems.append(f"第 {i + 1} 页没有 /Contents")
    else:
        items = cont if isinstance(cont, ArrayObject) else [cont]
        for it in items:
            obj = it.get_object() if hasattr(it, "get_object") else it
            try:
                raw += obj.get_data()
            except Exception:
                pass
    res = page.get("/Resources")
    res = res.get_object() if hasattr(res, "get_object") else res
    xo = res.get("/XObject") if res is not None else None
    xo = xo.get_object() if hasattr(xo, "get_object") else xo
    forms = {}
    if xo is not None:
        for name, ref in xo.items():
            obj = ref.get_object()
            if str(obj.get("/Subtype")) == "/Form":
                forms[str(name)] = obj          # pypdf 的资源键本身就带斜杠（/F0）：再加一个斜杠就永远查不中（S3-P2a 判据 6 同一写法）
    drawn = []
    for m in DO_RE.finditer(raw):
        obj = forms.get("/" + m.group(1).decode())
        if obj is not None:
            drawn.append(("/" + m.group(1).decode(), obj))
    placements = sh.get("placements") or []
    if len(drawn) != len(placements):
        problems.append(f"第 {i + 1} 页画了 {len(drawn)} 个 Form，本轮 plan 里有 {len(placements)} 个 placement（空白格/漏格在这里现形）")
    for j, (name, form) in enumerate(drawn):
        if "/Matrix" in form:
            problems.append(f"第 {i + 1} 页 Form {name} 带 /Matrix={nums(form.get('/Matrix'))}：I5 转两次")
        bb = nums(form.get("/BBox"))
        if bb is None:
            problems.append(f"第 {i + 1} 页 Form {name} 没有合法 /BBox")
            continue
        if j < len(placements) and src is not None:
            mb = nums(src.pages[placements[j]["pageIndex"]].get("/MediaBox"))
            if mb is None or any(abs(bb[k] - mb[k]) > TOL_PT for k in range(4)):
                problems.append(f"第 {i + 1} 页 Form {name} /BBox={bb} ≠ 来源页 p{placements[j]['pageIndex'] + 1} 的 MediaBox {mb}")
        fb = len(form.get_data()) if hasattr(form, "get_data") else 0
        if fb < MIN_FORM:
            problems.append(f"第 {i + 1} 页 Form {name} 流只有 {fb} B（<{MIN_FORM}）：保矢量的源内容没进去")
        evidence.append(f"p{i + 1} {name}: 无 /Matrix｜/BBox={bb}｜流 {fb} B")
    evidence.append(f"p{i + 1}: MediaBox {box} 页流 {len(raw)} B × Form {len(drawn)} 个")

# ---- 宿主裁定 D6（2026-12-04）：「onWrite 按 pages 真切页」的那条腿（--es ranges 2-2 ⇒ print.cut.pdf）----
cut_evidence = []
cut_missing = [p for p in (cut_p, cut_out_p, cut_plan_p) if not (os.path.isfile(p) and os.path.getsize(p) > 0)]
if cut_missing:
    problems.append(f"D6 的切页腿缺产物：{cut_missing}（{cut_note}）")
elif "print.cut.pdf" not in cut_note:
    problems.append(f"D6 的切页腿本轮没自报 print.cut.pdf 那一行 ⇒ 产物绑不上这次广播（{cut_note}）")
else:
    try:
        cut_plan = json.load(open(cut_plan_p, encoding="utf-8"))
        cut_rd = PdfReader(cut_p)
        cut_src = PdfReader(cut_out_p)
    except Exception as e:
        problems.append(f"D6 切页腿的产物读不了：{e}（{cut_note}）")
    else:
        csheets = cut_plan.get("sheets") or []
        if len(cut_src.pages) != len(csheets):
            problems.append(f"D6：本轮 out.pdf 有 {len(cut_src.pages)} 页 ≠ plan 的版数 {len(csheets)}（切页腿自己那一轮不自洽）")
        if len(cut_rd.pages) != 1:
            problems.append(f"D6：onWrite 收到 ranges=2-2 却写出 {len(cut_rd.pages)} 页（要恰好 1 页）⇒ 没按 pages 切")
        if sha(cut_p) == sha(cut_out_p):
            problems.append("D6：print.cut.pdf 与整份 out.pdf 字节相同 ⇒ 根本没切页（旧写法的症状）")
        else:
            cut_evidence.append(f"字节不同（cut {os.path.getsize(cut_p)} B vs 整份 {os.path.getsize(cut_out_p)} B）⇒ 真动过页")
        if len(csheets) >= 2 and len(cut_rd.pages) == 1:
            sh2 = csheets[1]
            page = cut_rd.pages[0]
            box = nums(page.get("/MediaBox")) if page.get("/MediaBox") is not None else None
            if box is None or abs(box[2] - sh2["widthPt"]) > TOL_PT or abs(box[3] - sh2["heightPt"]) > TOL_PT:
                problems.append(f"D6：切出来的那页 MediaBox {box} ≠ plan 第 2 版 ({sh2['widthPt']}, {sh2['heightPt']}) ⇒ 切错了页")
            else:
                cut_evidence.append(f"切出来的那页 MediaBox {box} == plan 第 2 版")
            cont = page.get("/Contents")
            raw_cut = b""
            if cont is not None:
                items = cont if isinstance(cont, ArrayObject) else [cont]
                for it in items:
                    obj = it.get_object() if hasattr(it, "get_object") else it
                    try:
                        raw_cut += obj.get_data()
                    except Exception:
                        pass
            res = page.get("/Resources")
            res = res.get_object() if hasattr(res, "get_object") else res
            xo = res.get("/XObject") if res is not None else None
            xo = xo.get_object() if hasattr(xo, "get_object") else xo
            drawn_cut = []
            if xo is not None:
                for m in DO_RE.finditer(raw_cut):
                    ref = xo.get("/" + m.group(1).decode())
                    if ref is None:
                        continue
                    obj = ref.get_object()
                    if str(obj.get("/Subtype")) == "/Form":
                        drawn_cut.append(("/" + m.group(1).decode(), obj))
            want = len(sh2.get("placements") or [])
            if len(drawn_cut) != want:
                problems.append(f"D6：切出来的那页只有 {len(drawn_cut)} 个 Form，plan 第 2 版有 {want} 个 placement ⇒ 页内容不完整")
            for name, form in drawn_cut:
                if "/Matrix" in form:
                    problems.append(f"D6：切出来的那页 Form {name} 带 /Matrix：切页不许再乘变换（I5）")
                fb = len(form.get_data()) if hasattr(form, "get_data") else 0
                if fb < MIN_FORM:
                    problems.append(f"D6：切出来的那页 Form {name} 流只有 {fb} B（<{MIN_FORM}）⇒ 切页把矢量内容切掉了")
            def page_text(reader, idx):
                try:
                    return " ".join((reader.pages[idx].extract_text() or "").split())
                except Exception:
                    return ""
            t_cut, t_src = page_text(cut_rd, 0), page_text(cut_src, 1)
            if not t_cut or not t_src:
                problems.append(f"D6：文本读不出来（切页 {len(t_cut)} 字 / out 第 2 页 {len(t_src)} 字）⇒ 无法证明切的就是第 2 页")
            elif t_cut != t_src:
                problems.append(f"D6：切出来的页文本 ≠ out.pdf 第 2 页（cut={t_cut[:60]!r} vs src={t_src[:60]!r}）")
            else:
                cut_evidence.append(f"切出来的页文本 == out.pdf 第 2 页（{len(t_cut)} 字：{t_cut[:48]}…）")
        cut_evidence.append(f"本轮切页腿自报 [{cut_note}]")

detail = (
    f"字节同值 + 结构三条件全过（照 S2-P1b/S3-P2a 的口径）：{len(sheets)} 页 = 本轮 plan 的版数、每页 MediaBox = plan 的 w/h（±{TOL_PT}）、"
    f"每个 Form XObject 无 /Matrix 且 /BBox = 来源页 MediaBox、Form 流 ≥{MIN_FORM} B、版面页不带 /Rotate（I5）；"
    + "；".join(evidence) +
    f"；D6（按 pages 真切页）另跑了一轮 ranges=2-2：" + "；".join(cut_evidence) +
    f"；本轮 plan-json sha256={plan_sha[:12]}…（与预览腿同值 = 同一轮同一份版面）；本轮设备自报两行 [{selftest_line}] / [{dump_line}]；"
    f"两条腿都是直调 onWrite（不造 print job、不弹系统打印界面、不出纸 ⇒ 不占 brief §0 的纸额度，宿主裁定 D7/§2 更正）；{bind_note}"
    if not problems else
    "红：" + " ｜ ".join(problems[:10]) + f"（切页腿现场：{cut_note}）"
)
print(json.dumps({"name": "print_adapter_writes", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
      guard_segment $? "print_adapter_writes" "S3-P2b §3 onWrite 字节与结构块"
    fi
  fi

  # ---- 4) print_job_dispatched（brief §6 #4 + 宿主 2026-12-04 裁定 D9）：**对账型**判据，不是活体探针
  #      两条硬条件：(1) 每条真打记录的 label 必须真出现在 live `adb shell dumpsys print` 里；
  #      (2) 记录里的 creation_time 必须与该 label 的 dumpsys `creation_time=` **逐字相等**（旧 job 冒充、名字撞了都抓）。
  #      未出纸的记录必须显式 paper=false 且 sheets=0（paper 只允许 true/false 两个字面；判据 5 只对 paper=true 求和）。
  #      D9 否掉的写法 = gate 自己派发一条探针 job：那等于每跑一次 gate 就弹一次系统打印界面 + 留一条机械上清不掉的
  #      queued job（人一碰就出纸）。因此 brief §6.1 原注入格 c（`PrintManager.print` 改 `ACTION_VIEW`）记为
  #      「不可机械验证」，注入格换成 c1（塞一条不存在的 label）/ c2（把某行 creation_time 改成别的值）。
  timeout 60 adb -s "$device" shell dumpsys print > "$dumpsys_print" 2>&1
  dumpsys_rc=$?
  # 打印机信息（宿主裁定 **D10 撤回**，2026-12-06）：**只当 detail 尽力记，抓不到不判红**。
  # 判据 4 只保留三条 adb/dumpsys 文本条件：① 每条记录的 label 在 live `dumpsys print` 里存在；
  # ② 记录的 creation_time 与该 job 块的 `creation_time=` 逐字相等；③ 未出纸行必须 paper=false（且 sheets=0）。
  # 被实测否掉、因此整段删掉的两条取道（都依赖「屏幕亮着 / 界面在前台」⇒ 环境赌博）：
  #   ① 荣耀打印机管理界面 `am start` + `uiautomator dump`（锁屏时 0 段 ⇒ 判据随机红）；
  #   ② PrintManager 的 `discovery_service` 块（这台 AGT-AN00 上它只在真人把打印界面开着时出现；
  #      两条 active 服务 `is_discovering_printers=false`，437 行 dumpsys 里没有持久的 Lenovo/203.0.113.100）。
  # 真打印机是否存在由纸面证据（已出的 6 张）承担，不由 gate 证。D7 的另一半仍成立：job 块里的
  # `local_id=PDF printer` 指对话框宿主，不当判据。
  discover_note="本轮不开任何界面（D10 撤回：屏幕状态不是机械证据）；打印机信息只从本轮 dumpsys 的 discovery_service 块尽力抄，抄不到只写文案、不判红"
  python3 - "$print_log" "$sample_list" "$dumpsys_print" "$dumpsys_rc" "$adb_ok" "$device" "$discover_note" "$printer_ip" <<'PYEOF' >> "$checks_file"
import json, os, sys

# printer_ip 来自 tools/env.local.sh（不入库）；空 ⇒ 打印机比对只写文案，不拿占位值冒充证据
log_path, list_path, dump_path, dump_rc_raw, adb_ok, device, discover_note, printer_ip = sys.argv[1:9]   # adb_ok/device 只写进文案
MIN_DETAIL_LINES = 3          # 每个 job 至少递出 label / print_job_id / state 三行原文
PAPER_WORDS = ("true", "false")   # 宿主裁定 D9：只这两个字面，不许 yes/no/0/1


def read_tsv(path, min_cols):
    rows = []
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            if line.startswith("#"):
                continue
            f = line.rstrip("\n").split("\t")
            if len(f) >= min_cols:
                rows.append(f)
    return rows


records = read_tsv(log_path, 7)      # label job plan_sha sheets creation_time paper 说明
samples = {r[0]: r for r in read_tsv(list_path, 5)}   # label pdf plan_json plan_sha 张数 说明
try:
    dump_lines = [l.rstrip("\r") for l in open(dump_path, encoding="utf-8", errors="replace")]
except Exception:
    dump_lines = []
dump_rc = int(dump_rc_raw) if dump_rc_raw.lstrip("-").isdigit() else dump_rc_raw

problems, evidence = [], []
if dump_rc != 0 or not dump_lines:
    problems.append(f"adb shell dumpsys print 没拿到输出（exit {dump_rc}，{len(dump_lines)} 行）：本分支不许 skipped ⇒ 记红")
if not records:
    problems.append(f"读不到 {log_path}（或它是空的）：判据 4 是「记录 ↔ dumpsys」的对账，没有记录就没有对账对象（本分支不记 skipped）")


def job_block(label):
    hits = [i for i, l in enumerate(dump_lines) if l.strip() == "label=" + label]
    return None if not hits else dump_lines[hits[0]:hits[0] + 60]


def field(block, key):
    for l in block:
        s = l.strip()
        if s.startswith(key + "="):
            return s
    return ""


def service_list_block(header):
    out, inside = [], False
    for l in dump_lines:
        s = l.strip()
        if s == header:
            inside = True
            continue
        if inside:
            if s.startswith("]"):
                inside = False
            elif s.startswith("package_name="):
                out.append(s.split("=", 1)[1])
    return out


active_block = service_list_block("actives_services=[")
disabled_block = service_list_block("disabled_services=[")
disc_block = []
for i, l in enumerate(dump_lines):
    if l.strip() == "discovery_service={":
        for sub in dump_lines[i + 1:i + 60]:
            s = sub.strip()
            if s.startswith("capabilities={"):
                break
            disc_block.append(s)
        break
printer_lines = [s for s in disc_block if s.startswith(("name=", "description=", "status="))]
# 宿主裁定 **D10 撤回**（2026-12-06）：打印机存在性不进判据 —— 有 `discovery_service` 块就把三行抄进 detail，
# 没有（或里面的名字/地址对不上）也只写文案、**不判红**。判据 4 的红只能来自上面三条对账条件。
DISC_DESC = f"description={printer_ip}" if printer_ip else ""
if disc_block and not DISC_DESC:
    evidence.append("打印机信息：未配 tools/env.local.sh 里的 PRINTER_IP ⇒ 无法比对（照 D10 撤回只记文案、不判红）；discovery_service 块：" + " ｜ ".join(printer_lines))
elif disc_block:
    note = "对得上目的打印机" if DISC_DESC in disc_block else "与目的打印机对不上（照 D10 撤回只记文案、不判红）"
    evidence.append(f"打印机信息（尽力记，不判红）：discovery_service 块 {note}：{' ｜ '.join(printer_lines) or '（块里没有 name/description/status 行）'}")
else:
    evidence.append("打印机信息：未抓到，不判红（本轮 dumpsys 里没有 discovery_service 块；这台机器上它只在真人把打印界面开着时出现）")

our_queued = []
for rec in records:
    label, job, plan_sha, sheets_txt, created, paper = rec[0], rec[1], rec[2], rec[3], rec[4], rec[5]
    if not job:
        problems.append(f"{label}：真打记录的 job 字段是空的（{log_path}）")
        continue
    if paper not in PAPER_WORDS:
        problems.append(f"{label}：paper 列是 {paper!r}，只允许 true/false 两个字面（D9：混用就是口径漂移）")
    block = job_block(job)
    if block is None:
        problems.append(f"{label}：dumpsys print 里没有 label={job} 这个 job（不许拿「用户说打了」当证据，brief §6 #4）")
        continue
    core = [field(block, k) for k in ("label", "print_job_id", "state")]
    core = [c for c in core if c]
    if len(core) < MIN_DETAIL_LINES:
        problems.append(f"{label}：job 状态原文只读到 {len(core)} 行（<{MIN_DETAIL_LINES}）")
    state_line = field(block, "state")
    if "state=1" in state_line:
        our_queued.append(label)
    created_line = field(block, "creation_time")
    if not created:
        problems.append(f"{label}：{log_path} 里 creation_time 是空的 ⇒ D9 的第二条硬条件没有比对对象")
    elif not created_line:
        problems.append(f"{label}：dumpsys 的 job 块里没有 creation_time= 行（tsv 记的是 {created!r}）")
    elif created != created_line.split("=", 1)[1].strip():
        problems.append(f"{label}：creation_time 不逐字相等 —— 记录里是 {created!r}，dumpsys 里是 {created_line!r}（同名旧 job 冒充就是靠这条抓）")
    else:
        evidence.append(f"{label} creation_time 逐字相等（{created}）")
    if paper == "false":
        if sheets_txt.strip() != "0":
            problems.append(f"{label}：paper=false 但 sheets 列是 {sheets_txt!r}，未出纸的行不许计张数")
        evidence.append(f"{label} 显式标注未出纸（paper=false / sheets=0）")
    svc_lines = [l.strip() for l in block if l.strip().startswith("package_name=")]
    id_lines = [l.strip() for l in block if l.strip().startswith("local_id=")]
    evidence.insert(len(evidence), f"{label} → " + " ｜ ".join(core) + f"｜服务/打印机：{' '.join(svc_lines + id_lines) or '（job 块里没写）'}")
    sample = samples.get(label)
    if sample is None:
        problems.append(f"{label}：{list_path} 里没有这条样张 ⇒ 真打记录对不上样张清单（判据 5 的三方对账也起不来）")
    elif plan_sha and sample[3] and plan_sha != sample[3]:
        problems.append(f"{label}：真打记录的 plan-json sha256 {plan_sha[:12]}… ≠ 样张清单里的 {sample[3][:12]}… ⇒ 送打的那份不是清单里那份版面")

# 界面兜底（D10 撤回后）：本判据不开任何界面 ⇒ 没有 gate 自己留下的界面要停；只把 queued 现状现形，
# 不再 force-stop（那会干掉用户自己开着的界面，而它已不是本轮的副作用）。
if our_queued:
    ui_note = f"本轮有 {len(our_queued)} 条记录对应的 job 处于 queued（state=1）：{our_queued}（用户可能正要点）"
else:
    ui_note = "本轮 dumpsys 里没有 ours job 处于 queued"

detail = (
    f"真打记录 {len(records)} 条，逐条在 `adb shell dumpsys print` 里找到 job 块且 creation_time 逐字相等：" + "；".join(evidence) +
    f"。出纸通道（D7 更正：job 块里的 `local_id=PDF printer` 指的是对话框宿主（com.android.printspooler/PrintActivity），不是目的打印机，所以不当判据；"
    f"D10 撤回：打印机存在性只当 detail 尽力记，抓不到不判红）："
    f"actives_services=[{', '.join(active_block) or '读不出'}]／disabled_services=[{', '.join(disabled_block) or '无'}]；{discover_note}。"
    f"dumpsys 共 {len(dump_lines)} 行（落盘 {dump_path}）。{ui_note}。"
    "口径（宿主裁定 D9）：这条守「job 真存在 + 名字与 creation_time 都对得上本轮记录」，不证明纸本身（state 是 spooler 状态机），"
    "也不做活体派发探针（那会每次弹界面 + 留机械清不掉的 queued job）"
    if not problems else
    "红：" + " ｜ ".join(problems[:10]) + f"（真打记录 {len(records)} 条；dumpsys {len(dump_lines)} 行；{ui_note}）"
)
print(json.dumps({"name": "print_job_dispatched", "ok": not problems, "detail": detail}, ensure_ascii=False))
PYEOF
  guard_segment $? "print_job_dispatched" "S3-P2b §4 dumpsys job 块"

  # ---- 5) paper_log（brief §6 #5 + 宿主裁定 D9）：台账的 S3-P2b 行 ≤5 / 每行有 job 名与样张 label /
  #      合计只算 paper=true 的记录；>5 = 红
  python3 - "docs/paper-budget.md" "$print_log" "$sample_list" <<'PYEOF' >> "$checks_file"
import json, os, re, sys

budget, log_path, list_path = sys.argv[1], sys.argv[2], sys.argv[3]
MAX_SHEETS = 5      # brief §0：S3-P2b 最多 5 张；超额度 = 红（要超必须 contact_supervisor，本脚本不代劳）
PAPER_WORDS = ("true", "false")


def read_tsv(path, min_cols):
    rows = []
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            if line.startswith("#"):
                continue
            f = line.rstrip("\n").split("\t")
            if len(f) >= min_cols:
                rows.append(f)
    return rows


records = read_tsv(log_path, 7)
samples = {r[0]: r for r in read_tsv(list_path, 5)}
rows = []


def ledger_shaped(cols):
    """台账行的形状（宿主裁定 2026-12-06，S5-P4 判据 1 那一轮）：日期列以 2026 开头、列数 ≥6、且有 job 标识；
    只数真打记录，不数 ff2e4ad 加的「构成与归属」汇总表（与 S2-P1c 判据 5、S5-P4 判据 1 同一把尺）。"""
    return len(cols) >= 6 and cols[0].startswith("2026") and re.search(r"\d+", cols[1]) is not None


for lineno, line in enumerate(open(budget, encoding="utf-8"), 1):
    if line.lstrip().startswith("|") and "S3-P2b" in line:
        cols = [c.strip() for c in line.strip().strip("|").split("|")]
        if not ledger_shaped(cols):
            continue
        rows.append((lineno, cols, line))

problems, evidence = [], []
total = 0
expected = 0
for rec in records:
    if rec[5] not in PAPER_WORDS:
        problems.append(f"{rec[0]}：paper 列是 {rec[5]!r}，只允许 true/false 两个字面（D9）")
        continue
    if rec[5] == "true":
        m = re.search(r"\d+", rec[3])
        if not m:
            problems.append(f"{rec[0]}：真打记录的 sheets 列读不出数字（{rec[3]!r}）")
        else:
            expected += int(m.group())
for lineno, cols, _ in rows:
    job = cols[1] if len(cols) > 1 else ""
    content = cols[2] if len(cols) > 2 else ""
    sheets_txt = cols[3] if len(cols) > 3 else ""
    m = re.search(r"\d+", sheets_txt)
    if not m:
        problems.append(f"第 {lineno} 行的张数列读不出数字（{sheets_txt!r}）")
        continue
    total += int(m.group())
    if not job:
        problems.append(f"第 {lineno} 行没有 job 名（brief §6 #5：每行要有 job 名）")
    if not re.search(r"S[123]", content):
        problems.append(f"第 {lineno} 行没有样张 label（S1/S2/S3 那种名字）：{content!r}")
    matched = [r for r in records if r[1] and r[1] in " ".join(cols)]
    if not matched:
        problems.append(f"第 {lineno} 行的 job（{job}）在 {log_path} 里没有对应记录 ⇒ 台账行没真打过")
    else:
        rec = matched[0]
        label = rec[0]
        sample = samples.get(label)
        if sample is None:
            problems.append(f"第 {lineno} 行对应的记录（label={label}，job={rec[1]}）在 {list_path} 里没有样张条目")
        elif rec[2] and sample[3] and rec[2] != sample[3]:
            problems.append(f"{label}：台账那一行绑到的记录记的 plan sha {rec[2][:12]}… ≠ 样张清单的 {sample[3][:12]}…")
        elif rec[5] == "false" and int(m.group()) != 0:
            problems.append(f"{label}：记录里 paper=false（未出纸），台账行却记了 {m.group()} 张")
        else:
            evidence.append(f"第 {lineno} 行 job={rec[1]} label={label} 台账张数={int(m.group())} 记录 paper={rec[5]} / sheets={rec[3]} plan sha={sample[3][:12]}…")
if total > MAX_SHEETS:
    problems.append(f"S3-P2b 的张数合计 {total} > {MAX_SHEETS}（超 brief §0 的额度；超额必须宿主裁定，不许先打了再说）")
if total != expected:
    problems.append(f"台账合计 {total} 张 ≠ 真打记录里 paper=true 的 sheets 之和 {expected}（D9：只对 paper=true 求和）⇒「合计 = 实际出纸张数」的机械半边不成立")
if len(rows) != len(records):
    problems.append(f"台账 {len(rows)} 行 vs 真打记录 {len(records)} 条不相等 ⇒ 有一条记录没落账或有一行没记录")
if not rows and not records:
    problems.append("台账里没有任何 S3-P2b 行，也没有真打记录：brief §8 #2 要的「三张样张 + 台账行」还没发生（本分支不记 skipped）")

detail = (
    f"台账 {len(rows)} 行 / 合计 {total} 张（≤{MAX_SHEETS}）；真打记录 {len(records)} 条（paper=true 的 sheets 之和 = {expected}）；逐行对账通过：" + "；".join(evidence) +
    "。口径：这条守的是「台账行 ↔ job 记录 ↔ 本轮版面(plan-json sha256) ↔ paper 字面」的对应关系，不证明纸本身（brief §8 #5：纸面由用户目视）"
    if not problems else
    "红：" + " ｜ ".join(problems[:10]) + f"（台账 {len(rows)} 行 / 合计 {total} 张；真打记录 {len(records)} 条）"
)
print(json.dumps({"name": "paper_log", "ok": not problems, "detail": detail}, ensure_ascii=False))
PYEOF
  guard_segment $? "paper_log" "S3-P2b §5 台账与真打记录对账块"

  # ---- 6) gate_contract（brief §6 #6）：EXPECTED_S3P2B 恰 5 名且与发射集合相等；skipped 在本分支算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S3P2B = {
    "s3p2a_gate", "preview_matches_pdf", "print_adapter_writes", "print_job_dispatched", "paper_log",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S3P2B) - set(names))
extra = sorted(set(names) - set(EXPECTED_S3P2B))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S3P2B)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S3P2B)} + 1（gate_contract 自己）= {len(names) + 1} 条（brief §6 抬头的「5 名 + gate_contract = 6 条发射」）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（本分支零调用 add_skipped，brief §6 抬头：设备不可用 = 红）。"
              "口径：这六条守的是「预览/打印拿到的就是引擎产出的那份 PDF + job 真存在 + 台账对账」，"
              "纸面对不对由用户目视（brief §8 #5）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S3P2B)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S3P2B) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S3-P2b §6 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi
# ================================================================ S4-P3 分支（docs/briefs/S4-P3.md §6）
# 5 名判据 + gate_contract = 6 条发射（EXPECTED_S4P3 不含 gate_contract 自己）。
# **本分支零调用 add_skipped**（brief §6 抬头：设备不在 = 红）。判据逐字来自 brief §6 的五行。
# 口径（开工前问过宿主的裁定，原文见 tmp/reports/S4-P3.impl.md §0/§5，回填在 implementation-plan §3）：
#   · 判据 5 的 `order=fwd` ↔ `:cli` 的 `across`：词表映射写在本分支（不给 `--order` 加 fwd 别名——
#     `across|down` 是 `:core` 的闭集契约，为一条判据扩公共面是本末倒置）；
#   · 判据 5 读的「四字段」= `nupcli --resolved-json` 写出的那份文件（解析后的实际值）——**不是** plan.json：
#     plan.json 的字节被 S2-P1c 判据 paper_log 绑死（它把本轮 plan-json 的 sha256 与真打记录
#     tmp/S2-P1c/print-jobs.tsv 里的 plan_sha 逐字对账）⇒ 往诊断输出里加顶层键会把三条真打记录全部打成红
#     （实测：回退到 HEAD 的 PlanJson.kt 后三条样张的 sha 与台账逐字相等：e8c2132a4e1e / 3d2f7606941d / 28285c5bc410）；
#     宿主 2026-12-04 因此裁定「新开一个文件」而不是往 plan.json 加字段（也不许改上游台账哈希）；
#   · 判据 2 的等效字号用 `:core` 既有默认 `bodyPt=24`（FR-225 面板同一把尺）；detail 里并报样本真实正文 9pt；
#   · 判据 2 用**显式参数**而不是 `--preset invoice`：注入格 d（模板写成 up=2）只该打红 invoice_preset
#     ——brief §6.1 的期望红集合是**单名**，用 --preset 会把两条一起打红；
#   · 判据 3 的 1:1 = `--one-to-one`（layout-spec §7.1：1:1 是开关，不是 `up=1` 的同义词），
#     brief 字面的那条「A4 源页 `--up 1` 必须 rc=0」原样保留作第二条对照；
#   · 判据 4 的「不重编码」取最硬的读法：**内层流与源 JPEG 逐字节相等**（±5% 是 brief 的档，实测 ratio=1.0000）。
# 上游七个分支一行没改（brief §3）：判据 1 只**读** `tools/verify.sh S3-P2b` 的输出。
if [ "$sprint" = "S4-P3" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-2400}   # 判据 1 的子 gate = 一整轮 S3-P2b（里面还有一整轮 S3-P2a→S2-P1c→S2-P1b）
  dir=tmp/S4-P3
  mkdir -p "$dir" "$dir/render"
  nupcli_bin=cli/build/install/nupcli/bin/nupcli
  samples_dir=$dir/samples
  samples_log=tmp/S4-P3.samples.out
  s3p2b_log1=tmp/S4-P3.s3p2b.gate.out
  s3p2b_log2=tmp/S4-P3.s3p2b.gate2.out
  BODY_PT_CONVENTION=24.0     # :core Plan.equivalentFontSize(bodyPt=24.0) 的分母 = FR-225 面板口径
  BODY_PT_SAMPLE=9.0          # tools/samples/build.sh 生成的发票正文字号（判据 2 的 detail 里并报，不替换上面那条）

  # ---- 0) 样本先行（prep，不是判据）：判据 2/3/4 的输入只有 tools/samples/build.sh 这一个来源
  timeout 600 tools/samples/build.sh > "$samples_log" 2>&1
  samples_rc=$?

  # ---- 0a) 本轮 launcher：判据 2/4/5 用的 nupcli 由本分支自己现跑 :cli:installDist 产出
  # （照 S2-P1b 判据 2 的先例：--rerun-tasks + 日志里必须有真执行行）。不这么做就会撞在「源码比 launcher 新」
  # 这条闸门上——实测发生过：子 gate 里的 gradle 只重跑 :core:test / :cli:compileKotlin，不重写 launcher。
  GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-900}
  gradle_log=tmp/S4-P3.gradle.log
  timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :cli:installDist > "$gradle_log" 2>&1
  gradle_rc=$?
  install_line=$(grep -E '^> Task :cli:installDist( |$)' "$gradle_log" 2> /dev/null \
    | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)

  # launcher 新鲜度闸门（S2-P1b 的 F1 同一条口径的轻量版）：判据 2/4/5 跑在旧 launcher 上不算证据。
  newest_kt_line=$(find core/src/main cli/src/main pdfbox/src/main -name '*.kt' -printf '%T@ %p\n' 2> /dev/null | sort -n | tail -1)
  newest_kt_epoch=$(printf '%s' "$newest_kt_line" | awk '{printf "%d", $1}')
  newest_kt_file=$(printf '%s' "$newest_kt_line" | cut -d' ' -f2-)
  launcher_epoch=$(stat -c %Y "$nupcli_bin" 2> /dev/null || echo 0)
  launcher_note=""
  if [ "$gradle_rc" -ne 0 ]; then
    launcher_note="./gradlew --rerun-tasks :cli:installDist 退出码 $gradle_rc（日志 $gradle_log）⇒ 本轮没有可用的 nupcli"
  elif [ -z "$install_line" ]; then
    launcher_note=":cli:installDist 退出 0 但日志里没有真执行行（UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED 都不算）：task 行 [$(grep -E '^> Task ' "$gradle_log" 2> /dev/null | tr '\n' ' ')]"
  elif [ ! -x "$nupcli_bin" ]; then
    launcher_note="$nupcli_bin 不存在或不可执行 ⇒ 判据 2/4/5 没有可跑的 nupcli（installDist 那一条：$install_line）"
  elif [ "${launcher_epoch:-0}" -lt "${newest_kt_epoch:-0}" ]; then
    launcher_note="launcher 比源码旧：$nupcli_bin mtime=$(date -d "@${launcher_epoch:-0}" '+%F %T') < 最新 .kt ${newest_kt_file:-?} mtime=$(date -d "@${newest_kt_epoch:-0}" '+%F %T') ⇒ 判据跑在旧 launcher 上，不算证据（installDist 行：$install_line）"
  fi

  # ---- 1) s3p2b_gate（brief §6 #1）：子进程 tools/verify.sh S3-P2b 6 条发射，允许「5 绿 1 红」且红只能是 paper_log
  # 子 gate 里有设备腿（S3-P2a 的广播/pull），实测有间歇红 ⇒ 允许**一次重试**，但两次原始输出都留在 tmp/，
  # detail 里两次的红集合都点名（不许只留绿的那次）。判据本身仍是「paper_log 之外的红 = 本条红」。
  eval_s3p2b() { # stdout 一行：COMPLIANT … / RED … / BROKEN …
    python3 - "$1" <<'PY'
import json, sys

EXPECTED_SUB = {"s3p2a_gate", "preview_matches_pdf", "print_adapter_writes", "print_job_dispatched",
                "paper_log", "gate_contract"}
ALLOWED_RED = {"paper_log"}
try:
    lines = [l for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
    doc = json.loads(lines[-1])
except Exception as e:
    print(f"BROKEN 末行不是 JSON（{e}）")
    raise SystemExit
checks = doc.get("checks") or []
names = [c.get("name") for c in checks]
red = sorted({str(c.get("name")) for c in checks if not c.get("ok")})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
dupes = sorted({n for n in names if names.count(n) > 1})
problems = []
if len(names) != 6:
    problems.append(f"发射 {len(names)} 条 ≠ 6")
missing = sorted(EXPECTED_SUB - set(str(n) for n in names))
extra = sorted(set(str(n) for n in names) - EXPECTED_SUB)
if missing:
    problems.append("缺名 " + ",".join(missing))
if extra:
    problems.append("多名 " + ",".join(extra))
if dupes:
    problems.append("重复名 " + ",".join(dupes))
if skipped:
    problems.append("子 gate 里出现 skipped " + ",".join(skipped) + "（S3-P2b 分支零调用 add_skipped）")
bad = sorted(set(red) - ALLOWED_RED)
if bad:
    problems.append("paper_log 之外的红 " + ",".join(bad))
if problems:
    print("RED：" + "；".join(problems) + f"（红集合 {red}、passed={doc.get('passed')}）")
else:
    print(f"COMPLIANT：{len(names) - len(red)} 绿 / {len(red)} 红（红集合 {red}）")
PY
  }
  timeout "$ENGINE_TIMEOUT" tools/verify.sh S3-P2b > "$s3p2b_log1" 2> "$s3p2b_log1.err"
  s3p2b_rc1=$?
  verdict1=$(eval_s3p2b "$s3p2b_log1")
  s3p2b_rc2=""; verdict2=""
  case "$verdict1" in
    COMPLIANT*) : ;;
    *)
      timeout "$ENGINE_TIMEOUT" tools/verify.sh S3-P2b > "$s3p2b_log2" 2> "$s3p2b_log2.err"
      s3p2b_rc2=$?
      verdict2=$(eval_s3p2b "$s3p2b_log2")
      ;;
  esac
  python3 - "$verdict1" "$s3p2b_rc1" "$s3p2b_log1" "$verdict2" "$s3p2b_rc2" "$s3p2b_log2" <<'PY' >> "$checks_file"
import json, sys

v1, rc1, log1, v2, rc2, log2 = sys.argv[1:7]
runs = [(v1, rc1, log1)] + ([(v2, rc2, log2)] if v2 else [])
ok = any(str(v).startswith("COMPLIANT") for v, _, _ in runs)
parts = [f"第 {i} 次（exit {rc}，日志 {log}）：{v}" for i, (v, rc, log) in enumerate(runs, 1)]
retry_note = ("只跑了一次（第一次就合规 ⇒ 不重试）" if len(runs) == 1
              else "跑了两次的证据都在（设备腿间歇红是 S3-P2b 的已知现象，recon §8）：两次原文都落盘、两次判定都在下面")
detail = (
    f"子进程 tools/verify.sh S3-P2b：{' ｜ '.join(parts)}。{retry_note}。"
    "口径：允许的红只有 paper_log（S3 实打 6 > 额度 5，docs/paper-budget.md 行 24–28），"
    "paper_log 之外任何红 / 名字集合不等于 5 名 + gate_contract / 出现 skipped ⇒ 本条红。"
    "跨 sprint 耦合（recon §7 第 6 条）：这条的前提是「S3-P2b 的 paper_log 因超额而红」；"
    "若哪天台账被改成绿，本条允许项变成「6 绿」而不是反过来红——写在这里，不当默认成立。"
    if ok else
    "红：" + " ｜ ".join(parts) + "（两次都不合规；允许的红集合 ⊆ {paper_log}）"
)
print(json.dumps({"name": "s3p2b_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "s3p2b_gate" "S4-P3 §1 子 gate 继承块"

  # ---- 2) mixed_inputs_plan（brief §6 #2）：12 张发票（8 PDF + 4 图片）→ 3 版 / 12 格 / 顺序 == 输入顺序 / 等效字号
  python3 - "$samples_dir" "$nupcli_bin" "$dir/mixed.pdf" "$dir/mixed.plan.json" "$dir/render/mixed" \
            "$launcher_note" "$samples_rc" "$BODY_PT_CONVENTION" "$BODY_PT_SAMPLE" <<'PY' >> "$checks_file"
import glob, json, math, os, re, subprocess, sys

samples_dir, nupcli, out_pdf, out_plan, render_stem = sys.argv[1:6]
launcher_note, samples_rc = sys.argv[6], int(sys.argv[7])
BODY_CONV, BODY_SAMPLE = float(sys.argv[8]), float(sys.argv[9])
DPI, STD_MIN, PX_TOL = 150, 8.0, 1          # 与 S2-P1c 判据 3 同一把尺（brief 没给数值 ⇒ 沿用并登记）
EQUIV_MIN = 6.0                              # brief §6 #2
problems, evidence = [], []


def run(cmd, timeout=180):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def pgm(path):
    """pdftoppm -gray 的 P5 → (w, h, 像素字节)。纯 python（本机没有 numpy/PIL，S2-P1c 判据 3 同一份读法）。"""
    data = open(path, "rb").read()
    if data[:2] != b"P5":
        raise ValueError(f"{path} 不是 P5 PGM（头 {data[:4]!r}）")
    i, vals = 2, []
    while len(vals) < 3:
        while i < len(data) and (data[i:i + 1] in b" \t\n\r" or data[i:i + 1] == b"#"):
            i = data.index(b"\n", i) + 1 if data[i:i + 1] == b"#" else i + 1
        m = re.match(rb"\d+", data[i:])
        if not m:
            raise ValueError(f"{path} 的 PGM 头不完整")
        vals.append(int(m.group()))
        i += m.end()
    w, h = vals[0], vals[1]
    return w, h, data[i + 1:i + 1 + w * h]


if launcher_note:
    problems.append(launcher_note)
if samples_rc != 0:
    problems.append(f"tools/samples/build.sh 退出码 {samples_rc}（日志 tmp/S4-P3.samples.out）⇒ 样本没生成")

pdfs = sorted(glob.glob(os.path.join(samples_dir, "inv-*.pdf")))
jpgs = sorted(glob.glob(os.path.join(samples_dir, "inv-*.jpg")))
inputs = sorted(pdfs + jpgs)
if len(pdfs) != 8 or len(jpgs) != 4:
    problems.append(f"样本数不对：PDF {len(pdfs)}（应 8）+ 图片 {len(jpgs)}（应 4）")
expected_labels = [os.path.basename(p) + " p1" for p in inputs]

# 每张样本自己也要先合格（brief §5：每张带 %%BoundingBox 与可识别的日期文字）
for path in pdfs:
    idx = int(re.search(r"inv-(\d+)", path).group(1))
    info = run(["pdfinfo", path]).stdout
    pages = re.search(r"^Pages:\s+(\d+)", info, re.M)
    if not pages or pages.group(1) != "1":
        problems.append(f"{os.path.basename(path)}：pdfinfo Pages={pages.group(1) if pages else '读不到'}（要 1）")
    bbox = run(["gs", "-q", "-dBATCH", "-dNOPAUSE", "-o", "/dev/null", "-sDEVICE=bbox", path], timeout=120)
    n_bbox = len([l for l in (bbox.stdout + bbox.stderr).splitlines() if l.startswith("%%BoundingBox:")])
    if n_bbox < 1:
        problems.append(f"{os.path.basename(path)}：gs -sDEVICE=bbox 没给出 %%BoundingBox（裁白边那把尺读不到它）")
    text = run(["pdftotext", path, "-"]).stdout
    if f"date 2026-11-{idx:02d}" not in text:
        problems.append(f"{os.path.basename(path)}：pdftotext 里没有该票日期 date 2026-11-{idx:02d}")
    evidence.append(f"{os.path.basename(path)}（bbox {n_bbox} 条、日期 date 2026-11-{idx:02d} 读到）")
for path in jpgs:
    raw = open(path, "rb").read()
    if len(raw) < 1000 or raw[:2] != b"\xff\xd8":
        problems.append(f"{os.path.basename(path)}：不是合格的 JPEG（{len(raw)} B）")

if not problems and len(inputs) == 12:
    for f in (out_pdf, out_plan):
        if os.path.exists(f):
            os.remove(f)
    # 显式参数（不用 --preset：见本分支抬头的口径第 4 条）
    p = run([nupcli, "--up", "4", "--paper", "a4", "--trim", "-o", out_pdf, "--plan-json", out_plan] + inputs,
            timeout=300)
    if p.returncode != 0:
        problems.append(f"nupcli 退出码 {p.returncode}：{(p.stderr or p.stdout).strip()[:200]}")
    else:
        try:
            doc = json.load(open(out_plan, encoding="utf-8"))
        except Exception as e:
            problems.append(f"{out_plan} 读不了（{e}）")
            doc = None
        if doc is not None:
            sheets = doc.get("sheets") or []
            placements = [pl for s in sheets for pl in (s.get("placements") or [])]
            if len(sheets) != 3:
                problems.append(f"sheets = {len(sheets)}，要 3（12 页 × up 4 ⇒ 3 版，H5）")
            if len(placements) != 12:
                problems.append(f"placements = {len(placements)}，要 12")
            got_labels = [pl.get("srcLabel") for s in sheets for pl in (s.get("placements") or [])]
            if got_labels != expected_labels:
                problems.append("srcLabel 顺序 ≠ 输入顺序（H1）：实到 " + " ".join(got_labels) + " ↔ 期望 " + " ".join(expected_labels))
            else:
                evidence.append("12 条 srcLabel 逐条 == 输入顺序（首 " + str(got_labels[0]) + "、尾 " + str(got_labels[-1]) + "）")
            bad_scale = [pl for pl in placements if not (pl.get("scale") is not None and pl["scale"] <= 1.0 + 1e-9)]
            if bad_scale:
                problems.append(f"{len(bad_scale)} 条 placement 的 scale > 1.0（I3 封顶 100%，未开 --allow-upscale）")
            notfit = [pl for pl in placements if pl.get("fitsInCell") is not True]
            if notfit:
                problems.append(f"{len(notfit)} 条 placement fitsInCell=false（H5：塞不下要报红而不是挤进去）")
            for s in sheets:
                w, h = s.get("widthPt"), s.get("heightPt")
                if not ((abs(w - 595.276) <= 1e-3 and abs(h - 841.890) <= 1e-3) or (abs(w - 841.890) <= 1e-3 and abs(h - 595.276) <= 1e-3)):
                    problems.append(f"sheets[{s.get('sheetIndex')}] 页尺寸 {w}×{h}pt 不是 A4（I1：输出页尺寸严格等于目标纸张）")
                if s.get("up") != 4 or (s.get("cols") or 0) * (s.get("rows") or 0) != 4:
                    problems.append(f"sheets[{s.get('sheetIndex')}] up={s.get('up')} cols×rows={s.get('cols')}×{s.get('rows')}，要 2×2")
            scales = [pl["scale"] for pl in placements if isinstance(pl.get("scale"), (int, float))]
            min_scale = min(scales) if scales else None
            if min_scale is None:
                problems.append("没有任何 scale 可读 ⇒ 等效字号无法判定")
            else:
                equiv_conv = BODY_CONV * min_scale
                equiv_sample = BODY_SAMPLE * min_scale
                if equiv_conv < EQUIV_MIN:
                    problems.append(f"等效字号（bodyPt={BODY_CONV} 口径，:core 默认 / FR-225）= {equiv_conv:.2f}pt < {EQUIV_MIN}")
                evidence.append(f"minScale={min_scale:.6f} ⇒ 等效字号 {equiv_conv:.2f}pt（24pt 口径，判据用的这把尺）"
                                f" / {equiv_sample:.2f}pt（样本正文 {BODY_SAMPLE:g}pt 的真实等效，两条都 ≥ {EQUIV_MIN}"
                                f"{'，样本那条也过' if equiv_sample >= EQUIV_MIN else '，注意样本那条不足'}）")
            # 产物页数 + 逐格渲图方差（送打前的那道闸门，这里先替纸面跑一遍）
            info_out = run(["pdfinfo", out_pdf]).stdout
            m_pages = re.search(r"^Pages:\s+(\d+)", info_out, re.M)
            n_pdf_pages = int(m_pages.group(1)) if m_pages else -1
            subprocess.run(["pdftoppm", "-gray", "-r", str(DPI), out_pdf, render_stem], timeout=300, check=True)
            pgms = sorted(glob.glob(render_stem + "*.pgm"))
            if len(pgms) != len(sheets):
                problems.append(f"渲图 {len(pgms)} 张 ≠ plan 的 {len(sheets)} 版")
            stds = []
            for si, s in enumerate(sheets):
                if si >= len(pgms):
                    break
                w, h, raw = pgm(pgms[si])
                exp_w, exp_h = math.ceil(s["widthPt"] * DPI / 72.0), math.ceil(s["heightPt"] * DPI / 72.0)
                if abs(w - exp_w) > PX_TOL or abs(h - exp_h) > PX_TOL:
                    problems.append(f"版 {si + 1}：渲图 {w}×{h}px ≠ {s['widthPt']}×{s['heightPt']}pt @{DPI}dpi 的 {exp_w}×{exp_h}px")
                sc = DPI / 72.0
                from collections import Counter
                for c in s.get("cells") or []:
                    x0, x1 = int(round(c["x"] * sc)), int(round((c["x"] + c["w"]) * sc))
                    top = s["heightPt"] - (c["y"] + c["h"])
                    y0, y1 = int(round(top * sc)), int(round((top + c["h"]) * sc))
                    cnt = Counter()
                    for yy in range(max(0, y0), min(h, y1)):
                        cnt.update(raw[yy * w + max(0, x0): yy * w + min(w, x1)])
                    n = sum(cnt.values())
                    if n == 0:
                        problems.append(f"版 {si + 1} 格 {c['slot']}：格框在渲图里零像素")
                        continue
                    mean = sum(v * k for v, k in cnt.items()) / n
                    var = sum(k * (v - mean) ** 2 for v, k in cnt.items()) / n
                    std = math.sqrt(var)
                    ink = sum(k for v, k in cnt.items() if v < 200) / n
                    if std <= STD_MIN:
                        problems.append(f"版 {si + 1} 格 {c['slot']}：像素标准差 {std:.2f} ≤ {STD_MIN}（空白格必红）")
                    stds.append(std)
                    evidence.append(f"版{si + 1}格{c['slot']} std={std:.1f}/墨 {ink * 100:.1f}%")
            if n_pdf_pages != len(sheets):
                problems.append(f"产物 PDF 页数 {n_pdf_pages} ≠ plan 的 {len(sheets)} 版")
            if stds:
                evidence.append(f"{len(stds)} 格像素标准差 {min(stds):.1f}…{max(stds):.1f}（阈值 > {STD_MIN}）")

detail = (
    f"12 个输入（8 PDF + 4 JPG，按文件名升序送进 nupcli）→ 3 版 × 2×2 格（A4 横向 841.89×595.276pt，I7 自动切横）"
    f" / 12 格全部 fitsInCell / scale ≤ 1.0（I3）；" + "；".join(evidence) +
    f"。口径：等效字号的分母用 `:core` 既有默认 bodyPt={BODY_CONV:g}（FR-225 面板那把尺），"
    f"判据 2 用显式 --up 4 --paper a4 --trim 而不是 --preset（注入格 d 只该打红 invoice_preset）；"
    "std/DPI/容差沿用 S2-P1c 判据 3 的数字（brief 没给阈值 ⇒ 沿用上一 sprint 的口径并在此登记）"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence[:6])}"
)
print(json.dumps({"name": "mixed_inputs_plan", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "mixed_inputs_plan" "S4-P3 §2 混合输入腿"

  # ---- 3) one_to_one_warning（brief §6 #3 / B4 / H2）：塞不下必须失败，不许静默缩放
  python3 - "$nupcli_bin" "$samples_dir" "$dir" "$launcher_note" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

nupcli, samples_dir, dir_, launcher_note = sys.argv[1:5]
problems, evidence = [], []


def run(args, out_pdf, out_plan):
    for f in (out_pdf, out_plan):
        if os.path.exists(f):
            os.remove(f)
    p = subprocess.run([nupcli] + args + ["-o", out_pdf, "--plan-json", out_plan],
                       capture_output=True, text=True, timeout=180)
    return p


if launcher_note:
    problems.append(launcher_note)

# 格 1：A3 源页 → A4，1:1 必须塞不下（layout-spec §7.1 的 1:1 开关 = --one-to-one）
a3 = os.path.join(samples_dir, "a3-inv.pdf")
if not os.path.isfile(a3):
    problems.append(f"{a3} 不存在（判据 3 的 A3 输入源页没生成）")
else:
    p = run(["--paper", "a4", "--up", "1", "--one-to-one", a3], f"{dir_}/a3-out.pdf", f"{dir_}/a3-out.plan.json")
    err = (p.stderr or "").strip()
    first = err.splitlines()[0] if err else ""
    if p.returncode != 1:
        problems.append(f"A3 源页 1:1：exit {p.returncode}（要 1）。H2「不许自动降到 0.99 凑过」——静默缩放必红。stderr=[{err[:160]}]")
    if not first.startswith("one-to-one-does-not-fit:"):
        problems.append(f"A3 源页 1:1：stderr 首行不是 code one-to-one-does-not-fit，实到 [{first[:120]}]")
    if "1:1" not in err or "放不下" not in err:
        problems.append(f"A3 源页 1:1：stderr 里没有人话（要含「1:1」与「放不下」），实到 [{err[:160]}]")
    if os.path.exists(f"{dir_}/a3-out.pdf") or os.path.exists(f"{dir_}/a3-out.plan.json"):
        problems.append("A3 源页 1:1 失败却留下了产物（out.pdf / plan.json）⇒ 失败路径没挡住产出")
    else:
        evidence.append("失败时没有产物（-o/--plan-json 都没写出文件）")
    evidence.append(f"A3 腿原文：exit {p.returncode}「{first[:120]}」")

# 格 2（brief 字面的对照）：A4 源页 --up 1 必须 rc=0（非 1:1 ⇒ 允许缩放，I3 封顶）
a4 = os.path.join(samples_dir, "inv-01.pdf")
if not os.path.isfile(a4):
    problems.append(f"{a4} 不存在（A4 对照组没有输入）")
else:
    p = run(["--paper", "a4", "--up", "1", a4], f"{dir_}/a4u1-out.pdf", f"{dir_}/a4u1-out.plan.json")
    if p.returncode != 0:
        problems.append(f"A4 源页 --up 1：exit {p.returncode}（要 0）：{(p.stderr or p.stdout).strip()[:160]}")
    else:
        try:
            plan = json.load(open(f"{dir_}/a4u1-out.plan.json", encoding="utf-8"))
            sc = [pl["scale"] for s in plan.get("sheets") or [] for pl in s.get("placements") or []]
            if len(sc) != 1 or not (0.0 < sc[0] <= 1.0):
                problems.append(f"A4 源页 --up 1 的 scale 实到 {sc}（要一条、且 ≤ 1.0）")
            else:
                evidence.append(f"A4 腿 exit 0、scale={sc[0]:.6f}（非 1:1：允许缩放、仍 ≤ 1.0）")
        except Exception as e:
            problems.append(f"A4 腿的 plan.json 读不了（{e}）")

# 格 3（同参数对照）：裁白边后塞得下的 A4 源页，--up 1 --one-to-one 必须 rc=0 且 scale 恰 1.0
fit = os.path.join(samples_dir, "inv-10.pdf")      # 版式 L4 = 170×130mm，裁边后小于 A4 纵版格子 202×289mm
if not os.path.isfile(fit):
    problems.append(f"{fit} 不存在（1:1 塞得下的对照组没有输入）")
else:
    p = run(["--paper", "a4", "--up", "1", "--one-to-one", "--trim", fit],
            f"{dir_}/a4fit-out.pdf", f"{dir_}/a4fit-out.plan.json")
    if p.returncode != 0:
        problems.append(f"裁边后的 A4 源页 1:1：exit {p.returncode}（要 0）⇒ 对照组也红就等于「1:1 永远红」，判据 3 失去意义：{(p.stderr or p.stdout).strip()[:160]}")
    else:
        try:
            plan = json.load(open(f"{dir_}/a4fit-out.plan.json", encoding="utf-8"))
            sc = [pl["scale"] for s in plan.get("sheets") or [] for pl in s.get("placements") or []]
            if len(sc) != 1 or abs(sc[0] - 1.0) > 1e-9:
                problems.append(f"裁边后的 A4 源页 1:1 的 scale 实到 {sc}（1:1 必须恰 1.0）")
            else:
                evidence.append("1:1 塞得下的那条 scale=1.000000 恰 1.0（不是「接近 1」）")
        except Exception as e:
            problems.append(f"对照组 plan.json 读不了（{e}）")

detail = (
    "三格全过：" + "；".join(evidence) +
    "。口径：1:1 模式在现有语义里是 --one-to-one 开关（layout-spec §7.1），brief 字面只写 --up 1 ⇒ "
    "判据把 A3 那格写成 --up 1 --one-to-one（要塞不下必须显式进 1:1），并保留 --up 1 那条对照 + 加一条同参数对照 "
    "（裁边后塞得下的 A4 源页）证明红不是因为「1:1 永远红」"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
)
print(json.dumps({"name": "one_to_one_warning", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "one_to_one_warning" "S4-P3 §3 1:1 告警腿"

  # ---- 4) jpeg_dct_passthrough（brief §6 #4 / B5 / H3）：JPEG 原始字节直嵌，不重编码
  python3 - "$nupcli_bin" "$samples_dir" "$dir/img-jpeg.pdf" "$dir/img-jpeg.plan.json" "$launcher_note" <<'PY' >> "$checks_file"
import glob, json, os, re, struct, subprocess, sys

nupcli, samples_dir, out_pdf, out_plan, launcher_note = sys.argv[1:6]
RECT_TOL = 0.01          # cm 是 float32 打印出来的 ⇒ 落位矩形与 plan.rect 的允许偏差（pt）
problems, evidence = [], []

if launcher_note:
    problems.append(launcher_note)


def jpeg_dims(b):
    i = 2
    while i < len(b) - 1:
        if b[i] != 0xFF:
            i += 1
            continue
        m = b[i + 1]
        if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
            h, w = struct.unpack(">HH", b[i + 5:i + 9])
            return w, h
        i += 2 + struct.unpack(">H", b[i + 2:i + 4])[0]
    return None


try:
    from pypdf import PdfReader
except Exception as e:
    PdfReader = None
    problems.append(f"pypdf 读不了（{e}）⇒ 产物里的图像 XObject 无法检查")

sources = {}
for path in sorted(glob.glob(os.path.join(samples_dir, "inv-*.jpg"))):
    raw = open(path, "rb").read()
    sources[os.path.basename(path)] = (raw, jpeg_dims(raw))
if len(sources) != 4:
    problems.append(f"图片样本 {len(sources)} 张（要 4）")

if not problems:
    for f in (out_pdf, out_plan):
        if os.path.exists(f):
            os.remove(f)
    p = subprocess.run([nupcli, "--up", "4", "--paper", "a4", "-o", out_pdf, "--plan-json", out_plan]
                       + [os.path.join(samples_dir, n) for n in sorted(sources)],
                       capture_output=True, text=True, timeout=300)
    if p.returncode != 0:
        problems.append(f"图片任务的 nupcli 退出码 {p.returncode}：{(p.stderr or p.stdout).strip()[:200]}")
    elif not os.path.isfile(out_pdf):
        problems.append(f"nupcli 退出 0 但 {out_pdf} 不在")
    elif PdfReader is not None:
        try:
            plan = json.load(open(out_plan, encoding="utf-8"))
        except Exception as e:
            plan = None
            problems.append(f"{out_plan} 读不了（{e}）")
        reader = PdfReader(out_pdf)
        if plan is not None and not problems:
            sheets = plan.get("sheets") or []
            if len(reader.pages) != len(sheets):
                problems.append(f"产物 {len(reader.pages)} 页 ≠ plan 的 {len(sheets)} 版")
            total_images = 0
            for si, sheet in enumerate(sheets):
                page = reader.pages[si]
                data = page.get_contents().get_data().decode("latin-1", "ignore")
                ops = re.findall(r"q\s+([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) cm\s+/([A-Za-z0-9]+) Do\s+Q", data)
                placements = sheet.get("placements") or []
                if len(ops) != len(placements):
                    problems.append(f"版 {si + 1}：内容流里的 cm/Do 对数 {len(ops)} ≠ placements {len(placements)}")
                xobjs = page["/Resources"].get("/XObject") or {}
                for (a, b, c, d, e, f, res), pl in zip(ops, placements):
                    label = str(pl.get("srcLabel", "")).split(" ")[0]
                    if label not in sources:
                        continue          # 这一格的输入不是 JPEG（本判据只管图片任务，不判 PDF 腿）
                    a, b, c, d, e, f = [float(x) for x in (a, b, c, d, e, f)]
                    obj = xobjs["/" + res].get_object()
                    subtype = obj.get("/Subtype")
                    filt = obj.get("/Filter")
                    raw = obj._data
                    src_raw, src_dims = sources[label]
                    dims = jpeg_dims(raw)
                    if subtype != "/Image":
                        problems.append(f"{label}：画进版面的对象 /Subtype={subtype}（图片直嵌要的是 /Image，不是包一层 Form）")
                    if filt != "/DCTDecode":
                        problems.append(f"{label}：/Filter={filt}（要 /DCTDecode）")
                    if raw != src_raw:
                        ratio = len(raw) / len(src_raw) if src_raw else 0.0
                        problems.append(f"{label}：内层流与源 JPEG 不是逐字节相等（{len(raw)} B vs {len(src_raw)} B，ratio {ratio:.4f}）⇒ 重编码了")
                    if dims is None or dims != src_dims:
                        problems.append(f"{label}：流里解出的像素尺寸 {dims} ≠ 源 {src_dims}")
                    wh = (obj.get("/Width"), obj.get("/Height"))
                    if wh != src_dims:
                        problems.append(f"{label}：/Width /Height = {wh[0]}/{wh[1]} ≠ 源 {src_dims[0]}/{src_dims[1]}")
                    corners = [(a * x + c * y + e, b * x + d * y + f) for x, y in ((0, 0), (1, 0), (0, 1), (1, 1))]
                    xs = [q[0] for q in corners]
                    ys = [q[1] for q in corners]
                    got = (min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))
                    r = pl.get("rect") or {}
                    dev = max(abs(got[0] - r.get("x", 0)), abs(got[1] - r.get("y", 0)),
                             abs(got[2] - r.get("w", 0)), abs(got[3] - r.get("h", 0)))
                    if dev > RECT_TOL:
                        problems.append(f"{label}：cm 推落位 {got[2]:.2f}×{got[3]:.2f}pt @({got[0]:.2f},{got[1]:.2f}) 与 plan.rect 偏差 {dev:.4f}pt > {RECT_TOL}（图像 XObject 的内容空间是单位正方形，必须在 ctm 前接 scale(W,H)）")
                    total_images += 1
                    evidence.append(f"{label} {src_dims[0]}×{src_dims[1]}px /DCTDecode {len(raw)} B == 源 {len(src_raw)} B（ratio {len(raw) / len(src_raw):.4f}）偏差 {dev:.5f}pt")
            if total_images != len(sources):
                problems.append(f"产物里检查到的图像 XObject {total_images} 个 ≠ 输入图片 {len(sources)} 张")
            pdf_bytes = os.path.getsize(out_pdf)
            src_bytes = sum(len(v[0]) for v in sources.values())
            if pdf_bytes < src_bytes:
                problems.append(f"产物 {pdf_bytes} B < 源字节合计 {src_bytes} B（直嵌不可能比源更小）")
            evidence.append(f"产物 {pdf_bytes} B / 源字节合计 {src_bytes} B（四张 JPEG 全部原样在场）")

if not problems and not evidence:
    problems.append("图片腿没有任何证据（nupcli 没跑成 / 产物没读到）")
detail = (
    f"{len([e for e in evidence if '/DCTDecode' in e])} 张 JPEG 直嵌逐格通过：" + "；".join(evidence) +
    "。口径：「不重编码」按最硬的读法判 = **内层流与源文件逐字节相等**（brief 给的 ±5% 同时报出来）；"
    "另外断言 /Subtype=/Image（没有被包成 Form）、/Width /Height 与 SOF 解出的像素尺寸一致、"
    f"cm 推出的落位与 plan.rect 偏差 ≤ {RECT_TOL}pt（cm 是 float32 写进内容流的）"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
)
print(json.dumps({"name": "jpeg_dct_passthrough", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "jpeg_dct_passthrough" "S4-P3 §4 JPEG 直嵌腿"

  # ---- 5) invoice_preset（brief §6 #5 / B6 / H4）：模板 = 参数预设；显式参数永远赢，且覆盖关系要看得见
  python3 - "$nupcli_bin" "$samples_dir" "$dir/preset.resolved.json" "$dir/preset-explicit.resolved.json" "$dir/preset-position.resolved.json" "$launcher_note" <<'PY' >> "$checks_file"
import json, os, subprocess, sys

nupcli, samples_dir, res_preset, res_explicit, res_position, launcher_note = sys.argv[1:7]
# brief §6 #5 的四字段（order 写的是 fwd）→ :cli/:core 的词表（across|down）。映射只在这里，不给 CLI 加别名。
ORDER_MAP = {"fwd": "across"}
EXPECTED = {"up": 4, "paper": "a4", "trim": True, "order": "fwd"}
EXPLICIT_ARGS = ["--up", "2", "--paper", "a5", "--order", "down", "--no-trim"]
EXPECTED_EXPLICIT = {"up": 2, "paper": "a5", "trim": False, "order": "down"}
problems, evidence = [], []

if launcher_note:
    problems.append(launcher_note)

src = os.path.join(samples_dir, "inv-01.pdf")
if not os.path.isfile(src):
    problems.append(f"{src} 不存在（模板腿没有输入）")


def run(args, resolved_out):
    if os.path.exists(resolved_out):
        os.remove(resolved_out)
    p = subprocess.run([nupcli] + args + ["--resolved-json", resolved_out, src], capture_output=True, text=True, timeout=180)
    try:
        params = json.load(open(resolved_out, encoding="utf-8"))
    except Exception as e:
        params = None
        problems.append(f"{resolved_out} 读不了（{e}）")
    return p, params


if not problems:
    p, params = run(["--preset", "invoice"], res_preset)
    if p.returncode != 0:
        problems.append(f"--preset invoice 退出码 {p.returncode}：{(p.stderr or p.stdout).strip()[:200]}")
    want = dict(EXPECTED)
    want["order"] = ORDER_MAP.get(want["order"], want["order"])       # fwd ↔ across：映射写在 detail 里
    if params is not None and params != want:
        problems.append(f"--preset invoice 的 resolved-json 实到 {params}，要 {want}（brief 写 order=fwd，:cli 词表 = across）")
    elif params is not None:
        evidence.append(f"resolved-json == {params}（brief 的 order=fwd ↔ :cli 的 across，映射在本条）")
    if "preset invoice" not in (p.stderr or ""):
        problems.append(f"stderr 里没有模板套用那一行，实到 [{(p.stderr or '').strip()[:160]}]")

    p2, params2 = run(["--preset", "invoice"] + EXPLICIT_ARGS, res_explicit)
    if p2.returncode != 0:
        problems.append(f"冲突格（--preset invoice + 显式 {EXPLICIT_ARGS}）退出码 {p2.returncode}：{(p2.stderr or p2.stdout).strip()[:200]}")
    if params2 is not None and params2 != EXPECTED_EXPLICIT:
        problems.append(f"冲突格的 resolved-json 实到 {params2}，要 {EXPECTED_EXPLICIT}（H4：显式优先，四个字段都得能被显式盖掉）")
    elif params2 is not None:
        evidence.append(f"冲突格 resolved-json == {params2}（显式 --up 2 --paper a5 --order down --no-trim 全赢）")
    err2 = (p2.stderr or "").strip()
    if "显式参数优先" not in err2:
        problems.append(f"冲突格的 stderr 没有「显式参数优先」那一行，实到 [{err2[:200]}]")
    else:
        evidence.append(f"冲突格 stderr 原文「{err2.splitlines()[0][:160] if err2 else ''}」")

    # 位置格：显式参数写在 `--preset` **前面**也必须赢。这条专门防「拿默认值与模板值比较」那种错写法：
    # 记的必须是「这个 flag 有没有被写出来」（`CliOptions.explicitFlags`），不是「值长什么样」。
    # （`up/paper/order` 的 CLI 默认值与模板值相同 ⇒ 只有 trim（默认 false vs 模板 true）能被单独区分；
    #  模板格里实到 trim:true 就是「默认值没把模板顶回去」的证据。）
    p3, params3 = run(["--up", "2", "--preset", "invoice"], res_position)
    want3 = {"up": 2, "paper": "a4", "trim": True, "order": "across"}
    if p3.returncode != 0:
        problems.append(f"位置格（--up 2 写在 --preset 前面）退出码 {p3.returncode}：{(p3.stderr or p3.stdout).strip()[:200]}")
    if params3 is not None and params3 != want3:
        problems.append(f"位置格的 resolved-json 实到 {params3}，要 {want3}（显式写在模板前面也算显式）")
    elif params3 is not None:
        evidence.append(f"位置格 resolved-json == {params3}（`--up 2` 写在 `--preset invoice` 前面：只有 trim 能从默认值里看出模板生效了）")

detail = (
    "模板格、冲突格、位置格三格都过：" + "；".join(evidence) +
    "。口径：`--preset` 只是参数预设（H4，不含几何），四字段读的是 `nupcli --resolved-json` 写出的那份文件（解析后的实际值）——"
    "不是 plan.json（那份字节被 S2-P1c 判据 paper_log 与真打记录绑死，加顶层键会把三条真打记录全部打成红）；"
    "`order=fwd` 与 `:cli` 的 `across` 是本分支的词表映射（映射表 " + json.dumps(ORDER_MAP, ensure_ascii=False) +
    "），不给 `--order` 加别名（闭集是 :core 的契约）"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
)
print(json.dumps({"name": "invoice_preset", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "invoice_preset" "S4-P3 §5 模板腿"

  # ---- 6) gate_contract（brief §6 #6）：EXPECTED_S4P3 恰 5 名且与发射集合相等；skipped 在本分支算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S4P3 = {
    "s3p2b_gate", "mixed_inputs_plan", "one_to_one_warning", "jpeg_dct_passthrough", "invoice_preset",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S4P3) - set(names))
extra = sorted(set(names) - set(EXPECTED_S4P3))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S4P3)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S4P3)} + 1（gate_contract 自己）= {len(names) + 1} 条（brief §6 抬头的「5 名 + gate_contract = 6 条发射」）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（零调用 add_skipped，"
              "brief §6 抬头：设备/工具不在 = 红）。口径：这六条守的是「12 页 → 3 版 + 顺序 + 字号 + 1:1 不静默缩放 + JPEG 逐字节直嵌 + 模板解析」，"
              "纸面对不对由用户目视（brief §8 #6）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S4P3)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S4P3) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S4-P3 §6 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi
# ================================================================ S5-P4 分支（docs/briefs/S5-P4.md §6）
# 8 名判据 + gate_contract（名字进 EXPECTED_S5P4）= 9 条发射（brief §6 + §2b 于 2026-12-06 加了裁白边两条）：
#   1 s4p3_gate  2 device_image_passthrough  3 device_mixed_parity  4 device_preset_button  5 photo_dpi_hint
#   6 device_image_other_formats  7 device_trim_no_content_cut  8 device_trim_gain  + gate_contract（第 9 条发射）
# **零调用 add_skipped**（brief §6 抬头：设备不在 = 红）；每条判据后跟 guard_segment（§9.t：判据蒸发必须可见）。
# 顺序不是随意的：判据 2–8 全部依赖本分支自己现跑的 prep（样本、APK、launcher、装机 + 新鲜度）。
# prep 没成就把 prep_note 交给判据 2–8 ⇒ 它们记红而不是 skipped（与 S3-P2a 的 installs_ok 闸门同一条口径）。
# 新鲜度只比**设备自己的时钟**（0b/0c）：lastUpdateTime（设备）>= 本轮构建完成那一瞬的设备自报 epoch；
# 不拿本机 mtime 与设备时钟比（两台机器实测差 10–20 s，注入格 e 第一轮就是被这个差撞红的）。
#
# 口径（本分支写死，不放宽任何一项）：
#  · 判据 1 的子 gate = `tools/verify.sh S4-P3`：brief §6 #1 要「6 条全绿、S4 无允许红」。
#    注意 S4-P3 分支自己**没有** paper_log 这一条（它的 5 名是 s3p2b_gate/mixed_inputs_plan/one_to_one_warning/
#    jpeg_dct_passthrough/invoice_preset），唯一那条红是**子 gate S3-P2b 的** paper_log（S3 历史 6>5）⇒
#    brief 括号里的「paper_log 在 S4 是 3≤5」由本条**读台账求和**补出来（写进 detail，不新造判据名）。
#    设备腿间歇红是 S3-P2b 的已知现象 ⇒ 与 S4-P3 对它自己子 gate 的做法一致：允许**一次重试**，两次原文都落盘。
#  · 判据 4 读的是设备侧 `S3a/resolved.json`（解析后的实际值），**不是 plan.json**：那份字节被 S2-P1c 判据
#    paper_log 的真打记录绑死（implementation-plan §3 行 322 写死了这条；S4-P3 的 `--resolved-json` 是先例）
#    ⇒ 往 plan.json 加顶层键会把三条历史真打记录全部打成红。四个字段的内容与 brief 逐字一致。
#    设备侧 `invoice` 的 trim = **true**（与桌面同一语义：设备侧 trim 自 2026-12-06 §2b 可用；
#    显式 `--es trim false` 仍能压回模板，证明不是硬写）。
#  · 判据 2 的「不重编码」取最硬的读法：内层流与源 JPEG **逐字节相等**；另核 `/Subtype=/Image`、
#    `/Width /Height` == SOF、**产物里任何 XObject 都没有 `/Matrix`**（form 侧由 normalizeForm 保证，
#    图片侧走 `cm … Do` ⇒ 判据不能写成「整份 PDF 没有 cm」，那是假红）。落位矩形与 plan.rect 的允许偏差
#    沿用 S4-P3 的 RECT_TOL=0.01pt（cm 是 float32 写进内容流的）。
#  · 判据 3 的桌面参照必须**本轮现建**：prep 里的 `:cli:installDist` + launcher 新鲜度闸门（S2-P1b 的 F1 口径），
#    不引用 S4-P3 的旧产物字节。参数两侧逐字相同（--up 4 --paper a4 --order across --margin 4，**不带 --trim**：
#    设备侧不裁白边，D3-A/H4）。
#  · 判据 2 只管 JPEG 那条字节腿（判据 6 管其它格式），且**不比图片 srcLabel 的顺序**：顺序是判据 3 的契约。
#    为什么写在这一行：注入格 b（混排顺序反转）的期望红集合按 brief §6.1 是单名 {device_mixed_parity}，
#    判据 2 若也断言顺序就会连带红 ⇒ 捕手不干净。判据 2 比的是「集合 + 字节 + 尺寸 + 无 /Matrix」。
#  · 判据 6（2026-12-06 宿主更正后的新口径）：PNG 不许被拒绝，走 BitmapFactory + LosslessFactory 的 `/FlateDecode`；
#    「无损」按**像素**读，不按字节：从产物里抠出那条图像流（zlib 解压 + 必要时按 /DecodeParms 的 /Predictor 15
#    重建行），与**同一张源 PNG 自己解出的 RGB 样本**逐字节比。两边都在本机算（纯 stdlib zlib，不引 PIL/numpy），
#    参照解法在写判据的这一步用 ffmpeg 的 rawvideo 输出对过（tmp/S5-P4/png/，报告 §2）。HEIC 那一格 brief 写「可选」：
#    本机没有造 HEIC 的工具 ⇒ 不做，在报告 §6 登记为债；顺手加了一格无损 WebP（A1 点名的格式）。
#  · 判据 5 从 logcat 取原文（brief §6 #5 允许 uiautomator 或 logcat；选 logcat 的理由 = S3-P2b D10 撤回过
#    「依赖屏幕亮着/前台」那条路）。每轮广播前 `logcat -c`，读到的行只能来自本轮（S3-P2a 的 F2 口径）。
#    期望值来自**本轮 pull 回来的 plan.json**：dpi = round(72/scale)，且只对图片格出提示（PDF 格必须零条）。
#  · 设备串：每台机同时以 IP:端口 与 mDNS 两个 transport 出现（实测 `adb devices -l` 两条）⇒
#    本分支每条 adb 都带 `-s "$device"`，否则撞 "more than one device/emulator"。S3A_DEVICE 可覆盖（brief §0）。
#  · 装机后必须先 `am start` 一次：`adb install -r` 把应用打回 stopped 状态，此时广播 enqueued 但进程不起
#    （实测 2026-12-04：连发三次广播零 NetworkPrint 行、零产物；`am start -n …/.MainActivity` 之后立刻出全）。
#    这条是 prep，不是判据（判据 2–5 只在自己的轮次绑不上产物时记红）。
if [ "$sprint" = "S5-P4" ]; then
  ENGINE_TIMEOUT=${ENGINE_TIMEOUT:-2400}      # 判据 1 的子 gate = 一整轮 S4-P3（里面还有 S3-P2b → S3-P2a → S2-P1c）
  GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-900}
  dir=tmp/S5-P4
  mkdir -p "$dir" "$dir/render"
  nupcli_bin=cli/build/install/nupcli/bin/nupcli
  apk=app/build/outputs/apk/debug/app-debug.apk
  pkg=com.networkprint.app
  device=${S3A_DEVICE:-127.0.0.1:1}           # 真值在 tools/env.local.sh；brief §0：端口会变，S3A_DEVICE 覆盖
  samples_dir=tmp/S4-P3/samples               # 样本唯一来源 = tools/samples/build.sh 的落点（S5 不另开一份）
  s4p3_log1=tmp/S5-P4.s4p3.gate.out
  s4p3_log2=tmp/S5-P4.s4p3.gate2.out
  gradle_log=tmp/S5-P4.gradle.log
  samples_log=tmp/S5-P4.samples.out
  dev_in=/sdcard/Android/data/$pkg/files/in   # 已存在的目录（S3-P2a 起就在）⇒ 不现造子目录
  dev_out=/sdcard/Android/data/$pkg/files/S3a
  parity=$dir/parity.tsv                      # 判据 3 写、报告 §2 读（差异表单一来源）
  hint_tsv=$dir/dpi-hints.tsv                 # 判据 5 写、报告 §2 读（逐格 dpi）
  installed_apk=$dir/installed-base.apk
  build_done_dev_epoch=""                     # 本轮构建完成那一瞬的**设备时钟**（新鲜度只比设备自己时钟，见 0b/0c）
  prep_note=""                                # 非空 ⇒ 判据 2–5 直接记红（不 skipped）
  fresh_note=""                               # 装机新鲜度原文，写进判据 2–5 的绿 detail（同一件事只许一个说法）
  RECT_TOL=0.01                               # 与 S4-P3 同一条：cm 是 float32 写进内容流的
  DPI_TOL_HALF=0.5                            # 判据 5：整数 dpi 与 round(72/scale) 之间允许的取整差

  # ---- 0a) 样本（prep，不是判据）：判据 2/3/5 的输入只有 tools/samples/build.sh 这一个来源
  timeout 600 tools/samples/build.sh > "$samples_log" 2>&1
  samples_rc=$?
  if [ "$samples_rc" -ne 0 ]; then
    prep_note="$prep_note tools/samples/build.sh 退出码 $samples_rc（日志 $samples_log）⇒ 本轮没有 12 张发票样本；"
  fi

  # ---- 0b) 本轮 APK + 本轮 launcher（一次 gradle 调用产两份，都要求「真执行」的那一行）
  if ! command -v java > /dev/null 2>&1 || [ ! -x ./gradlew ] || ! command -v timeout > /dev/null 2>&1; then
    prep_note="$prep_note 缺 java / ./gradlew / timeout：本轮构建不出 APK 与 nupcli（本分支不记 skipped）；"
  else
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain --rerun-tasks :app:assembleDebug :cli:installDist > "$gradle_log" 2>&1
    gradle_rc=$?
    # 新鲜度必须用**同一把尺**：APK 的 mtime 是本机时钟、dumpsys 的 lastUpdateTime 是设备时钟，
    # 两台机器实测差 10–20 s（注入格 e 那一轮就是被这个差撞红的：装机比构建晚十几秒，
    # 但设备时钟上的 lastUpdateTime 比本机 mtime 早 1 s）。⇒ 在构建完成那一瞬读设备自己的时钟，
    # 装机之后只比设备时钟上的两个 epoch（不是放宽：装机必须发生在构建之后，这一点照旧）。
    if command -v adb > /dev/null 2>&1; then
      build_done_dev_epoch=$(timeout 60 adb -s "$device" shell date +%s 2>/dev/null | tr -d '\r\n ')
    fi
    app_line=$(grep -E '^> Task :app:assembleDebug( |$)' "$gradle_log" 2>/dev/null | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    cli_line=$(grep -E '^> Task :cli:installDist( |$)' "$gradle_log" 2>/dev/null | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' | head -1)
    if [ "$gradle_rc" -ne 0 ]; then
      prep_note="$prep_note ./gradlew --rerun-tasks :app:assembleDebug :cli:installDist 退出码 $gradle_rc（日志尾：$(tail -c 200 "$gradle_log" | tr '\n' ' ')）；"
    elif [ -z "$app_line" ]; then
      prep_note="$prep_note :app:assembleDebug 退出 0 但没有真执行行（UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED 都不算，§9.y）：设备侧跑的还是旧 APK；"
    elif [ ! -f "$apk" ]; then
      prep_note="$prep_note 没有 $apk（task 行 [$app_line]）；"
    elif [ -z "$cli_line" ]; then
      prep_note="$prep_note :cli:installDist 没有真执行行 ⇒ 判据 3 的桌面参照无从建立；"
    elif [ ! -x "$nupcli_bin" ]; then
      prep_note="$prep_note $nupcli_bin 不存在或不可执行；"
    else
      newest_kt_epoch=$(find core/src/main cli/src/main pdfbox/src/main -name '*.kt' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | awk '{printf "%d", $1}')
      launcher_epoch=$(stat -c %Y "$nupcli_bin" 2>/dev/null || echo 0)
      if [ "${launcher_epoch:-0}" -lt "${newest_kt_epoch:-0}" ]; then
        prep_note="$prep_note launcher 比源码旧：$nupcli_bin mtime=$(date -d "@${launcher_epoch:-0}" '+%F %T') < 最新 .kt mtime=$(date -d "@${newest_kt_epoch:-0}" '+%F %T') ⇒ 判据 3 跑在旧 launcher 上，不算证据；"
      fi
    fi
  fi

  # ---- 0c) 设备在线 + 装机 + 两条新鲜度 + am start（解除 stopped；判据 2–5 的前提）
  if ! command -v adb > /dev/null 2>&1; then
    prep_note="$prep_note 没有 adb（brief §0 的可跑清单里有）：设备腿全部无从判定 ⇒ 记红不 skipped；"
  elif [ -z "$prep_note" ]; then
    timeout 60 adb devices -l > "$dir/adb-devices.txt" 2>&1
    state=$(awk -v d="$device" '$1==d {print $2}' "$dir/adb-devices.txt" 2>/dev/null | head -1)
    reconnect=""
    if [ "$state" != "device" ]; then
      timeout 60 adb disconnect "$device" > /dev/null 2>&1
      reconnect=$(timeout 60 adb connect "$device" 2>&1 | tr '\n' ' ')
      timeout 60 adb devices -l > "$dir/adb-devices.txt" 2>&1
      state=$(awk -v d="$device" '$1==d {print $2}' "$dir/adb-devices.txt" 2>/dev/null | head -1)
    fi
    model=$(timeout 60 adb -s "$device" shell getprop ro.product.model 2>/dev/null | tr -d '\r\n')
    sdk=$(timeout 60 adb -s "$device" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n')
    if [ "$state" != "device" ] || [ "$model" != "AGT-AN00" ] || [ "$sdk" != "35" ]; then
      prep_note="$prep_note 设备不对：state=$model/$sdk（期望 AGT-AN00 / sdk 35），adb devices 原文 [$(tr '\n' ' ' < "$dir/adb-devices.txt")] 重连 [$reconnect]；"
    else
      timeout 300 adb -s "$device" install -r "$apk" > "$dir/install.txt" 2>&1
      install_rc=$?
      apk_sha=$(sha256sum "$apk" 2>/dev/null | awk '{print $1}')
      apk_epoch=$(date -r "$apk" +%s 2>/dev/null)
      dev_now_epoch=$(timeout 60 adb -s "$device" shell date +%s 2>/dev/null | tr -d '\r\n ')
      host_epoch=$(date +%s)
      installed_path=$(timeout 60 adb -s "$device" shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1)
      installed_sha=$(timeout 120 adb -s "$device" shell sha256sum "$installed_path" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
      if ! printf '%s' "$installed_sha" | grep -qE '^[0-9a-f]{64}$'; then
        installed_sha=""
        timeout 180 adb -s "$device" pull "$installed_path" "$installed_apk" > "$dir/pull-installed.txt" 2>&1
        if [ $? -eq 0 ] && [ -s "$installed_apk" ]; then
          installed_sha=$(sha256sum "$installed_apk" 2>/dev/null | awk '{print $1}')
        fi
      fi
      last_update=$(timeout 60 adb -s "$device" shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -oE 'lastUpdateTime=[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' | head -1 | sed 's/^lastUpdateTime=//')
      last_update_epoch=$(timeout 60 adb -s "$device" shell "date -d '${last_update}' +%s" 2>/dev/null | tr -d '\r\n ')
      fresh=""
      if [ "$install_rc" -ne 0 ]; then
        fresh="adb install -r 退出码 $install_rc（$(tr '\n' ' ' < "$dir/install.txt" | tail -c 200)）；"
      elif [ -z "$apk_sha" ] || [ -z "$installed_sha" ]; then
        fresh="读不出设备上已装 APK 的 sha256（pm path [$installed_path]）⇒ 无法证明装的是本轮 APK；"
      elif [ "$installed_sha" != "$apk_sha" ]; then
        fresh="设备上那份 ≠ 本轮构建：设备 $installed_sha vs 本机 $apk_sha（$apk）；"
      elif [ -z "$last_update_epoch" ] || [ -z "${build_done_dev_epoch:-}" ]; then
        fresh="新鲜度第二条无从判定：dumpsys 的 lastUpdateTime [$last_update]（epoch $last_update_epoch）或构建完成时设备自报时钟 [$build_done_dev_epoch] 读不出来；"
      elif [ "$last_update_epoch" -lt "$build_done_dev_epoch" ]; then
        fresh="装机不是「本轮构建之后」的事件（设备时钟）：lastUpdateTime [$last_update]（epoch $last_update_epoch）< 本轮构建完成时设备自报 epoch $build_done_dev_epoch ⇒ 设备上跑的是旧构建。两台机器的时钟差 $((${dev_now_epoch:-0} - ${host_epoch:-0}))s（本机 APK mtime epoch $apk_epoch 不拿来与设备时钟直接比）；"
      fi
      if [ -n "$fresh" ]; then
        prep_note="$prep_note 装机/新鲜度没成立：$fresh"
      else
        fresh_note="已装 APK sha256 $installed_sha == 本机 $apk_sha；lastUpdateTime [$last_update]（设备 epoch $last_update_epoch）>= 本轮构建完成时设备自报 epoch $build_done_dev_epoch（同一把尺 = 设备时钟；本轮 APK 本机 mtime epoch $apk_epoch、设备−本机时钟差 $((${dev_now_epoch:-0} - ${host_epoch:-0}))s）"
        # stopped 状态解除：install -r 之后广播不会起进程（本分支抬头那条实测），必须先 am start
        start_line=$(timeout 60 adb -s "$device" shell am start -n "$pkg/.MainActivity" 2>&1 | tr '\n' ' ' | tr -s ' ')
        sleep 3
        if ! printf '%s' "$start_line" | grep -q "Starting:"; then
          prep_note="$prep_note am start 没回 Starting:（原文 [$start_line]）⇒ 广播到不了 stopped 的应用；"
        fi
      fi
    fi
  fi

  # 一轮设备腿：删干净 → 清 logcat → 挂读者 → 广播 → 轮询产物 → pull。
  # 调用前可设 WANT_RC（期望的广播 result，默认 0）与 WANT_FILES（1 = 期望有产物，0 = 期望没有）。
  # 输出变量：round_rc / round_result / round_files / round_logcat / round_note（本轮原文全部落 $dir/）
  run_round() { # $1=tag，其余 = am broadcast 的 extra 参数
    local tag=$1; shift
    local want=${WANT_RC:-0}
    local want_files=${WANT_FILES:-1}
    round_rc=1; round_result=""; round_files="none"; round_note=""
    round_logcat="$dir/logcat.$tag.txt"
    timeout 60 adb -s "$device" shell rm -f "$dev_out/plan.json" "$dev_out/out.pdf" "$dev_out/resolved.json" > "$dir/rm.$tag.txt" 2>&1
    local rrc=$?
    [ "$rrc" -ne 0 ] && round_note="$round_note rm rc=$rrc;"
    if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" > /dev/null 2>&1; then
      round_note="$round_note 广播前产物还在（rm 没删干净）;"
    fi
    timeout 60 adb -s "$device" shell logcat -c > /dev/null 2>&1
    local crc=$?
    [ "$crc" -ne 0 ] && round_note="$round_note logcat -c rc=$crc;"
    : > "$round_logcat"
    timeout 180 adb -s "$device" logcat -s NetworkPrint > "$round_logcat" 2>&1 &
    local pid=$!
    sleep 2
    timeout 120 adb -s "$device" shell run-as "$pkg" am broadcast --user 0 -a com.networkprint.app.DEBUG_SELFTEST -n "$pkg/.SelfTestReceiver" "$@" > "$dir/broadcast.$tag.txt" 2>&1
    round_rc=$?
    round_result=$(grep -oE 'Broadcast completed: result=[0-9-]+' "$dir/broadcast.$tag.txt" 2>/dev/null | tail -1)
    if [ "$round_result" != "Broadcast completed: result=$want" ]; then
      round_note="$round_note 广播没回 result=$want（原文 [${round_result:-无 Broadcast completed 行}]，adb rc=$round_rc);"
    fi
    local i
    if [ "$want_files" = "1" ]; then
      for i in $(seq 1 20); do
        if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" > /dev/null 2>&1; then
          timeout 120 adb -s "$device" pull "$dev_out/plan.json" "$dir/plan.$tag.json" > /dev/null 2>&1
          local prc1=$?
          timeout 120 adb -s "$device" pull "$dev_out/out.pdf" "$dir/out.$tag.pdf" > /dev/null 2>&1
          local prc2=$?
          timeout 120 adb -s "$device" pull "$dev_out/resolved.json" "$dir/resolved.$tag.json" > /dev/null 2>&1
          local prc3=$?
          if [ "$prc1" -eq 0 ] && [ "$prc2" -eq 0 ] && [ -s "$dir/plan.$tag.json" ] && [ -s "$dir/out.$tag.pdf" ]; then
            round_files="pulled（pull rc plan=$prc1 out=$prc2 resolved=$prc3）"
            break
          fi
        fi
        sleep 3
      done
      [ "$round_files" = "none" ] && round_note="$round_note 广播后 60 s 内 $dev_out/{plan.json,out.pdf} 没同时出现或没拉到非空文件;"
    else
      if timeout 60 adb -s "$device" shell ls "$dev_out/plan.json" "$dev_out/out.pdf" > /dev/null 2>&1; then
        round_note="$round_note 这一格期望**没有**产物（失败路径要挡住产出）但设备上还在;"
      else
        round_files="none（预期：失败不产出）"
      fi
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    round_note="$round_note 设备自报 [$(grep -m1 -E 'selftest rc=' "$round_logcat" 2>/dev/null | tr -d '\r')]（logcat 缓冲区已清空 ⇒ 只能来自这次广播）"
  }

  # ---- 1) s4p3_gate（brief §6 #1）：子进程 tools/verify.sh S4-P3 必须 6 条发射全绿
  eval_s4p3() { # stdout 一行：COMPLIANT … / BROKEN …
    python3 - "$1" <<'PY'
import json, re, sys

EXPECTED_SUB = {"s3p2b_gate", "mixed_inputs_plan", "one_to_one_warning", "jpeg_dct_passthrough", "invoice_preset", "gate_contract"}
try:
    doc = json.loads([l for l in open(sys.argv[1], encoding="utf-8") if l.strip()][-1])
except Exception as e:
    print(f"BROKEN 末行不是 JSON（{e}）")
    raise SystemExit
checks = doc.get("checks") or []
names = [str(c.get("name")) for c in checks]
red = sorted({str(c.get("name")) for c in checks if not c.get("ok")})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
dupes = sorted({n for n in names if names.count(n) > 1})
problems = []
if len(names) != 6:
    problems.append(f"发射 {len(names)} 条 ≠ 6（5 名 + gate_contract）")
missing = sorted(EXPECTED_SUB - set(names))
extra = sorted(set(names) - EXPECTED_SUB)
if missing:
    problems.append("缺名 " + ",".join(missing))
if extra:
    problems.append("多名 " + ",".join(extra))
if dupes:
    problems.append("重复名 " + ",".join(dupes))
if skipped:
    problems.append("子 gate 里出现 skipped " + ",".join(skipped))
if red:
    problems.append("S4-P3 不许任何允许红（它的 paper_log 不在自己的 5 名里），实到红 " + ",".join(red))
# brief §6 #1 括号里的「paper_log 在 S4 是 3≤5」：S4-P3 自己没有这条判据 ⇒ 这里读台账补出来
rows, total = 0, 0
for line in open("docs/paper-budget.md", encoding="utf-8"):
    if line.lstrip().startswith("|") and "S4-P3" in line:
        cols = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cols) < 6:
            continue          # 只数**台账**行（日期|job|内容|张数|谁发起|结论）；「阶段构成」那张表不算真打记录
        m = re.search(r"\d+", cols[3])
        if m:
            rows += 1
            total += int(m.group())
if rows == 0:
    problems.append("docs/paper-budget.md 的台账里没有含「S4-P3」的行 ⇒ S4 的纸账无从核对")
elif total > 5:
    problems.append(f"S4-P3 台账合计 {total} 张 > 5（S4 额度，brief §6 #1 的括号）")
if problems:
    print("RED：" + "；".join(problems) + f"（红集合 {red}、skipped {skipped}、passed={doc.get('passed')}）")
else:
    print(f"COMPLIANT：{len(names)}/{len(names)} 绿（红 0、skipped 0）；S4 台账 {rows} 行合计 {total} 张 ≤ 5")
PY
  }
  timeout "$ENGINE_TIMEOUT" tools/verify.sh S4-P3 > "$s4p3_log1" 2> "$s4p3_log1.err"
  s4p3_rc1=$?
  verdict1=$(eval_s4p3 "$s4p3_log1")
  verdict2=""; s4p3_rc2=""
  case "$verdict1" in
    COMPLIANT*) : ;;
    *)
      timeout "$ENGINE_TIMEOUT" tools/verify.sh S4-P3 > "$s4p3_log2" 2> "$s4p3_log2.err"
      s4p3_rc2=$?
      verdict2=$(eval_s4p3 "$s4p3_log2")
      ;;
  esac
  python3 - "$verdict1" "$s4p3_rc1" "$s4p3_log1" "$verdict2" "$s4p3_rc2" "$s4p3_log2" <<'PY' >> "$checks_file"
import json, sys

v1, rc1, log1, v2, rc2, log2 = sys.argv[1:7]
runs = [(v1, rc1, log1)] + ([(v2, rc2, log2)] if v2 else [])
ok = any(str(v).startswith("COMPLIANT") for v, _, _ in runs)
parts = [f"第 {i} 次（exit {rc}，日志 {log}）：{v}" for i, (v, rc, log) in enumerate(runs, 1)]
detail = (
    f"子进程 tools/verify.sh S4-P3：{' ｜ '.join(parts)}。"
    + ("只跑了一次（第一次就合规）" if len(runs) == 1 else "跑了两次的证据都在（设备腿间歇红是 S3-P2b/S4-P3 的已知现象，两次原文都落盘）")
    + "。口径：判据未复制、上游八个分支一行未改；S4-P3 的 6 条发射里不许有允许红（它的 5 名里没有 paper_log），"
      "brief §6 #1 括号那条「S4 的纸 3≤5」由本条读 docs/paper-budget.md 求和补出（不新造判据名）。"
    if ok else
    "红：" + " ｜ ".join(parts) + "（两次都不合规 ⇒ 本轮的地基（S4 那条链）不成立）"
)
print(json.dumps({"name": "s4p3_gate", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "s4p3_gate" "S5-P4 §1 子 gate 继承块"

  # ---- 2) device_image_passthrough（brief §6 #2）：4 张 JPG 逐字节直嵌 + 产物无 /Matrix（PNG 那一格搬到判据 6）
  if [ -n "$prep_note" ]; then
    add_check "device_image_passthrough" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红（本分支零 skipped，brief §6 抬头）：$prep_note"
  else
    jpgs=$(ls "$samples_dir"/inv-*.jpg 2>/dev/null)
    njpg=$(printf '%s\n' "$jpgs" | grep -c .)
    push_note=""
    if [ "$njpg" -ne 4 ]; then
      push_note="图片样本 $njpg 张（要 4）"
    else
      for f in $jpgs; do
        timeout 120 adb -s "$device" push "$f" "$dev_in/$(basename "$f")" > "$dir/push.$(basename "$f").txt" 2>&1
        [ $? -ne 0 ] && push_note="$push_note push $(basename "$f") 失败（exit $?）;"
      done
      # F2 口径：push 完核「设备上那份 == 本机这份」（size + 设备侧 sha256sum）
      for f in $jpgs; do
        b=$(basename "$f")
        lsize=$(wc -c < "$f" | tr -d ' \n')
        lsha=$(sha256sum "$f" | awk '{print $1}')
        dsize=$(timeout 60 adb -s "$device" shell stat -c "%s" "$dev_in/$b" 2>/dev/null | tr -d '\r\n ')
        dsha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in/$b" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
        if [ "$lsize" != "$dsize" ] || [ "$lsha" != "$dsha" ]; then
          push_note="$push_note $b 设备上与本机不是同一份（size $lsize vs $dsize / sha $lsha vs $dsha）;"
        fi
      done
    fi
    input_list=""
    for n in inv-03.jpg inv-06.jpg inv-09.jpg inv-12.jpg; do
      input_list="$input_list${input_list:+,}$dev_in/$n"
    done
    WANT_RC=0; WANT_FILES=1
    run_round img --es input "$input_list" --ei up 4 --es paper a4 --es order across --es margin 4
    img_note="$round_note"
    python3 - "$dir/out.img.pdf" "$dir/plan.img.json" "$samples_dir" "$push_note" "$img_note" "$fresh_note" "$RECT_TOL" <<'PY' >> "$checks_file"
import glob, json, os, re, sys
from pypdf import PdfReader

out_pdf, plan_p, samples_dir, push_note, round_note, fresh_note, rect_tol = sys.argv[1:8]
RECT_TOL = float(rect_tol)
problems, evidence = [], []


def jpeg_dims(b):
    i = 2
    while i + 9 < len(b):
        if b[i] != 0xFF:
            i += 1
            continue
        m = b[i + 1]
        if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
            return ((b[i + 7] << 8) | b[i + 8], (b[i + 5] << 8) | b[i + 6])
        if m == 0x01 or 0xD0 <= m <= 0xD9:
            i += 2
            continue
        seg = (b[i + 2] << 8) | b[i + 3]
        if seg <= 0:
            return None
        i += 2 + seg
    return None


if push_note:
    problems.append("push/核对失败：" + push_note)
if not (os.path.isfile(out_pdf) and os.path.isfile(plan_p)):
    problems.append(f"没拉到本轮产物（{out_pdf} / {plan_p}）：{round_note}")

sources = {}
for path in sorted(glob.glob(os.path.join(samples_dir, "inv-*.jpg"))):
    raw = open(path, "rb").read()
    sources[os.path.basename(path)] = (raw, jpeg_dims(raw))
if len(sources) != 4:
    problems.append(f"样本里的 JPEG {len(sources)} 张（要 4）")

plan = None
if not problems:
    try:
        plan = json.load(open(plan_p, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{plan_p} 读不了（{e}）")

if not problems and plan is not None:
    sheets = plan.get("sheets") or []
    labels = [pl.get("srcLabel") for s in sheets for pl in (s.get("placements") or [])]
    want = [n + " p1" for n in sorted(sources)]
    # 只比**集合**：顺序是判据 3（device_mixed_parity）的契约，写在这里会让注入格 b 的红集合不干净
    if sorted(labels) != want:
        problems.append(f"设备 plan 的 srcLabel 集合 {sorted(labels)} ≠ 四个图片输入 {want}")
    reader = PdfReader(out_pdf)
    if len(reader.pages) != len(sheets):
        problems.append(f"产物 {len(reader.pages)} 页 ≠ plan 的 {len(sheets)} 版")
    checked = 0
    for si, sheet in enumerate(sheets):
        page = reader.pages[si]
        data = page.get_contents().get_data().decode("latin-1", "ignore")
        ops = re.findall(r"q\s+([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) ([-\d.eE+]+) cm\s+/([A-Za-z0-9]+) Do\s+Q", data)
        placements = sheet.get("placements") or []
        if len(ops) != len(placements):
            problems.append(f"版 {si + 1}：内容流的 cm/Do 对数 {len(ops)} ≠ placements {len(placements)}")
        xobjs = page["/Resources"].get("/XObject") or {}
        for (a, b, c, d, e, f, res), pl in zip(ops, placements):
            a, b, c, d, e, f = [float(x) for x in (a, b, c, d, e, f)]
            label = str(pl.get("srcLabel", "")).split(" ")[0]
            if label not in sources:
                problems.append(f"这一格的输入不是 JPEG（{label}）：本判据只跑 4 张图片任务")
                continue
            if "/" + res not in xobjs:
                problems.append(f"{label}：内容流引用的 /{res} 不在 XObject 表里")
                continue
            obj = xobjs["/" + res].get_object()
            raw = obj._data
            src_raw, src_dims = sources[label]
            if obj.get("/Subtype") != "/Image":
                problems.append(f"{label}：/Subtype={obj.get('/Subtype')}（要 /Image，不是包一层 Form）")
            if obj.get("/Filter") != "/DCTDecode":
                problems.append(f"{label}：/Filter={obj.get('/Filter')}（要 /DCTDecode）")
            if raw != src_raw:
                ratio = len(raw) / len(src_raw) if src_raw else 0.0
                problems.append(f"{label}：内层流与源 JPEG 不逐字节相等（{len(raw)} B vs {len(src_raw)} B，ratio {ratio:.4f}）⇒ 重编码了")
            if jpeg_dims(raw) != src_dims:
                problems.append(f"{label}：流里 SOF 解出的尺寸 {jpeg_dims(raw)} ≠ 源 {src_dims}")
            if (obj.get("/Width"), obj.get("/Height")) != src_dims:
                problems.append(f"{label}：/Width /Height = {obj.get('/Width')}/{obj.get('/Height')} ≠ 源 {src_dims}")
            if "/Matrix" in obj:
                problems.append(f"{label}：图像 XObject 带 /Matrix（brief §6 #2 要产物里无 /Matrix）")
            corners = [(a * x + c * y + e, b * x + d * y + f) for x, y in ((0, 0), (1, 0), (0, 1), (1, 1))]
            xs, ys = [q[0] for q in corners], [q[1] for q in corners]
            got = (min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))
            r = pl.get("rect") or {}
            dev = max(abs(got[0] - r.get("x", 0)), abs(got[1] - r.get("y", 0)), abs(got[2] - r.get("w", 0)), abs(got[3] - r.get("h", 0)))
            if dev > RECT_TOL:
                problems.append(f"{label}：cm 推落位 {got[2]:.2f}×{got[3]:.2f}pt 与 plan.rect 偏差 {dev:.5f}pt > {RECT_TOL}（单位正方形要先接 scale(W,H)）")
            checked += 1
            evidence.append(f"{label} {src_dims[0]}×{src_dims[1]}px /DCTDecode {len(raw)} B == 源 {len(src_raw)} B（偏差 {dev:.5f}pt）")
    if checked != 4:
        problems.append(f"核到图像 XObject {checked} 个 ≠ 4")
    # 「无 /Matrix」是全局断言：把每个 XObject（含 Form）都过一遍
    forms = 0
    for page in reader.pages:
        for name, o in (page["/Resources"].get("/XObject") or {}).items():
            oo = o.get_object()
            if "/Matrix" in oo:
                problems.append(f"XObject {name} 带 /Matrix={oo['/Matrix']}（判据 2 要整份产物无 /Matrix）")
            if oo.get("/Subtype") == "/Form":
                forms += 1
    pdf_bytes, src_bytes = os.path.getsize(out_pdf), sum(len(v[0]) for v in sources.values())
    if pdf_bytes < src_bytes:
        problems.append(f"产物 {pdf_bytes} B < 源字节合计 {src_bytes} B（直嵌不可能比源更小）")
    evidence.append(f"产物 {pdf_bytes} B / 源字节合计 {src_bytes} B / Form XObject {forms} 个 / 全份 /Matrix 0 处")

detail = (
    f"4 张 JPEG 全部逐字节直嵌：" + "；".join(evidence) +
    f"。口径：「不重编码」按最硬的读法 = 内层流与源文件逐字节相等；另核 /Subtype=/Image、/Width /Height == SOF、"
    f"整份产物（图像 + Form）里 /Matrix 0 处、cm 推落位与 plan.rect 偏差 ≤ {RECT_TOL}pt（I2：原点偏移仍在那份 ctm 里）。"
    f"本轮绑定：{round_note}；新鲜度：{fresh_note}"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}；{round_note}"
)
print(json.dumps({"name": "device_image_passthrough", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_image_passthrough" "S5-P4 §2 图片直嵌腿"
  fi

  # ---- 3) device_mixed_parity（brief §6 #3）：12 输入（8 PDF + 4 JPG，顺序 = 输入顺序）设备 plan ↔ 本轮 nupcli
  if [ -n "$prep_note" ]; then
    add_check "device_mixed_parity" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
  else
    inputs=$(ls "$samples_dir"/inv-*.pdf "$samples_dir"/inv-*.jpg 2>/dev/null | sort)
    nin=$(printf '%s\n' "$inputs" | grep -c .)
    dev_list=""
    mix_push_note=""
    for f in $inputs; do
      b=$(basename "$f")
      dev_list="$dev_list${dev_list:+,}$dev_in/$b"
      timeout 120 adb -s "$device" push "$f" "$dev_in/$b" > "$dir/push.$b.txt" 2>&1
      [ $? -ne 0 ] && mix_push_note="$mix_push_note push $b 失败;"
      lsha=$(sha256sum "$f" | awk '{print $1}')
      dsha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in/$b" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
      [ "$lsha" != "$dsha" ] && mix_push_note="$mix_push_note $b 设备上 sha $dsha ≠ 本机 $lsha;"
    done
    if [ "$nin" -ne 12 ]; then mix_push_note="$mix_push_note 样本共 $nin 个（要 8 PDF + 4 JPG = 12）"; fi
    WANT_RC=0; WANT_FILES=1
    run_round mixed --es input "$dev_list" --ei up 4 --es paper a4 --es order across --es margin 4
    timeout 300 "$nupcli_bin" --up 4 --paper a4 --order across --margin 4 \
      -o "$dir/mixed.linux.pdf" --plan-json "$dir/mixed.linux.plan.json" $inputs > "$dir/mixed.nupcli.txt" 2>&1
    nup_rc=$?
    python3 - "$dir/plan.mixed.json" "$dir/mixed.linux.plan.json" "$parity" "$nup_rc" "$round_note" "$fresh_note" "$dir/mixed.nupcli.txt" "$dev_list" "$mix_push_note" <<'PY' >> "$checks_file"
import json, os, sys

dev_p, lin_p, parity_p, nup_rc_raw = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
round_note, fresh_note, nup_log, dev_list, mix_push_note = sys.argv[5], sys.argv[6], sys.argv[7], sys.argv[8], sys.argv[9]
nup_rc = int(nup_rc_raw)
TOL = 1e-6
problems, rows = [], []

if mix_push_note:
    problems.append("push/核对失败：" + mix_push_note)


def cmp_row(path, a, b, tol=TOL):
    if isinstance(a, bool) or isinstance(b, bool) or a is None or b is None or not isinstance(a, (int, float)) or not isinstance(b, (int, float)):
        ok = a == b
        rows.append((path, repr(a), repr(b), "n/a", "ok" if ok else "DIFF"))
        if not ok:
            problems.append(f"{path}：设备端 {a!r} ≠ 桌面 {b!r}")
        return
    d = abs(float(a) - float(b))
    ok = d <= tol
    rows.append((path, repr(a), repr(b), f"{d:.1e}", "ok" if ok else "DIFF"))
    if not ok:
        problems.append(f"{path}：设备 {a} ≠ 桌面 {b}（|Δ|={d:.3e} > {tol}）")


if nup_rc != 0 or not os.path.isfile(lin_p):
    problems.append(f"桌面参照 nupcli 退出 {nup_rc}（日志 {nup_log}）：没有参照产物")
if not os.path.isfile(dev_p):
    problems.append(f"设备 plan 没拉到（{dev_p}）：{round_note}")
if problems:
    detail = "红：" + " ｜ ".join(problems)
    print(json.dumps({"name": "device_mixed_parity", "ok": False, "detail": detail}, ensure_ascii=False))
    raise SystemExit

dev = json.load(open(dev_p, encoding="utf-8"))
lin = json.load(open(lin_p, encoding="utf-8"))
ds, ls = dev.get("sheets") or [], lin.get("sheets") or []
cmp_row("sheets 数", len(ds), len(ls))
if len(ds) != 3:
    problems.append(f"设备 sheets = {len(ds)}，要 3（12 页 × up 4）")
total_pl = 0
for i in range(min(len(ds), len(ls))):
    d, l = ds[i], ls[i]
    for k in ("sheetIndex", "cols", "rows", "up", "landscape"):
        cmp_row(f"sheets[{i}].{k}", d.get(k), l.get(k), 0)
    for k in ("widthPt", "heightPt", "cellWPt", "cellHPt"):
        cmp_row(f"sheets[{i}].{k}", d.get(k), l.get(k))
    dm, lm = d.get("minScale"), l.get("minScale")
    if (dm is None) != (lm is None):
        problems.append(f"sheets[{i}].minScale：设备 {dm} vs 桌面 {lm}（null 与非 null 不同）")
    else:
        cmp_row(f"sheets[{i}].minScale", dm or 0.0, lm or 0.0)
    dc, lc = d.get("cells") or [], l.get("cells") or []
    for ci in range(max(len(dc), len(lc))):
        for k in ("slot", "x", "y", "w", "h"):
            cmp_row(f"sheets[{i}].cells[{ci}].{k}",
                    dc[ci].get(k) if ci < len(dc) else None, lc[ci].get(k) if ci < len(lc) else None)
    dp, lp = d.get("placements") or [], l.get("placements") or []
    total_pl += len(dp)
    cmp_row(f"sheets[{i}].placements 数", len(dp), len(lp), 0)
    for pi in range(min(len(dp), len(lp))):
        a, b = dp[pi], lp[pi]
        for k in ("slot", "docIndex", "pageIndex", "srcLabel", "pageRotate", "rotateCw", "fitsInCell"):
            cmp_row(f"sheets[{i}].placements[{pi}].{k}", a.get(k), b.get(k), 0)
        for k in ("srcWidthPt", "srcHeightPt", "srcOriginXpt", "srcOriginYpt", "effWidthPt", "effHeightPt", "scale"):
            cmp_row(f"sheets[{i}].placements[{pi}].{k}", a.get(k), b.get(k))
        for k in ("x", "y", "w", "h"):
            cmp_row(f"sheets[{i}].placements[{pi}].cell.{k}", (a.get("cell") or {}).get(k), (b.get("cell") or {}).get(k))
            cmp_row(f"sheets[{i}].placements[{pi}].rect.{k}", (a.get("rect") or {}).get(k), (b.get("rect") or {}).get(k))
        for j in range(6):
            ca, cb = a.get("ctm") or [], b.get("ctm") or []
            cmp_row(f"sheets[{i}].placements[{pi}].ctm[{j}]", ca[j] if j < len(ca) else None, cb[j] if j < len(cb) else None)
if total_pl != 12:
    problems.append(f"设备 placements 合计 {total_pl}，要 12")
labels = [pl.get("srcLabel") for s in ds for pl in (s.get("placements") or [])]
want_labels = [os.path.basename(p) + " p1" for p in dev_list.split(",")]
order_ok = labels == want_labels and labels == [pl.get("srcLabel") for s in ls for pl in (s.get("placements") or [])]
if not order_ok:
    problems.append(f"srcLabel 顺序 ≠ 输入顺序（裁定 H2）：实到 {labels}，要 {want_labels}")
dw, lw = dev.get("warnings") or [], lin.get("warnings") or []
cmp_row("warnings 数", len(dw), len(lw), 0)

with open(parity_p, "w", encoding="utf-8") as fh:
    fh.write("# 判据 3 的逐字段差异表（设备 plan.json vs 本轮 nupcli --plan-json，档 1e-6）\n")
    fh.write("# 输入 12 张发票（inv-01..inv-12，8 PDF + 4 JPG）参数 --up 4 --paper a4 --order across --margin 4（两侧同串，都不带 --trim）\n")
    fh.write("field\tdevice\tlinux\tabsdiff\tverdict\n")
    for r in rows:
        fh.write("\t".join(str(x) for x in r) + "\n")
    if not problems:
        fh.write("0 差异\n")
diff_rows = sum(1 for r in rows if r[4] == "DIFF")
detail = (
    f"0 差异：{len(rows)} 个字段全部相等或 |Δ| ≤ {TOL}；sheets 3 / placements 12 / 12 条 srcLabel 逐条 == 输入顺序 "
    f"（首 {labels[0]}、尾 {labels[-1]}）；差异表 {parity_p}（{len(rows)} 行，DIFF 0 行）。"
    f"口径：桌面参照是**本轮现跑** :cli:installDist 产出的 nupcli（同一批 12 个文件、同一串参数，都不带 --trim：设备侧不裁白边 D3-A/H4）；"
    f"比 brief 点名的字段多做的一层 = sheets 的 cols/rows/cells/widthPt + placements 的 ctm[0..5]：设备侧那份 loader/imposer 与 :pdfbox 是两份实现，"
    f"只有在这里比过才有依据。本轮绑定：{round_note}；新鲜度：{fresh_note}"
    if not problems else
    f"红：{len(problems)} 处不一致（{parity_p} 里 {diff_rows}/{len(rows)} 行 DIFF）。前 12 条：{problems[:12]}"
)
print(json.dumps({"name": "device_mixed_parity", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_mixed_parity" "S5-P4 §3 混排 parity 腿"
  fi

  # ---- 4) device_preset_button（brief §6 #4 / 裁定 H4）：模板 = 参数预设；显式 extra 压模板
  if [ -n "$prep_note" ]; then
    add_check "device_preset_button" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
  else
    timeout 120 adb -s "$device" push "$samples_dir/inv-01.pdf" "$dev_in/inv-01.pdf" > /dev/null 2>&1
    timeout 120 adb -s "$device" push "$samples_dir/inv-04.pdf" "$dev_in/inv-04.pdf" > /dev/null 2>&1
    WANT_RC=0; WANT_FILES=1
    run_round preset --es input "$dev_in/inv-01.pdf,$dev_in/inv-04.pdf" --es preset invoice
    run_round preset2 --es input "$dev_in/inv-01.pdf,$dev_in/inv-04.pdf" --es up 2 --es preset invoice
    run_round preset3 --es input "$dev_in/inv-01.pdf,$dev_in/inv-04.pdf" --es preset invoice --es trim false
    python3 - "$dir/resolved.preset.json" "$dir/plan.preset.json" "$dir/logcat.preset.txt" \
              "$dir/resolved.preset2.json" "$dir/plan.preset2.json" "$dir/logcat.preset2.txt" \
              "$dir/resolved.preset3.json" "$dir/plan.preset3.json" "$dir/logcat.preset3.txt" \
              "$round_note" "$fresh_note" <<'PY' >> "$checks_file"
import json, re, sys

res1, plan1, log1, res2, plan2, log2, res3, plan3, log3, last_round_note, fresh_note = sys.argv[1:12]
EXPECTED = {"up": 4, "paper": "a4", "trim": True, "order": "across"}        # 桌面与设备同一语义（§2b 后 trim 可用）
EXPECTED_EXPLICIT = {"up": 2, "paper": "a4", "trim": True, "order": "across"}
EXPECTED_TRIMFALSE = {"up": 4, "paper": "a4", "trim": False, "order": "across"}  # 显式 --es trim false 压模板
problems, evidence = [], []


def read_res(path, label):
    try:
        d = json.load(open(path, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{label}：{path} 读不了（{e}）⇒ 自检没写出解析后的参数")
        return None
    if set(d.keys()) != set(EXPECTED.keys()):
        problems.append(f"{label}：字段集合 {sorted(d.keys())} ≠ 四个字段 {sorted(EXPECTED)}")
    return d


def plan_up(path, label, want_up):
    try:
        plan = json.load(open(path, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{label}：{path} 读不了（{e}）")
        return
    sheets = plan.get("sheets") or []
    bad = [s for s in sheets if s.get("up") != want_up or (s.get("cols") or 0) * (s.get("rows") or 0) != want_up]
    if bad:
        problems.append(f"{label}：plan 里 {len(bad)} 版的 up/cols×rows ≠ {want_up}（模板/显式参数没有真的驱动版面）")
    else:
        evidence.append(f"{label}：plan 每版 up={want_up}（cols×rows={sheets[0].get('cols')}×{sheets[0].get('rows')}）⇒ 参数进了版面不只是写进文件")


def logline(path, needle, label, want=True):
    try:
        text = open(path, encoding="utf-8").read()
    except Exception as e:
        problems.append(f"{label}：{path} 读不了（{e}）")
        return
    hit = [l.strip() for l in text.splitlines() if needle in l]
    if want and not hit:
        problems.append(f"{label}：本轮 logcat 里没有「{needle}」（logcat 已清空 ⇒ 只能来自这次广播）")
    elif want and hit:
        evidence.append(f"{label} logcat 原文「{hit[0][:170]}」")


r1 = read_res(res1, "模板格")
if r1 is not None and r1 != EXPECTED:
    problems.append(f"模板格的 resolved.json 实到 {r1}，要 {EXPECTED}（桌面与设备同一语义：§2b 后设备侧 trim=true）")
elif r1 is not None:
    evidence.append(f"模板格 resolved.json == {r1}")
plan_up(plan1, "模板格", 4)
logline(log1, "preset invoice: up=4 paper=a4 trim=true order=across", "模板格")

r2 = read_res(res2, "冲突格")
if r2 is not None and r2 != EXPECTED_EXPLICIT:
    problems.append(f"冲突格（--es up 2 --es preset invoice）实到 {r2}，要 {EXPECTED_EXPLICIT}（H4：显式压模板）")
elif r2 is not None:
    evidence.append(f"冲突格 resolved.json == {r2}（显式 up=2 赢了模板的 4）")
plan_up(plan2, "冲突格", 2)
logline(log2, "显式参数优先", "冲突格")

r3 = read_res(res3, "显式 trim 格")
if r3 is not None and r3 != EXPECTED_TRIMFALSE:
    problems.append(f"显式 trim 格（--es preset invoice --es trim false）实到 {r3}，要 {EXPECTED_TRIMFALSE}（显式参数压模板：trim 不是硬写）")
elif r3 is not None:
    evidence.append(f"显式 trim 格 resolved.json == {r3}（显式 trim(false) 赢了模板的 true）")
plan_up(plan3, "显式 trim 格", 4)
logline(log3, "显式参数优先：trim(false)", "显式 trim 格")

if problems:
    detail = "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
else:
    detail = ("模板格、冲突格、显式 trim 格三格都过：" + "；".join(evidence) +
              "。口径：设备侧 invoice 与桌面那份同一语义（trim=true，§2b 后设备侧裁白边可用）；"
              "四字段读的是 S3a/resolved.json（解析后的实际值），plan.json 一个字节没动（那份被 S2-P1c 判据 paper_log 绑死）；"
              "「显式」按 extras 里有没有这个 key 判（照 :cli 的 explicitFlags，位置无关）——`--es trim false` 把模板的 true 压回 false，"
              "证明 trim 来自模板而不是 hard-code。"
              f"本轮绑定：{last_round_note}；新鲜度：{fresh_note}")
print(json.dumps({"name": "device_preset_button", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_preset_button" "S5-P4 §4 发票模板腿"
  fi

  # ---- 5) photo_dpi_hint（brief §6 #5 / 裁定 H6）：图片格的提示原文 + 数值 == round(72/scale)；PDF 格零提示
  if [ -n "$prep_note" ]; then
    add_check "photo_dpi_hint" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
  else
    jpg_list=""
    for n in inv-03.jpg inv-06.jpg inv-09.jpg inv-12.jpg; do
      jpg_list="$jpg_list${jpg_list:+,}$dev_in/$n"
    done
    pdf_list=""
    for n in inv-01.pdf inv-04.pdf inv-07.pdf inv-10.pdf; do
      pdf_list="$pdf_list${pdf_list:+,}$dev_in/$n"
    done
    WANT_RC=0; WANT_FILES=1
    run_round dpi --es input "$jpg_list" --ei up 4 --es paper a4 --es order across --es margin 4
    dpi_note="$round_note"
    run_round nodpi --es input "$pdf_list" --ei up 4 --es paper a4 --es order across --es margin 4
    nodpi_note="$round_note"
    python3 - "$dir/logcat.dpi.txt" "$dir/plan.dpi.json" "$dir/logcat.nodpi.txt" "$dir/plan.nodpi.json" \
              "$hint_tsv" "$dpi_note" "$nodpi_note" "$fresh_note" "$DPI_TOL_HALF" "$samples_dir" <<'PY' >> "$checks_file"
import json, math, os, re, sys

log_img, plan_img, log_pdf, plan_pdf, tsv, dpi_note, nodpi_note, fresh_note, half_raw, samples_dir = sys.argv[1:11]
half = float(half_raw)
HINT_RE = re.compile(r"这格是照片：(\S+) p1 原图 (\d+)×(\d+)px，缩放后约 (\d+) dpi")
problems, evidence = [], []


def hints_from_log(path):
    try:
        text = open(path, encoding="utf-8").read()
    except Exception as e:
        problems.append(f"{path} 读不了（{e}）")
        return []
    out = []
    for line in text.splitlines():
        m = HINT_RE.search(line)
        if m:
            out.append((m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4))))
    if not out and "dpi" in text:
        problems.append(f"{path} 里有含 dpi 的行但不是提示原文：{[l for l in text.splitlines() if 'dpi' in l][:2]}")
    return out


def plan_images(path):
    try:
        plan = json.load(open(path, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{path} 读不了（{e}）")
        return None
    out = {}
    for s in plan.get("sheets") or []:
        for pl in s.get("placements") or []:
            label = str(pl.get("srcLabel", ""))
            if label.lower().endswith(".jpg p1"):
                scale = pl.get("scale")
                if not isinstance(scale, (int, float)) or scale <= 0:
                    problems.append(f"{label}：plan 里没有可用的 scale")
                    continue
                # brief §2 A4：dpi = 72/scale（round-half-up = Kotlin roundToInt 的口径）
                out[label] = (scale, int(math.floor(72.0 / scale + 0.5)))
    return out


def jpeg_dims(path):
    """源 JPEG 的 SOF 尺寸（与判据 7 的 jpeg_dims 同一把尺）：提示里的「原图 W×H」必须与它相等。"""
    b = open(path, "rb").read()
    i = 2
    while i + 9 < len(b):
        if b[i] != 0xFF:
            i += 1
            continue
        m = b[i + 1]
        if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
            return ((b[i + 7] << 8) | b[i + 8], (b[i + 5] << 8) | b[i + 6])
        if m == 0x01 or 0xD0 <= m <= 0xD9:
            i += 2
            continue
        seg = (b[i + 2] << 8) | b[i + 3]
        if seg <= 0:
            break
        i += 2 + seg
    raise ValueError(f"读不出 JPEG 的 SOF：{path}")


got = hints_from_log(log_img)
exp = plan_images(plan_img)
if exp is None:
    problems.append("本轮设备 plan 读不出图片格 ⇒ 数值无从比对")
if not problems:
    if not got:
        problems.append(f"4 张图片的轮次里没有任何提示原文（logcat 尾 {[l for l in open(log_img, encoding='utf-8').read().splitlines()[-3:]]}）")
    if len(got) != len(exp):
        problems.append(f"提示条数 {len(got)} ≠ 本轮该提示的图片格 {len(exp)}（expected {sorted(exp)}）")
    rows = []
    for label, wpx, hpx, dpi in got:
        key = label + " p1"
        if key not in exp:
            problems.append(f"提示落在 {key}：这一格在设备 plan 里不是图片格")
            continue
        scale, want = exp[key]
        try:
            wsrc, hsrc = jpeg_dims(os.path.join(samples_dir, label))
        except Exception as e:
            problems.append(f"{key}：源 JPEG 的 SOF 尺寸读不出（{e}）")
            continue
        if (wpx, hpx) != (wsrc, hsrc):
            problems.append(f"{key}：提示里的原图 {wpx}×{hpx}px ≠ 源 JPEG 的 SOF {wsrc}×{hsrc}（提示把尺寸说错了）")
        if abs(dpi - want) > half:
            problems.append(f"{key}：提示里的 dpi={dpi} ≠ round(72/scale)={want}（scale={scale:.6f}，取整档 ±{half}）")
        rows.append((key, wpx, hpx, dpi, scale, want, "ok" if abs(dpi - want) <= half else "DIFF"))
        evidence.append(f"{key} 原图 {wpx}×{hpx}px dpi≈{dpi}（plan scale={scale:.6f} → 72/scale={want}）")
    for key, (scale, want) in exp.items():
        if want < 200 and key not in {r[0] for r in rows}:
            problems.append(f"{key}：plan 算出的有效 dpi={want} < 200 却没有提示（H6 要求低于 200 就提醒）")
    with open(tsv, "w", encoding="utf-8") as fh:
        fh.write("# 判据 5 的逐格数字（4 张图片轮次；来源 = 本轮 pull 回来的 plan.json 的 scale）\n")
        fh.write("srcLabel\tsrcWpx\tsrcHpx\thintDpi\tplanScale\t72/scale\tverdict\n")
        for r in rows:
            fh.write("\t".join(str(x) for x in r) + "\n")
    # PDF 格不许出提示（brief §6 #5 的另一半）
    pdf_hints = hints_from_log(log_pdf)
    exp_pdf = plan_images(plan_pdf)
    if pdf_hints:
        problems.append(f"纯 PDF 输入那一轮出现了提示 {pdf_hints}（PDF 格不许出提示）")
    if exp_pdf:
        problems.append(f"纯 PDF 那一轮的 plan 里出现了图片格 {sorted(exp_pdf)}（输入串写错了？）")
    if not problems:
        evidence.append("纯 PDF 输入的对照轮：logcat 里 0 条提示、0 行含 dpi（PDF 格不出提示）")

if problems:
    detail = "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
else:
    detail = (
        f"{len(got)} 条照片提示全部对上（数值 = round(72/本轮 plan 的格 scale)，逐格表 {tsv}）：" + "；".join(evidence) +
        "。口径：从 logcat 取原文（brief §6 #5 允许 uiautomator 或 logcat；选 logcat 的理由 = 不赌屏幕状态，"
        "S3-P2b 的 D10 教训），每轮广播前 logcat -c ⇒ 读到的行只能来自本轮；PDF 对照轮零条。"
        "阈值 200 是提醒不是红线（裁定 H6：低于它照样能打；S4 的纸面目视结论是 92–100 dpi 那四格「字能认清」）。"
        f"本轮绑定（图片轮）：{dpi_note}；对照轮绑定：{nodpi_note}；新鲜度：{fresh_note}"
    )
print(json.dumps({"name": "photo_dpi_hint", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "photo_dpi_hint" "S5-P4 §5 照片 dpi 提示腿"
  fi

  # ---- 6) device_image_other_formats（brief §6 #6，2026-12-06 更正）：PNG 不许被拒绝 ⇒ BitmapFactory + /FlateDecode 无损重嵌
  if [ -n "$prep_note" ]; then
    add_check "device_image_other_formats" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
  else
    other_note=""
    push_other_note=""
    # 样本本轮现造：gs 的 png16m = 24-bit RGB、非隔行（判据的像素解码只接这种形状）
    gs -q -dBATCH -dNOPAUSE -sDEVICE=png16m -r72 -dLastPage=1 -o "$dir/png-probe.png" "$samples_dir/inv-01.pdf" > "$dir/png-probe.log" 2>&1
    if [ ! -s "$dir/png-probe.png" ]; then
      other_note="PNG 样本造不出来（gs png16m，日志 $dir/png-probe.log）"
    fi
    if [ -z "$other_note" ]; then
      timeout 120 adb -s "$device" push "$dir/png-probe.png" "$dev_in/png-probe.png" > "$dir/push.png-probe.txt" 2>&1
      if [ $? -ne 0 ]; then
        push_other_note="push png-probe.png 失败（见 $dir/push.png-probe.txt）"
      else
        lsize=$(wc -c < "$dir/png-probe.png" | tr -d ' \n')
        lsha=$(sha256sum "$dir/png-probe.png" | awk '{print $1}')
        dsize=$(timeout 60 adb -s "$device" shell stat -c "%s" "$dev_in/png-probe.png" 2>/dev/null | tr -d '\r\n ')
        dsha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in/png-probe.png" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
        if [ "$lsize" != "$dsize" ] || [ "$lsha" != "$dsha" ]; then
          push_other_note="png-probe.png 设备上与本机不是同一份（size $lsize vs $dsize / sha $lsha vs $dsha）"
        fi
      fi
    fi
    png_note="$other_note"
    if [ -z "$other_note" ]; then
      WANT_RC=0; WANT_FILES=1        # 与判据 2 旧版相反：这一轮 PNG 必须成，rc=0 + 有产物
      run_round png --es input "$dev_in/png-probe.png" --ei up 4 --es paper a4 --es order across --es margin 4
      png_note="$round_note"
    fi
    # 附加格：无损 WebP（A1 点名的格式）。从同一张 PNG 无损转码 ⇒ 参照像素还是那张 PNG 解出的样本，
    # 不在判据里引入第二个解码器。HEIC 那一格 brief 写「可选」：本机没有造 HEIC 的工具 ⇒ 不做（报告 §6 登记为债）。
    webp_note="$other_note"
    if [ -z "$other_note" ]; then
      ffmpeg -hide_banner -loglevel error -y -i "$dir/png-probe.png" -c:v libwebp -lossless 1 "$dir/webp-probe.webp" > "$dir/webp-probe.log" 2>&1
      if [ ! -s "$dir/webp-probe.webp" ]; then
        webp_note="无损 WebP 样本造不出来（ffmpeg -c:v libwebp -lossless 1，日志 $dir/webp-probe.log）"
      else
        timeout 120 adb -s "$device" push "$dir/webp-probe.webp" "$dev_in/webp-probe.webp" > "$dir/push.webp-probe.txt" 2>&1
        if [ $? -ne 0 ]; then
          webp_note="push webp-probe.webp 失败（见 $dir/push.webp-probe.txt）"
        else
          WANT_RC=0; WANT_FILES=1
          run_round webp --es input "$dev_in/webp-probe.webp" --ei up 4 --es paper a4 --es order across --es margin 4
          webp_note="$round_note"
        fi
      fi
    fi
    python3 - "$dir/png-probe.png" "$dir/out.png.pdf" "$dir/plan.png.json" "$dir/logcat.png.txt" "$png_note" \
              "$dir/out.webp.pdf" "$dir/plan.webp.json" "$dir/logcat.webp.txt" "$webp_note" \
              "$push_other_note" "$fresh_note" <<'PY' >> "$checks_file"
import json, os, re, struct, sys, zlib

(
    png_src, png_pdf, png_plan, png_log, png_note,
    webp_pdf, webp_plan, webp_log, webp_note,
    push_note, fresh_note,
) = sys.argv[1:12]

REJECT_TEXT = "手机解不出来"      # AppImageSource.bitmapDecodeRejectedText 的那一句（不许在这一轮出现）
problems, evidence = [], []


def unfilter(rows, stride, channels, height):
    """PNG 预测器（0..4）逐行重建（Sub / Up / Average / Paeth）。"""
    prev = bytearray(stride)
    out = bytearray()
    i = 0
    for _ in range(height):
        f = rows[i]; i += 1
        line = bytearray(rows[i:i + stride]); i += stride
        if f == 1:
            for j in range(stride):
                a = line[j - channels] if j >= channels else 0
                line[j] = (line[j] + a) & 0xFF
        elif f == 2:
            for j in range(stride):
                line[j] = (line[j] + prev[j]) & 0xFF
        elif f == 3:
            for j in range(stride):
                a = line[j - channels] if j >= channels else 0
                line[j] = (line[j] + ((a + prev[j]) >> 1)) & 0xFF
        elif f == 4:
            for j in range(stride):
                a = line[j - channels] if j >= channels else 0
                b, c = prev[j], prev[j - channels] if j >= channels else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[j] = (line[j] + (a if (pa <= pb and pa <= pc) else (b if pb <= pc else c))) & 0xFF
        prev = line
        out += line
    return bytes(out)


def png_rgb_samples(path):
    """源 PNG 的 RGB 样本（纯 stdlib：zlib + 预测器）。只接 8-bit、非隔行、RGB(2)/RGBA(6)。"""
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"{path} 不是 PNG"
    pos, idat, ihdr = 8, b"", None
    while pos + 8 <= len(data):
        ln = struct.unpack(">I", data[pos:pos + 4])[0]
        typ, body = data[pos + 4:pos + 8], data[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, bd, ct, comp, filt, inter = struct.unpack(">IIBBBBB", body[:13])
            assert bd == 8 and ct in (2, 6) and inter == 0, f"样本形状不对（bd={bd} ct={ct} inter={inter}）"
            ihdr = (w, h, ct)
        elif typ == b"IDAT":
            idat += body
        pos += 12 + ln
    assert ihdr, "PNG 里没有 IHDR"
    w, h, ct = ihdr
    channels = 4 if ct == 6 else 3
    raw = zlib.decompress(idat)
    samples = unfilter(raw, w * channels, channels, h)
    if channels == 4:
        samples = b"".join(samples[i:i + w * 3] for i in range(0, len(samples), w * 4))
    return w, h, samples


def pdf_image_xobjects(pdf_path):
    """从 PDF 里抠出图像 XObject 的**原始流** + 字典（不走解码器缓存，字节自己解）。"""
    b = open(pdf_path, "rb").read()
    out = []
    for m in re.finditer(rb"<<([^<>]{0,4000}?)>>\s*stream\r?\n", b, re.S):
        d = m.group(1)
        if not (b"/Subtype" in d and b"Image" in d):
            continue
        start = m.end()
        end = b.find(b"endstream", start)
        payload = b[start:end] if end > 0 else b""
        if payload.endswith(b"\r\n"):
            payload = payload[:-2]
        elif payload.endswith(b"\n"):
            payload = payload[:-1]
        width = int(re.search(rb"/Width\s+(\d+)", d).group(1))
        height = int(re.search(rb"/Height\s+(\d+)", d).group(1))
        bpc = int(re.search(rb"/BitsPerComponent\s+(\d+)", d).group(1))
        colors = 1 if b"/DeviceGray" in d else (4 if b"/CMYK" in d else 3)
        flate, dct = b"/FlateDecode" in d, b"/DCTDecode" in d
        predictor, smask = None, b"/SMask" in d
        if flate:
            raw = zlib.decompress(payload)
            dp = re.search(rb"/DecodeParms\s*<<([^<>]*)>>", d)
            if dp and b"/Predictor" in dp.group(1):
                predictor = int(re.search(rb"/Predictor\s+(\d+)", dp.group(1)).group(1))
                if predictor != 1:
                    raw = unfilter(raw, width * colors * bpc // 8, colors * bpc // 8, height)
        else:
            raw = payload
        out.append({"dict": d.decode("latin1", "ignore"), "width": width, "height": height, "bpc": bpc,
                    "colors": colors, "flate": flate, "dct": dct, "predictor": predictor, "smask": smask,
                    "samples": raw, "stream_len": len(payload)})
    return b, out


if push_note:
    problems.append("push/核对失败：" + push_note)
try:
    ref_w, ref_h, ref_px = png_rgb_samples(png_src)
except Exception as e:
    problems.append(f"源 PNG 解不出参照样本（{png_src}）：{e}")
    ref_w = ref_h = 0
    ref_px = b""

def round_failure(note):
    """run_round 的 round_note 里，“设备自报 […]”那句是**证据**不是故障 ⇒ 当故障读之前剔掉它。"""
    return note.split("设备自报 [")[0].strip()


for tag, pdf_p, plan_p, log_p, note in (("PNG", png_pdf, png_plan, png_log, png_note), ("WebP", webp_pdf, webp_plan, webp_log, webp_note)):
    bad = round_failure(note)
    if bad:
        problems.append(f"{tag} 那一格：{bad}")
        continue
    if not (os.path.isfile(pdf_p) and os.path.isfile(plan_p)):
        problems.append(f"{tag} 那一格：没拉到本轮产物（{pdf_p} / {plan_p}）")
        continue
    log = open(log_p, encoding="utf-8", errors="replace").read()
    if "selftest rc=0" not in log:
        problems.append(f"{tag} 那一格：logcat 里没有 selftest rc=0（这轮不该失败）")
    if REJECT_TEXT in log:
        problems.append(f"{tag} 那一格：logcat 里出现了「{REJECT_TEXT}」——这一轮不许拒绝这个格式（裁定 H5 新口径）")
    plan = json.load(open(plan_p, encoding="utf-8"))
    sheets = plan.get("sheets") or []
    labels = [pl.get("srcLabel") for s in sheets for pl in (s.get("placements") or [])]
    raw_pdf, imgs = pdf_image_xobjects(pdf_p)
    if len(imgs) != 1:
        problems.append(f"{tag} 那一格：产物里图像 XObject {len(imgs)} 个（要 1 个）")
        continue
    if raw_pdf.count(b"/Matrix"):
        problems.append(f"{tag} 那一格：产物里出现 /Matrix（brief §6 #2 的全份断言同样管这一轮）")
    if raw_pdf.count(b"/Subtype /Form"):
        problems.append(f"{tag} 那一格：产物里出现 Form XObject（这一轮只喂一张图片）")
    im = imgs[0]
    if not im["flate"] or im["dct"]:
        problems.append(f"{tag} 那一格：/Filter 不是 /FlateDecode 单一（flate={im['flate']} dct={im['dct']}）⇒ 不是无损重嵌")
    if (im["width"], im["height"]) != (ref_w, ref_h):
        problems.append(f"{tag} 那一格：/Width /Height = {im['width']}/{im['height']} ≠ 源图解码后的 {ref_w}×{ref_h}")
    if im["bpc"] != 8 or im["colors"] != 3:
        problems.append(f"{tag} 那一格：BitsPerComponent/ColorSpace 形状不对（bpc={im['bpc']} colors={im['colors']}）")
    if len(sheets) != 1 or len(labels) != 1:
        problems.append(f"{tag} 那一格：plan 的版数 {len(sheets)} / placement 数 {len(labels)}（要 1 / 1）")
    if im["samples"] != ref_px:
        diff = sum(1 for x, y in zip(im["samples"], ref_px) if x != y)
        problems.append(f"{tag} 那一格：解出来的像素与源图逐点不等（{len(im['samples'])} B vs {len(ref_px)} B，{diff} 个字节不同）⇒ 「无损」不成立")
    evidence.append(
        f"{tag} {ref_w}×{ref_h}px 流 {im['stream_len']} B（/FlateDecode{'，/Predictor ' + str(im['predictor']) if im['predictor'] else '，无预测器'}）"
        f"解压 {len(im['samples'])} B == 源图 RGB 样本 {len(ref_px)} B（不同字节 0 个）"
        + ("，带 /SMask（透明保留）" if im["smask"] else "，无 /SMask（源不透明）")
    )

detail = (
    f"PNG 与无损 WebP 两格都是无损重嵌：" + "；".join(evidence) +
    f"。参照样本 = 本机把同一张源 PNG（gs 的 png16m，本轮现造，设备上那份与本机逐字节同：见本轮绑定）自己解出来的 RGB 样本"
    f"（纯 stdlib zlib + PNG 预测器重建；这份解法在写判据那一步与 ffmpeg 的 rawvideo 输出对过，报告 §2）。"
    "口径：JPEG 比字节（判据 2），其它格式比**像素**（brief §7 H5 新口径）——PNG 不被拒绝、不转码、不重编码。"
    "HEIC 那一格 brief 写「可选」：本机无 HEIC 编码工具 ⇒ 本轮不做（报告 §6 登记为债）。"
    f"PNG 轮绑定：{png_note}；WebP 轮绑定：{webp_note}；新鲜度：{fresh_note}"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
)
print(json.dumps({"name": "device_image_other_formats", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_image_other_formats" "S5-P4 §6 其它图片格式无损腿"
  fi

  # ---- 7) device_trim_no_content_cut（brief §2b A5 第一条）：宿主那把尺（300 dpi、阈值 <250）求出的墨迹盒
  #      必须被设备 plan（trim 开）该格的 srcOrigin/srcWidth/srcHeight 四边各包住 ≥1pt；图片源 =「整张即内容」。
  #      为什么这是两条判据而不是一条：这条管「不许裁掉内容」（尺子精度无关的机械表达），
  #      下一条管「裁了有没有赚到」（minScale/字号/版数），两者可以一绿一红（注入格 f 就只该红这一条）。
  if [ -n "$prep_note" ]; then
    add_check "device_trim_no_content_cut" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
    add_check "device_trim_gain" "false" "prep 没成立 ⇒ 不跑设备腿、直接记红：$prep_note"
  else
    # trim 轮的输入 = 12 张基准样本 + 1 张 /Rotate 90 的派生样本（评审 B2）：**只进 trim 轮**，
    # parity 轮的 12 个输入与它那 431 个字段一个字节不动（判据 3 的参照系不许因加样本而漂）。
    # 为什么非有 rot90 这一格：12 张基准样本的 pageRotate 全 0 ⇒ 换轴错了判据也恒真（评审 B1 就是这么漏掉的）。
    trim_dir=$dir/samples
    trim_push_note=""
    rm -rf "$trim_dir"
    mkdir -p "$trim_dir"
    cp "$samples_dir"/inv-*.pdf "$samples_dir"/inv-*.jpg "$trim_dir"/
    timeout 120 python3 - "$samples_dir/inv-01.pdf" "$trim_dir/inv-13-rot90.pdf" > "$dir/rot90.gen.txt" 2>&1 <<'PY'
# 派生样本：同内容、只把 /Rotate 改成 90（pypdf 只动这一个键，内容流一个字节不改）
import sys
from pypdf import PdfReader, PdfWriter

src, dst = sys.argv[1], sys.argv[2]
reader = PdfReader(src)
writer = PdfWriter()
page = reader.pages[0]
page.rotate(90)
writer.add_page(page)
with open(dst, "wb") as fh:
    writer.write(fh)
rot = PdfReader(dst).pages[0].get("/Rotate")
assert int(rot) % 360 == 90, f"派生样本的 /Rotate 不是 90：{rot}"
print(f"已派生 {dst}（源 {src}，/Rotate {rot}）")
PY
    trim_gen_rc=$?
    [ "$trim_gen_rc" -ne 0 ] && trim_push_note="$trim_push_note rot90 派生样本造不出来（python3 exit $trim_gen_rc，日志 $dir/rot90.gen.txt）；"
    trim_inputs=$(ls "$trim_dir"/inv-*.pdf "$trim_dir"/inv-*.jpg 2>/dev/null | sort)
    trim_ntot=$(printf '%s\n' "$trim_inputs" | grep -c .)
    trim_dev_list=""
    for f in $trim_inputs; do
      b=$(basename "$f")
      trim_dev_list="$trim_dev_list${trim_dev_list:+,}$dev_in/$b"
      timeout 120 adb -s "$device" push "$f" "$dev_in/$b" > "$dir/push.trim.$b.txt" 2>&1
      [ $? -ne 0 ] && trim_push_note="$trim_push_note push $b 失败;"
      lsha=$(sha256sum "$f" | awk '{print $1}')
      dsha=$(timeout 60 adb -s "$device" shell sha256sum "$dev_in/$b" 2>/dev/null | tr -d '\r' | awk 'NF{print $1; exit}')
      [ "$lsha" != "$dsha" ] && trim_push_note="$trim_push_note $b 设备上 sha $dsha ≠ 本机 $lsha;"
    done
    [ "$trim_ntot" -ne 13 ] && trim_push_note="$trim_push_note 样本共 $trim_ntot 个（要 9 PDF + 4 JPG = 13：基准 8+4 + 1 张 /Rotate 90）"
    # 宿主那把尺：每份 PDF 在 300 dpi 渲一页灰阶（图片源不渲：整张即内容，见 brief §2b A5）
    mkdir -p "$dir/trim300"
    trim_render_note=""
    for f in $trim_inputs; do
      case "$f" in
        *.pdf)
          b=$(basename "$f" .pdf)
          # 上一轮的同名渲染先删（评审 N8）：历史残留会让 glob 拿到 2 份，偶发红不指向真因
          rm -f "$dir/trim300/$b"-*.pgm
          timeout 120 pdftoppm -gray -r 300 -f 1 -l 1 "$f" "$dir/trim300/$b" > "$dir/trimrender.$b.txt" 2>&1
          [ $? -ne 0 ] && trim_render_note="$trim_render_note 渲不了 $b（exit $?，日志 $dir/trimrender.$b.txt）；"
          ;;
      esac
    done
    # 桌面 gs 口径的对照数（brief §2b：只报备两把尺的差，不作断言）
    timeout 300 "$nupcli_bin" --up 4 --paper a4 --order across --margin 4 --trim \
      -o "$dir/trim.linux.pdf" --plan-json "$dir/trim.linux.plan.json" $trim_inputs > "$dir/trim.nupcli.txt" 2>&1
    trim_nup_rc=$?
    WANT_RC=0; WANT_FILES=1
    run_round trim --es input "$trim_dev_list" --ez trim true --ei up 4 --es paper a4 --es order across --es margin 4
    trim_round_note="$round_note"
    python3 - "$dir/plan.trim.json" "$trim_dir" "$dir/trim300" "$trim_nup_rc" \
              "$trim_round_note" "$fresh_note" "$trim_push_note" "$trim_render_note" \
              "$dir/trim.linux.plan.json" <<'PY' >> "$checks_file"
import glob, json, os, re, subprocess, sys

trim_dir, render_dir, nup_rc_raw = sys.argv[2], sys.argv[3], sys.argv[4]
plan_p = sys.argv[1]
round_note, fresh_note, push_note, render_note = sys.argv[5], sys.argv[6], sys.argv[7], sys.argv[8]
linux_p = sys.argv[9]
nup_rc = int(nup_rc_raw)
INK_THRESHOLD = 250          # 宿主那把尺更严（设备侧 235）：淡底纹/浅章都算内容
MIN_MARGIN_PT = 1.0
TOL_SELF = 2.0               # rot90 格 vs rot0 孪生格（同一把尺，只该差在位图取整）
TOL_GS = 3.0                 # rot90 格 vs gs 那把尺：整数 %%BoundingBox 向外取整 ≤1pt/边 + 1mm inset 2.835 vs 2pt 安全带
ROT90_LABEL = "inv-13-rot90.pdf p1"
TWIN_LABEL = "inv-01.pdf p1"  # rot0 孪生：同内容、/Rotate 0 ⇒ 墨迹在页用户空间里与 rot90 那张同一块
problems, evidence = [], []


def pgm_bbox(path):
    """P5 灰阶位图里「像素 <250」的包围盒（含端点）。纯 stdlib：判据不引 PIL/numpy。"""
    data = open(path, "rb").read()
    if data[0:2] != b"P5":
        raise ValueError(f"{path} 不是 P5 PGM")
    idx, tok = 2, []
    while len(tok) < 3:
        while data[idx:idx + 1].isspace():
            idx += 1
        if data[idx:idx + 1] == b"#":
            while data[idx:idx + 1] not in (b"\n", b""):
                idx += 1
            continue
        start = idx
        while not data[idx:idx + 1].isspace():
            idx += 1
        tok.append(int(data[start:idx]))
    idx += 1
    w, h, _mx = tok
    px = data[idx:]
    if len(px) < w * h:
        raise ValueError(f"{path} 像素不足：{len(px)} < {w}×{h}")
    x0, y0, x1, y1 = w, -1, -1, -1
    for y in range(h):
        row = px[y * w:(y + 1) * w]
        lo = next((i for i, v in enumerate(row) if v < INK_THRESHOLD), None)
        if lo is None:
            continue
        hi = len(row) - 1 - next(i for i, v in enumerate(reversed(row)) if v < INK_THRESHOLD)
        if y0 < 0:
            y0 = y
        y1 = y
        x0 = min(x0, lo)
        x1 = max(x1, hi)
    return w, h, (x0, y0, x1, y1)


def page_geometry(path):
    """pdfinfo -box 的 MediaBox + /Rotate（宿主渲图用的就是 MediaBox；样例两份盒相同）。"""
    out = subprocess.run(["pdfinfo", "-box", "-f", "1", "-l", "1", path],
                         capture_output=True, text=True, timeout=60).stdout
    mb = re.search(r"MediaBox:\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)", out)
    if not mb:
        raise ValueError(f"pdfinfo 里没有 MediaBox：{path}")
    rot = re.search(r"Page\s+1\s+rot:\s+(\d+)", out)
    return [float(v) for v in mb.groups()], (int(rot.group(1)) if rot else 0)


def to_page(box, w, h, media, rot):
    """位图像素包围盒（显示方向）→ 页面用户空间（未旋转、y 向上），与设备侧 AppInkTrim 的折算同一条约定。
    位图是**显示方向**（pdftoppm 已按 /Rotate 转好）⇒ 90/270 时它的横轴对应页面的**高**、纵轴对应**宽**，
    所以像素↔pt 的分母跟着换轴（评审 B2：这里原来与设备侧复制了同一个未换轴的算式，而 12 个基准样本的
    pageRotate 全 0 ⇒ 这对判据对 rot 90/270 恒真，换轴错了也看不见）。"""
    bx0, by0, bx1, by1 = media
    pw = bx1 - bx0
    ph = by1 - by0
    swap = rot in (90, 270)
    sx = w / (ph if swap else pw)
    sy = h / (pw if swap else ph)
    u0, v0 = box[0] / sx, box[1] / sy
    u1, v1 = (box[2] + 1) / sx, (box[3] + 1) / sy
    xs, ys = [], []
    for u, v in ((u0, v0), (u1, v0), (u0, v1), (u1, v1)):
        if rot == 90:
            x, y = bx0 + v, by0 + u
        elif rot == 180:
            x, y = bx0 + pw - u, by0 + v
        elif rot == 270:
            x, y = bx0 + pw - v, by0 + ph - u
        else:
            x, y = bx0 + u, by0 + ph - v
        xs.append(x)
        ys.append(y)
    return min(xs), min(ys), max(xs), max(ys)


def jpeg_dims(path):
    b = open(path, "rb").read()
    i = 2
    while i + 9 < len(b):
        if b[i] != 0xFF:
            i += 1
            continue
        m = b[i + 1]
        if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
            return ((b[i + 7] << 8) | b[i + 8], (b[i + 5] << 8) | b[i + 6])
        if m == 0x01 or 0xD0 <= m <= 0xD9:
            i += 2
            continue
        seg = (b[i + 2] << 8) | b[i + 3]
        if seg <= 0:
            break
        i += 2 + seg
    raise ValueError(f"读不出 JPEG 的 SOF：{path}")


if push_note:
    problems.append("push/核对失败：" + push_note)
if render_note:
    problems.append("宿主 300 dpi 渲图失败：" + render_note)
if not os.path.isfile(plan_p):
    problems.append(f"设备 trim 轮 plan 没拉到（{plan_p}）：{round_note}")

sources = sorted(glob.glob(os.path.join(trim_dir, "inv-*.pdf")) + glob.glob(os.path.join(trim_dir, "inv-*.jpg")))
if len(sources) != 13:
    problems.append(f"样本 {len(sources)} 个（要 9 PDF + 4 JPG = 13：基准 12 + 1 张 /Rotate 90）")

plan = None
if not problems:
    try:
        plan = json.load(open(plan_p, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{plan_p} 读不了（{e}）")

if plan is not None:
    by_label = {}
    for sheet in plan.get("sheets") or []:
        for pl in sheet.get("placements") or []:
            by_label[str(pl.get("srcLabel"))] = pl
    if len(by_label) != 13:
        problems.append(f"设备 trim 轮 placements 的 srcLabel 去重后 {len(by_label)} 个（要 13）")
    for path in sources:
        name = os.path.basename(path)
        label = name + " p1"
        pl = by_label.get(label)
        if pl is None:
            problems.append(f"{label}：设备 plan 里没有这一格")
            continue
        dx = float(pl.get("srcOriginXpt"))
        dy = float(pl.get("srcOriginYpt"))
        dw = float(pl.get("srcWidthPt"))
        dh = float(pl.get("srcHeightPt"))
        if name.lower().endswith((".jpg", ".jpeg")):
            # 图片不裁（brief §2b A5）：源矩形必须**就是整张图**（px 当 pt，与 loader 同一口径）
            wpx, hpx = jpeg_dims(path)
            if max(abs(dx), abs(dy), abs(dw - wpx), abs(dh - hpx)) > 1e-6:
                problems.append(
                    f"{label}：图片格被裁了（srcOrigin {dx:.3f},{dy:.3f} / {dw:.3f}×{dh:.3f}pt，"
                    f"整张是 {wpx}×{hpx}pt）——brief §2b：图片输入不裁"
                )
            else:
                evidence.append(f"{label} 整张 {wpx}×{hpx}pt 不裁（原点 0,0）")
            continue
        renders = glob.glob(os.path.join(render_dir, name[:-4] + "-*.pgm"))
        if len(renders) != 1:
            problems.append(f"{label}：宿主 300 dpi 渲图 {len(renders)} 份（要 1）")
            continue
        media, rot = page_geometry(path)
        w, h, box = pgm_bbox(renders[0])
        if box[2] < 0:
            problems.append(f"{label}：宿主 300 dpi 渲图里一个 <{INK_THRESHOLD} 的像素都没有")
            continue
        hx0, hy0, hx1, hy1 = to_page(box, w, h, media, rot)
        margins = (hx0 - dx, hy0 - dy, (dx + dw) - hx1, (dy + dh) - hy1)
        if min(margins) < MIN_MARGIN_PT:
            problems.append(
                f"{label}：设备源矩形越界/贴边（四边余量 {','.join(f'{m:.2f}' for m in margins)}pt，"
                f"要各 ≥{MIN_MARGIN_PT}pt；设备 [{dx:.2f},{dy:.2f} {dw:.2f}×{dh:.2f}] vs 宿主 [{hx0:.2f},{hy0:.2f} {hx1-hx0:.2f}×{hy1-hy0:.2f}]）"
            )
        else:
            evidence.append(
                f"{label} 宿主盒 [{hx0:.2f},{hy0:.2f} {hx1-hx0:.2f}×{hy1-hy0:.2f}] ⊂ 设备 "
                f"[{dx:.2f},{dy:.2f} {dw:.2f}×{dh:.2f}]（四边余量 {','.join(f'{m:.2f}' for m in margins)}pt）"
            )

    # ---- B2 的 rot90 那一格：换轴错了这里必红（12 张基准样本的 pageRotate 全 0，看不出来） ----
    pl90 = by_label.get(ROT90_LABEL)
    pl0 = by_label.get(TWIN_LABEL)
    if pl90 is None:
        problems.append(f"{ROT90_LABEL}：设备 plan 里没有这一格（rot90 样本没进这一轮？）")
    elif int(pl90.get("pageRotate") or 0) != 90:
        problems.append(f"{ROT90_LABEL}：pageRotate={pl90.get('pageRotate')!r}，要 90（派生样本的 /Rotate 没进设备 plan）")
    else:
        media90, _r90 = page_geometry(os.path.join(trim_dir, "inv-13-rot90.pdf"))
        mw, mh = media90[2] - media90[0], media90[3] - media90[1]
        keys = ("srcOriginXpt", "srcOriginYpt", "srcWidthPt", "srcHeightPt")
        d90 = [float(pl90.get(k)) for k in keys]
        if abs(d90[2] - mw) <= 1e-6 and abs(d90[3] - mh) <= 1e-6:
            problems.append(
                f"{ROT90_LABEL}：源矩形还是整页 MediaBox {d90[2]:.2f}×{d90[3]:.2f}pt（裁白边退化了 ⇒ 这一格证明不了换轴）"
            )
        if pl0 is None:
            problems.append(f"{TWIN_LABEL}：设备 plan 里没有 rot0 孪生格 ⇒ 无从对照换轴")
        else:
            d0 = [float(pl0.get(k)) for k in keys]
            diffs = [a - b for a, b in zip(d90, d0)]
            if max(abs(v) for v in diffs) > TOL_SELF:
                problems.append(
                    f"{ROT90_LABEL}：与同内容的 rot0 孪生 {TWIN_LABEL} 不一致（差 {'/'.join(f'{v:+.2f}' for v in diffs)}pt，"
                    f"要各 ≤{TOL_SELF}pt；设备 rot90 [{d90[0]:.2f},{d90[1]:.2f} {d90[2]:.2f}×{d90[3]:.2f}] vs rot0 "
                    f"[{d0[0]:.2f},{d0[1]:.2f} {d0[2]:.2f}×{d0[3]:.2f}]）——/Rotate 只改显示方向，墨迹在页用户空间里不动"
                )
            else:
                evidence.append(
                    f"{ROT90_LABEL} 与 rot0 孪生 {TWIN_LABEL} 逐字段一致（差 {'/'.join(f'{v:+.2f}' for v in diffs)}pt ≤{TOL_SELF}）"
                )
            gs_pl = None
            lin_rot = None
            if os.path.isfile(linux_p):
                try:
                    lin = json.load(open(linux_p, encoding="utf-8"))
                    for s in lin.get("sheets") or []:
                        for p in s.get("placements") or []:
                            if str(p.get("srcLabel")) == TWIN_LABEL:
                                gs_pl = p
                            if str(p.get("srcLabel")) == ROT90_LABEL:
                                lin_rot = p
                except Exception as e:
                    evidence.append(f"gs 旁证读不了（{linux_p}：{e}）")
            if gs_pl is None:
                evidence.append(f"gs 旁证没拿到：{linux_p} 里没有 {TWIN_LABEL} 这一格")
            else:
                g = [float(gs_pl.get(k)) for k in keys]
                gd = [a - b for a, b in zip(d90, g)]
                txt = (
                    f"gs 旁证（rot0 孪生的 gs 盒）：设备 rot90 [{d90[0]:.2f},{d90[1]:.2f} {d90[2]:.2f}×{d90[3]:.2f}] vs "
                    f"[{g[0]:.2f},{g[1]:.2f} {g[2]:.2f}×{g[3]:.2f}]，差 {'/'.join(f'{v:+.2f}' for v in gd)}pt"
                )
                if max(abs(v) for v in gd) > TOL_GS:
                    problems.append(f"{ROT90_LABEL}：{txt}（要各 ≤{TOL_GS}pt）")
                else:
                    evidence.append(txt + f"（≤{TOL_GS}pt）")
            if lin_rot is not None:
                evidence.append(
                    f"桌面 nupcli --trim 对该页本身是旋转盲的（既有债，已登记 backlog）：linux plan 的 {ROT90_LABEL} = "
                    f"[{float(lin_rot['srcOriginXpt']):.2f},{float(lin_rot['srcOriginYpt']):.2f} "
                    f"{float(lin_rot['srcWidthPt']):.2f}×{float(lin_rot['srcHeightPt']):.2f}] ⇒ 只能拿 rot0 孪生格旁证"
                )

detail = (
    f"13 个源逐个核过（宿主 300 dpi、阈值 <{INK_THRESHOLD} 求墨迹盒）：" + "；".join(evidence) +
    f"。口径：PDF 页断言设备 srcOrigin/srcWidth/srcHeight 完整包住宿主盒且四边各 ≥{MIN_MARGIN_PT}pt"
    "（宿主那把尺更严 = 阈值 250 > 设备 235、dpi 300 > 200 ⇒ 这条就是「不许裁掉正常内容」的机械表达）；"
    "图片源不裁（brief §2b A5：整张即内容）⇒ 断言设备源矩形**就等于整张图**（比包住更硬：根本没裁）。"
    f"rot90 那一格另有三条（B2）：pageRotate==90、真的裁了（≠ MediaBox）、与同内容的 rot0 孪生格逐字段 ≤{TOL_SELF}pt"
    f"（/Rotate 只改显示方向，墨迹在页用户空间里不动 ⇒ 换轴一错这四条必红）；gs 那把尺只对 rot0 孪生格做旁证（±{TOL_GS}pt）。"
    f"本轮绑定：{round_note}；新鲜度：{fresh_note}"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}"
)
print(json.dumps({"name": "device_trim_no_content_cut", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_trim_no_content_cut" "S5-P4 §7 裁白边不裁内容腿"

    # ---- 8) device_trim_gain（brief §2b A5 第二条）：trim 开时有赚头 —— minScale ≥ 0.65、等效字号 ≥ 6.0pt、
    #      sheets == 4 / placements == 13（13 = 12 张基准 + B2 那张 /Rotate 90）；桌面 gs 口径的同一组数只贴进 detail 作对照（不作断言）。
    python3 - "$dir/plan.trim.json" "$dir/trim.linux.plan.json" "$trim_nup_rc" "$trim_round_note" "$fresh_note" <<'PY' >> "$checks_file"
import json, os, sys

plan_p, linux_p, nup_rc_raw, round_note, fresh_note = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
nup_rc = int(nup_rc_raw)
MIN_SCALE = 0.65
MIN_FONT_PT = 6.0
BODY_PT = 24.0
problems, evidence = [], []


def read_plan(path, label):
    try:
        return json.load(open(path, encoding="utf-8"))
    except Exception as e:
        problems.append(f"{label}：{path} 读不了（{e}）")
        return None


def numbers(plan):
    sheets = plan.get("sheets") or []
    scales = [float(pl.get("scale")) for s in sheets for pl in (s.get("placements") or [])]
    per_sheet = [min((float(pl.get("scale")) for pl in (s.get("placements") or [])), default=None) for s in sheets]
    return sheets, scales, per_sheet


dev = read_plan(plan_p, "设备 trim 轮 plan")
if dev is not None:
    sheets, scales, per_sheet = numbers(dev)
    placements = sum(len(s.get("placements") or []) for s in sheets)
    if len(sheets) != 4:
        problems.append(f"设备 trim 轮 sheets = {len(sheets)}，要 4（13 页 × up 4）")
    if placements != 13:
        problems.append(f"设备 trim 轮 placements = {placements}，要 13（12 张基准 + 1 张 /Rotate 90）")
    if not scales:
        problems.append("设备 trim 轮没有任何 placement ⇒ minScale 无从判定")
    else:
        mn = min(scales)
        font = BODY_PT * mn
        if mn < MIN_SCALE:
            problems.append(f"设备 trim 轮 minScale = {mn:.6f} < {MIN_SCALE}（裁了白边却没赚到）")
        if font < MIN_FONT_PT:
            problems.append(f"设备 trim 轮等效字号 = {font:.4f}pt < {MIN_FONT_PT}pt")
        evidence.append(
            f"设备 plan（trim 开）：sheets={len(sheets)} / placements={placements} / minScale={mn:.6f}（要 ≥{MIN_SCALE}）/ "
            f"等效字号={font:.4f}pt（24pt 口径，要 ≥{MIN_FONT_PT}pt）/ 逐版 minScale={['%.6f' % v if v is not None else 'null' for v in per_sheet]}"
        )

# 桌面 gs 口径的对照：只报备两把尺的差（brief §2b 明确「不作断言」）
ref_text = f"桌面 gs 口径参照没跑出来（nupcli exit {nup_rc}，日志 tmp/S5-P4/trim.nupcli.txt）"
if nup_rc == 0 and os.path.isfile(linux_p):
    try:
        lin = json.load(open(linux_p, encoding="utf-8"))
        lsheets, lscales, lper = numbers(lin)
        if lscales:
            lmn = min(lscales)
            ref_text = (
                f"桌面 gs 口径（--trim，不作断言）：sheets={len(lsheets)} / placements={sum(len(s.get('placements') or []) for s in lsheets)} / "
                f"minScale={lmn:.6f} / 等效字号={BODY_PT * lmn:.4f}pt / 逐版={['%.6f' % v if v is not None else 'null' for v in lper]}"
            )
    except Exception as e:
        ref_text = f"桌面 gs 口径参照读不了（{e}）"

detail = (
    "；".join(evidence) + f"。{ref_text}。"
    "口径：这条只问「裁了有没有赚到」（brief §2b 的数不许放宽）；「有没有裁掉内容」由 device_trim_no_content_cut 用"
    "宿主 300 dpi / 阈值 250 的尺兜底，两条一起才允许设备 trim 上桌。"
    f"本轮绑定：{round_note}；新鲜度：{fresh_note}"
    if not problems else "红：" + " ｜ ".join(problems) + f"；已核出的证据：{'；'.join(evidence)}。{ref_text}"
)
print(json.dumps({"name": "device_trim_gain", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "device_trim_gain" "S5-P4 §8 裁白边收益腿"
  fi

  # ---- 9) gate_contract（brief §6 #9 + §2b）：EXPECTED_S5P4 恰 8 名且与发射集合相等；skipped 在本分支算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S5P4 = {
    "s4p3_gate", "device_image_passthrough", "device_mixed_parity", "device_preset_button", "photo_dpi_hint",
    "device_image_other_formats", "device_trim_no_content_cut", "device_trim_gain",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S5P4) - set(names))
extra = sorted(set(names) - set(EXPECTED_S5P4))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S5P4)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S5P4)} + 1 = {len(names) + 1} 条（brief §6 抬头 + §2b 的「8 名 + gate_contract = 9 条发射」）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（零调用 add_skipped，"
              "brief §6 抬头：设备不在 = 红）。口径：这九条守的是「JPEG 直嵌不重编码 + 其它格式无损重嵌（比像素） + "
              "12 文件混排与桌面逐字段一致 + 模板解析与显式优先 + 照片 dpi 提示只提示不阻断 + 设备侧裁白边不裁掉内容且确有收益 + S4 那条链没被本轮改动打断」；"
              "纸面对不对由用户目视（brief §8 #7）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S5P4)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S5P4) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S5-P4 §6 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

# ================================================================ S6-P5a 分支（docs/briefs/S6-P5a.md §4 + 主会话裁定）
# 3 名 + gate_contract = 4 发射、零 skipped（brief §4 抬头：设备/纸都不在判据里 ⇒ 没有任何可 skip 的腿）。
#   1 ui_icon_set          纯静态：文件清单 + PNG IHDR 逐档尺寸 + monochrome + 资源引用真实存在 + manifest 两行
#   2 ui_apk_icon          真构建 :app:assembleDebug（timeout 包单条）→ unzip -l 数 5 档 mipmap →
#                          aapt2 dump badging 的 application-icon-* 指向 ic_launcher 且非空
#   3 ui_critical_strings  回归：三条 UI 文案逐字仍在 + debug-input / SelfTestReceiver 引用仍在
#                          （防改 UI 时手抖把 D8/自检入口删掉）
# 注入格（brief §4.1）：删 monochrome 行 / xxxhdpi PNG 换 144px ⇒ 期望红集合都只有 {ui_icon_set}
# （构建腿对这两种注入都不红：缺 monochrome 的 adaptive-icon 仍合法、尺寸错只伤静态判据）。
if [ "$sprint" = "S6-P5a" ]; then
  GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-900}
  dir=tmp/S6-P5a
  mkdir -p "$dir"
  apk=app/build/outputs/apk/debug/app-debug.apk
  gradle_log=$dir/assemble.log
  badging_log=$dir/badging.txt

  # ---- 1) ui_icon_set（brief §4 #1：①文件全在 ②IHDR 逐档 48/72/96/144/192 ③monochrome ④引用真实 ⑤manifest 两行）
  python3 - <<'PY' >> "$checks_file"
import json, os, re, struct

problems, evidence = [], []
RES = "app/src/main/res"

# ① 文件清单（brief §2 交付物表的全部行 + 生成脚本层）
TIERS = [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)]
required = [
    f"{RES}/mipmap-anydpi-v26/ic_launcher.xml",
    f"{RES}/mipmap-anydpi-v26/ic_launcher_round.xml",
    f"{RES}/drawable/ic_launcher_foreground.xml",
    f"{RES}/drawable/ic_launcher_monochrome.xml",
    f"{RES}/values/colors.xml",
    f"{RES}/values-night/colors.xml",
    "tools/icon/ic_launcher_foreground.svg",
    "tools/icon/ic_launcher_monochrome.svg",
    "tools/gen-icon.sh",
]
for suffix, _px in TIERS:
    required += [f"{RES}/mipmap-{suffix}/ic_launcher.png", f"{RES}/mipmap-{suffix}/ic_launcher_round.png"]
missing = [p for p in required if not os.path.isfile(p)]
if missing:
    problems.append("缺文件：" + "、".join(missing))

# ② PNG 逐档读 IHDR（struct.unpack，不猜；_round 同样）
sizes = {}
for suffix, want in TIERS:
    for name in ("ic_launcher.png", "ic_launcher_round.png"):
        p = f"{RES}/mipmap-{suffix}/{name}"
        try:
            head = open(p, "rb").read(24)
            assert head[:8] == b"\x89PNG\r\n\x1a\n", f"{p} 不是 PNG"
            w, h = struct.unpack(">II", head[16:24])
            sizes[f"{suffix}/{name}"] = (w, h)
            if (w, h) != (want, want):
                problems.append(f"{p}: IHDR {w}×{h} ≠ {want}×{want}")
        except Exception as e:
            problems.append(f"{p}: 读 IHDR 失败（{e}）")
if not problems or all("IHDR" not in x and "缺文件" not in x for x in problems):
    evidence.append("IHDR 实到：" + "，".join(f"{k}={v[0]}px" for k, v in sizes.items()))

# ③+④ 两份 anydpi-v26 XML：都含 monochrome；foreground/background/monochrome 指向的资源真实存在
def read(p):
    try:
        return open(p, encoding="utf-8").read()
    except OSError as e:
        problems.append(f"{p}: 读不了（{e}）")
        return ""

for xml_name in ("ic_launcher.xml", "ic_launcher_round.xml"):
    p = f"{RES}/mipmap-anydpi-v26/{xml_name}"
    txt = read(p)
    if not txt:
        continue
    # 判「<monochrome 元素行在不在」而不是裸词 "monochrome"：注释里提一嘴不算图层（注入格 a 实测裸词会假绿）
    if "<monochrome" not in txt:
        problems.append(f"{p}: 没有 <monochrome> 图层元素（API 33+ 主题图标会失效）")
    for ref in re.findall(r'android:drawable="@drawable/([^"]+)"', txt):
        if not os.path.isfile(f"{RES}/drawable/{ref}.xml"):
            problems.append(f"{p}: 引用 @drawable/{ref} 但 {RES}/drawable/{ref}.xml 不存在")
    for ref in re.findall(r'android:drawable="@color/([^"]+)"', txt):
        found = any(re.search(rf'<color name="{re.escape(ref)}"', read(f"{RES}/{d}/colors.xml"))
                    for d in ("values", "values-night") if os.path.isfile(f"{RES}/{d}/colors.xml"))
        if not found:
            problems.append(f"{p}: 引用 @color/{ref} 但 values(-night)/colors.xml 里没有这个名字")

# ⑤ manifest 两行（逐字）
man = read("app/src/main/AndroidManifest.xml")
for line in ('android:icon="@mipmap/ic_launcher"', 'android:roundIcon="@mipmap/ic_launcher_round"'):
    if line not in man:
        problems.append(f"AndroidManifest.xml 缺逐字行 {line}")

detail = (
    "；".join(evidence) +
    f"。口径：交付物 {len(required)} 个文件全在；5 档 ×2 共 {len(sizes)} 张 PNG 的 IHDR 逐档 == 48/72/96/144/192；"
    "两份 anydpi-v26 XML 都含 monochrome 且 foreground/background/monochrome 引用的资源文件真实存在；"
    "manifest 含 icon/roundIcon 两行（brief §4 #1）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_icon_set", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_icon_set" "S6-P5a §1 图标资产块"

  # ---- 2) ui_apk_icon（brief §4 #2：真构建 rc=0 → APK 里数到 5 档 mipmap → badging 的 application-icon-* 非空且指向 ic_launcher）
  if ! command -v java > /dev/null 2>&1 || [ ! -x ./gradlew ] || ! command -v timeout > /dev/null 2>&1; then
    add_check "ui_apk_icon" "false" "缺 java / ./gradlew / timeout：构建腿无从判定（本分支不记 skipped）"
  else
    timeout "$GRADLE_TIMEOUT" ./gradlew --console=plain :app:assembleDebug > "$gradle_log" 2>&1
    gradle_rc=$?
    aapt2=""
    if [ -f local.properties ]; then
      sdk=$(grep '^sdk.dir=' local.properties | cut -d= -f2)
      aapt2=$(ls "$sdk"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
    fi
    python3 - "$gradle_rc" "$apk" "$gradle_log" "$aapt2" "$badging_log" <<'PY' >> "$checks_file"
import json, os, re, subprocess, sys, zipfile

gradle_rc, apk, gradle_log, aapt2, badging_log = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
problems, evidence = [], []
if gradle_rc != "0":
    tail = ""
    try:
        tail = open(gradle_log, encoding="utf-8", errors="replace").read()[-200:].replace("\n", " ")
    except OSError:
        pass
    problems.append(f"./gradlew :app:assembleDebug 退出码 {gradle_rc}（日志尾：{tail}）")

if gradle_rc == "0":
    if not os.path.isfile(apk):
        problems.append(f"构建 rc=0 但没有 {apk}")
    else:
        names = zipfile.ZipFile(apk).namelist()
        mip = sorted(n for n in names if re.search(r"res/mipmap-\w+-v4/ic_launcher(_round)?\.png", n))
        tiers = sorted({re.search(r"mipmap-(\w+)-v4", n).group(1) for n in mip})
        if len(mip) != 10 or len(tiers) != 5:
            problems.append(f"APK 里 mipmap PNG 条目 {len(mip)} 个/档位 {tiers}（要 5 档 × 普通+圆 = 10 个）")
        else:
            evidence.append(f"APK 内 mipmap PNG 10 个（档位 {'/'.join(tiers)}，含 anydpi-v26 两份 XML）")
        if not any("mipmap-anydpi-v26/ic_launcher.xml" in n for n in names):
            problems.append("APK 里没有 res/mipmap-anydpi-v26/ic_launcher.xml")

    if not aapt2 or not os.path.isfile(aapt2):
        problems.append("找不到 aapt2（local.properties 的 sdk.dir 下没有 build-tools/*/aapt2）")
    else:
        r = subprocess.run([aapt2, "dump", "badging", apk], capture_output=True, text=True, timeout=120)
        open(badging_log, "w", encoding="utf-8").write(r.stdout)
        if r.returncode != 0:
            problems.append(f"aapt2 dump badging 退出码 {r.returncode}")
        else:
            icons = dict(re.findall(r"application-icon-(\d+):'([^']*)'", r.stdout))
            want = ("160", "240", "320", "480", "640")
            for d in want:
                v = icons.get(d, "")
                if not v:
                    problems.append(f"badging 的 application-icon-{d} 缺失或为空")
                elif "ic_launcher" not in v:
                    problems.append(f"application-icon-{d} = {v}（不指向 ic_launcher）")
            if not problems or all("badging" not in x and "application-icon" not in x for x in problems):
                evidence.append("badging：application-icon-160/240/320/480/640 = " +
                                "、".join(icons.get(d, "空") for d in want) + f"（原文 {badging_log}）")

detail = (
    "；".join(evidence) +
    "。口径：本轮真构建（不带 -q/--rerun-tasks，rc=0 为准）→ APK 条目里数到 5 档 ×2 的 mipmap PNG → "
    "aapt2 dump badging 的 application-icon-160/240/320/480/640 逐档非空且指向 ic_launcher（brief §4 #2；"
    "本机实测这些档位全部解析到 res/mipmap-anydpi-v26/ic_launcher.xml，非空即过）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_apk_icon", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
    guard_segment $? "ui_apk_icon" "S6-P5a §2 APK 图标块"
  fi

  # ---- 3) ui_critical_strings（brief §4 #3：三条文案逐字 + debug-input / SelfTestReceiver 引用仍在）
  python3 - <<'PY' >> "$checks_file"
import json, os

root = "app/src/main"
blobs = {}
for dirpath, _dirs, files in os.walk(root):
    for f in files:
        p = os.path.join(dirpath, f)
        try:
            blobs[p] = open(p, encoding="utf-8", errors="replace").read()
        except OSError:
            pass

want = ["打印（系统打印服务）", "选文件", "发票（up=4 · A4 · →↓）", "debug-input", "SelfTestReceiver"]
problems, evidence = [], []
for s in want:
    hits = [p for p, t in blobs.items() if s in t]
    if not hits:
        problems.append(f"{root} 内找不到逐字串 {s!r}")
    else:
        evidence.append(f"{s!r} 在 {len(hits)} 个文件（例 {hits[0]}）")

detail = (
    "；".join(evidence) +
    "。口径：回归判据（不是新功能）——三条 UI 文案逐字仍在 + debug-input / SelfTestReceiver 的引用仍在，"
    "防 P5b/P5c 改 UI 时手抖把 D8/自检入口删掉（brief §4 #3）"
    if not problems else "红：" + " ｜ ".join(problems)
)
print(json.dumps({"name": "ui_critical_strings", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_critical_strings" "S6-P5a §3 关键串回归块"

  # ---- 4) gate_contract（brief §4 #4）：EXPECTED_S6P5A 恰 3 名且 == 发射集合；skipped 算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S6P5A = {"ui_icon_set", "ui_apk_icon", "ui_critical_strings"}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S6P5A) - set(names))
extra = sorted(set(names) - set(EXPECTED_S6P5A))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S6P5A)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S6P5A)} + 1 = {len(names) + 1} 条（brief §4 抬头：3 名 + gate_contract = 4 发射）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（零调用 add_skipped）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S6P5A)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S6P5A) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S6-P5a §4 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi

if [ "$sprint" = "S6-P5b" ]; then
  dir=tmp/S6-P5b
  mkdir -p "$dir"

  # ---- 1) ui_theme_wired（brief §4 #1：三文件存在 + MainActivity 调用点 + light/dark 各 ≥8 token + 不启 dynamicColor）
  python3 - <<'PY' >> "$checks_file"
import json, os, re

problems, evidence = [], []
THEME_DIR = "app/src/main/kotlin/com/networkprint/app/ui/theme"
theme_files = [f"{THEME_DIR}/{n}.kt" for n in ("Color", "Type", "Theme")]
blobs = {}
for p in theme_files:
    if not os.path.isfile(p):
        problems.append(f"{p} 不存在（brief §2.1 要求三个新文件）")
    else:
        blobs[p] = open(p, encoding="utf-8").read()
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
main_txt = open(main_p, encoding="utf-8").read() if os.path.isfile(main_p) else ""
# trailing-lambda 写法 `NetworkPrintTheme { ... }` 不带括号，所以按「名字 + ( 或 {」查调用点
if not re.search(r"NetworkPrintTheme\s*[({]", main_txt):
    problems.append("MainActivity.kt 里没有 NetworkPrintTheme 调用点（主题没接上）")
else:
    evidence.append("MainActivity.kt 有 NetworkPrintTheme 调用点")
joined = "\n".join(blobs.values())
for fn in ("lightColorScheme", "darkColorScheme"):
    if fn not in joined:
        problems.append(f"theme 文件里没有 {fn}")
def scheme_assign_count(name):
    txt = blobs.get(f"{THEME_DIR}/Theme.kt", "")
    i = txt.find(name + "(")
    if i < 0:
        return -1
    depth, j = 0, i
    while j < len(txt):
        if txt[j] == "(":
            depth += 1
        elif txt[j] == ")":
            depth -= 1
            if depth == 0:
                break
        j += 1
    return len(re.findall(r"\b[a-zA-Z]\w*\s*=", txt[i:j + 1]))
for name in ("lightColorScheme", "darkColorScheme"):
    n = scheme_assign_count(name)
    if n < 8:
        problems.append(f"{name} 的 token 赋值只有 {n} 条（<8）")
    else:
        evidence.append(f"{name} {n} 条 token 赋值（≥8）")
dyn = [p for p, t in list(blobs.items()) + [(main_p, main_txt)]
       if "dynamicLightColorScheme" in t or "dynamicDarkColorScheme" in t]
if dyn:
    problems.append(f"出现 dynamicColor（ui-plan §3.1：关掉 dynamicColor，品牌一致性 > 跟随壁纸）：{dyn}")
else:
    evidence.append("dynamicLightColorScheme/dynamicDarkColorScheme 0 处")

detail = (
    "；".join(evidence) +
    "。口径：ui/theme/{Color,Type,Theme}.kt 三文件存在、MainActivity 用 NetworkPrintTheme、"
    "light/dark 两套 scheme 各 ≥8 个命名 token、全链无 dynamicColor（brief §4 #1）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_theme_wired", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_theme_wired" "S6-P5b §1 主题 token 块"

  # ---- 2) ui_print_button_in_bottom_bar（brief §4 #2：Scaffold.bottomBar 块内有打印按钮，滚动区不再有）
  python3 - <<'PY' >> "$checks_file"
import json, re

def strip_comments(text):
    """KDoc 里提到文案不算按钮本体（与 app_no_geometry 同一口径）；只剥注释，不动代码。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            if "*/" in code:
                code = code.split("*/", 1)[1]
                in_block = False
            else:
                code = ""
        while "/*" in code:
            before, after = code.split("/*", 1)
            if "*/" in after:
                code = before + after.split("*/", 1)[1]
            else:
                code = before
                in_block = True
                break
        code = code.split("//", 1)[0]
        out.append(code)
    return "\n".join(out)

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
PRINT_REF = "R.string.print_button"
PRINT_LITERAL = "打印（系统打印服务）"   # 资源名对应的文案只在 strings.xml，这里防的是按钮本体
if "Scaffold(" not in txt:
    problems.append("MainActivity.kt 里没有 Scaffold(")
# 找具名实参 `bottomBar = {`（不是注释里顺嘴提的 bottomBar）
i = txt.find("bottomBar = {")
bottom_slice = ""
if i >= 0:
    k = txt.find("{", i)
    if k >= 0:
        depth, j = 0, k
        while j < len(txt):
            if txt[j] == "{":
                depth += 1
            elif txt[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        bottom_slice = txt[i:j + 1]
if not bottom_slice:
    problems.append("找不到 bottomBar 块（无法判定打印按钮位置）")
else:
    if PRINT_REF in bottom_slice or PRINT_LITERAL in bottom_slice:
        evidence.append("bottomBar 块内有打印按钮（R.string.print_button）")
    else:
        problems.append("bottomBar 块内没有打印按钮（R.string.print_button / 文案字面量都不在）")
outside = txt[:i] + txt[i + len(bottom_slice):] if bottom_slice else txt
stray = [m.start() for m in re.finditer(re.escape(PRINT_REF), outside)] + \
        [m.start() for m in re.finditer(re.escape(PRINT_LITERAL), outside)]
if stray:
    problems.append(f"bottomBar 之外还有 {len(stray)} 处打印按钮引用/文案（防双份/防漏搬，滚动区不许再有）")
else:
    evidence.append("bottomBar 之外 0 处打印按钮引用/文案")

detail = (
    "；".join(evidence) +
    "。口径：Scaffold( 存在；bottomBar 块（大括号配平切片）内含打印按钮；按钮之外的全文（含滚动区）"
    "不再有 R.string.print_button 或「打印（系统打印服务）」字面量 —— D8 的「按钮在屏幕外」由结构解决（brief §4 #2）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_print_button_in_bottom_bar", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_print_button_in_bottom_bar" "S6-P5b §2 打印按钮位置块"

  # ---- 3) ui_strings_verbatim（brief §4 #3：四条契约文案逐字在 strings.xml + 代码无裸字面量 + debug-input/SelfTestReceiver 仍在）
  python3 - <<'PY' >> "$checks_file"
import json, os, re

def strip_comments(text):
    """注释里提到文案不算裸字面量（与 app_no_geometry 同一口径）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            if "*/" in code:
                code = code.split("*/", 1)[1]
                in_block = False
            else:
                code = ""
        while "/*" in code:
            before, after = code.split("/*", 1)
            if "*/" in after:
                code = before + after.split("*/", 1)[1]
            else:
                code = before
                in_block = True
                break
        code = code.split("//", 1)[0]
        out.append(code)
    return "\n".join(out)

problems, evidence = [], []
xml_p = "app/src/main/res/values/strings.xml"
contracts = ["打印（系统打印服务）", "选文件", "发票（up=4 · A4 · →↓）",
             "预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）"]
xml_txt = open(xml_p, encoding="utf-8").read() if os.path.isfile(xml_p) else ""
if not xml_txt:
    problems.append(f"{xml_p} 不存在")
# 只看 <string> 元素的值（剥掉 XML 注释：注释里抄一遍文案不算数，否则改值能假绿）
xml_no_comments = re.sub(r"<!--.*?-->", "", xml_txt, flags=re.S)
values = re.findall(r'<string\s+name="[^"]+"\s*>([^<]*)</string>', xml_no_comments)
for s in contracts:
    if not any(s in v for v in values):
        problems.append(f"strings.xml 的 <string> 值里找不到逐字文案 {s!r}（注释里出现不算）")
# 代码里不再有裸字面量（剥注释后扫全部 app .kt）；「选文件」按完整按钮文案查（前缀短词在别的说明句里合法）
bare = ["打印（系统打印服务）", "发票（up=4 · A4 · →↓）",
        "预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）",
        "选文件（可多选：PDF + 照片 JPG/PNG/WebP）"]
kt_code = []
for dp, _dirs, fs in os.walk("app/src/main"):
    for f in fs:
        if f.endswith(".kt"):
            p = os.path.join(dp, f)
            kt_code.append((p, strip_comments(open(p, encoding="utf-8").read())))
for s in bare:
    hits = [p for p, t in kt_code if s in t]
    if hits:
        problems.append(f"代码里还有裸字面量 {s!r}（例 {hits[0]}）")
main_txt = open("app/src/main/kotlin/com/networkprint/app/MainActivity.kt", encoding="utf-8").read()
for ref in ("R.string.file_pick_button", "R.string.print_button", "R.string.invoice_preset", "R.string.preview_caption"):
    if ref not in main_txt:
        problems.append(f"MainActivity.kt 没有引用 {ref}")
all_blob = "\n".join(t for _p, t in kt_code)
all_blob += main_txt
for s in ("debug-input", "SelfTestReceiver"):
    if s not in all_blob:
        problems.append(f"app 侧找不到 {s} 的引用（防 P5b 改 UI 时手抖删掉 D8/自检入口）")
if not problems:
    evidence.append("四条契约文案逐字在 strings.xml；4 个完整按钮/说明文案在 .kt 代码里 0 命中（走 stringResource）；"
                    "debug-input / SelfTestReceiver 引用仍在")

detail = (
    "；".join(evidence) +
    "。口径：值逐字断言（brief §4 #3）——strings.xml 的 <string> 值（剥注释后）含四条契约文案原文，代码（剥注释后）无对应裸字面量，"
    "MainActivity 走 stringResource；S6-P5a 的 ui_critical_strings 回归口径不变"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_strings_verbatim", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_strings_verbatim" "S6-P5b §3 契约文案块"

  # ---- 4) app_no_geometry（宿主 2026-12-06 裁定 B1-2）：app 侧零几何 + 设备侧真的用 pdfbox-android
  python3 - <<'PY' >> "$checks_file"
import json, os, re

APP = "app/src/main/kotlin"
BUILD = "app/build.gradle.kts"
PDF_DIR = "app/src/main/kotlin/com/networkprint/app/pdf"
MIRROR = ["AppPdfLoader.kt", "AppPdfImposer.kt"]

# 禁词（代码行；注释按 S2-P0 / pdfbox_module 的口径剥掉 —— 那是边界声明，不是用法）
FORBID = [
    (r"72\.0", "pt/mm 常数自己写进 app（:core 的 MM 才是唯一来源）"),
    (r"25\.4", "同上"),
    (r"\bMM\b", "引用 :core 的单位常数 ⇒ app 侧在做 mm→pt 换算"),
    (r"\b(595|841|842|612|792|1008|720)\b", "纸尺寸字面量（纸名→pt 的表只在 :core 的 Papers 里）"),
    (r"\bMath\.", "app 自己算数学"),
    (r"\b(cols|rows)\s*[*/]", "app 自己算网格/格号"),
    (r"[*/]\s*(cols|rows)\b", "同上"),
    (r"\bval +(cellW|cellH|cols|rows|scale|ptPerMm|mmToPt)\b", "app 自己声明几何量（格子/格数/缩放/换算系数）"),
    (r"\b(cellWPt|cellHPt|cols|rows|scale|widthPt|heightPt)[A-Za-z0-9_]* *[*/]", "app 对 plan 的几何做乘除"),
    (r"[*/] *(cellWPt|cellHPt|cols|rows|scale)\b", "同上（反向写法）"),
    (r"java\.awt", "桌面 PDFBox 的 AWT 面：设备运行时里没有这类（实测设备核心库 java/awt 条目 0 个）"),
    (r"javax\.imageio", "同上"),
    (r"org\.apache\.pdfbox", "设备侧不许链接桌面 PDFBox（跑不通 importPageAsForm）"),
    (r"com\.networkprint\.pdfbox", "app 不许 import :pdfbox 模块（那份源码在设备上跑不通）"),
]
REQUIRE = [
    (r"LayoutEngine\.plan\(", "几何必须来自 :core 的 plan()"),
    (r"OneToOnePolicy\.THROW", "1:1 策略必须与 :cli 一致（THROW 才能与 nup.py 的 exit 1 对拍）"),
    (r"com\.tom_roush\.pdfbox", "设备侧必须真的用 pdfbox-android"),
]


def strip_comments(text):
    """注释里的 `org.apache.pdfbox` / `java.awt` 不是用法（与 pdfbox_module 判据同一口径）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            if "*/" in code:
                code = code.split("*/", 1)[1]
                in_block = False
            else:
                code = ""
        while "/*" in code:
            before, after = code.split("/*", 1)
            if "*/" in after:
                code = before + after.split("*/", 1)[1]
            else:
                code = before
                in_block = True
                break
        code = code.split("//", 1)[0]
        out.append(code)
    return "\n".join(out)


problems, evidence = [], []
files = []
for dp, _dirs, fs in os.walk(APP):
    for f in sorted(fs):
        if f.endswith(".kt"):
            files.append(os.path.join(dp, f))
if not files:
    problems.append(f"{APP} 里没有 .kt：app 侧零几何无从判定")
hits_total = 0
for path in files:
    code = strip_comments(open(path, encoding="utf-8").read())
    for pat, why in FORBID:
        for m in re.finditer(pat, code):
            hits_total += 1
            line = code[:m.start()].count("\n") + 1
            problems.append(f"{path}:{line} 命中禁词 /{pat}/ —— {why}")
joined = "\n".join(strip_comments(open(p, encoding="utf-8").read()) for p in files)
for pat, why in REQUIRE:
    if not re.search(pat, joined):
        problems.append(f"app 侧找不到 /{pat}/ —— {why}")
for name in MIRROR:
    p = os.path.join(PDF_DIR, name)
    if not os.path.exists(p):
        problems.append(f"缺 {p}（宿主裁定 B1-1：设备侧的 loader/imposer 要放在 app/src/main/kotlin/com/networkprint/app/pdf/）")
        continue
    head = open(p, encoding="utf-8").read(2000)
    if "语义镜像" not in head:
        problems.append(f"{p} 的头注释没写「语义镜像 :pdfbox 的哪个函数 + 由判据 5/6 抓分歧」（宿主裁定 B1-1）")
# 构建脚本也剥注释：那里的 project(":pdfbox") 出现在「为什么不依赖它」的说明里，不是依赖声明
build = strip_comments(open(BUILD, encoding="utf-8").read()) if os.path.exists(BUILD) else ""
if 'project(":pdfbox")' in build:
    problems.append(f"{BUILD} 还 implementation(project(\":pdfbox\"))：那份在设备上跑不通，设备侧管道是 app 里那两个文件")
if "libs.pdfbox.android" not in build:
    problems.append(f"{BUILD} 没有 implementation(libs.pdfbox.android)：设备侧那份 PDF 管道没有依赖来源")

detail = (
    f"扫 {len(files)} 个 app .kt × {len(FORBID)} 条禁词（注释按 pdfbox_module 的口径剥掉）：0 命中（没有 mm/pt 换算、没有纸尺寸字面量、"
    f"没有格子/缩放算式、没有 java.awt、没有 org.apache.pdfbox）；三个必存在项全在（LayoutEngine.plan( / OneToOnePolicy.THROW / "
    f"com.tom_roush.pdfbox）；{PDF_DIR} 的两个镜像文件都在且头注释写明镜像对象与抓分歧的判据；"
    f"{BUILD} 里 project(\":pdfbox\") 0 处 + libs.pdfbox.android 1 条（设备侧只链 pdfbox-android）。"
    "口径：几何只有一份在 :core，app 只传参数、只搬 plan 的 ctm（宿主裁定 B1-2）"
    if not problems else
    f"红：{len(problems)} 处（实到命中 {hits_total} 条禁词/缺失项）。前 10 条：{problems[:10]}"
)
print(json.dumps({"name": "app_no_geometry", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "app_no_geometry" "S6-P5b §4 app 侧零几何块（与 S3-P2a 同一份禁词表/同一逻辑）"


  # ---- 5) gate_contract（brief §4 #5）：EXPECTED_S6P5B 恰 4 名且 == 发射集合；skipped 算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S6P5B = {"ui_theme_wired", "ui_print_button_in_bottom_bar", "ui_strings_verbatim", "app_no_geometry"}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S6P5B) - set(names))
extra = sorted(set(names) - set(EXPECTED_S6P5B))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S6P5B)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S6P5B)} + 1 = {len(names) + 1} 条（brief §4 抬头：4 名 + gate_contract = 5 发射）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（零调用 add_skipped）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S6P5B)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S6P5B) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S6-P5b §5 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi


# ================================================================ S6-P5c 分支（docs/briefs/S6-P5c.md §4）
# 7 名 + gate_contract = 8 发射、零 skipped（brief §4 抬头；全是静态判据 ⇒ 没有可 skip 的腿）。
#   （第 6/7 名是 2026-12 评审确认的两条真 bug 判据：B1 下拉选完不关 / B2 标题压状态栏。）
#   1 ui_no_fake_selected_button  全 app/src/main/kotlin 不得再有 Button(onClick = { })（空格变体规范化后匹配）；
#                                 且档位/页序/模板的选中状态由 selected 参数表达（selected = 出现 ≥3 次）
#   2 ui_paper_dropdown           ExposedDropdownMenuBox 存在；其块内 DropdownMenuItem( 计数 == 9；
#                                 纸名列表只有一处声明（val PAPER_NAMES == 1 次，块内不得再抄纸名字面量）
#   3 ui_trim_switch              ListItem 块内有 Switch( 且 onCheckedChange 写回 trim；全 app 不再有 Checkbox(
#   4 ui_critical_strings         同 S6-P5a 口径（四条契约文案逐字在 strings.xml + debug-input/SelfTestReceiver
#                                 引用仍在）+ 同 S6-P5b 的 bottomBar 切片逻辑（打印按钮在 bottomBar 块内、滚动区无副本）
#   5 ui_insets_handled           enableEdgeToEdge + bottomBar 切片含 navigationBarsPadding + Scaffold 切片含 contentWindowInsets
#   6 ui_dropdown_closes         9 行 DropdownMenuItem( 逐行都必须同时含 paperMenuExpanded = false 与 copy(paper =
#   7 ui_topbar_status_inset     topBar = { 的括号配平切片内必须出现 statusBarsPadding()（不许全文搜）
if [ "$sprint" = "S6-P5c" ]; then
  # ---- 1) ui_no_fake_selected_button（brief §4 #1）
  python3 - <<'PY' >> "$checks_file"
import json, os, re

def strip_comments(text):
    """剥注释（字符串感知的逐字符扫描）。比 S6-P5a/P5b 的旧版多防两个本仓实测踩过的坑：
    ① 行注释里有 `image/*`（S5-P4 A1 的格式说明）——旧版会把它当块注释开头、吞到下一个 `*/`；
    ② **代码字符串字面量里也有 `image/*`**（picker.launch 的 mime 参数）与 `content://`
      （copyToCache 的报错文案）——只看「在不在注释里」不够，必须跟踪引号状态：
      引号内的 `//` `/*` 都不是注释。计数判据（selected / DropdownMenuItem / Switch）依赖这里不吞代码。
    已知局限：不处理反斜杠转义的引号（本仓代码里没有 \" 写法）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break                      # 行注释：本行剩余全剥
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

problems, evidence = [], []
FAKE = re.compile(r"Button\s*\(\s*onClick\s*=\s*\{\s*\}\s*\)")   # 含 {}/{} 空格变体（OutlinedButton 也命中同一模式）
selected_hits = []
for dp, _dirs, fs in os.walk("app/src/main/kotlin"):
    for f in sorted(fs):
        if not f.endswith(".kt"):
            continue
        p = os.path.join(dp, f)
        code = strip_comments(open(p, encoding="utf-8").read())
        for m in FAKE.finditer(code):
            line = code[:m.start()].count("\n") + 1
            problems.append(f"{p}:{line} 出现假装选中的 {m.group(0)!r}（空 onClick 谎报可点击）")
        selected_hits += [(p, code[:m.start()].count("\n") + 1) for m in re.finditer(r"\bselected\s*=", code)]
if not problems:
    evidence.append(f"全 app/src/main/kotlin 的 Button(onClick = {{ }}) 变体 0 处；selected = 出现 {len(selected_hits)} 次"
                    + "（行号 " + "、".join(f"{os.path.basename(p)}:{ln}" for p, ln in selected_hits) + "）")
if len(selected_hits) < 3:
    problems.append(f"selected = 只出现 {len(selected_hits)} 次（<3：档位/页序/模板三处的选中状态必须由 selected 参数表达）")

detail = (
    "；".join(evidence) +
    "。口径：剥注释后正则 Button\\s*\\(\\s*onClick\\s*=\\s*\\{\\s*\\}\\s*\\) 全仓 0 命中（含 OutlinedButton/空格变体）；"
    "选中状态改由 selected 参数表达（≥3 次）（brief §4 #1）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_no_fake_selected_button", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_no_fake_selected_button" "S6-P5c §1 假装选中块"

  # ---- 2) ui_paper_dropdown（brief §4 #2）
  python3 - <<'PY' >> "$checks_file"
import json, re

def strip_comments(text):
    """剥注释（字符串感知的逐字符扫描）。比 S6-P5a/P5b 的旧版多防两个本仓实测踩过的坑：
    ① 行注释里有 `image/*`（S5-P4 A1 的格式说明）——旧版会把它当块注释开头、吞到下一个 `*/`；
    ② **代码字符串字面量里也有 `image/*`**（picker.launch 的 mime 参数）与 `content://`
      （copyToCache 的报错文案）——只看「在不在注释里」不够，必须跟踪引号状态：
      引号内的 `//` `/*` 都不是注释。计数判据（selected / DropdownMenuItem / Switch）依赖这里不吞代码。
    已知局限：不处理反斜杠转义的引号（本仓代码里没有 \" 写法）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break                      # 行注释：本行剩余全剥
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

def paren_slice(text, anchor):
    """从 anchor（必须带左括号，如 `Foo(`）起：先圆括号配平，再把紧跟的尾随 `{ ... }` 块并进来。
    为什么必须并尾随块：Kotlin 的 content lambda 写在圆括号**外面**
    （`ExposedDropdownMenuBox(...) { ... DropdownMenuItem ... }`），只切圆括号会把 9 个菜单项全切在块外
    ——实测踩过（计数 0）。锚点不带括号会命中 import 行——也实测踩过。"""
    i = text.find(anchor)
    if i < 0:
        return ""
    k = text.find("(", i)
    if k < 0:
        return ""
    depth, j = 0, k
    while j < len(text):
        if text[j] == "(":
            depth += 1
        elif text[j] == ")":
            depth -= 1
            if depth == 0:
                break
        j += 1
    end = j + 1
    m = text.find("{", end - 1)          # 闭括号后紧跟的尾随块（没有就维持圆括号切片）
    if 0 <= m and (m == end or text[end:m].strip() == ""):
        depth, q = 0, m
        while q < len(text):
            if text[q] == "{":
                depth += 1
            elif text[q] == "}":
                depth -= 1
                if depth == 0:
                    end = q + 1
                    break
            q += 1
    return text[i:end]

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
if "ExposedDropdownMenuBox" not in txt:
    problems.append("MainActivity.kt 里没有 ExposedDropdownMenuBox（纸名又摊回平铺了？）")
block = paren_slice(txt, "ExposedDropdownMenuBox(")
n_items = block.count("DropdownMenuItem(")
if not block:
    problems.append("找不到 ExposedDropdownMenuBox 块（无法数 DropdownMenuItem）")
elif n_items != 9:
    problems.append(f"ExposedDropdownMenuBox 块内 DropdownMenuItem( 计数 = {n_items}（应 == 9）")
else:
    evidence.append(f"ExposedDropdownMenuBox 块内 DropdownMenuItem( == 9")
# 纸名列表只在一处声明：val PAPER_NAMES 恰 1 次；且块内不得再抄纸名字面量（layout-spec §0.1 的 9 个名字）
decls = re.findall(r"\bval\s+PAPER_NAMES\b", txt)
if len(decls) != 1:
    problems.append(f"val PAPER_NAMES 声明出现 {len(decls)} 次（应恰 1 次：纸名列表只在一处定义）")
else:
    evidence.append("val PAPER_NAMES 声明恰 1 次（唯一权威 = :core 的 Papers.byName）")
PAPER_NAMES = ["a4", "a5", "a6", "b5", "b6", "letter", "legal", "executive", "16k"]
if block:
    copied = [n for n in PAPER_NAMES if f'"{n}"' in block]
    if copied:
        problems.append(f"下拉块内抄了纸名字面量 {copied}（纸名只能从 PAPER_NAMES 取）")
    else:
        evidence.append("下拉块内 0 处纸名字面量")

detail = (
    "；".join(evidence) +
    "。口径：ExposedDropdownMenuBox 存在；圆括号配平切片内 DropdownMenuItem( 计数 == 9；"
    "val PAPER_NAMES 声明 == 1 次且块内无纸名字面量（brief §4 #2）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_paper_dropdown", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_paper_dropdown" "S6-P5c §2 纸名下拉块"

  # ---- 3) ui_trim_switch（brief §4 #3）
  python3 - <<'PY' >> "$checks_file"
import json, os, re

def strip_comments(text):
    """剥注释（字符串感知的逐字符扫描）。比 S6-P5a/P5b 的旧版多防两个本仓实测踩过的坑：
    ① 行注释里有 `image/*`（S5-P4 A1 的格式说明）——旧版会把它当块注释开头、吞到下一个 `*/`；
    ② **代码字符串字面量里也有 `image/*`**（picker.launch 的 mime 参数）与 `content://`
      （copyToCache 的报错文案）——只看「在不在注释里」不够，必须跟踪引号状态：
      引号内的 `//` `/*` 都不是注释。计数判据（selected / DropdownMenuItem / Switch）依赖这里不吞代码。
    已知局限：不处理反斜杠转义的引号（本仓代码里没有 \" 写法）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break                      # 行注释：本行剩余全剥
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

def paren_slice(text, anchor):
    i = text.find(anchor)
    if i < 0:
        return ""
    k = text.find("(", i)
    if k < 0:
        return ""
    depth, j = 0, k
    while j < len(text):
        if text[j] == "(":
            depth += 1
        elif text[j] == ")":
            depth -= 1
            if depth == 0:
                break
        j += 1
    return text[i:j + 1]

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
li = paren_slice(txt, "ListItem(")
if not li:
    problems.append("MainActivity.kt 里没有 ListItem（裁白边行没换成 ListItem + Switch？）")
else:
    if "Switch(" not in li:
        problems.append("ListItem 块内没有 Switch(")
    if "onCheckedChange" not in li:
        problems.append("ListItem 块内没有 onCheckedChange")
    elif "trim" not in li.split("onCheckedChange", 1)[1]:
        problems.append("onCheckedChange 之后看不到 trim（开关没写回 trim）")
    if "Switch(" in li and "onCheckedChange" in li and "trim" in li:
        evidence.append("ListItem 块内有 Switch( 且 onCheckedChange 写回 trim")
# 全 app 不再有 Checkbox(（P5c 前的实现形态）
checkbox_hits = []
for dp, _dirs, fs in os.walk("app/src/main/kotlin"):
    for f in sorted(fs):
        if not f.endswith(".kt"):
            continue
        p = os.path.join(dp, f)
        code = strip_comments(open(p, encoding="utf-8").read())
        if "Checkbox(" in code:
            checkbox_hits.append(p)
if checkbox_hits:
    problems.append(f"还有 Checkbox(（例 {checkbox_hits[0]}）：裁白边必须是 Switch")
else:
    evidence.append("全 app/src/main/kotlin 的 Checkbox( 0 处")

detail = (
    "；".join(evidence) +
    "。口径：ListItem 圆括号配平切片内含 Switch( / onCheckedChange / trim；全 app 剥注释后 Checkbox( 0 命中（brief §4 #3）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_trim_switch", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_trim_switch" "S6-P5c §3 裁白边开关块"

  # ---- 4) ui_insets_handled（宿主 D-1，2026-12-08 追加裁定：targetSdk 36 强制 edge-to-edge 的三处配套）
  python3 - <<'PY' >> "$checks_file"
import json

def strip_comments(text):
    """剥注释（字符串感知版，与本分支其它判据同一份）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

def paren_slice(text, anchor):
    """从 anchor（带左括号）起圆括号配平，并把紧跟的尾随 `{ ... }` content lambda 并进来。"""
    i = text.find(anchor)
    if i < 0:
        return ""
    k = text.find("(", i)
    if k < 0:
        return ""
    depth, j = 0, k
    while j < len(text):
        if text[j] == "(":
            depth += 1
        elif text[j] == ")":
            depth -= 1
            if depth == 0:
                break
        j += 1
    end = j + 1
    m = text.find("{", end - 1)
    if 0 <= m and (m == end or text[end:m].strip() == ""):
        depth, q = 0, m
        while q < len(text):
            if text[q] == "{":
                depth += 1
            elif text[q] == "}":
                depth -= 1
                if depth == 0:
                    end = q + 1
                    break
            q += 1
    return text[i:end]

def brace_slice(text, anchor):
    """从 anchor（如 `bottomBar = {`）的左花括号起配平切片（S6-P5b §2 同一口径）。"""
    i = text.find(anchor)
    if i < 0:
        return ""
    k = text.find("{", i)
    if k < 0:
        return ""
    depth, j = 0, k
    while j < len(text):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                break
        j += 1
    return text[i:j + 1]

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
# ① enableEdgeToEdge()
if "enableEdgeToEdge()" not in txt:
    problems.append("MainActivity.kt 没有 enableEdgeToEdge()（targetSdk 36 强制 edge-to-edge，app 不处理 = 系统刷 scrim 灰条）")
else:
    evidence.append("MainActivity 有 enableEdgeToEdge()")
# ② bottomBar 切片内含 navigationBarsPadding() 或 WindowInsets.navigationBars
bottom = brace_slice(txt, "bottomBar = {")
if not bottom:
    problems.append("找不到 bottomBar 块")
elif "navigationBarsPadding()" in bottom or "WindowInsets.navigationBars" in bottom:
    evidence.append("bottomBar 块内有 navigationBarsPadding()/WindowInsets.navigationBars")
else:
    problems.append("bottomBar 块内没有 navigationBarsPadding()/WindowInsets.navigationBars（按钮会被导航区盖住）")
# ③ Scaffold( 切片内含 contentWindowInsets
scaffold = paren_slice(txt, "Scaffold(")
if not scaffold:
    problems.append("找不到 Scaffold( 块")
elif "contentWindowInsets" in scaffold:
    evidence.append("Scaffold( 切片内有 contentWindowInsets")
else:
    problems.append("Scaffold( 切片内没有 contentWindowInsets（内容区 inset 策略未显式声明）")

detail = (
    "；".join(evidence) +
    "。口径：宿主 D-1（2026-12-08 追加裁定）——①enableEdgeToEdge() 在 MainActivity；②bottomBar 花括号配平切片内"
    "有 navigationBarsPadding()/WindowInsets.navigationBars；③Scaffold( 切片内有 contentWindowInsets"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_insets_handled", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_insets_handled" "S6-P5c §4 insets 块（宿主 D-1 追加）"

  # ---- 5) ui_critical_strings（brief §4 #4：S6-P5a 口径 + P5b 的 bottomBar 切片逻辑）
  python3 - <<'PY' >> "$checks_file"
import json, os, re

def strip_comments(text):
    """剥注释（字符串感知的逐字符扫描）。比 S6-P5a/P5b 的旧版多防两个本仓实测踩过的坑：
    ① 行注释里有 `image/*`（S5-P4 A1 的格式说明）——旧版会把它当块注释开头、吞到下一个 `*/`；
    ② **代码字符串字面量里也有 `image/*`**（picker.launch 的 mime 参数）与 `content://`
      （copyToCache 的报错文案）——只看「在不在注释里」不够，必须跟踪引号状态：
      引号内的 `//` `/*` 都不是注释。计数判据（selected / DropdownMenuItem / Switch）依赖这里不吞代码。
    已知局限：不处理反斜杠转义的引号（本仓代码里没有 \" 写法）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break                      # 行注释：本行剩余全剥
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

problems, evidence = [], []
# ① 四条契约文案逐字在 strings.xml 的 <string> 值里（剥 XML 注释，S6-P5b 的口径）
xml_p = "app/src/main/res/values/strings.xml"
contracts = ["打印（系统打印服务）", "选文件", "发票（up=4 · A4 · →↓）",
             "预览（这一轮 out.pdf 的第 1 页；打印送出去的就是这份字节）"]
xml_txt = open(xml_p, encoding="utf-8").read() if os.path.isfile(xml_p) else ""
if not xml_txt:
    problems.append(f"{xml_p} 不存在")
else:
    xml_no_comments = re.sub(r"<!--.*?-->", "", xml_txt, flags=re.S)
    values = re.findall(r'<string\s+name="[^"]+"\s*>([^<]*)</string>', xml_no_comments)
    for s in contracts:
        if not any(s in v for v in values):
            problems.append(f"strings.xml 的 <string> 值里找不到逐字文案 {s!r}")
    if not problems:
        evidence.append("四条契约文案逐字在 strings.xml 的 <string> 值里")
# ② debug-input / SelfTestReceiver 引用仍在（防改 UI 时手抖删掉 D8/自检入口）
blob = []
for dp, _dirs, fs in os.walk("app/src/main"):
    for f in fs:
        if f.endswith(".kt"):
            blob.append(open(os.path.join(dp, f), encoding="utf-8").read())
blob = "\n".join(blob)
for s in ("debug-input", "SelfTestReceiver"):
    if s not in blob:
        problems.append(f"app 侧找不到 {s} 的引用")
if not problems or all("debug-input" not in x and "SelfTestReceiver" not in x for x in problems):
    evidence.append("debug-input / SelfTestReceiver 引用仍在")
# ③ 打印按钮在 bottomBar 块内、滚动区无副本（复用 S6-P5b §2 的切片逻辑）
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
PRINT_REF, PRINT_LITERAL = "R.string.print_button", "打印（系统打印服务）"
i = txt.find("bottomBar = {")
bottom_slice = ""
if i >= 0:
    k = txt.find("{", i)
    if k >= 0:
        depth, j = 0, k
        while j < len(txt):
            if txt[j] == "{":
                depth += 1
            elif txt[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        bottom_slice = txt[i:j + 1]
if not bottom_slice:
    problems.append("找不到 bottomBar 块（无法判定打印按钮位置）")
elif PRINT_REF in bottom_slice or PRINT_LITERAL in bottom_slice:
    evidence.append("bottomBar 块内有打印按钮（R.string.print_button）")
else:
    problems.append("bottomBar 块内没有打印按钮")
outside = txt[:i] + txt[i + len(bottom_slice):] if bottom_slice else txt
stray = [m.start() for m in re.finditer(re.escape(PRINT_REF), outside)] + \
        [m.start() for m in re.finditer(re.escape(PRINT_LITERAL), outside)]
if stray:
    problems.append(f"bottomBar 之外还有 {len(stray)} 处打印按钮引用/文案（滚动区不许有副本）")
else:
    evidence.append("bottomBar 之外 0 处打印按钮引用/文案")

detail = (
    "；".join(evidence) +
    "。口径：四条契约文案逐字在 strings.xml（剥注释后按 <string> 值断言）+ debug-input/SelfTestReceiver 引用仍在"
    "（S6-P5a 口径）+ 打印按钮在 Scaffold.bottomBar 块内且滚动区无副本（S6-P5b 切片逻辑）（brief §4 #4）"
    if not problems else "红：" + " ｜ ".join(problems) + ("；已核出的证据：" + "；".join(evidence) if evidence else "")
)
print(json.dumps({"name": "ui_critical_strings", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_critical_strings" "S6-P5c §4 契约文案回归块"

  # ---- 6) ui_dropdown_closes（评审真 bug B1：选完一项菜单不关）：9 行 DropdownMenuItem( 逐行检查
  python3 - <<'PY' >> "$checks_file"
import json, re

def strip_comments(text):
    """剥注释（同本分支其他判据的字符串感知逐字符扫描）。计数依赖这里不吞代码。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
lines = strip_comments(open(main_p, encoding="utf-8").read()).splitlines()
dd_lines = [ln for ln in lines if "DropdownMenuItem(" in ln]
if len(dd_lines) != 9:
    problems.append(f"剥注释后 DropdownMenuItem( 行数 = {len(dd_lines)}（应为 9，无法逐行核对）")
bad = [ln.strip()[:80] for ln in dd_lines if not ("paperMenuExpanded = false" in ln and "copy(paper =" in ln)]
if bad:
    problems.append(f"{len(bad)} 行 DropdownMenuItem 的 onClick 不同时含 paperMenuExpanded = false 与 copy(paper =：{bad}")
if not problems:
    evidence.append("9 行 DropdownMenuItem( 逐行同时含 paperMenuExpanded = false 与 copy(paper =（选完即收菜单）")

detail = (
    "；".join(evidence) +
    "。口径：剥注释后逐行扫 DropdownMenuItem( 行，每行须同时含 paperMenuExpanded = false 与 copy(paper =；不足 9 行全中即红（brief §4 #6）"
    if not problems else "红：" + " ｜ ".join(problems)
)
print(json.dumps({"name": "ui_dropdown_closes", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_dropdown_closes" "S6-P5c §4 下拉收起块（评审 B1）"

  # ---- 7) ui_topbar_status_inset（评审真 bug B2：标题压状态栏）：topBar = { 括号配平切片内须有 statusBarsPadding()
  python3 - <<'PY' >> "$checks_file"
import json

def strip_comments(text):
    """剥注释（同本分支其他判据）。"""
    out, in_block = [], False
    for line in text.splitlines():
        code = line
        if in_block:
            j = code.find("*/")
            if j >= 0:
                code = code[j + 2:]
                in_block = False
            else:
                out.append("")
                continue
        res, i, n = [], 0, len(code)
        in_str, quote = False, ""
        while i < n:
            c = code[i]
            if in_str:
                if c == quote:
                    in_str = False
                res.append(c)
                i += 1
                continue
            if c in ('"', "'"):
                in_str, quote = True, c
                res.append(c)
                i += 1
                continue
            if code.startswith("//", i):
                break
            if code.startswith("/*", i):
                j = code.find("*/", i + 2)
                if j >= 0:
                    i = j + 2
                    continue
                in_block = True
                break
            res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)

problems, evidence = [], []
main_p = "app/src/main/kotlin/com/networkprint/app/MainActivity.kt"
txt = strip_comments(open(main_p, encoding="utf-8").read())
i = txt.find("topBar = {")
top_slice = ""
if i >= 0:
    k = txt.find("{", i)
    if k >= 0:
        depth, j = 0, k
        while j < len(txt):
            if txt[j] == "{":
                depth += 1
            elif txt[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        top_slice = txt[i:j + 1]
if not top_slice:
    problems.append("找不到 topBar = { 块（无法判定状态栏 inset）")
elif "statusBarsPadding()" in top_slice:
    evidence.append("topBar 括号配平切片内有 statusBarsPadding()（edge-to-edge 下标题让位状态栏）")
else:
    problems.append("topBar 切片内没有 statusBarsPadding()（Scaffold 的 topBar 槽不吃 contentWindowInsets ⇒ 标题压状态栏）")

detail = (
    "；".join(evidence) +
    "。口径：topBar = { 起括号配平切片内必须出现 statusBarsPadding()，不许全文搜（brief §4 #7）"
    if not problems else "红：" + " ｜ ".join(problems)
)
print(json.dumps({"name": "ui_topbar_status_inset", "ok": not problems, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "ui_topbar_status_inset" "S6-P5c §4 状态栏 inset 块（评审 B2）"

  # ---- 8) gate_contract：EXPECTED_S6P5C 恰 7 名且 == 发射集合；skipped 算红
  python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys

EXPECTED_S6P5C = {"ui_no_fake_selected_button", "ui_paper_dropdown", "ui_trim_switch", "ui_insets_handled", "ui_critical_strings", "ui_dropdown_closes", "ui_topbar_status_inset"}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S6P5C) - set(names))
extra = sorted(set(names) - set(EXPECTED_S6P5C))
dupes = sorted({n for n in names if names.count(n) > 1})
skipped = sorted({str(c.get("name")) for c in checks if c.get("ok_skipped")})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or skipped or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S6P5C)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"发射总数 = {len(EXPECTED_S6P5C)} + 1 = {len(names) + 1} 条（brief §4 抬头 + 评审追加两条：7 名 + gate_contract = 8 发射）；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）；本分支 skipped 0 条（零调用 add_skipped）")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S6P5C)} 条，实到 {len(names)} 条（发射总数应为 {len(EXPECTED_S6P5C) + 1}，实到 {len(names) + 1}）。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"本分支不许 skipped，实到 {skipped}；" if skipped else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（workflow.md §9.t：判据蒸发必须能被看见）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
  guard_segment $? "gate_contract" "S6-P5c §5 契约守卫自身"

  emit_result "$sprint" "$checks_file"
  exit $?
fi


if [ "$sprint" != "S1-P0" ]; then
  add_check "sprint_id" "false" "verify.sh 目前实现的判据分支：S1-P0 / S2-P0 / S2-P1a / S2-P1b / S2-P1c / S3-P2a / S3-P2b / S4-P3 / S5-P4 / S6-P5a / S6-P5b / S6-P5c（收到 $sprint，没有这一支）"
  emit_result "$sprint" "$checks_file"    # 同样走唯一的输出组装点（审计第 1 条：不许有绕过路径）
  exit $?
fi

# ---------------------------------------------------------------- 1) spec_sections
if [ ! -f "$spec" ]; then
  add_check "spec_sections" "false" "$spec 不存在"
else
  have_i=0; miss_i=""
  for n in 1 2 3 4 5 6 7; do
    if grep -qE "^### I$n\b" "$spec"; then have_i=$((have_i + 1)); else miss_i="$miss_i I$n"; fi
  done
  have_g=0; miss_g=""
  # 这里的 12 不是“用例条数”，而是 **docs/layout-spec.md §8 的章节编号 G1…G12**（docs/ 不许改，
  # S2-P0b §2）；基准 v2 新增的 G13..G19 在 §5 里另有 `golden_case_set` 三方清单守，不在这条里。
  for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if grep -qE "^### G$n\b" "$spec"; then have_g=$((have_g + 1)); else miss_g="$miss_g G$n"; fi
  done
  if [ "$have_i" -eq 7 ] && [ "$have_g" -eq 12 ]; then
    add_check "spec_sections" "true" "I:$have_i/7 G:$have_g/12"
  else
    add_check "spec_sections" "false" "缺${miss_i}${miss_g}（I:$have_i/7 G:$have_g/12）"
  fi
fi

# ---------------------------------------------------------------- 2) golden_baseline_hash
# 判据（brief §6.1）：入库基准的合并哈希必须等于 GOLDEN_BASELINE_SHA。
# 效力 = 锁基准未被编辑（它不看引擎，只看 tests/golden/ 的字节）；必须在任何重生成之前跑。
n_commit_json=$(ls "$golden_dir"/G??.json 2> /dev/null | wc -l)
if [ "$n_commit_json" -ne "$n_cases" ]; then
  add_check "golden_baseline_hash" "false" "$golden_dir/ 有 $n_commit_json 个 G??.json（manifest 有 $n_cases 行），无法取合并哈希"
else
  hash_commit=$(cat "$golden_dir"/G??.json | sha256sum | cut -d' ' -f1)
  if [ "$hash_commit" = "$GOLDEN_BASELINE_SHA" ]; then
    add_check "golden_baseline_hash" "true" "sha256=${hash_commit:0:16}… = 脚本里写死的期望常量（升版链 v1 提交 714a942 → v2 提交 ccbb746 → v3 换 G15，每一步的时间线都早于本判据）→ 入库基准未被编辑"
  else
    add_check "golden_baseline_hash" "false" "sha256=${hash_commit:0:16}… ≠ 期望常量 ${GOLDEN_BASELINE_SHA:0:16}…（基准被手工编辑或被脏引擎洗过；期望值是脚本头部写死的常量（升版链见那里的注释），不许改成当场算出的值）；相对 HEAD 被改动的基准文件：${golden_edited:-git diff 没现形（改动已提交或来自未跟踪文件）}"
  fi
fi

# ---------------------------------------------------------------- 3..11) golden 语义判据（两轨共用同一份）
# 同一份 python 用例块跑两次，入参决定读哪一轨（brief §6.1 golden_semantic_dual_track）：
#   轨① committed = tests/golden/      判据名原样（brief §6 的契约名）＝ 锁基准语义
#   轨② regen     = tmp/golden.regen/  判据名加后缀 @regen              ＝ 锁引擎行为
# 每条 detail 前缀 [入库轨·目录] / [重生成轨·目录]：红在哪一轨一眼可见（汇总见 golden_semantic_dual_track）。
# 这里不写第二份用例命令清单——用例清单的唯一权威是 tools/gen_golden.sh 的 ^gen 行；
# 每一轨只读自己目录里的 manifest.txt（gen_golden.sh 随 GOLDEN_DIR 一起派生的那一份）。
run_golden_semantics() { # $1=golden_dir  $2=track（committed|regen）
  python3 - "$1" "$2" "$spec" "$1/manifest.txt" <<'PY' >> "$checks_file"
import glob, json, os, sys

golden_dir, track, spec, manifest_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
TRACK = {"committed": "入库轨", "regen": "重生成轨"}
if track not in TRACK:                      # 传错轨名不许静默当成入库轨
    raise SystemExit(f"run_golden_semantics：未知轨 {track}")
EXPECT = {  # brief §6：scale 落在这些区间即算过
    "G04": (0.426, 0.428, 0.427),
    "G08": (0.712, 0.714, 0.713),
    "G09": (0.995, 0.997, 0.996),
}
EPS = 1e-6
out = []


def check(name, ok, detail):
    # 入库轨用 brief §6 的契约名（不变）；重生成轨加 @regen 后缀，两轨同一条判据不会互相顶掉
    out.append({"name": name if track == "committed" else f"{name}@{track}",
                "ok": bool(ok), "detail": f"[{TRACK[track]}·{golden_dir}] {detail}"})


def load_case(case):
    path = os.path.join(golden_dir, f"{case}.json")
    if not os.path.isfile(path):
        return None
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception as e:
        # §9.t：读不动上游 JSON 不许崩掉整个语义块（会把它而下的判据一起吞），当作“读不到”递逐条记红
        return {"__unreadable__": str(e)}


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def valid_schema(doc):
    """schema 合法 = 顶层字段在位，且 sheets/placements/cells 的字段在位、ctm 是长度 6 的数值数组。
    这里列全下面所有判据要下标取的键：缺任一个就记红「缺字段」，而不是让下游 `doc[key]` 抽 KeyError
    把同一块里剩下的判据静默吞掉（workflow.md §9.t / BL-12）。"""
    if "__unreadable__" in doc and len(doc) == 1:
        return f"JSON 读不了：{doc['__unreadable__']}"
    for key in ("case", "schema", "sheets", "warnings", "oneToOne", "allowUpscale",
                "marginMm", "gutterMm"):
        if key not in doc:
            return f"缺顶层字段 {key}"
    if not isinstance(doc["sheets"], list) or not isinstance(doc["warnings"], list):
        return "sheets/warnings 不是数组"
    for s in doc["sheets"]:
        for key in ("sheetIndex", "widthPt", "heightPt", "cols", "rows", "landscape",
                    "cellWPt", "cellHPt", "cells", "placements"):
            if key not in s:
                return f"sheet 缺字段 {key}"
        if not isinstance(s["cells"], list) or len(s["cells"]) != s["cols"] * s["rows"]:
            return "cells 不是 cols*rows 的数组"
        for c in s["cells"]:
            for key in ("slot", "x", "y", "w", "h"):
                if key not in c:
                    return f"cells[] 缺字段 {key}"
        for p in s["placements"]:
            for key in ("slot", "pageIndex", "docIndex", "scale", "rotateCw", "pageRotate",
                        "effWidthPt", "effHeightPt", "cell", "rect", "ctm"):
                if key not in p:
                    return f"placement 缺字段 {key}"
            for key in ("slot", "x", "y", "w", "h"):
                if key not in p["cell"]:
                    return f"placement.cell 缺字段 {key}"
            ctm = p["ctm"]
            if not isinstance(ctm, list) or len(ctm) != 6 or not all(num(v) for v in ctm):
                return "ctm 不是长度 6 的数值数组"
            if not isinstance(p["rect"], dict) or any(k not in p["rect"] for k in ("x", "y", "w", "h")):
                return "rect 缺 x/y/w/h"
    return None


def scales(doc):
    return [p["scale"] for s in doc["sheets"] for p in s["placements"]]


def slot_page_seq(doc):
    """每版按**物理格号升序**读出 placement 的 pageIndex（0-based），再按版序拼接。

    slot 本身就是物理格号（layout-spec §2.1），所以这里不需要从 x/y 反推阅读顺序：
    order 的差异直接落在字段上（G01 across = [0,1,2,3]，G02 down = [0,2,1,3]）。"""
    seq = []
    for s in sorted(doc["sheets"], key=lambda s: s["sheetIndex"]):
        seq.extend(p["pageIndex"] for p in sorted(s["placements"], key=lambda p: p["slot"]))
    return seq


# ---- golden_count：清单（manifest）里的每一个都有一个 JSON + 每个 schema 合法
files = sorted(glob.glob(os.path.join(golden_dir, "*.json")))
cases = [os.path.splitext(os.path.basename(f))[0] for f in files]
try:
    want = [ln.split("\t")[0] for ln in open(manifest_path, encoding="utf-8") if ln.strip()]
except OSError as e:
    want = []
docs = {}
if not want:
    check("golden_count", False, f"读不到/空：{manifest_path} —— 没清单就等于不知道应该有几个基准（S2-P0b §R-3）")
elif len(files) != len(want):
    check("golden_count", False, f"{golden_dir}/ 有 {len(files)} 个 JSON，{manifest_path} 要求 {len(want)} 个")
elif sorted(cases) != sorted(want):
    check("golden_count", False, f"基准文件名应等于 {manifest_path} 里的 {' '.join(sorted(want))}，实到 {' '.join(cases)}")
else:
    bad = []
    for case in want:
        doc = load_case(case)
        err = valid_schema(doc) if doc is not None else "读不到"
        if err:
            bad.append(f"{case}:{err}")
        else:
            docs[case] = doc
    if bad:
        check("golden_count", False, "schema 不合法：" + "; ".join(bad))
    else:
        total = sum(len(s["placements"]) for d in docs.values() for s in d["sheets"])
        check("golden_count", True, f"{len(want)}/{len(want)} schema ok（共 {total} 个 placement；清单 {manifest_path}）")

# ---- expected_values：G4 / G8 / G9 的 scale 区间
miss, vals = [], []
for case, (lo, hi, target) in EXPECT.items():
    doc = docs.get(case)
    if not doc:
        miss.append(f"{case}:missing")
        continue
    got = [s.get("minScale") for s in doc["sheets"]] or scales(doc)
    vals.append(f"{case}={got}")
    for g in got:
        if g is None or not (lo <= g <= hi):
            miss.append(f"{case}:{g}∉[{lo},{hi}]")
if miss:
    check("expected_values", False, "; ".join(miss))
else:
    check("expected_values", True, "G4∈[0.426,0.428] G8∈[0.712,0.714] G9∈[0.995,0.997] " + " ".join(vals))

# ---- upscale_cap：G10 的 scale 恰为 1.0 且 allowUpscale=false
doc = docs.get("G10")
if not doc:
    check("upscale_cap", False, "G10 缺失")
elif doc["allowUpscale"] is not False:
    check("upscale_cap", False, "G10.allowUpscale 应为 false")
else:
    got = scales(doc)
    ok = bool(got) and all(abs(v - 1.0) <= EPS for v in got)
    check("upscale_cap", ok, f"allowUpscale=false，scale={got}（要求恰为 1.0）")

# ---- rotate_case：G7 有非零 rotateCw 且 sheet 横向
doc = docs.get("G07")
if not doc:
    check("rotate_case", False, "G07 缺失")
else:
    hits = [s for s in doc["sheets"]
            if any(p["rotateCw"] % 360 != 0 for p in s["placements"])
            and s["widthPt"] > s["heightPt"]]
    detail = " ".join(f"{s['widthPt']}x{s['heightPt']}/rotateCw="
                      f"{sorted({p['rotateCw'] for p in s['placements']})}" for s in doc["sheets"])
    check("rotate_case", bool(hits), f"横向且有非零 rotateCw 的版数={len(hits)}；{detail}")

# ---- order_case（brief §6 2026-12-03 新增，同日裁定改为直读 slot）：
#      G01 across 的 slot→pageIndex = [0,1,2,3]，G02 down = [0,2,1,3]，且两者必须不同
EXPECT_ORDER = {"G01": [0, 1, 2, 3], "G02": [0, 2, 1, 3]}
orders = {c: slot_page_seq(docs[c]) for c in EXPECT_ORDER if c in docs}
missing = [c for c in EXPECT_ORDER if c not in orders]
if missing:
    check("order_case", False, f"缺 {' '.join(missing)}")
else:
    bad = [f"{c}={orders[c]}≠{EXPECT_ORDER[c]}" for c in EXPECT_ORDER
           if orders[c] != EXPECT_ORDER[c]]
    if orders["G01"] == orders["G02"]:
        bad.append("G01 与 G02 的 slot→pageIndex 相同（order 没被验到）")
    if bad:
        check("order_case", False, "slot→pageIndex（按格号升序） " + "; ".join(bad))
    else:
        check("order_case", True,
              f"slot→pageIndex G01={orders['G01']} G02={orders['G02']}"
              "（直读 slot，格号升序；G02 是列主序）")

# ---- g6_per_sheet_solve（decisions.md 2026-12-03 裁定）：不裁剪 + 每版 scale ≤ 各格上限 + 允许版间不同
doc = docs.get("G06")
if not doc:
    check("g6_per_sheet_solve", False, "G06 缺失")
else:
    problems, mins = [], []
    for s in doc["sheets"]:
        mins.append(s.get("minScale"))
        for p in s["placements"]:
            if p.get("fitsInCell") is not True:
                problems.append(f"版{s['sheetIndex']} slot{p['slot']} 越格（被裁剪风险）")
            if p["scale"] > 1.0 + EPS:
                problems.append(f"版{s['sheetIndex']} slot{p['slot']} scale={p['scale']}>1.0")
            extra = (p["rotateCw"] - p["pageRotate"]) % 360
            ew, eh = (p["effWidthPt"], p["effHeightPt"]) if extra in (0, 180) \
                else (p["effHeightPt"], p["effWidthPt"])
            cap = min(p["cell"]["w"] / ew, p["cell"]["h"] / eh)
            if p["scale"] > cap + EPS:
                problems.append(f"版{s['sheetIndex']} slot{p['slot']} scale={p['scale']}>格上限{cap:.6f}")
    distinct = len({round(v, 6) for v in mins})
    if not problems and len(doc["sheets"]) >= 2 and distinct >= 2:
        check("g6_per_sheet_solve", True,
              f"{len(doc['sheets'])} 版独立求解 minScale={mins}（互不相同）；全部 fitsInCell=true")
    else:
        check("g6_per_sheet_solve", False,
              f"minScale={mins} 互不相同数={distinct}；问题：{problems or '无'}")

# ---- last_sheet_no_backfill（layout-spec §6 I6 / §8 G3）：末版不回填、不重排、不借页
doc = docs.get("G03")
if not doc:
    check("last_sheet_no_backfill", False, "G03 缺失")
else:
    sheets = sorted(doc["sheets"], key=lambda s: s["sheetIndex"])
    problems = []
    if len(sheets) != 2:
        problems.append(f"版数={len(sheets)}（G3 应为 2 版）")
    if sheets:
        last = sheets[-1]
        cells_n = last["cols"] * last["rows"]
        if len(last["placements"]) != 1:
            problems.append(f"末版 placement 数={len(last['placements'])}（应恰好 1 个）")
        for p in last["placements"]:
            if p["slot"] != 0:
                problems.append(f"末版 placement 的 slot={p['slot']}（应 0：末版从左上格开始）")
            if p["pageIndex"] != 4:
                problems.append(f"末版 placement 的 pageIndex={p['pageIndex']}（应 4，0-based 第 5 页）")
        occupied = sorted({p["slot"] for p in last["placements"]})
        if occupied != [0]:
            problems.append(f"末版占用的格={occupied}（应只占格 0，其余格必须空）")
        if cells_n != 4:
            problems.append(f"末版格子数={cells_n}（应 4，以便断言其余 3 格为空）")
        if len(last["cells"]) != cells_n:
            problems.append(f"末版 cells 长度={len(last['cells'])} ≠ cols*rows={cells_n}")
        # 不许从别的版借页：各版 pageIndex 互不相交，且并集正好是 0..4（每页恰好放一次）
        seq = [p["pageIndex"] for s in sheets for p in s["placements"]]
        if len(seq) != len(set(seq)):
            problems.append(f"pageIndex 有重复（借页或重复放置）：{sorted(seq)}")
        if sorted(seq) != [0, 1, 2, 3, 4]:
            problems.append(f"全任务 pageIndex 集={sorted(seq)}（应为 0..4 共 5 页）")
    if problems:
        check("last_sheet_no_backfill", False, "; ".join(problems))
    else:
        check("last_sheet_no_backfill", True,
              "G03 第二版只有 1 个 placement（slot=0、pageIndex=4 0-based），其余 3 格为空；"
              "两版 pageIndex 无交集且并集 = 0..4（没从别的版借页、没回填）")

# ---- one_to_one_case（layout-spec §9.5-3 / §11-9，G11）：1:1 放不下不许静默缩放
doc = docs.get("G11")
if not doc:
    check("one_to_one_case", False, "G11 缺失")
else:
    problems = []
    if doc["oneToOne"] is not True:
        problems.append(f"oneToOne={doc['oneToOne']}（应 true）")
    warns = doc["warnings"]
    if not warns:
        problems.append("warnings 为空（1:1 放不下必须记录，不许静默）")
    for key in ("code", "severity", "pageIndex", "srcLabel", "message"):
        if not all(key in w for w in warns):
            problems.append(f"warning 缺字段 {key}（§7.2 最小契约）")
    bad = [(s["sheetIndex"], p["slot"], p["scale"])
           for s in doc["sheets"] for p in s["placements"]
           if abs(p["scale"] - 1.0) > EPS]
    if bad:
        problems.append(f"存在 scale ≠ 1.0 的 placement（静默缩放，违 I3/FR-221）：{bad}")
    if not doc["sheets"]:
        problems.append("sheets 为空")
    if problems:
        check("one_to_one_case", False, "; ".join(problems))
    else:
        scales_ = scales(doc)
        codes = sorted({w["code"] for w in warns})
        check("one_to_one_case", True,
              f"G11 oneToOne=true；warnings={len(warns)} 条 code={codes}；"
              f"全部 {len(scales_)} 个 placement scale=1.0（无静默缩放）")

# ---- rect_slot_formula（2026-12-03 裁定新增）：slot 与格子几何必须互相锁死，
#      防止“slot 与 x/y 各自错但互相自洽”。对每个 sheet / 每个 placement：
#        cellW = (sheetW − 2·margin − (cols−1)·gutter)/cols（cellH 同理）
#        x = margin + (slot % cols)·(cellW + gutter)
#        y = sheetH − margin − (⌊slot/cols⌋ + 1)·cellH
MM = 72.0 / 25.4                      # layout-spec §0.1
TOL = 1e-5                            # r6 量化是 5e-7；x 累加 cols 次，留 1e-5
if len(docs) != len(want):
    check("rect_slot_formula", False, f"基准不全（{len(docs)}/{len(want)}），无法检查 slot↔几何")
else:
    problems, placements_checked, cells_checked = [], 0, 0
    for case in want:
        doc = docs[case]
        margin = doc["marginMm"] * MM
        gutter = doc["gutterMm"] * MM
        for s in doc["sheets"]:
            cols, rows, si = s["cols"], s["rows"], s["sheetIndex"]
            n = cols * rows
            cellW = (s["widthPt"] - 2 * margin - (cols - 1) * gutter) / cols
            cellH = (s["heightPt"] - 2 * margin - (rows - 1) * gutter) / rows
            if abs(s["cellWPt"] - cellW) > TOL or abs(s["cellHPt"] - cellH) > TOL:
                problems.append(f"{case} 版{si}: cellWPt/HPt="
                                f"{s['cellWPt']}x{s['cellHPt']} ≠ 公式 {cellW:.6f}x{cellH:.6f}")
            seen = set()
            for k, c in enumerate(s["cells"]):
                cells_checked += 1
                if c["slot"] != k:
                    problems.append(f"{case} 版{si}: cells[{k}].slot={c['slot']}（应为物理格号 {k}）")
                seen.add(c["slot"])
                ex = margin + (k % cols) * (cellW + gutter)
                ey = s["heightPt"] - margin - (k // cols + 1) * cellH
                if (abs(c["x"] - ex) > TOL or abs(c["y"] - ey) > TOL
                        or abs(c["w"] - cellW) > TOL or abs(c["h"] - cellH) > TOL):
                    problems.append(f"{case} 版{si} cells[{k}]: (x,y,w,h)="
                                    f"({c['x']}, {c['y']}, {c['w']}, {c['h']}) ≠ 公式 "
                                    f"({ex:.6f}, {ey:.6f}, {cellW:.6f}, {cellH:.6f})")
            if seen != set(range(n)):
                problems.append(f"{case} 版{si}: cells 的 slot 不是 0..{n - 1}（{sorted(seen)}）")
            for p in s["placements"]:
                slot = p["slot"]
                placements_checked += 1
                if not isinstance(slot, int) or not 0 <= slot < n:
                    problems.append(f"{case} 版{si}: placement slot={slot} 不在 0..{n - 1}")
                    continue
                ex = margin + (slot % cols) * (cellW + gutter)
                ey = s["heightPt"] - margin - (slot // cols + 1) * cellH
                cell = p["cell"]
                if cell["slot"] != slot:
                    problems.append(f"{case} 版{si}: slot{slot} 的 cell.slot={cell['slot']}")
                if (abs(cell["x"] - ex) > TOL or abs(cell["y"] - ey) > TOL
                        or abs(cell["w"] - cellW) > TOL or abs(cell["h"] - cellH) > TOL):
                    problems.append(f"{case} 版{si} slot{slot}: cell=("
                                    f"{cell['x']}, {cell['y']}, {cell['w']}, {cell['h']}) ≠ 公式 "
                                    f"({ex:.6f}, {ey:.6f}, {cellW:.6f}, {cellH:.6f})")
    if problems:
        check("rect_slot_formula", False,
              f"{len(problems)} 处不符：" + "; ".join(problems[:5]))
    else:
        check("rect_slot_formula", True,
              f"{placements_checked} 个 placement + {cells_checked} 个 cell 均满足 "
              f"x=margin+(slot%cols)·(cellW+gutter)、y=sheetH−margin−(⌊slot/cols⌋+1)·cellH"
              f"（容差 {TOL}）")

for c in out:
    print(json.dumps(c, ensure_ascii=False))
PY
  local block_rc=$? want="" n
  for n in golden_count expected_values upscale_cap rotate_case order_case g6_per_sheet_solve \
            last_sheet_no_backfill one_to_one_case rect_slot_formula; do
    if [ "$2" = "committed" ]; then want="$want $n"; else want="$want $n@$2"; fi
  done
  guard_segment "$block_rc" "$want" "S1-P0 语义块（$2 轨）"
}

# 轨①：入库基准（它同时是「S2 必须复现的语义」与「基准文件此刻的字节」的证据）
run_golden_semantics "$golden_dir" committed

# ---------------------------------------------------------------- 12) 隔离重生成 + golden_deterministic
# 判据（brief §6 + §6.1，落地 verify r2 §2.4 方案 M1）：
#   · 重生成一律落到隔离目录 tmp/golden.regen（GOLDEN_DIR），**不再就地覆盖 tests/golden/**。
#     旧写法（gen_golden.sh 直接写 tests/golden）正是「污染自我合法化」的机制：verify r2 §2.2 run6。
#   · golden_deterministic = 入库基准字节 == 当前引擎的重生产物字节。旧写法比的是「上一轮磁盘
#     状态」与「本轮输出」，而旧文件已被本轮输出覆盖（于是它只能报“不变”）。
#   · 重生产物接着当轨② 的输入，所以整个 gate 仍只跑一次 gen_golden.sh。
rm -rf "$regen_dir"          # 先清空：残留文件会让半途失败的重生成看起来完整（假绿通道）
mkdir -p tmp
regen_ok=false
if GOLDEN_DIR="$regen_dir" bash tools/gen_golden.sh > /dev/null 2> tmp/gen_golden.err; then
  regen_ok=true
fi
n_regen=$(ls "$regen_dir"/G??.json 2> /dev/null | wc -l)
if [ "$regen_ok" != true ]; then
  add_check "golden_deterministic" "false" "GOLDEN_DIR=$regen_dir bash tools/gen_golden.sh 跑失败：$(tail -c 300 tmp/gen_golden.err | tr '\n' ' ')"
elif [ "$n_regen" -ne "$n_cases" ]; then
  add_check "golden_deterministic" "false" "重生产物 $n_regen/$n_cases（$regen_dir），无法与入库基准比哈希"
elif [ "$n_commit_json" -ne "$n_cases" ]; then
  add_check "golden_deterministic" "false" "入库基准 $n_commit_json/12，无法比哈希"
else
  hash_commit=$(cat "$golden_dir"/G??.json | sha256sum | cut -d' ' -f1)
  hash_regen=$(cat "$regen_dir"/G??.json | sha256sum | cut -d' ' -f1)
  if [ "$hash_commit" = "$hash_regen" ]; then
    add_check "golden_deterministic" "true" "入库 sha256=${hash_commit:0:16}… == 重生产物（$regen_dir，GOLDEN_DIR 隔离，未覆盖 tests/golden）sha256=${hash_regen:0:16}… → 当前引擎逐字节复现入库基准（与 golden_baseline_hash 合读才完整：本条比引擎，那条比常量）"
  else
    add_check "golden_deterministic" "false" "入库 ${hash_commit:0:16}… ≠ 重生产物 ${hash_regen:0:16}… → 当前引擎输出与入库基准不同（引擎回归或基准被编辑；红在哪一轨看 golden_baseline_hash 与 @regen 后缀的判据）"
  fi
fi

# ---------------------------------------------------------------- 13) 轨②：对重生产物跑同一份语义判据
# 重生成失败时不退回读 tests/golden 假装第二轨跑过：缺席交给下面的汇总判据记红。
if [ "$regen_ok" = true ] && [ "$n_regen" -eq "$n_cases" ]; then
  run_golden_semantics "$regen_dir" regen
fi

# ---------------------------------------------------------------- 14) golden_semantic_dual_track 汇总
dual=$(python3 - "$checks_file" "$regen_ok" "$regen_dir" "$n_regen" <<'PY' 2> tmp/dual_track.err
import json, sys

# 两轨共用的语义判据集（就是上面那个 python 块里 check() 发出的名字）。
# brief §6.1 点名的是其中 7 条；同一块里的 golden_count / expected_values 跟着跑，不拆。
SEMANTIC = ["golden_count", "expected_values", "upscale_cap", "rotate_case", "order_case",
            "g6_per_sheet_solve", "last_sheet_no_backfill", "one_to_one_case", "rect_slot_formula"]
checks = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
regen_ok, regen_dir, n_regen = sys.argv[2] == "true", sys.argv[3], sys.argv[4]
committed = {c["name"]: c for c in checks if c["name"] in SEMANTIC}
regen = {c["name"][:-len("@regen")]: c for c in checks if c["name"].endswith("@regen")}


def reds(m):
    return [n for n in SEMANTIC if n not in m or not m[n]["ok"]]


def reasons(m, names):
    parts = []
    for n in names[:3]:
        c = m.get(n)
        parts.append(f"{n}:缺判据" if c is None else f"{n} → {c['detail'][:150]}")
    if len(names) > 3:
        parts.append(f"…另有 {len(names) - 3} 条红")
    return " / ".join(parts)


r_c, r_r = reds(committed), reds(regen)
if not r_c and not r_r:
    print("true")
    print(f"两轨各 {len(SEMANTIC)} 条全绿：入库轨 tests/golden（锁基准语义）+ 重生成轨 {regen_dir}（锁引擎行为）。"
          "归因规则：红只在 @regen 轨 = 当前 nup.py 引擎行为变了而基准未动；红只在裸名轨 = 基准被编辑或与引擎不一致"
          "（哈希锁见 golden_baseline_hash）；两轨同红 = 基准与引擎一起坏")
else:
    print("false")
    left = f"红在入库轨（tests/golden・基准语义）：{reasons(committed, r_c)}" if r_c else "入库轨全绿"
    if not r_r:
        right = "重生成轨全绿"
    elif not regen_ok or not regen:
        right = (f"红在重生成轨（{regen_dir}・当前引擎行为）：重生成轨缺席——gen_golden.sh 没产出清单要求的基准 JSON"
                 f"（n_regen={n_regen}）；不许退回读入库基准充当第二轨")
    else:
        right = f"红在重生成轨（{regen_dir}・当前引擎行为）：{reasons(regen, r_r)}"
    print(f"{left}; {right}")
PY
)
dual_ok=$(printf '%s\n' "$dual" | head -1)
dual_detail=$(printf '%s\n' "$dual" | tail -n +2 | tr '\n' ' ')
case "$dual_ok" in
  true|false) add_check "golden_semantic_dual_track" "$dual_ok" "$dual_detail" ;;
  *) add_check "golden_semantic_dual_track" "false" "汇总判据自身跑失败：$(tail -c 300 tmp/dual_track.err | tr '\n' ' ')" ;;
esac

# ---------------------------------------------------------------- 15) gradle_skeleton
# 判据（brief §6 + 2026-12-03 主会话裁定）：
#   - 优先 ./gradlew（wrapper）：骨架必须能在没有 ad-hoc 安装 Gradle 的机器上跑；
#     只有 wrapper 不在时才退回系统 gradle，并在 detail 里说明退回了。
#   - 一次调用同时跑 :core:test 与 :cli:compileKotlin。:core:test 不碰 :cli，
#     若只跑前者，“骨架能跑”永远只盖住一半模块（decisions.md 2026-12-03：skipped 掩盖了真 bug）。
#   - 单条命令包 timeout，超时记 failed，不许挂死整个 verify。
#   - **必须真跑，且必须拿证据**（docs/workflow.md §9.y：“看 task 是否真执行，不看产物是否存在”）：
#       · 不静默：不用 -q，改用 --console=plain（上一轮用 -q，`> Task` 行全被吞，
#         tmp/verify_gradle.log 是 0 字节，“绿：1s”本来就没有证据）；
#       · --rerun-tasks + core/build.gradle.kts 的 `outputs.upToDateWhen { false }` 双保险；
#       · rc=0 时日志里必须有一条**非 UP-TO-DATE / FROM-CACHE / NO-SOURCE / SKIPPED** 的
#         `> Task :core:test` 行，并把这行**原文写进 detail**；找不到 = 假绿，记 false。
#   - gradle.properties 的 org.gradle.caching=true 保留（它是“只用 Gradle + Maven Central”的选型）：
#     缓存只能决定“task 能不能被跳过”，而本判据读的是**本次运行日志里的 task 执行行**；
#     --rerun-tasks 让 :core:test 无视 up-to-date 与缓存重新执行，因此缓存不能再决定“有没有跑”。
#     如果哪天缓存路线变了，日志行一旦出现 UP-TO-DATE / FROM-CACHE / NO-SOURCE / SKIPPED
#     依旧会被踢回 false（判据不依赖缓存假设）。
GRADLE_TIMEOUT=${GRADLE_TIMEOUT:-600}   # 秒；wrapper 首次跑会下载 distribution，所以给得宽
if ! command -v java > /dev/null 2>&1; then
  add_skipped "gradle_skeleton" "skipped: no JDK（java 不在 PATH；brief §6 规定不影响 passed）"
else
  runner=""; runner_note=""
  if [ -x ./gradlew ]; then
    runner=./gradlew; runner_note="wrapper"
  elif command -v gradle > /dev/null 2>&1; then
    runner=gradle; runner_note="退回系统 gradle（./gradlew 不可执行或缺失）"
  fi
  if [ -z "$runner" ]; then
    add_check "gradle_skeleton" "false" "有 java 但既无 ./gradlew 也无 gradle"
  elif ! command -v timeout > /dev/null 2>&1; then
    add_check "gradle_skeleton" "false" "没有 timeout 命令，不允许无上限地跑 gradle"
  else
    gradle_tasks=":core:test :cli:compileKotlin"
    started=$SECONDS
    timeout "$GRADLE_TIMEOUT" "$runner" --console=plain --rerun-tasks $gradle_tasks > tmp/verify_gradle.log 2>&1
    rc=$?
    spent=$((SECONDS - started))
    jar_note=""
    if [ -f gradle/wrapper/gradle-wrapper.jar ]; then
      jar_note="，wrapper jar $(wc -c < gradle/wrapper/gradle-wrapper.jar) B"
    fi
    # 证据提取：只算“真执行”的 task 行（被跳过 / 缓存命中 / 无源码均不算执行）
    all_task_lines=$(grep -E '^> Task ' tmp/verify_gradle.log 2>/dev/null || true)
    exec_lines=$(printf '%s\n' "$all_task_lines" \
      | grep -vE '(UP-TO-DATE|FROM-CACHE|NO-SOURCE|SKIPPED|FAILED)' || true)
    core_line=$(printf '%s\n' "$exec_lines" | grep -E '^> Task :core:test( |$)' | head -1)
    cli_line=$(printf '%s\n' "$all_task_lines" | grep -E '^> Task :cli:compileKotlin' | head -1)
    task_line_dump=$(printf '%s\n' "$all_task_lines" | tr '\n' ' ')
    case "$rc" in
      0)   ;;
      124) add_check "gradle_skeleton" "false" "$runner $gradle_tasks 超 ${GRADLE_TIMEOUT}s 被 timeout 杀掉（exit 124，不挂死整个 verify）；日志尾：$(tail -c 200 tmp/verify_gradle.log | tr '\n' ' ')" ;;
      126) add_check "gradle_skeleton" "false" "$runner 不可执行（timeout exit 126）；日志尾：$(tail -c 200 tmp/verify_gradle.log | tr '\n' ' ')" ;;
      127) add_check "gradle_skeleton" "false" "$runner 找不到（timeout exit 127）；日志尾：$(tail -c 200 tmp/verify_gradle.log | tr '\n' ' ')" ;;
      *)   add_check "gradle_skeleton" "false" "$runner（$runner_note） $gradle_tasks 失败（exit $rc，${spent}s）：$(tail -c 300 tmp/verify_gradle.log | tr '\n' ' ')" ;;
    esac
    # rc=0 不等于“跑过了”：必须把真执行的 task 行递到 detail（review P1-1）
    if [ "$rc" -eq 0 ]; then
      if [ -z "$core_line" ]; then
        add_check "gradle_skeleton" "false" \
          "$runner（$runner_note） $gradle_tasks 返回 0 但日志里没有真执行的 :core:test（假绿）：要求一条非 UP-TO-DATE/FROM-CACHE/NO-SOURCE/SKIPPED 的 \`> Task :core:test\`；日志的 task 行：[${task_line_dump}]（--rerun-tasks 已传；core/build.gradle.kts 应带 outputs.upToDateWhen { false }）"
      elif [ -z "$cli_line" ]; then
        add_check "gradle_skeleton" "false" \
          "日志里没有 \`> Task :cli:compileKotlin\` 行（任务根本没被调度）：[${task_line_dump}]"
      else
        add_check "gradle_skeleton" "true" \
          "真跑证据：\"$core_line\"（非 UP-TO-DATE/FROM-CACHE/NO-SOURCE；--rerun-tasks + outputs.upToDateWhen { false }）；缓存不影响判定：org.gradle.caching=true 保留，但 --rerun-tasks 强迫 task 重执行、判据只读日志里的执行行而不是产物时间戳；:cli 行 \"$cli_line\"；$runner（$runner_note） $gradle_tasks rc=0，${spent}s（timeout ${GRADLE_TIMEOUT}s${jar_note}，日志 tmp/verify_gradle.log）"
      fi
    fi
  fi
fi

# ---------------------------------------------------------------- 输出契约
# ---------------------------------------------------------------- 16) 输出契约 + 判据名/条数守卫（workflow.md §9.t，BL-12）
# 与 S2-P0 分支同一套机制：`gate_contract` 恒定可见，只守 checks 清单（条数、名字集合、不重复、detail 非空）。
# 期望名集合从上一轮实跑输出里取（23 条），**不含 gate_contract 自己**。
python3 - "$sprint" "$checks_file" <<'PY' >> "$checks_file"
import json, sys
EXPECTED_S1P0 = {
    "spec_sections", "golden_baseline_hash", "golden_deterministic", "golden_semantic_dual_track",
    "gradle_skeleton",
    "golden_count", "expected_values", "upscale_cap", "rotate_case", "order_case",
    "g6_per_sheet_solve", "last_sheet_no_backfill", "one_to_one_case", "rect_slot_formula",
    "golden_count@regen", "expected_values@regen", "upscale_cap@regen", "rotate_case@regen",
    "order_case@regen", "g6_per_sheet_solve@regen", "last_sheet_no_backfill@regen",
    "one_to_one_case@regen", "rect_slot_formula@regen",
}
MIN_DETAIL = 8
try:
    checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
except Exception:
    checks = []
names = [c.get("name") for c in checks]
missing = sorted(set(EXPECTED_S1P0) - set(names))
extra = sorted(set(names) - set(EXPECTED_S1P0))
dupes = sorted({n for n in names if names.count(n) > 1})
thin = sorted({str(c.get("name")) for c in checks
               if not isinstance(c.get("detail"), str) or len(c.get("detail", "")) < MIN_DETAIL})
ok = not (missing or extra or dupes or thin)
if ok:
    detail = (f"期望 {len(EXPECTED_S1P0)} 条、实到 {len(names)} 条（不含 gate_contract 自己），名字集合相等；"
              f"无重复名；{len(names)} 条 detail 均非空（≥{MIN_DETAIL} 字）→ 没有判据被静默丢弃/改名/空转")
else:
    detail = (f"契约破了：应有 {len(EXPECTED_S1P0)} 条，实到 {len(names)} 条。"
              + (f"缺名 {missing}；" if missing else "")
              + (f"多名 {extra}；" if extra else "")
              + (f"重复名 {dupes}；" if dupes else "")
              + (f"detail 空/过短的判据 {thin}；" if thin else "")
              + "（§9.t：重生成轨缺席（gen_golden.sh 没产出清单要求的基准 JSON）也会在这里现形，而不是只靠汇总判据）")
print(json.dumps({"name": "gate_contract", "ok": ok, "detail": detail}, ensure_ascii=False))
PY
guard_segment $? "gate_contract" "S1-P0 §16 契约守卫自身"

emit_result "$sprint" "$checks_file"
exit $?
