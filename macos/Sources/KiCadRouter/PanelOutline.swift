// A panel's own geometry (Panel.swift makes its copies): its outline on Edge.Cuts, the edge of the copies, the rails
// and the tabs together taken as one piece (each copy's straight edges cut where a tab joins them, or let go where a
// neighbour's or a rail's lies on them for a V-cut), the mouse bites' holes, the V-cuts' lines and notes, the
// fiducials and the tooling holes. JSpice's own (KiCad has no panelizer); the outline it makes is checked as KiCad's
// DRC checks a board's (DRCOutline.swift, Outlines.swift).
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

enum PanelOutline {
    /// A straight piece of an outline's drawing; one along an axis can have lengths of it taken out
    struct Side {
        var a: IPoint, b: IPoint
        var cuts: [(lo: Int, hi: Int)] = []

        var isHorizontal: Bool { a.y == b.y && a.x != b.x }
        var isVertical: Bool { a.x == b.x && a.y != b.y }
        /// Where it runs from and to along its axis, and the line it lies on
        var lo: Int { isHorizontal ? min(a.x, b.x) : min(a.y, b.y) }
        var hi: Int { isHorizontal ? max(a.x, b.x) : max(a.y, b.y) }
        var line: Int { isHorizontal ? a.y : a.x }

        /// What is left of it
        var pieces: [(IPoint, IPoint)] {
            guard !cuts.isEmpty else { return [(a, b)] }
            var out: [(IPoint, IPoint)] = []
            var from = lo
            let horizontal = isHorizontal
            func add(_ p: Int, _ q: Int) {
                guard q > p else { return }
                out.append(horizontal ? (IPoint(p, a.y), IPoint(q, a.y)) : (IPoint(a.x, p), IPoint(a.x, q)))
            }
            for cut in cuts.sorted(by: { $0.lo < $1.lo }) {
                add(from, min(cut.lo, hi))
                from = max(from, cut.hi)
            }
            add(from, hi)
            return out
        }
    }

    /// A drawing on Edge.Cuts taken apart into its sides (a line, a rectangle, a polygon), or the rails' own
    struct Drawing {
        /// The copy's drawing on the panel (nil: the rails')
        var node: SExpr?
        /// The copy it is of, or -1
        var owner: Int
        var sides: [Side]
        /// A rounded rectangle's corners (start, middle, end), drawn when it is taken apart
        var arcs: [(IPoint, IPoint, IPoint)] = []
        var stroke: SExpr

        var isCut: Bool { sides.contains { !$0.cuts.isEmpty } }
    }

    enum Edge { case top, bottom, left, right }

    static func stroke(_ width: Double) -> SExpr { SExpr("stroke", SExpr("width", width), SExpr("type", Keyword("default"))) }

    static func xy(_ head: String, _ p: IPoint) -> SExpr { SExpr(head, Panel.mm(p.x), Panel.mm(p.y)) }

    static func line(_ a: IPoint, _ b: IPoint, stroke: SExpr, layer: String = "Edge.Cuts") -> SExpr {
        SExpr("gr_line", xy("start", a), xy("end", b), stroke.copy(), SExpr("layer", layer), SExpr("uuid", KiCadBoard.newUUID()))
    }

    static func arc(_ a: (IPoint, IPoint, IPoint), stroke: SExpr) -> SExpr {
        SExpr("gr_arc", xy("start", a.0), xy("mid", a.1), xy("end", a.2), stroke.copy(), SExpr("layer", "Edge.Cuts"),
              SExpr("uuid", KiCadBoard.newUUID()))
    }

    static func circle(_ c: IPoint, radius: Int, stroke: SExpr) -> SExpr {
        SExpr("gr_circle", xy("center", c), xy("end", IPoint(c.x + radius, c.y)), stroke.copy(), SExpr("fill", Keyword("no")),
              SExpr("layer", "Edge.Cuts"), SExpr("uuid", KiCadBoard.newUUID()))
    }

    /// A rectangle's sides, and the arcs of its corners rounded by `radius` (those of `rounded`: top left, top right,
    /// bottom right, bottom left)
    static func rectangle(_ box: IBox, radius r: Int, rounded: [Bool] = [true, true, true, true]) -> (sides: [Side], arcs: [(IPoint, IPoint, IPoint)]) {
        let (x0, y0, x1, y1) = (box.minX, box.minY, box.maxX, box.maxY)
        let c = rounded.map { $0 ? r : 0 }
        // (the middle of a quarter circle: r (1 - 1/√2) in from the corner both ways)
        let q = KiMath.round(Double(r) * 0.5.squareRoot())
        var sides = [Side(a: IPoint(x0 + c[0], y0), b: IPoint(x1 - c[1], y0)), Side(a: IPoint(x1, y0 + c[1]), b: IPoint(x1, y1 - c[2])),
                     Side(a: IPoint(x1 - c[2], y1), b: IPoint(x0 + c[3], y1)), Side(a: IPoint(x0, y1 - c[3]), b: IPoint(x0, y0 + c[0]))]
        sides.removeAll { $0.a == $0.b }
        var arcs: [(IPoint, IPoint, IPoint)] = []
        if r > 0 {
            if rounded[0] { arcs.append((IPoint(x0, y0 + r), IPoint(x0 + r - q, y0 + r - q), IPoint(x0 + r, y0))) }
            if rounded[1] { arcs.append((IPoint(x1 - r, y0), IPoint(x1 - r + q, y0 + r - q), IPoint(x1, y0 + r))) }
            if rounded[2] { arcs.append((IPoint(x1, y1 - r), IPoint(x1 - r + q, y1 - r + q), IPoint(x1 - r, y1))) }
            if rounded[3] { arcs.append((IPoint(x0 + r, y1), IPoint(x0 + r - q, y1 - r + q), IPoint(x0, y1 - r))) }
        }
        return (sides, arcs)
    }

    /// A copy's drawing on Edge.Cuts taken apart, if it is one of straight sides: a line, a rectangle (its corners
    /// rounded or not), a polygon of points
    static func drawing(_ node: SExpr, owner: Int) -> Drawing? {
        guard node.value("layer") == "Edge.Cuts" else { return nil }
        let stroke = node["stroke"]?.copy() ?? Self.stroke(node["width"]?.number(at: 0) ?? 0.1)
        switch node.head ?? "" {
        case "gr_line":
            guard let s = node["start"], let e = node["end"] else { return nil }
            return Drawing(node: node, owner: owner, sides: [Side(a: BoardWorld.point(s), b: BoardWorld.point(e))], stroke: stroke)
        case "gr_rect":
            guard let s = node["start"], let e = node["end"] else { return nil }
            let box = IBox(BoardWorld.point(s), BoardWorld.point(e))
            guard box.width > 0, box.height > 0 else { return nil }
            // (SetCornerRadius: no more than half the shorter side)
            let r = node["radius"].map { max(0, min(BoardWorld.iu($0, 0), min(box.width, box.height) / 2)) } ?? 0
            let (sides, arcs) = rectangle(box, radius: r)
            return Drawing(node: node, owner: owner, sides: sides, arcs: arcs, stroke: stroke)
        case "gr_poly":
            let pts = node["pts"]?.arguments ?? []
            guard pts.count >= 3, pts.allSatisfy({ $0.head == "xy" }), node.all("pts").count == 1 else { return nil }
            var points = pts.map { BoardWorld.point($0) }
            if points.first == points.last { points.removeLast() }
            let sides = points.indices.map { Side(a: points[$0], b: points[($0 + 1) % points.count]) }.filter { $0.a != $0.b }
            return Drawing(node: node, owner: owner, sides: sides, stroke: stroke)
        default:
            return nil
        }
    }

    /// The sides of `owner`'s drawings that lie along an edge of `box`
    static func boundary(_ drawings: [Drawing], owner: Int, box: IBox, _ edge: Edge) -> [(d: Int, s: Int)] {
        var out: [(d: Int, s: Int)] = []
        for (di, drawing) in drawings.enumerated() where drawing.owner == owner {
            for (si, side) in drawing.sides.enumerated() {
                switch edge {
                case .top: if side.isHorizontal && side.line == box.minY { out.append((di, si)) }
                case .bottom: if side.isHorizontal && side.line == box.maxY { out.append((di, si)) }
                case .left: if side.isVertical && side.line == box.minX { out.append((di, si)) }
                case .right: if side.isVertical && side.line == box.maxX { out.append((di, si)) }
                }
            }
        }
        return out
    }

    /// Two lots of sides facing each other across a gap (or lying on each other): `a` above or left of `b`
    struct Facing {
        var a: [(d: Int, s: Int)], b: [(d: Int, s: Int)]
        var ownerA: Int, ownerB: Int
        /// Whether the sides are horizontal (the one above the other)
        var horizontal: Bool
        var lineA: Int, lineB: Int
        /// The length along them both boards have
        var lo: Int, hi: Int
    }

    // MARK: - The outline

    /// The panel's outline made of the copies' edges, the rails and the tabs: `result`'s board given its drawings,
    /// and its box, tabs, bites and V-cuts counted
    static func build(_ result: inout PanelResult, description d: PanelDescription, grid: IBox, copyItems: [[SExpr]],
                      edgeWidth: Double) throws {
        let panel = result.board
        let gap = Panel.nm(d.spacing), rw = d.rails == .none ? 0 : Panel.nm(d.railWidth)
        let made = stroke(edgeWidth)
        var drawings: [Drawing] = []
        for (i, items) in copyItems.enumerated() {
            for item in items { if let drawing = drawing(item, owner: i) { drawings.append(drawing) } }
        }

        // the rails: rectangles above and below the boards, left and right of them, or a frame round them
        let vertical = d.rails == .topBottom || d.rails == .frame, horizontal = d.rails == .leftRight || d.rails == .frame
        var box = grid
        if vertical { box.minY -= gap + rw; box.maxY += gap + rw }
        if horizontal { box.minX -= gap + rw; box.maxX += gap + rw }
        result.box = box
        let cr = d.rails == .none ? 0 : min(Panel.nm(d.cornerRadius), rw, box.width / 2, box.height / 2)
        var railSides: [Edge: (d: Int, s: Int)] = [:]
        var corners: [(IPoint, IPoint, IPoint)] = []
        var area = 0.0
        func mm2(_ w: Int, _ h: Int) -> Double { Panel.mm(w) * Panel.mm(h) }
        /// A rail's rectangle, its corners rounded where they are the panel's; the side of it facing the boards
        func rail(_ r: IBox, rounded: [Bool], facing: Edge) {
            let (sides, arcs) = rectangle(r, radius: cr, rounded: rounded)
            drawings.append(Drawing(node: nil, owner: -1, sides: sides, arcs: arcs, stroke: made))
            corners += arcs
            area += mm2(r.width, r.height) - Double(arcs.count) * (1 - Double.pi / 4) * Panel.mm(cr) * Panel.mm(cr)
            let inner: (Side) -> Bool
            switch facing {
            case .top: inner = { $0.isHorizontal && $0.line == r.maxY }
            case .bottom: inner = { $0.isHorizontal && $0.line == r.minY }
            case .left: inner = { $0.isVertical && $0.line == r.maxX }
            case .right: inner = { $0.isVertical && $0.line == r.minX }
            }
            if let s = sides.firstIndex(where: inner) { railSides[facing] = (drawings.count - 1, s) }
        }
        switch d.rails {
        case .none:
            break
        case .topBottom:
            rail(IBox(minX: box.minX, minY: box.minY, maxX: box.maxX, maxY: box.minY + rw), rounded: [true, true, false, false], facing: .top)
            rail(IBox(minX: box.minX, minY: box.maxY - rw, maxX: box.maxX, maxY: box.maxY), rounded: [false, false, true, true], facing: .bottom)
        case .leftRight:
            rail(IBox(minX: box.minX, minY: box.minY, maxX: box.minX + rw, maxY: box.maxY), rounded: [true, false, false, true], facing: .left)
            rail(IBox(minX: box.maxX - rw, minY: box.minY, maxX: box.maxX, maxY: box.maxY), rounded: [false, true, true, false], facing: .right)
        case .frame:
            let (outer, arcs) = rectangle(box, radius: cr)
            drawings.append(Drawing(node: nil, owner: -1, sides: outer, arcs: arcs, stroke: made))
            corners += arcs
            let window = grid.inflated(gap)
            let (inner, _) = rectangle(window, radius: 0)
            drawings.append(Drawing(node: nil, owner: -1, sides: inner, stroke: made))
            let di = drawings.count - 1
            // (rectangle's sides: top, right, bottom, left)
            railSides = [.top: (di, 0), .right: (di, 1), .bottom: (di, 2), .left: (di, 3)]
            area += mm2(box.width, box.height) - 4 * (1 - Double.pi / 4) * Panel.mm(cr) * Panel.mm(cr) - mm2(window.width, window.height)
        }

        // what faces what: each copy's edge and its neighbour's below and to its right, or a rail's
        var facings: [Facing] = []
        let copies = result.copies
        func index(_ r: Int, _ c: Int) -> Int { r * d.columns + c }
        for (i, copy) in copies.enumerated() {
            let b = copy.box
            if copy.row + 1 < d.rows {
                let j = index(copy.row + 1, copy.column), o = copies[j].box
                facings.append(Facing(a: boundary(drawings, owner: i, box: b, .bottom), b: boundary(drawings, owner: j, box: o, .top),
                                      ownerA: i, ownerB: j, horizontal: true, lineA: b.maxY, lineB: o.minY,
                                      lo: max(b.minX, o.minX), hi: min(b.maxX, o.maxX)))
            } else if let side = railSides[.bottom] {
                facings.append(Facing(a: boundary(drawings, owner: i, box: b, .bottom), b: [side], ownerA: i, ownerB: -1,
                                      horizontal: true, lineA: b.maxY, lineB: drawings[side.d].sides[side.s].line, lo: b.minX, hi: b.maxX))
            }
            if copy.row == 0, let side = railSides[.top] {
                facings.append(Facing(a: [side], b: boundary(drawings, owner: i, box: b, .top), ownerA: -1, ownerB: i,
                                      horizontal: true, lineA: drawings[side.d].sides[side.s].line, lineB: b.minY, lo: b.minX, hi: b.maxX))
            }
            if copy.column + 1 < d.columns {
                let j = index(copy.row, copy.column + 1), o = copies[j].box
                facings.append(Facing(a: boundary(drawings, owner: i, box: b, .right), b: boundary(drawings, owner: j, box: o, .left),
                                      ownerA: i, ownerB: j, horizontal: false, lineA: b.maxX, lineB: o.minX,
                                      lo: max(b.minY, o.minY), hi: min(b.maxY, o.maxY)))
            } else if let side = railSides[.right] {
                facings.append(Facing(a: boundary(drawings, owner: i, box: b, .right), b: [side], ownerA: i, ownerB: -1,
                                      horizontal: false, lineA: b.maxX, lineB: drawings[side.d].sides[side.s].line, lo: b.minY, hi: b.maxY))
            }
            if copy.column == 0, let side = railSides[.left] {
                facings.append(Facing(a: [side], b: boundary(drawings, owner: i, box: b, .left), ownerA: -1, ownerB: i,
                                      horizontal: false, lineA: drawings[side.d].sides[side.s].line, lineB: b.minX, lo: b.minY, hi: b.maxY))
            }
        }

        var lines: [(a: IPoint, b: IPoint, stroke: SExpr, node: SExpr?, owner: Int)] = []
        var holes: [IPoint] = []
        var vCuts: [(horizontal: Bool, at: Int)] = []
        let half = Panel.nm(d.tabWidth) / 2
        let biteRadius = Panel.nm(d.biteDiameter) / 2
        let keepOff = Panel.nm(0.5)
        for f in facings {
            // the lengths both have a straight edge along
            var common: [(lo: Int, hi: Int, a: (d: Int, s: Int), b: (d: Int, s: Int))] = []
            for a in f.a {
                for b in f.b {
                    let sa = drawings[a.d].sides[a.s], sb = drawings[b.d].sides[b.s]
                    let lo = max(sa.lo, sb.lo), hi = min(sa.hi, sb.hi)
                    if hi > lo { common.append((lo, hi, a, b)) }
                }
            }
            common.sort { $0.lo < $1.lo }
            if d.separation == .vCuts {
                // edges on each other: what both have is inside the panel, and gone
                guard f.lineA == f.lineB else { continue }
                for c in common {
                    drawings[c.a.d].sides[c.a.s].cuts.append((c.lo, c.hi))
                    drawings[c.b.d].sides[c.b.s].cuts.append((c.lo, c.hi))
                }
                if !common.isEmpty && !vCuts.contains(where: { $0.horizontal == f.horizontal && $0.at == f.lineA }) {
                    vCuts.append((f.horizontal, f.lineA))
                }
                continue
            }
            // tabs: spread along the length both boards have, each moved to the nearest place with a straight edge
            // on both sides for all its width
            guard f.hi > f.lo, f.lineB > f.lineA else { continue }
            let length = f.hi - f.lo
            let count = d.tabCount > 0 ? d.tabCount : max(1, Int((Panel.mm(length) / d.tabSpacing).rounded(.up)))
            var placed: [Int] = []
            for k in 0..<count {
                let wanted = f.lo + length * (2 * k + 1) / (2 * count)
                var best: (at: Int, c: Int)?
                for (ci, c) in common.enumerated() {
                    let lo = c.lo + half + keepOff, hi = c.hi - half - keepOff
                    guard hi >= lo else { continue }
                    let at = min(max(wanted, lo), hi)
                    if best == nil || abs(at - wanted) < abs(best!.at - wanted) { best = (at, ci) }
                }
                guard let best, !placed.contains(where: { abs($0 - best.at) < 2 * half + max(gap, keepOff) }) else {
                    let who = [f.ownerA, f.ownerB].filter { $0 >= 0 }.map { "\(copies[$0].row + 1), \(copies[$0].column + 1)" }.joined(separator: " and ")
                    result.notes.append("No straight edge for a tab \(f.horizontal ? "below" : "right of") the board at \(who)")
                    continue
                }
                placed.append(best.at)
                let c = common[best.c]
                let (lo, hi) = (best.at - half, best.at + half)
                drawings[c.a.d].sides[c.a.s].cuts.append((lo, hi))
                drawings[c.b.d].sides[c.b.s].cuts.append((lo, hi))
                for t in [lo, hi] {
                    lines.append(f.horizontal ? (IPoint(t, f.lineA), IPoint(t, f.lineB), made, nil, -1) : (IPoint(f.lineA, t), IPoint(f.lineB, t), made, nil, -1))
                }
                result.tabs += 1
                area += mm2(hi - lo, f.lineB - f.lineA)
                for owner in [f.ownerA, f.ownerB] where owner >= 0 { result.copies[owner].tabs += 1 }
                // the mouse bites: holes along the board's edge (set back into it), as many as keep their pitch,
                // the same web left at the tab's ends as between them
                let width = hi - lo, diameter = 2 * biteRadius
                let n = (width - (Panel.nm(d.bitePitch) - diameter)) / Panel.nm(d.bitePitch)
                guard n > 0 else { continue }
                let setback = Panel.nm(d.biteSetback)
                for (owner, at) in [(f.ownerA, f.lineA - setback), (f.ownerB, f.lineB + setback)] where owner >= 0 {
                    for h in 0..<n {
                        // (the h-th of n holes with n + 1 equal webs across the width)
                        let along = lo + (2 * (h + 1) * width + (2 * h + 1 - n) * diameter) / (2 * (n + 1))
                        holes.append(f.horizontal ? IPoint(along, at) : IPoint(at, along))
                    }
                }
            }
        }
        if d.separation == .mouseBites, let loose = result.copies.first(where: { $0.tabs == 0 }) {
            throw PanelError.noTabs("The board at row \(loose.row + 1), column \(loose.column + 1) has no straight edge facing a neighbour or a rail for a tab to hold it by")
        }

        // what is left: a drawing nothing was taken from stays as it is; one cut is drawn again as its pieces
        var arcs: [(arc: (IPoint, IPoint, IPoint), stroke: SExpr)] = []
        for drawing in drawings {
            if let node = drawing.node, !drawing.isCut {
                // (a line along its copy's box may yet be joined to a neighbour's)
                let side = drawing.sides[0]
                if node.head == "gr_line", side.isHorizontal || side.isVertical { lines.append((side.a, side.b, drawing.stroke, node, drawing.owner)) }
                continue
            }
            if let node = drawing.node {
                panel.root.remove(node)
                if let id = node.value("uuid") { result.consumed.insert(id) }
            }
            for side in drawing.sides { for piece in side.pieces { lines.append((piece.0, piece.1, drawing.stroke, nil, drawing.owner)) } }
            for a in drawing.arcs { arcs.append((a, drawing.stroke)) }
        }
        // (how many ends of the outline's drawings meet at each point: lines along one line are joined where just the
        // two of them meet)
        var ends: [IPoint: Int] = [:]
        for l in lines { ends[l.a, default: 0] += 1; ends[l.b, default: 0] += 1 }
        for a in arcs { ends[a.arc.0, default: 0] += 1; ends[a.arc.2, default: 0] += 1 }
        let others = panel.root.items.filter { $0.value("layer") == "Edge.Cuts" && ($0.head == "gr_arc" || $0.head == "gr_line" || $0.head == "gr_curve") }
        for node in others where !lines.contains(where: { $0.node === node }) {
            if node.head == "gr_curve" {
                let pts = (node["pts"]?.arguments ?? []).filter { $0.head == "xy" }.map { BoardWorld.point($0) }
                if let first = pts.first, let last = pts.last { ends[first, default: 0] += 1; ends[last, default: 0] += 1 }
            } else {
                ends[BoardWorld.point(node["start"]), default: 0] += 1
                ends[BoardWorld.point(node["end"]), default: 0] += 1
            }
        }
        struct Run { var lo: Int, hi: Int; var stroke: SExpr; var nodes: [SExpr]; var count: Int; var owners: Set<Int> }
        var groups: [String: [Int]] = [:]
        var order: [String] = []
        for (i, l) in lines.enumerated() {
            let horizontal = l.a.y == l.b.y
            let key = "\(horizontal ? "h" : "v") \(horizontal ? l.a.y : l.a.x)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(i)
        }
        var outline: [SExpr] = []
        var rim: [(a: IPoint, b: IPoint, node: SExpr)] = []
        for key in order {
            let horizontal = key.hasPrefix("h")
            func span(_ i: Int) -> (lo: Int, hi: Int) {
                let l = lines[i]
                return horizontal ? (min(l.a.x, l.b.x), max(l.a.x, l.b.x)) : (min(l.a.y, l.b.y), max(l.a.y, l.b.y))
            }
            let at = horizontal ? lines[groups[key]![0]].a.y : lines[groups[key]![0]].a.x
            var runs: [Run] = []
            for i in groups[key]!.sorted(by: { span($0).lo < span($1).lo }) {
                let s = span(i)
                let joint = horizontal ? IPoint(s.lo, at) : IPoint(at, s.lo)
                if var last = runs.last, last.hi == s.lo, ends[joint] == 2 {
                    last.hi = s.hi
                    last.count += 1
                    last.owners.insert(lines[i].owner)
                    if let node = lines[i].node { last.nodes.append(node) }
                    runs[runs.count - 1] = last
                } else {
                    runs.append(Run(lo: s.lo, hi: s.hi, stroke: lines[i].stroke, nodes: lines[i].node.map { [$0] } ?? [], count: 1, owners: [lines[i].owner]))
                }
            }
            for run in runs {
                // (a copy's own lines with nothing of the panel's or of a neighbour's joined to them: left as they are)
                if run.nodes.count == run.count, run.owners.count == 1 { continue }
                for node in run.nodes {
                    panel.root.remove(node)
                    if let id = node.value("uuid") { result.consumed.insert(id) }
                }
                let a = horizontal ? IPoint(run.lo, at) : IPoint(at, run.lo), b = horizontal ? IPoint(run.hi, at) : IPoint(at, run.hi)
                let node = line(a, b, stroke: run.stroke)
                outline.append(node)
                rim.append((a, b, node))
            }
        }
        var arcNodes = arcs.map { (arc: $0.arc, node: arc($0.arc, stroke: $0.stroke)) }
        // the panel's edge a whole rectangle (its corners rounded or not): drawn as one
        let r = corners.count == 4 ? cr : 0
        let whole = [(IPoint(box.minX + r, box.minY), IPoint(box.maxX - r, box.minY)), (IPoint(box.minX + r, box.maxY), IPoint(box.maxX - r, box.maxY)),
                     (IPoint(box.minX, box.minY + r), IPoint(box.minX, box.maxY - r)), (IPoint(box.maxX, box.minY + r), IPoint(box.maxX, box.maxY - r))]
        let sides = whole.compactMap { w in rim.first { $0.a == w.0 && $0.b == w.1 } }
        let cornerNodes = corners.compactMap { c in arcNodes.first { $0.arc.0 == c.0 && $0.arc.2 == c.2 } }
        let boundaryLines = rim.filter { l in
            (l.a.y == l.b.y && (l.a.y == box.minY || l.a.y == box.maxY)) || (l.a.x == l.b.x && (l.a.x == box.minX || l.a.x == box.maxX))
        }
        if sides.count == 4, boundaryLines.count == 4, r == 0 || cornerNodes.count == 4 {
            outline.removeAll { node in sides.contains { $0.node === node } }
            if r > 0 { arcNodes.removeAll { a in cornerNodes.contains { $0.node === a.node } } }
            let rect = SExpr("gr_rect", xy("start", IPoint(box.minX, box.minY)), xy("end", IPoint(box.maxX, box.maxY)))
            if r > 0 { rect.items.append(SExpr("radius", Panel.mm(r))) }
            rect.items += [sides[0].node["stroke"]!.copy(), SExpr("fill", Keyword("no")), SExpr("layer", "Edge.Cuts"), SExpr("uuid", KiCadBoard.newUUID())]
            outline.append(rect)
        }
        outline += arcNodes.map(\.node)
        for hole in holes { outline.append(circle(hole, radius: biteRadius, stroke: made)) }
        result.bites = holes.count
        area -= Double(holes.count) * Double.pi * Panel.mm(biteRadius) * Panel.mm(biteRadius)
        result.addedArea = area
        for node in outline {
            panel.addDrawing(node)
            if let id = node.value("uuid") { result.outline.insert(id) }
        }
        result.vCuts = vCuts.count
        result.vCutLines = vCuts
    }

    // MARK: - What goes on the panel

    /// A fiducial built where KiCad's library is not to hand: a bare copper dot in a solder mask opening, as the
    /// library's Fiducial_1mm_Mask2mm is
    static func fiducialFootprint(copper: Double, mask: Double) -> SExpr {
        let f = KiCadNumber.format
        let name = "Fiducial_\(f(copper))mm_Mask\(f(mask))mm"
        let text = """
        (footprint "\(name)" (layer "F.Cu")
          (descr "Fiducial, circular marking, \(f(copper))mm bare copper, \(f(mask))mm soldermask opening")
          (tags "fiducial")
          (property "Reference" "REF**" (at 0 \(f(-(mask / 2 + 0.95))) 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))
          (property "Value" "\(name)" (at 0 \(f(mask / 2 + 0.95)) 0) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))
          (attr smd exclude_from_bom)
          (duplicate_pad_numbers_are_jumpers no)
          (fp_circle (center 0 0) (end \(f(mask / 2 + 0.25)) 0) (stroke (width 0.05) (type solid)) (fill no) (layer "F.CrtYd"))
          (fp_circle (center 0 0) (end \(f(mask / 2)) 0) (stroke (width 0.1) (type solid)) (fill no) (layer "F.Fab"))
          (pad "" smd circle (at 0 0) (size \(f(copper)) \(f(copper))) (property pad_prop_fiducial_glob) (layers "F.Cu" "F.Mask")
            (solder_mask_margin \(f((mask - copper) / 2))) (clearance \(f((mask - copper) / 2 + 0.1))))
          (embedded_fonts no))
        """
        return (try? SExpr.parse(text)) ?? SExpr("footprint", name)
    }

    /// A tooling hole: an unplated hole of `diameter` with a courtyard round it
    static func toolingHoleFootprint(diameter: Double) -> SExpr {
        let f = KiCadNumber.format
        let name = "ToolingHole_\(f(diameter))mm"
        let text = """
        (footprint "\(name)" (layer "F.Cu")
          (descr "Tooling hole \(f(diameter))mm, not plated")
          (tags "tooling hole")
          (property "Reference" "REF**" (at 0 \(f(-(diameter / 2 + 1))) 0) (layer "F.SilkS") (hide yes) (effects (font (size 1 1) (thickness 0.15))))
          (property "Value" "\(name)" (at 0 \(f(diameter / 2 + 1)) 0) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))
          (attr exclude_from_pos_files exclude_from_bom)
          (duplicate_pad_numbers_are_jumpers no)
          (fp_circle (center 0 0) (end \(f(diameter / 2 + 0.25)) 0) (stroke (width 0.05) (type solid)) (fill no) (layer "F.CrtYd"))
          (pad "" np_thru_hole circle (at 0 0) (size \(f(diameter)) \(f(diameter))) (drill \(f(diameter))) (layers "*.Cu" "*.Mask"))
          (embedded_fonts no))
        """
        return (try? SExpr.parse(text)) ?? SExpr("footprint", name)
    }

    /// How far the V-cuts' lines run past the panel's edge, where their notes are (nm)
    static let vCutOverhang = 3_000_000

    /// The V-cuts' lines and notes, the fiducials and the tooling holes
    static func furnish(_ result: inout PanelResult, description d: PanelDescription, fiducial: (footprint: SExpr, libID: String)?) throws {
        let panel = result.board
        let box = result.box
        // the V-cuts: a line right across the panel on each, a little past its edges, and a note at its end
        let pen = stroke(0.1)
        for cut in result.vCutLines {
            let a = cut.horizontal ? IPoint(box.minX - vCutOverhang, cut.at) : IPoint(cut.at, box.minY - vCutOverhang)
            let b = cut.horizontal ? IPoint(box.maxX + vCutOverhang, cut.at) : IPoint(cut.at, box.maxY + vCutOverhang)
            let mark = line(a, b, stroke: pen, layer: d.vCutLayer)
            panel.addDrawing(mark)
            result.marks.insert(mark.value("uuid") ?? "")
            guard !d.vCutText.isEmpty else { continue }
            // (read from the line's end outwards: to the right of a line across, up from a line down)
            let at = cut.horizontal ? IPoint(b.x + 500_000, b.y) : IPoint(a.x, a.y - 500_000)
            let note = SExpr("gr_text", d.vCutText, SExpr("at", Panel.mm(at.x), Panel.mm(at.y), cut.horizontal ? 0.0 : 90.0),
                             SExpr("layer", d.vCutLayer), SExpr("uuid", KiCadBoard.newUUID()),
                             SExpr("effects", SExpr("font", SExpr("size", 1.0, 1.0), SExpr("thickness", 0.15)), SExpr("justify", Keyword("left"))))
            panel.addDrawing(note)
            result.marks.insert(note.value("uuid") ?? "")
        }
        guard d.fiducials || d.toolingHoleDiameter > 0 else { return }
        guard d.rails != .none else {
            result.notes.append("No rails for the fiducials and tooling holes to go on")
            return
        }
        // along the rails above and below (or left and right): a tooling hole in each corner, the fiducials next to
        // three of them
        let rw = Panel.nm(d.railWidth), cr = min(Panel.nm(d.cornerRadius), rw)
        let along = d.rails != .leftRight
        let length = along ? box.width : box.height
        let holeAt = max(rw / 2, cr)
        let tooling = Panel.nm(d.toolingHoleDiameter), mask = Panel.nm(d.fiducialMask)
        let fiducialAt = d.toolingHoleDiameter > 0 ? holeAt + tooling / 2 + mask / 2 + Panel.nm(1) : max(holeAt, mask / 2 + Panel.nm(0.5))
        /// The point `u` along the rails from the panel's start (or back from its end), in the middle of the first
        /// rail or the last
        func point(_ u: Int, fromEnd: Bool, last: Bool) -> KiCadPoint {
            let p: IPoint
            if along {
                p = IPoint(fromEnd ? box.maxX - u : box.minX + u, last ? box.maxY - rw / 2 : box.minY + rw / 2)
            } else {
                p = IPoint(last ? box.maxX - rw / 2 : box.minX + rw / 2, fromEnd ? box.maxY - u : box.minY + u)
            }
            return KiCadPoint(Panel.mm(p.x), Panel.mm(p.y))
        }
        func place(_ footprint: SExpr, libID: String, reference: String, value: String, at: KiCadPoint) -> String {
            let node = KiCadFootprintLibrary.placeable(footprint.copy(), libID: libID, reference: reference, value: value, at: at)
            panel.add(node)
            KiCadFootprint(node, board: panel).attributes.insert("board_only")
            return node.value("uuid") ?? ""
        }
        if d.toolingHoleDiameter > 0 {
            guard length >= 2 * holeAt + tooling + Panel.nm(1) else { throw PanelError.description("the rails are too short for the tooling holes") }
            let footprint = toolingHoleFootprint(diameter: d.toolingHoleDiameter)
            let name = footprint.text(at: 0) ?? "ToolingHole"
            for (n, (fromEnd, last)) in [(false, false), (true, false), (true, true), (false, true)].enumerated() {
                result.toolingHoles.append(place(footprint, libID: name, reference: "TH\(n + 1)", value: name, at: point(holeAt, fromEnd: fromEnd, last: last)))
            }
        }
        if d.fiducials {
            guard length >= 2 * fiducialAt + mask + Panel.nm(1) else { throw PanelError.description("the rails are too short for the fiducials") }
            let built = fiducialFootprint(copper: d.fiducialCopper, mask: d.fiducialMask)
            let footprint = fiducial?.footprint ?? built
            let libID = fiducial?.libID ?? (built.text(at: 0) ?? "Fiducial")
            let value = KiCadFootprintLibrary.split(libID)?.name ?? libID
            // (three, so that the panel turned round is told from the panel: both ends of the last rail, and the
            // start of the first)
            for (n, (fromEnd, last)) in [(false, true), (true, true), (false, false)].enumerated() {
                result.fiducials.append(place(footprint, libID: libID, reference: "FID\(n + 1)", value: value, at: point(fiducialAt, fromEnd: fromEnd, last: last)))
            }
        }
    }

    // MARK: - The check

    /// The panel's outline as KiCad's DRC checks a board's: closed, not crossing itself, and one piece
    static func check(_ result: PanelResult, description d: PanelDescription) throws {
        let drc = BoardDRC(board: result.board.copy())
        // (the board's own drawings: what the copies' footprints draw on Edge.Cuts is as their boards have it)
        let cuts = drc.edgeCuts().filter { $0.footprint == nil }
        var errors: [BoardDRC.OutlineError] = []
        let tested = drc.testBoardOutlinesGraphicItems(cuts, &errors)
        let built = drc.buildBoardPolygonOutlines(cuts, &errors)
        guard tested, built, errors.isEmpty else {
            let detail = errors.first.map { $0.0 } ?? "its edges do not close"
            throw PanelError.invalidOutline("The panel's outline is not one KiCad takes: \(detail). The boards' own outlines may not suit this panel")
        }
        var outlines = PolySet()
        var none: [BoardDRC.OutlineError]?
        _ = drc.buildBoardPolygonOutlines(cuts, maxError: BoardWorld.iuMM(0.005), &outlines, &none)
        // (simplified, as BOARD::GetBoardPolygonOutlines leaves it: a notch where rounded corners meet, a hole)
        outlines.simplify()
        guard outlines.outlineCount == 1 else {
            throw PanelError.invalidOutline("The boards do not hold together as one panel (\(outlines.outlineCount) pieces): "
                                            + (d.separation == .vCuts ? "for V-cuts their edges have to lie on each other" : "a board has nothing to hold it"))
        }
    }
}
