#!/bin/bash
# 通过直连 IPP 把一个 PDF 送到 Lenovo LJ2268W（绕开 CUPS 驱动链）
# 用法: print_ipp.sh [-f] file.pdf [media-keyword]
#   -f 跳过打印前校验（默认必校验，见下）
set -euo pipefail
HOST="${PRINTER_HOST:-203.0.113.100}"
FORCE=0
if [ "${1:-}" = "-f" ]; then FORCE=1; shift; fi
MEDIA="${2:-iso_a4_210x297mm}"
F="$1"

# ── 打印前闸门 ────────────────────────────────────────────────
# 起因：2026-12-03 我把一条崩溃命令（stderr 被 2>/dev/null 吞掉）留在磁盘上的
# 空白旧 PDF 打出去了，浪费一张纸还误判成引擎 bug。空白页在 gs bbox 下报
# "0 0 0 0"，据此可以在送打之前拦住。以后所有真打都必须过这个闸门。
gate() {
  [ -s "$F" ] || { echo "拒绝：$F 不存在或为空"; exit 1; }
  pdfinfo "$F" >/dev/null 2>&1 || { echo "拒绝：$F 不是可解析的 PDF"; exit 1; }
  local npages ink
  npages=$(pdfinfo "$F" 2>/dev/null | awk '/^Pages:/{print $2}')
  # 只把退化框 "0 0 0 0" 当空白；贴边内容 bbox 从 0 开始，不能误判
  ink=$(gs -o /dev/null -sDEVICE=bbox -dBATCH -dNOPAUSE "$F" 2>&1 |\
        grep '^%%BoundingBox:' | grep -vc '^%%BoundingBox: 0 0 0 0$') || true
  ink=${ink:-0}
  if [ "${ink:-0}" -eq 0 ]; then
    echo "拒绝：$F 每页都没有墨迹（空白页）—— 先渲图核对，别打"
    exit 1
  fi
  echo "送打 $F：$npages 页，$ink 页有墨迹"
}
[ "$FORCE" = 1 ] || gate
T=$(mktemp /tmp/ipp_print.XXXXXX.test)
cat > "$T" <<EOF
{
	NAME "print $F"
	OPERATION Print-Job
	VERSION 2.0
	GROUP operation
	ATTR charset attributes-charset utf-8
	ATTR language attributes-natural-language en
	ATTR uri printer-uri ipp://$HOST:631/ipp/print
	ATTR name requesting-user-name ${USER:-colin}
	ATTR mimeMediaType document-format application/pdf
	ATTR keyword media $MEDIA
	ATTR name job-name $(basename "$F")
	FILE "$F"
	STATUS successful-ok
}
EOF
timeout 30 ipptool -tv "ipp://$HOST:631/ipp/print" "$T" 2>&1 | \
	grep -E 'job-id|job-state \(|job-state-reasons|status-code' | head -4
rm -f "$T"
echo "注意：job-state=completed 只代表打印机收了数据，不代表出了纸（§3.7）。看纸为准。"
