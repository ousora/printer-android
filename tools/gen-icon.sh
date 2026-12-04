#!/usr/bin/env bash
# tools/gen-icon.sh —— 从 tools/icon/*.svg（唯一矢量源）渲出应用图标的全部位图产物。
#
# 产物（brief S6-P5a §2）：
#   app/src/main/res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher.png        48/72/96/144/192 px
#   app/src/main/res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher_round.png  同 5 档（圆形遮罩）
#   tmp/icon-preview-512.png                                            浅色 512px 预览（人眼核）
# PNG 是生成产物但**入库**：AGP 不会为 mipmap-anydpi-v26 生成 API 24/25 的回退图。
# 合成方式 = 纸面纯色底 + 前景 4 块（圆版再加圆形 clipPath），全部走 rsvg-convert（本机 2.63.4）。
# 用法：tools/gen-icon.sh [--dark-preview]   # --dark-preview 额外渲 tmp/icon-preview-dark-512.png
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"

FG=tools/icon/ic_launcher_foreground.svg
RES=app/src/main/res
BG_LIGHT=FBFAF8
BG_DARK=131413

command -v rsvg-convert > /dev/null || { echo "缺 rsvg-convert" >&2; exit 1; }

# 组合一张合成 SVG 到 stdout：$1=背景色 $2=0(方) /1(圆)
compose() {
  local bg=$1 round=$2 fg_body
  fg_body=$(grep -v '^<svg' "$FG" | grep -v '^</svg>')
  printf '<svg xmlns="http://www.w3.org/2000/svg" width="108" height="108" viewBox="0 0 108 108">\n'
  if [ "$round" = "1" ]; then
    printf '<defs><clipPath id="c"><circle cx="54" cy="54" r="54"/></clipPath></defs>\n<g clip-path="url(#c)">\n'
  fi
  printf '<rect width="108" height="108" fill="#%s"/>\n%s\n' "$bg" "$fg_body"
  if [ "$round" = "1" ]; then printf '</g>\n'; fi
  printf '</svg>\n'
}

render() { # $1=bg $2=round $3=size $4=out
  local tmp; tmp=$(mktemp --suffix=.svg)
  compose "$1" "$2" > "$tmp"
  mkdir -p "$(dirname "$4")"
  timeout 60 rsvg-convert -w "$3" -h "$3" "$tmp" -o "$4"
  rm -f "$tmp"
}

# 5 档：目录后缀 + 像素（IHDR 判据逐档断言的就是这张表）
tiers="mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192"
for t in $tiers; do
  suffix=${t%%:*}; px=${t##*:}
  render "$BG_LIGHT" 0 "$px" "$RES/mipmap-$suffix/ic_launcher.png"
  render "$BG_LIGHT" 1 "$px" "$RES/mipmap-$suffix/ic_launcher_round.png"
done

render "$BG_LIGHT" 0 512 tmp/icon-preview-512.png
if [ "${1:-}" = "--dark-preview" ]; then
  render "$BG_DARK" 0 512 tmp/icon-preview-dark-512.png
fi
echo "gen-icon: 5 档 ×2 + 预览完成（$([ "${1:-}" = "--dark-preview" ] && echo 含深色预览)）"