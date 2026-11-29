// Ported from KiCad 10.0.8: pcbnew/exporters/gendrill_excellon_writer.cpp (EXCELLON_WRITER: a drill file's header,
// tool table, holes and slots, its coordinates' formats), pcbnew/exporters/gendrill_writer_base.cpp with
// gendrill_writer_base.h (GENDRILL_WRITER_BASE::buildHolesList, getUniqueLayerPairs, getDrillFileName and
// BuildFileFunctionAttributeString; DRILL_SPAN and the holes' order), pcbnew/pcb_track.cpp (PCB_VIA::LayerPair) and
// pcbnew/pcbnew_jobs_handler.cpp (JobExportDrill: the writer as `kicad-cli pcb export drill` sets it).
// Copyright (C) 1992-2017 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// KiCad's Excellon drill files of a board (EXCELLON_WRITER), as `kicad-cli pcb export drill --format excellon` writes
/// them: the through holes (plated and unplated in files of their own, or in one), and a file for each pair of
/// layers blind and buried vias go between
public struct ExcellonWriter {
    /// EXCELLON_WRITER::ZEROS_FMT
    public enum ZerosFormat: Int, Sendable { case decimal, suppressLeading, suppressTrailing, keepZeros }

    public var metric = true
    public var zerosFormat = ZerosFormat.decimal
    /// Plated and unplated holes in one file (kicad-cli's, unless --excellon-separate-th)
    public var mergePTHNPTH = true
    public var mirrorY = false
    public var minimalHeader = false
    /// Slots routed (G00, M15, G01, M16) and not drilled along (G85): --excellon-oval-format route
    public var routeModeForOval = false
    /// The holes' positions from the board's drill origin (--drill-origin plot) and not from the page's
    public var useAuxOrigin = false
    public var version = "10.0.8"
    public var date = Date()
    public var timeZone = TimeZone.current

    public init() {}

    /// HOLE_ATTRIBUTE, in KiCad's order
    enum HoleAttribute: Int { case unknown, viaThrough, viaBuried, viaBackdrill, pad, padCastellated, padPressFit, mechanical }

    struct Hole {
        var diameter = 0
        var size = IPoint.zero
        var orientation = EDAAngle.zero
        /// 0 round, 1 a slot
        var shape = 0
        var position = IPoint.zero
        var notPlated = false
        var attribute = HoleAttribute.unknown
        var toolReference = -1
    }

    struct Tool {
        var diameter = 0
        var notPlated = false
        var attribute = HoleAttribute.unknown
    }

    /// DRILL_SPAN: the layers a file's holes go between (KiCad ids), top then bottom
    struct Span: Hashable {
        var top = 0, bottom = 2
        var nonPlatedFile = false
        var isThrough: Bool { top == 0 && bottom == 2 }
    }

    /// IsCopperLayerLowerThan: whether copper layer `a` is nearer the back than `b`
    static func isLower(_ a: Int, _ b: Int) -> Bool {
        if a == b { return false }
        if a == 2 { return true }
        if b == 2 { return false }
        return a > b
    }

    /// PCB_VIA::LayerPair
    static func layerPair(_ via: PlotBoard.Track) -> (top: Int, bottom: Int) {
        if via.viaType == .through { return (0, 2) }
        return isLower(via.bottomLayer, via.topLayer) ? (via.topLayer, via.bottomLayer) : (via.bottomLayer, via.topLayer)
    }

    /// getUniqueLayerPairs: the through holes' first, then each other pair vias go between
    static func uniqueLayerPairs(_ board: PlotBoard) -> [Span] {
        var unique = Set<Span>()
        for via in board.tracks where via.kind == .via {
            let (top, bottom) = layerPair(via)
            if !(top == 0 && bottom == 2) { unique.insert(Span(top: top, bottom: bottom)) }
        }
        return [Span()] + unique.sorted { ($0.top, $0.bottom) < ($1.top, $1.bottom) }
    }

    /// buildHolesList: the holes of a span, sorted, and the tools they are drilled with
    func holes(_ board: PlotBoard, _ span: Span, npth: Bool) -> (holes: [Hole], tools: [Tool]) {
        var holes: [Hole] = []
        if !npth {
            for via in board.tracks where via.kind == .via {
                if via.drill == 0 { continue }
                let (top, bottom) = Self.layerPair(via)
                guard top == span.top && bottom == span.bottom else { continue }
                var h = Hole()
                h.attribute = span.isThrough ? .viaThrough : .viaBuried
                h.diameter = via.drill
                h.size = IPoint(via.drill, via.drill)
                h.position = via.start
                holes.append(h)
            }
        }
        if span.isThrough {
            for fp in board.footprints {
                for pad in fp.pads {
                    let p = pad.pad
                    if !mergePTHNPTH {
                        if !npth && p.attribute == .npth { continue }
                        if npth && p.attribute != .npth { continue }
                    }
                    if p.drill.x == 0 { continue }
                    var h = Hole()
                    h.notPlated = p.attribute == .npth
                    if h.notPlated {
                        h.attribute = .mechanical
                    } else if pad.property == "pad_prop_castellated" {
                        h.attribute = .padCastellated
                    } else if pad.property == "pad_prop_pressfit" {
                        h.attribute = .padPressFit
                    } else {
                        h.attribute = .pad
                    }
                    h.orientation = p.orientation
                    h.diameter = min(p.drill.x, p.drill.y)
                    if p.oblong && p.drill.x != p.drill.y { h.shape = 1 }
                    h.size = p.drill
                    h.position = p.pos
                    holes.append(h)
                }
            }
        }
        // cmpHoleSorting, by std::sort as KiCad's build sorts
        var sorted = holes
        Clipper.introSort(&sorted) { x, y in
            if x.notPlated != y.notPlated { return y.notPlated }
            if x.diameter != y.diameter { return x.diameter < y.diameter }
            if x.attribute != y.attribute { return x.attribute.rawValue < y.attribute.rawValue }
            if x.position.x != y.position.x { return x.position.x < y.position.x }
            return x.position.y < y.position.y
        }
        var tools: [Tool] = []
        var out = sorted
        var lastHole = -1, lastNotPlated = false, lastAttribute = HoleAttribute.unknown
        for i in out.indices {
            if out[i].diameter != lastHole || out[i].notPlated != lastNotPlated || out[i].attribute != lastAttribute {
                tools.append(Tool(diameter: out[i].diameter, notPlated: out[i].notPlated, attribute: out[i].attribute))
                (lastHole, lastNotPlated, lastAttribute) = (out[i].diameter, out[i].notPlated, out[i].attribute)
            }
            out[i].toolReference = tools.count
        }
        return (out, tools)
    }

    /// layerName and layerPairName: "front", "back", "in1"…
    static func layerName(_ layer: Int) -> String { layer == 0 ? "front" : layer == 2 ? "back" : "in\((layer - 2) / 2)" }

    /// getDrillFileName
    func fileName(_ board: PlotBoard, _ span: Span, npth: Bool) -> String {
        var extend = ""
        if npth {
            extend = "-NPTH"
        } else if span.isThrough {
            if !mergePTHNPTH { extend = "-PTH" }
        } else {
            extend = "-" + Self.layerName(span.top) + "-" + Self.layerName(span.bottom)
        }
        return board.baseName + extend + ".drl"
    }

    enum FileType { case pth, npth, mixed }

    /// BuildFileFunctionAttributeString, as an NC drill file's comment
    func fileFunction(_ board: PlotBoard, _ span: Span, _ type: FileType) -> String {
        var text = "; #@! TF.FileFunction,"
        text += type == .npth ? "NonPlated," : type == .mixed ? "MixedPlating," : "Plated,"
        func number(_ layer: Int) -> Int { layer == 0 ? 1 : layer == 2 ? board.copperLayerCount : (layer - 2) / 2 + 1 }
        var l1 = number(span.top), l2 = number(span.bottom)
        if l1 > l2 { swap(&l1, &l2) }
        text += "\(l1),\(l2)"
        if type == .npth {
            text += ",NPTH"
        } else if type == .mixed {
        } else if l1 == 1 && l2 == board.copperLayerCount {
            text += ",PTH"
        } else if l1 == 1 || l2 == board.copperLayerCount {
            text += ",Blind"
        } else {
            text += ",Buried"
        }
        return text
    }

    /// writeCoordinates
    func coordinates(_ x: Double, _ y: Double) -> String {
        let lhs = metric ? 3 : 2, rhs = metric ? 3 : 4
        let mantissa = metric ? 3 : 4
        switch zerosFormat {
        case .decimal:
            func one(_ v: Double) -> String {
                var s = String(format: "%.\(mantissa)f", v)
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s += "0" }
                return s
            }
            return "X\(one(x))Y\(one(y))\n"
        case .suppressLeading:
            var (cx, cy) = (x, y)
            for _ in 0..<rhs { cx *= 10; cy *= 10 }
            return "X\(KiMath.round(cx))Y\(KiMath.round(cy))\n"
        case .suppressTrailing, .keepZeros:
            var (cx, cy) = (x, y)
            for _ in 0..<rhs { cx *= 10; cy *= 10 }
            func padded(_ v: Double) -> String {
                let pad = lhs + rhs + (v < 0 ? 1 : 0)
                var s = String(format: "%0\(pad)d", KiMath.round(v))
                if zerosFormat == .suppressTrailing {
                    var chars = Array(s)
                    var j = chars.count - 1
                    while j > 0 && chars[j] == "0" {
                        chars.removeLast()
                        j -= 1
                    }
                    s = String(chars)
                }
                return s
            }
            return "X\(padded(cx))Y\(padded(cy))\n"
        }
    }

    /// createDrillFile: a drill file's text
    func text(_ board: PlotBoard, _ span: Span, _ type: FileType, holes: [Hole], tools: [Tool]) -> String {
        let conversion = metric ? 1.0 / 1_000_000.0 : 0.001 / 25400.0
        let mantissa = metric ? 3 : 4
        let offset = useAuxOrigin ? board.auxOrigin : IPoint.zero
        var out = "M48\n"
        if !minimalHeader {
            out += "; DRILL file KiCad \(version) date \(GerberPlotter.isoCombined(date, timeZone))\n"
            let formats = ["decimal", "suppress leading zeros", "suppress trailing zeros", "keep zeros"]
            let precision = zerosFormat == .decimal ? "-:-" : (metric ? "3:3" : "2:4")
            out += "; FORMAT={\(precision)/ absolute / \(metric ? "metric" : "inch") / \(formats[zerosFormat.rawValue])}\n"
            out += "; #@! TF.CreationDate,\(GerberPlotter.creationDate(date, timeZone))\n"
            out += "; #@! TF.GenerationSoftware,Kicad,Pcbnew,\(version)\n"
            out += fileFunction(board, span, type) + "\n"
            out += "FMAT,2\n"
        }
        out += metric ? "METRIC" : "INCH"
        switch zerosFormat {
        case .decimal, .keepZeros: out += "\n"
        case .suppressLeading: out += ",TZ\n"
        case .suppressTrailing: out += ",LZ\n"
        }
        for (i, tool) in tools.enumerated() {
            if !minimalHeader {
                switch tool.attribute {
                case .viaThrough: out += "; #@! TA.AperFunction,Plated,PTH,ViaDrill\n"
                case .viaBuried: out += "; #@! TA.AperFunction,Plated,Buried,ViaDrill\n"
                case .viaBackdrill: out += "; #@! TA.AperFunction,NonPlated,BackDrill\n"
                case .pad: out += "; #@! TA.AperFunction,Plated,PTH,ComponentDrill\n"
                case .padCastellated: out += "; #@! TA.AperFunction,Plated,PTH,CastelletedDrill\n"
                case .padPressFit: out += "; #@! TA.AperFunction,Plated,PTH,ComponentDrill,PressFit\n"
                case .mechanical: out += "; #@! TA.AperFunction,NonPlated,NPTH,ComponentDrill\n"
                case .unknown: out += "; #@! TD\n"
                }
            }
            out += "T\(i + 1)C" + String(format: "%.\(mantissa)f", Double(tool.diameter) * conversion) + "\n"
        }
        out += "%\nG90\nG05\n"
        var toolReference = -2
        for h in holes where h.shape == 0 {
            if toolReference != h.toolReference {
                toolReference = h.toolReference
                out += "T\(toolReference)\n"
            }
            let x0 = h.position.x - offset.x
            var y0 = h.position.y - offset.y
            if !mirrorY { y0 *= -1 }
            out += coordinates(Double(x0) * conversion, Double(y0) * conversion)
        }
        toolReference = -2
        for h in holes where h.shape != 0 {
            if toolReference != h.toolReference {
                toolReference = h.toolReference
                out += "T\(toolReference)\n"
            }
            let diam = min(h.size.x, h.size.y)
            if diam == 0 { continue }
            let c = IPoint(h.position.x - offset.x, h.position.y - offset.y)
            var a = c, b = c
            if h.size.x < h.size.y {
                let delta = (h.size.y - h.size.x) / 2
                a.y -= delta
                b.y += delta
            } else {
                let delta = (h.size.x - h.size.y) / 2
                a.x -= delta
                b.x += delta
            }
            a = KiMath.rotate(a, around: c, h.orientation)
            b = KiMath.rotate(b, around: c, h.orientation)
            if !mirrorY {
                a.y *= -1
                b.y *= -1
            }
            if routeModeForOval { out += "G00" }
            let first = coordinates(Double(a.x) * conversion, Double(a.y) * conversion)
            if !routeModeForOval {
                out += first.dropLast() + "G85"
            } else {
                out += first + "M15\nG01"
            }
            out += coordinates(Double(b.x) * conversion, Double(b.y) * conversion)
            if routeModeForOval { out += "M16\n" }
            out += "G05\n"
        }
        out += "M30\n"
        return out
    }

    /// CreateDrillandMapFilesSet: the drill files, each one's name and text, in the order KiCad writes them
    public func files(_ board: PlotBoard) -> [(name: String, text: String)] {
        var spans = Self.uniqueLayerPairs(board)
        if !mergePTHNPTH { spans.append(Span(top: 0, bottom: 2, nonPlatedFile: true)) }
        var out: [(name: String, text: String)] = []
        for span in spans {
            let npth = mergePTHNPTH ? false : span.nonPlatedFile
            let (holes, tools) = self.holes(board, span, npth: npth)
            guard !holes.isEmpty || npth || span.isThrough else { continue }
            var type = FileType.pth
            if span.isThrough { type = mergePTHNPTH ? .mixed : npth ? .npth : .pth }
            out.append((fileName(board, span, npth: npth), text(board, span, type, holes: holes, tools: tools)))
        }
        return out
    }
}

extension BoardFabrication {
    /// The board's drill files as `kicad-cli pcb export drill --format excellon --excellon-units mm
    /// --excellon-zeros-format decimal --drill-origin absolute` writes them (with --excellon-separate-th if
    /// `separate`: plated and unplated holes in files of their own)
    public func drill(_ board: PlotBoard, separate: Bool = true) -> [(name: String, text: String)] {
        var writer = ExcellonWriter()
        writer.mergePTHNPTH = !separate
        writer.version = version
        writer.date = date
        writer.timeZone = timeZone
        return writer.files(board)
    }

    /// The board's drill maps as `kicad-cli pcb export drill --generate-map --map-format pdf|svg` writes them with the
    /// options of `drill` (a map for each drill file: NAME-PTH-drl_map.pdf…)
    public func drillMaps(_ board: PlotBoard, separate: Bool = true, format: ExcellonWriter.MapFormat = .pdf,
                          compressed: Bool = true) -> [(name: String, data: Data)] {
        var writer = ExcellonWriter()
        writer.mergePTHNPTH = !separate
        writer.version = version
        writer.date = date
        writer.timeZone = timeZone
        return writer.mapFiles(board, format: format, compressed: compressed)
    }
}
