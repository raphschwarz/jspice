// A board as KiCad's plot code sees it once read (KiCad 10.0.8): pcbnew/pcb_io/kicad_sexpr/pcb_io_kicad_sexpr_parser.cpp
// (the items in the order the parser adds them to BOARD::Drawings, Footprints, Tracks and Zones; pads', vias', tracks'
// and drawings' layers, margins and tenting), pcbnew/pad.cpp (PAD::GetSolderMaskExpansion, GetSolderPasteMargin,
// IsOnCopperLayer, MergePrimitivesAsPolygon), pcbnew/pcb_track.cpp (PCB_TRACK::GetLayerSet and GetSolderMaskExpansion,
// PCB_VIA::GetLayerSet, IsTented and GetSolderMaskExpansion), pcbnew/pcb_shape.cpp (PCB_SHAPE::GetLayerSet and
// GetSolderMaskExpansion), pcbnew/board.cpp (GetLayerName, GetEnabledLayers), common/layer_id.cpp (LayerName) and
// common/lset.cpp (LSET::UIOrder, SeqStackupForPlotting).
// Copyright (C) 1992-2018 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// A board read for plotting, drilling and placing: its items as KiCad holds them once it has read the board, in
/// KiCad's order, with what the fabrication writers ask of each. What it has that the writers do not make as KiCad's do
/// is named in `unsupported` (the files made of such a board may differ from KiCad's there).
public final class PlotBoard {
    public let board: KiCadBoard
    /// The board file's name ("name.kicad_pcb"), which KiCad's files are named and identified by
    public let fileName: String
    public var baseName: String { (fileName as NSString).deletingPathExtension }
    public internal(set) var unsupported: Set<String> = []
    /// Whether its zones were filled again for it (kicad-cli's --check-zones)
    var refilled = false

    let drc: BoardDRC
    var world: BoardWorld { drc.world }
    /// The board's copper items as the design rules see them (for the clearances the job file names)
    var copper = BoardDRC.Copper()
    let project: [String: Any]?
    let designRules: String?

    /// BOARD_DESIGN_SETTINGS, as far as the writers ask
    var maxError: Int { drc.settings.maxError }
    var solderMaskExpansion = 0
    var solderMaskMinWidth = 0
    var solderPasteMargin = 0
    var solderPasteMarginRatio = 0.0
    var tentViasFront = true
    var tentViasBack = true
    var auxOrigin = IPoint.zero
    var boardThickness = 1_600_000

    /// The board's layers by KiCad's id: the names of its file (canonical), the names KiCad shows (GetLayerName), and
    /// which are enabled
    var canonicalNames: [Int: String] = [:]
    var shownNames: [Int: String] = [:]
    var enabledLayers: Set<Int> = []
    var copperLayerCount: Int { world.copperLayers }

    var drawings: [Item] = []
    var footprints: [Footprint] = []
    var tracks: [Track] = []
    var zones: [Zone] = []
    var revision = ""

    // MARK: - Items

    enum Item {
        case shape(ShapeItem)
        case text(TextItem)
        case dimension(DimensionItem)
        /// Something KiCad does not plot (an image), or the port does not (said in `unsupported`)
        case none
    }

    struct ShapeItem {
        var drawing: BoardWorld.Drawing
        /// A curve's control points (EDA_SHAPE::GetBezierC1 and C2)
        var bezierC1 = IPoint.zero, bezierC2 = IPoint.zero
        /// An arc's middle as its file has it (EDA_SHAPE::GetArcMid, which gives back the point it was read with
        /// while the arc is as it was read); nil where KiCad swapped the arc's ends reading it
        var arcMid: IPoint?
        var layer = 0
        var layerSet: Set<Int> = []
        /// 0 a solid line (or the default), then dash, dot, dash-dot, dash-dot-dot
        var lineStyle = 0
        var solidFill = false
        var hatchedFill = false
        var hasSolderMask = false
        var solderMaskMargin: Int?
        var netName = ""
        var uuid = ""
    }

    struct TextItem {
        var text: BoardText
        var layer = 0
        var shown: [Unicode.Scalar] = []
        var knockout = false
        /// The text as the file has it (PCB_TEXT::GetText), which "${REFERENCE}" and "${VALUE}" are known by
        var raw = ""
        var isReference = false
        var isValue = false
        var isField = false
    }

    struct DimensionItem {
        var dimension: BoardDimension
        var layer = 0
        var text: TextItem?
    }

    struct Pad {
        var pad: BoardWorld.Pad
        var uuid = ""
        var number = ""
        var pinFunction = ""
        var netName = ""
        var property = ""
        var layerSet: Set<Int> = []
        var primitives: [SExpr] = []
        var solderMaskMargin: Int?
        var solderPasteMargin: Int?
        var solderPasteMarginRatio: Double?
        /// The copper layers (KiCad ids) it is flashed on (PAD::FlashLayer)
        var flashed: Set<Int> = []
        var node: SExpr

        var hasHole: Bool { pad.drill.x > 0 && pad.drill.y > 0 }
    }

    struct Footprint {
        var node: SExpr
        var reference = ""
        var value = ""
        var layer = 0
        var position = IPoint.zero
        var orientation = EDAAngle.zero
        var attributes: Set<String> = []
        var dnp: Bool { attributes.contains("dnp") }
        var privateLayers: Set<Int> = []
        var solderMaskMargin: Int?
        var solderPasteMargin: Int?
        var solderPasteMarginRatio: Double?
        var referenceText: TextItem?
        var valueText: TextItem?
        /// Its other fields that are shown, then its texts (as PlotFootprintTextItems gathers them)
        var texts: [TextItem] = []
        /// Its drawings (GraphicalItems, texts left out: PlotFootprintGraphicItems)
        var graphics: [Item] = []
        var pads: [Pad] = []
    }

    struct Track {
        enum Kind { case track, arc, via }
        var kind: Kind
        var uuid = ""
        var netName = ""
        var start = IPoint.zero, mid = IPoint.zero, end = IPoint.zero
        var width = 0
        var layer = 0
        var layerSet: Set<Int> = []
        var hasSolderMask = false
        var solderMaskMargin: Int?
        // a via's
        var drill = 0
        var viaType = Via.ViaType.through
        var topLayer = 0, bottomLayer = 2
        var tentedFront = true, tentedBack = true
        var flashed: Set<Int> = []
    }

    struct Zone {
        var netName = ""
        var layers: Set<Int> = []
        var isRuleArea = false
        var isCopper = false
        /// Its fill on each layer (GetFilledPolysList: each outline a polygon of its own), and which are islands
        var fills: [Int: [LineChain]] = [:]
        var islands: [Int: Set<Int>] = [:]
    }

    // MARK: - Reading

    /// `board` (its zones filled as they are to be plotted), of the file named `fileName`, its project's JSON in
    /// `project` and the rules of its .kicad_dru in `designRules`
    public init(board: KiCadBoard, fileName: String, project: [String: Any]? = nil, designRules: String? = nil) {
        self.board = board
        self.fileName = fileName
        self.project = project
        self.designRules = designRules
        drc = BoardDRC(board: board, project: project, designRules: designRules)
        readSetup()
        readLayers()
        copper = drc.makeCopper()
        drc.ruleState.copper = copper
        var flashed: [String: Set<Int>] = [:]
        let ids = Dictionary(uniqueKeysWithValues: world.layerIndex.compactMap { name, index in BoardDRC.layerID(name).map { (index, $0) } })
        for item in copper.items where item.kind == .pad || item.kind == .via {
            flashed[item.uuid] = Set(item.flashed.compactMap { ids[$0] })
        }
        if let rules = designRules, rules.contains("solder_mask_expansion") || rules.contains("solder_paste_abs_margin")
            || rules.contains("solder_paste_rel_margin") {
            unsupported.insert("a rule of the solder mask's or paste's margins")
        }
        for node in board.root.items {
            switch node.head ?? "" {
            case "footprint":
                footprints.append(readFootprint(node, flashed))
            case "segment", "arc", "via":
                tracks.append(readTrack(node, flashed))
            case "zone":
                zones.append(readZone(node))
            case "gr_line", "gr_rect", "gr_circle", "gr_arc", "gr_poly", "gr_curve", "gr_text", "dimension":
                drawings.append(readItem(node, footprint: nil, placement: nil))
            case "gr_text_box", "table", "barcode", "target":
                unsupported.insert("a \(node.head == "gr_text_box" ? "text box" : node.head ?? "")")
                drawings.append(.none)
            default:
                break
            }
        }
    }

    public convenience init(file: URL) throws {
        let board = try KiCadBoard.read(file)
        let pro = file.deletingPathExtension().appendingPathExtension("kicad_pro")
        let json = (try? Data(contentsOf: pro)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        self.init(board: board, fileName: file.lastPathComponent, project: json, designRules: BoardDRC.designRules(pro))
    }

    private func readSetup() {
        let setup = board.root["setup"]
        func mm(_ name: String) -> Int? { setup?[name].map { BoardWorld.iu($0, 0) } }
        solderMaskExpansion = mm("pad_to_mask_clearance") ?? 0
        solderMaskMinWidth = mm("solder_mask_min_width") ?? 0
        solderPasteMargin = mm("pad_to_paste_clearance") ?? 0
        solderPasteMarginRatio = setup?["pad_to_paste_clearance_ratio"]?.number(at: 0) ?? 0
        if let tenting = setup?["tenting"] {
            let t = BoardDRC.frontBack(tenting)
            tentViasFront = t.front ?? false
            tentViasBack = t.back ?? false
        }
        if let aux = setup?["aux_axis_origin"] { auxOrigin = BoardWorld.point(aux) }
        if let t = board.root["general"]?["thickness"] { boardThickness = BoardWorld.iu(t, 0) }
        revision = board.root["title_block"]?.value("rev") ?? ""
        if revision.contains("${") { unsupported.insert("a variable in the board's revision") }
    }

    /// LayerName: the name KiCad shows a layer by where the board gives it none of its own
    static func standardName(_ canonical: String) -> String {
        let names = ["F.SilkS": "F.Silkscreen", "B.SilkS": "B.Silkscreen", "F.Adhes": "F.Adhesive", "B.Adhes": "B.Adhesive",
                     "Dwgs.User": "User.Drawings", "Cmts.User": "User.Comments", "Eco1.User": "User.Eco1", "Eco2.User": "User.Eco2",
                     "F.CrtYd": "F.Courtyard", "B.CrtYd": "B.Courtyard"]
        return names[canonical] ?? canonical
    }

    private func readLayers() {
        for l in board.root["layers"]?.arguments ?? [] {
            guard let name = l.text(at: 0), let id = BoardDRC.layerID(name) else { continue }
            canonicalNames[id] = name
            enabledLayers.insert(id)
            // ((5 "F.SilkS" user "F.Silkscreen"): the name the user gave it)
            let user = l.items.count >= 4 && l.items[3].kind == .string ? l.items[3].text : ""
            shownNames[id] = user.isEmpty ? Self.standardName(name) : user
        }
    }

    /// The layers a list of names stands for (KiCad ids): each by name, "*.Cu" every copper layer, "*.Mask" both
    /// sides', "F&B.Cu" the outer copper
    func layerSet(_ names: [String]) -> Set<Int> {
        var out = Set<Int>()
        for name in names {
            if name == "F&B.Cu" {
                out.formUnion([0, 2])
            } else if name == "*.Cu" {
                out.formUnion((0..<32).map { $0 * 2 })
            } else if name.hasPrefix("*.") {
                for side in ["F", "B"] { if let id = BoardDRC.layerID(side + name.dropFirst(1)) { out.insert(id) } }
            } else if let id = BoardDRC.layerID(name) {
                out.insert(id)
            }
        }
        return out
    }

    static func names(_ node: SExpr) -> [String] {
        if let l = node["layers"] { return l.arguments.map(\.text) }
        if let l = node["layer"], let name = l.text(at: 0) { return [name] }
        return []
    }

    /// DEFAULT_LINE_WIDTH
    static let defaultLineWidth = BoardWorld.iuScaled(0.10)

    static func isCopper(_ layer: Int) -> Bool { layer >= 0 && layer < 64 && layer % 2 == 0 }
    static func isExternalCopper(_ layer: Int) -> Bool { layer == 0 || layer == 2 }
    /// IsFrontLayer and IsBackLayer
    static func isFront(_ layer: Int) -> Bool { [0, 1, 5, 9, 13, 31, 35].contains(layer) }
    static func isBack(_ layer: Int) -> Bool { [2, 3, 7, 11, 15, 29, 33].contains(layer) }

    /// A net's name as an item's (net ...) gives it: by name, or (in older files) by its number in the board's table
    func netName(_ node: SExpr) -> String {
        guard let n = node["net"] else { return "" }
        if n.items.count >= 3 { return n.text(at: 1) ?? "" }
        guard let first = n.items.dropFirst().first else { return "" }
        if first.kind == .string { return first.text }
        if let code = Int(first.text) { return world.netNames[code] ?? "" }
        return first.text
    }

    private func readItem(_ node: SExpr, footprint: SExpr?, placement: BoardWorld.FootprintPlacement?) -> Item {
        let head = node.head ?? ""
        let names = Self.names(node)
        let layer = names.first.flatMap { BoardDRC.layerID($0) } ?? 0
        switch head.dropFirst(3) {
        case "text":
            if let t = readText(node, footprint: footprint) { return .text(t) }
            return .none
        case "ension":
            guard var d = BoardDimension(node) else {
                unsupported.insert("a dimension the port does not read")
                return .none
            }
            if footprint != nil {
                unsupported.insert("a footprint's dimension")
                return .none
            }
            d.update()
            var item = DimensionItem(dimension: d, layer: layer)
            if let t = node["gr_text"] { item.text = readText(t, footprint: nil) }
            return .dimension(item)
        case "line", "rect", "circle", "arc", "poly", "curve":
            guard var d = world.readDrawing(node, placement: placement) else {
                unsupported.insert("a rectangle with round corners turned off square")
                return .none
            }
            var s = ShapeItem(drawing: d)
            if d.kind == .bezier {
                var pts = (node["pts"]?.arguments ?? []).filter { $0.head == "xy" }.map { BoardWorld.point($0) }
                guard pts.count == 4 else { return .none }
                if let placement { pts = pts.map { placement.apply($0) } }
                d.start = pts[0]
                d.end = pts[3]
                s.bezierC1 = pts[1]
                s.bezierC2 = pts[2]
                s.drawing = d
            }
            if d.kind == .arc {
                let apply = { (p: IPoint) in placement?.apply(p) ?? p }
                if apply(BoardWorld.point(node["start"])) == d.start { s.arcMid = apply(BoardWorld.point(node["mid"])) }
            }
            s.layer = layer
            s.layerSet = [layer]
            s.uuid = node.value("uuid") ?? ""
            // (a copper drawing with solder mask over it is written with its layers, the mask's among them)
            let set = layerSet(names)
            if Self.isCopper(layer), set.contains(1) || set.contains(3) {
                s.hasSolderMask = true
                if layer == 0 { s.layerSet.insert(1) }
                if layer == 2 { s.layerSet.insert(3) }
            }
            s.solderMaskMargin = node["solder_mask_margin"].map { BoardWorld.iu($0, 0) }
            switch node["stroke"]?.value("type") ?? "" {
            case "dash": s.lineStyle = 1
            case "dot": s.lineStyle = 2
            case "dash_dot": s.lineStyle = 3
            case "dash_dot_dot": s.lineStyle = 4
            default: s.lineStyle = 0
            }
            let fill = node["fill"]
            let fillValue = fill?.text(at: 0) ?? fill?["type"]?.text(at: 0) ?? ""
            s.solidFill = fillValue == "yes" || fillValue == "solid"
            s.hatchedFill = ["hatch", "reverse_hatch", "cross_hatch"].contains(fillValue)
            if s.hatchedFill { unsupported.insert("a hatched drawing") }
            if fill == nil {
                // (older files have no fill: a rectangle or circle of no width is filled, and a polygon off the edge)
                let isPoly = (node.head ?? "").hasSuffix("poly")
                if d.width == 0 && (node.head?.hasSuffix("rect") == true || d.kind == .circle) {
                    s.solidFill = true
                } else if isPoly && layer != 25 {
                    s.solidFill = true
                }
            }
            // (only a filled drawing may have a line of no width)
            if d.width <= 0 && !s.solidFill && !s.hatchedFill { s.drawing.width = PlotBoard.defaultLineWidth }
            if footprint == nil { s.netName = netName(node) }
            return .shape(s)
        default:
            return .none
        }
    }

    private func readText(_ node: SExpr, footprint: SExpr?) -> TextItem? {
        do {
            let t = try BoardText(node, footprint: footprint)
            var item = TextItem(text: t)
            item.layer = BoardDRC.layerID(t.layer) ?? 0
            item.shown = Array(try t.shownText().unicodeScalars)
            item.raw = t.text
            if case .field(let name) = t.kind {
                item.isField = true
                item.isReference = name == "Reference"
                item.isValue = name == "Value"
            }
            return item
        } catch let e as BoardText.Unsupported {
            // (what is no text of the board's, and a field KiCad keeps none of, are not plotted either)
            if e.reason.hasPrefix("property ") || e.reason.hasSuffix("not a text") { return nil }
            if e.reason == "a knockout text" || e.reason.hasPrefix("a text in font") || e.reason.hasPrefix("variable")
                || e.reason.hasPrefix("an ") || e.reason.hasPrefix("a field with no size") {
                // (a hidden field is not plotted whatever it holds)
                if node.head == "property", node.flag("hide") || node["hide"]?.text(at: 0) == "yes"
                    || node["effects"]?.flag("hide") == true || node["effects"]?["hide"]?.text(at: 0) == "yes" { return nil }
                unsupported.insert(e.reason)
            }
            return nil
        } catch {
            return nil
        }
    }

    private func readFootprint(_ node: SExpr, _ flashed: [String: Set<Int>]) -> Footprint {
        let placement = BoardWorld.FootprintPlacement(node)
        var fp = Footprint(node: node)
        fp.position = placement.position
        fp.orientation = placement.orientation
        fp.layer = node.value("layer").flatMap { BoardDRC.layerID($0) } ?? 0
        fp.attributes = Set((node["attr"]?.arguments ?? []).map(\.text))
        if node.flag("dnp") || node["dnp"]?.text(at: 0) == "yes" { fp.attributes.insert("dnp") }
        fp.privateLayers = layerSet((node["private_layers"]?.arguments ?? []).map(\.text))
        fp.solderMaskMargin = node["solder_mask_margin"].map { BoardWorld.iu($0, 0) }
        fp.solderPasteMargin = node["solder_paste_margin"].map { BoardWorld.iu($0, 0) }
        fp.solderPasteMarginRatio = (node["solder_paste_margin_ratio"] ?? node["solder_paste_ratio"])?.number(at: 0)
        let texts = BoardText.FootprintTexts(node)
        fp.reference = texts.field("Reference") ?? ""
        fp.value = texts.field("Value") ?? ""
        var fields: [TextItem] = []
        var userTexts: [TextItem] = []
        for item in node.items {
            switch item.head ?? "" {
            case "property":
                guard let t = readText(item, footprint: node) else { continue }
                if t.isReference { fp.referenceText = t } else if t.isValue { fp.valueText = t } else if t.text.visible { fields.append(t) }
            case "fp_text":
                guard let t = readText(item, footprint: node) else { continue }
                if t.isReference { fp.referenceText = t } else if t.isValue { fp.valueText = t } else { userTexts.append(t) }
            case "fp_line", "fp_rect", "fp_circle", "fp_arc", "fp_poly", "fp_curve":
                fp.graphics.append(readItem(item, footprint: node, placement: placement))
            case "fp_text_box", "table", "barcode", "dimension":
                unsupported.insert("a footprint's text box, table, barcode or dimension")
            case "pad":
                fp.pads.append(readPad(item, node, placement, flashed))
            default:
                break
            }
        }
        fp.texts = fields + userTexts
        return fp
    }

    private func readPad(_ node: SExpr, _ fp: SExpr, _ placement: BoardWorld.FootprintPlacement, _ flashed: [String: Set<Int>]) -> Pad {
        let p = world.readPad(node, placement)
        var pad = Pad(pad: p, node: node)
        pad.uuid = node.value("uuid") ?? ""
        pad.number = node.text(at: 0) ?? ""
        pad.pinFunction = node.value("pinfunction") ?? ""
        pad.netName = netName(node)
        pad.property = node.value("property") ?? ""
        pad.layerSet = layerSet(p.layers)
        pad.primitives = (node["primitives"]?.arguments ?? []).filter { $0.head != "gr_bbox" && $0.head != "gr_vector" }
        pad.solderMaskMargin = node["solder_mask_margin"].map { BoardWorld.iu($0, 0) }
        pad.solderPasteMargin = node["solder_paste_margin"].map { BoardWorld.iu($0, 0) }
        pad.solderPasteMarginRatio = node["solder_paste_margin_ratio"]?.number(at: 0)
        if node["padstack"] != nil { unsupported.insert("a pad's padstack") }
        noteMachining(node)
        if let f = flashed[pad.uuid], !pad.uuid.isEmpty {
            pad.flashed = f
        } else {
            let lmsk = world.copper(p.layers)
            let names = Dictionary(uniqueKeysWithValues: world.layerIndex.map { ($0.value, $0.key) })
            pad.flashed = Set(lmsk.filter { world.flash(p, lmsk, $0) }.compactMap { names[$0].flatMap { BoardDRC.layerID($0) } })
        }
        return pad
    }

    /// A hole drilled out again from one side, or countersunk or counterbored: what the drill files say of these
    /// (their backdrill files and comments) is not written
    private func noteMachining(_ node: SExpr) {
        node.walk { n in
            if ["backdrill", "tertiary_drill", "front_post_machining", "back_post_machining"].contains(n.head ?? "") {
                unsupported.insert("a backdrill or a hole's post-machining")
            }
        }
    }

    private func readTrack(_ node: SExpr, _ flashed: [String: Set<Int>]) -> Track {
        var t = Track(kind: node.head == "via" ? .via : node.head == "arc" ? .arc : .track)
        t.uuid = node.value("uuid") ?? ""
        t.netName = netName(node)
        if t.kind == .via {
            t.start = BoardWorld.point(node["at"])
            t.end = t.start
            t.width = node["size"].map { BoardWorld.iu($0, 0) } ?? 0
            t.drill = node["drill"].map { BoardWorld.iu($0, 0) } ?? 0
            for arg in node.arguments where arg.kind == .symbol {
                switch arg.text {
                case "blind": t.viaType = .blind
                case "buried": t.viaType = .buried
                case "micro": t.viaType = .microVia
                default: break
                }
            }
            let ls = (node["layers"]?.arguments.map(\.text) ?? ["F.Cu", "B.Cu"]).compactMap { BoardDRC.layerID($0) }
            // (top to bottom, as KiCad's layers go: F.Cu, the inner ones, B.Cu)
            func depth(_ id: Int) -> Int { id == 0 ? 0 : id == 2 ? Int.max : id }
            t.topLayer = ls.min { depth($0) < depth($1) } ?? 0
            t.bottomLayer = ls.max { depth($0) < depth($1) } ?? 2
            if t.viaType == .through { (t.topLayer, t.bottomLayer) = (0, 2) }
            let stack = copperStack
            if let a = stack.firstIndex(of: t.topLayer), let b = stack.firstIndex(of: t.bottomLayer), a <= b {
                t.layerSet = Set(stack[a...b])
            }
            let tent = BoardDRC.frontBack(node["tenting"])
            t.tentedFront = tent.front ?? tentViasFront
            t.tentedBack = tent.back ?? tentViasBack
            if !t.tentedFront && t.layerSet.contains(0) { t.layerSet.insert(1) }
            if !t.tentedBack && t.layerSet.contains(2) { t.layerSet.insert(3) }
            if node["padstack"] != nil { unsupported.insert("a via's padstack") }
            noteMachining(node)
            // (by its id, where it has one of its own)
            t.flashed = (t.uuid.isEmpty ? nil : flashed[t.uuid]) ?? t.layerSet.filter(Self.isCopper)
        } else {
            t.start = BoardWorld.point(node["start"])
            t.mid = BoardWorld.point(node["mid"])
            t.end = BoardWorld.point(node["end"])
            t.width = node["width"].map { BoardWorld.iu($0, 0) } ?? 0
            let names = Self.names(node)
            t.layer = names.first.flatMap { BoardDRC.layerID($0) } ?? 0
            t.layerSet = [t.layer]
            let set = layerSet(names)
            if set.contains(1) || set.contains(3) {
                t.hasSolderMask = true
                if t.layer == 0 { t.layerSet.insert(1) } else if t.layer == 2 { t.layerSet.insert(3) }
            }
            t.solderMaskMargin = node["solder_mask_margin"].map { BoardWorld.iu($0, 0) }
        }
        return t
    }

    /// The board's copper layers top to bottom (LSET::CuStack)
    var copperStack: [Int] {
        let inner = enabledLayers.filter { Self.isCopper($0) && $0 > 2 }.sorted()
        return [0] + inner + [2]
    }

    private func readZone(_ node: SExpr) -> Zone {
        var z = Zone()
        z.netName = netName(node)
        z.layers = layerSet(Self.names(node))
        z.isRuleArea = node["keepout"] != nil || node["placement"] != nil
        z.isCopper = z.layers.contains(where: Self.isCopper)
        var count: [Int: Int] = [:]
        for fill in node.all("filled_polygon") {
            guard let layer = fill.value("layer").flatMap({ BoardDRC.layerID($0) }) else { continue }
            let pts = (fill["pts"]?.arguments ?? []).filter { $0.head == "xy" }.map { BoardWorld.point($0) }
            if (fill["pts"]?.arguments ?? []).contains(where: { $0.head == "arc" }) { unsupported.insert("a fill with arcs") }
            let index = count[layer, default: 0]
            count[layer] = index + 1
            z.fills[layer, default: []].append(LineChain(pts, closed: true))
            if fill.flag("island") || fill["island"] != nil { z.islands[layer, default: []].insert(index) }
        }
        return z
    }

    // MARK: - What the pads and tracks ask of the board

    /// PAD::GetSolderMaskExpansion
    func solderMaskExpansion(_ pad: Pad, _ fp: Footprint, layer: Int) -> Int {
        guard pad.layerSet.contains(where: Self.isCopper) else { return 0 }
        guard Self.isFront(layer) || Self.isBack(layer) else { return 0 }
        var margin = pad.solderMaskMargin ?? fp.solderMaskMargin ?? solderMaskExpansion
        if margin < 0 {
            let minsize = -min(pad.pad.size.x, pad.pad.size.y) / 2
            if margin < minsize { margin = minsize }
        }
        return margin
    }

    /// PAD::GetSolderPasteMargin
    func solderPasteMargin(_ pad: Pad, _ fp: Footprint, layer: Int) -> IPoint {
        guard pad.layerSet.contains(where: Self.isCopper) else { return .zero }
        guard Self.isFront(layer) || Self.isBack(layer) else { return .zero }
        let margin = pad.solderPasteMargin ?? fp.solderPasteMargin ?? solderPasteMargin
        let ratio = pad.solderPasteMarginRatio ?? fp.solderPasteMarginRatio ?? solderPasteMarginRatio
        let size = pad.pad.size
        var m = IPoint(margin + KiMath.round(Double(size.x) * ratio), margin + KiMath.round(Double(size.y) * ratio))
        if pad.pad.kind != .custom {
            if m.x < -size.x / 2 { m.x = -size.x / 2 }
            if m.y < -size.y / 2 { m.y = -size.y / 2 }
        }
        return m
    }

    /// PAD::IsOnCopperLayer: not an unplated hole with no copper round it
    func isOnCopperLayer(_ pad: Pad) -> Bool {
        let p = pad.pad
        if p.attribute == .npth {
            switch p.kind {
            case .circle: if p.offset == .zero && p.size.x <= p.drill.x { return false }
            case .oval: if p.offset == .zero && p.size.x <= p.drill.x && p.size.y <= p.drill.y { return false }
            default: break
            }
        }
        return pad.layerSet.contains(where: Self.isCopper)
    }

    /// PCB_TRACK::GetSolderMaskExpansion and PCB_VIA's
    func solderMaskExpansion(_ t: Track) -> Int {
        if t.kind == .via { return solderMaskExpansion }
        var margin = t.solderMaskMargin ?? solderMaskExpansion
        if margin < 0 { margin = max(margin, -t.width / 2) }
        return margin
    }

    /// PCB_SHAPE::GetSolderMaskExpansion
    func solderMaskExpansion(_ s: ShapeItem) -> Int {
        var margin = s.solderMaskMargin ?? solderMaskExpansion
        if margin < 0 && !s.solidFill { margin = max(margin, -s.drawing.width / 2) }
        return margin
    }

    /// PAD::MergePrimitivesAsPolygon: a custom pad's anchor and pieces as one polygon, about the pad's own origin
    func mergedPrimitives(anchorRect: Bool, size: IPoint, pieces: PolySet, errorLocation: ErrorLocation) -> PolySet {
        var merged = PolySet()
        if anchorRect {
            // (SHAPE_RECT::Outline: its corners appended, one the same as the one before left out, and a last one the
            // same as the first: a rectangle of no width or height is a line)
            var pts: [IPoint] = []
            for p in [IPoint(-size.x / 2, -size.y / 2), IPoint(-size.x / 2 + size.x, -size.y / 2),
                      IPoint(-size.x / 2 + size.x, -size.y / 2 + size.y), IPoint(-size.x / 2, -size.y / 2 + size.y)] where pts.last != p {
                pts.append(p)
            }
            if pts.count > 1 && pts.first == pts.last { pts.removeLast() }
            merged.addOutline(LineChain(pts, closed: true))
        } else {
            merged.append(PolySet([[PadPolygon.circle(center: .zero, radius: size.x / 2, maxError: maxError, errorLocation: errorLocation)]]))
        }
        var all = pieces
        all.simplify()
        if !all.polygons.isEmpty {
            merged.booleanAdd(all)
            merged.fracture()
        }
        return merged
    }

    /// A custom pad's pieces as polygons (each primitive's TransformShapeToPolygon); nil where the port cannot make one
    func primitivePieces(_ pad: Pad, errorLocation: ErrorLocation) -> PolySet? {
        var pieces = PolySet()
        for prim in pad.primitives {
            guard let piece = BoardWorld.primitivePolygon(prim, maxError: maxError, errorLocation: errorLocation) else { return nil }
            pieces.append(piece)
        }
        return pieces
    }
}
