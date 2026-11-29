#!/usr/bin/env python3
"""What KiCad itself makes of a board and a schematic of parts without simulation models, for checking JSpice's
netlist and board of them against.

  parts.py pads BOARD.kicad_pcb

prints, as JSON, what KiCad's pcbnew reads of the board: {"footprints": {reference: {"value", "footprint", "path",
"pads": {pad number: net name}}}} (a pad number of several pads gives the nets of each, joined by "|" where they
differ).

  parts.py netlist SCHEMATIC.kicad_sch

has KiCad export the schematic's netlist (`kicad-cli sch export netlist`) and prints it as JSON: {"components":
{reference: {"value", "footprint"}}, "nets": {net name: [[reference, pin, pin function, pin type], …]}}.
"""
import json
import re
import subprocess
import sys
import tempfile


def pads(board_file):
    import pcbnew
    board = pcbnew.LoadBoard(board_file)
    out = {}
    for footprint in board.GetFootprints():
        nets = {}
        for pad in footprint.Pads():
            number = pad.GetNumber()
            net = pad.GetNetname()
            if number in nets and net not in nets[number].split("|"):
                nets[number] += "|" + net
            elif number not in nets:
                nets[number] = net
        out[footprint.GetReference()] = {"value": footprint.GetValue(), "footprint": footprint.GetFPIDAsString(),
                                         "path": footprint.GetPath().AsString(), "pads": nets}
    json.dump({"footprints": out}, sys.stdout)


def tokens(text):
    """An S-expression as nested lists, strings unquoted"""
    stack = [[]]
    i = 0
    while i < len(text):
        c = text[i]
        if c == "(":
            stack.append([])
            i += 1
        elif c == ")":
            done = stack.pop()
            stack[-1].append(done)
            i += 1
        elif c == '"':
            j = i + 1
            out = []
            while text[j] != '"':
                if text[j] == "\\":
                    j += 1
                out.append(text[j])
                j += 1
            stack[-1].append("".join(out))
            i = j + 1
        elif c.isspace():
            i += 1
        else:
            j = i
            while j < len(text) and not text[j].isspace() and text[j] not in "()":
                j += 1
            stack[-1].append(text[i:j])
            i = j
    return stack[0][0]


def child(node, name):
    for item in node[1:]:
        if isinstance(item, list) and item and item[0] == name:
            return item
    return None


def value(node, name):
    found = child(node, name)
    return found[1] if found and len(found) > 1 else ""


def netlist(schematic):
    with tempfile.TemporaryDirectory() as folder:
        out = folder + "/netlist.net"
        subprocess.run(["kicad-cli", "sch", "export", "netlist", "--format", "kicadsexpr", "-o", out, schematic], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        tree = tokens(open(out, encoding="utf-8").read())
    components = {}
    for comp in (child(tree, "components") or [])[1:]:
        components[value(comp, "ref")] = {"value": value(comp, "value"), "footprint": value(comp, "footprint")}
    nets = {}
    for net in (child(tree, "nets") or [])[1:]:
        nodes = []
        for node in net[1:]:
            if isinstance(node, list) and node[0] == "node":
                nodes.append([value(node, "ref"), value(node, "pin"), value(node, "pinfunction"), value(node, "pintype")])
        nets[value(net, "name")] = nodes
    json.dump({"components": components, "nets": nets}, sys.stdout)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "pads":
        pads(sys.argv[2])
    elif len(sys.argv) == 3 and sys.argv[1] == "netlist":
        netlist(sys.argv[2])
    else:
        sys.exit(__doc__)
