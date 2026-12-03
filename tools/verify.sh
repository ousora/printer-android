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

usage() { echo "用法: tools/verify.sh <sprint-id>（当前支持 S1-P0）" >&2; }

sprint=${1:-}
if [ -z "$sprint" ]; then usage; exit 2; fi

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"

spec=docs/layout-spec.md
golden_dir=tests/golden
regen_dir=tmp/golden.regen          # gate 专用的隔离重生成目录（tmp/ 不入库，见 .gitignore）

# golden_baseline_hash 的期望常量（brief §6.1，2026-12-04 宿主裁定）。
# 来源：git 提交 714a942（2026-12-03 23:54 “S1-P0 r1: slot 改物理格号 r*cols+c”）里的
# tests/golden/G01..G12.json 合并哈希（cat tests/golden/G??.json | sha256sum）。
# 该提交的时间线**早于本判据**（判据 2026-12-04 才裁定），符合 docs/workflow.md §9.y：
# 期望值不许从被测产物现算——那正是本判据要封的「污染自我合法化」。
GOLDEN_BASELINE_SHA=bdc49f8749d8662b9c7eecb8e684a627a18059a3c1924a269706a99573c09551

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

# 未知 sprint：不许"没实现就当过"
if [ "$sprint" != "S1-P0" ]; then
  add_check "sprint_id" "false" "verify.sh 目前只实现 S1-P0 的判据（收到 $sprint）"
  python3 - "$sprint" "$checks_file" <<'PY'
import json, sys
checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
print(json.dumps({"sprint": sys.argv[1],
                  "passed": all(c["ok"] for c in checks), "checks": checks},
                 ensure_ascii=False))
PY
  exit 1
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
if [ "$n_commit_json" -ne 12 ]; then
  add_check "golden_baseline_hash" "false" "$golden_dir/ 有 $n_commit_json 个 G??.json（要求恰好 12），无法取合并哈希"
else
  hash_commit=$(cat "$golden_dir"/G??.json | sha256sum | cut -d' ' -f1)
  if [ "$hash_commit" = "$GOLDEN_BASELINE_SHA" ]; then
    add_check "golden_baseline_hash" "true" "sha256=${hash_commit:0:16}… = 脚本里写死的期望常量（来源提交 714a942，时间线早于本判据）→ 入库基准未被编辑"
  else
    add_check "golden_baseline_hash" "false" "sha256=${hash_commit:0:16}… ≠ 期望常量 ${GOLDEN_BASELINE_SHA:0:16}…（基准被手工编辑或被脏引擎洗过；期望值来自提交 714a942，不许改成当场算出的值）"
  fi
fi

# ---------------------------------------------------------------- 3..11) golden 语义判据（两轨共用同一份）
# 同一份 python 用例块跑两次，入参决定读哪一轨（brief §6.1 golden_semantic_dual_track）：
#   轨① committed = tests/golden/      判据名原样（brief §6 的契约名）＝ 锁基准语义
#   轨② regen     = tmp/golden.regen/  判据名加后缀 @regen              ＝ 锁引擎行为
# 每条 detail 前缀 [入库轨·目录] / [重生成轨·目录]：红在哪一轨一眼可见（汇总见 golden_semantic_dual_track）。
# 这里不写第二份用例命令清单——12 条 gen 命令的唯一权威是 tools/gen_golden.sh。
run_golden_semantics() { # $1=golden_dir  $2=track（committed|regen）
  python3 - "$1" "$2" "$spec" <<'PY' >> "$checks_file"
import glob, json, os, sys

golden_dir, track, spec = sys.argv[1], sys.argv[2], sys.argv[3]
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
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def valid_schema(doc):
    """schema 合法 = 顶层 sheets/warnings 在位，且 sheets[].placements[].ctm 是长度 6 的数组。"""
    for key in ("case", "schema", "sheets", "warnings", "oneToOne", "allowUpscale"):
        if key not in doc:
            return f"缺顶层字段 {key}"
    if not isinstance(doc["sheets"], list) or not isinstance(doc["warnings"], list):
        return "sheets/warnings 不是数组"
    for s in doc["sheets"]:
        for key in ("widthPt", "heightPt", "cols", "rows", "landscape", "cells", "placements"):
            if key not in s:
                return f"sheet 缺字段 {key}"
        if not isinstance(s["cells"], list) or len(s["cells"]) != s["cols"] * s["rows"]:
            return "cells 不是 cols*rows 的数组"
        for p in s["placements"]:
            for key in ("slot", "scale", "rotateCw", "rect", "ctm"):
                if key not in p:
                    return f"placement 缺字段 {key}"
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


# ---- golden_count：恰好 12 个 JSON + 每个 schema 合法
files = sorted(glob.glob(os.path.join(golden_dir, "*.json")))
cases = [os.path.splitext(os.path.basename(f))[0] for f in files]
want = [f"G{i:02d}" for i in range(1, 13)]
docs = {}
if len(files) != 12:
    check("golden_count", False, f"{golden_dir}/ 有 {len(files)} 个 JSON，要求恰好 12")
elif sorted(cases) != want:
    check("golden_count", False, f"文件名应为 {' '.join(want)}，实到 {' '.join(cases)}")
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
        check("golden_count", True, f"12/12 schema ok（共 {total} 个 placement）")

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
if len(docs) != 12:
    check("rect_slot_formula", False, f"基准不全（{len(docs)}/12），无法检查 slot↔几何")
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
elif [ "$n_regen" -ne 12 ]; then
  add_check "golden_deterministic" "false" "重生产物 $n_regen/12（$regen_dir），无法与入库基准比哈希"
elif [ "$n_commit_json" -ne 12 ]; then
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
if [ "$regen_ok" = true ] && [ "$n_regen" -eq 12 ]; then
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
        right = (f"红在重生成轨（{regen_dir}・当前引擎行为）：重生成轨缺席——gen_golden.sh 没产出 12 个 JSON"
                 f"（n_regen={n_regen}/12）；不许退回读入库基准充当第二轨")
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
python3 - "$sprint" "$checks_file" <<'PY'
import json, sys
checks = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
if not checks:
    print(json.dumps({"sprint": sys.argv[1], "passed": False,
                      "checks": [{"name": "verify_internal", "ok": False,
                                  "detail": "没有任何检查结果"}]}, ensure_ascii=False))
    sys.exit(3)
passed = all(c["ok"] for c in checks)
print(json.dumps({"sprint": sys.argv[1], "passed": passed, "checks": checks},
                 ensure_ascii=False))
sys.exit(0 if passed else 1)
PY
