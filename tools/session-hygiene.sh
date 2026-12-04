#!/usr/bin/env bash
# 上下文卫生测厚仪 —— 每段 sprint 收尾跑一次，别等 429 才知道谁在吃配额。
#
# 三段，各自有实测依据（2026-12-06 量的一次真实会话）：
#   A 宿主：图像 553 KB base64 ≈ 162k token（工具结果的 36%，最大单项）；
#           74 条子代理通知 / 164 KB（工具结果文本的 22%），其中 19% 是 /tmp 路径与 UUID。
#   B child：41 个 async run 的 transcript 0.5–1.9 MB，最大的一个 bash 196 次 / 201 KB、
#           read 32 次 / 166 KB（单次 read 20–30 KB = 整份文档）。
#   C 固定输入：每个 child 曾被迫整读 workflow.md(34KB)+plan(29KB) ≈ 16k token，六段 ≈ 96k/sprint。
#           这条现在由 tools/doc-budget.sh 机械判定，本脚本只负责指路。
#
# 用法：tools/session-hygiene.sh [会话文件]      （默认 $PI_SESSION_FILE）
# 退出码：0 = 干净；1 = 有超标项；2 = 找不到会话文件
set -uo pipefail
SESS="${1:-${PI_SESSION_FILE:-}}"
if [ -z "$SESS" ] || [ ! -f "$SESS" ]; then
  echo "找不到会话文件（传路径或确保 PI_SESSION_FILE 已设）：'$SESS'" >&2
  exit 2
fi

# 阈值都写成常量，参数化过一次的事故不该再手抄第二遍（§9.r 的反面）
HOST_MB_MAX=4              # 会话文件体积（5.2 MB 时已被 429 打断过）
IMG_TOKENS_MAX=20000       # 图像注入
SUMMARY_CHARS_MAX=22000    # 单份压缩摘要
NOTIFY_ONE_BYTES_MAX=2048  # 单条子代理通知
NOTIFY_TOTAL_KB_MAX=60     # 通知总字节
CHILD_MB_MAX=1.5           # 单个 child transcript

python3 - "$SESS" "$HOST_MB_MAX" "$IMG_TOKENS_MAX" "$SUMMARY_CHARS_MAX" \
          "$NOTIFY_ONE_BYTES_MAX" "$NOTIFY_TOTAL_KB_MAX" "$CHILD_MB_MAX" <<'PY'
import json, sys, os, glob, datetime, re, calendar

path = sys.argv[1]
HOST_MB_MAX, IMG_TOKENS_MAX, SUMMARY_CHARS_MAX, NOTIFY_ONE_MAX, NOTIFY_TOTAL_KB_MAX, CHILD_MB_MAX = (
    float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5]), float(sys.argv[6]), float(sys.argv[7]))

rows = []
for line in open(path, encoding='utf-8', errors='replace'):
    line = line.strip()
    if line:
        try:
            rows.append(json.loads(line))
        except Exception:
            pass

img_n = img_bytes = tool_total = 0
tops = []
comp = []
notifs = []          # (bytes, customType, snippet)

def ts(m):
    t = m.get('timestamp')
    if isinstance(t, (int, float)):
        return datetime.datetime.fromtimestamp(t / 1000).strftime('%m-%d %H:%M')
    return str(t)[:16]

for m in rows:
    typ = m.get('type')
    if typ == 'compaction':
        comp.append(len(str(m.get('summary') or m.get('content') or '')))
        continue
    if typ in ('custom_message', 'custom'):
        raw = json.dumps(m, ensure_ascii=False)
        notifs.append((len(raw), m.get('customType') or '?', raw[:70].replace('\n', ' ')))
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

file_mb = os.path.getsize(path) / 1048576
img_kb = img_bytes / 1024
img_tok = img_bytes / 3.5
img_bin = img_bytes * 3 / 4
share = (100.0 * img_bin / (tool_total + img_bin)) if tool_total or img_bin else 0.0
notify_total = sum(n for n, _, _ in notifs)

print('=== A 宿主会话 ===')
print('会话文件 %s' % os.path.basename(path))
print('  体积 %.1f MB   条目 %d   工具结果文本 %.1f KB' % (file_mb, len(rows), tool_total / 1024))
print('■ 图像注入      %2d 张  %7.1f KB base64  ≈ %6.0f token   占工具结果总重 %.0f%%' % (img_n, img_kb, img_tok, share))
print('■ 压缩摘要      %2d 次  最长 %d 字符（增长 %s）' % (
    len(comp), max(comp) if comp else 0,
    ('%d → %d' % (comp[0], comp[-1])) if len(comp) > 1 else 'n/a'))
print('■ 子代理通知    %2d 条  %7.1f KB' % (len(notifs), notify_total / 1024))
by_type = {}
for n, t, _ in notifs:
    a = by_type.setdefault(t, [0, 0])
    a[0] += 1
    a[1] += n
for t, (n, b) in sorted(by_type.items(), key=lambda kv: -kv[1][1]):
    print('    %-34s %2d 条 %6.1f KB' % (t, n, b / 1024))
print()
print('最大的 6 条工具结果：')
for n, name, pre, when in sorted(tops, reverse=True)[:6]:
    flag = '  ← 图像型' if n > 20000 and 'Read image' in pre else ''
    print('  %7.1f KB  %-10s %s  [%s]%s' % (n / 1024, name, pre, when, flag))
if notifs:
    print('最胖的 3 条通知：')
    for n, t, pre in sorted(notifs, reverse=True)[:3]:
        print('  %7.1f KB  %-28s %s' % (n / 1024, t, pre))

# ---- B child 侧
print()
print('=== B child transcript ===')
adir = os.path.join(os.path.dirname(os.path.abspath(path)), 'subagent-artifacts')
# 只算本次会话开始之后起的 child（历史 run 不该每轮重复判红），基准取**文件名里的会话起始时间**，
# 不是 mtime：mtime 会被宿主自己后续的输出一直往后推，于是"10:31 跑完的 1.9 MB worker"到 12:26 收尾时
# 就落到窗口外了 —— 2026-12-06 审计第 6 条实测，当天 4 个胖 child（1.87/1.71/1.63/1.41 MB）全被排除。
m = re.match(r'(\d{4})-(\d{2})-(\d{2})T(\d{2})-(\d{2})-(\d{2})', os.path.basename(path))
if m:
    y, mo, d, hh, mm, ss = (int(x) for x in m.groups())
    since = calendar.timegm(datetime.datetime(y, mo, d, hh, mm, ss).timetuple()) - 60
else:
    since = os.path.getmtime(path) - 60
kids = sorted(((os.path.getsize(f) / 1048576, os.path.basename(f)) for f in
               glob.glob(os.path.join(adir, '*_transcript.jsonl')) if os.path.getmtime(f) >= since), reverse=True)
if not kids:
    print('  （本会话没有新 child transcript）')
else:
    over = [k for k in kids if k[0] > CHILD_MB_MAX]
    print('  %d 个 transcript，最大 %.1f MB（%s）' % (len(kids), kids[0][0], kids[0][1]))
    for mb, name in kids[:3]:
        print('    %5.1f MB  %s' % (mb, name))
    if over:
        print('  > %.1f MB 的 %d 个（先看它是不是在被要求整读文档/整份报告）' % (CHILD_MB_MAX, len(over)))

print()
print('=== C 固定输入 ===')
print('  由 tools/doc-budget.sh 判定（BRIEFING 字节数 + task 是否要求整读协议文档）')

fail = []
if file_mb > HOST_MB_MAX:
    fail.append('会话 %.1f MB > %.0f MB（该开新会话了）' % (file_mb, HOST_MB_MAX))
if img_tok > IMG_TOKENS_MAX:
    fail.append('图像注入 %.0f token > %.0f（版面验收走数值判据；真要看图先缩到 ≤900px）' % (img_tok, IMG_TOKENS_MAX))
if max(comp, default=0) > SUMMARY_CHARS_MAX:
    fail.append('单份压缩摘要 %d 字符 > %.0f（协议文档在长成怪物）' % (max(comp, default=0), SUMMARY_CHARS_MAX))
# rpiv-todo-state / btw-thread-entry 是宿主插件的状态持久化，不是"通知"：它们的体积由插件决定，
# 拿它判红只会制造告警疲劳。只对子代理通知（customType 以 subagent 开头）施加上限。
sub_notifs = [n for n, t, _ in notifs if t.startswith('subagent')]
if sub_notifs and max(sub_notifs) > NOTIFY_ONE_MAX:
    fail.append('单条子代理通知 %.1f KB > %.1f KB（返回体该只回指针与计数）' % (
        max(sub_notifs) / 1024, NOTIFY_ONE_MAX / 1024))
if notify_total / 1024 > NOTIFY_TOTAL_KB_MAX:
    # 合计口径含插件状态条目（rpiv-todo-state 等）：它们不判单条上限，但一样占宿主的上下文预算
    fail.append('通知合计 %.1f KB > %.0f KB（含插件状态条目）' % (notify_total / 1024, NOTIFY_TOTAL_KB_MAX))
if kids and kids[0][0] > CHILD_MB_MAX:
    fail.append('child transcript %.1f MB > %.1f MB（%s）' % (kids[0][0], CHILD_MB_MAX, kids[0][1]))

print()
if fail:
    print('VERDICT: 脏 —— ')
    for f in fail:
        print('  * ' + f)
    sys.exit(1)
print('VERDICT: 干净')
PY
rc=$?
[ $rc -ne 0 ] && echo "（修法见 docs/workflow-lessons.md §9.σ；固定输入见 tools/doc-budget.sh）"
exit $rc