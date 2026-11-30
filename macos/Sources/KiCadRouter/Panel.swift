// Panels: several copies of a board (or of two boards) on one piece, with rails, break-away tabs or V-cuts, fiducials
// and tooling holes. Each copy is the board appended into the panel as KiCad's File ▸ Append Board appends one
// (KiCad 10.0.8: pcbnew/tools/pcb_control.cpp, PCB_CONTROL::AppendBoard and placeBoardItems; pcbnew/pcb_io/kicad_sexpr/
// pcb_io_kicad_sexpr.cpp, PCB_IO_KICAD_SEXPR::LoadBoard and DoLoad with a board to append to; pcbnew/pcb_io/
// kicad_sexpr/pcb_io_kicad_sexpr_parser.cpp, the parser's m_appendToExisting: CurStrToKIID, a new id for every one
// read, the groups' members by m_resetKIIDMap, the nets found by name, BOARD::FindNet, the destination's stackup,
// title block, page and properties kept) and then moved and turned as KiCad's Move and Rotate move and turn its items
// (BoardItems.swift). KiCad has no panelizer: the panel's own geometry (PanelOutline.swift) is JSpice's.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// What a panel is to be: how many copies, how they are held together and what goes on its rails. Lengths in mm.
public struct PanelDescription: Equatable, Sendable {
    /// Where the panel has rails: none, above and below the boards, left and right of them, or all round (a frame)
    public enum Rails: String, Sendable, CaseIterable { case none, topBottom, leftRight, frame }
    /// How the boards come apart: tabs with a row of small holes (mouse bites) across slots routed between the
    /// boards, or V-shaped scores right across the panel
    public enum Separation: String, Sendable, CaseIterable { case mouseBites, vCuts }
    /// Which copies: none, those of every second row, of every second column, or every second one of each row and
    /// column
    public enum Pattern: String, Sendable, CaseIterable {
        case none, rows, columns, checkerboard

        func holds(row: Int, column: Int) -> Bool {
            switch self {
            case .none: return false
            case .rows: return row % 2 == 1
            case .columns: return column % 2 == 1
            case .checkerboard: return (row + column) % 2 == 1
            }
        }
    }

    public var rows = 2
    public var columns = 2
    /// The gap between the boards, and between the boards and the rails (0 for V-cuts)
    public var spacing = 2.0
    /// The copies turned half round
    public var rotated = Pattern.none
    /// The copies that are the second board, where there is one
    public var mixed = Pattern.none
    public var rails = Rails.topBottom
    public var railWidth = 5.0
    public var separation = Separation.mouseBites
    /// A tab's width along the board's edge
    public var tabWidth = 5.0
    /// Tabs on each edge of a board that has a neighbour or a rail: this many, or, if 0, as many as keep them
    /// `tabSpacing` apart at most
    public var tabCount = 2
    public var tabSpacing = 0.0
    /// The mouse bites: the holes' diameter, how near each other they come (centre to centre), and how far into the
    /// board from its edge their centres are set back
    public var biteDiameter = 0.5
    public var bitePitch = 1.0
    public var biteSetback = 0.0
    /// The layer the V-cuts are drawn on, and the note at each
    public var vCutLayer = "Cmts.User"
    public var vCutText = "V-CUT"
    /// Three fiducials on the rails: a bare copper dot of `fiducialCopper` in a solder mask opening of `fiducialMask`
    public var fiducials = true
    public var fiducialCopper = 1.0
    public var fiducialMask = 2.0
    /// Unplated holes of this diameter in the rails' corners (0 for none)
    public var toolingHoleDiameter = 0.0
    /// The radius of the panel's corners, where a rail has them
    public var cornerRadius = 0.0
    /// What follows each footprint's reference in a copy: "{n}" is the copy's number (from 1), "{r}" its row and
    /// "{c}" its column; empty to keep the references as they are
    public var referenceSuffix = ""

    public init() {}

    static let lengths: [(String, WritableKeyPath<PanelDescription, Double>)] = [
        ("spacing", \.spacing), ("rail_width", \.railWidth), ("tab_width", \.tabWidth), ("tab_spacing", \.tabSpacing),
        ("bite_diameter", \.biteDiameter), ("bite_pitch", \.bitePitch), ("bite_setback", \.biteSetback),
        ("fiducial_copper", \.fiducialCopper), ("fiducial_mask", \.fiducialMask),
        ("tooling_hole_diameter", \.toolingHoleDiameter), ("corner_radius", \.cornerRadius),
    ]

    /// A description from named values (the MCP tool's arguments, a file's JSON): what is not named is as `init()`
    /// has it
    public init(values: [String: Any]) throws {
        func number(_ key: String) throws -> Double? {
            guard let v = values[key] else { return nil }
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String, let n = Double(s) { return n }
            throw PanelError.description("\(key) should be a number")
        }
        func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) throws -> T? where T.RawValue == String {
            guard let v = values[key] else { return nil }
            let wanted = (v as? String ?? "").lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " }
            guard let found = T.allCases.first(where: { $0.rawValue.lowercased() == wanted }) else {
                throw PanelError.description("\(key) should be one of \(T.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return found
        }
        if let n = try number("rows") { rows = Int(n) }
        if let n = try number("columns") { columns = Int(n) }
        if let n = try number("tab_count") { tabCount = Int(n) }
        for (key, path) in Self.lengths { if let n = try number(key) { self[keyPath: path] = n } }
        if let c = try choice("rotated", Pattern.self) { rotated = c }
        if let c = try choice("mixed", Pattern.self) { mixed = c }
        if let c = try choice("rails", Rails.self) { rails = c }
        if let c = try choice("separation", Separation.self) { separation = c }
        if let s = values["v_cut_layer"] as? String { vCutLayer = s }
        if let s = values["v_cut_text"] as? String { vCutText = s }
        if let b = values["fiducials"] as? Bool { fiducials = b }
        if let s = values["reference_suffix"] as? String { referenceSuffix = s }
        // (V-cuts with no spacing named: none)
        if separation == .vCuts && values["spacing"] == nil { spacing = 0 }
    }

    /// The description's named values (`init(values:)`'s)
    public var values: [String: Any] {
        var out: [String: Any] = ["rows": rows, "columns": columns, "tab_count": tabCount, "rotated": rotated.rawValue,
                                  "mixed": mixed.rawValue, "rails": rails.rawValue, "separation": separation.rawValue,
                                  "v_cut_layer": vCutLayer, "v_cut_text": vCutText, "fiducials": fiducials,
                                  "reference_suffix": referenceSuffix]
        for (key, path) in Self.lengths { out[key] = self[keyPath: path] }
        return out
    }
}

/// Why a panel could not be made
public enum PanelError: Error, CustomStringConvertible, Equatable {
    case description(String)
    case noOutline(String)
    case unsupported(String)
    case noTabs(String)
    case invalidOutline(String)

    public var description: String {
        switch self {
        case .description(let s), .noOutline(let s), .unsupported(let s), .noTabs(let s), .invalidOutline(let s): return s
        }
    }
}

/// A panel made
public struct PanelResult {
    /// One copy of a board on the panel
    public struct Copy: Sendable {
        public var row: Int, column: Int
        /// Which board it is a copy of (0, or 1 for the second)
        public var source: Int
        /// How KiCad's Rotate and then Move take the board's items to it: degrees counter-clockwise about `center`,
        /// then by `offset` (nm)
        public var rotation: Double
        public var center: IPoint
        public var offset: IPoint
        /// The box round its edges on the panel (nm)
        public var box: IBox
        /// Its items' ids by the board's
        public var ids: [String: String]
        /// How many tabs hold it
        public var tabs = 0
    }

    public var board: KiCadBoard
    public var copies: [Copy]
    /// The box round the panel's edges (nm)
    public var box: IBox
    /// The ids of what the panel has that the copies do not: its outline's drawings (the rails', the tabs', the mouse
    /// bites' and what is left of the copies' own edges where tabs or V-cuts met them), the V-cuts' lines and notes,
    /// the fiducials and the tooling holes
    public var outline: Set<String> = []
    public var marks: Set<String> = []
    public var fiducials: [String] = []
    public var toolingHoles: [String] = []
    /// The ids of the copies' own edge drawings the outline took in (cut by a tab, joined to a neighbour's): no
    /// longer on the panel as they were
    public var consumed: Set<String> = []
    public var tabs = 0
    public var bites = 0
    public var vCuts = 0
    /// The panel's substrate, as its description makes it (mm²): the copies' own areas are not in it, only what the
    /// panel adds (rails and tabs) and takes away (the mouse bites)
    public var addedArea = 0.0
    /// What was not done as asked (a tab that had no straight edge to go on)
    public var notes: [String] = []
    /// Where the V-cuts go: each a line across the panel (or down it) at a place (nm)
    var vCutLines: [(horizontal: Bool, at: Int)] = []

    /// The panel's outline as KiCad makes polygons of a board's (each outline, then its holes; nm), and the V-cuts'
    /// lines: for a picture of it
    public func outlinePolygons() -> (polygons: [[[IPoint]]], vCuts: [(IPoint, IPoint)]) {
        let polygons = BoardDRC(board: board.copy()).boardOutline().polygons.map { $0.map(\.points) }
        let cuts = vCutLines.map { c in
            c.horizontal ? (IPoint(box.minX, c.at), IPoint(box.maxX, c.at)) : (IPoint(c.at, box.minY), IPoint(c.at, box.maxY))
        }
        return (polygons, cuts)
    }
}

public enum Panel {
    static func nm(_ mm: Double) -> Int { KiMath.round(mm * 1e6) }
    static func mm(_ nm: Int) -> Double { Double(nm) / 1e6 }

    /// A board to make copies of: its items, and the box round its edges
    struct Source {
        let board: KiCadBoard
        let items: [SExpr]
        let box: IBox
        /// The width its edges are drawn with (mm)
        let edgeWidth: Double
    }

    /// The box round an outline's drawing, on its line's middle
    static func box(_ s: OutlineShape) -> IBox? {
        switch s.kind {
        case .segment, .rect:
            return IBox(s.start, s.end)
        case .circle:
            return IBox(IPoint(s.start.x - s.radius, s.start.y - s.radius), IPoint(s.start.x + s.radius, s.start.y + s.radius))
        case .arc:
            return ShapeArc(start: s.start, mid: s.mid, end: s.end).bbox()
        case .poly:
            return IBox(points: s.points)
        case .bezier:
            return IBox(points: Outlines.bezierPoints(s.start, s.control1, s.control2, s.end, maxError: 1000))
        }
    }

    static func source(_ board: KiCadBoard, _ name: String) throws -> Source {
        let drc = BoardDRC(board: board.copy())
        let cuts = drc.edgeCuts()
        // (its own outline one KiCad takes: closed, not crossing itself; what its footprints draw on Edge.Cuts aside,
        // which the panel has as the board has it)
        let own = cuts.filter { $0.footprint == nil }
        var errors: [BoardDRC.OutlineError] = []
        guard !own.isEmpty, drc.testBoardOutlinesGraphicItems(own, &errors), drc.buildBoardPolygonOutlines(own, &errors), errors.isEmpty else {
            throw PanelError.noOutline("\(name)'s own outline on Edge.Cuts is not one KiCad takes: \(errors.first?.message ?? "it has none")")
        }
        var box: IBox?
        for cut in cuts {
            guard let b = Self.box(cut.shape) else { continue }
            if box == nil { box = b } else { box!.merge(b) }
        }
        guard var box, box.width > 0, box.height > 0 else { throw PanelError.noOutline("\(name) has no outline on Edge.Cuts") }
        // (an arc's box is its circle's, of a centre and radius worked out from its three points: a rounded corner's
        // a few tens of nanometres past the straight edges it meets; the box is the edges' where they are that near)
        var across: [Int] = [], down: [Int] = []
        for cut in cuts {
            let s = cut.shape
            var sides: [(IPoint, IPoint)] = []
            switch s.kind {
            case .segment: sides = [(s.start, s.end)]
            case .rect: sides = [(s.start, IPoint(s.end.x, s.start.y)), (s.start, IPoint(s.start.x, s.end.y)), (s.end, IPoint(s.end.x, s.start.y)), (s.end, IPoint(s.start.x, s.end.y))]
            case .poly: sides = s.points.indices.map { (s.points[$0], s.points[($0 + 1) % s.points.count]) }
            default: break
            }
            for (a, b) in sides where a != b {
                if a.y == b.y { across.append(a.y) }
                if a.x == b.x { down.append(a.x) }
            }
        }
        let near = 1000
        func snap(_ v: Int, _ lines: [Int]) -> Int { lines.filter { abs($0 - v) <= near }.min { abs($0 - v) < abs($1 - v) } ?? v }
        box = IBox(minX: snap(box.minX, down), minY: snap(box.minY, across), maxX: snap(box.maxX, down), maxY: snap(box.maxY, across))
        let items = board.root.items.filter { BoardItems.heads.contains($0.head ?? "") }
        if let table = items.first(where: { $0.head == "table" }) {
            throw PanelError.unsupported("\(name) has a table (\(table.value("uuid") ?? "")), which panels do not copy yet")
        }
        let edge = board.root.items.first { KiCadDrawing.heads.contains($0.head ?? "") && $0.value("layer") == "Edge.Cuts" }
        let width = edge?["stroke"]?["width"]?.number(at: 0) ?? 0.1
        return Source(board: board, items: items, box: box, edgeWidth: width > 0 ? width : 0.1)
    }

    /// What KiCad's Rotate the port does not turn (BoardItems.rotate), which a copy turned half round cannot have
    static func unturnable(_ source: Source) -> String? {
        let kinds: Set<String> = ["gr_text_box", "dimension", "table", "image", "barcode", "fp_text_box"]
        for item in source.items {
            if kinds.contains(item.head ?? "") { return item.head }
            if item.head == "footprint", let child = item.items.first(where: { kinds.contains($0.head ?? "") }) { return child.head }
        }
        return nil
    }

    /// A footprint's groups in the order KiCad's writer puts them (PCB_IO_KICAD_SEXPR::format of a footprint, a set
    /// of them by PCB_GROUP::ptr_cmp, BOARD_ITEM's): by their layers (PCB_GROUP::GetLayerSet, its members' together,
    /// as LSET::Seq lists them), then by their ids, which a copy's new ids can put in another order (`tie`: what
    /// orders two on the same layers instead of their ids)
    static func sortGroups(_ footprint: SExpr, tie: ((SExpr) -> String)? = nil) {
        let slots = footprint.items.indices.filter { footprint.items[$0].head == "group" }
        guard slots.count > 1 else { return }
        var byID: [String: SExpr] = [:]
        for child in footprint.items { if let uuid = child.value("uuid") { byID[uuid] = child } }
        func layers(_ node: SExpr, _ depth: Int = 0) -> KiLayerSet {
            guard node.head == "group" else { return BoardDRC.kiLayerSet(node) }
            var set = KiLayerSet()
            guard depth < 16 else { return set }
            for id in BoardItems.members(node) { if let m = byID[id] { set = set.union(layers(m, depth + 1)) } }
            return set
        }
        let keyed = slots.map { (node: footprint.items[$0], seq: layers(footprint.items[$0]).layers,
                                 uuid: tie?(footprint.items[$0]) ?? footprint.items[$0].value("uuid") ?? "") }
        let sorted = keyed.sorted { a, b in
            if a.seq != b.seq { return a.seq.lexicographicallyPrecedes(b.seq) }
            return a.uuid < b.uuid
        }
        for (slot, entry) in zip(slots, sorted) { footprint.items[slot] = entry.node }
    }

    /// A footprint's pads in the order KiCad writes them where nothing but their ids tells two apart
    /// (FOOTPRINT::cmp_pads: by number, place in the footprint, size and shape, layers, then id): a run of such pads,
    /// in KiCad's order by their old ids, put in order by the copy's new ids (`tie`: what orders them instead)
    static func sortPads(_ footprint: SExpr, tie: ((SExpr) -> String)? = nil) {
        let slots = footprint.items.indices.filter { footprint.items[$0].head == "pad" }
        guard slots.count > 1 else { return }
        func key(_ pad: SExpr) -> String {
            let at = pad["at"]
            return [pad.text(at: 0) ?? "", pad.text(at: 2) ?? "", "\(at?.number(at: 0) ?? 0) \(at?.number(at: 1) ?? 0)",
                    pad["size"]?.compact ?? "", pad["layers"]?.compact ?? "", pad["padstack"]?.compact ?? ""].joined(separator: "|")
        }
        var i = 0
        while i < slots.count {
            let k = key(footprint.items[slots[i]])
            var j = i + 1
            while j < slots.count && key(footprint.items[slots[j]]) == k { j += 1 }
            if j - i > 1 {
                let run = Array(slots[i..<j])
                let sorted = run.map { footprint.items[$0] }.sorted { (tie?($0) ?? $0.value("uuid") ?? "") < (tie?($1) ?? $1.value("uuid") ?? "") }
                for (slot, node) in zip(run, sorted) { footprint.items[slot] = node }
            }
            i = j
        }
    }

    /// The board's items appended as KiCad appends a board's (each a copy with ids of its own, the groups' members by
    /// their new ids, the nets by their names as `panel` writes them; a footprint's link to its symbol kept, as
    /// placeBoardItems keeps it for items of the board itself, which an appended board's are), and their ids by the
    /// board's
    static func append(_ source: Source, to panel: KiCadBoard) -> (items: [SExpr], ids: [String: String]) {
        var ids: [String: String] = [:]
        let items = source.items.map { $0.copy() }
        for item in items {
            // (an id written twice in one item is the item's one id: a dimension's, written again in its text, which
            // KiCad reads into the dimension itself; KiCad writes the one id it gives it twice again)
            var mine: [String: String] = [:]
            item.walk { n in
                guard n.head == "uuid", let old = n.text(at: 0) else { return }
                let new = mine[old] ?? KiCadBoard.newUUID()
                mine[old] = new
                if ids[old] == nil { ids[old] = new }
                n.items[1] = SExpr(string: new)
            }
        }
        // (a footprint's own groups too: the parser's resolveGroups looks every group's members up, a footprint's
        // among them, by the ids m_resetKIIDMap gave them)
        for item in items {
            item.walk { n in if n.head == "group" || n.head == "generated" { BoardItems.remapMembers(n, ids) } }
            if item.head == "footprint" {
                sortGroups(item)
                sortPads(item)
            }
        }
        let renumber = source.board !== panel && (source.board.numbersNets || panel.numbersNets)
        for item in items {
            guard renumber else { continue }
            // (a board that numbers its nets, KiCad 9's, and one that names them: each net by its name)
            var lists: [(SExpr, Bool)] = item["net"].map { [($0, false)] } ?? []
            for child in item.items {
                if child.head == "pad", let l = child["net"] { lists.append((l, true)) }
                if child.head == "zone", let l = child["net"] { lists.append((l, false)) }
            }
            for (list, pad) in lists {
                list.items = panel.netList(source.board.netName(list) ?? "", pad: pad).items
            }
        }
        return (items, ids)
    }

    /// The items turned about `center` and then moved, as KiCad's Rotate and Move do each
    static func transform(_ items: [SExpr], rotation: Double, about center: IPoint, offset: IPoint, in board: KiCadBoard) {
        if rotation != 0 {
            let angle = EDAAngle(degrees: rotation)
            for item in items {
                switch item.head ?? "" {
                case "group":
                    continue
                case "generated":
                    // (PCB_TUNING_PATTERN::Rotate: its origin, end and base lines; its members are turned as items)
                    BoardItems.turn(item["origin"]?["xy"], about: center, angle)
                    BoardItems.turn(item["end"]?["xy"], about: center, angle)
                    BoardItems.turnPoints(item["base_line"]?["pts"], about: center, angle)
                    BoardItems.turnPoints(item["base_line_coupled"]?["pts"], about: center, angle)
                default:
                    BoardItems.rotate(item, about: center, degrees: rotation, in: board)
                }
            }
        }
        for item in items where item.head != "group" { BoardItems.translate(item, by: offset) }
    }

    /// The panel of `board` (and of `second`, where the description mixes one in) that `description` asks for.
    /// `fiducial` is KiCad's fiducial footprint from its library (Fiducial:Fiducial_1mm_Mask2mm, say) where it is
    /// installed; without it one is built. Throws a PanelError where the panel cannot be made as asked.
    public static func make(_ board: KiCadBoard, second: KiCadBoard? = nil, _ description: PanelDescription,
                            fiducial: (footprint: SExpr, libID: String)? = nil) throws -> PanelResult {
        let d = description
        guard d.rows >= 1, d.columns >= 1, d.rows * d.columns <= 400 else {
            throw PanelError.description("a panel has from 1 to 400 boards, in rows and columns")
        }
        guard d.spacing >= 0, d.railWidth >= 0, d.cornerRadius >= 0 else { throw PanelError.description("lengths cannot be negative") }
        switch d.separation {
        case .vCuts:
            guard d.spacing == 0 else { throw PanelError.description("V-cuts go between boards that touch: the spacing should be 0") }
            guard board.root["layers"]?.arguments.contains(where: { $0.text(at: 0) == d.vCutLayer }) == true else {
                throw PanelError.description("the board has no layer \(d.vCutLayer) for the V-cuts")
            }
        case .mouseBites:
            guard d.spacing > 0 else { throw PanelError.description("tabs go across a gap: the spacing should be more than 0") }
            guard d.tabWidth > 0, d.biteDiameter > 0, d.bitePitch > d.biteDiameter, d.tabWidth >= d.bitePitch, d.biteSetback >= 0,
                  d.tabCount > 0 || d.tabSpacing > 0 else {
                throw PanelError.description("tabs need a width, a count or a spacing, and holes smaller than their pitch")
            }
        }
        if d.rails != .none {
            guard d.railWidth > 0 else { throw PanelError.description("rails need a width") }
            let widest = max(d.fiducials ? d.fiducialMask : 0, d.toolingHoleDiameter)
            guard d.railWidth >= widest + 1 else {
                throw PanelError.description("rails \(KiCadNumber.format(d.railWidth)) mm wide have no room for what goes on them: at least \(KiCadNumber.format(widest + 1)) mm")
            }
        }
        var sources = [try source(board, "The board")]
        if d.mixed != .none {
            guard let second else { throw PanelError.description("no second board to mix in") }
            let layers = { (b: KiCadBoard) in Set(b.root["layers"]?.arguments.compactMap { $0.text(at: 0) } ?? []) }
            guard layers(second).isSubset(of: layers(board)) else {
                throw PanelError.unsupported("the second board has layers the first has not")
            }
            sources.append(try source(second, "The second board"))
            if d.separation == .vCuts, sources[1].box.width != sources[0].box.width || sources[1].box.height != sources[0].box.height {
                let f = { (b: IBox) in "\(KiCadNumber.format(mm(b.width))) by \(KiCadNumber.format(mm(b.height))) mm" }
                throw PanelError.description("V-cuts go between boards of one size: the board is \(f(sources[0].box)), the second board \(f(sources[1].box))")
            }
        }
        if d.rotated != .none {
            for (i, s) in sources.enumerated() {
                if let kind = unturnable(s) {
                    throw PanelError.unsupported("\(i == 0 ? "the board" : "the second board") has a \(kind), which copies turned round cannot have yet")
                }
            }
        }

        // the cells: each column as wide as its widest board, each row as high as its highest
        func sourceIndex(_ r: Int, _ c: Int) -> Int { d.mixed.holds(row: r, column: c) ? 1 : 0 }
        let gap = nm(d.spacing)
        var widths = [Int](repeating: 0, count: d.columns), heights = [Int](repeating: 0, count: d.rows)
        for r in 0..<d.rows {
            for c in 0..<d.columns {
                let b = sources[sourceIndex(r, c)].box
                widths[c] = max(widths[c], b.width)
                heights[r] = max(heights[r], b.height)
            }
        }
        // (the first copy stays where its board is)
        let first = sources[0].box
        var x = [first.minX - (widths[0] - first.width) / 2], y = [first.minY - (heights[0] - first.height) / 2]
        for c in 1..<max(d.columns, 1) + 1 { x.append(x[c - 1] + widths[min(c - 1, d.columns - 1)] + gap) }
        for r in 1..<max(d.rows, 1) + 1 { y.append(y[r - 1] + heights[min(r - 1, d.rows - 1)] + gap) }
        let grid = IBox(minX: x[0], minY: y[0], maxX: x[d.columns] - gap, maxY: y[d.rows] - gap)

        // the panel: the first board's file without its items, then the copies'
        let panel = board.copy()
        let trailing: Set<String> = ["embedded_fonts", "embedded_files"]
        let head = panel.root.items.filter { !BoardItems.heads.contains($0.head ?? "") && !trailing.contains($0.head ?? "") }
        let tail = panel.root.items.filter { trailing.contains($0.head ?? "") }
        panel.root.items = head
        var copies: [PanelResult.Copy] = []
        var copyItems: [[SExpr]] = []
        for r in 0..<d.rows {
            for c in 0..<d.columns {
                let s = sources[sourceIndex(r, c)]
                let (items, ids) = append(s, to: panel)
                let rotation = d.rotated.holds(row: r, column: c) ? 180.0 : 0.0
                let center = s.box.center
                // (the box turned half round about the centre: each corner 2 c - p)
                let turned = rotation == 0 ? s.box
                    : IBox(minX: 2 * center.x - s.box.maxX, minY: 2 * center.y - s.box.maxY,
                           maxX: 2 * center.x - s.box.minX, maxY: 2 * center.y - s.box.minY)
                let target = IPoint(x[c] + (widths[c] - s.box.width) / 2, y[r] + (heights[r] - s.box.height) / 2)
                let offset = IPoint(target.x - turned.minX, target.y - turned.minY)
                transform(items, rotation: rotation, about: center, offset: offset, in: panel)
                if !d.referenceSuffix.isEmpty {
                    let suffix = d.referenceSuffix.replacingOccurrences(of: "{n}", with: String(copies.count + 1))
                        .replacingOccurrences(of: "{r}", with: String(r + 1)).replacingOccurrences(of: "{c}", with: String(c + 1))
                    for item in items where item.head == "footprint" {
                        let fp = KiCadFootprint(item, board: panel)
                        fp.setProperty("Reference", fp.reference + suffix)
                    }
                }
                let box = IBox(minX: target.x, minY: target.y, maxX: target.x + s.box.width, maxY: target.y + s.box.height)
                copies.append(PanelResult.Copy(row: r, column: c, source: sourceIndex(r, c), rotation: rotation, center: center,
                                               offset: offset, box: box, ids: ids))
                copyItems.append(items)
            }
        }
        // (in the order KiCad writes a board's items: footprints, drawings, tracks and vias, zones, groups, generators)
        func bucket(_ item: SExpr) -> Int {
            switch item.head ?? "" {
            case "footprint": return 0
            case "segment", "arc", "via": return 2
            case "zone": return 3
            case "group": return 4
            case "generated": return 5
            default: return 1
            }
        }
        var buckets = [[SExpr]](repeating: [], count: 6)
        for items in copyItems { for item in items { buckets[bucket(item)].append(item) } }
        panel.root.items = head + buckets.joined() + tail

        var result = PanelResult(board: panel, copies: copies, box: grid)
        try PanelOutline.build(&result, description: d, grid: grid, copyItems: copyItems, edgeWidth: sources[0].edgeWidth)
        try PanelOutline.furnish(&result, description: d, fiducial: fiducial)
        try PanelOutline.check(result, description: d)
        return result
    }

    /// KiCad's own fiducial of the description's copper dot and mask opening (Fiducial:Fiducial_1mm_Mask2mm, say),
    /// from its Fiducial library where KiCad is installed and has one of those sizes; nil for one to be built
    public static func libraryFiducial(_ installation: KiCadInstallation?, _ d: PanelDescription) -> (footprint: SExpr, libID: String)? {
        guard let installation, d.fiducials else { return nil }
        let f = KiCadNumber.format
        let libID = "Fiducial:Fiducial_\(f(d.fiducialCopper))mm_Mask\(f(d.fiducialMask))mm"
        guard let footprint = try? KiCadFootprintLibrary(installation: installation).footprint(libID) else { return nil }
        return (footprint, libID)
    }

    /// The panel of the board in `file` written beside it as "NAME panel.kicad_pcb", with the board's project and
    /// rules files (NAME.kicad_pro, NAME.kicad_dru) carried over to it: where it was written, and what was made
    public static func write(_ file: URL, second: URL? = nil, _ description: PanelDescription,
                             fiducial: (footprint: SExpr, libID: String)? = nil, to destination: URL? = nil) throws -> (file: URL, result: PanelResult) {
        let board = try KiCadBoard.read(file)
        let other = try second.map { try KiCadBoard.read($0) }
        let result = try make(board, second: other, description, fiducial: fiducial)
        let base = file.deletingPathExtension()
        let out = destination ?? base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + " panel.kicad_pcb")
        try result.board.write(to: out)
        let fm = FileManager.default
        for ext in ["kicad_pro", "kicad_dru"] {
            let from = base.appendingPathExtension(ext), to = out.deletingPathExtension().appendingPathExtension(ext)
            guard fm.fileExists(atPath: from.path) else { continue }
            try? fm.removeItem(at: to)
            try fm.copyItem(at: from, to: to)
        }
        return (out, result)
    }
}
