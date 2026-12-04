#!/usr/bin/env bash
# 上下文卫生测厚仪 —— 每段 sprint 收尾跑一次，别等 429 才知道谁在吃配额。
#
# 为什么有这个东西（2026-12-06 实证）：本会话被 429 打断过一次（云端 verify r2 直接死掉），
# 事后量自己 5.1 MB 的会话文件，发现最大单一污染是**我 read 渲染出来的 PNG**：
#   11 张图 = 553 KB base64 ≈ 162k token = 全部工具结果体积的 56%
# 而且 `read(path, offset=1, limit=1)` 读图片时 limit **完全不减体积**（整张 base64 照进）。
# 这类东西不会报错，只会安静地把窗口吃光、把配额打穿、把压缩次数推高。
#
# 用法：tools/session-hygiene.sh [会话文件]      （默认 $PI_SESSION_FILE）
# 退出码：0 = 干净；1 = 有超标项（打印是哪几类）；2 = 找不到会话文件
set -uo pipefail
SESS="${1:-${PI_SESSION_FILE:-}}"
if [ -z "$SESS" ] || [ ! -f "$SESS" ]; then
  echo "找不到会话文件（传路径或确保 PI_SESSION_FILE 已设）：'$SESS'" >&2
  exit 2
fi

python3 - "$SESS" <<'PY'
import json, sys, os, datetime

path = sys.argv[1]
rows = []
for line in open(path, encoding='utf-8', errors='replace'):
    line = line.strip()
    if line:
        try:
            rows.append(json.loads(line))
        except Exception:
            pass

img_n = img_bytes = 0
tool_total = 0
tops = []            # (bytes, tool, snippet)
comp = []            # compaction 摘要字符数
notice_bytes = notice_n = 0

def ts(m):
    t = m.get('timestamp')
    if isinstance(t, (int, float)):
        return datetime.datetime.fromtimestamp(t / 1000).strftime('%m-%d %H:%M')
    return str(t)[:16]

for i, m in enumerate(rows):
    typ = m.get('type')
    if typ == 'compaction':
        s = m.get('summary') or m.get('content') or ''
        comp.append(len(str(s)))
        continue
    if typ in ('custom_message', 'custom'):
        notice_n += 1
        notice_bytes += len(json.dumps(m, ensure_ascii=False))
        continue
    if typ != 'message':
        continue
    msg = m.get('message') or {}
    role = msg.get('role')
    c = msg.get('content')
    blocks = c if isinstance(c, list) else ([{'type': 'text', 'text': str(c)}] if isinstance(c, str) else [])
    for b in blocks:
        if not isinstance(b, dict):
            continue
        if b.get('type') == 'image':
            img_n += 1
            img_bytes += len(b.get('data') or '')
        elif b.get('type') == 'text' and role == 'toolResult':
            n = len(b.get('text') or '')
            tool_total += n
            tops.append((n, msg.get('toolName') or '?', (b.get('text') or '')[:70].replace('\n', ' '), ts(m)))

file_kb = os.path.getsize(path) / 1024
img_kb = img_bytes / 1024
img_tok = img_bytes / 3.5
img_bin = img_bytes * 3 / 4          # base64 → 原字节
share = (100.0 * img_bin / (tool_total + img_bin)) if tool_total or img_bin else 0.0   # 占「图像+文本」工具结果总重的比例

print('会话文件 %s' % os.path.basename(path))
print('  体积 %.1f MB   条目 %d' % (file_kb / 1024, len(rows)))
print('  工具结果文本合计 %.1f KB' % (tool_total / 1024))
print()
print('■ 图像注入      %2d 张  %7.1f KB base64  ≈ %6.0f token   占工具结果总重 %.0f%%' % (img_n, img_kb, img_tok, share))
print('■ 压缩摘要      %2d 次  最长 %d 字符（增长 %s）' % (
    len(comp), max(comp) if comp else 0,
    ('%d → %d' % (comp[0], comp[-1])) if len(comp) > 1 else 'n/a'))
print('■ 子代理通知    %2d 条  %7.1f KB' % (notice_n, notice_bytes / 1024))
print()
print('最大的 6 条工具结果：')
for n, name, pre, when in sorted(tops, reverse=True)[:6]:
    flag = '  ← 图像型' if n > 20000 and 'Read image' in pre else ''
    print('  %7.1f KB  %-10s %s  [%s]%s' % (n / 1024, name, pre, when, flag))

fail = []
if img_tok > 20000:
    fail.append('图像注入 %.0f token > 20k（S2 起版面验收走数值判据；要看图就临时关 blockImages 并先缩到 ≤900px）' % img_tok)
if max(comp, default=0) > 22000:
    fail.append('单份压缩摘要 %d 字符 > 22k（协议文档在长成怪物，child 每轮都要重读一遍）' % max(comp))
if file_kb / 1024 > 8:
    fail.append('会话文件 %.1f MB > 8 MB（该开新会话了）' % (file_kb / 1024))
print()
if fail:
    print('VERDICT: 脏 —— ')
    for f in fail:
        print('  * ' + f)
    sys.exit(1)
print('VERDICT: 干净')
PY
rc=$?
[ $rc -ne 0 ] && echo "（修法见 docs/workflow.md §9.σ）"
exit $rc
