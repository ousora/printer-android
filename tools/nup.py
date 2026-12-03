#!/usr/bin/env python3
"""
nup.py —— N 页合一（N-up）矢量拼版原型。

用途：在写 Android/Kotlin 之前，先用 Python(pypdf, BSD) 把版面几何、页序、
缩放、旋转、边距算法定稿并真机打印验证。本文件的 compute_placements()
就是将来 :imposition 模块 LayoutEngine 的规格说明书（1:1 移植到 Kotlin）。

授权链：pypdf = BSD-3 → 与 Android 端 PDFBox(Apache-2.0) 无冲突。

例：
  nup.py slides.pdf -o out.pdf --up 4
  nup.py inv1.pdf inv2.pdf inv3.pdf -o out.pdf --up 6 --border line --label page
  nup.py doc.pdf -o out.pdf --up 2 --order down --rotate none --pages 1-8 --margin 8
  nup.py doc.pdf -o out.pdf --up 4 --one-to-one            # 发票贴票：不缩放
"""
from __future__ import annotations

import argparse
import math
import os
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field

from pypdf import PdfReader, PdfWriter, Transformation

MM = 72.0 / 25.4

# 纸名 -> (宽pt, 高pt) —— 纵向定义，横向由代码交换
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
# 目标机 LJ2268W 实测 media-supported 与自定义上限（需求文档 §3.2）
PRINTER_MAX = (216 * MM, 355.6 * MM)


@dataclass
class SrcPage:
    """一页源文档的几何信息（已折算 /Rotate）。"""

    reader: PdfReader
    index: int
    raw_w: float          # 摆放矩形宽（默认 MediaBox，--trim 时为墨迹包围盒）
    raw_h: float
    ox: float             # 摆放矩形原点（可能非 0）
    oy: float
    page_rot: int         # /Rotate，顺时针度
    doc_id: int = 0       # 多文件合并时的文件序号
    label: str = ""       # 显示用（如 "发票1 p3"）

    @property
    def eff_w(self) -> float:
        return self.raw_h if self.page_rot in (90, 270) else self.raw_w

    @property
    def eff_h(self) -> float:
        return self.raw_w if self.page_rot in (90, 270) else self.raw_h


@dataclass
class Placement:
    page: SrcPage
    slot: int             # 0..N-1，格子里的序号（已按 order 排好）
    scale: float
    rot_cw: int           # 源页 /Rotate + 额外旋转，顺时针度
    x: float = 0.0        # 摆放后的版面坐标（pt，原点左下）
    y: float = 0.0
    w: float = 0.0
    h: float = 0.0
    ctm: tuple = (1, 0, 0, 1, 0, 0)   # 最终 PDF cm 六元组（含源矩形原点偏移）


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


# ---------------------------------------------------------------- 输入

def parse_pages(spec: str | None, n: int) -> list[int]:
    """'1-5,8,10-' / '3,1,2' -> 0-based 索引列表（保持用户给的顺序）。"""
    if not spec:
        return list(range(n))
    out: list[int] = []
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if part == "*":
            out.extend(range(n))
        elif "-" in part or part.endswith("-"):
            if part.endswith("-"):
                a, b = part[:-1], ""
            else:
                a, b = part.split("-", 1)
            start = int(a) - 1 if a else 0
            end = int(b) if b else n
            out.extend(range(start, min(end, n)))
        else:
            out.append(int(part) - 1)
    return [i for i in out if 0 <= i < n]


def gs_bboxes(path: str) -> list[tuple[float, float, float, float]]:
    """用 Ghostscript 的 bbox 设备取每页真实墨迹范围（pt）。
    裁白边不需要裁剪路径：墨迹包围盒之外本来就是空白，直接按包围盒摆放即可。"""
    r = subprocess.run(["gs", "-o", os.devnull, "-sDEVICE=bbox",
                        "-dBATCH", "-dNOPAUSE", path],
                       capture_output=True, text=True)
    out = []
    for line in (r.stderr + r.stdout).splitlines():
        if line.startswith("%%BoundingBox:"):
            try:
                _, a, b, c, d = line.split()
                out.append((float(a), float(b), float(c), float(d)))
            except ValueError:
                pass
    return out


def load_sources(files: list[str], pages_spec: str | None,
                 reverse: bool, trim: bool = False,
                 trim_inset: float = 0.0) -> list[SrcPage]:
    if trim:
        print("  计算墨迹包围盒（gs bbox）…", file=sys.stderr)
    pages: list[SrcPage] = []
    for did, f in enumerate(files):
        rd = PdfReader(f)
        idxs = parse_pages(pages_spec if len(files) == 1 else None, len(rd.pages))
        boxes = gs_bboxes(f) if trim else []
        for k, i in enumerate(idxs):
            pg = rd.pages[i]
            mb = pg.mediabox
            rot = int(pg.get("/Rotate", 0) or 0) % 360
            x0, y0 = float(mb.left), float(mb.bottom)
            w, h = float(mb.width), float(mb.height)
            if trim and i < len(boxes):
                bx0, by0, bx1, by1 = boxes[i]
                # 越界保护：墨迹盒必须落在页面内，否则退回 MediaBox
                if bx1 > bx0 and by1 > by0 and bx0 >= x0 - 2 and by0 >= y0 - 2 \
                   and bx1 <= x0 + w + 2 and by1 <= y0 + h + 2:
                    x0, y0 = bx0 - trim_inset, by0 - trim_inset
                    w, h = (bx1 - bx0) + 2 * trim_inset, (by1 - by0) + 2 * trim_inset
            pages.append(SrcPage(
                reader=rd, index=i,
                raw_w=w, raw_h=h,
                ox=x0, oy=y0,
                page_rot=rot, doc_id=did,
                label=f"{os.path.basename(f)} p{i + 1}",
            ))
    if reverse:
        pages.reverse()
    return pages


# ---------------------------------------------------------------- 版面求解

def slot_of(sheet_index: int, up: int, order: str) -> list[int]:
    """格子填充顺序。order='across' 先横后竖（→↓），'down' 先竖后横（↓→）。"""
    return list(range(up))  # 占位：真实映射在 grid_positions()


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
                   allow_orientation: bool) -> list[tuple[int, int, float, float]]:
    """候选 (cols, rows, sheet_w, sheet_h)：包含纸的纵横两向。"""
    out = []
    sizes = [paper, (paper[1], paper[0])] if allow_orientation else [paper]
    for (sw, sh) in sizes:
        for cols in range(1, up + 1):
            if up % cols:
                continue
            rows = up // cols
            # 格子长宽比要能容得下最常见的源页比例：
            # 纵向纸 + cols<=rows 才是"横页堆叠"的正常形态，排除明显荒谬的组合
            out.append((cols, rows, sw, sh))
    return out


def cell_box(cols: int, rows: int, i: int, order: str,
             sw: float, sh: float, margin: float, gutter: float):
    """第 i 格的版面矩形（原点左下，y 向上）。"""
    cw = (sw - 2 * margin - (cols - 1) * gutter) / cols
    ch = (sh - 2 * margin - (rows - 1) * gutter) / rows
    c, r = grid_positions(cols, rows, order)[i]
    x = margin + c * (cw + gutter)
    y = sh - margin - (r + 1) * ch          # 第 0 行在顶部
    return x, y, cw, ch


def place_matrix(rot_cw: float, s: float, tx: float, ty: float):
    """PDF cm 六元组：平移(-origin) → 缩放 → 顺时针旋转 → 平移到格子。
    约定 [a b c d e f] 作用于行向量 [x y 1]。"""
    a = math.radians(-rot_cw)          # PDF y 轴向上：顺时针 = 负角
    ca, sa = math.cos(a), math.sin(a)
    return (s * ca, s * sa, -s * sa, s * ca, tx, ty)


def transformed_bbox(raw_w, raw_h, ox, oy, rot_cw, s):
    """源矩形 [ox, ox+raw_w] x [oy, oy+raw_h] 经 缩放+旋转（不平移）后的包围盒。
    注意：内容流坐标是整页坐标，所以必须带上源矩形原点 ox/oy，
    否则裁白边（ox/oy != 0）时内容会被推到页面外（本函数曾踩过这个 bug）。"""
    a, b, c, d, _, _ = place_matrix(rot_cw, s, 0, 0)
    xs, ys = [], []
    for (x, y) in ((ox, oy), (ox + raw_w, oy), (ox, oy + raw_h), (ox + raw_w, oy + raw_h)):
        xs.append(a * x + c * y)
        ys.append(b * x + d * y)
    return min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys)


def solve_sheet(pages: list[SrcPage], up: int, paper, margin: float,
                gutter: float, order: str, allow_rotate: bool,
                one_to_one: bool, orientation: str, allow_upscale: bool = False):
    """在候选版面中选"最小缩放比例最大"的那个（保证同版内字号一致）。"""
    group = pages
    cap = float("inf") if allow_upscale else 1.0
    allow_orient = orientation == "auto"
    best = None
    for (cols, rows, sw, sh) in layout_options(up, paper, allow_orient):
        if orientation == "portrait" and sw > sh:
            continue
        if orientation == "landscape" and sh > sw:
            continue
        scales = []
        ok = True
        for i, pg in enumerate(group):
            if i >= cols * rows:
                break
            _, _, cw, ch = cell_box(cols, rows, i, order, sw, sh, margin, gutter)
            s = None
            for extra in ([0, 90, 270] if allow_rotate else [0]):
                rot = (pg.page_rot + extra) % 360
                # 源页显示尺寸（已含 /Rotate），再叠加 extra 旋转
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
        raise SystemExit(f"无法为 {len(group)} 页找到可用版面（up={up}）")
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
            print(f"  ! 1:1 放不下，已改为缩放: {pg.label}", file=sys.stderr)
        s, extra = max(cands, key=lambda t: t[0])
        rot = (pg.page_rot + extra) % 360
        # 先以零平移求包围盒，再在格子内居中，最后把平移写进 cm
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


# ---------------------------------------------------------------- 输出

def overlay_pdf(sheet: Sheet, n_pages: int, up: int, order: str, margin: float,
                gutter: float, border: str, label: str, sheet_no: int,
                total: int, path: str) -> None:
    """用 Ghostscript 生成一张同尺寸的空格线/页码图层，再叠到拼版结果上。
    （Kotlin 端直接往内容流里写 re/S 与 Tj，不需要这一步。）"""
    W, H = sheet.sheet_w, sheet.sheet_h
    lines = [f"<< /PageSize [{W:.3f} {H:.3f}] >> setpagedevice",
             "0 setgray", "0.6 setlinewidth"]
    if border in ("line", "thin"):
        for i in range(up):
            x, y, cw, ch = cell_box(sheet.cols, sheet.rows, i, order, W, H, margin, gutter)
            lines.append(
                f"newpath {x:.3f} {y:.3f} moveto "
                f"{x + cw:.3f} {y:.3f} lineto {x + cw:.3f} {y + ch:.3f} lineto "
                f"{x:.3f} {y + ch:.3f} lineto closepath stroke")
    if label != "none":
        lines.append("/Helvetica findfont 7 scalefont setfont")
        for i, pl in enumerate(sheet.placements):
            src = pl.page.index + 1
            txt = (f"{sheet_no}/{total}  p{src}" if label == "page"
                   else f"slot {i + 1}: p{src} x{pl.scale:.2f}")
            x, y, cw, ch = cell_box(sheet.cols, sheet.rows, i, order, W, H, margin, gutter)
            lines.append(f"{x + 2:.3f} {y + 2:.3f} moveto ({txt}) show")
    lines.append("showpage")
    ps = path + ".ps"
    open(ps, "w").write("\n".join(lines) + "\n%%EOF\n")
    subprocess.run(["gs", "-q", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pdfwrite",
                    f"-sOutputFile={path}", ps], check=True)


def build(args) -> None:
    pages = load_sources(args.files, args.pages, args.reverse,
                         args.trim, args.trim_inset * MM)
    if not pages:
        raise SystemExit("没有可用页面")
    paper = PAPERS[args.paper]
    margin = args.margin * MM
    gutter = args.gutter * MM
    up = args.cols * args.rows if (args.cols and args.rows) else args.up

    if args.one_to_one:
        groups: list[list[SrcPage]] = []
        buf: list[SrcPage] = []
        for pg in pages:
            trial = buf + [pg]
            try:
                sh = solve_sheet(trial, up, paper, margin, gutter, args.order,
                                 args.rotate == "auto", True, args.orientation,
                                 args.allow_upscale)
                fits = len(sh.placements) == len(trial)
            except SystemExit:
                fits = False
            if fits:
                buf = trial
            else:
                if not buf:
                    raise SystemExit(f"1:1 模式下单页也放不下：{pg.label} "
                                     f"{pg.eff_w / MM:.0f}x{pg.eff_h / MM:.0f}mm")
                groups.append(buf)
                buf = [pg]
        if buf:
            groups.append(buf)
        specs = groups
    else:
        specs = [pages[i:i + up] for i in range(0, len(pages), up)]

    writer = PdfWriter()
    total = len(specs)
    report = []
    for si, group in enumerate(specs, start=1):
        sheet = solve_sheet(group, up, paper, margin, gutter, args.order,
                            args.rotate == "auto", args.one_to_one,
                            args.orientation, args.allow_upscale)
        target = writer.add_blank_page(width=sheet.sheet_w, height=sheet.sheet_h)
        for pl in sheet.placements:
            src = pl.page.reader.pages[pl.page.index]
            # ctm 已在 solve_sheet 里算好（含源矩形原点偏移），这里不再重算
            target.merge_transformed_page(src, Transformation(pl.ctm),
                                          over=True, expand=False)
        if args.border != "none" or args.label != "none":
            tmp = os.path.join(tempfile.gettempdir(), f"nup_ov_{si}.pdf")
            overlay_pdf(sheet, len(group), up, args.order, margin, gutter,
                        args.border, args.label, si, total, tmp)
            ov = PdfReader(tmp).pages[0]
            target.merge_page(ov, over=True)
        report.append((si, sheet, min(p.scale for p in sheet.placements)))

    with open(args.output, "wb") as fh:
        writer.write(fh)

    print(f"输出 {args.output}")
    print(f"  源 {len(pages)} 页 → 版 {total} 张（up={up}），纸 {args.paper} "
          f"{PAPERS[args.paper][0] / MM:.0f}x{PAPERS[args.paper][1] / MM:.0f}mm")
    for (si, sheet, smin) in report[: args.report_max]:
        orient = "横" if sheet.sheet_w > sheet.sheet_h else "纵"
        print(f"  版{si}: {sheet.cols}列x{sheet.rows}行 {orient} "
              f"缩放={smin * 100:.1f}%  摆放={len(sheet.placements)}/{sheet.up}")
    if report:
        base = PAPERS[args.paper]
        print(f"  等效字号：源 24pt → 约 {24 * report[0][2]:.1f}pt")


def main() -> None:
    ap = argparse.ArgumentParser(description="N-up 矢量拼版原型")
    ap.add_argument("files", nargs="+")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--up", type=int, default=4, choices=(1, 2, 3, 4, 6, 8, 9, 16))
    ap.add_argument("--cols", type=int, default=None)
    ap.add_argument("--rows", type=int, default=None)
    ap.add_argument("--paper", default="a4", choices=sorted(PAPERS))
    ap.add_argument("--margin", type=float, default=4.0, help="页边距 mm（默认 4，实测不可打印区）")
    ap.add_argument("--gutter", type=float, default=0.0, help="格子间距 mm")
    ap.add_argument("--order", default="across", choices=("across", "down"))
    # 默认不允许旋转：源页方向保真 > 缩放最大化（需求 FR-222）。
    # 实测教训：以"缩放最大"为目标会把 16:9 幻灯片全部竖过来塞进 3 列窄格。
    ap.add_argument("--rotate", default="none", choices=("auto", "none"),
                    help="auto=允许旋转格子以放大（默认关，保源页方向）")
    ap.add_argument("--orientation", default="auto",
                    choices=("auto", "portrait", "landscape"))
    ap.add_argument("--pages", default=None, help="如 1-5,8,10-")
    ap.add_argument("--reverse", action="store_true")
    ap.add_argument("--border", default="none", choices=("none", "line", "thin"))
    ap.add_argument("--label", default="none", choices=("none", "page", "slot"))
    ap.add_argument("--one-to-one", action="store_true", help="不缩放（发票贴票）")
    ap.add_argument("--trim", action="store_true",
                    help="裁掉源页白边，按墨迹包围盒摆放（发票/单据收益最大）")
    ap.add_argument("--trim-inset", type=float, default=1.0, help="裁切保留边 mm")
    ap.add_argument("--allow-upscale", action="store_true",
                    help="允许放大超过 100%%（默认关：裁白边后格子比内容大时不得无限放大）")
    ap.add_argument("--report-max", type=int, default=4)
    build(ap.parse_args())


if __name__ == "__main__":
    main()
