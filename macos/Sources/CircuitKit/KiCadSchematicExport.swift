import Foundation
import KiCadKit

/// What a schematic's title block says (KiCad's TITLE_BLOCK): kept with the circuit, written into the KiCad schematic
/// and printed in the drawing's corner
public struct SchematicTitleBlock: Codable, Hashable, Sendable {
    public var title: String
    public var revision: String
    public var date: String
    public var company: String
    /// Comments 1 to 9
    public var comments: [String]

    public init(title: String = "", revision: String = "", date: String = "", company: String = "", comments: [String] = []) {
        (self.title, self.revision, self.date, self.company, self.comments) = (title, revision, date, company, comments)
    }

    public var isEmpty: Bool { title.isEmpty && revision.isEmpty && date.isEmpty && company.isEmpty && comments.allSatisfy(\.isEmpty) }
}

/// The circuit as a KiCad schematic: the parts of its board netlist (PCBNetlistBuilder, the netlist the board link
/// keeps the board up to date with) each placed as a KiCad symbol, with its reference, value and footprint, its pins
/// joined as the netlist joins them, so that the netlist KiCad exports from the schematic is JSpice's: the same parts,
/// values and footprints, the same pads on the same nets, under the same names.
///
/// **Symbols.** A part of KiCad's (`ElementKind.part`) is placed with its own symbol, unit by unit. JSpice's own parts
/// are placed with KiCad's stock symbol where the libraries are there and the stock symbol has the part's pads under
/// the names JSpice gives them (`stockSymbols`); otherwise with a box symbol made from the part's pads (their numbers,
/// the names and electrical types JSpice's netlist gives them), a package's units (an op-amp's amplifiers, a chip's
/// gates) each a unit of the symbol and the pads no unit has (the supplies) a unit of their own. The symbols go into
/// the file's own copy of the libraries, so KiCad needs no library to open it.
///
/// **Wiring.** The parts are laid out on a grid in the order they are drawn (top to bottom, left to right), and each
/// pin is joined to its net by a short wire and a label named after the net (a global label, which names the net
/// as it is), not by the circuit's own wires, whose routes the bigger KiCad symbols would not fit. A pin alone on its
/// net is left free where KiCad names its net as JSpice does (unconnected-(R1-Pad2)).
///
/// **Blocks.** Each block part of the circuit is a sheet of its own: its parts on a sub-sheet (one file each), the
/// nets that leave the block on hierarchical labels there, and the sheet on the root with a sheet pin for each,
/// joined there to the net's global label; nets inside the block keep their global labels on the sub-sheet.
public enum KiCadSchematicExport {
    public struct Options: Sendable {
        public var titleBlock = SchematicTitleBlock()
        /// KiCad's symbol libraries, for its stock symbols (none: every JSpice part on a box symbol of its own)
        public var library: KiCadSymbolLibrary?
        /// Blocks as sheets of their own (false: every part on the root sheet)
        public var hierarchy = true

        public init(titleBlock: SchematicTitleBlock = SchematicTitleBlock(), library: KiCadSymbolLibrary? = nil, hierarchy: Bool = true) {
            (self.titleBlock, self.library, self.hierarchy) = (titleBlock, library, hierarchy)
        }
    }

    public struct Result: @unchecked Sendable {
        public var project: KiCadSchematicProject
        /// The board netlist the schematic stands for
        public var netlist: PCBNetlist
        /// The parts placed on KiCad's stock symbols, by reference ("R1": "Device:R")
        public var stockSymbols: [String: String]
        /// The circuit's parts each of the schematic's items stands for, by the item's id: a symbol's and the wires and
        /// labels on its pins (a part of a block: the block part), a sheet's and its pins (the block part)
        public var parts: [String: [UUID]]
        /// What to know: nets whose names KiCad cannot take as they are (a slash names a sheet in KiCad), parts left
        /// without a footprint
        public var notes: [String]
    }

    /// The stock symbol that stands for each of JSpice's own parts, where its pins fit the part's pads
    public static let stockSymbols: [ElementKind: String] = [
        .resistor: "Device:R", .capacitor: "Device:C", .inductor: "Device:L", .diode: "Device:D", .zener: "Device:D_Zener",
        .led: "Device:LED", .potentiometer: "Device:R_Potentiometer", .lamp: "Device:Lamp",
        .npn: "Device:Q_NPN", .pnp: "Device:Q_PNP", .nmos: "Device:Q_NMOS", .pmos: "Device:Q_PMOS",
        .njfet: "Device:Q_NJFET_DSG", .pjfet: "Device:Q_PJFET_DSG", .pushButton: "Switch:SW_Push",
    ]

    static let step = 25400

    /// A deterministic id from a name, as KiCad writes ids
    static func uuid(_ text: String) -> String { KiCadNetlist.uuid(text).uuidString.lowercased() }

    /// The circuit as a KiCad project's schematic named `name`
    public static func project(_ circuit: Circuit, name: String, options: Options = Options()) -> Result {
        let board = PCBNetlistBuilder.netlist(circuit)
        var notes: [String] = []
        var options = options
        if options.titleBlock.isEmpty, let titleBlock = circuit.titleBlock { options.titleBlock = titleBlock }
        let flat = circuit.flattened(expandingModels: true)
        let elements = Dictionary(flat.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // the parts of each block part, by the ids they have in the flattened circuit
        var blockOf: [UUID: Int] = [:]
        var blocks: [Element] = []
        if options.hierarchy {
            func collect(_ instance: UUID, _ block: BlockDefinition, _ index: Int, depth: Int) {
                guard depth < 8 else { return }
                for inner in block.circuit.elements {
                    let id = UUID.combining(instance, inner.id)
                    blockOf[id] = index
                    if inner.kind == .block, let nested = inner.block { collect(id, nested, index, depth: depth + 1) }
                }
            }
            for element in circuit.elements where element.kind == .block {
                guard let block = element.block else { continue }
                collect(element.id, block, blocks.count, depth: 0)
                blocks.append(element)
            }
        }
        let components = board.netlist.components
        func sheetOf(_ component: PCBNetlist.Component) -> Int {
            for id in component.ids { if let uuid = UUID(uuidString: id), let block = blockOf[uuid] { return block + 1 } }
            return 0
        }
        // sheet 0 is the root; sheet k the k-th block's
        let sheetCount = blocks.count + 1
        var sheetsOfNet: [String: Set<Int>] = [:]
        var padsOfNet: [String: Int] = [:]
        for component in components {
            for pin in component.pins.values {
                sheetsOfNet[pin.net, default: []].insert(sheetOf(component))
                padsOfNet[pin.net, default: 0] += 1
            }
        }
        for name in sheetsOfNet.keys.sorted() where name.contains("/") {
            notes.append("The net \(name) is named \(name.replacingOccurrences(of: "/", with: "{slash}")) in KiCad: a slash in a label is a sheet's")
        }
        let rootID = uuid("schematic " + name)
        var sheetIDs: [String] = [rootID]
        var screens = [KiCadSchematic(uuid: rootID)]
        var paths: [String] = ["/" + rootID]
        for block in blocks {
            let sheetID = uuid("sheet " + block.id.uuidString)
            sheetIDs.append(sheetID)
            screens.append(KiCadSchematic(uuid: uuid("screen " + block.id.uuidString)))
            paths.append("/" + rootID + "/" + sheetID)
        }
        var stock: [String: String] = [:]
        var parts: [String: [UUID]] = [:]
        /// The circuit's own part an element of the flattened circuit is, or is in
        func owner(_ uuid: UUID) -> UUID? {
            if let block = blockOf[uuid] { return blocks[block].id }
            return circuit.elements.contains { $0.id == uuid } ? uuid : nil
        }
        /// The circuit's own parts a component of the board stands for (a supply's pin header: the supplies)
        func owners(_ component: PCBNetlist.Component) -> [UUID] {
            var found: [UUID] = []
            for id in board.parts[component.reference] ?? component.ids.compactMap({ UUID(uuidString: $0) }) {
                if let part = owner(id), !found.contains(part) { found.append(part) }
            }
            return found
        }

        // the symbols, one for each unit, and where their pins are
        struct Placed { var sheet: Int; var symbol: KiCadSchematic.Symbol; var library: KiCadSymbol; var order: (Int, Int) }
        var placed: [Placed] = []
        for component in components {
            let sheet = sheetOf(component)
            let first = component.ids.compactMap { UUID(uuidString: $0) }.compactMap { elements[$0] }
            let order = first.map { ($0.a.y, $0.a.x) }.min { $0 < $1 } ?? (Int.max, Int.max)
            var units: [(library: KiCadSymbol, libID: String, unit: Int, id: String)] = []
            if let element = first.first, element.kind == .part, let part = element.part {
                // a part of KiCad's: its own symbol, each of its units where JSpice has placed one
                for id in component.ids {
                    guard let uuid = UUID(uuidString: id), let unit = elements[uuid], let definition = unit.part else { continue }
                    units.append((definition.symbol, definition.libraryID, definition.unit, id.lowercased()))
                }
            } else if let element = first.first, component.units.isEmpty, let libID = stockSymbols[element.kind], let library = options.library,
                      let symbol = try? library.symbol(libID), fits(symbol, component) {
                units.append((symbol, libID, 1, (component.ids.first ?? uuid(component.reference)).lowercased()))
                stock[component.reference] = libID
            } else {
                let symbol = boxSymbol(for: component)
                for unit in 1...max(symbol.unitCount, 1) {
                    let id = unit <= component.ids.count ? component.ids[unit - 1].lowercased() : uuid(component.reference + " unit \(unit)")
                    units.append((symbol, "JSpice:" + symbol.name, unit, id))
                }
            }
            for entry in units {
                var symbol = KiCadSchematic.Symbol(libID: entry.libID, uuid: entry.id)
                symbol.unit = entry.unit
                symbol.excludedFromBOM = component.excludeFromBOM
                symbol.excludedFromBoard = component.excludeFromBoard
                symbol.doNotPopulate = component.doNotPopulate
                for fieldName in KiCadSymbol.mandatoryFields {
                    var field = entry.library.field(fieldName) ?? KiCadSymbol.Field(name: fieldName, text: "", visible: false)
                    switch fieldName {
                    case "Reference": field.text = component.reference
                    case "Value": field.text = component.value
                    case "Footprint": field.text = component.footprint
                    default: break
                    }
                    symbol.fields.append(field)
                }
                for item in entry.library.sortedItems() where item.bodyStyle <= 1 {
                    if let pin = item.pin { symbol.pins.append(.init(number: pin.number, uuid: uuid(entry.id + " pin " + pin.number + " \(symbol.pins.count)"))) }
                }
                symbol.instances = [.init(project: name, path: paths[sheet], reference: component.reference, unit: entry.unit)]
                if !screens[sheet].libSymbols.contains(where: { $0.name == entry.libID }) {
                    screens[sheet].libSymbols.append(.init(name: entry.libID, symbol: entry.library))
                }
                parts[symbol.uuid] = owners(component)
                placed.append(Placed(sheet: sheet, symbol: symbol, library: entry.library, order: order))
            }
            if component.footprint.isEmpty && !component.excludeFromBoard { notes.append("\(component.reference) has no footprint yet") }
        }

        // the net of each pin (by its pads: a stacked pin's first)
        func net(_ component: PCBNetlist.Component?, _ pin: KiCadSymbol.Pin) -> String? {
            guard let component else { return nil }
            for pad in [pin.shownNumber] + pin.padNumbers { if let net = component.pins[pad]?.net { return net } }
            return nil
        }
        let byReference = Dictionary(components.map { ($0.reference, $0) }, uniquingKeysWith: { a, _ in a })

        // the layout: each sheet's parts in rows, in the order they are drawn, each in a cell big enough for it and
        // its labels
        var cursor = [(x: Int, y: Int, row: Int)](repeating: (0, 0, 0), count: sheetCount)
        let maxWidth = 380 * 10000
        let labelRoom = (sheetsOfNet.keys.map(\.count).max() ?? 4) * 13000 + 4 * step
        var pinEnds: [(sheet: Int, point: KiCadSymbolPoint, net: String?, outward: KiCadSchematic.Spin, single: Bool, pad: String)] = []
        for k in placed.indices.sorted(by: { (placed[$0].order.0, placed[$0].order.1, $0) < (placed[$1].order.0, placed[$1].order.1, $1) }) {
            let entry = placed[k]
            let pins = entry.library.items(unit: entry.symbol.unit, bodyStyle: 1).compactMap(\.pin)
            let points = pins.map(\.position) + entry.library.items(unit: entry.symbol.unit, bodyStyle: 1).compactMap { item -> [KiCadSymbolPoint]? in
                if case .shape(let shape) = item.drawing { return [shape.start, shape.end] + shape.points }
                return nil
            }.flatMap { $0 }
            let (minX, maxX) = (points.map(\.x).min() ?? 0, points.map(\.x).max() ?? 0)
            let (minY, maxY) = (points.map(\.y).min() ?? 0, points.map(\.y).max() ?? 0)
            let width = ((maxX - minX + 2 * labelRoom) / step + 2) * step
            let height = ((maxY - minY + 6 * step) / step + 1) * step
            var c = cursor[entry.sheet]
            if c.x > 0 && c.x + width > maxWidth { (c.x, c.y, c.row) = (0, c.y + c.row, 0) }
            let origin = KiCadSymbolPoint(((c.x + labelRoom - minX) / step + 4) * step, ((c.y - minY) / step + 6) * step)
            c.x += width
            c.row = max(c.row, height)
            cursor[entry.sheet] = c
            var symbol = entry.symbol
            symbol.position = origin
            for f in symbol.fields.indices {
                symbol.fields[f].position = KiCadSymbolPoint(origin.x + symbol.fields[f].position.x, origin.y + symbol.fields[f].position.y)
            }
            placed[k].symbol = symbol
            let component = byReference[symbol.field("Reference")]
            for pin in pins {
                let net = net(component, pin)
                let outward: KiCadSchematic.Spin
                switch pin.orientation {
                case .right: outward = .left
                case .left: outward = .right
                case .up: outward = .bottom
                case .down: outward = .up
                }
                pinEnds.append((entry.sheet, symbol.place(pin.position), net, outward, (net.map { padsOfNet[$0] ?? 0 } ?? 0) <= 1,
                                symbol.field("Reference") + "." + (pin.padNumbers.first ?? pin.shownNumber)))
            }
        }
        for entry in placed { screens[entry.sheet].symbols.append(entry.symbol) }

        // the labels: a wire out of each pin, a label at its end
        func labelKind(_ net: String, sheet: Int) -> KiCadSchematic.LabelKind {
            sheet > 0 && (sheetsOfNet[net]?.count ?? 0) > 1 ? .hierarchical : .global
        }
        func addLabel(_ end: (sheet: Int, point: KiCadSymbolPoint, net: String?, outward: KiCadSchematic.Spin, single: Bool, pad: String), into screens: inout [KiCadSchematic]) {
            guard let net = end.net else { return }
            var tip = end.point
            switch end.outward {
            case .left: tip.x -= step
            case .right: tip.x += step
            case .up: tip.y -= step
            case .bottom: tip.y += step
            }
            let id = uuid("\(end.sheet) \(end.point.x) \(end.point.y) \(net)")
            screens[end.sheet].wires.append(.init(start: end.point, end: tip, uuid: uuid(id + " wire")))
            let owners = byReference[String(end.pad.prefix { $0 != "." })].map(owners) ?? []
            (parts[uuid(id + " wire")], parts[id]) = (owners, owners)
            var label = KiCadSchematic.Label(kind: labelKind(net, sheet: end.sheet), text: net, position: tip, uuid: id)
            label.spin = end.outward
            label.shape = .passive
            screens[end.sheet].labels.append(label)
        }
        var labelled = Set<String>()
        for end in pinEnds where !end.single {
            guard labelled.insert("\(end.sheet) \(end.point.x) \(end.point.y)").inserted else { continue }
            addLabel(end, into: &screens)
        }

        // the sheets of the blocks, on the root, each with a pin for each net that leaves it
        var sheetX = 4 * step
        let sheetY = ((cursor[0].y + cursor[0].row) / step + 8) * step
        for (k, block) in blocks.enumerated() {
            let sheet = k + 1
            let ports = sheetsOfNet.filter { $0.value.contains(sheet) && $0.value.count > 1 }.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let widest = ports.map(\.count).max() ?? 4
            let size = KiCadSymbolPoint(max(16, widest + 6) * step / 2 * 2, (ports.count + 2) * step)
            let position = KiCadSymbolPoint(sheetX + labelRoom, sheetY)
            let file = fileName(block, k, taken: blocks.prefix(k).enumerated().map { fileName($0.element, $0.offset, taken: []) })
            let title = block.name.trimmingCharacters(in: .whitespaces).isEmpty ? (block.block?.name ?? "Block \(sheet)") : block.name
            var box = KiCadSchematic.Sheet(position: position, size: size, uuid: sheetIDs[sheet], name: title, file: file)
            for (n, port) in ports.enumerated() {
                let point = KiCadSymbolPoint(position.x, position.y + (n + 1) * step)
                var pin = KiCadSchematic.SheetPin(name: port, position: point, side: .left, uuid: uuid("sheet pin \(sheet) \(port)"))
                pin.shape = .passive
                box.pins.append(pin)
                addLabel((0, point, port, .left, false, ""), into: &screens)
            }
            box.instances = [.init(project: name, path: "/" + rootID, page: "\(sheet + 1)")]
            parts[box.uuid] = [block.id]
            for pin in box.pins { parts[pin.uuid] = [block.id] }
            screens[0].sheets.append(box)
            sheetX += size.x + 2 * labelRoom + 4 * step
        }

        // the title block and the paper the drawing needs
        for k in screens.indices {
            screens[k].titleBlock = KiCadSchematic.TitleBlock(title: options.titleBlock.title, date: options.titleBlock.date,
                                                             revision: options.titleBlock.revision, company: options.titleBlock.company,
                                                             comments: options.titleBlock.comments)
            screens[k].rootPage = k == 0 ? "1" : nil
        }
        func project() -> KiCadSchematicProject {
            var project = KiCadSchematicProject(name: name, root: screens[0])
            for (k, block) in blocks.enumerated() {
                project.sheets[fileName(block, k, taken: blocks.prefix(k).enumerated().map { fileName($0.element, $0.offset, taken: []) })] = screens[k + 1]
            }
            return project
        }
        // a pin alone on its net: free where KiCad names its net as JSpice does, else on a label of its own
        let names = KiCadSchematicGraph(project()).padNets()
        for end in pinEnds where end.single {
            guard let net = end.net, names[end.pad] != net else { continue }
            guard labelled.insert("\(end.sheet) \(end.point.x) \(end.point.y)").inserted else { continue }
            addLabel(end, into: &screens)
        }
        for k in screens.indices {
            let extent = (screens[k].symbols.map(\.position) + screens[k].labels.map(\.position) + screens[k].sheets.map { KiCadSymbolPoint($0.position.x + $0.size.x, $0.position.y + $0.size.y) })
            let (w, h) = (Double(extent.map(\.x).max() ?? 0) / 10000 + 40, Double(extent.map(\.y).max() ?? 0) / 10000 + 50)
            screens[k].paper = ["A4", "A3", "A2", "A1", "A0"].first { (KiCadSchematic.pageSizes[$0]?.width ?? 0) >= w && (KiCadSchematic.pageSizes[$0]?.height ?? 0) >= h } ?? "A0"
        }
        return Result(project: project(), netlist: board.netlist, stockSymbols: stock, parts: parts, notes: notes)
    }

    /// A sub-sheet's file: the block's name made a file name, numbered where blocks share it
    static func fileName(_ block: Element, _ index: Int, taken: [String]) -> String {
        let base = (block.block?.name ?? "block").lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        var name = (base.isEmpty ? "block" : base) + ".kicad_sch"
        var n = 2
        while taken.contains(name) {
            name = (base.isEmpty ? "block" : base) + "-\(n).kicad_sch"
            n += 1
        }
        return name
    }

    /// Whether a stock symbol has the part's pads, each under the name JSpice's netlist gives it (or a pad JSpice does
    /// not name)
    static func fits(_ symbol: KiCadSymbol, _ component: PCBNetlist.Component) -> Bool {
        guard symbol.unitCount <= 1 else { return false }
        let pins = symbol.items.compactMap(\.pin)
        guard Set(pins.map(\.number)) == Set(component.pins.keys) else { return false }
        for pin in pins {
            let function = pinName(component.pins[pin.number]?.function ?? "", pad: pin.number)
            if !function.isEmpty && function.caseInsensitiveCompare(pin.shownName) != .orderedSame { return false }
        }
        return true
    }

    /// A pin's name from the function JSpice's netlist gives its pad ("K", or KiCad's "K_1")
    static func pinName(_ function: String, pad: String) -> String {
        // (KiCad's libraries have no spaces in pins' names: its parser makes them underscores)
        (function.hasSuffix("_" + pad) ? String(function.dropLast(pad.count + 1)) : function).replacingOccurrences(of: " ", with: "_")
    }

    /// A box symbol for a part of JSpice's own: its pads on the box's sides, by number; a package's units each a unit,
    /// the pads no unit has a unit of their own
    static func boxSymbol(for component: PCBNetlist.Component) -> KiCadSymbol {
        let prefix = String(component.reference.prefix { $0.isLetter })
        let name = (component.value.isEmpty ? "Part" : component.value).map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? String($0) : "_" }.joined()
            + "_" + component.reference
        func pins(_ pads: [String]) -> [PartDefinition.BoxPin] {
            pads.map { pad in
                let pin = component.pins[pad]
                return PartDefinition.BoxPin(name: pinName(pin?.function ?? "", pad: pad), number: pad,
                                             type: KiCadSymbol.PinType(token: pin?.type ?? "passive") ?? .passive)
            }
        }
        func box(_ pads: [String]) -> KiCadSymbol {
            let ordered = pads.sorted { KiCadSymbol.strNumCmp($0, $1) < 0 }
            let half = (ordered.count + 1) / 2
            return PartDefinition.boxSymbol(name: name, reference: prefix.isEmpty ? "U" : prefix, footprint: component.footprint,
                                            left: pins(Array(ordered.prefix(half))), right: pins(Array(ordered.dropFirst(half)).reversed()))
        }
        var units = component.units.map(\.pins).filter { !$0.isEmpty }
        if !units.isEmpty {
            let rest = Set(component.pins.keys).subtracting(units.flatMap { $0 })
            if !rest.isEmpty { units.append(Array(rest)) }
        }
        guard units.count > 1 else { return box(Array(component.pins.keys)) }
        var symbol = box(units[0])
        symbol.items = []
        for (k, pads) in units.enumerated() {
            for item in box(pads).items {
                var item = item
                item.unit = k + 1
                symbol.items.append(item)
            }
        }
        symbol.unitCount = units.count
        return symbol
    }
}
