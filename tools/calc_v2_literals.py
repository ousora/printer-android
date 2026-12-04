#!/usr/bin/env python3
"""tools/calc_v2_literals.py —— S2-P0b R-2 的「第三实现」：把 §2.1/§3.1/§3.2/§4 的公式对
G13..G19 机械重算一遍，打印「期望 ← 算式」账本，供 tools/verify.sh 的 baseline_v2_literals 写死前对账。

**为什么在本目录里（verify r1 的 m2）：** 上一轮这份对账活在 `tmp/`（未跟踪）里，“写死前的对账”
只能对当场跑一遍的那个人说话，下一个读仓库的人重跑不了。判据只扫跟踪文件（workflow §9.u），
所以它必须在 `git ls-files` 里，并且被 `baseline_v2_literals` 真的调起来（`--dump-json`）：
两份独立手实现不一致 ⇒ 判据红并点名分歧字段。

**期望值只从这三样东西来**（R-2）：
  1) docs/layout-spec.md §0.1 的纸张常量 + MM；§0.5 的默认 margin / --trim-inset；§2.1 的格子公式；
     §3.1 的候选枚举；§3.2 的每页缩放；§3.3 的目标函数；§4 的 ctm 四步；
  2) 样张的**实测**尺寸：`pdfinfo` 的 MediaBox、`gs -sDEVICE=bbox` 的墨迹包围盒（下面 SRC_*，
     数值是实测整数 bbox 加减 trim-inset 得到的，不是从 G1x.json 抄的）；
  3) 手算的候选比较（每个用例把 rival 候选的 key 也列出来，证明选中的是 §3.3 的 max-min）。

用法：python3 tools/calc_v2_literals.py            # 只打印算式
      python3 tools/calc_v2_literals.py --vs-golden  # 再与 tests/golden 的实到值并排打印（报告里的「实到」列）
      python3 tools/calc_v2_literals.py --dump-json  # 只印机器可读的期望表（verify.sh 读这份）
"""
from __future__ import annotations

import json
import os
import sys

MM = 72.0 / 25.4                     # §0.1 = 2.834645669291339
A4W, A4H = 595.276, 841.890          # §0.1 A4 纵；A4 横 = 交换得到
MARGIN = 4 * MM                      # §0.5 --margin 默认 4mm
INSET = 1 * MM                       # §0.5 --trim-inset 默认 1mm

# ---- 样张实测尺寸（现生成 tmp/*.pdf 后实测，见报告 §3.0）----
SRC_A4 = {"w": 595.0, "h": 842.0, "ox": 0.0, "oy": 0.0, "note": "MediaBox 595×842（pdfinfo 实测）"}
SRC_SLIDES = {"w": 960.0, "h": 540.0, "ox": 0.0, "oy": 0.0, "note": "MediaBox 960×540（pdfinfo 实测）"}
# a4test.pdf：gs bbox = 29 29 572 813 → trim 后 w/h 各 +2·1mm，原点 −1mm（nup.py: load_sources）
SRC_A4TEST_TRIM = {"w": (572 - 29) + 2 * INSET, "h": (813 - 29) + 2 * INSET,
                   "ox": 29 - INSET, "oy": 29 - INSET, "note": "gs bbox 29 29 572 813 + 2×1mm"}
# inv.pdf：gs bbox = 13 424 582 766（票面 200×120mm 在上）
SRC_INV_TRIM = {"w": (582 - 13) + 2 * INSET, "h": (766 - 424) + 2 * INSET,
                "ox": 13 - INSET, "oy": 424 - INSET, "note": "gs bbox 13 424 582 766 + 2×1mm"}


def cell_wh(sheet_w: float, sheet_h: float, cols: int, rows: int,
            margin: float = MARGIN, gutter: float = 0.0) -> tuple[float, float]:
    """§2.1 单乘式。"""
    return ((sheet_w - 2 * margin - (cols - 1) * gutter) / cols,
            (sheet_h - 2 * margin - (rows - 1) * gutter) / rows)


def page_scale(src: dict, cw: float, ch: float, rotate: bool = False) -> float:
    """§3.2 单个 extra 的 cand = min(cellW/ew, cellH/eh)；extras=[0] 或 [0,180] 用 effW/effH，
    90/270 交换（`--rotate auto` 时取最大，§3.2）。"""
    ew, eh = (src["h"], src["w"]) if rotate else (src["w"], src["h"])
    return min(cw / ew, ch / eh)


def candidate_keys(up: int, orientation: str, srcs: list[dict],
                   margin: float = MARGIN, rotate_auto: bool = False) -> list[tuple]:
    """§3.1 枚举 + §3.3 目标函数（key = min over pages）；返回全部候选供手算核对「选中的最大」。"""
    sizes = [(A4W, A4H)] if orientation == "portrait" else (
        [(A4H, A4W)] if orientation == "landscape" else [(A4W, A4H), (A4H, A4W)])
    out = []
    for (sw, sh) in sizes:
        for cols in range(1, up + 1):
            if up % cols:
                continue
            rows = up // cols
            cw, ch = cell_wh(sw, sh, cols, rows, margin)
            # §3.2：每页取 cand 最大的 extra（auto 时 0/90 都试）；§3.3：版 key = min over 页
            key = min(max(page_scale(s, cw, ch, rot) for rot in ([False, True] if rotate_auto else [False]))
                      for s in srcs)
            out.append((cols, rows, sw, sh, cw, ch, key))
    return out


# ================================================================ 7 条新用例
EXPECT: dict[str, float] = {}


def expect(cid: str, sheet_idx: int, fields: dict[str, float]) -> None:
    """把本实现的期望写进对账表。键名 `<cid>.<版号>.<字段>` 与 verify.sh 的 mine_expect 逐字对应。"""
    for fld, val in fields.items():
        EXPECT[f"{cid}.{sheet_idx}.{fld}"] = val


def ctm_pair(src: dict, cw: float, ch: float, cell_x: float, cell_y: float, scale: float) -> tuple[float, float]:
    """§4 四步的 tx/ty（rotCw=0 时 bx = s·ox、by = s·oy、bw = s·srcW、bh = s·srcH）。"""
    return (cell_x + (cw - scale * src["w"]) / 2 - scale * src["ox"],
            cell_y + (ch - scale * src["h"]) / 2 - scale * src["oy"])


def main() -> None:
    vs_golden = "--vs-golden" in sys.argv
    dump_json = "--dump-json" in sys.argv
    rows = []

    def case(cid, argv, top, cands, winner, srcs, sheets_expect):
        # --dump-json 时 stdout 必须只有一份 JSON（verify.sh 直接 json.loads 它），所以人不看的表不印
        if not dump_json:
            print(f"\n=== {cid}  `{' '.join(argv)}`")
            print(f"    顶层期望：{top}")
            print(f"    §3.1/§3.3 候选（key = min over pages，取最大）：")
        for (c_n, r_n, sw, sh, cw, ch, key) in cands:
            mark = "  ← 选中" if (c_n, r_n, sw, sh) == winner[:3] else ""
            if not dump_json:
                print(f"      {c_n}x{r_n} sheet {sw:.3f}x{sh:.3f} cell {cw:.6f}x{ch:.6f} key {key:.6f}{mark}")
        for label, want, expr, probe in sheets_expect:
            if not dump_json:
                print(f"    {label} 期望 {want} ← {expr}")
            rows.append((cid, label, want, expr, probe))

    # ---- G13 a4test --up 1 --trim --allow-upscale（cap=+∞ 端到端）----
    s = SRC_A4TEST_TRIM
    cw, ch = cell_wh(A4W, A4H, 1, 1)
    g13_scale = min(cw / s["w"], ch / s["h"])
    case("G13", ["tmp/a4test.pdf", "--up", "1", "--trim", "--allow-upscale"],
         {"paper": "a4", "up": 1, "trim": True, "allowUpscale": True, "orientation": "auto",
          "rotate": "none", "reverse": False, "order": "across", "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(1, "auto", [s]), (1, 1, (A4W, A4H)), [s],
         [("sheet 1×1", f"{A4W}×{A4H}", "§0.1 A4 纵（横 1×1 的 key 只有 0.725112，见上面候选表）", lambda d: f"{d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4W} − 2·{MARGIN:.6f})/1", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4H} − 2·{MARGIN:.6f})/1", lambda d: d['sheets'][0]['cellHPt']),
          ("scale", f"{g13_scale:.6f}",
           f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f}) ← 高是限制边；cap=+∞ 不裁剪 ⇒ >1.0",
           lambda d: d['sheets'][0]['minScale']),
          ("ctm[4]", f"{MARGIN + (cw - g13_scale * s['w']) / 2 - g13_scale * s['ox']:.6f}",
           f"§4 tx = cellX(={MARGIN:.6f}) + (cellW − s·{s['w']:.6f})/2 − s·{s['ox']:.6f}",
           lambda d: d['sheets'][0]['placements'][0]['ctm'][4]),
          ("ctm[5]", f"{(A4H - MARGIN - ch) + (ch - g13_scale * s['h']) / 2 - g13_scale * s['oy']:.6f}",
           f"§4 ty = cellY(={A4H - MARGIN - ch:.6f}) + (cellH − s·{s['h']:.6f})/2 − s·{s['oy']:.6f}",
           lambda d: d['sheets'][0]['placements'][0]['ctm'][5])])
    tx4, tx5 = ctm_pair(s, cw, ch, MARGIN, A4H - MARGIN - ch, g13_scale)
    expect("G13", 0, {"cols": 1, "rows": 1, "sheetW": A4W, "sheetH": A4H,
                      "cellW": cw, "cellH": ch, "minScale": g13_scale,
                      "ctm4.slot0": tx4, "ctm5.slot0": tx5})

    # ---- G14 slides --up 9（3×3 整除筛）----
    s = SRC_SLIDES
    cw, ch = cell_wh(A4H, A4W, 3, 3)     # 横 3×3：841.890×595.276
    g14 = min(cw / s["w"], ch / s["h"])
    case("G14", ["tmp/slides.pdf", "--up", "9"],
         {"paper": "a4", "up": 9, "orientation": "auto", "rotate": "none", "trim": False,
          "reverse": False, "order": "across", "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(9, "auto", [s] * 4), (3, 3, (A4H, A4W)), [s],
         [("sheet 3×3", f"{A4H}×{A4W}", "§3.1 up=9 的因子只有 1/3/9 ⇒ 候选只有 1×9/3×3/9×1 ×两向", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4H} − 2·{MARGIN:.6f})/3", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4W} − 2·{MARGIN:.6f})/3", lambda d: d['sheets'][0]['cellHPt']),
          ("scale", f"{g14:.6f}", f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f}) ← 宽是限制边", lambda d: d['sheets'][0]['minScale']),
          ("slots占用", "[0,1,2,3]（9 格只占 4）", "4 页 ÷ up=9 ⇒ 一组 4 页，§2.1 across 的 slot=i", lambda d: [p['slot'] for p in d['sheets'][0]['placements']])])
    expect("G14", 0, {"cols": 3, "rows": 3, "sheetW": A4H, "sheetH": A4W,
                      "cellW": cw, "cellH": ch, "minScale": g14})

    # ---- G15 a4doc --pages 1-6 --up 6 --order down（fix r1：换掉非规格档位 up=3，verify r1 的 B-2）----
    # up=6 的因子 {1,2,3,6} ⇒ 纵/横 × 1×6/2×3/3×2/6×1 共 8 个候选；最大 key 0.340023 在横 3×2。
    # down 序 rows=2 ⇒ 与 across 不同序（旧 up=3 的 rows=1 退化，测不了页序，§12.8）。
    s = SRC_A4
    cw, ch = cell_wh(A4H, A4W, 3, 2)
    g15 = min(cw / s["w"], ch / s["h"])
    case("G15", ["tmp/a4doc.pdf", "--pages", "1-6", "--up", "6", "--order", "down"],
         {"paper": "a4", "up": 6, "order": "down", "orientation": "auto", "rotate": "none",
          "trim": False, "reverse": False, "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(6, "auto", [s] * 6), (3, 2, (A4H, A4W)), [s] * 6,
         [("sheet 3×2", f"{A4H}×{A4W}", "§3.1 `up % cols != 0` 把 cols 削到因子 {1,2,3,6} ⇒ 8 个候选；§3.3 取最大 key 0.340023（横 3×2）", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4H} − 2·{MARGIN:.6f})/3", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4W} − 2·{MARGIN:.6f})/2 ← 高是限制边", lambda d: d['sheets'][0]['cellHPt']),
          ("scale", f"{g15:.6f}", f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f})", lambda d: d['sheets'][0]['minScale']),
          ("页序→slot", "[0,3,1,4,2,5]", "§2.1 down：c=⌊i/rows⌋、r=i mod rows ⇒ (c,r)=(0,0)(0,1)(1,0)(1,1)(2,0)(2,1)；slot=r·cols+c", lambda d: [p['slot'] for p in sorted(d['sheets'][0]['placements'], key=lambda p: p['pageIndex'])]),
          ("slot→pageIndex", "[0,2,4,1,3,5]", "格号升序读页（≠ across 的 [0,1,2,3,4,5] ⇒ down 真可观测）", lambda d: [p['pageIndex'] for p in sorted(d['sheets'][0]['placements'], key=lambda p: p['slot'])]),
          ("满版", "6 页 = 3·2 格", "6 页恰好填满 6 格（旧 G15 的「末版满」死断言已删，m1）", lambda d: (len(d['sheets'][0]['placements']), d['sheets'][0]['cols'] * d['sheets'][0]['rows']))])
    tx4, tx5 = ctm_pair(s, cw, ch, MARGIN, A4W - MARGIN - ch, g15)
    expect("G15", 0, {"cols": 3, "rows": 2, "sheetW": A4H, "sheetH": A4W,
                      "cellW": cw, "cellH": ch, "minScale": g15,
                      "ctm4.slot0": tx4, "ctm5.slot0": tx5})

    # ---- G16 a4doc --pages 1-4 --up 4 --margin 0 ----
    s = SRC_A4
    cw, ch = cell_wh(A4W, A4H, 2, 2, margin=0.0)
    g16 = min(cw / s["w"], ch / s["h"])
    case("G16", ["tmp/a4doc.pdf", "--pages", "1-4", "--up", "4", "--margin", "0"],
         {"paper": "a4", "up": 4, "order": "across", "orientation": "auto", "rotate": "none",
          "trim": False, "reverse": False, "marginMm": 0.0, "gutterMm": 0.0},
         candidate_keys(4, "auto", [s] * 4, margin=0.0), (2, 2, (A4W, A4H)), [s] * 4,
         [("sheet 2×2", f"{A4W}×{A4H}", "§3.1 纵块在前，margin=0 不改变枚举顺序", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4W} − 0)/2 ⇒ cell·cols == sheetW 精确（2·margin 漏乘只在 0 上现形）", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4H} − 0)/2", lambda d: d['sheets'][0]['cellHPt']),
          ("cells[0]", "(0.000000, 420.945000)", "§2.1 x = margin + 0·cellW = 0、y = sheetH − margin − 1·cellH", lambda d: (d['sheets'][0]['cells'][0]['x'], d['sheets'][0]['cells'][0]['y'])),
          ("scale", f"{g16:.6f}", f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f}) ← 高是限制边", lambda d: d['sheets'][0]['minScale'])])
    expect("G16", 0, {"cols": 2, "rows": 2, "sheetW": A4W, "sheetH": A4H,
                      "cellW": cw, "cellH": ch, "minScale": g16})

    # ---- G17 a4doc --pages 1-4 --up 2 --reverse ----
    s = SRC_A4
    cw, ch = cell_wh(A4H, A4W, 2, 1)
    g17 = min(cw / s["w"], ch / s["h"])
    case("G17", ["tmp/a4doc.pdf", "--pages", "1-4", "--up", "2", "--reverse"],
         {"paper": "a4", "up": 2, "order": "across", "orientation": "auto", "rotate": "none",
          "trim": False, "reverse": True, "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(2, "auto", [s] * 4), (2, 1, (A4H, A4W)), [s] * 4,
         [("sheet 2×1", f"{A4H}×{A4W}", "与 G01 同一份候选枚举：reverse 只改页序不改版面（§1.1 loader 页序面）", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4H} − 2·{MARGIN:.6f})/2", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4W} − 2·{MARGIN:.6f})/1", lambda d: d['sheets'][0]['cellHPt']),
          ("scale", f"{g17:.6f}", f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f})", lambda d: d['sheets'][0]['minScale']),
          ("slot→pageIndex", "[3,2,1,0]", "nup.py: load_sources 整表反转 ⇒ 组内页序 (3,2) 然后 (1,0)", lambda d: [p['pageIndex'] for sh in sorted(d['sheets'], key=lambda s: s['sheetIndex']) for p in sorted(sh['placements'], key=lambda p: p['slot'])])])
    for si in (0, 1):
        expect("G17", si, {"cols": 2, "rows": 1, "sheetW": A4H, "sheetH": A4W,
                           "cellW": cw, "cellH": ch, "minScale": g17})

    # ---- G18 inv --up 4 --orientation landscape --rotate auto --trim ----
    s = SRC_INV_TRIM
    cw, ch = cell_wh(A4H, A4W, 2, 2)
    g18 = min(cw / s["w"], ch / s["h"])
    case("G18", ["tmp/inv.pdf", "--up", "4", "--orientation", "landscape", "--rotate", "auto", "--trim"],
         {"paper": "a4", "up": 4, "order": "across", "orientation": "landscape", "rotate": "auto",
          "trim": True, "reverse": False, "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(4, "landscape", [s] * 4, rotate_auto=True), (2, 2, (A4H, A4W)), [s] * 4,
         [("sheet 2×2", f"{A4H}×{A4W}", "§3.1 强制 landscape ⇒ 只枚举横向块（BL-7 修正；旧写法候选恒空）", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("cellW", f"{cw:.6f}", f"({A4H} − 2·{MARGIN:.6f})/2", lambda d: d['sheets'][0]['cellWPt']),
          ("cellH", f"{ch:.6f}", f"({A4W} − 2·{MARGIN:.6f})/2", lambda d: d['sheets'][0]['cellHPt']),
          ("scale", f"{g18:.6f}",
           f"min({cw:.6f}/{s['w']:.6f}={cw / s['w']:.6f}, {ch:.6f}/{s['h']:.6f}={ch / s['h']:.6f})；"
           f"extra=90 给 min({cw:.6f}/{s['h']:.6f}, {ch:.6f}/{s['w']:.6f}) = {min(cw / s['h'], ch / s['w']):.6f} 更小 ⇒ rotateCw=0",
           lambda d: d['sheets'][0]['minScale']),
          ("ctm[4] slot0", f"{MARGIN + (cw - g18 * s['w']) / 2 - g18 * s['ox']:.6f}",
           f"§4 tx = cellX(={MARGIN:.6f}) + (cellW − s·{s['w']:.6f})/2 − s·{s['ox']:.6f} ≠ 0（I2 的原点偏移）",
           lambda d: d['sheets'][0]['placements'][0]['ctm'][4]),
          ("ctm[5] slot0", f"{(A4W - MARGIN - ch) + (ch - g18 * s['h']) / 2 - g18 * s['oy']:.6f}",
           f"§4 ty = cellY(={A4W - MARGIN - ch:.6f}，横向 sheet 高 = {A4W}) + (cellH − s·{s['h']:.6f})/2 − s·{s['oy']:.6f}",
           lambda d: d['sheets'][0]['placements'][0]['ctm'][5]),
          ("rotateCw", "0", "§3.2 取 cand 最大的 extra；extra=90 的 cand 更小 ⇒ 不旋转；effW==srcW", lambda d: [p['rotateCw'] for p in d['sheets'][0]['placements']])])
    expect("G18", 0, {"cols": 2, "rows": 2, "sheetW": A4H, "sheetH": A4W,
                      "cellW": cw, "cellH": ch, "minScale": g18,
                      "ctm4.slot0": MARGIN + (cw - g18 * s['w']) / 2 - g18 * s['ox'],
                      "ctm5.slot0": (A4W - MARGIN - ch) + (ch - g18 * s['h']) / 2 - g18 * s['oy']})

    # ---- G19 inv + a4test + slides --up 6（3 文档跨文档分块）----
    g1 = [dict(SRC_A4)] * 5 + [dict(SRC_SLIDES)]      # 版1 = inv p1..p4 + a4test p1（全 A4 尺寸）+ slides p1
    cw1, ch1 = cell_wh(A4W, A4H, 2, 3)
    k1 = min(min(cw1 / s["w"], ch1 / s["h"]) for s in g1)
    cw2, ch2 = cell_wh(A4H, A4W, 2, 3)
    k2 = min(min(cw2 / s["w"], ch2 / s["h"]) for s in [SRC_SLIDES] * 3)
    case("G19", ["tmp/inv.pdf", "tmp/a4test.pdf", "tmp/slides.pdf", "--up", "6"],
         {"paper": "a4", "up": 6, "order": "across", "orientation": "auto", "rotate": "none",
          "trim": False, "reverse": False, "marginMm": 4.0, "gutterMm": 0.0},
         candidate_keys(6, "auto", g1), (2, 3, (A4W, A4H)), g1,
         [("分组", "6 页 + 3 页", "§2.2 group(i) = pages[i·6 … (i+1)·6)：9 页 ⇒ 版1 满 6、版2 只剩 3（docIndex 0/1/2 在版1 里就混排）", lambda d: [len(s['placements']) for s in d['sheets']]),
          ("版1 2×3 纵", f"{A4W}×{A4H}", "§3.3 版1 的 max-min 候选（与版2 不同 ⇒ 每版独立求解）", lambda d: f"{d['sheets'][0]['cols']}x{d['sheets'][0]['rows']} {d['sheets'][0]['widthPt']}x{d['sheets'][0]['heightPt']}"),
          ("版1 cellW×cellH", f"{cw1:.6f}×{ch1:.6f}", f"({A4W} − 2·{MARGIN:.6f})/2、({A4H} − 2·{MARGIN:.6f})/3", lambda d: (d['sheets'][0]['cellWPt'], d['sheets'][0]['cellHPt'])),
          ("版1 minScale", f"{k1:.6f}", f"min over 页：A4 页 {cw1 / SRC_A4['w']:.6f}/{ch1 / SRC_A4['h']:.6f}→{min(cw1 / SRC_A4['w'], ch1 / SRC_A4['h']):.6f}；"
                                        f"幻灯片 {cw1 / SRC_SLIDES['w']:.6f}/{ch1 / SRC_SLIDES['h']:.6f}→{min(cw1 / SRC_SLIDES['w'], ch1 / SRC_SLIDES['h']):.6f} ← 幻灯片是限制页",
           lambda d: d['sheets'][0]['minScale']),
          ("版2 2×3 横", f"{A4H}×{A4W}", "§3.3 版2（3 页幻灯片）选中横向 2×3：与版1 不同取向", lambda d: f"{d['sheets'][1]['cols']}x{d['sheets'][1]['rows']} {d['sheets'][1]['widthPt']}x{d['sheets'][1]['heightPt']}"),
          ("版2 cellW×cellH", f"{cw2:.6f}×{ch2:.6f}", f"({A4H} − 2·{MARGIN:.6f})/2、({A4W} − 2·{MARGIN:.6f})/3", lambda d: (d['sheets'][1]['cellWPt'], d['sheets'][1]['cellHPt'])),
          ("版2 minScale", f"{k2:.6f}", f"min({cw2 / SRC_SLIDES['w']:.6f}={cw2 / SRC_SLIDES['w']:.6f}, {ch2 / SRC_SLIDES['h']:.6f}={ch2 / SRC_SLIDES['h']:.6f})", lambda d: d['sheets'][1]['minScale']),
          ("docIndex 集", "{0,1,2}", "§1-4 多文件按 argv 顺序给 docIndex（分组不按文档边界，§2.2）",
           lambda d: sorted({p['docIndex'] for sh in d['sheets'] for p in sh['placements']}))])
    expect("G19", 0, {"cols": 2, "rows": 3, "sheetW": A4W, "sheetH": A4H,
                      "cellW": cw1, "cellH": ch1, "minScale": k1})
    expect("G19", 1, {"cols": 2, "rows": 3, "sheetW": A4H, "sheetH": A4W,
                      "cellW": cw2, "cellH": ch2, "minScale": k2})

    if dump_json:
        if not EXPECT:
            print("EXPECT 是空的：第三实现没算出任何期望", file=sys.stderr)
            sys.exit(1)
        print(json.dumps(EXPECT, sort_keys=True, ensure_ascii=False))
        return

    if vs_golden:
        print("\n=== 与 tests/golden 的实到值并排（报告的「实到」列，不参与期望）")
        for cid, label, want, expr, probe in rows:
            doc = json.load(open(os.path.join("tests/golden", f"{cid}.json"), encoding="utf-8"))
            print(f"  {cid:4s} {label:16s} 期望 {want:>24s}  实到 {probe(doc)}")
        for cid in ("G13", "G14", "G15", "G16", "G17", "G18", "G19"):
            doc = json.load(open(os.path.join("tests/golden", f"{cid}.json"), encoding="utf-8"))
            for s in sorted(doc["sheets"], key=lambda s: s["sheetIndex"]):
                print(f"  {cid:4s} 版{s['sheetIndex']} {s['cols']}x{s['rows']} {s['widthPt']}x{s['heightPt']}"
                      f" cell {s['cellWPt']}x{s['cellHPt']} minScale {s['minScale']} landscape {s['landscape']}"
                      f" slots {[p['slot'] for p in s['placements']]} docs {[p['docIndex'] for p in s['placements']]}")


if __name__ == "__main__":
    main()
