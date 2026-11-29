// Ported from KiCad 10.0.8: pcbnew/exporters/gerber_jobfile_writer.cpp (GERBER_JOBFILE_WRITER: the .gbrjob file that
// goes with a set of Gerbers: the board's size and layers, its least clearances and widths, the files and what each
// is, the stackup's materials), pcbnew/board_stackup_manager/stackup_predefined_prms.cpp (the stackup's standard
// colours, as the job file names them), pcbnew/board.cpp (ComputeBoundingBox of the board's edges) and
// pcbnew/board_connected_item.cpp (GetOwnClearance), written as nlohmann::json writes an ordered object indented by
// two spaces.
// Copyright (C) 2018 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// KiCad's Gerber job file (GERBER_JOBFILE_WRITER)
enum GerberJobFile {
    /// A JSON value with its members in the order they were put (nlohmann::ordered_json)
    indirect enum JSON {
        case string(String)
        case number(Double)
        case integer(Int)
        case bool(Bool)
        case object([(String, JSON)])
        case array([JSON])

        static func quoted(_ s: String) -> String {
            var out = "\""
            for u in s.unicodeScalars {
                switch u {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                case "\u{08}": out += "\\b"
                case "\u{0C}": out += "\\f"
                default:
                    if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
                }
            }
            return out + "\""
        }

        /// dump( 2 ): indented by two spaces
        func dump(_ indent: Int = 0) -> String {
            let pad = String(repeating: " ", count: indent + 2), close = String(repeating: " ", count: indent)
            switch self {
            case .string(let s): return Self.quoted(s)
            case .number(let d): return "\(d)"
            case .integer(let i): return "\(i)"
            case .bool(let b): return b ? "true" : "false"
            case .object(let members):
                if members.isEmpty { return "{}" }
                return "{\n" + members.map { pad + Self.quoted($0.0) + ": " + $0.1.dump(indent + 2) }.joined(separator: ",\n") + "\n" + close + "}"
            case .array(let items):
                if items.isEmpty { return "[]" }
                return "[\n" + items.map { pad + $0.dump(indent + 2) }.joined(separator: ",\n") + "\n" + close + "]"
            }
        }
    }

    /// mapValue: nanometres as millimetres to four decimals
    static func mapValue(_ nm: Int) -> JSON {
        .number(Double(String(format: "%.4f", Double(nm) * (1.0 / 1_000_000.0))) ?? 0)
    }

    /// FAB_LAYER_COLOR::GetColorAsString of a standard colour, or a user's ("#RRGGBB…") as R…G…B…
    static func colorName(_ name: String, dielectric: Bool) -> String {
        if name.hasPrefix("#") {
            let hex = Array(name.dropFirst())
            func byte(_ i: Int) -> Int { i + 1 < hex.count ? Int(String(hex[i...(i + 1)]), radix: 16) ?? 0 : 0 }
            // (COLOR4D of the text, then a wxColour of it: each made a byte again, rounded)
            func through(_ b: Int) -> Int { Int((Double(b) / 255.0 * 255.0) + 0.5) }
            return "R\(through(byte(0)))G\(through(byte(2)))B\(through(byte(4)))"
        }
        let mask: [(String, [Int])] = [("Green", [60, 150, 80]), ("Red", [128, 0, 0]), ("Blue", [0, 0, 128]), ("Purple", [80, 0, 80]),
                                       ("Black", [20, 20, 20]), ("White", [200, 200, 200]), ("Yellow", [128, 128, 0]),
                                       ("User defined", [128, 128, 128])]
        let diel: [(String, [Int])] = [("FR4 natural", [109, 116, 75]), ("PTFE natural", [252, 252, 250]), ("Polyimide", [205, 130, 0]),
                                       ("Phenolic natural", [92, 17, 6]), ("Aluminum", [213, 213, 213]), ("User defined", [128, 128, 128])]
        guard let c = (dielectric ? diel : mask).first(where: { $0.0 == name }) else { return name }
        if ["green", "red", "blue", "black", "white", "yellow"].contains(name.lowercased()) { return name }
        let v = c.1.map { Int(Double($0) / 255.0 * 255) }
        return "R\(v[0])G\(v[1])B\(v[2])"
    }

    static func text(_ board: PlotBoard, files: [(layer: Int, name: String)], version: String, date: Date, timeZone: TimeZone) -> String {
        var root: [(String, JSON)] = []
        root.append(("Header", .object([
            ("GenerationSoftware", .object([("Vendor", .string("KiCad")), ("Application", .string("Pcbnew")), ("Version", .string(version))])),
            ("CreationDate", .string(GerberPlotter.creationDate(date, timeZone))),
        ])))
        root.append(("GeneralSpecs", generalSpecs(board)))
        root.append(("DesignRules", designRules(board)))
        root.append(("FilesAttributes", filesAttributes(board, files)))
        root.append(("MaterialStackup", materialStackup(board)))
        return JSON.object(root).dump() + "\n"
    }

    /// GetBoardEdgesBoundingBox: the board's and its footprints' drawings on Edge.Cuts, by their boxes
    static func edgesBox(_ board: PlotBoard) -> IBox? {
        var box: IBox?
        let world = board.world
        func merge(_ node: SExpr, _ placement: BoardWorld.FootprintPlacement?) {
            guard node.value("layer") == "Edge.Cuts", let o = world.outlineShape(node, placement: placement) else { return }
            let b = BoardDRC.drawingBox(o, filled: BoardDRC.solidFill(node), maxError: board.maxError).0
            if box == nil { box = b } else { box!.merge(b) }
        }
        for node in board.board.root.items where ["gr_line", "gr_rect", "gr_arc", "gr_circle", "gr_poly", "gr_curve"].contains(node.head ?? "") {
            merge(node, nil)
        }
        for fp in board.board.root.all("footprint") {
            let placement = BoardWorld.FootprintPlacement(fp)
            for node in fp.items where BoardWorld.footprintShapeHeads.contains(node.head ?? "") { merge(node, placement) }
        }
        return box
    }

    static func generalSpecs(_ board: PlotBoard) -> JSON {
        var specs: [(String, JSON)] = []
        var rev = board.revision
        if rev.isEmpty { rev = "rev?" }
        specs.append(("ProjectId", .object([("Name", .string(board.baseName)), ("GUID", .string(GerberPlotter.projectGUID(board.fileName))),
                                            ("Revision", .string(rev))])))
        let box = edgesBox(board)
        specs.append(("Size", .object([("X", mapValue(box?.width ?? 0)), ("Y", mapValue(box?.height ?? 0))])))
        specs.append(("LayerNumber", .integer(board.copperLayerCount)))
        specs.append(("BoardThickness", mapValue(board.boardThickness)))
        let stackup = BoardStackup.read(board.board).stackup
        if !stackup.finish.isEmpty { specs.append(("Finish", .string(stackup.finish))) }
        if stackup.dielectricConstraints { specs.append(("ImpedanceControlled", .bool(true))) }
        let pads = board.footprints.flatMap(\.pads)
        if pads.contains(where: { $0.property == "pad_prop_castellated" }) { specs.append(("Castellated", .bool(true))) }
        if pads.contains(where: { $0.property == "pad_prop_pressfit" }) { specs.append(("Press-fit", .bool(true))) }
        if stackup.edgePlating { specs.append(("EdgePlating", .bool(true))) }
        if stackup.edgeConnector != 0 {
            specs.append(("EdgeConnector", .bool(true)))
            specs.append(("EdgeConnectorBevelled", .bool(stackup.edgeConnector == 2)))
        }
        return .object(specs)
    }

    static func designRules(_ board: PlotBoard) -> JSON {
        let classes = board.drc.netClasses
        let defaultClearance = classes.defaultClass.clearance ?? -1
        var minClearanceOuter = defaultClearance
        for c in classes.classes.values { minClearanceOuter = min(minClearanceOuter, c.clearance ?? -1) }
        let trackToTrack = minClearanceOuter
        var minPadOuter = defaultClearance, minPadInner = defaultClearance
        let copper = board.copper
        let engine = board.drc.ruleState.engine
        /// GetCachedOwnClearance: the clearance the rules ask of an item by itself (an unplated hole's pad's, its hole's)
        func ownClearance(_ item: BoardDRC.CopperItem, _ layer: Int) -> Int {
            let type: DRCConstraintType = item.pad?.pad.attribute == .npth ? .holeClearance : .clearance
            let c = engine.evalRules(type, board.drc.ruleItem(item, copper), nil, layer: layer)
            return c.value.hasMin ? c.value.min : 0
        }
        let padItems = Dictionary(copper.items.filter { $0.kind == .pad }.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        for fp in board.footprints {
            for pad in fp.pads {
                guard let item = padItems[pad.uuid] else { continue }
                // (the clearance is the same on every layer but where a rule names layers: once for those alike)
                var seen: [Int: Int] = [:]
                for layer in pad.layerSet.sorted() {
                    let key = layer == 0 || layer == 2 || !PlotBoard.isCopper(layer) || board.enabledLayers.contains(layer) ? layer : -1
                    let c: Int
                    if let known = seen[key] { c = known } else {
                        c = ownClearance(item, layer)
                        seen[key] = c
                    }
                    if layer == 0 || layer == 2 { minPadOuter = min(minPadOuter, c) } else { minPadInner = min(minPadInner, c) }
                }
            }
        }
        var outer: [(String, JSON)] = [("Layers", .string("Outer")), ("PadToPad", mapValue(minPadOuter)), ("PadToTrack", mapValue(minPadOuter)),
                                       ("TrackToTrack", mapValue(trackToTrack))]
        var minWidthOuter = Int(Int32.max), minWidthInner = Int(Int32.max)
        for t in board.tracks where t.kind != .via {
            if t.layer == 0 || t.layer == 2 { minWidthOuter = min(minWidthOuter, t.width) } else { minWidthInner = min(minWidthInner, t.width) }
        }
        if minWidthOuter != Int(Int32.max) { outer.append(("MinLineWidth", mapValue(minWidthOuter))) }
        var zoneOuter = Int(Int32.max), zoneInner = Int(Int32.max)
        for zone in copper.zones {
            // (the board's own zones: BOARD::Zones)
            guard zone.footprint == nil, let node = zone.zoneNode, node["keepout"] == nil, node["placement"] == nil else { continue }
            let layers = board.layerSet(PlotBoard.names(node))
            guard layers.contains(where: PlotBoard.isCopper) else { continue }
            if board.refilled {
                // (kicad-cli asks this once it has filled the zones: what its rules found of a zone and a rule area
                // while the zone was being filled, when it was in none, is what they answer from then on, as KiCad
                // keeps what insideArea and the like find between an item and an area)
                let r = board.drc.ruleItem(zone, copper)
                r.zoneFilled = false
                r.zoneFills = [:]
            }
            for layer in layers.sorted() {
                let c = ownClearance(zone, layer)
                if layer == 0 || layer == 2 { zoneOuter = min(zoneOuter, c) } else { zoneInner = min(zoneInner, c) }
            }
        }
        if zoneOuter != Int(Int32.max) {
            outer.append(("TrackToRegion", mapValue(zoneOuter)))
            outer.append(("RegionToRegion", mapValue(zoneOuter)))
        }
        var rules: [JSON] = [.object(outer)]
        if board.copperLayerCount > 2 {
            var inner: [(String, JSON)] = [("Layers", .string("Inner")), ("PadToPad", mapValue(minPadInner)), ("PadToTrack", mapValue(minPadInner)),
                                           ("TrackToTrack", mapValue(trackToTrack))]
            if minWidthInner != Int(Int32.max) { inner.append(("MinLineWidth", mapValue(minWidthInner))) }
            if zoneInner != Int(Int32.max) {
                inner.append(("TrackToRegion", mapValue(zoneInner)))
                inner.append(("RegionToRegion", mapValue(zoneInner)))
            }
            rules.append(.object(inner))
        }
        return .array(rules)
    }

    static func filesAttributes(_ board: PlotBoard, _ files: [(layer: Int, name: String)]) -> JSON {
        var out: [JSON] = []
        for (layer, name) in files {
            var function = ""
            var polarity = "Positive"
            if PlotBoard.isCopper(layer) {
                let n = layer == 2 ? board.copperLayerCount : layer == 0 ? 1 : (layer - 2) / 2 + 1
                function = "Copper,L\(n)," + (layer == 2 ? "Bot" : layer == 0 ? "Top" : "Inr")
            } else if [17, 19, 21, 23].contains(layer) || layer >= 39 {
                function = "Other,User"
            } else {
                switch layer {
                case 11: function = "Glue,Bot"
                case 9: function = "Glue,Top"
                case 15: function = "SolderPaste,Bot"
                case 13: function = "SolderPaste,Top"
                case 7: function = "Legend,Bot"
                case 5: function = "Legend,Top"
                case 3: (function, polarity) = ("SolderMask,Bot", "Negative")
                case 1: (function, polarity) = ("SolderMask,Top", "Negative")
                case 25: function = "Profile"
                case 33: function = "AssemblyDrawing,Bot"
                case 35: function = "AssemblyDrawing,Top"
                default: continue
                }
            }
            out.append(.object([("Path", .string(name)), ("FileFunction", .string(function)), ("FilePolarity", .string(polarity))]))
        }
        return .array(out)
    }

    static func materialStackup(_ board: PlotBoard) -> JSON {
        let stackup = BoardStackup.read(board.board).stackup
        // BOARD_STACKUP::SynchronizeWithBoard: the layers the board has now, each as the stackup has it where it has
        // it; whether the stackup had them all and no other tells whether its thicknesses and colours are named
        var items = BoardStackup.defaultStackup(BoardStackup.BoardSettings(board.board)).items
        func same(_ a: BoardStackup.Item, _ b: BoardStackup.Item) -> Bool {
            a.kind == .dielectric ? b.kind == .dielectric && a.dielectricID == b.dielectricID : b.kind != .dielectric && a.layer == b.layer
        }
        var change = stackup.items.contains { c in !items.contains { same(c, $0) } }
        for i in items.indices {
            if let found = stackup.items.first(where: { same(items[i], $0) }) { items[i] = found } else { change = true }
        }
        let uptodate = !change
        var out: [JSON] = []
        var lastCopper = 0
        func shown(_ id: Int) -> String { board.shownNames[id] ?? board.canonicalNames[id] ?? "" }
        for item in items {
            let subCount = item.kind == .dielectric ? item.sublayers.count : 1
            for sub in 0..<subCount {
                let s = item.sublayers[sub]
                var layer: [(String, JSON)] = []
                var type = "", name = ""
                switch item.kind {
                case .copper:
                    type = "Copper"
                    lastCopper = item.layer.flatMap { BoardDRC.layerID($0) } ?? lastCopper
                    name = shown(lastCopper)
                case .silkscreen: (type, name) = ("Legend", item.typeName)
                case .solderMask: (type, name) = ("SolderMask", item.typeName)
                case .solderPaste: (type, name) = ("SolderPaste", item.typeName)
                case .dielectric:
                    type = "Dielectric"
                    name = subCount > 1 ? "dielectric layer \(item.dielectricID) - \(sub + 1)/\(subCount)" : "dielectric layer \(item.dielectricID)"
                }
                layer.append(("Type", .string(type)))
                if item.isColorEditable && uptodate && BoardStackup.isSpecified(s.color) {
                    layer.append(("Color", .string(colorName(s.color, dielectric: item.kind == .dielectric))))
                }
                if item.isThicknessEditable && uptodate { layer.append(("Thickness", mapValue(s.thickness))) }
                if item.kind == .dielectric {
                    // (whether it has a material, a dielectric constant and a loss tangent asked of its first sublayer,
                    // as KiCad asks, the values those of this one)
                    if item.hasMaterialValue(0) {
                        layer.append(("Material", .string(s.material)))
                        if stackup.dielectricConstraints {
                            if item.sublayers[0].epsilonR > 1.0 { layer.append(("DielectricConstant", .string(formatDouble(s.epsilonR)))) }
                            if item.sublayers[0].lossTangent > 0.0 { layer.append(("LossTangent", .string(formatDouble(s.lossTangent)))) }
                        }
                    }
                    var next = lastCopper == 0 ? 4 : lastCopper + 2
                    if next / 2 >= board.copperLayerCount { next = 2 }
                    let sublayer = subCount > 1 ? " (\(sub + 1)/\(subCount))" : ""
                    layer.append(("Name", .string("\(shown(lastCopper))/\(shown(next))\(sublayer)")))
                    layer.append(("Notes", .string("Type: \(name) (from \(shown(lastCopper)) to \(shown(next)))")))
                } else if item.kind == .solderMask || item.kind == .silkscreen {
                    if item.hasMaterialValue(0) {
                        layer.append(("Material", .string(item.sublayers[0].material)))
                        if stackup.dielectricConstraints {
                            if item.sublayers[0].epsilonR > 1.0 { layer.append(("DielectricConstant", .string(formatDouble(item.sublayers[0].epsilonR)))) }
                            if item.sublayers[0].lossTangent > 0.0 { layer.append(("LossTangent", .string(formatDouble(item.sublayers[0].lossTangent)))) }
                        }
                    }
                    layer.append(("Name", .string(name)))
                } else {
                    layer.append(("Name", .string(name)))
                }
                out.append(.object(layer))
            }
        }
        return .array(out)
    }

    /// UIDouble2Str: a number as KiCad writes one for people, its trailing zeroes left out
    static func formatDouble(_ v: Double) -> String {
        var s = String(format: "%.10f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
