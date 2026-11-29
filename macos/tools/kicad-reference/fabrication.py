#!/usr/bin/env python3
"""KiCad's fabrication files of boards, for checking the port's writers (KiCadRouter's BoardFabrication: GerberPlotter,
GerberJobFile, ExcellonWriter, PlaceFile) against: what kicad-cli writes of each board with the options JSpice's
fabrication package asks for (KiCadKit's Fabrication.swift),

    kicad-cli pcb export gerbers -l <copper>,F.Mask,B.Mask,F.SilkS,B.SilkS,F.Paste,B.Paste,Edge.Cuts
              --subtract-soldermask --check-zones [--no-protel-ext]
    kicad-cli pcb export drill --format excellon --excellon-units mm --excellon-zeros-format decimal
              --drill-origin absolute [--excellon-separate-th]
    kicad-cli pcb export pos --side both --format csv --units mm --exclude-dnp

and its drawings for fabrication and assembly as JSpice's package makes them (BoardFabrication.drawings and
drillMaps, KiCadKit's KiCadFabrication.drawings),

    kicad-cli pcb export pdf --mode-multipage --layers Dwgs.User,F.Fab,B.Fab --common-layers Edge.Cuts,Cmts.User
              --include-border-title --no-property-popups --check-zones
    kicad-cli pcb export pdf --mode-single --layers F.Fab,F.SilkS,Edge.Cuts --include-border-title --no-property-popups
              --check-zones   (and B.Fab,B.SilkS,Edge.Cuts with --mirror)
    kicad-cli pcb export svg --mode-single --layers F.Fab,F.SilkS,Edge.Cuts --check-zones   (and the back's, --mirror)
    kicad-cli pcb export drill ... --generate-map --map-format pdf   (and svg)

the PDFs written with their streams uncompressed (DebugPDFWriter=1 in the kicad_advanced file of a KiCad
configuration folder of the script's own, KICAD_CONFIG_HOME), each drawing kept as the SHA-256 of its bytes and their
count, the line that says when it was made left out (an SVG's "<title>SVG Image created as ... date ...", a PDF's
"/CreationDate (D:...)": the only lines that differ between two runs of kicad-cli on one board),

written next to it as BOARD.fabrication (JSON): KiCad's name for its build ("version", as it writes it in the files),
whether the Gerbers have the extensions board houses know layers by ("protel") and whether plated and unplated holes
have drill files of their own ("separate"), each file's name and text ("files"), and each drawing's name, digest and
size ("drawings"). The lines that say when a file
was made are left out, so that the same board gives the same file: a Gerber's %TF.CreationDate and "G04 Created by
KiCad", a drill file's "; DRILL file" and "; #@! TF.CreationDate", the job file's "CreationDate" (the only lines
that differ between two runs of kicad-cli on one board). One board in four (by its name) is made JLCPCB's way: Protel
extensions and one drill file.

    fabrication.py BOARD.kicad_pcb...
    fabrication.py --boards DIR COUNT [SEED]
    fabrication.py --drawings BOARD.kicad_pcb...

--drawings adds the drawings to each board's .fabrication, its other files left as they are.

--boards writes COUNT boards (fab-SEED-N.kicad_pcb) of what the other random boards do not have, for the writers to be
checked on: blind, buried and micro vias between every pair of layers, vias tented on one side, oval holes turned,
unplated holes with and without copper, pads of every shape with offsets and their own solder mask and paste margins
(and their footprints' and the board's), pads' fabrication properties and pin functions, footprints on the back at
odd angles, not fitted, and left out of the position files, texts with every justification, mirrored, of several
lines, bold and italic, on silkscreen and copper, tracks and drawings on copper with solder mask openings, rounded
rectangles, curves, dashed and dotted lines, a dimension, a revision with characters a Gerber file reserves, and a zone;
then their .fabrication files.
"""

import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
import zlib

DATE = re.compile(r'^(%TF\.CreationDate,|G04 Created by KiCad \(|; DRILL file |; #@! TF\.CreationDate,|\s*"CreationDate": )')


DRAWING_DATE = re.compile(rb'^(<title>SVG Image created as .* date .* </title>|/CreationDate \(D:[0-9:]*\))$')


def digest(path):
    with open(path, "rb") as f:
        data = b"\n".join(l for l in f.read().split(b"\n") if not DRAWING_DATE.match(l))
    return {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}


def drawings(board, separate):
    """kicad-cli's drawings of a board (a copy of it, with its project and rules, in a folder), by name"""
    name = os.path.splitext(os.path.basename(board))[0]
    out = {}
    with tempfile.TemporaryDirectory() as config, tempfile.TemporaryDirectory() as tmp:
        os.makedirs(os.path.join(config, "10.0"))
        with open(os.path.join(config, "10.0", "kicad_advanced"), "w") as f:
            f.write("DebugPDFWriter=1\n")
        env = dict(os.environ, KICAD_CONFIG_HOME=config)
        def run(args):
            subprocess.run(["kicad-cli", "pcb", "export"] + args + [board], check=True, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, env=env)
        run(["pdf", "-o", os.path.join(tmp, name + "-fabrication.pdf"), "--layers", "Dwgs.User,F.Fab,B.Fab", "--common-layers",
             "Edge.Cuts,Cmts.User", "--mode-multipage", "--include-border-title", "--no-property-popups", "--check-zones"])
        for side, layers, mirror in (("front", "F.Fab,F.SilkS,Edge.Cuts", []), ("back", "B.Fab,B.SilkS,Edge.Cuts", ["--mirror"])):
            run(["pdf", "-o", os.path.join(tmp, "%s-assembly-%s.pdf" % (name, side)), "--layers", layers, "--mode-single",
                 "--include-border-title", "--no-property-popups", "--check-zones"] + mirror)
            run(["svg", "-o", os.path.join(tmp, "%s-assembly-%s.svg" % (name, side)), "--layers", layers, "--mode-single",
                 "--check-zones"] + mirror)
        for fmt in ("pdf", "svg"):
            maps = os.path.join(tmp, "maps-" + fmt)
            os.makedirs(maps)
            run(["drill", "-o", maps + "/", "--format", "excellon", "--excellon-units", "mm", "--excellon-zeros-format", "decimal",
                 "--drill-origin", "absolute", "--generate-map", "--map-format", fmt] + (["--excellon-separate-th"] if separate else []))
            for file in os.listdir(maps):
                if "-drl_map." in file:
                    os.rename(os.path.join(maps, file), os.path.join(tmp, file))
        for file in sorted(os.listdir(tmp)):
            if os.path.isfile(os.path.join(tmp, file)):
                out[file] = digest(os.path.join(tmp, file))
    return out


def copper_layers(board):
    with open(board) as f:
        text = f.read()
    head = text[:text.find("(setup")] if "(setup" in text else text
    return re.findall(r'\(\d+ "([^"]+\.Cu)"', head)


def fabricate(board, protel=None):
    name = os.path.splitext(os.path.basename(board))[0]
    if protel is None:
        protel = zlib.crc32(name.encode()) % 4 == 0
    separate = not protel
    files = {}
    with tempfile.TemporaryDirectory() as work, tempfile.TemporaryDirectory() as tmp:
        # (a copy of the board, with its project and rules: kicad-cli leaves its local settings beside what it reads)
        source = board
        board = os.path.join(work, os.path.basename(source))
        for ext in (".kicad_pcb", ".kicad_pro", ".kicad_dru"):
            if os.path.exists(os.path.splitext(source)[0] + ext):
                shutil.copy(os.path.splitext(source)[0] + ext, work)
        layers = copper_layers(board) + ["F.Mask", "B.Mask", "F.SilkS", "B.SilkS", "F.Paste", "B.Paste", "Edge.Cuts"]
        gerbers = ["kicad-cli", "pcb", "export", "gerbers", "-o", tmp + "/", "-l", ",".join(layers), "--subtract-soldermask",
                   "--check-zones"]
        if not protel:
            gerbers.append("--no-protel-ext")
        subprocess.run(gerbers + [board], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        drill = ["kicad-cli", "pcb", "export", "drill", "-o", tmp + "/", "--format", "excellon", "--excellon-units", "mm",
                 "--excellon-zeros-format", "decimal", "--drill-origin", "absolute"]
        if separate:
            drill.append("--excellon-separate-th")
        subprocess.run(drill + [board], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["kicad-cli", "pcb", "export", "pos", "-o", os.path.join(tmp, name + "-positions.csv"), "--side", "both",
                        "--format", "csv", "--units", "mm", "--exclude-dnp", board], check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        version = ""
        for file in sorted(os.listdir(tmp)):
            with open(os.path.join(tmp, file), newline="") as f:
                text = f.read()
            m = re.search(r"TF\.GenerationSoftware,KiCad,Pcbnew,([^*\n]*)", text)
            if m and not version:
                version = m.group(1)
            files[file] = "\n".join(l for l in text.split("\n") if not DATE.match(l))
        made = drawings(board, separate)
    with open(os.path.splitext(source)[0] + ".fabrication", "w") as f:
        json.dump({"version": version, "protel": protel, "separate": separate, "files": files, "drawings": made}, f, indent=1,
                  sort_keys=True)
        f.write("\n")


def add_drawings(source):
    """The drawings of a board added to the .fabrication beside it, its other files as they are"""
    path = os.path.splitext(source)[0] + ".fabrication"
    with open(path) as f:
        reference = json.load(f)
    with tempfile.TemporaryDirectory() as work:
        for ext in (".kicad_pcb", ".kicad_pro", ".kicad_dru"):
            if os.path.exists(os.path.splitext(source)[0] + ext):
                shutil.copy(os.path.splitext(source)[0] + ext, work)
        reference["drawings"] = drawings(os.path.join(work, os.path.basename(source)), reference.get("separate", True))
    with open(path, "w") as f:
        json.dump(reference, f, indent=1, sort_keys=True)
        f.write("\n")


# The boards

def num(v):
    s = "%.6f" % v
    s = s.rstrip("0").rstrip(".")
    return "0" if s in ("", "-0") else s


class Board:
    def __init__(self, rng):
        self.rng = rng
        # (the line styles drawn apart, so that the rest of a board is what its seed made before there were any)
        self.styles = random.Random(rng.random())
        self.items = []
        self.ncopper = rng.choice([2, 4, 4, 6])
        self.nets = ["GND", "N1", "N2", "/sub/clk", "D+", "VCC"]

    def uuid(self):
        return str(uuid.UUID(int=self.rng.getrandbits(128), version=4))

    def copper_names(self):
        return ["F.Cu"] + ["In%d.Cu" % i for i in range(1, self.ncopper - 1)] + ["B.Cu"]

    def xy(self, name, x, y):
        return "(%s %s %s)" % (name, num(x), num(y))

    def effects(self, size=(1, 1), thickness=0.15, justify=(), bold=False, italic=False, hide=False):
        font = "(font (size %s %s) (thickness %s)%s%s)" % (num(size[1]), num(size[0]), num(thickness),
                                                           " (bold yes)" if bold else "", " (italic yes)" if italic else "")
        j = " (justify %s)" % " ".join(justify) if justify else ""
        return "(effects %s%s%s)" % (font, j, " (hide yes)" if hide else "")

    def pad(self, number, x, y, fp_angle, back):
        r = self.rng
        side = "B" if back else "F"
        kind = r.choice(["smd", "smd", "smd", "thru_hole", "thru_hole", "np_thru_hole", "connect"])
        shape = r.choice(["circle", "rect", "oval", "roundrect", "trapezoid", "chamfer", "custom"])
        w, h = r.choice([0.8, 1.2, 1.6, 2.0]), r.choice([0.9, 1.4, 1.6, 2.2])
        if shape == "circle":
            h = w
        angle = fp_angle + r.choice([0, 0, 90, 180, 270, 30, 45, 123.4])
        out = ['(pad "%s" %s %s' % ("" if kind == "np_thru_hole" else number, kind,
                                    "roundrect" if shape == "chamfer" else shape)]
        out.append("(at %s %s %s)" % (num(x), num(y), num(angle)))
        out.append("(size %s %s)" % (num(w), num(h)))
        if shape == "trapezoid":
            out.append("(rect_delta %s %s)" % ((num(r.choice([0.2, 0.4, -0.3])), "0") if r.random() < 0.5
                                               else ("0", num(r.choice([0.2, -0.2])))))
        if kind in ("thru_hole", "np_thru_hole"):
            d = r.choice([0.4, 0.6, 0.8, 1.0])
            offset = " (offset %s %s)" % (num(r.choice([0.1, 0.2, -0.15])), num(r.choice([0, 0.1]))) if r.random() < 0.3 else ""
            if kind == "np_thru_hole" and r.random() < 0.4:
                # a hole with no copper round it
                out[1 + 1] = "(size %s %s)" % (num(d), num(d))
                out[0] = '(pad "" np_thru_hole circle'
                shape = "circle"
                offset = ""
            if r.random() < 0.4 and shape != "circle":
                out.append("(drill oval %s %s%s)" % (num(d), num(d + r.choice([0.3, 0.6])), offset))
            else:
                out.append("(drill %s%s)" % (num(d), offset))
            out.append('(layers "*.Cu" "*.Mask")')
        elif kind == "connect":
            out.append('(layers "%s.Cu" "%s.Mask")' % (side, side))
        else:
            out.append('(layers "%s.Cu" "%s.Mask" "%s.Paste")' % (side, side, side))
        if shape in ("roundrect", "chamfer"):
            out.append("(roundrect_rratio %s)" % num(r.choice([0.1, 0.25, 0.5, 0])))
        if shape == "chamfer":
            out.append("(chamfer_ratio %s)" % num(r.choice([0.1, 0.2, 0.35])))
            corners = [c for c in ["top_left", "top_right", "bottom_left", "bottom_right"] if r.random() < 0.6] or ["top_left"]
            out.append("(chamfer %s)" % " ".join(corners))
        if shape == "custom":
            out.append("(options (clearance outline) (anchor %s))" % r.choice(["rect", "circle"]))
            prims = ["(gr_poly (pts (xy -0.5 -0.3) (xy 1.5 -0.3) (xy 1.8 0.4) (xy 0.2 0.9) (xy -0.5 0.3)) (width %s) (fill yes))"
                     % num(r.choice([0, 0.1]))]
            if r.random() < 0.5:
                prims.append("(gr_line (start 0 0) (end -1.2 -0.8) (width 0.3))")
            if r.random() < 0.5:
                prims.append("(gr_circle (center 0.9 0.9) (end 1.3 0.9) (width 0) (fill yes))")
            if r.random() < 0.3:
                prims.append("(gr_rect (start -1 0.5) (end -0.2 1.1) (width 0) (fill yes))")
            out.append("(primitives %s)" % " ".join(prims))
        if kind != "np_thru_hole":
            if r.random() < 0.8:
                out.append('(net "%s")' % r.choice(self.nets))
            if r.random() < 0.3:
                out.append('(pinfunction "%s")' % r.choice(["A", "K", "IN+", "V,CC", "~{RESET}"]))
            if r.random() < 0.2:
                out.append("(property %s)" % r.choice(["pad_prop_bga", "pad_prop_fiducial_glob", "pad_prop_fiducial_loc",
                                                        "pad_prop_testpoint", "pad_prop_heatsink", "pad_prop_castellated",
                                                        "pad_prop_pressfit"]))
        if r.random() < 0.3:
            out.append("(solder_mask_margin %s)" % num(r.choice([0.1, 0.05, -0.05, -0.2, 0.3])))
        if kind == "smd":
            if r.random() < 0.3:
                out.append("(solder_paste_margin %s)" % num(r.choice([-0.05, -0.1, 0.05, -0.6])))
            if r.random() < 0.3:
                out.append("(solder_paste_margin_ratio %s)" % num(r.choice([-0.1, -0.25, 0.1])))
        out.append('(uuid "%s"))' % self.uuid())
        return " ".join(out)

    def footprint(self, n, x, y):
        r = self.rng
        back = r.random() < 0.4
        side = "B" if back else "F"
        angle = r.choice([0, 90, 180, 270, 30, 45, 166.7, 211.3, -90, 300])
        attrs = [r.choice(["smd", "through_hole"])]
        for a, p in (("dnp", 0.2), ("exclude_from_pos_files", 0.15), ("exclude_from_bom", 0.15), ("board_only", 0.1)):
            if r.random() < p:
                attrs.append(a)
        ref = "%s%d" % (r.choice(["R", "C", "U", "J", "Q"]), n) if r.random() < 0.9 else "R 1{slash}%d" % n
        mirror = ["mirror"] if back else []
        hj = r.choice([[], ["left"], ["right"]])
        vj = r.choice([[], ["top"], ["bottom"]])
        out = ['(footprint "Lib:Part_%s"' % r.choice(["0603", "SOT-23", "DIP 8", "X"]), '(layer "%s.Cu")' % side,
               '(uuid "%s")' % self.uuid(), "(at %s %s %s)" % (num(x), num(y), num(angle)), "(attr %s)" % " ".join(attrs)]
        out.append('(property "Reference" "%s" (at 0 -3 %s) (layer "%s.SilkS") (uuid "%s") %s)'
                   % (ref, num(angle), side, self.uuid(), self.effects(justify=hj + vj + mirror, hide=r.random() < 0.15)))
        out.append('(property "Value" "%s" (at 0 3 %s) (layer "%s.%s") (uuid "%s") %s)'
                   % (r.choice(["10k", "100n", "LM358", "a,b \\\"c\\\""]), num(angle + r.choice([0, 90])), side,
                      r.choice(["Fab", "SilkS"]), self.uuid(), self.effects(justify=mirror, italic=r.random() < 0.3)))
        out.append('(property "Datasheet" "" (at 0 0 %s) (layer "%s.Fab") (hide yes) (uuid "%s") %s)'
                   % (num(angle), side, self.uuid(), self.effects(justify=mirror)))
        if r.random() < 0.5:
            out.append('(fp_text user "%s" (at 0 4.2 %s) (layer "%s.%s") (uuid "%s") %s)'
                       % (r.choice(["${REFERENCE}", "${VALUE}", "pin 1", "${REFERENCE}-${VALUE}"]), num(angle), side,
                          r.choice(["SilkS", "SilkS", "Fab", "Cu"]), self.uuid(),
                          self.effects(size=(0.8, 0.9), thickness=0.12, justify=mirror, bold=r.random() < 0.3)))
        if r.random() < 0.3:
            out.append("(solder_mask_margin %s)" % num(r.choice([0.02, -0.03, 0.15])))
        if r.random() < 0.3:
            out.append("(solder_paste_margin %s)" % num(r.choice([-0.03, 0.02])))
        if r.random() < 0.3:
            out.append("(solder_paste_margin_ratio %s)" % num(r.choice([-0.05, -0.15])))
        silk = '(layer "%s.SilkS")' % side
        out.append('(fp_line (start -3.5 -2) (end 3.5 -2) (stroke (width 0.12) (type %s)) %s (uuid "%s"))'
                   % (self.styles.choice(["solid", "solid", "solid", "dash", "dash_dot"]), silk, self.uuid()))
        out.append('(fp_rect (start -3.5 -2.2) (end 3.5 2.2) (stroke (width 0.1) (type default)) (fill no) (layer "%s.Fab") (uuid "%s"))'
                   % (side, self.uuid()))
        if r.random() < 0.5:
            out.append('(fp_circle (center -3.8 -2.4) (end -3.6 -2.4) (stroke (width %s) (type solid)) (fill %s) %s (uuid "%s"))'
                       % (num(r.choice([0, 0.1])), r.choice(["yes", "no"]), silk, self.uuid()))
        if r.random() < 0.5:
            out.append('(fp_arc (start 3.5 1) (mid 3.9 1.6) (end 3.5 2.2) (stroke (width 0.15) (type solid)) %s (uuid "%s"))'
                       % (silk, self.uuid()))
        if r.random() < 0.4:
            out.append('(fp_poly (pts (xy -3.4 2.4) (xy -2.6 2.4) (xy -3 3)) (stroke (width %s) (type solid)) (fill yes) %s (uuid "%s"))'
                       % (num(r.choice([0, 0.1])), r.choice([silk, '(layer "%s.Mask")' % side, '(layer "%s.Cu")' % side]), self.uuid()))
        if r.random() < 0.3:
            out.append('(fp_rect (start -1 -1.9) (end 1 -1.5) (stroke (width 0.1) (type solid)) (fill %s) %s (uuid "%s"))'
                       % (r.choice(["yes", "no"]), silk, self.uuid()))
        places = [(-2.4, 0), (2.4, 0), (0, 0), (0, -1.2), (0, 1.2)]
        r.shuffle(places)
        for i in range(r.randint(1, 4)):
            out.append(self.pad(str(i + 1), places[i][0], places[i][1], angle, back))
        out.append("(embedded_fonts no))")
        self.items.append("\n\t".join(out))

    def texts(self, x, y):
        r = self.rng
        layer = r.choice(["F.SilkS", "F.SilkS", "B.SilkS", "F.Cu", "B.Cu", "F.Mask", "Edge.Cuts", "F.Paste"])
        mirror = ["mirror"] if layer.startswith("B.") or r.random() < 0.1 else []
        h = r.choice([["left"], [], ["right"]])
        v = r.choice([["top"], [], ["bottom"]])
        text = r.choice(["Hello", "line one\\nline two", "~{over}bar", "a_{sub}^{sup}", "J{slash}K", "ÄÖ µ Ω", "tab\\tbed",
                         "three\\nlines\\nhere", "A", "(%)*,"])
        size = r.choice([(1, 1), (1.5, 1.2), (0.8, 1.6), (2, 2)])
        self.items.append('(gr_text "%s" (at %s %s %s) (layer "%s") (uuid "%s") %s)'
                          % (text, num(x), num(y), num(r.choice([0, 0, 90, 180, 270, 33, -45])), layer, self.uuid(),
                             self.effects(size=size, thickness=r.choice([0.1, 0.15, 0.3]), justify=h + v + mirror,
                                          bold=r.random() < 0.3, italic=r.random() < 0.3)))

    def graphics(self, x, y):
        r = self.rng
        layer = r.choice(["F.SilkS", "B.SilkS", "F.Cu", "B.Cu", "F.Mask", "B.Mask", "Edge.Cuts", "F.Paste", "B.Paste"])
        mask = ""
        layers = '(layer "%s")' % layer
        net = ""
        if layer.endswith(".Cu"):
            if r.random() < 0.5:
                layers = '(layers "%s" "%s.Mask")' % (layer, layer[0])
                mask = " (solder_mask_margin %s)" % num(r.choice([0.1, -0.02, 0.3])) if r.random() < 0.6 else ""
            if r.random() < 0.5:
                net = ' (net "%s")' % r.choice(self.nets)
        w = r.choice([0.1, 0.15, 0.3, 0.5])
        style = self.styles.choice(["", "", "dash", "dot", "dash_dot", "dash_dot_dot"])
        stroke = "(stroke (width %s) (type %s))" % (num(w), style or r.choice(["default", "solid"]))
        tail = '%s%s%s (uuid "%s"))' % (layers, mask, net, self.uuid())
        kind = r.choice(["line", "rect", "roundrect", "circle", "disc", "arc", "poly", "curve", "thinrect"])
        p = lambda dx, dy: (num(x + dx), num(y + dy))
        if kind == "line":
            self.items.append("(gr_line (start %s %s) (end %s %s) %s %s" % (*p(-3, -2), *p(3, 1.5), stroke, tail))
        elif kind == "rect":
            self.items.append("(gr_rect (start %s %s) (end %s %s) %s (fill %s) %s"
                              % (*p(-3, -2), *p(2.5, 2), stroke, r.choice(["yes", "no"]), tail))
        elif kind == "thinrect":
            self.items.append("(gr_rect (start %s %s) (end %s %s) %s (fill yes) %s" % (*p(-3, 0), *p(2.5, 0), stroke, tail))
        elif kind == "roundrect":
            self.items.append("(gr_rect (start %s %s) (end %s %s) (radius %s) %s (fill %s) %s"
                              % (*p(-3, -2), *p(2.5, 2), num(r.choice([0.5, 1, 2])), stroke, r.choice(["yes", "no"]), tail))
        elif kind == "circle":
            self.items.append("(gr_circle (center %s %s) (end %s %s) %s (fill no) %s" % (*p(0, 0), *p(2, 0.5), stroke, tail))
        elif kind == "disc":
            self.items.append("(gr_circle (center %s %s) (end %s %s) (stroke (width %s) (type solid)) (fill yes) %s"
                              % (*p(0, 0), *p(1.5, 0.5), num(r.choice([0, 0.2])), tail))
        elif kind == "arc":
            mid = r.choice([(0, -2.5), (0, 2.5), (0, -0.7), (-1, 1.2)])
            self.items.append("(gr_arc (start %s %s) (mid %s %s) (end %s %s) %s %s" % (*p(-2.5, 0), *p(*mid), *p(2.5, 0), stroke, tail))
        elif kind == "poly":
            pts = " ".join("(xy %s %s)" % p(dx, dy) for dx, dy in [(-3, -2), (0, -1), (3, -2), (2, 2), (0, 0.5), (-2, 2)])
            pw = r.choice([0, 0.2])
            self.items.append("(gr_poly (pts %s) (stroke (width %s) (type %s)) (fill %s) %s"
                              % (pts, num(pw), (style if pw else "") or "solid", r.choice(["yes", "yes", "no"]), tail))
        else:
            pts = " ".join("(xy %s %s)" % p(dx, dy) for dx, dy in [(-3, -2), (-1, 3), (1, -3), (3, 2)])
            self.items.append("(gr_curve (pts %s) %s %s" % (pts, stroke, tail))

    def copper(self, x, y):
        r = self.rng
        names = self.copper_names()
        net = r.choice(self.nets)
        layer = r.choice(names)
        layers = '(layer "%s")' % layer
        if layer in ("F.Cu", "B.Cu") and r.random() < 0.4:
            layers = '(layers "%s" "%s.Mask")' % (layer, layer[0])
            if r.random() < 0.6:
                layers += " (solder_mask_margin %s)" % num(r.choice([0.1, -0.05, -0.5]))
        w = r.choice([0.2, 0.25, 0.5])
        self.items.append('(segment (start %s %s) (end %s %s) (width %s) %s (net "%s") (uuid "%s"))'
                          % (num(x - 4), num(y - 3), num(x + 4), num(y - 3), num(w), layers, net, self.uuid()))
        self.items.append('(arc (start %s %s) (mid %s %s) (end %s %s) (width %s) (layer "%s") (net "%s") (uuid "%s"))'
                          % (num(x - 4), num(y + 3), num(x), num(y + 2), num(x + 4), num(y + 3), num(w), r.choice(names), net, self.uuid()))
        for i in range(4):
            vx, vy = x - 3 + 2 * i, y
            kind = r.choice(["", "", "blind", "buried", "micro"]) if self.ncopper > 2 else ""
            a, b = "F.Cu", "B.Cu"
            if kind:
                i1, i2 = sorted(r.sample(range(len(names)), 2))
                if kind == "micro":
                    i2 = i1 + 1
                a, b = names[i1], names[i2]
                if (a, b) == ("F.Cu", "B.Cu"):
                    kind = ""
            tent = ""
            if r.random() < 0.4:
                tent = " (tenting (front %s) (back %s))" % (r.choice(["yes", "no"]), r.choice(["yes", "no"]))
            size, drill = r.choice([(0.6, 0.3), (0.8, 0.4), (0.45, 0.2), (1.0, 0.6)])
            self.items.append('(via %s(at %s %s) (size %s) (drill %s) (layers "%s" "%s")%s (net "%s") (uuid "%s"))'
                              % (kind + " " if kind else "", num(vx), num(vy), num(size), num(drill), a, b, tent,
                                 r.choice([net, net, ""]) if True else net, self.uuid()))

    def text(self):
        r = self.rng
        cols, rows = 5, 4
        cell = 13.0
        cells = [(100 + cell * (c + 0.5), 100 + cell * (rw + 0.5)) for rw in range(rows) for c in range(cols)]
        r.shuffle(cells)
        kinds = ["footprint"] * 8 + ["texts"] * 5 + ["graphics"] * 4 + ["copper"] * 3
        n = 0
        for (x, y), kind in zip(cells, kinds):
            if kind == "footprint":
                n += 1
                self.footprint(n, x + r.choice([0, 0.123456, -0.5]), y)
            elif kind == "texts":
                self.texts(x, y)
            elif kind == "graphics":
                self.graphics(x, y)
            else:
                self.copper(x, y)
        w, h = cols * cell, rows * cell
        # (the edge: a rectangle, or lines with a round corner)
        if r.random() < 0.5:
            self.items.append('(gr_rect (start 100 100) (end %s %s) (stroke (width 0.1) (type default)) (fill no) (layer "Edge.Cuts") (uuid "%s"))'
                              % (num(100 + w), num(100 + h), self.uuid()))
        else:
            e = '(stroke (width 0.05) (type default)) (layer "Edge.Cuts")'
            x1, y1 = 100 + w, 100 + h
            self.items.append('(gr_line (start 102 100) (end %s 100) %s (uuid "%s"))' % (num(x1), e, self.uuid()))
            self.items.append('(gr_line (start %s 100) (end %s %s) %s (uuid "%s"))' % (num(x1), num(x1), num(y1), e, self.uuid()))
            self.items.append('(gr_line (start %s %s) (end 100 %s) %s (uuid "%s"))' % (num(x1), num(y1), num(y1), e, self.uuid()))
            self.items.append('(gr_line (start 100 %s) (end 100 102) %s (uuid "%s"))' % (num(y1), e, self.uuid()))
            self.items.append('(gr_arc (start 100 102) (mid 100.585786 100.585786) (end 102 100) %s (uuid "%s"))' % (e, self.uuid()))
        if r.random() < 0.6:
            self.items.append('(dimension (type aligned) (layer "%s") (uuid "%s") (pts (xy 100 %s) (xy %s %s)) (height 2) '
                              '(format (prefix "") (suffix "") (units 3) (units_format 1) (precision 4)) '
                              '(style (thickness 0.1) (arrow_length 1.27) (text_position_mode 0) (arrow_direction outward) '
                              '(extension_height 0.58642) (extension_offset 0.5) keep_text_aligned) '
                              '(gr_text "%s mm" (at %s %s) (layer "%s") (uuid "%s") %s))'
                              % (r.choice(["F.SilkS", "B.SilkS"]), self.uuid(), num(100 + h), num(100 + w), num(100 + h), num(w),
                                 num(100 + w / 2), num(100 + h + 0.85), "F.SilkS", self.uuid(), self.effects(thickness=0.15)))
        if r.random() < 0.7:
            layer = r.choice(self.copper_names())
            self.items.append('(zone (net "GND") (layer "%s") (uuid "%s") (hatch edge 0.5) (connect_pads (clearance 0.3)) '
                              '(min_thickness 0.25) (fill yes (thermal_gap 0.4) (thermal_bridge_width 0.5) (island_removal_mode %d)) '
                              '(polygon (pts (xy 101 101) (xy %s 101) (xy %s %s) (xy 101 %s))))'
                              % (layer, self.uuid(), r.choice([0, 1]), num(99 + w), num(99 + w), num(99 + h), num(99 + h)))
        inner = "".join(' (%d "In%d.Cu" signal)' % (2 + 2 * i, i) for i in range(1, self.ncopper - 1))
        setup = ["(pad_to_mask_clearance %s)" % num(r.choice([0, 0.05, 0.1, -0.02]))]
        if r.random() < 0.5:
            setup.append("(pad_to_paste_clearance %s)" % num(r.choice([-0.02, -0.05, 0.03])))
        if r.random() < 0.5:
            setup.append("(pad_to_paste_clearance_ratio %s)" % num(r.choice([-0.05, -0.1])))
        setup.append("(allow_soldermask_bridges_in_footprints no)")
        setup.append("(tenting (front %s) (back %s))" % (r.choice(["yes", "no"]), r.choice(["yes", "no"])))
        if r.random() < 0.5:
            setup.append("(aux_axis_origin 100 %s)" % num(100 + h))
        title = '\n\t(title_block (rev "%s"))' % r.choice(["A", "1.0", "B,2", "r*3%"]) if r.random() < 0.6 else ""
        head = ('(kicad_pcb (version 20260206) (generator "pcbnew") (generator_version "10.0")\n\t(general (thickness 1.6) '
                '(legacy_teardrops no))\n\t(paper "A4")%s\n\t(layers (0 "F.Cu" signal)%s (2 "B.Cu" signal) (9 "F.Adhes" user "F.Adhesive") '
                '(11 "B.Adhes" user "B.Adhesive") (13 "F.Paste" user) (15 "B.Paste" user) (5 "F.SilkS" user "F.Silkscreen") '
                '(7 "B.SilkS" user "B.Silkscreen") (1 "F.Mask" user) (3 "B.Mask" user) (17 "Dwgs.User" user "User.Drawings") '
                '(19 "Cmts.User" user "User.Comments") (25 "Edge.Cuts" user) (27 "Margin" user) (31 "F.CrtYd" user "F.Courtyard") '
                '(29 "B.CrtYd" user "B.Courtyard") (35 "F.Fab" user) (33 "B.Fab" user))\n\t(setup %s)\n\t' % (title, inner, " ".join(setup)))
        # (footprints, then drawings, then tracks and zones, as KiCad writes a board)
        order = {"(footprint": 0, "(gr_": 1, "(dimension": 1, "(segment": 2, "(arc": 2, "(via": 2, "(zone": 3}
        key = lambda item: next(v for k, v in order.items() if item.startswith(k))
        return head + "\n\t".join(sorted(self.items, key=key)) + "\n)\n"


def boards(folder, count, seed):
    os.makedirs(folder, exist_ok=True)
    made = []
    for n in range(count):
        rng = random.Random("%s-%d" % (seed, n))
        path = os.path.join(folder, "fab-%s-%d.kicad_pcb" % (seed, n))
        with open(path, "w") as f:
            f.write(Board(rng).text())
        # (the board as KiCad writes it: what it makes of what it read, saved by its own writer)
        import pcbnew
        pcbnew.SaveBoard(path, pcbnew.LoadBoard(path))
        for ext in (".kicad_pro", ".kicad_prl"):
            if os.path.exists(os.path.splitext(path)[0] + ext):
                os.remove(os.path.splitext(path)[0] + ext)
        made.append(path)
    return made


def main():
    args = sys.argv[1:]
    if args and args[0] == "--drawings":
        for board in args[1:]:
            add_drawings(board)
        return
    if args and args[0] == "--boards":
        seed = args[3] if len(args) > 3 else "0"
        for board in boards(args[1], int(args[2]), seed):
            fabricate(board)
        return
    for board in args:
        fabricate(board)


if __name__ == "__main__":
    main()
