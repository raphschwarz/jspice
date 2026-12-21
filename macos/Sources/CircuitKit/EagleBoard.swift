import Foundation
import KiCadKit

/// Eagle's board (.brd, the XML Eagle has written since version 6), as a KiCad board linked to the circuit imported
/// from its schematic (EagleSchematic): each of Eagle's elements a footprint of Eagle's own package, where Eagle has
/// it, on its side, turned as it is, linked to the schematic part it stands for as KiCad links them (by the part's
/// id), every pad on its net; Eagle's tracks, arcs, vias, copper pours, outline, holes, silkscreen and texts with
/// them. Eagle's packages become KiCad footprints in libraries of the board's own (Eagle_<library>.pretty beside
/// it), so that KiCad and JSpice find them again when the board is brought up to date.
public enum EagleBoard {
    public struct Import {
        /// The board, its footprints linked to `circuit`'s parts
        public var board: KiCadBoard
        /// The circuit, what it keeps of its board brought up to date with it
        public var circuit: Circuit
        /// Eagle's packages as KiCad footprints, by library name ("Eagle_THONKIKON") and footprint name
        public var libraries: [String: [String: SExpr]]
        /// Eagle's net classes: their tracks' widths and gaps, and their nets
        public var netClasses: [KiCadProject.NetClass]
        /// What could not be brought over, or was brought over otherwise than Eagle has it
        public var notes: [String]

        /// Writes the board to `file`, Eagle's packages beside it as the project's own footprint libraries, and its
        /// KiCad project (Eagle's net classes) where it has none yet
        public func write(board file: URL) throws {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try EagleBoard.writeLibraries(libraries, to: folder)
            try board.write(to: file)
            let project = file.deletingPathExtension().appendingPathExtension("kicad_pro")
            if !FileManager.default.fileExists(atPath: project.path) {
                try KiCadProject.projectFile(name: file.deletingPathExtension().lastPathComponent, netClasses: netClasses)
                    .write(to: project, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Whether `data` is an Eagle board (an XML Eagle file with a board in it)
    public static func isEagleBoard(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        return head.contains("<eagle") && String(decoding: data, as: UTF8.self).contains("<board")
    }

    /// The board in `data` for `circuit` (imported from the board's schematic), titled `title`
    public static func board(from data: Data, for circuit: Circuit, title: String) throws -> Import {
        guard !EagleSchematic.isBinaryEagle(data) else { throw EagleSchematic.ImportError.binary }
        guard EagleSchematic.isEagle(data) else { throw EagleSchematic.ImportError.notEagle }
        let root = try XMLTree.parse(data)
        guard let node = root.first("drawing")?.first("board") else { throw EagleSchematic.ImportError.notEagle }
        var converter = Converter(board: node)
        return try converter.convert(circuit, title: title)
    }

    // MARK: - Units, layers and turns

    /// A length as Eagle's design rules write one: "10mil", "0.4mm", "0.25" (mm), "1.5in", "100mic"
    static func length(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        for (unit, scale) in [("mil", 0.0254), ("mm", 1.0), ("mic", 0.001), ("in", 25.4)] where t.hasSuffix(unit) {
            return Double(t.dropLast(unit.count)).map { $0 * scale }
        }
        return Double(t)
    }

    /// An Eagle rotation, "R90", "MR270", "SR0": its angle (counter-clockwise), whether mirrored, whether spun (a text
    /// read as turned, not kept readable)
    struct Rotation {
        var angle: Double = 0
        var mirrored = false
        var spin = false

        init(_ text: String?) {
            guard let text else { return }
            mirrored = text.contains("M")
            spin = text.contains("S")
            if let r = text.firstIndex(of: "R") { angle = Double(text[text.index(after: r)...]) ?? 0 }
        }
    }

    /// The KiCad layer of an Eagle layer, or nil for one that has none (the airwires, the drills)
    static func layer(_ number: Int, copperLayers: Int) -> String? {
        switch number {
        case 1: return "F.Cu"
        case 16: return "B.Cu"
        case 2...15: return number - 1 <= copperLayers - 2 ? "In\(number - 1).Cu" : nil
        case 20, 46: return "Edge.Cuts"
        case 21, 25: return "F.SilkS"
        case 22, 26: return "B.SilkS"
        case 27, 51: return "F.Fab"
        case 28, 52: return "B.Fab"
        case 29: return "F.Mask"
        case 30: return "B.Mask"
        case 31: return "F.Paste"
        case 32: return "B.Paste"
        case 35: return "F.Adhes"
        case 36: return "B.Adhes"
        case 39: return "F.CrtYd"
        case 40: return "B.CrtYd"
        case 17, 18, 19, 23, 24, 44, 45: return nil
        case 47: return "Cmts.User"
        default: return "Dwgs.User"
        }
    }

    /// A point of an arc Eagle draws as a wire from `a` to `b` bent by `curve` degrees (counter-clockwise), Eagle's
    /// y up: its centre and its midpoint
    static func arc(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), curve: Double) -> (centre: (x: Double, y: Double), mid: (x: Double, y: Double)) {
        let (mx, my) = ((a.x + b.x) / 2, (a.y + b.y) / 2)
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let chord = (dx * dx + dy * dy).squareRoot()
        let half = curve * .pi / 360
        let d = chord / 2 / tan(half)
        // the centre to the left of the chord for an arc turning counter-clockwise
        let (nx, ny) = chord > 0 ? (-dy / chord, dx / chord) : (0, 0)
        let centre = (x: mx + d * nx, y: my + d * ny)
        let (sx, sy) = (a.x - centre.x, a.y - centre.y)
        let (c, s) = (cos(half), sin(half))
        return (centre, (x: centre.x + sx * c - sy * s, y: centre.y + sx * s + sy * c))
    }

    /// A polygon's outline, Eagle's vertices (each `curve` bending the side to the next) with its arcs in short straight
    /// pieces
    static func outline(_ vertices: [XMLTree.Node]) -> [(x: Double, y: Double)] {
        var points: [(x: Double, y: Double)] = []
        for (k, v) in vertices.enumerated() {
            let a = (x: v.double("x"), y: v.double("y"))
            points.append(a)
            let curve = v.double("curve")
            guard curve != 0 else { continue }
            let next = vertices[(k + 1) % vertices.count]
            let b = (x: next.double("x"), y: next.double("y"))
            let centre = arc(a, b, curve: curve).centre
            let steps = max(2, Int((abs(curve) / 10).rounded(.up)))
            let (sx, sy) = (a.x - centre.x, a.y - centre.y)
            for i in 1..<steps {
                let t = curve * Double(i) / Double(steps) * .pi / 180
                points.append((centre.x + sx * cos(t) - sy * sin(t), centre.y + sx * sin(t) + sy * cos(t)))
            }
        }
        return points
    }

    /// Eagle's text alignment as KiCad justifies a text
    static func justify(_ align: String?, mirrored: Bool) -> SExpr? {
        let parts = (align ?? "bottom-left").split(separator: "-").map(String.init)
        var words: [String] = []
        let horizontal = parts.count == 2 ? parts[1] : (parts.first == "center" ? "center" : parts.first ?? "left")
        let vertical = parts.count == 2 ? parts[0] : "center"
        if horizontal == "left" || horizontal == "right" { words.append(horizontal) }
        if vertical == "top" || vertical == "bottom" { words.append(vertical) }
        if mirrored { words.append("mirror") }
        return words.isEmpty ? nil : SExpr("justify", words.map { Keyword($0) as SExprConvertible })
    }

    static func effects(size: Double, ratio: Double, align: String?, mirrored: Bool, hidden: Bool = false) -> [SExpr] {
        let h = max(size, 0.1)
        var effects: [SExprConvertible] = [SExpr("font", SExpr("size", h, h), SExpr("thickness", max(h * ratio / 100, 0.05)))]
        if let justify = justify(align, mirrored: mirrored) { effects.append(justify) }
        var items = [SExpr("effects", effects)]
        if hidden { items.insert(SExpr("hide", Keyword("yes")), at: 0) }
        return items
    }

    static func stroke(_ width: Double) -> SExpr { SExpr("stroke", SExpr("width", width), SExpr("type", Keyword("solid"))) }

    // MARK: - Converting

    struct Converter {
        let board: XMLTree.Node
        var notes: [String] = []
        /// Eagle's design rules, by name
        var rules: [String: String] = [:]
        var copperLayers = 2
        /// Where Eagle's origin is on KiCad's page, and Eagle's y up turned to KiCad's y down
        var origin = (x: 100.0, y: 150.0)
        /// Eagle's packages, by library (`EagleSchematic.Reader.libraryKey`) and package name
        var packages: [String: [String: XMLTree.Node]] = [:]
        /// Each library's label for its footprints, as the schematic's (`EagleSchematic.libraryLabels`)
        var labels: [String: String] = [:]
        var footprints: [String: SExpr] = [:]

        init(board: XMLTree.Node) {
            self.board = board
            for param in board.first("designrules")?.all("param") ?? [] {
                if let name = param["name"], let value = param["value"] { rules[name] = value }
            }
            var names: [(name: String, urn: String?)] = []
            for library in board.first("libraries")?.all("library") ?? [] {
                guard let name = library["name"] else { continue }
                let key = EagleSchematic.Reader.libraryKey(name, library["urn"])
                names.append((name, library["urn"]))
                for package in library.first("packages")?.all("package") ?? [] {
                    if let p = package["name"] { packages[key, default: [:]][p] = package }
                }
            }
            labels = EagleSchematic.libraryLabels(names)
        }

        func rule(_ name: String, _ fallback: Double) -> Double {
            rules[name].flatMap { $0.split(separator: " ").first.map(String.init) }.flatMap(EagleBoard.length) ?? fallback
        }

        func ratio(_ name: String, _ fallback: Double) -> Double {
            rules[name].flatMap { $0.split(separator: " ").first.map(String.init) }.flatMap(Double.init) ?? fallback
        }

        /// An element's library: its key among `packages` and its label, nil where the board has no package for it
        func library(of element: XMLTree.Node) -> (key: String, label: String)? {
            guard let name = element["library"] else { return nil }
            var key = EagleSchematic.Reader.libraryKey(name, element["library_urn"])
            if packages[key] == nil { key = name }
            guard packages[key] != nil else { return nil }
            return (key, labels[key] ?? name)
        }

        func point(_ x: Double, _ y: Double) -> KiCadPoint { KiCadPoint(x + origin.x, origin.y - y) }

        func point(_ node: XMLTree.Node, _ x: String = "x", _ y: String = "y") -> KiCadPoint { point(node.double(x), node.double(y)) }

        func layer(_ node: XMLTree.Node) -> String? {
            node["layer"].flatMap(Int.init).flatMap { EagleBoard.layer($0, copperLayers: copperLayers) }
        }

        /// A plated hole's copper ring: Eagle's library diameter, or the ring its design rules make round the drill
        /// where that is larger
        func padDiameter(drill: Double, given: Double) -> Double {
            let ring = min(max(drill * ratio("rvPadTop", 0.25), rule("rlMinPadTop", 0.254)), rule("rlMaxPadTop", 0.508))
            return max(given, drill + 2 * ring)
        }

        func viaDiameter(drill: Double, given: Double) -> Double {
            let ring = min(max(drill * ratio("rvViaOuter", 0.25), rule("rlMinViaOuter", 0.2032)), rule("rlMaxViaOuter", 0.508))
            return max(given, drill + 2 * ring)
        }

        mutating func convert(_ circuit: Circuit, title: String) throws -> Import {
            let plain = board.first("plain")?.children ?? []
            let signals = board.first("signals")?.all("signal") ?? []
            let elements = board.first("elements")?.all("element") ?? []

            // the copper layers: Eagle's inner layers in use, in pairs
            var inner = Set<Int>()
            for signal in signals { for item in signal.children { if let l = item["layer"].flatMap(Int.init), (2...15).contains(l) { inner.insert(l) } } }
            if let deepest = inner.max() { copperLayers = min(32, 2 + Int((Double(deepest - 1) / 2).rounded(.up)) * 2) }

            // KiCad's page: the board's outline (or its parts) a little in from the corner of the sheet
            var box: (minX: Double, maxX: Double, minY: Double, maxY: Double)?
            func include(_ x: Double, _ y: Double) {
                if let b = box { box = (min(b.minX, x), max(b.maxX, x), min(b.minY, y), max(b.maxY, y)) } else { box = (x, x, y, y) }
            }
            for item in plain where item.name == "wire" && item["layer"] == "20" {
                include(item.double("x1"), item.double("y1")); include(item.double("x2"), item.double("y2"))
            }
            if box == nil { for element in elements { include(element.double("x"), element.double("y")) } }
            if let box { origin = (30 - box.minX, 30 + box.maxY) }

            // Eagle's packages as footprints, under the names the schematic's parts have for them
            var libraries: [String: [String: SExpr]] = [:]
            for element in elements {
                guard let library = library(of: element), let name = element["package"], let package = packages[library.key]?[name] else { continue }
                let id = EagleSchematic.footprintID(library: library.label, package: name)
                guard footprints[id] == nil else { continue }
                let footprint = self.footprint(package, name: id)
                footprints[id] = footprint
                let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
                libraries[parts[0], default: [:]][parts[1]] = footprint
            }

            // the footprints, from the schematic: each part's, linked to it, its pads on its nets
            let made = KiCadProject.newBoard(title: title, copperLayers: copperLayers)
            var options = NetlistUpdater.Options()
            options.deleteUnusedFootprints = false
            let synced = PCBSync.sync(circuit, board: made, library: Source(footprints: footprints), options: options)
            // (pads Eagle connects to nothing, a pot's case lugs, are on no net: nothing to say)
            notes += (synced.report.errors + synced.report.warnings).map(\.text).filter { !$0.hasPrefix("No net found for component") }

            // ...each where Eagle has it, and what Eagle's board has that the schematic does not
            var byReference: [String: KiCadFootprint] = [:]
            for footprint in made.footprints { byReference[footprint.reference] = footprint }
            var contacts: [String: [String: String]] = [:]
            for signal in signals {
                guard let net = signal["name"] else { continue }
                for ref in signal.all("contactref") { if let e = ref["element"], let pad = ref["pad"] { contacts[e, default: [:]][pad] = net } }
            }
            var boardOnly: [String] = []
            for element in elements {
                guard let name = element["name"] else { continue }
                var footprint = byReference[name]
                if footprint == nil, let library = library(of: element), let package = element["package"],
                   let source = footprints[EagleSchematic.footprintID(library: library.label, package: package)] {
                    let node = KiCadFootprintLibrary.placeable(source.copy(), libID: EagleSchematic.footprintID(library: library.label, package: package),
                                                               reference: name, value: element["value"] ?? "", at: .zero)
                    made.add(node)
                    let added = KiCadFootprint(node, board: made)
                    for pad in added.pads { pad.setNet(contacts[name]?[pad.number]) }
                    footprint = added
                    boardOnly.append(name)
                }
                guard let footprint else { continue }
                place(footprint, element)
            }
            if !boardOnly.isEmpty {
                notes.append("On Eagle's board but not in the schematic, so on the board alone: \(boardOnly.joined(separator: ", "))")
            }
            let missing = made.footprints.filter { f in f.path != nil && !elements.contains { $0["name"] == f.reference } }.map(\.reference)
            if !missing.isEmpty {
                notes.append("Not on Eagle's board, so put beside it to be placed: \(missing.sorted().joined(separator: ", "))")
            }

            // the copper: tracks, arcs and vias, pours
            for signal in signals {
                let net = signal["name"] ?? ""
                for item in signal.children {
                    switch item.name {
                    case "wire": if let node = track(item, net: net) { made.addCopper(node) }
                    case "via": made.addCopper(via(item, net: net))
                    case "polygon": pour(item, net: net, on: made)
                    default: break
                    }
                }
            }

            // the board's own drawing: its outline, silkscreen, texts and holes
            // (named as no part is: a schematic's mounting holes are often H1, H2)
            var taken = Set(made.footprints.map(\.reference))
            var holes = 0
            for item in plain {
                switch item.name {
                case "hole":
                    repeat { holes += 1 } while taken.contains("H\(holes)")
                    taken.insert("H\(holes)")
                    made.add(hole(item, reference: "H\(holes)"))
                case "polygon" where ["41", "42", "43"].contains(item["layer"] ?? ""):
                    let layers = item["layer"] == "41" ? ["F.Cu"] : item["layer"] == "42" ? ["B.Cu"] : ["F.Cu", "B.Cu"]
                    made.addRuleArea(layers: layers, outline: EagleBoard.outline(item.all("vertex")).map { point($0.x, $0.y) },
                                     keepout: KiCadBoard.Keepout(tracks: item["layer"] != "43", vias: true, pads: false, copperPour: true))
                case "polygon" where (1...16).contains(Int(item["layer"] ?? "") ?? 0):
                    pour(item, net: "", on: made)
                default:
                    if let node = drawing(item, prefix: "gr") { made.addDrawing(node) }
                }
            }

            return Import(board: made, circuit: synced.circuit, libraries: libraries, netClasses: netClasses(signals), notes: notes)
        }

        /// Puts a footprint where Eagle has its element: turned, and turned over onto the bottom where mirrored; the
        /// names and values Eagle moved on their own ("smashed") where Eagle has them
        func place(_ footprint: KiCadFootprint, _ element: XMLTree.Node) {
            let rotation = Rotation(element["rot"])
            footprint.move(to: point(element), rotation: rotation.angle)
            if rotation.mirrored { footprint.flip() }
            if element["locked"] == "yes" { footprint.node.insert(SExpr("locked", Keyword("yes")), after: ["layer"]) }
            let placement = footprint.placement
            for attribute in element.all("attribute") {
                guard let name = attribute["name"], name == "NAME" || name == "VALUE",
                      attribute["x"] != nil, let layer = layer(attribute),
                      let field = footprint.node.items.first(where: { $0.head == "property" && $0.text(at: 0) == (name == "NAME" ? "Reference" : "Value") })
                else { continue }
                let local = placement.local(point(attribute))
                let turn = Rotation(attribute["rot"])
                field.set(SExpr("at", local.x, local.y, KiCadFootprint.normalize360(turn.angle)))
                field.set(SExpr("layer", layer))
                field.remove("hide")
                field.remove("effects")
                for item in EagleBoard.effects(size: attribute.double("size"), ratio: attribute["ratio"].flatMap(Double.init) ?? 8,
                                               align: attribute["align"], mirrored: turn.mirrored, hidden: attribute["display"] == "off") {
                    field.items.append(item)
                }
            }
        }

        // MARK: Footprints

        /// An Eagle package as a KiCad footprint, named `name` ("Eagle_lib:package")
        func footprint(_ package: XMLTree.Node, name: String) -> SExpr {
            var items: [SExprConvertible] = [SExpr("layer", "F.Cu")]
            if let description = package.first("description")?.text.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                items.append(SExpr("descr", String(description.prefix(500))))
            }
            let texts = package.all("text")
            func field(_ field: String, _ marker: String, value: String, fallbackY: Double, layer: String) -> SExpr {
                let text = texts.first { $0.text.trimmingCharacters(in: .whitespaces).uppercased() == marker }
                let rotation = Rotation(text?["rot"])
                let at = text.map { SExpr("at", $0.double("x"), -$0.double("y"), rotation.angle) } ?? SExpr("at", 0.0, fallbackY, 0.0)
                let onLayer = text.flatMap(self.layer) ?? layer
                return SExpr("property", [field, value, at, SExpr("layer", onLayer), SExpr("uuid", KiCadBoard.newUUID())]
                             + EagleBoard.effects(size: text?.double("size") ?? 1.27, ratio: text?["ratio"].flatMap(Double.init) ?? 8,
                                                  align: text?["align"], mirrored: rotation.mirrored))
            }
            items.append(field("Reference", ">NAME", value: "REF**", fallbackY: -2, layer: "F.SilkS"))
            items.append(field("Value", ">VALUE", value: name.split(separator: ":").last.map(String.init) ?? name, fallbackY: 2, layer: "F.Fab"))
            let throughHole = !package.all("pad").isEmpty
            items.append(SExpr("attr", Keyword(throughHole ? "through_hole" : "smd")))
            for item in package.children {
                switch item.name {
                case "text":
                    let marker = item.text.trimmingCharacters(in: .whitespaces).uppercased()
                    guard marker != ">NAME", marker != ">VALUE", let layer = layer(item) else { continue }
                    let rotation = Rotation(item["rot"])
                    items.append(SExpr("fp_text", [Keyword("user"), item.text, SExpr("at", item.double("x"), -item.double("y"), rotation.angle),
                                                   SExpr("layer", layer), SExpr("uuid", KiCadBoard.newUUID())]
                                       + EagleBoard.effects(size: item.double("size"), ratio: item["ratio"].flatMap(Double.init) ?? 8,
                                                            align: item["align"], mirrored: rotation.mirrored)))
                case "pad": items.append(pad(item))
                case "smd": items.append(smd(item))
                case "hole":
                    let d = item.double("drill")
                    items.append(SExpr("pad", "", Keyword("np_thru_hole"), Keyword("circle"), SExpr("at", item.double("x"), -item.double("y")),
                                       SExpr("size", d, d), SExpr("drill", d), SExpr("layers", "*.Cu", "*.Mask"), SExpr("uuid", KiCadBoard.newUUID())))
                default:
                    // (the footprint's own coordinates: Eagle's with y turned down, no offset)
                    if let node = Converter.localDrawing(item, layer: layer(item)) { items.append(node) }
                }
            }
            return SExpr("footprint", [name as SExprConvertible] + items)
        }

        /// A plated hole: round, square, octagonal (a square with its corners cut) or long (an oval twice as long)
        func pad(_ item: XMLTree.Node) -> SExpr {
            let drill = item.double("drill")
            let d = padDiameter(drill: drill, given: item.double("diameter"))
            let rotation = Rotation(item["rot"])
            var at: [SExprConvertible] = [item.double("x"), -item.double("y")]
            if rotation.angle != 0 { at.append(rotation.angle) }
            var items: [SExprConvertible] = [item["name"] ?? "", Keyword("thru_hole")]
            let elongation = ratio("psElongationLong", 100) / 100
            switch item["shape"] ?? "round" {
            case "square":
                items += [Keyword("rect"), SExpr("at", at), SExpr("size", d, d)]
            case "octagon":
                items += [Keyword("roundrect"), SExpr("at", at), SExpr("size", d, d)]
            case "long", "offset":
                items += [Keyword("oval"), SExpr("at", at), SExpr("size", d * (1 + elongation), d)]
            default:
                items += [Keyword("circle"), SExpr("at", at), SExpr("size", d, d)]
            }
            items += [SExpr("drill", drill), SExpr("layers", "*.Cu", "*.Mask"), SExpr("remove_unused_layers", Keyword("no"))]
            if item["shape"] == "octagon" {
                items += [SExpr("roundrect_rratio", 0.0), SExpr("chamfer_ratio", 0.2929),
                          SExpr("chamfer", Keyword("top_left"), Keyword("top_right"), Keyword("bottom_left"), Keyword("bottom_right"))]
            }
            items.append(SExpr("uuid", KiCadBoard.newUUID()))
            return SExpr("pad", items)
        }

        /// A surface-mount pad: a rectangle, rounded by Eagle's roundness (100%: ends round)
        func smd(_ item: XMLTree.Node) -> SExpr {
            let rotation = Rotation(item["rot"])
            var at: [SExprConvertible] = [item.double("x"), -item.double("y")]
            if rotation.angle != 0 { at.append(rotation.angle) }
            let back = item["layer"] == "16"
            let side = back ? "B." : "F."
            var layers: [SExprConvertible] = [side + "Cu"]
            if item["cream"] != "no" { layers.append(side + "Paste") }
            if item["stop"] != "no" { layers.append(side + "Mask") }
            let roundness = item.double("roundness")
            var items: [SExprConvertible] = [item["name"] ?? "", Keyword("smd"), Keyword(roundness > 0 ? "roundrect" : "rect"),
                                             SExpr("at", at), SExpr("size", item.double("dx"), item.double("dy")), SExpr("layers", layers)]
            if roundness > 0 { items.append(SExpr("roundrect_rratio", min(roundness, 100) / 200)) }
            items.append(SExpr("uuid", KiCadBoard.newUUID()))
            return SExpr("pad", items)
        }

        /// A footprint's line, arc, circle, rectangle or polygon, in its own coordinates
        static func localDrawing(_ item: XMLTree.Node, layer: String?) -> SExpr? {
            guard let layer else { return nil }
            return drawing(item, layer: layer, prefix: "fp") { x, y in KiCadPoint(x, -y) }
        }

        /// A drawing of the board's own (a gr_ item), on the board
        func drawing(_ item: XMLTree.Node, prefix: String) -> SExpr? {
            if item.name == "text" {
                guard let layer = layer(item) else { return nil }
                let rotation = Rotation(item["rot"])
                return SExpr("gr_text", [item.text, SExpr("at", point(item).x, point(item).y, rotation.angle), SExpr("layer", layer),
                                         SExpr("uuid", KiCadBoard.newUUID())]
                             + EagleBoard.effects(size: item.double("size"), ratio: item["ratio"].flatMap(Double.init) ?? 8,
                                                  align: item["align"], mirrored: rotation.mirrored))
            }
            guard let layer = layer(item) else { return nil }
            return Converter.drawing(item, layer: layer, prefix: prefix) { x, y in point(x, y) }
        }

        static func drawing(_ item: XMLTree.Node, layer: String, prefix: String, _ at: (Double, Double) -> KiCadPoint) -> SExpr? {
            func xy(_ name: String, _ p: KiCadPoint) -> SExpr { SExpr(name, p.x, p.y) }
            let edge = layer == "Edge.Cuts"
            let width = max(item.double("width"), edge ? 0.05 : 0)
            let id = SExpr("uuid", KiCadBoard.newUUID())
            switch item.name {
            case "wire":
                let (a, b) = ((x: item.double("x1"), y: item.double("y1")), (x: item.double("x2"), y: item.double("y2")))
                let w = max(width, 0.05)
                if let curve = item["curve"].flatMap(Double.init), curve != 0 {
                    let mid = EagleBoard.arc(a, b, curve: curve).mid
                    return SExpr(prefix + "_arc", xy("start", at(a.x, a.y)), xy("mid", at(mid.x, mid.y)), xy("end", at(b.x, b.y)),
                                 EagleBoard.stroke(w), SExpr("layer", layer), id)
                }
                return SExpr(prefix + "_line", xy("start", at(a.x, a.y)), xy("end", at(b.x, b.y)), EagleBoard.stroke(w), SExpr("layer", layer), id)
            case "circle":
                let (x, y, r) = (item.double("x"), item.double("y"), item.double("radius"))
                return SExpr(prefix + "_circle", xy("center", at(x, y)), xy("end", at(x + r, y)), EagleBoard.stroke(width),
                             SExpr("fill", Keyword(width == 0 ? "yes" : "no")), SExpr("layer", layer), id)
            case "rectangle":
                // filled, turned about its centre
                let (x1, y1, x2, y2) = (item.double("x1"), item.double("y1"), item.double("x2"), item.double("y2"))
                let (cx, cy) = ((x1 + x2) / 2, (y1 + y2) / 2)
                let angle = Rotation(item["rot"]).angle * .pi / 180
                let corners = [(x1, y1), (x2, y1), (x2, y2), (x1, y2)].map { (x, y) -> KiCadPoint in
                    let (dx, dy) = (x - cx, y - cy)
                    return at(cx + dx * cos(angle) - dy * sin(angle), cy + dx * sin(angle) + dy * cos(angle))
                }
                return SExpr(prefix + "_poly", SExpr("pts", corners.map { xy("xy", $0) as SExprConvertible }), EagleBoard.stroke(0),
                             SExpr("fill", Keyword("yes")), SExpr("layer", layer), id)
            case "polygon":
                let points = EagleBoard.outline(item.all("vertex")).map { at($0.x, $0.y) }
                guard points.count >= 3 else { return nil }
                return SExpr(prefix + "_poly", SExpr("pts", points.map { xy("xy", $0) as SExprConvertible }), EagleBoard.stroke(width),
                             SExpr("fill", Keyword(edge ? "no" : "yes")), SExpr("layer", layer), id)
            default:
                return nil
            }
        }

        // MARK: Copper

        func track(_ item: XMLTree.Node, net: String) -> SExpr? {
            guard let l = item["layer"].flatMap(Int.init), (1...16).contains(l), let layer = layer(item) else { return nil }
            let (a, b) = ((x: item.double("x1"), y: item.double("y1")), (x: item.double("x2"), y: item.double("y2")))
            let width = max(item.double("width"), 0.1)
            let (start, end) = (point(a.x, a.y), point(b.x, b.y))
            var items: [SExprConvertible] = [SExpr("start", start.x, start.y)]
            let curve = item.double("curve")
            if curve != 0 {
                let mid = EagleBoard.arc(a, b, curve: curve).mid
                let at = point(mid.x, mid.y)
                items.append(SExpr("mid", at.x, at.y))
            }
            items += [SExpr("end", end.x, end.y), SExpr("width", width), SExpr("layer", layer)]
            if !net.isEmpty { items.append(SExpr("net", net)) }
            items.append(SExpr("uuid", KiCadBoard.newUUID()))
            return SExpr(curve != 0 ? "arc" : "segment", items)
        }

        func via(_ item: XMLTree.Node, net: String) -> SExpr {
            let drill = item.double("drill")
            let d = viaDiameter(drill: drill, given: item.double("diameter"))
            let ends = (item["extent"] ?? "1-16").split(separator: "-").compactMap { Int($0) }
            let layers = ends.count == 2 ? ends.compactMap { EagleBoard.layer($0, copperLayers: copperLayers) } : ["F.Cu", "B.Cu"]
            var items: [SExprConvertible] = [SExpr("at", point(item).x, point(item).y), SExpr("size", d), SExpr("drill", drill),
                                             SExpr("layers", layers.map { $0 as SExprConvertible })]
            if !net.isEmpty { items.append(SExpr("net", net)) }
            items.append(SExpr("uuid", KiCadBoard.newUUID()))
            return SExpr("via", items)
        }

        /// A copper pour: Eagle's polygon of the signal, as a zone KiCad fills (Eagle's isolation its clearance, its width
        /// the narrowest copper, its rank its priority, the lowest first; a cut-out a keep-out)
        mutating func pour(_ item: XMLTree.Node, net: String, on board: KiCadBoard) {
            guard let layer = layer(item) else { return }
            let outline = EagleBoard.outline(item.all("vertex")).map { point($0.x, $0.y) }
            guard outline.count >= 3 else { return }
            if item["pour"] == "cutout" {
                board.addRuleArea(layers: [layer], outline: outline, keepout: KiCadBoard.Keepout(tracks: false, vias: false, pads: false, copperPour: true))
                return
            }
            let clearance = max(item.double("isolate"), rule("mdWireWire", 0.2))
            let rank = Int(item["rank"] ?? "") ?? 1
            let uuid = board.addPour(net: net, layers: [layer], outline: outline, clearance: clearance,
                                     minThickness: max(item.double("width"), 0.1), priority: max(0, 6 - rank))
            guard let zone = board.root.all("zone").first(where: { $0.value("uuid") == uuid }) else { return }
            if item["thermals"] == "no", let connect = zone["connect_pads"] {
                connect.items.insert(SExpr(symbol: "yes"), at: 1)
            }
            if item["orphans"] == "yes" { zone.insert(SExpr("island_removal_mode", 1), after: ["min_thickness", "filled_areas_thickness"]) }
            if item["pour"] == "hatch" {
                let spacing = max(item.double("spacing"), 0.5)
                zone["fill"]?.items.append(SExpr("mode", Keyword("hatch")))
                zone["fill"]?.items += [SExpr("hatch_thickness", max(item.double("width"), 0.1)), SExpr("hatch_gap", spacing),
                                        SExpr("hatch_orientation", 0.0)]
            }
            if net.isEmpty { notes.append("A copper pour on \(layer) of no signal: brought over as one of no net") }
        }

        /// A hole drilled through the board: a mounting hole of the board's own, linked to no part
        func hole(_ item: XMLTree.Node, reference: String) -> SExpr {
            let d = item.double("drill")
            let at = point(item)
            return SExpr("footprint", "Eagle:Hole", SExpr("layer", "F.Cu"), SExpr("uuid", KiCadBoard.newUUID()), SExpr("at", at.x, at.y),
                         SExpr("property", "Reference", reference, SExpr("at", 0.0, -d), SExpr("layer", "F.SilkS"), SExpr("hide", Keyword("yes")),
                               SExpr("uuid", KiCadBoard.newUUID()), SExpr("effects", SExpr("font", SExpr("size", 1.0, 1.0), SExpr("thickness", 0.15)))),
                         SExpr("property", "Value", "Hole \(KiCadNumber.format(d)) mm", SExpr("at", 0.0, d), SExpr("layer", "F.Fab"),
                               SExpr("hide", Keyword("yes")), SExpr("uuid", KiCadBoard.newUUID()),
                               SExpr("effects", SExpr("font", SExpr("size", 1.0, 1.0), SExpr("thickness", 0.15)))),
                         SExpr("attr", Keyword("board_only"), Keyword("exclude_from_pos_files"), Keyword("exclude_from_bom")),
                         SExpr("pad", "", Keyword("np_thru_hole"), Keyword("circle"), SExpr("at", 0.0, 0.0), SExpr("size", d, d),
                               SExpr("drill", d), SExpr("layers", "*.Cu", "*.Mask"), SExpr("uuid", KiCadBoard.newUUID())))
        }

        /// Eagle's net classes: each one's track width, clearance and via drill, its signals' nets its patterns
        func netClasses(_ signals: [XMLTree.Node]) -> [KiCadProject.NetClass] {
            let defaultWidth = max(rule("msWidth", 0.25), 0.1)
            let defaultClearance = max(rule("mdWireWire", 0.2), 0.1)
            var classes: [KiCadProject.NetClass] = []
            for node in board.first("classes")?.all("class") ?? [] {
                guard let number = node["number"], let name = node["name"] else { continue }
                let width = node.double("width") > 0 ? node.double("width") : defaultWidth
                let ownClearance = node.all("clearance").first { $0["class"] == number }.map { $0.double("value") } ?? 0
                let clearance = ownClearance > 0 ? ownClearance : defaultClearance
                let drill = max(node.double("drill"), rule("msDrill", 0.3))
                let nets = signals.filter { ($0["class"] ?? "0") == number }.compactMap { $0["name"] }
                if number == "0" {
                    classes.insert(KiCadProject.NetClass(name: "Default", trackWidth: width, clearance: clearance,
                                                         viaDiameter: viaDiameter(drill: drill, given: 0), viaDrill: drill, patterns: []), at: 0)
                } else if !nets.isEmpty {
                    classes.append(KiCadProject.NetClass(name: name, trackWidth: width, clearance: clearance,
                                                         viaDiameter: viaDiameter(drill: drill, given: 0), viaDrill: drill, patterns: nets.sorted()))
                }
            }
            if classes.first?.name != "Default" {
                classes.insert(KiCadProject.NetClass(name: "Default", trackWidth: defaultWidth, clearance: defaultClearance), at: 0)
            }
            return classes
        }
    }

    /// Eagle's packages, as the board's footprints are taken from them
    struct Source: KiCadFootprintSource {
        let footprints: [String: SExpr]

        func footprint(_ libID: String) throws -> SExpr {
            guard let footprint = footprints[libID] else { throw EagleSchematic.ImportError.unreadable("no package \(libID) on Eagle's board") }
            return footprint.copy()
        }
    }

    // MARK: - The board's own libraries

    /// Writes Eagle's packages as KiCad footprint libraries in `folder` (Eagle_<library>.pretty), and adds them to the
    /// project's footprint library table there, so that KiCad (and the board's updates) find them
    public static func writeLibraries(_ libraries: [String: [String: SExpr]], to folder: URL) throws {
        let manager = FileManager.default
        for (library, footprints) in libraries {
            let pretty = folder.appendingPathComponent(library + ".pretty")
            try manager.createDirectory(at: pretty, withIntermediateDirectories: true)
            for (name, footprint) in footprints {
                let node = footprint.copy()
                node.items[1] = SExpr(string: name)
                node.items.insert(contentsOf: [SExpr("version", 20240108), SExpr("generator", "jspice")], at: 2)
                try (node.formatted() + "\n").write(to: pretty.appendingPathComponent(fileName(name) + ".kicad_mod"), atomically: true, encoding: .utf8)
            }
        }
        let table = folder.appendingPathComponent("fp-lib-table")
        let existing = (try? String(contentsOf: table, encoding: .utf8)).flatMap { try? SExpr.parse($0) }
        let root = existing ?? SExpr("fp_lib_table", SExpr("version", 7))
        let listed = Set(root.all("lib").compactMap { $0.value("name") })
        for library in libraries.keys.sorted() where !listed.contains(library) {
            root.items.append(SExpr("lib", SExpr("name", library), SExpr("type", "KiCad"), SExpr("uri", "${KIPRJMOD}/\(library).pretty"),
                                    SExpr("options", ""), SExpr("descr", "Eagle's packages, from its board")))
        }
        try (root.formatted() + "\n").write(to: table, atomically: true, encoding: .utf8)
    }

    /// A footprint's name as a file's
    static func fileName(_ name: String) -> String {
        String(name.map { "/\\:".contains($0) ? "_" : $0 })
    }
}
