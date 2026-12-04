#!/usr/bin/env bash
# tools/gen_golden.sh —— 生成黄金基准 JSON 到 tests/golden/（S2 的验收基准）。
#
# 规格：docs/layout-spec.md §9（schema / 命名 / 确定性）。
# 用例：唯一权威 = 本脚本下面的 `^gen ` 行（共几条不写死，从 manifest 行数来）。
# 命名与语义来自 docs/layout-spec.md §8（G1…G12）与 docs/briefs/S2-P0b.md §5/§5.2（G13…G19；G15 于 fix r1 换档）。
#
# 纪律：
#   · 输入一律现生成（tmp/ 里的历史 PDF 不许当基准输入，见 requirements.md §13.1 / §13.2）
#   · 只调 nup.py --golden，不写 PDF、不跑 --border/--label（非确定性）
#   · 幂等：同输入 → 同字节（JSON sort_keys + 固定 6 位小数；无时间戳/临时路径）
#   · S1 试纸预算 0 张：本脚本不碰打印机
#
# 输出目录（brief §6.1 的 golden_semantic_dual_track）：默认 tests/golden/（入库基准）。
# verify.sh 需要「当前引擎的重生产物」时给 GOLDEN_DIR=tmp/golden.regen，把它写到隔离目录，
# 于是入库基准不会被 gate 就地覆盖——这是本脚本接受外部目录的唯一理由。
#
# **用例清单只有这一处权威**（下面每一行 `^gen `）：别在 verify.sh / GoldenRunner / 归因参照实现里
# 复制第二份（S2-P0b §R-3）。manifest.txt 是这份清单的**机械派生**（下面的派生段），不是手抄表：
# 每行 `GNN <TAB> 参数串`，随 GOLDEN_DIR 一起落到隔离目录，供四个消费者读。
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
golden_dir=${GOLDEN_DIR:-tests/golden}   # 默认入库目录；隔离重生成时由 verify.sh 传 tmp/golden.regen
manifest="$golden_dir/manifest.txt"

echo "1) 生成样本（tools/samples/build.sh → tmp/）"
bash tools/samples/build.sh >/dev/null

echo "2) 生成 G7 样本 tmp/rot90.pdf（A4 纵页 + /Rotate 90，4 页）"
# 归属：rot90.pdf 由本脚本生成，不是 samples/build.sh 的产物（layout-spec §0.7）
python3 - <<'PY'
from pypdf import PdfReader, PdfWriter
from pypdf.generic import NameObject, NumberObject

writer = PdfWriter()
writer.append(PdfReader("tmp/a4doc.pdf"), pages=[0, 1, 2, 3])
for page in writer.pages:
    page[NameObject("/Rotate")] = NumberObject(90)
with open("tmp/rot90.pdf", "wb") as fh:
    writer.write(fh)
print(f"  tmp/rot90.pdf: {len(PdfReader('tmp/rot90.pdf').pages)} 页")
PY

echo "3) 派生用例清单 → $manifest（权威=本脚本的 ^gen 行，S2-P0b §R-3）"
mkdir -p "$golden_dir"
# 派生而不是手抄：读**本脚本自己**的 `^gen ` 行，取第 2 字段作 id、其余（去掉行尾注释）作参数串。
python3 - "$0" "$manifest" <<'PY'
import re, sys

script, manifest = sys.argv[1], sys.argv[2]
rows = []
for line in open(script, encoding="utf-8"):
    code = line.split("#", 1)[0].rstrip()      # 行尾注释不属于参数串
    m = re.match(r"^gen\s+(\S+)\s+(.+)$", code)
    if not m:
        continue
    cid, args = m.group(1), " ".join(m.group(2).split())
    if not re.fullmatch(r"G[0-9]{2}", cid):
        raise SystemExit(f"gen_golden.sh 的 gen 行 id 不合命名（{cid}）——manifest 消费者按 G?? 认")
    if any(r[0] == cid for r in rows):
        raise SystemExit(f"gen_golden.sh 里 {cid} 出现两次：用例清单必须是集合")
    rows.append((cid, args))
if not rows:
    raise SystemExit(f"{script} 里没有 `^gen ` 行：用例清单的空权威不许被当成「零用例也算跑过」")
rows.sort()
with open(manifest, "w", encoding="utf-8") as fh:
    for cid, args in rows:
        fh.write(f"{cid}\t{args}\n")
print(f"  manifest: {len(rows)} 行 ← {script} 的 ^gen 行")
PY

n_cases=$(grep -c . "$manifest")      # 用例条数只从 manifest 来（不许再写死 12）
if [ "$n_cases" -eq 0 ]; then
  echo "gen_golden: $manifest 是空的" >&2
  exit 1
fi

echo "4) 导出 $n_cases 个基准 JSON"
gen() {
  local name=$1; shift
  python3 tools/nup.py "$@" --golden "$golden_dir/$name.json"
}

gen G01 tmp/a4doc.pdf  --pages 1-4 --up 2                      # cell 尺寸 + 页序 across
gen G02 tmp/a4doc.pdf  --pages 1-4 --up 4 --order down          # slot 映射（down，2x2 才可观测）
gen G03 tmp/a4doc.pdf  --pages 1-5 --up 4                       # 末版不回填、不重排
gen G04 tmp/slides.pdf --up 4                                   # 自动切横向 + 42.7%
gen G05 tmp/slides.pdf --up 6                                   # 2x3 横 + 35.3%
gen G06 tmp/a4doc.pdf tmp/slides.pdf --up 4                     # 每版独立求解（裁定判据）
gen G07 tmp/rot90.pdf  --up 4 --orientation auto                # I5：/Rotate 手动乘矩阵
gen G08 tmp/inv.pdf    --up 4 --trim                            # 71.3% + ctm 含原点偏移
gen G09 tmp/inv.pdf    --up 2 --trim                            # 99.6%（I3 不越 100%）
gen G10 tmp/a4test.pdf --up 1 --trim                            # scale 恰好 1.0（allowUpscale=false）
gen G11 tmp/a4test.pdf --up 2 --one-to-one                      # golden 专用告警分支（§9.5）
gen G12 tmp/inv.pdf tmp/a4test.pdf --up 6                       # 多文件 docIndex 顺序
# ---- 基准 v2（S2-P0b §5）：把此前退化的维度补成端到端用例 ----
gen G13 tmp/a4test.pdf --up 1 --trim --allow-upscale            # cap=+∞ 端到端（与 G10 只差这一个开关）
gen G14 tmp/slides.pdf --up 9                                   # up=9 档位 + 3x3 整除筛
gen G15 tmp/a4doc.pdf  --pages 1-6 --up 6 --order down          # down 序：3x2 横（cols∈{1,2,3,6} 整除筛；rows=2 ⇒ 页序真可观测，§12.8）
gen G16 tmp/a4doc.pdf  --pages 1-4 --up 4 --margin 0            # margin=0 顶格退化（cell 从 0 起）
gen G17 tmp/a4doc.pdf  --pages 1-4 --up 2 --reverse             # loader 页序面（reverse）
gen G18 tmp/inv.pdf    --up 4 --orientation landscape --rotate auto --trim   # trim × 强制方向 × 旋转
gen G19 tmp/inv.pdf tmp/a4test.pdf tmp/slides.pdf --up 6        # 3 文档跨文档分块（每版独立求解）

# 一致性：manifest 的每一行都必须有对应 JSON（半途失败的重生成不许看起来完整）
missing=""
while IFS=$'\t' read -r cid _args; do
  [ -f "$golden_dir/$cid.json" ] || missing="$missing $cid"
done < "$manifest"
if [ -n "$missing" ]; then
  echo "gen_golden: manifest 有行没产出 JSON（缺${missing}）" >&2
  exit 1
fi

count=$(ls "$golden_dir"/G??.json 2>/dev/null | wc -l)
extra=$(ls "$golden_dir"/*.json 2>/dev/null | wc -l)
echo "golden: $count/$n_cases → $golden_dir/（manifest $n_cases 行）"
[ "$count" -eq "$n_cases" ] && [ "$extra" -eq "$n_cases" ]
