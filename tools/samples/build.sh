#!/bin/bash
# 生成测试样本 PDF（全矢量、A4），产物落到 <repo>/tmp/（该目录不入库）。
# 用法: tools/samples/build.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); out="$here/../../tmp"; mkdir -p "$out"
gen() { gs -q -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -sOutputFile="$out/$2" "$here/$1"; }
gen probe.ps   probe.pdf      # EXP-1 矢量探针（字号递减/发丝线/45°排线/线对标尺）
gen calib2.ps  calib2.pdf     # 边距与缩放校准页（0..15mm 嵌套框 + 100/150mm 标尺）
gen inv4.ps    inv.pdf        # 仿真发票：票面 200x120mm 在上，其余大片 A4 空白（测 --trim）
gen a4doc.ps   a4doc.pdf      # 8 页 A4 竖版文档（测页序/末版不满）
gen slides.ps  slides.pdf     # 4 页 16:9 幻灯片 960x540pt（测方向保真、自动切横向）
gen a4test.ps  a4test.pdf     # 单页 A4（IPP 冒烟）
cd "$out"
for f in *.pdf; do
  printf "  %-13s %s\n" "$f" "$(pdfinfo "$f" | awk '/Pages|Page size/{gsub(/  +/," ");printf "%s ", $0}')"
done
