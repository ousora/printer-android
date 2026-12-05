#!/usr/bin/env bash
# 协议文档与固定输入的预算门禁（C11）。
#
# 为什么有它（2026-12-06 实测）：每个 child 的 task 开头曾是「先读 docs/workflow.md 与
# implementation-plan.md」——两份文档 34 KB + 29 KB ≈ 16k token/child，一个 sprint 六段 ≈ 96k，
# 全是同一份协议；而 workflow.md 只会因每次事故追加一节而单调变胖。
# 光靠人记得"别写太长"是无效制度，所以把它变成退出码。
#
# 判据（每一条都按"跳过 ≠ 通过"写，见 workflow-lessons.md §9.y）：
#   1) docs/workflow.md  ≤ ${WF_MAX:-15360} B（骨架；事故条款在 lessons 文件）
#   2) 任何带 BRIEFING 的 workflow：能测出固定输入块，且最大块 ≤ ${BLOCK_MAX:-1638} B
#      —— 测不出就是 FAIL（2026-12-06 审计 N2：旧版正则匹配不到就打印"无 COMMON"并放行，
#         改个空格/改名/换模板字符串即可免检）
#   3) 任何 task 都不得要求整读 ${PROTOCOL_DOCS:-"workflow implementation-plan"} 协议文档
#      （否定语境除外，见 read_whole_docs 的实现说明）
#
# 用法：tools/doc-budget.sh       退出码 0 = 过
# 环境变量（默认值 = 原写死值，行为不变）：
#   WF_ROOT       项目根（默认脚本所在目录的上一级）
#   WF_DIR        工作流脚本目录（默认 workflows）
#   WF_MAX        docs/workflow.md 字节上限（默认 15360）
#   BLOCK_MAX     固定输入块字节上限（默认 1638）
#   PROTOCOL_DOCS 禁止整读的协议文档名（空格分隔，默认 "workflow implementation-plan"）
set -uo pipefail
cd "${WF_ROOT:-$(dirname "$0")/..}" || exit 2

WF_DIR="${WF_DIR:-workflows}"
WF_MAX="${WF_MAX:-15360}"
BLOCK_MAX="${BLOCK_MAX:-1638}"
PROTOCOL_DOCS="${PROTOCOL_DOCS:-workflow implementation-plan}"
fail=0

size=$(wc -c < docs/workflow.md)
if [ "$size" -le "$WF_MAX" ]; then
  echo "ok   docs/workflow.md ${size} B（上限 ${WF_MAX}）"
else
  echo "FAIL docs/workflow.md ${size} B > ${WF_MAX}：协议骨架超预算 —— 新的事故条款请写进 docs/workflow-lessons.md，"
  echo "     正文里只留一行索引（这一个文件会被每次压缩摘要带着走）。"
  fail=1
fi

# 空 glob 必须在这里挡住：bash 会把未匹配的 `$WF_DIR/*.js` 原样传下去，
# python 拿它 open() 就 traceback —— 那是崩溃，不是判据（2026-12-05 沙盒 A 格实测）。
# 判据缺失一律记红（§9.y：跳过 ≠ 通过，崩溃更不是通过）。
shopt -s nullglob
JS_FILES=("$WF_DIR"/*.js)
shopt -u nullglob
if [ ${#JS_FILES[@]} -eq 0 ]; then
  echo "FAIL $WF_DIR/*.js 一个都没匹配到：工作流脚本没安装，或 WF_DIR 指错（当前 '$WF_DIR'）"
  fail=1
  JS_FILES=()
fi

if [ ${#JS_FILES[@]} -gt 0 ]; then
python3 - "$BLOCK_MAX" "$PROTOCOL_DOCS" "$WF_DIR" "${JS_FILES[@]}" <<'PY' || fail=1
import os, re, sys

BLOCK_MAX = int(sys.argv[1])
PROTOCOL_DOCS = sys.argv[2].split()
WF_DIR = sys.argv[3]
FILES = sys.argv[4:]
# 顶层 `const XXX = [ ... ].join(...)`。**不能用正则读数组体**：非贪婪 `\[(.*?)\]\.join`
# 会从 `const history = []` 一路吃到后面某个 `].join`，把整段 task 文本算成"固定输入"
# （2026-12-06 审计后实跑出来的假红）。所以用括号配对扫描，并识别字符串与转义。
DECL = re.compile(r'const\s+([A-Za-z_$][\w$]*)\s*=\s*\[')
# 见 read_whole_docs 的注释：唯一豁免文件（它的探针任务就是"读 workflow.md 第一行"）。
# 必须跟着 WF_DIR 走：写死 'workflows/smoke.js' 时，安装到 .pi/workflows/ 后豁免失效，
# stock 安装当场红（2026-12-05 沙盒 B 格实测）。
DOC_BUDGET_SKIP = {os.path.join(WF_DIR, 'smoke.js')}
NEG = re.compile(r'(不要|禁止|别|勿|不得)')


def array_blocks(text):
    """返回 [(name, bytes)]：顶层数组字面量（含字符串/转义/嵌套）的体大小。"""
    out = []
    for m in DECL.finditer(text):
        i = text.index('[', m.end() - 1)
        depth, j, quote = 0, i, None
        while j < len(text):
            ch = text[j]
            if quote:
                if ch == '\\':
                    j += 2
                    continue
                if ch == quote:
                    quote = None
            elif ch in '"\'`':
                quote = ch
            elif ch == '[':
                depth += 1
            elif ch == ']':
                depth -= 1
                if depth == 0:
                    break
            j += 1
        tail = text[j + 1:j + 12].lstrip()
        if depth == 0 and tail.startswith('.join'):
            out.append((m.group(1), len(text[i:j + 1].encode())))
    return out


READ = re.compile(r'读\s*`?docs/(' + '|'.join(re.escape(d) for d in PROTOCOL_DOCS) + r')\.md')

bad = 0
for f in FILES:
    text = open(f, encoding='utf-8').read()
    blocks = array_blocks(text)
    if not blocks:
        if 'BRIEFING' in text:
            print('FAIL %s：注入了 BRIEFING 但测不出固定输入块（没有 `const X = [...].join`）'
                  '→ 无法测量就是不过（改名/去空格/模板字符串都算绕过）' % f)
            bad = 1
        else:
            print('ok   %s 无固定输入块（不注入 BRIEFING，不需要判）' % f)
    else:
        name, biggest = max(blocks, key=lambda x: x[1])
        if biggest <= BLOCK_MAX:
            print('ok   %s 固定输入最大块 %s=%d B（上限 %d）' % (f, name, biggest, BLOCK_MAX))
        else:
            print('FAIL %s 固定输入 %s=%d B > %d：每个 child 都要背这段；细节挪进 docs/ 用 rg 查'
                  % (f, name, biggest, BLOCK_MAX))
            bad = 1

    if f in DOC_BUDGET_SKIP:
        print('skip %s 的整读检查（smoke.js 的探针任务就是要读 workflow.md 第一行，属运行时契约验证）' % f)
        continue
    for lineno, line in enumerate(text.split('\n'), 1):
        if line.strip().startswith('//'):
            continue                      # 注释里讨论历史不算指令
        for m in READ.finditer(line):
            # 否定语境只看**同一分句**：旧版 grep -v '不要整读' 整行豁免，于是
            # "先读 plan 全文，不要整读 workflow.md" 能豁免整条判据（审计 N2 沙盒 D 格）。
            clause = re.split(r'[，,。；;]', line[:m.start()])[-1]
            if NEG.search(clause):
                continue
            print('FAIL %s:%d 仍在要求整读协议文档：%s' % (f, lineno, line.strip()[:90]))
            bad = 1

sys.exit(1 if bad else 0)
PY
fi

[ $fail -eq 0 ] && echo "doc-budget: 通过"
exit $fail