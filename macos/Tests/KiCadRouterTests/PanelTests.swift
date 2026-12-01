import Foundation
import XCTest
import KiCadKit
@testable import KiCadRouter

/// Panels (Panel) against KiCad itself. A panel's copies are checked item for item against the same grid made by
/// KiCad (tools/kicad-reference/panels.py: the board appended by KiCad's own append, PCB_IO_KICAD_SEXPR's LoadBoard
/// with a board to append to, and each copy turned and moved by KiCad's own Rotate and Move, saved by KiCad): every
/// item of the grid is on the panel as KiCad writes it, its ids aside, and
/// what the panel has besides is what it says it added (its outline's drawings, the V-cuts' marks, the fiducials and
/// tooling holes), the copies' own edge drawings it took into its outline gone; pcbnew, reading the panel, finds each
/// board's items at their turned and moved places with their nets, layers and sizes, and makes one outline of the
/// panel's edges, of the area the boards, rails and tabs come to less the mouse bites. Then kicad-cli's DRC of the
/// panel by the board's rules against the port's (drc.py, DRCTests.compare) and against its DRC of the board itself,
/// copy by copy; KiCad's zone filler's fills of the panel against the port's (fills.py, FillTests.compare); and
/// kicad-cli's fabrication files of the panel against the port's writers' (fabrication.py), its position file
/// listing every copy's parts.
///
/// testPanelsAgainstKiCad makes a panel of each board of KICAD_BOARD_REFERENCE's folders (or, with none, of
/// Fixtures/boards, arcboards, fills, fabrication, flashing, rules, zoneedits and teardrops, and docs/pcb) by a random description
/// (from the board's name and PANEL_SEED), now and then mixing in another board of the folder, and checks it as
/// above: it needs KiCad. PANEL_BOARD keeps to the boards it names (commas between), PANEL_LIMIT to so many of them,
/// PANEL_DIFFERENCES names a file to write every difference to, PANEL_VERBOSE has what is not made named, PANEL_MAKE_ONLY
/// makes the panels without checking them, PANEL_KEEP names a folder to keep
/// the panels and KiCad's files in, PANEL_FIXTURES a folder to write a checked panel's files to as
/// testFixturePanels reads them. testFixturePanels checks Fixtures/panels without KiCad: each stored panel is what the
/// port makes of its board and description again (ids aside), and is checked against KiCad's stored files of it.
final class PanelTests: XCTestCase {
    typealias Rand = ZoneEditingTests.Rand

    // MARK: - Items as texts

    /// A board's items as texts to compare: each as KiCad writes it, without its ids, its
    /// angles in a turn (KiCad writes an angle it read as -129.1 as 230.9), a group by how many members it has; a
    /// tuning pattern's own list aside (pcbnew's Python does not move one). By id, in the file's order
    static func items(_ board: KiCadBoard) -> [(uuid: String, head: String, text: String)] {
        var out: [(uuid: String, head: String, text: String)] = []
        for item in board.root.items where BoardItems.heads.contains(item.head ?? "") && item.head != "generated" {
            let copy = item.copy()
            let uuid = copy.value("uuid") ?? ""
            func strip(_ node: SExpr) {
                node.items.removeAll { $0.head == "uuid" }
                if node.head == "members" { node.items = [node.items[0], SExpr(symbol: String(node.items.count - 1))] }
                if node.head == "at", node.items.count >= 4, let a = node.number(at: 2), node.items[3].kind == .symbol {
                    node.items[3] = BoardEditing.normalizedAngle(a).sexpr
                }
                for child in node.items where child.isList { strip(child) }
            }
            // (a footprint's groups on the same layers in the order of their contents, not of their ids: KiCad's
            // writer orders them by their ids, which are new and random in each copy, its grid's and the port's alike)
            if copy.head == "footprint" {
                let stripped = { (node: SExpr) -> String in
                    let g = node.copy()
                    strip(g)
                    return g.compact
                }
                Panel.sortGroups(copy, tie: stripped)
                // (and its pads nothing but their ids tells apart, likewise)
                Panel.sortPads(copy, tie: stripped)
            }
            strip(copy)
            out.append((uuid, item.head ?? "", copy.compact))
        }
        return out
    }

    /// FNV-1a, for a stored list of items' texts
    static func hash(_ text: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(h, radix: 16)
    }

    /// What of `a` is not in `b`, as texts counted (the ids of `a`'s that are left)
    static func minus(_ a: [(uuid: String, head: String, text: String)], _ b: [(uuid: String, head: String, text: String)]) -> [(uuid: String, head: String, text: String)] {
        var counts: [String: Int] = [:]
        for x in b { counts[x.text, default: 0] += 1 }
        var out: [(uuid: String, head: String, text: String)] = []
        for x in a {
            if let c = counts[x.text], c > 0 { counts[x.text] = c - 1 } else { out.append(x) }
        }
        return out
    }

    // MARK: - Descriptions

    /// A random panel for a board `width` by `height` mm: a few rows and columns, tabs with mouse bites or V-cuts,
    /// rails of each kind, copies turned round, fiducials, tooling holes and rounded corners now and then
    static func randomDescription(_ rng: inout Rand, turnable: Bool, mixing: Bool) -> PanelDescription {
        var d = PanelDescription()
        let shape = rng.pick([(1, 2), (2, 1), (2, 2), (2, 2), (1, 3), (3, 1), (2, 3), (3, 2), (1, 1)])
        (d.rows, d.columns) = shape
        // (V-cuts between boards of one size only: not with a second board)
        d.separation = rng.bool(0.6) || mixing ? .mouseBites : .vCuts
        d.rails = rng.pick([.topBottom, .topBottom, .leftRight, .frame, .frame, .none])
        d.railWidth = rng.pick([5, 6, 8, 10])
        if d.separation == .mouseBites {
            d.spacing = rng.pick([1.5, 2, 2, 2.5, 3])
            d.tabWidth = rng.pick([3, 4, 5, 5, 6.35])
            if rng.bool(0.6) { d.tabCount = 1 + rng.int(3) } else { (d.tabCount, d.tabSpacing) = (0, rng.pick([15, 20, 30, 45])) }
            d.biteDiameter = rng.pick([0.3, 0.5, 0.5, 0.8])
            d.bitePitch = d.biteDiameter + rng.pick([0.25, 0.3, 0.5])
            d.biteSetback = rng.pick([0, 0, 0.1, 0.25])
        } else {
            d.spacing = 0
            if rng.bool(0.2) { d.vCutLayer = "Dwgs.User" }
        }
        if turnable && rng.bool(0.35) { d.rotated = rng.pick([.rows, .columns, .checkerboard]) }
        if mixing { d.mixed = rng.pick([.rows, .columns, .checkerboard]) }
        d.fiducials = rng.bool(0.7)
        if rng.bool(0.3) { (d.fiducialCopper, d.fiducialMask) = rng.pick([(0.5, 1.0), (1.5, 3.0), (1.0, 3.0)]) }
        d.toolingHoleDiameter = rng.pick([0, 0, 2, 3, 3.2])
        d.cornerRadius = rng.pick([0, 0, 1, 2, 3])
        if rng.bool(0.3) { d.referenceSuffix = rng.pick(["-{n}", "_{r}{c}", ".{n}"]) }
        return d
    }

    // MARK: - Without KiCad

    /// A board 40 by 30 mm drawn `edges`' way, with a part, a track, a via and a zone
    static func board(edges: String) throws -> KiCadBoard {
        let outline: String
        switch edges {
        case "rect":
            outline = "(gr_rect (start 100 50) (end 140 80) (stroke (width 0.1) (type default)) (fill no) (layer \"Edge.Cuts\") (uuid \"e0000000-0000-0000-0000-000000000001\"))"
        case "rounded":
            outline = "(gr_rect (start 100 50) (end 140 80) (radius 3) (stroke (width 0.1) (type default)) (fill no) (layer \"Edge.Cuts\") (uuid \"e0000000-0000-0000-0000-000000000001\"))"
        default:
            let c = [(100, 50), (140, 50), (140, 80), (100, 80)]
            outline = (0..<4).map { i in
                "(gr_line (start \(c[i].0) \(c[i].1)) (end \(c[(i + 1) % 4].0) \(c[(i + 1) % 4].1)) (stroke (width 0.1) (type default)) (layer \"Edge.Cuts\") (uuid \"e0000000-0000-0000-0000-00000000000\(i + 1)\"))"
            }.joined(separator: "\n")
        }
        return try KiCadBoard(text: """
        (kicad_pcb (version 20260206) (generator "pcbnew") (generator_version "10.0") (general (thickness 1.6))
          (layers (0 "F.Cu" signal) (2 "B.Cu" signal) (5 "F.SilkS" user) (1 "F.Mask" user) (3 "B.Mask" user) (17 "Dwgs.User" user) (19 "Cmts.User" user) (25 "Edge.Cuts" user) (31 "F.CrtYd" user) (35 "F.Fab" user))
          (footprint "Resistor_SMD:R_0805_2012Metric" (layer "F.Cu") (uuid "f0000000-0000-0000-0000-000000000001") (at 110 60 90)
            (property "Reference" "R1" (at 0 -1.65 90) (layer "F.SilkS") (uuid "f0000000-0000-0000-0000-000000000002") (effects (font (size 1 1) (thickness 0.15))))
            (property "Value" "10k" (at 0 1.65 90) (layer "F.Fab") (uuid "f0000000-0000-0000-0000-000000000003") (effects (font (size 1 1) (thickness 0.15))))
            (path "/a0000000-0000-0000-0000-00000000000a")
            (attr smd)
            (pad "1" smd roundrect (at -0.9125 0 90) (size 1.025 1.4) (layers "F.Cu" "F.Mask" "F.Paste") (roundrect_rratio 0.243902) (net "GND") (uuid "f0000000-0000-0000-0000-000000000004"))
            (pad "2" smd roundrect (at 0.9125 0 90) (size 1.025 1.4) (layers "F.Cu" "F.Mask" "F.Paste") (roundrect_rratio 0.243902) (net "SIG") (uuid "f0000000-0000-0000-0000-000000000005")))
          \(outline)
          (gr_text "A" (at 120 70 0) (layer "F.SilkS") (uuid "70000000-0000-0000-0000-000000000001") (effects (font (size 1.5 1.5) (thickness 0.3)) (justify left bottom)))
          (segment (start 110 60.9125) (end 120 60.9125) (width 0.25) (layer "F.Cu") (net "SIG") (uuid "50000000-0000-0000-0000-000000000001"))
          (via (at 120 60.9125) (size 0.8) (drill 0.4) (layers "F.Cu" "B.Cu") (net "SIG") (uuid "50000000-0000-0000-0000-000000000002"))
          (zone (net "GND") (layer "B.Cu") (uuid "a0000000-0000-0000-0000-000000000001") (name "pour") (hatch edge 0.5)
            (connect_pads (clearance 0.5)) (min_thickness 0.25) (fill (thermal_gap 0.5) (thermal_bridge_width 0.5) (island_removal_mode 0))
            (polygon (pts (xy 102 52) (xy 138 52) (xy 138 78) (xy 102 78))))
          (group "both" (uuid "90000000-0000-0000-0000-000000000001") (members "50000000-0000-0000-0000-000000000001" "50000000-0000-0000-0000-000000000002")))
        """)
    }

    func testDescriptionValues() throws {
        var d = PanelDescription()
        d.rows = 3
        d.rails = .frame
        d.separation = .vCuts
        d.spacing = 0
        d.rotated = .checkerboard
        d.toolingHoleDiameter = 3.2
        d.referenceSuffix = "-{n}"
        XCTAssertEqual(try PanelDescription(values: d.values), d)
        // (as the tool is given them: names in any case, numbers as numbers; V-cuts with no spacing named have none)
        let v = try PanelDescription(values: ["rows": 1, "columns": 4, "separation": "v_cuts", "rails": "Left-Right", "rail_width": 7.5])
        XCTAssertEqual(v.columns, 4)
        XCTAssertEqual(v.separation, .vCuts)
        XCTAssertEqual(v.spacing, 0)
        XCTAssertEqual(v.rails, .leftRight)
        XCTAssertEqual(v.railWidth, 7.5)
        XCTAssertThrowsError(try PanelDescription(values: ["rails": "sideways"]))
        XCTAssertThrowsError(try PanelDescription(values: ["rows": "two"]))
    }

    /// Tabs and mouse bites round a rectangle: the copies where they should be, each item with ids of its own, the
    /// nets, references and zone names kept, the outline one KiCad's DRC takes
    func testMouseBitePanel() throws {
        let board = try Self.board(edges: "rect")
        var d = PanelDescription()
        (d.rows, d.columns, d.spacing, d.railWidth, d.tabWidth, d.tabCount) = (2, 3, 2, 5, 5, 2)
        d.toolingHoleDiameter = 3
        let result = try Panel.make(board, d)
        let panel = result.board
        XCTAssertEqual(result.copies.count, 6)
        // (42 mm apart across, 32 down; rails above and below, 2 mm off)
        XCTAssertEqual(result.copies.map(\.offset), [IPoint(0, 0), IPoint(42_000_000, 0), IPoint(84_000_000, 0),
                                                     IPoint(0, 32_000_000), IPoint(42_000_000, 32_000_000), IPoint(84_000_000, 32_000_000)])
        XCTAssertEqual(result.box, IBox(minX: 100_000_000, minY: 43_000_000, maxX: 224_000_000, maxY: 119_000_000))
        XCTAssertEqual(panel.footprints.filter { $0.reference == "R1" }.count, 6)
        XCTAssertEqual(panel.footprints.filter { $0.reference == "R1" }.map(\.position).sorted { ($0.y, $0.x) < ($1.y, $1.x) },
                       [KiCadPoint(110, 60), KiCadPoint(152, 60), KiCadPoint(194, 60), KiCadPoint(110, 92), KiCadPoint(152, 92), KiCadPoint(194, 92)])
        XCTAssertEqual(Set(panel.footprints.filter { $0.reference == "R1" }.map(\.path)), ["/a0000000-0000-0000-0000-00000000000a"], "the links to the symbols kept, as KiCad's Append Board keeps them")
        XCTAssertEqual(panel.tracks.count, 6)
        XCTAssertEqual(panel.vias.count, 6)
        XCTAssertEqual(Set(panel.tracks.compactMap(\.net)), ["SIG"])
        XCTAssertEqual(panel.zones.map(\.name), [String](repeating: "pour", count: 6))
        XCTAssertEqual(panel.zones.map(\.net), [String](repeating: "GND", count: 6))
        // every id its own, and each group's members its own copy's track and via
        let ids = panel.root.items.flatMap { item -> [String] in
            var out: [String] = []
            item.walk { if $0.head == "uuid", let t = $0.text(at: 0) { out.append(t) } }
            return out
        }
        XCTAssertEqual(Set(ids).count, ids.count)
        for copy in result.copies {
            let group = try XCTUnwrap(BoardItems.item(panel, copy.ids["90000000-0000-0000-0000-000000000001"] ?? ""))
            XCTAssertEqual(BoardItems.members(group), ["50000000-0000-0000-0000-000000000001", "50000000-0000-0000-0000-000000000002"].map { copy.ids[$0]! }.sorted())
        }
        // tabs: two on each edge with a neighbour or a rail (7 pairs of boards, 6 edges at the rails), four holes
        // each end at a board
        XCTAssertEqual(result.tabs, 2 * (7 + 6))
        XCTAssertEqual(result.bites, 4 * (2 * 2 * 7 + 2 * 6))
        XCTAssertEqual(result.copies.map(\.tabs), [6, 8, 6, 6, 8, 6])
        XCTAssertEqual(result.consumed.count, 6)
        XCTAssertEqual(result.toolingHoles.count, 4)
        XCTAssertEqual(result.fiducials.count, 3)
        XCTAssertTrue(result.notes.isEmpty)
        // (the rails 124 by 5, the tabs 5 by 2, the holes 0.5 across)
        XCTAssertEqual(result.addedArea, 2 * 124 * 5 + 26 * 10 - 160 * Double.pi * 0.0625, accuracy: 1e-9)
        // the holes of a tab: on the board's edge, within the tab, the same web at its ends as between them (four
        // holes 0.5 across in 5 mm: five webs of 0.6)
        let holes = panel.root.all("gr_circle").filter { $0.value("layer") == "Edge.Cuts" }.map { BoardWorld.point($0["center"]) }
        let first = holes.filter { $0.y == 50_000_000 && $0.x < 120_000_000 }.map(\.x).sorted()
        XCTAssertEqual(first, [108_350_000, 109_450_000, 110_550_000, 111_650_000])
        // KiCad's outline of it: one piece
        var report = BoardDRC.Report(settings: BoardDRC(board: panel.copy()).settings)
        BoardDRC(board: panel.copy()).checkOutline(&report)
        XCTAssertEqual(report.violations.map(\.description), [])
        XCTAssertEqual(BoardDRC(board: panel.copy()).boardOutline().outlineCount, 1)
    }

    /// V-cuts between rectangles: the panel's edge one rectangle, a line and a note for each cut
    func testVCutPanel() throws {
        for edges in ["rect", "lines"] {
            let board = try Self.board(edges: edges)
            var d = PanelDescription()
            (d.rows, d.columns, d.spacing, d.separation, d.railWidth, d.cornerRadius) = (2, 2, 0, .vCuts, 6, 2)
            let result = try Panel.make(board, d)
            let panel = result.board
            let edge = panel.root.items.filter { $0.value("layer") == "Edge.Cuts" }
            XCTAssertEqual(edge.count, 1, edges)
            XCTAssertEqual(edge.first?.head, "gr_rect")
            XCTAssertEqual(edge.first.map { BoardWorld.point($0["start"]) }, IPoint(100_000_000, 44_000_000))
            XCTAssertEqual(edge.first.map { BoardWorld.point($0["end"]) }, IPoint(180_000_000, 116_000_000))
            XCTAssertEqual(edge.first?["radius"]?.number(at: 0), 2)
            // (between the rows and at both rails, and between the columns)
            XCTAssertEqual(result.vCuts, 4)
            let marks = panel.root.items.filter { $0.value("layer") == "Cmts.User" }
            XCTAssertEqual(marks.filter { $0.head == "gr_line" }.count, 4)
            XCTAssertEqual(marks.filter { $0.head == "gr_text" }.compactMap { $0.text(at: 0) }, [String](repeating: "V-CUT", count: 4))
            XCTAssertEqual(Set(marks.compactMap { $0.value("uuid") }), result.marks)
            XCTAssertEqual(result.addedArea, 2 * 80 * 6 - 4 * (1 - Double.pi / 4) * 4, accuracy: 1e-9)
            XCTAssertEqual(result.tabs, 0)
        }
        // rounded corners: the arcs stay, and close the gaps between the boards
        var d = PanelDescription()
        (d.rows, d.columns, d.spacing, d.separation, d.rails) = (2, 2, 0, .vCuts, .none)
        let result = try Panel.make(try Self.board(edges: "rounded"), d)
        let edge = result.board.root.items.filter { $0.value("layer") == "Edge.Cuts" }
        XCTAssertEqual(edge.filter { $0.head == "gr_arc" }.count, 16)
        XCTAssertEqual(BoardDRC(board: result.board.copy()).boardOutline().outlineCount, 1)
        XCTAssertEqual(result.fiducials, [])
        XCTAssertEqual(result.notes.count, 1)
    }

    /// Copies turned half round, and references with the copy's number after them
    func testTurnedCopies() throws {
        let board = try Self.board(edges: "lines")
        var d = PanelDescription()
        (d.rows, d.columns, d.rotated, d.referenceSuffix, d.fiducials) = (1, 2, .columns, "-{n}", false)
        let result = try Panel.make(board, d)
        XCTAssertEqual(result.copies[1].rotation, 180)
        let parts = result.board.footprints.sorted { $0.reference < $1.reference }
        XCTAssertEqual(parts.map(\.reference), ["R1-1", "R1-2"])
        // (the part 10 mm in from the left and down from the top: in the copy turned, as far from its right and bottom)
        XCTAssertEqual(parts.map(\.position), [KiCadPoint(110, 60), KiCadPoint(172, 70)])
        XCTAssertEqual(parts.map(\.rotation), [90, -90])
        XCTAssertEqual(result.copies.map(\.box), [IBox(minX: 100_000_000, minY: 50_000_000, maxX: 140_000_000, maxY: 80_000_000),
                                                  IBox(minX: 142_000_000, minY: 50_000_000, maxX: 182_000_000, maxY: 80_000_000)])
    }

    func testWhatCannotBeMade() throws {
        let board = try Self.board(edges: "rect")
        func refused(_ change: (inout PanelDescription) -> Void, _ other: KiCadBoard? = nil, file: StaticString = #filePath, line: UInt = #line) {
            var d = PanelDescription()
            change(&d)
            XCTAssertThrowsError(try Panel.make(other ?? board, d), file: file, line: line) { XCTAssertTrue($0 is PanelError, "\($0)", file: file, line: line) }
        }
        refused { $0.rows = 0 }
        refused { $0.spacing = 0 }
        refused { ($0.separation, $0.spacing) = (.vCuts, 2) }
        refused { ($0.separation, $0.spacing, $0.vCutLayer) = (.vCuts, 0, "User.9") }
        refused { $0.bitePitch = 0.4 }
        refused { $0.railWidth = 2 }
        refused { $0.mixed = .rows }
        // a board with no edge, and one whose edge does not close
        refused({ _ in }, try KiCadBoard(text: "(kicad_pcb (version 20260206) (generator \"pcbnew\") (layers (0 \"F.Cu\" signal) (25 \"Edge.Cuts\" user)))"))
        let open = try Self.board(edges: "lines")
        open.root.remove(open.root.all("gr_line")[0])
        refused({ _ in }, open)
        // a round board has no straight edge for a tab, and round boards do not touch along a V-cut
        let round = try KiCadBoard(text: """
        (kicad_pcb (version 20260206) (generator "pcbnew") (layers (0 "F.Cu" signal) (2 "B.Cu" signal) (19 "Cmts.User" user) (25 "Edge.Cuts" user))
          (gr_circle (center 100 100) (end 110 100) (stroke (width 0.1) (type default)) (fill no) (layer "Edge.Cuts") (uuid "e0000000-0000-0000-0000-000000000001")))
        """)
        XCTAssertThrowsError(try Panel.make(round, PanelDescription())) { XCTAssertTrue("\($0)".contains("no straight edge"), "\($0)") }
        refused({ ($0.separation, $0.spacing) = (.vCuts, 0) }, round)
    }

    // MARK: - Fixtures

    static var fixtures: URL? { Bundle.module.url(forResource: "panels", withExtension: nil, subdirectory: "Fixtures") }

    /// A stored panel's description (NAME panel.json: the description's values, and the second board's name)
    static func stored(_ url: URL) throws -> (description: PanelDescription, second: String?, fiducial: (footprint: SExpr, libID: String)?) {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        // (KiCad's own fiducial from its library, as it was when the panel was made, where it was)
        var fiducial: (footprint: SExpr, libID: String)?
        if let f = json["fiducial"] as? [String: String], let id = f["lib_id"], let text = f["footprint"] { fiducial = (try SExpr.parse(text), id) }
        return (try PanelDescription(values: json["description"] as? [String: Any] ?? [:]), json["second"] as? String, fiducial)
    }

    /// Fixtures/panels: each stored panel (NAME panel.kicad_pcb, made by the port and checked against KiCad when it was
    /// stored) is what the port makes of NAME.kicad_pcb by its description again, ids aside; its items are those of
    /// KiCad's own grid (NAME panel.grid, the grid's items' texts hashed) and what it added; and KiCad's DRC report,
    /// fills and fabrication files of it (NAME panel.drc, .fills, .fabrication) are the port's
    func testFixturePanels() throws {
        let folder = try XCTUnwrap(Self.fixtures)
        let panels = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(" panel.kicad_pcb") }.sorted { $0.path < $1.path }
        XCTAssertGreaterThan(panels.count, 0)
        var copies = 0, items = 0, files = 0
        for file in panels {
            let name = String(file.deletingPathExtension().lastPathComponent.dropLast(" panel".count))
            let base = file.deletingPathExtension()
            let (d, second, fiducial) = try Self.stored(base.appendingPathExtension("json"))
            let storedPanel = try KiCadBoard.read(file)
            let source = try KiCadBoard.read(folder.appendingPathComponent(name + ".kicad_pcb"))
            let other = try second.map { try KiCadBoard.read(folder.appendingPathComponent($0 + ".kicad_pcb")) }
            let result = try Panel.make(source, second: other, d, fiducial: fiducial)
            copies += result.copies.count
            let made = Self.items(result.board), kept = Self.items(storedPanel)
            XCTAssertEqual(made.map(\.text), kept.map(\.text), "\(name): the panel made again is the one stored")
            // KiCad's own grid's items, each on the panel; what is left is what the panel added
            let grid = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathExtension("grid"))) as? [String: Any])
            let hashes = try XCTUnwrap(grid["items"] as? [String])
            items += hashes.count
            var counts: [String: Int] = [:]
            for h in hashes { counts[h, default: 0] += 1 }
            // (and the items KiCad writes otherwise than the board has them, as it does the board's own)
            var rewritten: [String: Int] = [:]
            for h in grid["rewritten"] as? [String] ?? [] { rewritten[h, default: 0] += 1 }
            let otherwise = rewritten.values.reduce(0, +)
            var left: [String] = []
            for item in made {
                let h = Self.hash(item.text)
                if let c = counts[h], c > 0 { counts[h] = c - 1 } else if let c = rewritten[h], c > 0 { rewritten[h] = c - 1 } else { left.append(item.uuid) }
            }
            XCTAssertEqual(Set(left), result.outline.union(result.marks).union(result.fiducials).union(result.toolingHoles), "\(name): what the panel has that KiCad's grid has not")
            XCTAssertEqual(rewritten.values.reduce(0, +), 0, name)
            XCTAssertEqual(counts.values.reduce(0, +), result.consumed.count + otherwise, "\(name): what KiCad's grid has that the panel has not")
            // KiCad's DRC, fills and fabrication files of the stored panel
            let (summary, boards, differences) = try DRCTests.compare([file])
            XCTAssertEqual(boards, 1, "\(name): \(summary)")
            XCTAssertTrue(differences.isEmpty, "\(name): " + differences.prefix(10).joined(separator: "\n"))
            if FileManager.default.fileExists(atPath: base.appendingPathExtension("fills").path) {
                let (_, fillDifferences) = try FillTests.compare([file])
                XCTAssertTrue(fillDifferences.isEmpty, "\(name): " + fillDifferences.prefix(10).joined(separator: "\n"))
            }
            let reference = try XCTUnwrap(FabricationTests.Reference(base.appendingPathExtension("fabrication")))
            let (ours, unsupported) = try FabricationTests.ours(file, reference)
            XCTAssertEqual(unsupported, [], name)
            for (fileName, theirs) in reference.files.sorted(by: { $0.key < $1.key }) {
                files += 1
                XCTAssertEqual(ours[fileName], theirs, "\(name): \(fileName)")
            }
            XCTAssertEqual(Set(ours.keys), Set(reference.files.keys), name)
        }
        print("PanelTests: \(panels.count) stored panels of \(copies) copies made again as stored; \(items) items of KiCad's own grids on them; their DRC reports, fills and \(files) fabrication files as KiCad's")
    }

    // MARK: - Against KiCad

    private static var folders: [URL] {
        if let f = ProcessInfo.processInfo.environment["KICAD_BOARD_REFERENCE"] {
            return f.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        }
        // (and the blinker example's board, docs/pcb)
        let docs = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("../../docs/pcb").standardized
        return ["boards", "arcboards", "fills", "fabrication", "flashing", "rules", "zoneedits", "teardrops"].compactMap {
            Bundle.module.url(forResource: $0, withExtension: nil, subdirectory: "Fixtures")
        } + (FileManager.default.fileExists(atPath: docs.path) ? [docs] : [])
    }

    struct Tally {
        var boards = 0, panels = 0, copies = 0, refused: [String: Int] = [:]
        var mouseBites = 0, vCuts = 0, turned = 0, mixed = 0, tabs = 0, bites = 0, cuts = 0, fiducials = 0, toolingHoles = 0
        var gridItems = 0, added = 0, consumed = 0, patterns = 0
        var found = 0, outlines = 0
        var drcBoards = 0, drcSummaries: [String] = [], inside = 0, insideViolations = 0, edgeSource = 0, edgePanel = 0
        var between: [String: Int] = [:], onlyPanel: [String: Int] = [:]
        var unconnectedSource = 0, unconnectedPanel = 0, reordered = 0, suffixed = 0, unsure = 0
        var capped = Set<String>()
        var turnedTexts = 0, areas = 0, itemless = 0, portOrder = 0, vCutDangling = 0
        var asKiCadReads = 0, near = 0, renetted = 0, layered = 0, offBoardSilk = 0, ownItemless = 0
        var rewritten = 0, rewrittenOnReading = 0
        var fillBoards = 0, fillSummaries: [String] = []
        var fabBoards = 0, fabFiles = 0, fabBytes = 0, fabIdentical = 0, positions = 0, notMade: [String: Int] = [:]
        var seconds: [String: Double] = [:]
    }

    static func copyBoard(_ file: URL, to folder: URL, as name: String? = nil) throws -> URL {
        let fm = FileManager.default
        let base = file.deletingPathExtension()
        let target = folder.appendingPathComponent((name ?? base.lastPathComponent) + ".kicad_pcb")
        for ext in ["kicad_pcb", "kicad_pro", "kicad_dru"] where fm.fileExists(atPath: base.appendingPathExtension(ext).path) {
            let to = target.deletingPathExtension().appendingPathExtension(ext)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: base.appendingPathExtension(ext), to: to)
        }
        return target
    }

    func testPanelsAgainstKiCad() throws {
        let env = ProcessInfo.processInfo.environment
        guard ZoneEditingTests.kicadPresent else {
            if env["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("KiCad's pcbnew is needed") }
            throw XCTSkip("KiCad is not installed")
        }
        let fm = FileManager.default
        let only = env["PANEL_BOARD"]
        let seed = UInt64(env["PANEL_SEED"] ?? "") ?? 1
        let boards = try Self.folders.flatMap { try fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .filter { $0.pathExtension == "kicad_pcb" && !$0.lastPathComponent.contains(" panel") && !$0.lastPathComponent.contains(".resaved") }
            .sorted { $0.path < $1.path }
        // (the boards panels are made of: all of them, every so many of them, the same ones each run, or those named;
        // the others still there to be mixed in, so that a board's panel is the same either way)
        var chosen = Set(boards.indices)
        if let limit = env["PANEL_LIMIT"].flatMap(Int.init), boards.count > limit {
            chosen = Set(stride(from: 0, to: boards.count, by: max(1, boards.count / limit)).prefix(limit))
        }
        if let only {
            let names = Set(only.split(separator: ",").map(String.init))
            chosen = chosen.filter { names.contains(boards[$0].deletingPathExtension().lastPathComponent) }
        }
        let installation = KiCadInstallation.find()
        let work = fm.temporaryDirectory.appendingPathComponent("jspice-panels-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var tally = Tally()
        var differences: [String] = []
        for (n, file) in boards.enumerated() where chosen.contains(n) {
            let name = file.deletingPathExtension().lastPathComponent
            var rng = Rand(state: seed &* 0x9E37_79B9 &+ UInt64(Self.hash(name), radix: 16)!)
            let source = try KiCadBoard.read(file)
            guard source.version >= 20240000 else { continue }
            tally.boards += 1
            // another board of the folder to mix in now and then: one of the same layers
            var second: URL?
            if rng.bool(0.3), boards.count > 1 {
                // (the first of a few drawn whose layers are among the board's)
                let layers = { (b: KiCadBoard) in Set(b.root["layers"]?.arguments.compactMap { $0.text(at: 0) } ?? []) }
                for _ in 0..<4 where second == nil {
                    let other = boards[(n + 1 + rng.int(boards.count - 1)) % boards.count]
                    if let b = try? KiCadBoard.read(other), layers(b).isSubset(of: layers(source)), b.version == source.version { second = other }
                }
            }
            let turnable = (try? Panel.source(source, name)).map { Panel.unturnable($0) == nil } ?? true
            let d = Self.randomDescription(&rng, turnable: turnable, mixing: second != nil)
            // (by its number too: two folders can have boards of one name)
            let folder = work.appendingPathComponent("\(n)-\(name)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let board = try Self.copyBoard(file, to: folder)
            let other = try second.map { try Self.copyBoard($0, to: folder, as: "second") }
            var fiducial: (footprint: SExpr, libID: String)?
            // (KiCad's own from its Fiducial library, or one built)
            if rng.bool(0.5) { fiducial = Panel.libraryFiducial(installation, d) }
            do {
                let (panel, result) = try Panel.write(board, second: other, d, fiducial: fiducial)
                // (PANEL_MAKE_ONLY: the panels made, not checked, to see what is not made)
                if env["PANEL_MAKE_ONLY"] != nil { tally.panels += 1; continue }
                try Self.check(name, board: board, second: other, panel: panel, result: result, description: d, tally: &tally, differences: &differences)
                if let keep = env["PANEL_KEEP"] {
                    let to = URL(fileURLWithPath: keep).appendingPathComponent("\(n)-\(name)")
                    try? fm.removeItem(at: to)
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: folder, to: to)
                }
                if let fixtures = env["PANEL_FIXTURES"] { try Self.store(name, folder: folder, panel: panel, second: other != nil, description: d, fiducial: fiducial, to: URL(fileURLWithPath: fixtures)) }
            } catch let error as PanelError {
                // (what the port says it cannot make a panel of: counted by what it is)
                let kind: String
                switch error {
                case .description(let s): kind = "description: " + s
                case .noOutline: kind = "the board's own outline is not one KiCad takes"
                case .unsupported(let s): kind = "unsupported: " + s.replacingOccurrences(of: #"\([0-9a-f-]{36}\)"#, with: "", options: .regularExpression)
                case .noTabs: kind = "no straight edge for a tab"
                case .invalidOutline(let s): kind = "outline: " + String(s.prefix(60))
                }
                tally.refused[kind, default: 0] += 1
                if env["PANEL_VERBOSE"] != nil { print("PanelTests: \(name) (\(d.rows)x\(d.columns) \(d.separation.rawValue), rails \(d.rails.rawValue)) not made: \(error)" + (second.map { " (with \($0.lastPathComponent))" } ?? "") + " \(d.values)") }
            }
            try? fm.removeItem(at: folder)
        }
        let t = tally
        print("PanelTests: \(t.boards) boards, \(t.panels) panels of \(t.copies) copies (\(t.mouseBites) with tabs: \(t.tabs) tabs, \(t.bites) mouse bites; \(t.vCuts) with V-cuts: \(t.cuts) cuts; \(t.turned) with copies turned round, \(t.mixed) of two boards; \(t.fiducials) fiducials, \(t.toolingHoles) tooling holes)"
              + (t.refused.isEmpty ? "" : "; not made: " + t.refused.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: "; ")))
        print("PanelTests: \(t.gridItems) items of KiCad's own grids on the panels as KiCad writes them (\(t.rewritten) items of the panels as KiCad writes the boards' own again, \(t.rewrittenOnReading) of the panels as KiCad writes them again rewritten as KiCad reads them, \(t.asKiCadReads) as KiCad reads and writes the panels), \(t.consumed) edge drawings taken into the outlines, \(t.added) items added"
              + (t.patterns > 0 ? ", \(t.patterns) tuning patterns' own lists aside" : "")
              + "; pcbnew finds \(t.found) items of the boards at their places (\(t.near) footprints of copies turned half round within a nanometre); \(t.outlines) outlines of one piece and of the area asked for")
        print("PanelTests: DRC of \(t.drcBoards) panels as kicad-cli's; \(t.insideViolations) violations inside \(t.inside) copies the boards' own; at the boards' edges \(t.edgeSource) in the boards, \(t.edgePanel) in the panels; missing connections \(t.unconnectedSource) in the boards, \(t.unconnectedPanel) in the panels; \(t.reordered) collisions met in another order, \(t.suffixed) silkscreen violations of references made longer by their suffix, \(t.turnedTexts) of texts turned half round, \(t.offBoardSilk) of silkscreen off its board, \(t.areas) items not allowed or assertions failed by another copy's area or footprint, \(t.vCutDangling) dangling ends at a V-cut, \(t.renetted) of tracks KiCad gives a neighbour's net, \(t.layered) found again on a panel's inner layers, \(t.unsure) KiCad may find or not, \(t.itemless) of no item as many as the boards' (\(t.ownItemless) of them the panel's own fiducials' and tooling holes'); not compared copy by copy, where KiCad stopped at its limit: \(t.capped.sorted().joined(separator: ", ")); between copies or with the panel's own: "
              + (t.between.isEmpty ? "none" : t.between.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")))
        if t.portOrder > 0 { print("PanelTests: DRC: \(t.portOrder) of kicad-cli's shorts and clearances of a track the port's DRC reports with another item the track collides with") }
        for s in t.drcSummaries.prefix(3) { print("PanelTests: DRC: " + s) }
        print("PanelTests: fills of \(t.fillBoards) panels as KiCad's filler's; fabrication files of \(t.fabBoards) panels, \(t.fabFiles) files (\(t.fabBytes) bytes), \(t.fabIdentical) panels' the same to the byte"
              + (t.notMade.isEmpty ? "" : " (not written as KiCad does: " + t.notMade.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ") + ")")
              + "; \(t.positions) parts in the position files")
        print("PanelTests: seconds: " + t.seconds.sorted { $0.key < $1.key }.map { "\($0.key) \(Int($0.value))" }.joined(separator: ", "))
        // (PANEL_DIFFERENCES: every difference written there, for looking at by hand)
        if let path = env["PANEL_DIFFERENCES"] { try? differences.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8) }
        XCTAssertGreaterThan(t.panels, 0)
        XCTAssertTrue(differences.isEmpty, "\(differences.count) differences:\n" + differences.prefix(40).joined(separator: "\n"))
    }

    /// One panel checked against KiCad every way
    static func check(_ name: String, board: URL, second: URL?, panel: URL, result: PanelResult, description d: PanelDescription,
                      tally: inout Tally, differences: inout [String]) throws {
        let fm = FileManager.default
        let base = panel.deletingPathExtension()
        func timed<T>(_ what: String, _ body: () throws -> T) rethrows -> T {
            let start = Date()
            defer { tally.seconds[what, default: 0] += Date().timeIntervalSince(start) }
            return try body()
        }
        func differ(_ s: String) { differences.append("\(name) (\(d.rows)x\(d.columns) \(d.separation.rawValue), rails \(d.rails.rawValue)): \(s)") }
        tally.panels += 1
        tally.copies += result.copies.count
        if d.separation == .mouseBites { tally.mouseBites += 1 } else { tally.vCuts += 1 }
        if result.copies.contains(where: { $0.rotation != 0 }) { tally.turned += 1 }
        if result.copies.contains(where: { $0.source == 1 }) { tally.mixed += 1 }
        tally.tabs += result.tabs
        tally.bites += result.bites
        tally.cuts += result.vCuts
        tally.fiducials += result.fiducials.count
        tally.toolingHoles += result.toolingHoles.count
        let added = result.outline.union(result.marks).union(result.fiducials).union(result.toolingHoles)

        // KiCad's own grid, and what pcbnew finds on the panel
        let suffixes = result.copies.enumerated().map { n, c in
            d.referenceSuffix.replacingOccurrences(of: "{n}", with: String(n + 1)).replacingOccurrences(of: "{r}", with: String(c.row + 1))
                .replacingOccurrences(of: "{c}", with: String(c.column + 1))
        }
        let plan: [String: Any] = [
            "panel": panel.path, "sources": [board.path] + (second.map { [$0.path] } ?? []),
            "copies": result.copies.enumerated().map { n, c in
                ["source": c.source, "rotation": c.rotation, "center": [c.center.x, c.center.y], "offset": [c.offset.x, c.offset.y],
                 "suffix": suffixes[n]] as [String: Any]
            },
        ]
        let planFile = base.appendingPathExtension("plan")
        try JSONSerialization.data(withJSONObject: plan).write(to: planFile)
        guard try timed("pcbnew", { try ZoneEditingTests.run("panels.py", [planFile.path]) }) != nil else {
            differ("panels.py failed")
            return
        }
        let ours = try KiCadBoard.read(panel)
        // (the tracks and vias KiCad's connectivity gives another net, reaching a neighbour's copper)
        let nets = { (b: KiCadBoard) in Dictionary(b.root.items.filter { ["segment", "arc", "via"].contains($0.head ?? "") }.map { ($0.value("uuid") ?? "", b.netName($0["net"]) ?? "") }, uniquingKeysWith: { a, _ in a }) }
        let before = nets(ours), after = nets(try KiCadBoard.read(base.appendingPathExtension("resaved.kicad_pcb")))
        let renetted = Set(before.keys.filter { after[$0] != nil && after[$0] != before[$0] })
        let grid = Self.items(try KiCadBoard.read(base.appendingPathExtension("grid.kicad_pcb")))
        tally.gridItems += grid.count
        tally.patterns += ours.root.all("generated").count
        // (the panel as the port writes it, and as KiCad writes it again: the grid is KiCad's reading of the boards
        // written again, so an item KiCad writes otherwise than it read it, a footprint's polygon's point a nanometre
        // off after turning it into the board's frame and back, is so in the grid and the panel as KiCad writes it
        // again, not in the panel as the port writes it, which has the board's items as they are)
        var owner: [String: (copy: Int, id: String)] = [:]
        for (n, copy) in result.copies.enumerated() { for (old, new) in copy.ids { owner[new] = (n, old) } }
        let rewrittenByKiCad: [Set<String>] = try ([board] + (second.map { [$0] } ?? [])).map { source in
            let read = Self.items(try KiCadBoard.read(source)), written = Self.items(try KiCadBoard.read(source.deletingPathExtension().appendingPathExtension("resaved.kicad_pcb")))
            let again = Dictionary(written.map { ($0.uuid, $0.text) }, uniquingKeysWith: { a, _ in a })
            return Set(read.filter { again[$0.uuid] != $0.text }.map(\.uuid))
        }
        // (and, as KiCad writes it again, an item the panel as the port writes it has as the grid has it, but KiCad
        // reads otherwise: a rectangle turned half round, its corners as KiCad's Rotate leaves them, put in order)
        // (and, as the port writes it, an item KiCad reads and writes as its grid has it: a track of no net its
        // connectivity gives the net of a neighbour's copper it reaches, a footprint's zones in the order KiCad's
        // writer sorts them, turned)
        var asGrid = Set<String>()
        let resaved = Self.items(try KiCadBoard.read(base.appendingPathExtension("resaved.kicad_pcb")))
        let resavedAsGrid = Set(resaved.map(\.uuid)).subtracting(Self.minus(resaved, grid).map(\.uuid))
        for (which, made, strict) in [("", Self.items(ours), false), (" as KiCad writes it again", resaved, true)] {
            let extra = Self.minus(made, grid), missing = Self.minus(grid, made)
            let rewritten = extra.filter { item in
                guard !added.contains(item.uuid) else { return false }
                if strict { return asGrid.contains(item.uuid) }
                if resavedAsGrid.contains(item.uuid) {
                    tally.asKiCadReads += 1
                    return true
                }
                return owner[item.uuid].map { rewrittenByKiCad[result.copies[$0.copy].source].contains($0.id) } == true
            }
            if strict {
                tally.rewrittenOnReading += rewritten.count
            } else {
                tally.rewritten += rewritten.count
                // (for a fixture of it: the texts KiCad writes otherwise, hashed)
                try JSONSerialization.data(withJSONObject: rewritten.map { Self.hash($0.text) }).write(to: base.appendingPathExtension("rewritten"))
                // (those KiCad writes otherwise than the board has them too: it reads them otherwise again)
                asGrid = Set(made.map(\.uuid)).subtracting(extra.map(\.uuid)).union(rewritten.map(\.uuid))
            }
            let unexpected = extra.filter { item in !added.contains(item.uuid) && !rewritten.contains { $0.uuid == item.uuid } }
            if !unexpected.isEmpty || Set(extra.map(\.uuid)).subtracting(rewritten.map(\.uuid)) != added {
                differ("the panel\(which) has \(extra.count) items KiCad's grid has not, \(added.count) added, \(rewritten.count) KiCad writes otherwise: \(unexpected.prefix(3).map { "\($0.head) \($0.uuid)" })")
            }
            if missing.count != result.consumed.count + rewritten.count
                || missing.filter({ !$0.text.contains("(layer \"Edge.Cuts\")") }).count > rewritten.count {
                differ("KiCad's grid has \(missing.count) items the panel\(which) has not, \(result.consumed.count) edge drawings taken into its outline, \(rewritten.count) KiCad writes otherwise: \(missing.prefix(3).map { "\($0.head) \($0.uuid)" })")
            }
        }
        tally.added += added.count
        tally.consumed += result.consumed.count
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathExtension("panel"))) as? [String: Any])
        let found = report["copies"] as? [[String: Any]] ?? []
        for (n, copy) in found.enumerated() {
            tally.found += copy["found"] as? Int ?? 0
            tally.near += copy["near"] as? Int ?? 0
            let missing = (copy["missing"] as? [[String: Any]] ?? []).compactMap { $0["uuid"] as? String }
            let gone = missing.compactMap { result.copies[n].ids[$0] }
            if gone.count != missing.count || !Set(gone).isSubset(of: result.consumed.union(renetted)) {
                differ("pcbnew does not find \(missing.count) items of copy \(n + 1) at their place: \(missing.prefix(3))")
            }
        }
        if found.count != result.copies.count { differ("pcbnew checked \(found.count) copies") }
        // (what is no copy's: the panel's own; a footprint by its own id)
        let others = Set(report["others"] as? [String] ?? [])
        if others.subtracting(renetted) != added { differ("pcbnew finds \(others.count) items that are no copy's, \(added.count) added: \(Array(others.symmetricDifference(added).prefix(3)))") }
        // the outline: one piece, of the boards' areas with what the panel adds (the holes' and corners' arcs are
        // made polygons: a little less taken out by each hole)
        let outline = report["outline"] as? [String: Any] ?? [:], sources = report["sources"] as? [[String: Any]] ?? []
        let footprintsDraw = try [board] + (second.map { [$0] } ?? [])
        let fpEdges = try footprintsDraw.contains { try KiCadBoard.read($0).footprints.contains { $0.drawings.contains { $0.layer == "Edge.Cuts" } } }
        if !fpEdges {
            // (a copy whose rounded rectangle the outline took apart, drawn as its sides and arcs: KiCad makes polygons
            // of those otherwise than of the rectangle, its arcs' chords inside them, the rectangle's corners outside)
            let area = result.copies.reduce(0.0) { sum, copy in
                let source = sources[copy.source]
                let rounded = source["rounded"] as? [String: Double] ?? [:]
                let taken = rounded.filter { copy.ids[$0.key].map(result.consumed.contains) == true }.values.reduce(0, +)
                return sum + (source["area"] as? Double ?? 0) - taken
            } + result.addedArea
            let got = outline["area"] as? Double ?? 0
            // (an arc made a polygon within 5 µm of it loses less than that times its length: the mouse bites' and the
            // panel's rounded corners')
            let corners = d.rails == .none ? 0 : min(d.cornerRadius, d.railWidth)
            let slack = 0.002 * Double(result.bites) + 0.005 * 2 * Double.pi * corners + 0.05
            if outline["ok"] as? Bool != true || outline["outlines"] as? Int != 1 || abs(got - area) > slack {
                differ("KiCad's outline of the panel: \(outline), for an area of \(area)")
            } else {
                tally.outlines += 1
            }
        }

        // the design rules check: kicad-cli's of the panel against the port's, and against kicad-cli's of the board
        // (the second board's copies are checked by the first's rules, the panel's: so is the board they are
        // compared with)
        var ruled = [board]
        if let second {
            let file = second.deletingLastPathComponent().appendingPathComponent("second-ruled.kicad_pcb")
            for (from, ext) in [(second, "kicad_pcb"), (board, "kicad_pro"), (board, "kicad_dru")] {
                let to = file.deletingPathExtension().appendingPathExtension(ext)
                try? fm.removeItem(at: to)
                let source = from.deletingPathExtension().appendingPathExtension(ext)
                if fm.fileExists(atPath: source.path) { try fm.copyItem(at: source, to: to) }
            }
            ruled.append(file)
        }
        // (and each copy's board with the copy's own ids: what KiCad's DRC of a board finds goes by its items' ids in
        // places, kicad-cli finding more or fewer clearances on one board with only its ids made new, so a copy is
        // compared with its board as it is with the copy's ids)
        var copyBoards: [URL] = []
        for (n, copy) in result.copies.enumerated() {
            let b = try KiCadBoard.read(ruled[copy.source])
            for item in b.root.items {
                item.walk { node in
                    if node.head == "uuid", let old = node.text(at: 0), let new = copy.ids[old] { node.items[1] = SExpr(string: new) }
                    if node.head == "members" {
                        node.items = [node.items[0]] + node.items.dropFirst().map { m in copy.ids[m.text].map { SExpr(string: $0) } ?? m }
                    }
                }
            }
            // (where the copy is, turned and moved as it is: what KiCad's connectivity joins goes by where items are,
            // two arcs a pad apart joined at one place and not at another, as KiCad's own Move of the board alone shows)
            Panel.transform(b.root.items.filter { BoardItems.heads.contains($0.head ?? "") }, rotation: copy.rotation, about: copy.center,
                            offset: copy.offset, in: b)
            // (and the copy's references, with their suffix: the user's rules can name a footprint by its reference)
            if !suffixes[n].isEmpty {
                for item in b.root.all("footprint") {
                    let fp = KiCadFootprint(item, board: b)
                    fp.setProperty("Reference", fp.reference + suffixes[n])
                }
            }
            let file = panel.deletingLastPathComponent().appendingPathComponent("copy-\(n + 1).kicad_pcb")
            try b.write(to: file)
            for ext in ["kicad_pro", "kicad_dru"] {
                let from = board.deletingPathExtension().appendingPathExtension(ext), to = file.deletingPathExtension().appendingPathExtension(ext)
                try? fm.removeItem(at: to)
                if fm.fileExists(atPath: from.path) { try fm.copyItem(at: from, to: to) }
            }
            copyBoards.append(file)
        }
        try timed("kicad-cli drc") { _ = try ZoneEditingTests.run("drc.py", [panel.path] + ruled.map(\.path) + copyBoards.map(\.path)) }
        guard fm.fileExists(atPath: base.appendingPathExtension("drc").path) else {
            differ("no DRC report of kicad-cli's")
            return
        }
        // (the boards' dimensions, which the port's DRC does not take as silkscreen yet (DRCSilk.boardItems): a
        // panel's rails and tabs can meet one the board has outside its edge)
        let dimensions = Set(ours.root.all("dimension").compactMap { $0.value("uuid") })
        let (summary, _, drcDifferences) = try timed("the port's DRC") { try DRCTests.compare([panel], leavingOut: dimensions) }
        tally.drcBoards += 1
        tally.drcSummaries.append(summary)
        // (a track that collides with several items: where the port's R-tree has it meet another of them first than
        // KiCad's, the short or clearance KiCad reports with one the port reports with another; counted, and named
        // in the summary)
        var drcLeft = drcDifferences
        if let (missing, extra) = DRCTests.lastViolations[panel.path], !missing.isEmpty {
            let copper = ["clearance", "shorting_items", "tracks_crossing", "hole_clearance"]
            func parts(_ key: String) -> (type: String, ids: Set<String>) {
                let words = key.split(separator: " ")
                return (String(words.first ?? ""), Set(words.filter { $0.count == 36 && $0.filter { $0 == "-" }.count == 4 }.map(String.init)))
            }
            var unpaired = extra.map(parts), paired: [String] = []
            for m in missing {
                let a = parts(m)
                if copper.contains(a.type), let i = unpaired.firstIndex(where: { copper.contains($0.type) && !$0.ids.isDisjoint(with: a.ids) }) {
                    unpaired.remove(at: i)
                    paired.append(m)
                }
            }
            if paired.count == missing.count && unpaired.isEmpty {
                tally.portOrder += paired.count
                drcLeft.removeAll { $0.contains("KiCad finds, ours does not") || $0.contains("ours finds, KiCad does not") }
            }
        }
        for difference in drcLeft.prefix(8) { differ("DRC: " + difference) }
        try perCopy(panel: panel, boards: ruled, copyBoards: copyBoards, result: result, suffixes: suffixes, renetted: renetted,
                    panelOutlined: outline["ok"] as? Bool ?? true, tally: &tally, differ: differ)

        // the zones' fills
        if ours.zones.contains(where: { !$0.isRuleArea }) {
            try timed("pcbnew's fills") { _ = try ZoneEditingTests.run("fills.py", [panel.path]) }
            let (fillSummary, fillDifferences) = try timed("the port's fills") { try FillTests.compare([panel]) }
            tally.fillBoards += 1
            tally.fillSummaries.append(fillSummary)
            for difference in fillDifferences.prefix(8) { differ("fills: " + difference) }
        }

        // the fabrication files
        try timed("kicad-cli's files") { _ = try ZoneEditingTests.run("fabrication.py", [panel.path]) }
        guard let reference = FabricationTests.Reference(base.appendingPathExtension("fabrication")) else {
            differ("no fabrication files of kicad-cli's")
            return
        }
        let (files, unsupported) = try timed("the port's files") { try FabricationTests.ours(panel, reference) }
        tally.fabBoards += 1
        var different: [String] = []
        for (fileName, theirs) in reference.files.sorted(by: { $0.key < $1.key }) {
            tally.fabFiles += 1
            tally.fabBytes += theirs.utf8.count
            guard let mine = files[fileName] else {
                different.append("\(fileName) not written")
                continue
            }
            if mine != theirs {
                let a = theirs.split(separator: "\n", omittingEmptySubsequences: false), b = mine.split(separator: "\n", omittingEmptySubsequences: false)
                let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.count, b.count)
                different.append("\(fileName) from line \(line + 1)")
            }
        }
        for fileName in files.keys.sorted() where reference.files[fileName] == nil { different.append("\(fileName) written, not by KiCad") }
        if different.isEmpty {
            tally.fabIdentical += 1
        } else if !unsupported.isEmpty {
            for u in unsupported { tally.notMade[u, default: 0] += 1 }
        } else {
            differ("fabrication files: " + different.joined(separator: "; "))
        }
        // the position file: every copy's parts that the board's own lists, and the panel's fiducials
        let positions = reference.files.first { $0.key.hasSuffix("-positions.csv") }?.value ?? ""
        let listed = positions.split(separator: "\n").count - 1
        var expected = result.fiducials.count
        for copy in result.copies {
            var fab = BoardFabrication()
            fab.version = reference.version
            let source = try fab.read(copy.source == 0 ? board : second!)
            expected += fab.positions(source).split(separator: "\n").count - 1
        }
        tally.positions += listed
        if listed != expected { differ("the position file lists \(listed) parts, the copies' boards and the fiducials \(expected)") }
    }

    /// The checks whose violations name the board's own edge drawings, which a panel's outline takes in
    static let edgeChecks: Set<String> = ["copper_edge_clearance", "silk_edge_clearance", "invalid_outline"]

    /// kicad-cli's DRC of the panel against its DRC of the boards, each copy's with the copy's own ids and references,
    /// where the copy is (a rule can name a footprint by its reference, and what KiCad's DRC finds goes by its items'
    /// ids and places; the second board's by the first's rules, the panel's): a violation between items of one copy is one the board has between the same items, in the same words
    /// (the items and the two nets of a short in any order), and each copy has all of its board's; those of the
    /// board's edge drawings aside (which the panel's outline takes in, cuts and adds to), and the missing connections
    /// (the copies' nets are one net each); a violation of no item (a copper sliver) by how many the panel has. What
    /// a panel cannot have as its boards have it, each counted apart:
    ///
    /// - a check KiCad stopped at its limit of (DRC_ENGINE::IsErrorLimitExceeded), on the panel or a board: which it
    ///   reports first goes by its threads and the items' order, so it is not compared copy by copy (and the copper
    ///   clearance test's four checks together where one of them stopped, as DRCTests takes them);
    /// - copper collisions met in another order: a track's visitor in DRC_TEST_PROVIDER_COPPER_CLEARANCE reports the
    ///   first collision it meets and goes on to the next track, and of two tracks the one with the lower id tests the
    ///   pair; with the other copies' items in its R-tree and the copies' new ids, a copy's track can meet another
    ///   of its neighbours first, or one of another copy's (where the board has copper past its edge), so a copper
    ///   violation the board has and the copy has not, or the copy has and the board has not, of an item with another
    ///   copper violation there, is one met in another order;
    /// - what KiCad may find or not (solder mask bridges its threads find by which way round they try a pair, a track
    ///   dangling or not as KiCad joins two arcs touching one way round and not the other), as the port's DRC of the
    ///   panel, or of the copy's board, knows (DRCTests);
    /// - the silkscreen of references made longer by their suffix, and of texts in copies turned half round (a text
    ///   kept upright is drawn otherwise turned); and silkscreen off the board, which KiCad checks only where it
    ///   meets the board's outline, and a panel's outline reaches past each copy's (or is none KiCad takes, a
    ///   footprint's drawing on Edge.Cuts that does not close, and KiCad then checks it all);
    /// - items not allowed and assertions failed, which name the item and not the area or footprint that makes them:
    ///   in a panel, another copy's area (a keepout past the board's edge), or a rule's that names an area or a
    ///   footprint (intersectsFrontCourtyard('U1')), which each copy has;
    /// - a dangling track or via of the board's that a copy on V-cuts has not: its end at the board's edge can meet
    ///   a neighbour's copper;
    /// - a violation of a track or via of no net that KiCad's connectivity gives the net of another copy's copper it
    ///   reaches (`renetted`);
    /// - a violation the board has found again on the inner layers of a panel with more copper layers than it;
    /// - the suffix taken out of the rules' words ("footprint U12.1 clearance").
    ///
    /// What is left is between copies, or with the panel's own
    static func perCopy(panel: URL, boards: [URL], copyBoards: [URL], result: PanelResult, suffixes: [String], renetted: Set<String>,
                        panelOutlined: Bool, tally: inout Tally, differ: (String) -> Void) throws {
        func read(_ file: URL) throws -> KiCadFabrication.DRCReport {
            try KiCadFabrication.parseDRC(Data(contentsOf: file.deletingPathExtension().appendingPathExtension("drc")))
        }
        let ours = try read(panel), theirReports = try boards.map(read), copyReports = try copyBoards.map(read)
        var owner: [String: (copy: Int, id: String)] = [:]
        for (n, copy) in result.copies.enumerated() { for (old, new) in copy.ids { owner[new] = (n, old) } }
        tally.unconnectedPanel += ours.unconnected.count
        struct Found { var key: String; var type: String; var ids: [String]; var panelIDs: [String] = [] }
        func found(_ v: KiCadFabrication.Violation, _ ids: [String], suffix: String = "") -> Found {
            var text = v.description
            if !suffix.isEmpty {
                text = text.replacingOccurrences(of: "((?:footprint| of) [^ ()']+?)" + NSRegularExpression.escapedPattern(for: suffix) + "([ )])",
                                                 with: "$1$2", options: .regularExpression)
            }
            // (the two nets of a short in the order of its items)
            if let r = text.range(of: #"\(nets (.+) and (.+)\)"#, options: .regularExpression) {
                let inner = text[r].dropFirst("(nets ".count).dropLast()
                if let and = inner.range(of: " and ") {
                    let pair = [String(inner[..<and.lowerBound]), String(inner[and.upperBound...])].sorted()
                    text.replaceSubrange(r, with: "(nets \(pair[0]) and \(pair[1]))")
                }
            }
            return Found(key: "\(v.type) [\(v.severity)] \(text) \(ids.sorted().joined(separator: " "))", type: v.type, ids: ids)
        }
        let copper: Set<String> = ["clearance", "shorting_items", "tracks_crossing", "hole_clearance"]
        let silk: Set<String> = ["silk_overlap", "silk_over_copper", "silk_edge_clearance", "text_height", "text_thickness"]
        var capped = Set<String>()
        for report in [ours] + theirReports + copyReports {
            for (type, n) in Dictionary(report.violations.map { ($0.type, 1) }, uniquingKeysWith: +) where n >= BoardDRC.errorLimit(type) {
                capped.insert(type)
            }
        }
        if !capped.isDisjoint(with: copper) { capped.formUnion(copper) }
        tally.capped.formUnion(capped)
        var inside = [[Found]](repeating: [], count: result.copies.count)
        // (each copy's items in copper collisions with another copy's)
        var meetsOthers = [Set<String>](repeating: [], count: result.copies.count)
        var itemless: [String: Int] = [:]
        for v in ours.violations where !capped.contains(v.type) {
            let owners = v.items.map { owner[$0.uuid] }
            let copies = Set(owners.compactMap { $0?.copy })
            if edgeChecks.contains(v.type) {
                tally.edgePanel += 1
            } else if v.items.isEmpty {
                itemless[v.type, default: 0] += 1
            } else if copies.count == 1, !owners.contains(where: { $0 == nil }), let n = copies.first {
                var f = found(v, owners.map { $0!.id }, suffix: suffixes[n])
                f.panelIDs = v.items.map(\.uuid)
                inside[n].append(f)
            } else {
                tally.between[v.type, default: 0] += 1
                if copper.contains(v.type) { for o in owners { if let o { meetsOthers[o.copy].insert(o.id) } } }
            }
        }
        // (each copy's board's, with the copy's ids, by the board's ids)
        var theirs: [[Found]] = []
        var theirItemless: [String: Int] = [:]
        for report in copyReports {
            let kept = report.violations.filter { !edgeChecks.contains($0.type) && !capped.contains($0.type) }
            let n = theirs.count
            theirs.append(kept.filter { !$0.items.isEmpty }.map { found($0, $0.items.map { owner[$0.uuid]?.id ?? $0.uuid }, suffix: suffixes[n]) })
            for v in kept where v.items.isEmpty { theirItemless[v.type, default: 0] += 1 }
            tally.edgeSource += report.violations.filter { edgeChecks.contains($0.type) }.count
            tally.unconnectedSource += report.unconnected.count
        }
        // (and the panel's own fiducials' and tooling holes' that KiCad names no item of, a rule disallowing their
        // texts, say: those the port's DRC of the panel finds of their items)
        if itemless != theirItemless, let report = DRCTests.lastReports[panel.path] {
            var own = Set<String>()
            for id in result.fiducials + result.toolingHoles {
                guard let node = BoardItems.item(result.board, id) else { continue }
                node.walk { if $0.head == "uuid", let u = $0.text(at: 0) { own.insert(u) } }
            }
            for v in report.violations where itemless[v.type] != nil && !v.items.isEmpty && v.items.allSatisfy(own.contains) {
                theirItemless[v.type, default: 0] += 1
                tally.ownItemless += 1
            }
        }
        if itemless != theirItemless { differ("violations of no item: the panel's \(itemless), its copies' boards' \(theirItemless)") }
        tally.itemless += itemless.values.reduce(0, +)
        // (the boards' texts, and their reference fields)
        var texts: [Set<String>] = [], references: [Set<String>] = []
        for file in boards {
            let board = try KiCadBoard.read(file)
            var t = Set<String>(), r = Set<String>()
            for item in board.root.items {
                item.walk { node in
                    guard ["property", "fp_text", "gr_text", "fp_text_box", "gr_text_box"].contains(node.head ?? ""), let id = node.value("uuid") else { return }
                    t.insert(id)
                    if node.head == "property", node.text(at: 0) == "Reference" { r.insert(id) }
                }
            }
            texts.append(t)
            references.append(r)
        }
        let report = DRCTests.lastReports[panel.path]
        func copperLayers(_ b: KiCadBoard) -> Int { b.root["layers"]?.arguments.filter { $0.text(at: 0)?.hasSuffix(".Cu") == true }.count ?? 0 }
        let panelLayers = copperLayers(result.board)
        let boardLayers = try boards.map { copperLayers(try KiCadBoard.read($0)) }
        for (n, copy) in result.copies.enumerated() {
            func minus(_ a: [Found], _ b: [Found]) -> [Found] {
                var counts: [String: Int] = [:]
                for x in b { counts[x.key, default: 0] += 1 }
                return a.filter { x in
                    if let c = counts[x.key], c > 0 { counts[x.key] = c - 1; return false }
                    return true
                }
            }
            let board = theirs[n]
            var missing = minus(board, inside[n]), extra = minus(inside[n], board)
            func reordered(_ f: Found, among others: [Found]) -> Bool {
                copper.contains(f.type) && (!meetsOthers[n].isDisjoint(with: f.ids)
                    || others.contains { copper.contains($0.type) && $0.key != f.key && !Set($0.ids).isDisjoint(with: f.ids) })
            }
            func drop(_ list: inout [Found], _ counter: inout Int, _ test: (Found) -> Bool) {
                let before = list.count
                list.removeAll(where: test)
                counter += before - list.count
            }
            drop(&missing, &tally.reordered) { reordered($0, among: inside[n]) }
            drop(&extra, &tally.reordered) { reordered($0, among: board) }
            if let report {
                drop(&missing, &tally.unsure) { report.isUnsure($0.type, $0.ids.map { copy.ids[$0] ?? $0 }) }
                drop(&extra, &tally.unsure) { report.isUnsure($0.type, $0.panelIDs) }
            }
            // (and as the port's DRC of the copy's board knows, where some are left: KiCad may find a bridge on the
            // board alone, or not, that it does not find, or does, on the panel)
            if !missing.isEmpty || !extra.isEmpty {
                let pro = copyBoards[n].deletingPathExtension().appendingPathExtension("kicad_pro")
                let drc = BoardDRC(board: try KiCadBoard.read(copyBoards[n]), projectURL: FileManager.default.fileExists(atPath: pro.path) ? pro : nil)
                let alone = drc.runReport()
                drop(&missing, &tally.unsure) { alone.isUnsure($0.type, $0.ids.map { copy.ids[$0] ?? $0 }) }
                drop(&extra, &tally.unsure) { alone.isUnsure($0.type, $0.panelIDs) }
                // (a track or via KiCad may join to another or not, by where they are in its memory, two arcs
                // touching one way round and not the other: whether it dangles, as DRCTests leaves it out)
                let dangling: Set<String> = ["track_dangling", "via_dangling"]
                var ambiguous = Set(drc.buildConnectivity(drc.makeCopper()).ambiguous.flatMap { [$0.0, $0.1] })
                // (on the board alone, and where the copy is on the panel)
                if (missing + extra).contains(where: { dangling.contains($0.type) }) {
                    let pro = panel.deletingPathExtension().appendingPathExtension("kicad_pro")
                    let whole = BoardDRC(board: try KiCadBoard.read(panel), projectURL: FileManager.default.fileExists(atPath: pro.path) ? pro : nil)
                    ambiguous.formUnion(whole.buildConnectivity(whole.makeCopper()).ambiguous.flatMap { [$0.0, $0.1] })
                }
                drop(&missing, &tally.unsure) { dangling.contains($0.type) && !ambiguous.isDisjoint(with: $0.ids.map { copy.ids[$0] ?? $0 }) }
                drop(&extra, &tally.unsure) { dangling.contains($0.type) && !ambiguous.isDisjoint(with: $0.panelIDs) }
                // (silkscreen off the board: KiCad's silk clearance test leaves out an item whose box misses the
                // board's outline's, or whose shape does not meet the outline (DRC_TEST_PROVIDER_SILK_CLEARANCE's
                // visitor), and a panel's outline reaches past each copy's, over the rails, the tabs and the
                // neighbours, so a copy has violations of its board's silkscreen off its edge that the board has not;
                // and where KiCad makes no outline of the panel at all (a footprint's drawing on Edge.Cuts that does
                // not close, the board's own outline KiCad does not take either), it leaves out nothing, an item in a
                // cutout of a copy whose board alone has an outline too)
                if extra.contains(where: { silk.contains($0.type) }) {
                    let boardOutline = drc.boardOutline()
                    var outline: IBox?
                    for chain in boardOutline.polygons.flatMap({ $0 }) {
                        if outline == nil { outline = chain.bbox } else { outline!.merge(chain.bbox) }
                    }
                    let shapes = BoardDRC.SilkOutline(boardOutline)
                    let items = Dictionary(drc.boardItems(drc.makeCopper()).map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
                    func off(_ id: String) -> Bool {
                        guard let item = items[id], let outline else { return false }
                        if !item.bbox.intersects(outline) { return true }
                        guard !panelOutlined, let shapes else { return false }
                        return !(item.shapes + item.maskShapes).contains { shapes.collides($0) }
                    }
                    drop(&extra, &tally.offBoardSilk) { f in silk.contains(f.type) && f.panelIDs.contains(where: off) }
                }
            }
            if !suffixes[n].isEmpty {
                let byReference = { (f: Found) in silk.contains(f.type) && !references[copy.source].isDisjoint(with: f.ids) }
                drop(&missing, &tally.suffixed, byReference)
                drop(&extra, &tally.suffixed, byReference)
            }
            if copy.rotation != 0 {
                let byText = { (f: Found) in silk.contains(f.type) && !texts[copy.source].isDisjoint(with: f.ids) }
                drop(&missing, &tally.turnedTexts, byText)
                drop(&extra, &tally.turnedTexts, byText)
            }
            // (a track or via KiCad gives the net of a neighbour's copper it reaches, by its connectivity)
            drop(&missing, &tally.renetted) { !renetted.isDisjoint(with: $0.ids.map { copy.ids[$0] ?? $0 }) }
            drop(&extra, &tally.renetted) { !renetted.isDisjoint(with: $0.panelIDs) }
            // (a board of fewer copper layers than the panel: its through holes' pads on the panel's inner layers too,
            // a pad's collision found on each)
            if boardLayers[copy.source] < panelLayers {
                let keys = Set(board.map(\.key))
                drop(&extra, &tally.layered) { keys.contains($0.key) }
            }
            // (boards touching along V-cuts: a track's or via's end at the board's edge can meet a neighbour's copper)
            if result.vCuts > 0 {
                drop(&missing, &tally.vCutDangling) { $0.type == "track_dangling" || $0.type == "via_dangling" }
            }
            let byArea = { (f: Found) in (f.type == "items_not_allowed" || f.type == "assertion_failure") && f.ids.count == 1 }
            drop(&missing, &tally.areas, byArea)
            drop(&extra, &tally.areas, byArea)
            tally.inside += 1
            tally.insideViolations += inside[n].count - extra.count
            for m in missing.prefix(3) { differ("copy \(n + 1) has not its board's: \(m.key)") }
            for e in extra.prefix(3) { differ("copy \(n + 1) has, its board has not: \(e.key)") }
        }
    }

    /// A checked panel stored as a fixture: the boards, the panel with its project and rules, its description, and
    /// KiCad's files of it (its own grid's items hashed, its DRC report, fills and fabrication files)
    static func store(_ name: String, folder: URL, panel: URL, second: Bool, description d: PanelDescription,
                      fiducial: (footprint: SExpr, libID: String)?, to fixtures: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fixtures, withIntermediateDirectories: true)
        let stem = panel.deletingPathExtension().lastPathComponent
        let secondName = name + "-second"
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let last = file.lastPathComponent
            let keep = ["kicad_pcb", "kicad_pro", "kicad_dru"].contains(file.pathExtension) && !last.contains(".grid.") && !last.contains(".resaved.") && !last.hasPrefix("second-ruled.")
                || (last.hasPrefix(stem + ".") && ["drc", "fills", "flashing", "fabrication"].contains(file.pathExtension))
            guard keep else { continue }
            let to = fixtures.appendingPathComponent(last.hasPrefix("second.") ? secondName + "." + file.pathExtension : last)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: file, to: to)
        }
        var json: [String: Any] = ["description": d.values]
        if let fiducial { json["fiducial"] = ["lib_id": fiducial.libID, "footprint": fiducial.footprint.formatted()] }
        if second { json["second"] = secondName }
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: fixtures.appendingPathComponent(stem + ".json"))
        let grid = items(try KiCadBoard.read(panel.deletingPathExtension().appendingPathExtension("grid.kicad_pcb"))).map { hash($0.text) }
        let rewritten = (try? JSONSerialization.jsonObject(with: Data(contentsOf: panel.deletingPathExtension().appendingPathExtension("rewritten")))) as? [String] ?? []
        try JSONSerialization.data(withJSONObject: ["items": grid, "rewritten": rewritten], options: [.prettyPrinted]).write(to: fixtures.appendingPathComponent(stem + ".grid"))
    }
}
