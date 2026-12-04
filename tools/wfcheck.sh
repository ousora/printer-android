#!/usr/bin/env bash
# 工作流脚本静态门禁 —— 三条都来自实证事故，不是预防性洁癖：
#
#   2026-12-06  sprint.js 的 COMMON 数组少一个逗号（2080bc0 追加 envelope 那行时漏的），
#               整个默认入口不可解析，而 docs/workflow.md 里"三个脚本均通过 validate"
#               这句话没人再跑过 → /sprint 默认路径死了一周没露，全靠 stage.js 兜着。
#   97ee824      runs.run 拒绝 cwd:undefined，sprint 第一段即崩。
#   2080bc0      structured_output envelope 多一个字段就拒一次。
#
# 为什么不能直接 node --check 那三个文件：workflow 脚本是 **async 函数体**
# （顶层 await / 顶层 return 都合法），裸检查会报 "await is only valid…" /
# "Illegal return statement"，把真错误淹掉。所以包一层 async IIFE 再检查。
#
# 用法：tools/wfcheck.sh            → 检查 workflows/*.js
#       tools/wfcheck.sh a.js b.js  → 检查指定文件
# 退出码 0 = 全部可解析。行号比原文件大 1（多出的 IIFE 头那行）。
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

files=("$@")
if [ ${#files[@]} -eq 0 ]; then
  shopt -s nullglob
  files=(workflows/*.js)
  shopt -u nullglob
fi
if [ ${#files[@]} -eq 0 ]; then
  echo "wfcheck: 没找到任何工作流脚本" >&2
  exit 1
fi
if ! command -v node > /dev/null 2>&1; then
  echo "wfcheck: 找不到 node，无法静态检查（不是通过）" >&2
  exit 1
fi

fail=0
for f in "${files[@]}"; do
  if [ ! -f "$f" ]; then
    echo "FAIL $f（文件不存在）"
    fail=1
    continue
  fi
  # 临时文件必须是 .mjs：否则 node 按扩展名判不了模块类型（ERR_UNKNOWN_FILE_EXTENSION）
  tmp="$(mktemp --suffix=.mjs)"
  { echo "(async () => {"; cat "$f"; echo "})();"; } > "$tmp"
  if out="$(node --check "$tmp" 2>&1)"; then
    echo "ok   $f"
  else
    echo "FAIL $f"
    echo "$out" | sed 's/^/     /'
    fail=1
  fi
  rm -f "$tmp"
done
exit $fail