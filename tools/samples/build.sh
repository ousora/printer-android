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

# ============================ S4-P3 发票样本（brief §5）============================
# 4 种版式 × 3 张 = 12 张，票面尺寸各不相同、日期按序号递增：
#   每种版式 2 张「整页 PDF」（A4 页 + 大片空白 ⇒ 测 --trim）+ 1 张「拍照版 JPEG」
#   （页面 = 票面本身，72 dpi ⇒ 像素尺寸 == 票面 pt 尺寸）⇒ 判据 2 要的 8 PDF + 4 图片。
# 命名 inv-01..inv-12：文件名升序 == 日期升序（H1「顺序 = 选择顺序」+ brief §1「按文件名/日期」）。
# 另加 a3-inv.pdf：A3（297x420mm）**输入**源页，判据 3 用它触发 one-to-one-does-not-fit
# （A3 只作为输入尺寸，不扩 Papers 的 9 个纸名闭集）。
s4dir="$out/S4-P3/samples"; psdir="$out/S4-P3/ps"; mkdir -p "$s4dir" "$psdir"

# invoice_ps 宽mm 高mm full|crop|a3 序号 日期 版式名 → PostScript 到 stdout
# awk 而不是 bash 算术：票面尺寸是浮点 mm→pt，bash 只会整数截断。
invoice_ps() {
  awk -v w="$1" -v h="$2" -v mode="$3" -v no="$4" -v date="$5" -v lay="$6" 'BEGIN {
    MM = 72 / 25.4; fw = w * MM; fh = h * MM
    if (mode == "a3") { pw = 841.890; ph = 1190.551; ox = 5 * MM; oy = ph - fh - 5 * MM }
    else if (mode == "full") { pw = 595.276; ph = 841.890; ox = 5 * MM; oy = ph - fh - 5 * MM }
    else { pw = fw; ph = fh; ox = 0; oy = 0 }
    print "%!PS"
    printf "<< /PageSize [%.3f %.3f] >> setpagedevice\n", pw, ph
    print "0 setgray 1 setlinewidth"
    printf "%.3f %.3f moveto %.3f 0 rlineto 0 %.3f rlineto %.3f 0 rlineto closepath stroke\n",
           ox, oy, fw, fh, -fw
    print "/Helvetica-Bold findfont 12 scalefont setfont"
    printf "%.3f %.3f moveto (INVOICE INV-%02d) show\n", ox + 12, oy + fh - 24, no
    print "/Helvetica findfont 9 scalefont setfont"
    printf "%.3f %.3f moveto (date %s   invoice INV-%02d   layout %s) show\n",
           ox + 12, oy + fh - 42, date, no, lay
    printf "%.3f %.3f moveto (buyer: Some Company Ltd.   tax id 91330...) show\n", ox + 12, oy + fh - 56
    printf "%.3f %.3f moveto (item: office supplies   amount CNY 123.45   tax 12.34) show\n",
           ox + 12, oy + fh - 70
    printf "%.3f %.3f moveto (total in words: ONE HUNDRED THIRTY FIVE.79   status: issued) show\n",
           ox + 12, oy + fh - 84
    printf "%.3f %.3f moveto (seller: Office Co.   seal   page 1 of 1   layout %s %dx%dmm) show\n",
           ox + 12, oy + fh - 98, lay, w, h
    print "showpage"
    print "%%EOF"
  }'
}

faces=("200 120" "190 110" "200 100" "170 130")     # 四种票面（mm，全横向：4 页版裁边后 9pt 正文仍 ≥ 6pt）
for lay in 1 2 3 4; do
  read -r W H <<< "${faces[$((lay - 1))]}"
  for copy in 1 2 3; do
    idx=$(( (lay - 1) * 3 + copy ))
    name=$(printf "inv-%02d" "$idx")
    date=$(printf "2026-11-%02d" "$idx")
    ps="$psdir/$name.ps"
    invoice_ps "$W" "$H" "$([ "$copy" = 3 ] && echo crop || echo full)" "$idx" "$date" "L$lay" > "$ps"
    if [ "$copy" = 3 ]; then
      # 拍照版：gs 的 jpeg 设备，72 dpi ⇒ 像素数 = 票面 pt 数（图片源的 px→pt 口径见 :pdfbox）
      timeout 120 gs -q -dBATCH -dNOPAUSE -sDEVICE=jpeg -r72 -dJPEGQ=92 \
        -sOutputFile="$s4dir/$name.jpg" "$ps"
    else
      timeout 120 gs -q -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -sOutputFile="$s4dir/$name.pdf" "$ps"
    fi
  done
done
invoice_ps 200 120 a3 13 2026-11-13 A3 > "$psdir/a3-inv.ps"
timeout 120 gs -q -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -sOutputFile="$s4dir/a3-inv.pdf" "$psdir/a3-inv.ps"

for f in "$s4dir"/*; do
  case "$f" in
    *.pdf) printf "  %-22s %s\n" "$(basename "$f")" \
        "$(timeout 60 pdfinfo "$f" | awk '/Pages|Page size/{gsub(/  +/," ");printf "%s ", $0}')" ;;
    *.jpg) printf "  %-22s %s\n" "$(basename "$f")" \
        "$(timeout 60 python3 -c 'import struct,sys
b=open(sys.argv[1],"rb").read(); i=2
while i < len(b)-1:
    if b[i] != 0xFF: i += 1; continue
    m = b[i+1]
    if 0xC0 <= m <= 0xCF and m not in (0xC4, 0xC8, 0xCC):
        h, w = struct.unpack(">HH", b[i+5:i+9]); print("%dx%d px  %d B" % (w, h, len(b))); break
    i += 2 + struct.unpack(">H", b[i+2:i+4])[0]')" ;;
  esac
done

cd "$out"
for f in *.pdf; do
  printf "  %-13s %s\n" "$f" "$(pdfinfo "$f" | awk '/Pages|Page size/{gsub(/  +/," ");printf "%s ", $0}')"
done
