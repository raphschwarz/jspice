#!/usr/bin/env python3
"""KiCad's own side of a panel, for checking the port's panels (KiCadRouter's Panel) against: given the plan of a panel
the port made (PLAN.json: the panel's file, the boards it is made of, and for each copy which board, the angle and
centre KiCad's Rotate turns it by and the vector its Move moves it by, nm, and what follows its footprints'
references), through KiCad's pcbnew module:

- the same grid made by KiCad itself: the first board opened, and for every other copy the board appended into it by
  KiCad's own append (PCB_IO_KICAD_SEXPR's LoadBoard with a board to append to, what File ▸ Append Board reads a
  board with: new ids, nets by name, groups' members by their new ids; the footprints' links to their symbols kept,
  as PCB_CONTROL::placeBoardItems keeps them for an appended board's items, which are the board's own by then), each
  copy's items turned and moved by KiCad's own Rotate and Move, saved as PANEL.grid.kicad_pcb;
- the port's panel as KiCad reads and writes it again, PANEL.resaved.kicad_pcb, and each board as KiCad reads and
  writes it again, BOARD.resaved.kicad_pcb (for what KiCad writes otherwise than it read it);
- PANEL.panel (JSON): for each copy, the board's items that pcbnew does not find on the panel at their place (their
  kind, layers, net's name and sizes, and their points turned and moved, to the nanometre; a footprint of a copy turned
  half round within a nanometre, as KiCad reads its drawings' and pads' points from the file, from the footprint's
  place and their own) and how many it does, and how many of them within a nanometre;
  the panel's items that are no copy's; the panel's outline as KiCad makes a polygon of it (how many outlines and
  holes, its area), and each board's own, with how much more area it has for each of its rounded rectangles than
  with that one drawn as the panel draws one it takes apart, its sides and arcs.

A tuning pattern's own lines (PCB_GENERATOR, which pcbnew's Python does not reach) are not moved in the grid: only its
tracks, which are the board's.

    panels.py PLAN.json
"""

import ctypes
import json
import math
import os
import sys
from collections import Counter

import pcbnew

# (as fills.py: KiCad's own programs let a failed wxASSERT go by)
try:
    ctypes.c_void_p.in_dll(ctypes.CDLL("libwx_baseu-3.2.so.0"), "wxTheAssertHandler").value = None
except (OSError, ValueError):
    pass


def vec(p):
    return pcbnew.VECTOR2I(int(p[0]), int(p[1]))


def items(board):
    """The board's own items that Move and Rotate (its groups and tuning patterns aside)"""
    out = list(board.GetFootprints()) + list(board.GetDrawings()) + list(board.GetTracks()) + list(board.Zones())
    if hasattr(board, "Points"):
        out += list(board.Points())
    return out


def place(group, copy):
    # (the references as the panel has them: the copy's suffix after each)
    for item in group:
        if isinstance(item, pcbnew.FOOTPRINT) and copy.get("suffix"):
            item.SetReference(item.GetReference() + copy["suffix"])
    if copy["rotation"]:
        for item in group:
            item.Rotate(vec(copy["center"]), pcbnew.EDA_ANGLE(copy["rotation"], pcbnew.DEGREES_T))
    for item in group:
        item.Move(vec(copy["offset"]))


def grid(plan, path):
    """The copies as KiCad makes them: the first board, then each other appended, turned and moved"""
    copies = plan["copies"]
    board = pcbnew.LoadBoard(plan["sources"][copies[0]["source"]])
    place(items(board), copies[0])
    io = pcbnew.PCB_IO_KICAD_SEXPR()
    # (as PCB_CONTROL::AppendBoard appends one: the board's own stackup kept, its layers and the appended board's
    # enabled; its page and title block, which it keeps too, are no items)
    props = pcbnew.str_utf8_Map()
    props["append_preserve_destination_stackup"] = pcbnew.UTF8("")
    for copy in copies[1:]:
        before = {i.m_Uuid.AsString() for i in items(board)}
        copper, enabled = board.GetCopperLayerCount(), pcbnew.LSET(board.GetEnabledLayers())
        io.LoadBoard(plan["sources"][copy["source"]], board, props)
        if board.GetCopperLayerCount() < copper:
            board.SetCopperLayerCount(copper)
        layers = pcbnew.LSET(board.GetEnabledLayers())
        layers.AddLayerSet(enabled)
        board.SetEnabledLayers(layers)
        place([i for i in items(board) if i.m_Uuid.AsString() not in before], copy)
    pcbnew.SaveBoard(path, board)


def transform(copy):
    """A point of the board as the copy has it: turned about the centre (half round, or not), then moved"""
    cx, cy = copy["center"]
    dx, dy = copy["offset"]
    if copy["rotation"] == 180:
        return lambda x, y: (2 * cx - x + dx, 2 * cy - y + dy)
    if copy["rotation"] == 0:
        return lambda x, y: (x + dx, y + dy)
    raise SystemExit(f"a copy turned by {copy['rotation']}")


def chain_points(chain):
    return [(chain.CPoint(k).x, chain.CPoint(k).y) for k in range(chain.PointCount())]


def poly_points(poly):
    out = []
    for i in range(poly.OutlineCount()):
        out += chain_points(poly.Outline(i))
        for j in range(poly.HoleCount(i)):
            out += chain_points(poly.CHole(i, j))
    return out


def net(item):
    try:
        return item.GetNetname()
    except AttributeError:
        return ""


def layers(item):
    return ",".join(pcbnew.LSET.Name(l) for l in item.GetLayerSet().Seq())


def signature(item, at):
    """What the item is (kind, layers, net, sizes) and where its points are (through `at`, in no order)"""
    def pts(points):
        return tuple(sorted(at(x, y) for x, y in points))

    def p(v):
        return (v.x, v.y)

    if isinstance(item, pcbnew.FOOTPRINT):
        pads = []
        for pad in item.Pads():
            size = pad.GetSize(pcbnew.F_Cu)
            # (a pad turned half round is the same pad: its size and shape as they are)
            pads.append((pad.GetNumber(), net(pad), at(*p(pad.GetPosition())), size.x, size.y, int(pad.GetShape(pcbnew.F_Cu)),
                         layers(pad), pad.GetDrillSize().x, pad.GetDrillSize().y, int(pad.GetAttribute())))
        drawings = []
        for g in item.GraphicalItems():
            if isinstance(g, pcbnew.PCB_TEXT):
                # (a text by its place and its text as written: one showing the reference shows the copy's suffix)
                drawings.append(("text", layers(g), g.GetText(), at(*p(g.GetPosition()))))
                continue
            if isinstance(g, pcbnew.PCB_SHAPE):
                # (by its points: the box round a shape turned is the box of its points turned, which can be a
                # nanometre off the turned box)
                drawings.append(signature(g, at))
                continue
            box = g.GetBoundingBox()
            drawings.append((type(g).__name__, layers(g), pts([(box.GetLeft(), box.GetTop()), (box.GetRight(), box.GetBottom())])))
        return ("footprint", item.GetFPIDAsString(), item.GetValue(), layers(item), at(*p(item.GetPosition())),
                tuple(sorted(pads)), tuple(sorted(drawings)))
    if isinstance(item, pcbnew.PCB_VIA):
        # (the copper layers it goes from and to: whether its mask layers are among its layers goes by the board's
        # tenting, which pcbnew's Python gave otherwise for a board read after its panel, the same tenting written in
        # both; and a two layer board's through via goes through the inner layers of a panel of four)
        copper = pcbnew.LSET.Name(item.TopLayer()) + "," + pcbnew.LSET.Name(item.BottomLayer())
        return ("via", net(item), copper, item.GetWidth(pcbnew.F_Cu), item.GetDrillValue(), int(item.GetViaType()),
                at(*p(item.GetPosition())))
    if isinstance(item, pcbnew.PCB_ARC):
        return ("arc", net(item), layers(item), item.GetWidth(), pts([p(item.GetStart()), p(item.GetEnd())]), at(*p(item.GetMid())))
    if isinstance(item, pcbnew.PCB_TRACK):
        return ("track", net(item), layers(item), item.GetWidth(), pts([p(item.GetStart()), p(item.GetEnd())]))
    if isinstance(item, pcbnew.ZONE):
        fills = []
        for layer in item.GetLayerSet().Seq():
            if item.HasFilledPolysForLayer(layer):
                fills.append((pcbnew.LSET.Name(layer), pts(poly_points(item.GetFilledPolysList(layer)))))
        return ("zone", net(item), layers(item), item.GetZoneName(), item.GetAssignedPriority(), item.GetIsRuleArea(),
                pts(poly_points(item.Outline())), tuple(fills))
    if isinstance(item, pcbnew.PCB_SHAPE):
        shape = int(item.GetShape())
        points = [p(item.GetStart()), p(item.GetEnd())]
        if shape == pcbnew.SHAPE_T_ARC:
            points.append(p(item.GetArcMid()))
        if shape == pcbnew.SHAPE_T_POLY:
            points = poly_points(item.GetPolyShape())
        if shape == pcbnew.SHAPE_T_BEZIER:
            points += [p(item.GetBezierC1()), p(item.GetBezierC2())]
        return ("shape", net(item), layers(item), shape, item.GetWidth(), item.IsFilled() if hasattr(item, "IsFilled") else None,
                pts(points))
    if isinstance(item, pcbnew.PCB_TEXT):
        return ("text", layers(item), item.GetText(), item.GetTextSize().x, item.GetTextSize().y, item.GetTextThickness(),
                at(*p(item.GetPosition())))
    if isinstance(item, pcbnew.PCB_DIMENSION_BASE):
        return ("dimension", layers(item), type(item).__name__, pts([p(item.GetStart()), p(item.GetEnd())]), item.GetValueText())
    box = item.GetBoundingBox()
    return (type(item).__name__, layers(item), pts([(box.GetLeft(), box.GetTop()), (box.GetRight(), box.GetBottom())]))


def outline(board):
    """The board's outline as KiCad makes a polygon of it: whether it could, its outlines, holes and area (mm²)"""
    poly = pcbnew.SHAPE_POLY_SET()
    ok = board.GetBoardPolygonOutlines(poly, False)
    holes = sum(poly.HoleCount(i) for i in range(poly.OutlineCount()))
    return {"ok": bool(ok), "outlines": poly.OutlineCount(), "holes": holes, "area": poly.Area() / 1e12}


def rounded(path):
    """For each of the board's own rounded rectangles on Edge.Cuts, how much more area KiCad's polygon of the board
    has with it than with it drawn as the port's panel draws one it takes apart (PanelOutline.rectangle: its four
    sides and four arcs, each arc's middle r - round(r / sqrt 2) in from its corner both ways): KiCad makes a
    rounded rectangle's corners within its error outside the arc, and an arc's chords inside it (mm², by id)"""
    out = {}
    board = pcbnew.LoadBoard(path)
    base = outline(board)["area"]
    for d in list(board.GetDrawings()):
        if (not isinstance(d, pcbnew.PCB_SHAPE) or d.GetLayer() != pcbnew.Edge_Cuts or d.GetShape() != pcbnew.SHAPE_T_RECTANGLE
                or d.GetCornerRadius() <= 0):
            continue
        uuid = d.m_Uuid.AsString()
        b = pcbnew.LoadBoard(path)
        rect = next(x for x in b.GetDrawings() if x.m_Uuid.AsString() == uuid)
        s, e, r = rect.GetStart(), rect.GetEnd(), rect.GetCornerRadius()
        x0, y0, x1, y1 = min(s.x, e.x), min(s.y, e.y), max(s.x, e.x), max(s.y, e.y)
        q = int(math.floor(r * math.sqrt(0.5) + 0.5))
        width, layer = rect.GetWidth(), rect.GetLayer()
        b.Remove(rect)

        def add(shape, *points):
            item = pcbnew.PCB_SHAPE(b)
            item.SetShape(shape)
            item.SetLayer(layer)
            item.SetWidth(width)
            v = [pcbnew.VECTOR2I(int(x), int(y)) for x, y in points]
            if shape == pcbnew.SHAPE_T_ARC:
                item.SetArcGeometry(*v)
            else:
                item.SetStart(v[0])
                item.SetEnd(v[1])
            b.Add(item)

        for a, c in [((x0 + r, y0), (x1 - r, y0)), ((x1, y0 + r), (x1, y1 - r)), ((x1 - r, y1), (x0 + r, y1)), ((x0, y1 - r), (x0, y0 + r))]:
            if a != c:
                add(pcbnew.SHAPE_T_SEGMENT, a, c)
        add(pcbnew.SHAPE_T_ARC, (x0, y0 + r), (x0 + r - q, y0 + r - q), (x0 + r, y0))
        add(pcbnew.SHAPE_T_ARC, (x1 - r, y0), (x1 - r + q, y0 + r - q), (x1, y0 + r))
        add(pcbnew.SHAPE_T_ARC, (x1, y1 - r), (x1 - r + q, y1 - r + q), (x1 - r, y1))
        add(pcbnew.SHAPE_T_ARC, (x0 + r, y1), (x0 + r - q, y1 - r + q), (x0, y1 - r))
        out[uuid] = base - outline(b)["area"]
    return out


def within(a, b, nm):
    """Whether two signatures are the same but for numbers at most `nm` apart"""
    if isinstance(a, (tuple, list)) and isinstance(b, (tuple, list)):
        return len(a) == len(b) and all(within(x, y, nm) for x, y in zip(a, b))
    if isinstance(a, int) and isinstance(b, int) and not isinstance(a, bool):
        return abs(a - b) <= nm
    return a == b


def check(plan):
    panel = pcbnew.LoadBoard(plan["panel"])
    identity = lambda x, y: (x, y)
    there = Counter()
    ids = {}
    for item in items(panel):
        s = signature(item, identity)
        there[s] += 1
        ids.setdefault(s, []).append(item.m_Uuid.AsString())
    copies = []
    sources = [pcbnew.LoadBoard(s) for s in plan["sources"]]
    for copy in plan["copies"]:
        at = transform(copy)
        found, near, missing = 0, 0, []
        for item in items(sources[copy["source"]]):
            s = signature(item, at)
            if there[s] > 0:
                there[s] -= 1
                ids[s].pop()
                found += 1
                continue
            # (a footprint of a copy turned half round, at an angle off the axes: its drawings' and pads' points as
            # KiCad reads them from the file, from its place and their own, can be a nanometre off its board's turned)
            close = None
            if copy["rotation"] and s[0] == "footprint":
                close = next((t for t, n in there.items() if n > 0 and t[0] == "footprint" and within(s, t, 1)), None)
            if close is not None:
                there[close] -= 1
                ids[close].pop()
                found += 1
                near += 1
            else:
                missing.append({"uuid": item.m_Uuid.AsString(), "kind": s[0], "layers": layers(item)})
        copies.append({"found": found, "near": near, "missing": missing})
    left = [uuid for s, n in there.items() if n > 0 for uuid in ids[s][:n]]
    return {"copies": copies, "others": sorted(left), "outline": outline(panel), "sources": [dict(outline(s), rounded=rounded(p)) for s, p in zip(sources, plan["sources"])],
            "items": len(items(panel))}


def main():
    with open(sys.argv[1]) as f:
        plan = json.load(f)
    base = os.path.splitext(plan["panel"])[0]
    grid(plan, base + ".grid.kicad_pcb")
    pcbnew.SaveBoard(base + ".resaved.kicad_pcb", pcbnew.LoadBoard(plan["panel"]))
    for source in plan["sources"]:
        pcbnew.SaveBoard(os.path.splitext(source)[0] + ".resaved.kicad_pcb", pcbnew.LoadBoard(source))
    with open(base + ".panel", "w") as f:
        json.dump(check(plan), f, indent=1, sort_keys=True)
        f.write("\n")


if __name__ == "__main__":
    main()
