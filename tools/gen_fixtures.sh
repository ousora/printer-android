#!/usr/bin/env bash
# tools/gen_fixtures.sh —— 从已锚定的黄金基准派生引擎输入快照 tests/fixtures/GNN.json（基准 v2：G01..G19）。
#
# 为什么要有这一层（brief §6.4 结论）：`:core` 不读 PDF、不调 ghostscript，
# 但每个用例（清单见 manifest）的求解输入必须能机械回放。基准 JSON 里已经带着每个 placement 的
# `srcWidthPt/srcHeightPt/srcOriginXpt/srcOriginYpt/pageRotate`（trim 后的摆放矩形），
# 把它们机械提取出来就是引擎的 `SourcePage[]`。
#
# 纪律：
#   · 只读 tests/golden/*.json（基准是只读物，brief §3 红线），只写 tests/fixtures/。
#   · **用例清单不写死在这里**：跑哪些用例只从 `$GOLDEN_DIR/manifest.txt` 来（S2-P0b §R-3）。
#   · 逐字段断言（fixtures_derivation）：每个 sourcePages[i] 必须逐字段等于该用例基准里
#     某个 placement 的同名字段——**不许手抄、不许现算**（现算就等于把基准重跑一遍）。
#   · 确定性：sort_keys + 固定缩进 + 结尾换行，无时间戳 / mtime / 绝对路径。
#     判据 fixtures_gen_deterministic 只比「连跑两次的哈希」（brief §6.3：不硬编码期望哈希，
#     fixture 的权威性由 fixtures_derivation + golden_baseline_hash 提供）。
#   · 不打印、不碰打印机、不跑 gs / pypdf。
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"

golden_dir=${GOLDEN_DIR:-tests/golden}
fixtures_dir=${FIXTURES_DIR:-tests/fixtures}

if [ ! -d "$golden_dir" ]; then
  echo "gen_fixtures: 找不到 $golden_dir（基准缺失，先跑 tools/gen_golden.sh）" >&2
  exit 1
fi
manifest="$golden_dir/manifest.txt"
if [ ! -f "$manifest" ]; then
  echo "gen_fixtures: 找不到 $manifest（用例清单的唯一派生物；先跑 tools/gen_golden.sh）" >&2
  exit 1
fi
n_cases=$(grep -c . "$manifest")
if [ "$n_cases" -eq 0 ]; then
  echo "gen_fixtures: $manifest 是空的（零用例不算「清单在位」）" >&2
  exit 1
fi
n_golden=$(ls "$golden_dir"/G??.json 2> /dev/null | wc -l)
if [ "$n_golden" -ne "$n_cases" ]; then
  echo "gen_fixtures: $golden_dir 有 $n_golden 个 G??.json，manifest 有 $n_cases 行（不一致）" >&2
  exit 1
fi

mkdir -p "$fixtures_dir"

python3 - "$golden_dir" "$fixtures_dir" "$manifest" <<'PY'
import json, os, sys

golden_dir, fixtures_dir, manifest_path = sys.argv[1], sys.argv[2], sys.argv[3]
failures = []

cases = [ln.split("\t")[0] for ln in open(manifest_path, encoding="utf-8") if ln.strip()]
if len(cases) != len(set(cases)):
    print(f"gen_fixtures: {manifest_path} 里有用例 id 重复", file=sys.stderr)
    sys.exit(1)


def load(case):
    with open(os.path.join(golden_dir, f"{case}.json"), encoding="utf-8") as fh:
        return json.load(fh)


# layoutSpec 字段 ← 基准顶层字段的名字映射（§9.2 的输入回放字段，一个都不自己发明）
SPEC_KEYS = {
    "paper": "paper",
    "up": "up",
    "order": "order",
    "orientation": "orientation",
    "rotate": "rotate",
    "trim": "trim",
    "trimInsetMm": "trimInsetMm",
    "reverse": "reverse",
    "oneToOne": "oneToOne",
    "allowUpscale": "allowUpscale",
    "marginMm": "marginMm",
    "gutterMm": "gutterMm",
}
# sourcePages 字段 ← placement 字段（layout-spec §1 / §9.4）
SRC_KEYS = {
    "widthPt": "srcWidthPt",
    "heightPt": "srcHeightPt",
    "originXpt": "srcOriginXpt",
    "originYpt": "srcOriginYpt",
    "rotate": "pageRotate",
}

for case in cases:
    doc = load(case)
    sheets = sorted(doc["sheets"], key=lambda s: s["sheetIndex"])
    placements = [p for s in sheets for p in s["placements"]]

    spec = {k: doc[v] for k, v in SPEC_KEYS.items()}
    # 引擎输入顺序 = 源文件顺序（docIndex 递增、文件内 pageIndex 递增，layout-spec §1-4/§1-5）。
    # reverse=true 时 nup.py: load_sources 会整表反转，这里同构（基准 v2 里 G17 就是 reverse=true）。
    pages = sorted(placements, key=lambda p: (p["docIndex"], p["pageIndex"]))
    if spec["reverse"]:
        pages = list(reversed(pages))

    source_pages = []
    for p in pages:
        sp = {
            "docIndex": p["docIndex"],
            "pageIndex": p["pageIndex"],
            "srcLabel": p["srcLabel"],
        }
        for k, v in SRC_KEYS.items():
            sp[k] = p[v]
        source_pages.append(sp)

    # ---- fixtures_derivation 的脚本内断言（逐字段回查基准，不许手抄）
    def pl_key(p):
        return (p["docIndex"], p["pageIndex"])

    by_key = {}
    for p in placements:
        k = pl_key(p)
        if k in by_key:
            failures.append(f"{case}: 基准里 ({k[0]},{k[1]}) 出现多次（同一页被放两次）")
        by_key[k] = p
    if len(by_key) != len(placements):
        continue
    if len(source_pages) != len(placements):
        failures.append(f"{case}: sourcePages 数 {len(source_pages)} ≠ placement 数 {len(placements)}")
        continue
    for sp in source_pages:
        k = (sp["docIndex"], sp["pageIndex"])
        if k not in by_key:
            failures.append(f"{case}: sourcePage {k} 在基准里没有对应 placement")
            continue
        p = by_key[k]
        if sp["srcLabel"] != p["srcLabel"]:
            failures.append(f"{case}: sourcePage {k} srcLabel={sp['srcLabel']!r} ≠ 基准 {p['srcLabel']!r}")
        for fk, gk in SRC_KEYS.items():
            if sp[fk] != p[gk]:
                failures.append(f"{case}: sourcePage {k}.{fk}={sp[fk]} ≠ 基准 placement.{gk}={p[gk]}")
        for k2 in ("docIndex", "pageIndex"):
            if not isinstance(sp[k2], int):
                failures.append(f"{case}: sourcePage {k}.{k2} 不是整数")

    fixture = {
        "case": case,
        "schema": 1,
        "derivedFrom": os.path.join(golden_dir, f"{case}.json"),
        "tool": "tools/gen_fixtures.sh",
        "argv": doc["argv"],                 # 与基准一致的参数回放（§9.5-4）
        "ptPerMm": doc["ptPerMm"],
        "layoutSpec": spec,
        "sourcePages": source_pages,
    }
    out = os.path.join(fixtures_dir, f"{case}.json")
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(fixture, fh, sort_keys=True, indent=2, ensure_ascii=False)
        fh.write("\n")

if failures:
    print("fixtures_derivation 失败：" + "; ".join(failures), file=sys.stderr)
    sys.exit(1)

n = len([f for f in os.listdir(fixtures_dir) if f.endswith(".json")])
print(f"fixtures → {fixtures_dir}/（{n} 个 JSON，逐字段派生自 {golden_dir}）")
PY
rc=$?
if [ "$rc" -ne 0 ]; then
  exit "$rc"
fi

count=$(ls "$fixtures_dir"/G??.json 2> /dev/null | wc -l)
[ "$count" -eq "$n_cases" ] || { echo "gen_fixtures: $fixtures_dir 只有 $count/$n_cases 个（manifest 有 $n_cases 行）" >&2; exit 1; }
echo "fixtures: $count/$n_cases → $fixtures_dir/"
