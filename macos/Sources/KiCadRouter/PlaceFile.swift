// Ported from KiCad 10.0.8: pcbnew/exporters/place_file_exporter.cpp (PLACE_FILE_EXPORTER::GenPositionData: the
// footprints' positions for pick and place, as CSV or as KiCad's own table), common/string_utils.cpp (StrNumCmp: the
// order of the references) and pcbnew/pcbnew_jobs_handler.cpp (JobExportPos: the exporter as `kicad-cli pcb export
// pos` sets it).
// Copyright (C) 2015-2016 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// KiCad's footprint position file of a board (PLACE_FILE_EXPORTER), as `kicad-cli pcb export pos` writes it
public struct PlaceFile {
    public enum Side: Sendable { case front, back, both }

    public var side = Side.both
    public var csv = true
    public var millimetres = true
    public var onlySMD = false
    public var excludeThroughHole = false
    public var excludeDNP = false
    public var excludeBOM = false
    /// Positions from the board's drill and place file origin
    public var useAuxOrigin = false
    public var negateBottomX = false
    public var version = "10.0.8"
    public var date = Date()
    public var timeZone = TimeZone.current

    public init() {}

    /// StrNumCmp: two texts compared, the numbers in them as numbers
    static func strNumCmp(_ a: String, _ b: String) -> Int {
        let s1 = Array(a.unicodeScalars), s2 = Array(b.unicodeScalars)
        var i = 0, j = 0
        func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }
        while i < s1.count && j < s2.count {
            var c1 = s1[i].value, c2 = s2[j].value
            if isDigit(s1[i]) && isDigit(s2[j]) {
                var n1 = 0, n2 = 0
                repeat {
                    n1 = n1 &* 10 &+ Int(s1[i].value) - 48
                    i += 1
                } while i < s1.count && isDigit(s1[i])
                repeat {
                    n2 = n2 &* 10 &+ Int(s2[j].value) - 48
                    j += 1
                } while j < s2.count && isDigit(s2[j])
                if n1 < n2 { return -1 }
                if n1 > n2 { return 1 }
                c1 = i < s1.count ? s1[i].value : 0
                c2 = j < s2.count ? s2[j].value : 0
            }
            if c1 < c2 { return -1 }
            if c1 > c2 { return 1 }
            if i < s1.count { i += 1 }
            if j < s2.count { j += 1 }
        }
        if i == s1.count && j != s2.count { return -1 }
        if i != s1.count && j == s2.count { return 1 }
        return 0
    }

    /// GenPositionData
    public func text(_ board: PlotBoard) -> String {
        struct Entry {
            var reference: String
            var value: String
            var package: String
            var position: IPoint
            var orientation: Double
            var layer: Int
        }
        var list: [Entry] = []
        var lenRef = 8, lenVal = 8, lenPkg = 16
        for fp in board.footprints {
            if side != .both {
                if fp.layer == 2 && side != .back { continue }
                if fp.layer == 0 && side != .front { continue }
            }
            if fp.attributes.contains("exclude_from_pos_files") { continue }
            if onlySMD && !fp.attributes.contains("smd") { continue }
            // (FOOTPRINT::HasThroughHolePads: a pad that is not a surface mount one)
            if excludeThroughHole && fp.pads.contains(where: { $0.pad.attribute != .smd }) { continue }
            if excludeDNP && fp.dnp { continue }
            if excludeBOM && fp.attributes.contains("exclude_from_bom") { continue }
            let texts = BoardText.FootprintTexts(fp.node)
            let reference: String
            if let shown = try? BoardText.shownText(fp.reference, footprint: texts, depth: 0) {
                reference = String(String.UnicodeScalarView(shown))
            } else {
                reference = fp.reference
            }
            let value = fp.value.isEmpty ? "" : String(String.UnicodeScalarView(BoardText.unescape(Array(fp.value.unicodeScalars))))
            let id = fp.node.text(at: 0) ?? ""
            let package = id.firstIndex(of: ":").map { String(id[id.index(after: $0)...]) } ?? id
            lenRef = max(lenRef, reference.unicodeScalars.count)
            lenVal = max(lenVal, value.unicodeScalars.count)
            lenPkg = max(lenPkg, package.utf8.count)
            list.append(Entry(reference: reference, value: value, package: package, position: fp.position,
                              orientation: fp.orientation.normalized180.degrees, layer: fp.layer))
        }
        if list.count > 1 {
            // sortFPlist, by std::sort as KiCad's build sorts (which footprints of one reference come out by)
            Clipper.introSort(&list) { a, b in
                a.layer == b.layer ? Self.strNumCmp(a.reference, b.reference) < 0 : a.layer > b.layer
            }
        }
        let unit = millimetres ? 1.0 / 1_000_000.0 : 0.001 / 25400.0
        let offset = useAuxOrigin ? board.auxOrigin : IPoint.zero
        var out = ""
        func place(_ e: Entry) -> (x: Double, y: Double) {
            var p = e.position - offset
            if e.layer == 2 && negateBottomX { p.x = -p.x }
            return (Double(p.x) * unit, Double(-p.y) * unit)
        }
        if csv {
            out += "Ref,Val,Package,PosX,PosY,Rot,Side\n"
            for e in list {
                let (x, y) = place(e)
                out += "\"\(e.reference)\",\"\(e.value)\",\"\(e.package)\","
                out += String(format: "%f,%f,%f", x, y, e.orientation)
                out += "," + (e.layer == 0 ? "top" : "bottom") + "\n"
            }
            return out
        }
        func pad(_ s: String, _ width: Int) -> String { s + String(repeating: " ", count: max(0, width - s.unicodeScalars.count)) }
        func right(_ s: String, _ width: Int) -> String { String(repeating: " ", count: max(0, width - s.count)) + s }
        out += "### Footprint positions - created on \(GerberPlotter.isoCombined(date, timeZone)) ###\n"
        out += "### Printed by KiCad version \(version)\n"
        out += millimetres ? "## Unit = mm, Angle = deg.\n" : "## Unit = inches, Angle = deg.\n"
        out += "## Side : " + (side == .back ? "bottom" : side == .front ? "top" : "All") + "\n"
        out += pad("# Ref", lenRef) + "  " + pad("Val", lenVal) + "  " + pad("Package", lenPkg) + "  "
            + right("PosX", 9) + "  " + right("PosY", 9) + "  " + right("Rot", 8) + "  Side\n"
        for e in list {
            let (x, y) = place(e)
            func clean(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "_") }
            out += pad(clean(e.reference), lenRef) + "  " + pad(clean(e.value), lenVal) + "  " + pad(clean(e.package), lenPkg) + "  "
            out += String(format: "%9.4f  %9.4f  %8.4f  ", x, y, e.orientation) + (e.layer == 0 ? "top" : "bottom") + "\n"
        }
        out += "## End\n"
        return out
    }
}

extension BoardFabrication {
    /// The board's position file as `kicad-cli pcb export pos --side both --format csv --units mm` writes it (with
    /// --exclude-dnp if `excludeDNP`)
    public func positions(_ board: PlotBoard, excludeDNP: Bool = true) -> String {
        var file = PlaceFile()
        file.excludeDNP = excludeDNP
        file.version = version
        file.date = date
        file.timeZone = timeZone
        return file.text(board)
    }
}
