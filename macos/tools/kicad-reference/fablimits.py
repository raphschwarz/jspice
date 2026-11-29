#!/usr/bin/env python3
"""KiCad's own reading of boards whose rules are a board house's limits (KiCadKit's FabricationLimits, applied to a
project's constraints and its rules file), for checking that KiCad holds the limits the port wrote and finds what
breaks them:

    fablimits.py check BOARD.kicad_pcb...

For each board (its project, BOARD.kicad_pro, and its rules file, BOARD.kicad_dru, beside it): the Board Setup's
constraints as KiCad's pcbnew reads them from the project (BOARD_DESIGN_SETTINGS, in nanometres), the board's
copper layers as it reads them and its Default net class's track width, differential pair width and gap and
clearance (which TranslineTests' width for an impedance is applied to), written to standard output as JSON by the
board's path; and kicad-cli's design rules
check of the board, written beside it as BOARD.drc (its own JSON report, as drc.py writes it: its date taken out).
kicad-cli says nothing of a rules file it cannot read (it checks without its rules), so that it took the rules is
known by what it finds: FabricationLimitsTests.swift makes the boards, with something to break each rule, and reads
both.
"""

import json
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

import pcbnew


CONSTRAINTS = {
    "min_clearance": "m_MinClearance",
    "min_connection": "m_MinConn",
    "min_track_width": "m_TrackMinWidth",
    "min_via_annular_width": "m_ViasMinAnnularWidth",
    "min_via_diameter": "m_ViasMinSize",
    "min_through_hole_diameter": "m_MinThroughDrill",
    "min_microvia_diameter": "m_MicroViasMinSize",
    "min_microvia_drill": "m_MicroViasMinDrill",
    "min_hole_to_hole": "m_HoleToHoleMin",
    "min_hole_clearance": "m_HoleClearance",
    "min_silk_clearance": "m_SilkClearance",
    "min_text_height": "m_MinSilkTextHeight",
    "min_text_thickness": "m_MinSilkTextThickness",
    "min_copper_edge_clearance": "m_CopperEdgeClearance",
}


def constraints(board_path):
    """The board's constraints as pcbnew has them once it has read the board and its project, its copper layers, and
    its Default net class's sizes"""
    board = pcbnew.LoadBoard(board_path)
    settings = board.GetDesignSettings()
    layers = [board.GetLayerName(layer) for layer in board.GetEnabledLayers().CuStack()]
    netclass = settings.m_NetSettings.GetDefaultNetclass()
    sizes = {"trackWidth": int(netclass.GetTrackWidth()), "diffPairWidth": int(netclass.GetDiffPairWidth()),
             "diffPairGap": int(netclass.GetDiffPairGap()), "clearance": int(netclass.GetClearance())}
    return {key: int(getattr(settings, attribute)) for key, attribute in CONSTRAINTS.items()}, layers, sizes


def drc(board_path):
    """kicad-cli's check of the board, its report beside it; what kicad-cli said"""
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "drc.json")
        run = subprocess.run(["kicad-cli", "pcb", "drc", "--format", "json", "--units", "mm", "--severity-error",
                              "--severity-warning", "-o", out, board_path], capture_output=True, text=True)
        if run.returncode != 0 or not os.path.exists(out):
            raise RuntimeError(f"{board_path}: kicad-cli's design rules check failed ({run.returncode}): {run.stdout}{run.stderr}")
        with open(out) as f:
            report = json.load(f)
    report.pop("date", None)
    with open(os.path.splitext(board_path)[0] + ".drc", "w") as f:
        json.dump(report, f, indent=1, sort_keys=True)
        f.write("\n")
    return (run.stdout + run.stderr).strip()


def check(boards):
    out = {}
    for board in boards:
        values, layers, sizes = constraints(board)
        out[board] = {"constraints": values, "copperLayers": layers, "defaultNetClass": sizes}
    # (kicad-cli starts anew for each board: a few at a time)
    with ThreadPoolExecutor(max_workers=3) as pool:
        for board, said in zip(boards, pool.map(drc, boards)):
            out[board]["said"] = said
    json.dump(out, sys.stdout, indent=1, sort_keys=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "check":
        check(sys.argv[2:])
    else:
        sys.exit(__doc__)
