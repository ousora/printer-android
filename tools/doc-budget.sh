#!/usr/bin/env bash
# 协议文档与固定输入的预算门禁（C11）。
#
# 为什么有它（2026-12-06 实测）：每个 child 的 task 开头曾是「先读 docs/workflow.md 与
# implementation-plan.md」——两份文档 34 KB + 29 KB ≈ 16k token/child，一个 sprint 六段 ≈ 96k，
# 全是同一份协议；而 workflow.md 只会因每次事故追加一节而单调变胖（一年 30 KB → 34 KB）。
# 光靠人记得"别写太长"是无效制度，所以把它变成退出码。
#
# 判据：
#   1) docs/workflow.md        ≤ 15 KB（骨架；事故条款在 workflow-lessons.md）
#   2) workflows/*.js 里 COMMON 常量 ≤ 1.6 KB（每个 child 的固定输入）
#   3) 任何 workflow 的 task 都不得要求整读协议文档（"读 docs/workflow.md" / implementation-plan）
#
# 用法：tools/doc-budget.sh       退出码 0 = 过
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

WF_MAX=15360
COMMON_MAX=1638
fail=0

size=$(wc -c < docs/workflow.md)
if [ "$size" -le "$WF_MAX" ]; then
  echo "ok   docs/workflow.md ${size} B（上限 ${WF_MAX}）"
else
  echo "FAIL docs/workflow.md ${size} B > ${WF_MAX}：协议骨架超预算 —— 新的事故条款请写进 docs/workflow-lessons.md，"
  echo "     正文里只留一行索引（这一个文件会被每次压缩摘要带着走）。"
  fail=1
fi

for f in workflows/*.js; do
  n=$(python3 - "$f" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
m = re.search(r'const COMMON = \[(.*?)\]\.join', s, re.S)
print(len(m.group(1).encode()) if m else 0)
PY
)
  if [ "$n" -eq 0 ]; then
    echo "ok   $f 无 COMMON（不需要判）"
  elif [ "$n" -le "$COMMON_MAX" ]; then
    echo "ok   $f COMMON ${n} B（上限 ${COMMON_MAX}）"
  else
    echo "FAIL $f COMMON ${n} B > ${COMMON_MAX}：每个 child 都要背这段固定输入；把细节挪进 docs/ 用 rg 查。"
    fail=1
  fi
done

# 3) 固定输入里不许出现"整读协议文档"的指令（只扫 task 文本，注释里的历史说明不算）
# smoke.js 是例外：它的探针任务就是"读 workflow.md 第一行"，用来证 child 真能读文件；
# 那是运行时契约验证，不是每个 child 的固定税。
bad=$(grep -n "读 docs/workflow\.md\|读 docs/implementation-plan\.md\|先读 docs/workflow" workflows/*.js \
      | grep -v '^\(workflows/smoke\.js\):' | grep -Ev ':[0-9]+: *//' | grep -v '不要整读' || true)
if [ -z "$bad" ]; then
  echo "ok   workflows/*.js 没有要求整读协议文档的指令"
else
  echo "FAIL 以下 task 仍在要求整读协议文档（C11）："
  echo "$bad" | sed 's/^/     /'
  fail=1
fi

[ $fail -eq 0 ] && echo "doc-budget: 通过"
exit $fail