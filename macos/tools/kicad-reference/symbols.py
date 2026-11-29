#!/usr/bin/env python3
"""KiCad's own drawing of the symbols of a symbol library, for checking JSpice's reading of symbols against.

  symbols.py svg LIBRARY.kicad_sym [SYMBOL]

runs `kicad-cli sym export svg` on the library (every unit and body style of every symbol, or of one symbol) and
prints, as JSON, what each drawing holds: {"file name without .svg": {"width", "height" (mm), "lines" (each a list of
[x, y] points, with "closed" and "width"), "circles" ([cx, cy, r, stroke width]), "arcs" (start, end, radius, large,
sweep, width), "texts" (x, y, anchor, rotation, size, text: the text KiCad plots, where its SVG anchors it)}}.
The strokes of KiCad's stroke font (the letters themselves) are left out; the hidden <text> elements KiCad writes
beside them say where each text is.

  symbols.py resave LIBRARY.kicad_sym OUT.kicad_sym

has KiCad read the library and save it (`kicad-cli sym upgrade --force`), for comparing a library JSpice writes with.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

NS = "{http://www.w3.org/2000/svg}"


def numbers(text):
    return [float(v) for v in re.findall(r"-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?", text)]


def style_width(style):
    m = re.search(r"stroke-width:\s*([0-9.]+)", style or "")
    return float(m.group(1)) if m else None


def read_svg(path):
    root = ET.parse(path).getroot()
    out = {"width": float(root.get("width").replace("mm", "")), "height": float(root.get("height").replace("mm", "")),
           "lines": [], "circles": [], "arcs": [], "texts": []}

    def walk(node, width, filled, rotation=0.0):
        tag = node.tag.replace(NS, "")
        style = node.get("style")
        turned = re.search(r"rotate\(\s*(-?[0-9.]+)", node.get("transform") or "")
        if turned:
            rotation = float(turned.group(1))
        if style:
            width = style_width(style) or width
            if "fill:#" in style.replace(" ", "") and "fill:none" not in style.replace(" ", ""):
                filled = "stroke:none" in style.replace(" ", "")
            else:
                filled = False
        if tag == "g" and node.get("class") == "stroked-text":
            return
        if tag == "path":
            d = node.get("d", "")
            if "A" in d:
                v = numbers(d)
                # M sx sy A rx ry rot large sweep ex ey
                out["arcs"].append({"start": v[0:2], "radius": v[2], "large": int(v[5]), "sweep": int(v[6]), "end": v[7:9],
                                    "width": width, "fill": filled})
            else:
                v = numbers(d)
                points = [[v[k], v[k + 1]] for k in range(0, len(v) - 1, 2)]
                out["lines"].append({"points": points, "closed": d.strip().endswith("Z"), "width": width, "fill": filled})
        elif tag == "circle":
            out["circles"].append({"center": [float(node.get("cx")), float(node.get("cy"))], "radius": float(node.get("r")),
                                   "width": width, "fill": filled})
        elif tag == "rect":
            x, y, w, h = (float(node.get(k)) for k in ("x", "y", "width", "height"))
            out["lines"].append({"points": [[x, y], [x + w, y], [x + w, y + h], [x, y + h]], "closed": True, "width": width,
                                 "fill": filled, "rx": float(node.get("rx") or 0)})
        elif tag == "text":
            out["texts"].append({"x": float(node.get("x")), "y": float(node.get("y")), "anchor": node.get("text-anchor"),
                                 "rotation": rotation, "size": float(node.get("font-size")), "text": node.text or ""})
        for child in node:
            walk(child, width, filled, rotation)

    walk(root, None, False)
    return out


def svg(library, symbol=None):
    with tempfile.TemporaryDirectory() as folder:
        command = ["kicad-cli", "sym", "export", "svg", "-o", folder]
        if symbol:
            command += ["--symbol", symbol]
        subprocess.run(command + [library], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        out = {}
        for name in sorted(os.listdir(folder)):
            if name.endswith(".svg"):
                out[name[:-4]] = read_svg(os.path.join(folder, name))
        json.dump(out, sys.stdout)


def resave(library, out):
    subprocess.run(["kicad-cli", "sym", "upgrade", "--force", "-o", out, library], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "svg":
        svg(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else None)
    elif len(sys.argv) == 4 and sys.argv[1] == "resave":
        resave(sys.argv[2], sys.argv[3])
    else:
        sys.exit(__doc__)
