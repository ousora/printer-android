#!/usr/bin/env python3
"""
nupgeom.py —— **归因参照实现**（不是交付物、不是引擎）。

身份（brief §8 Q2 裁定 + verify.sh 判据 `nupgeom_ref_only`）：
  · 只搬 `nup.py` §6.4 标 ✅ 的**纯几何函数**，零 pypdf / 零 ghostscript / 零 subprocess；
  · 输入 = `tests/fixtures/Gxx.json` 的 `SourcePage[] + LayoutSpec`（brief §6.3）；
  · 用途 = S2 runner 报红时，在**裸 PATH** 下当场区分「基准错 / Kotlin 错 / 原型 `nup.py` 错」；
  · **不许被 verify.sh 之外的任何构建/交付路径引用**，也不许被 `:core` 或 `:cli` 当实现。
  · `nup.py` 本身零改动：这里的代码是从它复制来的（搬代码不改语义，CLI 产物逐字节不变）。

与 `nup.py` 的唯一结构性差别（S2-P0 边界，brief §6.4）：
  · `SrcPage` 没有 `reader/index` 之外的 PDF 依赖：`reader` 字段不存在；
  · `load_sources()` 的"读 MediaBox + gs bbox"那一半不移植，摆放矩形直接由 fixture 给出；
  · `gs_bboxes() / overlay_pdf() / build() / golden_build() / main() / parse_pages()` 不移植。

用法：
  python3 tools/nupgeom.py --fixture tests/fixtures/G01.json          # 单用例 → stdout JSON
  python3 tools/nupgeom.py --fixtures tests/fixtures --out tmp/nupgeom # 清单里的全部用例 → tmp/nupgeom/GNN.json

用例清单不写死在本文件里（S2-P0b §R-3）：`--fixtures` 模式从 `tests/golden/manifest.txt`
（`tools/gen_golden.sh` 的 `^gen ` 行的机械派生物）读 id。**只读 id**，不读它的任何数值。
"""
from __future__ import annotations

import argparse
import json
import math
import os
from dataclasses import dataclass, field

MM = 72.0 / 25.4

# 与 nup.py:PAPERS 逐字相同（复制，不是 import）
PAPERS = {
    "a4": (595.276 * MM / MM, 841.890 * MM / MM),  # 210x297
    "a5": (419.528, 595.276),                      # 148x210
    "a6": (297.638, 419.528),                      # 105x148
    "b5": (515.906, 728.504),                      # JIS B5 182x257
    "b6": (362.268, 515.906),                      # JIS B6 128x182
    "letter": (612.0, 792.0),
    "legal": (612.0, 1008.0),
    "executive": (540.0, 720.0),
    "16k": (185 * MM, 260 * MM),                   # 国产 16 开
}


@dataclass
class SrcPage:
    """一页源文档的摆放几何（已折算 /Rotate）。字段来自 fixture，值取自基准 JSON 的 src* 字段。"""

    index: int
    raw_w: float
    raw_h: float
    ox: float
    oy: float
    page_rot: int
    doc_id: int = 0
    label: str = ""

    @property
    def eff_w(self) -> float:
        return self.raw_h if self.page_rot in (90, 270) else self.raw_w

    @property
    def eff_h(self) -> float:
        return self.raw_w if self.page_rot in (90, 270) else self.raw_h


@dataclass
class Placement:
    page: SrcPage
    slot: int             # 组内**枚举序号**（页序）；导出时换成物理格号，见 physical_slot()
    scale: float
    rot_cw: int
    x: float = 0.0
    y: float = 0.0
    w: float = 0.0
    h: float = 0.0
    ctm: tuple = (1, 0, 0, 1, 0, 0)


@dataclass
class Sheet:
    cols: int
    rows: int
    sheet_w: float
    sheet_h: float
    placements: list[Placement] = field(default_factory=list)

    @property
    def up(self) -> int:
        return self.cols * self.rows


class NoLayout(SystemExit):
    """候选版面全灭（layout-spec §7.2 的 `no-layout`）。"""


# ---------------------------------------------------------------- 纯几何（逐字复制自 nup.py）

def grid_positions(cols: int, rows: int, order: str) -> list[tuple[int, int]]:
    """返回 N 个 (col, row)，row 从顶部数（阅读顺序，非版面 y）。"""
    pts: list[tuple[int, int]] = []
    if order == "across":
        for r in range(rows):
            for c in range(cols):
                pts.append((c, r))
    else:  # down
        for c in range(cols):
            for r in range(rows):
                pts.append((c, r))
    return pts


def layout_options(up: int, paper: tuple[float, float],
                   orientation: str) -> list[tuple[int, int, float, float]]:
    """候选 (cols, rows, sheet_w, sheet_h)：**强制方向选定纸张尺寸**，纵向先、横向后，cols 升序
    （§3.1 的规范顺序，2026-12-04 BL-7 修正后与 nup.py 同构）。正方形纸两向相同 ⇒ 去重。"""
    out = []
    if orientation == "portrait":
        sizes = [paper]
    elif orientation == "landscape":
        sizes = [(paper[1], paper[0])]
    else:  # auto
        sizes = [paper, (paper[1], paper[0])]
    sizes = list(dict.fromkeys(sizes))          # 正方形纸去重（保序）
    for (sw, sh) in sizes:
        for cols in range(1, up + 1):
            if up % cols:
                continue
            rows = up // cols
            out.append((cols, rows, sw, sh))
    return out


def cell_box(cols: int, rows: int, i: int, order: str,
             sw: float, sh: float, margin: float, gutter: float):
    """第 i 格的版面矩形（原点左下，y 向上）。**单乘式**（§6.2：不许写成累加）。"""
    cw = (sw - 2 * margin - (cols - 1) * gutter) / cols
    ch = (sh - 2 * margin - (rows - 1) * gutter) / rows
    c, r = grid_positions(cols, rows, order)[i]
    x = margin + c * (cw + gutter)
    y = sh - margin - (r + 1) * ch          # 第 0 行在顶部
    return x, y, cw, ch


def place_matrix(rot_cw: float, s: float, tx: float, ty: float):
    """PDF cm 六元组：平移(-origin) → 缩放 → 顺时针旋转 → 平移到格子。[a b c d e f] 作用于行向量。"""
    a = math.radians(-rot_cw)
    ca, sa = math.cos(a), math.sin(a)
    return (s * ca, s * sa, -s * sa, s * ca, tx, ty)


def transformed_bbox(raw_w, raw_h, ox, oy, rot_cw, s):
    """源矩形 [ox, ox+raw_w] x [oy, oy+raw_h] 经 缩放+旋转（不平移）后的包围盒。
    必须带 ox/oy（I2 的坑：layout-spec §4「为什么写成四步」）。"""
    a, b, c, d, _, _ = place_matrix(rot_cw, s, 0, 0)
    xs, ys = [], []
    for (x, y) in ((ox, oy), (ox + raw_w, oy), (ox, oy + raw_h), (ox + raw_w, oy + raw_h)):
        xs.append(a * x + c * y)
        ys.append(b * x + d * y)
    return min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys)


def physical_slot(cols: int, rows: int, i: int, order: str) -> int:
    """组内枚举序号 i（页序）→ 物理格号 r*cols + c。"""
    c, r = grid_positions(cols, rows, order)[i]
    return r * cols + c


def r6(v: float) -> float:
    """基准侧量化器：与 Python round() 同（HALF_EVEN）。Kotlin 端对齐方式见 brief §6.4。"""
    return round(float(v), 6)


def warning_json(code: str, severity: str, pg: SrcPage, message: str) -> dict:
    return {"code": code, "severity": severity,
            "docIndex": pg.doc_id, "pageIndex": pg.index,
            "srcLabel": pg.label, "message": message}


def plan_groups(pages: list[SrcPage], up: int, paper, margin: float, gutter: float,
                order: str, allow_rotate: bool, one_to_one: bool, orientation: str,
                allow_upscale: bool, warnings: list | None = None) -> list[list[SrcPage]]:
    if not one_to_one:
        return [pages[i:i + up] for i in range(0, len(pages), up)]
    groups: list[list[SrcPage]] = []
    buf: list[SrcPage] = []
    for pg in pages:
        trial = buf + [pg]
        try:
            sh = solve_sheet(trial, up, paper, margin, gutter, order,
                             allow_rotate, True, orientation, allow_upscale)
            fits = len(sh.placements) == len(trial)
        except SystemExit:
            fits = False
        if fits:
            buf = trial
        else:
            if not buf:
                if warnings is None:
                    raise SystemExit(f"1:1 模式下单页也放不下：{pg.label} "
                                     f"{pg.eff_w / MM:.0f}x{pg.eff_h / MM:.0f}mm")
                groups.append([pg])
                buf = []
                continue
            groups.append(buf)
            buf = [pg]
    if buf:
        groups.append(buf)
    return groups


def solve_sheet(pages: list[SrcPage], up: int, paper, margin: float,
                gutter: float, order: str, allow_rotate: bool,
                one_to_one: bool, orientation: str, allow_upscale: bool = False):
    group = pages
    cap = float("inf") if allow_upscale else 1.0
    best = None
    for (cols, rows, sw, sh) in layout_options(up, paper, orientation):
        # §3.1（2026-12-04 修正）：方向已在 layout_options() 里选定尺寸，这里不再过滤（与 nup.py 同步）
        scales = []
        ok = True
        for i, pg in enumerate(group):
            if i >= cols * rows:
                break
            _, _, cw, ch = cell_box(cols, rows, i, order, sw, sh, margin, gutter)
            s = None
            for extra in ([0, 90, 270] if allow_rotate else [0]):
                rot = (pg.page_rot + extra) % 360
                ew, eh = (pg.eff_w, pg.eff_h) if extra == 0 else (pg.eff_h, pg.eff_w)
                cand = min(cw / ew, ch / eh)
                if one_to_one:
                    if ew <= cw and eh <= ch:
                        cand = 1.0
                    else:
                        continue
                cand = min(cand, cap)
                if s is None or cand > s[0]:
                    s = (cand, extra)
            if s is None:
                ok = False
                break
            scales.append(s[0])
        if not ok or not scales:
            continue
        key = min(scales)
        if best is None or key > best[0]:
            best = (key, cols, rows, sw, sh)
    if best is None:
        raise NoLayout(f"无法为 {len(group)} 页找到可用版面（up={up}）")
    _, cols, rows, sw, sh = best
    sheet = Sheet(cols, rows, sw, sh)

    for i, pg in enumerate(group):
        if i >= cols * rows:
            break
        x, y, cw, ch = cell_box(cols, rows, i, order, sw, sh, margin, gutter)
        cands = []
        for extra in ([0, 90, 180, 270] if allow_rotate else [0]):
            ew, eh = (pg.eff_w, pg.eff_h) if extra in (0, 180) else (pg.eff_h, pg.eff_w)
            s = min(cw / ew, ch / eh)
            if one_to_one:
                if not (ew <= cw and eh <= ch):
                    continue
                s = 1.0
            cands.append((min(s, cap), extra))
        if one_to_one and not cands:
            ew, eh = pg.eff_w, pg.eff_h
            cands = [(min(min(cw / ew, ch / eh), cap), 0)]
        s, extra = max(cands, key=lambda t: t[0])
        rot = (pg.page_rot + extra) % 360
        bx, by, bw, bh = transformed_bbox(pg.raw_w, pg.raw_h,
                                          pg.ox, pg.oy, rot, s)
        tx = x + (cw - bw) / 2 - bx
        ty = y + (ch - bh) / 2 - by
        a, b, c, d, _, _ = place_matrix(rot, s, 0, 0)
        pl = Placement(page=pg, slot=i, scale=s, rot_cw=rot,
                       x=bx + tx, y=by + ty, w=bw, h=bh,
                       ctm=(a, b, c, d, tx, ty))
        sheet.placements.append(pl)
    return sheet


def solve_sheet_for_golden(group: list[SrcPage], up: int, paper, margin: float,
                           gutter: float, order: str, allow_rotate: bool,
                           one_to_one: bool, orientation: str, allow_upscale: bool,
                           warnings: list) -> Sheet:
    """--golden 专用分支（layout-spec §9.5）：借非 1:1 候选 → 强制 scale=1.0 → 按 §4 重算 → 记 warning。"""
    try:
        return solve_sheet(group, up, paper, margin, gutter, order, allow_rotate,
                           one_to_one, orientation, allow_upscale)
    except SystemExit:
        if not one_to_one:
            raise
        sheet = solve_sheet(group, up, paper, margin, gutter, order, allow_rotate,
                            False, orientation, allow_upscale)
        for pl in sheet.placements:
            x, y, cw, ch = cell_box(sheet.cols, sheet.rows, pl.slot, order,
                                    sheet.sheet_w, sheet.sheet_h, margin, gutter)
            s = 1.0
            bx, by, bw, bh = transformed_bbox(pl.page.raw_w, pl.page.raw_h,
                                              pl.page.ox, pl.page.oy, pl.rot_cw, s)
            tx = x + (cw - bw) / 2 - bx
            ty = y + (ch - bh) / 2 - by
            a, b, c, d, _, _ = place_matrix(pl.rot_cw, s, 0, 0)
            pl.scale, pl.x, pl.y, pl.w, pl.h = s, bx + tx, by + ty, bw, bh
            pl.ctm = (a, b, c, d, tx, ty)
            warnings.append(warning_json(
                "one-to-one-does-not-fit", "warning", pl.page,
                f"1:1 放不下：{pl.page.label} {pl.page.eff_w / MM:.1f}x{pl.page.eff_h / MM:.1f}mm"
                f"（格 {cw / MM:.1f}x{ch / MM:.1f}mm），未缩放"))
        return sheet


def sheet_to_json(sheet: Sheet, order: str, margin: float, gutter: float,
                  sheet_no: int) -> dict:
    n = sheet.cols * sheet.rows
    cell_at: list = [None] * n
    for i in range(n):
        c, r = grid_positions(sheet.cols, sheet.rows, order)[i]
        cell_at[r * sheet.cols + c] = cell_box(sheet.cols, sheet.rows, i, order,
                                               sheet.sheet_w, sheet.sheet_h,
                                               margin, gutter)
    cells = [{"slot": k, "x": r6(c[0]), "y": r6(c[1]), "w": r6(c[2]), "h": r6(c[3])}
             for k, c in enumerate(cell_at)]
    placements = []
    for pl in sheet.placements:
        slot = physical_slot(sheet.cols, sheet.rows, pl.slot, order)
        cx, cy, cw, ch = cell_at[slot]
        fits = (pl.x >= cx - 1e-9 and pl.y >= cy - 1e-9
                and pl.x + pl.w <= cx + cw + 1e-9
                and pl.y + pl.h <= cy + ch + 1e-9)
        placements.append({
            "slot": slot,
            "docIndex": pl.page.doc_id,
            "pageIndex": pl.page.index,
            "srcLabel": pl.page.label,
            "srcWidthPt": r6(pl.page.raw_w),
            "srcHeightPt": r6(pl.page.raw_h),
            "srcOriginXpt": r6(pl.page.ox),
            "srcOriginYpt": r6(pl.page.oy),
            "pageRotate": pl.page.page_rot,
            "effWidthPt": r6(pl.page.eff_w),
            "effHeightPt": r6(pl.page.eff_h),
            "scale": r6(pl.scale),
            "rotateCw": pl.rot_cw,
            "cell": {"slot": slot, "x": r6(cx), "y": r6(cy), "w": r6(cw), "h": r6(ch)},
            "rect": {"x": r6(pl.x), "y": r6(pl.y), "w": r6(pl.w), "h": r6(pl.h)},
            "ctm": [r6(v) for v in pl.ctm],
            "fitsInCell": fits,
        })
    return {
        "sheetIndex": sheet_no,
        "widthPt": r6(sheet.sheet_w),
        "heightPt": r6(sheet.sheet_h),
        "cols": sheet.cols,
        "rows": sheet.rows,
        "up": sheet.up,
        "landscape": sheet.sheet_w > sheet.sheet_h,
        "cellWPt": r6(cell_at[0][2]),
        "cellHPt": r6(cell_at[0][3]),
        "cells": cells,
        "minScale": r6(min(p["scale"] for p in placements)) if placements else None,
        "placements": placements,
    }


# ---------------------------------------------------------------- fixture 回放

def pages_from_fixture(fx: dict) -> list[SrcPage]:
    """fixture 的 sourcePages[] → SrcPage[]（保持数组顺序 = 引擎输入顺序）。"""
    return [SrcPage(index=sp["pageIndex"], raw_w=sp["widthPt"], raw_h=sp["heightPt"],
                    ox=sp["originXpt"], oy=sp["originYpt"], page_rot=sp["rotate"],
                    doc_id=sp["docIndex"], label=sp["srcLabel"])
            for sp in fx["sourcePages"]]


def run_fixture(fx: dict) -> dict:
    """把一个 fixture 跑成与基准 JSON 可比的结构（只比 sheets/warnings）。"""
    spec = fx["layoutSpec"]
    paper = PAPERS[spec["paper"]]
    margin = spec["marginMm"] * MM
    gutter = spec["gutterMm"] * MM
    allow_rotate = spec["rotate"] == "auto"
    pages = pages_from_fixture(fx)
    warnings: list = []
    specs = plan_groups(pages, spec["up"], paper, margin, gutter, spec["order"],
                        allow_rotate, spec["oneToOne"], spec["orientation"],
                        spec["allowUpscale"],
                        warnings if spec["oneToOne"] else None)
    sheets = [solve_sheet_for_golden(g, spec["up"], paper, margin, gutter, spec["order"],
                                     allow_rotate, spec["oneToOne"], spec["orientation"],
                                     spec["allowUpscale"], warnings)
              for g in specs]
    return {"case": fx["case"], "schema": 1,
            "sheets": [sheet_to_json(s, spec["order"], margin, gutter, i)
                       for i, s in enumerate(sheets, start=1)],
            "warnings": warnings}


def main() -> None:
    ap = argparse.ArgumentParser(description="S2-P0 归因参照实现（纯几何，无 pypdf/gs）")
    ap.add_argument("--fixture", help="单个 fixture JSON")
    ap.add_argument("--fixtures", help="fixture 目录（跑用例清单里的全部用例）")
    ap.add_argument("--manifest", default="tests/golden/manifest.txt",
                    help="用例清单（gen_golden.sh 的 ^gen 行派生；只取每行的 id）")
    ap.add_argument("--out", help="输出目录（每个用例一个 JSON）")
    ap.add_argument("--compare", help="基准目录：跑完后逐字段对比并打印最大偏差")
    args = ap.parse_args()
    if not args.fixture and not args.fixtures:
        ap.error("给 --fixture 或 --fixtures 之一")
    if args.fixture:
        files = [args.fixture]
    else:
        if not os.path.isfile(args.manifest):
            raise SystemExit(f"nupgeom: 找不到用例清单 {args.manifest}（先跑 tools/gen_golden.sh；不许退化成写死的序号表）")
        cases = [ln.split("\t")[0] for ln in open(args.manifest, encoding="utf-8") if ln.strip()]
        if not cases:
            raise SystemExit(f"nupgeom: 用例清单 {args.manifest} 是空的")
        files = [os.path.join(args.fixtures, f"{c}.json") for c in sorted(cases)]
    results = {}
    for f in files:
        with open(f, encoding="utf-8") as fh:
            fx = json.load(fh)
        results[fx["case"]] = run_fixture(fx)
    if args.out:
        os.makedirs(args.out, exist_ok=True)
        for case, doc in results.items():
            with open(os.path.join(args.out, f"{case}.json"), "w", encoding="utf-8") as fh:
                json.dump(doc, fh, sort_keys=True, indent=2, ensure_ascii=False)
                fh.write("\n")
    if args.compare:
        tiers = {"scale": 1e-6, "ctm_abcd": 1e-6, "rect_src": 5e-6, "cell": 1e-5, "ctm_ef": 1e-4}
        worst: dict[str, tuple[float, str]] = {}
        bad = []
        for case, doc in results.items():
            with open(os.path.join(args.compare, f"{case}.json"), encoding="utf-8") as fh:
                gold = json.load(fh)
            for gs, ks in zip(sorted(gold["sheets"], key=lambda s: s["sheetIndex"]),
                              sorted(doc["sheets"], key=lambda s: s["sheetIndex"])):
                for gp, kp in zip(sorted(gs["placements"], key=lambda p: p["slot"]),
                                  sorted(ks["placements"], key=lambda p: p["slot"])):
                    groups = {
                        "scale": [gp["scale"] - kp["scale"]],
                        "ctm_abcd": [gp["ctm"][i] - kp["ctm"][i] for i in range(4)],
                        "ctm_ef": [gp["ctm"][4] - kp["ctm"][4], gp["ctm"][5] - kp["ctm"][5]],
                        "rect_src": ([gp["rect"][k] - kp["rect"][k] for k in ("x", "y", "w", "h")]
                                     + [gp["srcWidthPt"] - kp["srcWidthPt"],
                                        gp["srcHeightPt"] - kp["srcHeightPt"],
                                        gp["srcOriginXpt"] - kp["srcOriginXpt"],
                                        gp["srcOriginYpt"] - kp["srcOriginYpt"]]),
                        "cell": [gp["cell"][k] - kp["cell"][k] for k in ("x", "y", "w", "h")],
                    }
                    for tier, diffs in groups.items():
                        m = max(abs(d) for d in diffs)
                        tag = f"{case}/slot{gp['slot']}"
                        if m > worst.get(tier, (0.0, ""))[0]:
                            worst[tier] = (m, tag)
                        if m > tiers[tier]:
                            bad.append(f"{tag} {tier}: {m:.3e} > {tiers[tier]:.0e}")
        for tier, (m, tag) in worst.items():
            print(f"{tier:9s} max dev {m:.3e} ({tag}) tol {tiers[tier]:.0e}")
        if bad:
            print("RED: " + "; ".join(bad[:10]))
            raise SystemExit(1)
        print(f"nupgeom 参照实现：{len(results)} 用例全部落在容差内")
    else:
        for case, doc in results.items():
            print(json.dumps(doc, sort_keys=True, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
