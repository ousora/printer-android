#!/usr/bin/env bash
# tools/gen_golden.sh —— 生成 12 个黄金基准 JSON 到 tests/golden/（S2 的验收基准）。
#
# 规格：docs/layout-spec.md §9（schema / 命名 / 确定性）。
# 用例：docs/layout-spec.md §8（G1…G12，与 implementation-plan.md §3 的表一致）。
#
# 纪律：
#   · 输入一律现生成（tmp/ 里的历史 PDF 不许当基准输入，见 requirements.md §13.2）
#   · 只调 nup.py --golden，不写 PDF、不跑 --border/--label（非确定性）
#   · 幂等：同输入 → 同字节（JSON sort_keys + 固定 6 位小数；无时间戳/临时路径）
#   · S1 试纸预算 0 张：本脚本不碰打印机
#
# 输出目录（brief §6.1 的 golden_semantic_dual_track）：默认 tests/golden/（入库基准）。
# verify.sh 需要「当前引擎的重生产物」时给 GOLDEN_DIR=tmp/golden.regen，把它写到隔离目录，
# 于是入库基准不会被 gate 就地覆盖——这是本脚本接受外部目录的唯一理由。
# **用例清单只有这一处权威**（下面 12 行 gen）：别在 verify.sh 里复制第二份。
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
golden_dir=${GOLDEN_DIR:-tests/golden}   # 默认入库目录；隔离重生成时由 verify.sh 传 tmp/golden.regen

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

echo "3) 导出 12 个基准 JSON"
mkdir -p "$golden_dir"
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

count=$(ls "$golden_dir"/*.json 2>/dev/null | wc -l)
echo "golden: $count/12 → $golden_dir/"
[ "$count" -eq 12 ]
