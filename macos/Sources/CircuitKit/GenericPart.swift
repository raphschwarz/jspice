// SPDX-License-Identifier: GPL-3.0-or-later
//
// Parts without simulation models: KiCad symbols in JSpice's schematic. A part's pads and their nets' names are as
// KiCad's netlist has them, following KiCad 10.0.8:
//   eeschema/netlist_exporters/netlist_exporter_xml.cpp (NETLIST_EXPORTER_XML::makeListOfNets: a node for each pad of
//     a pin, its function and type, pads listed once),
//   eeschema/sch_pin.cpp (SCH_PIN::GetDefaultNetName, SCH_PIN::IsGlobalPower),
//   eeschema/connection_graph.cpp (CONNECTION_SUBGRAPH::ResolveDrivers: which pin names a net)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation
import KiCadKit

/// A part with no simulation model: a connector, a sensor, any chip a board needs that JSpice does not simulate.
/// It is a symbol of KiCad's libraries (or a box of the user's own, kept in KiCad's format), drawn as KiCad draws it,
/// with its value, footprint and datasheet; the symbol is kept whole in the circuit, as KiCad's schematics keep
/// theirs, so the circuit draws without the library installed. In the simulation its pins are open circuits. On
/// the board it is a footprint whose pads take the nets of the pins of their numbers.
///
/// **The grid.** KiCad draws symbols on a 1.27 mm (50 mil) grid and, by its library conventions, puts pins 2.54 mm
/// (100 mil) apart; JSpice's chips have their pins one grid unit apart. So a grid unit is 2.54 mm wherever that puts
/// every pin's end on a grid point: from the symbol's origin (nine units in ten of KiCad's stock symbols), or from
/// half a step beside it (a resistor's pins, 3.81 mm either side of its middle), which is then where the part's
/// anchor is. Where a symbol's pins need the 1.27 mm grid (a four-input gate's inputs 2.54 mm apart about an output
/// between two of them; one unit in fourteen), a grid unit is 1.27 mm for the whole symbol, every unit of it: the
/// part is drawn twice as large, and every pin's end is again exactly on a grid point. Nothing is ever stretched
/// or snapped but a pin off KiCad's own 1.27 mm grid (none of the stock symbols'), whose end goes to the nearest
/// grid point.
///
/// **Units.** A symbol of several units (an op-amp's two amplifiers and its supply pins) is placed a unit at a
/// time, as KiCad places it, each unit a part of its own named for its package and unit (U1A, U1B, U1C): the parts
/// whose names differ only in the unit's letter are one package, one footprint on the board, as JSpice's own
/// op-amps and gates are packed into theirs.
public struct PartDefinition: Codable, Hashable, Sendable {
    /// The KiCad library the symbol came from ("Connector"), or none for a part of the user's own
    public var library: String
    /// The symbol whole, with what it inherits
    public private(set) var symbol: KiCadSymbol
    /// The unit this part is, from 1
    public private(set) var unit: Int
    /// The body style, from 1 (2: De Morgan's alternative)
    public private(set) var bodyStyle: Int
    public var value: String
    /// "Library:Name", or none where the footprint is still to be chosen
    public var footprint: String
    public var datasheet: String

    /// One place wires join the part: a pin's end, or several pins' at the same point (as KiCad's libraries stack a
    /// connector's four VBUS pins, one drawn and three hidden under it: what is wired there is wired to them all)
    public struct Terminal: Hashable, Sendable {
        /// The terminal's name in netlists: its (first) pin's number
        public var name: String
        /// Where it is from the part's anchor, in grid units, before the part is turned
        public var place: GridPoint
        public var pins: [KiCadSymbol.Pin]
    }

    /// KiCad's internal units (1/10000 mm) to the grid unit: 25400 (2.54 mm) or 12700 (1.27 mm)
    public private(set) var unitsPerGrid = 25400
    /// The point of the symbol at the part's anchor: its origin, or half a step beside it
    public private(set) var origin = KiCadSymbolPoint.zero
    public private(set) var terminals: [Terminal] = []

    public init(library: String, symbol: KiCadSymbol, unit: Int = 1, bodyStyle: Int = 1) {
        self.library = library
        // its items in KiCad's own order, as a file keeps them: the same part read back from a document
        var symbol = symbol
        symbol.items = symbol.sortedItems()
        self.symbol = symbol
        self.unit = min(max(unit, 1), max(symbol.unitCount, 1))
        self.bodyStyle = min(max(bodyStyle, 1), symbol.bodyStyleCount)
        value = symbol.value
        footprint = symbol.footprint
        datasheet = symbol.datasheet == "~" ? "" : symbol.datasheet
        layOut()
    }

    enum CodingKeys: String, CodingKey { case library, symbol, unit, bodyStyle, value, footprint, datasheet }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        library = try c.decodeIfPresent(String.self, forKey: .library) ?? ""
        symbol = try c.decode(KiCadSymbol.self, forKey: .symbol)
        unit = try c.decodeIfPresent(Int.self, forKey: .unit) ?? 1
        bodyStyle = try c.decodeIfPresent(Int.self, forKey: .bodyStyle) ?? 1
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? symbol.value
        footprint = try c.decodeIfPresent(String.self, forKey: .footprint) ?? symbol.footprint
        datasheet = try c.decodeIfPresent(String.self, forKey: .datasheet) ?? ""
        layOut()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(library, forKey: .library)
        try c.encode(symbol, forKey: .symbol)
        try c.encode(unit, forKey: .unit)
        try c.encode(bodyStyle, forKey: .bodyStyle)
        try c.encode(value, forKey: .value)
        try c.encode(footprint, forKey: .footprint)
        try c.encode(datasheet, forKey: .datasheet)
    }

    /// "Library:Name", the symbol's id as KiCad writes it (the name alone for a part of the user's own)
    public var libraryID: String { library.isEmpty ? symbol.name : library + ":" + symbol.name }

    public var unitCount: Int { max(symbol.unitCount, 1) }

    /// The same part as another of its symbol's units
    public func unit(_ unit: Int) -> PartDefinition {
        var copy = self
        copy.unit = min(max(unit, 1), unitCount)
        copy.layOut()
        return copy
    }

    /// The same part in another body style
    public func bodyStyle(_ style: Int) -> PartDefinition {
        var copy = self
        copy.bodyStyle = min(max(style, 1), symbol.bodyStyleCount)
        copy.layOut()
        return copy
    }

    /// The same part with another symbol (the user's own, changed)
    public func with(symbol: KiCadSymbol) -> PartDefinition {
        var copy = self
        copy.symbol = symbol
        copy.symbol.items = symbol.sortedItems()
        copy.unit = min(unit, max(symbol.unitCount, 1))
        copy.bodyStyle = min(bodyStyle, symbol.bodyStyleCount)
        copy.layOut()
        return copy
    }

    /// The unit's letter after the package's reference (KiCad's U1A), none for a symbol of one unit
    public var unitSuffix: String { unitCount > 1 ? KiCadSymbol.unitLetters(unit) : "" }

    /// The package's reference from a part's name: the name without the unit's letter
    public func reference(of name: String) -> String {
        let suffix = unitSuffix
        guard !suffix.isEmpty, name.hasSuffix(suffix), name.count > suffix.count else { return name }
        return String(name.dropLast(suffix.count))
    }

    /// The reference's letters for a new part: the symbol's ("U", "J", "SW"), without KiCad's question mark
    public var referencePrefix: String {
        let prefix = symbol.referencePrefix.trimmingCharacters(in: CharacterSet(charactersIn: "?0123456789 "))
        return prefix.isEmpty ? "U" : prefix
    }

    /// The names of the terminals, in the order of the part's posts
    public var terminalNames: [String] { terminals.map(\.name) }

    /// The unit's pins that are drawn, and so can be wired
    public var visiblePins: [KiCadSymbol.Pin] { symbol.pins(unit: unit, bodyStyle: bodyStyle).filter(\.visible) }

    /// The unit's pins that are not drawn and are under no pin that is, so that nothing can be wired to them. A
    /// hidden power input is on the net of its name, as in KiCad (an older library's gate's VCC and GND); any other
    /// is alone on a net of its own.
    public var loosePins: [KiCadSymbol.Pin] {
        let places = Set(terminals.map(\.place))
        return symbol.pins(unit: unit, bodyStyle: bodyStyle).filter { !$0.visible && !places.contains(place(of: $0.position)) }
    }

    // MARK: - The grid

    static let step = 25400
    static let halfStep = 12700

    /// A coordinate's place on the 1.27 mm grid: 0 on the 2.54 mm grid, 1 half a step off it, nil off both
    static func parity(_ v: Int) -> Int? {
        let r = ((v % step) + step) % step
        return r == 0 ? 0 : r == halfStep ? 1 : nil
    }

    /// 25400 where every unit's pins' ends are 2.54 mm apart both ways (from the origin or half a step from it),
    /// else 12700
    public static func unitsPerGrid(for symbol: KiCadSymbol) -> Int {
        for unit in 1...max(symbol.unitCount, 1) {
            for style in 1...symbol.bodyStyleCount {
                let pins = symbol.pins(unit: unit, bodyStyle: style).filter(\.visible)
                let xs = Set(pins.map { parity($0.position.x) }), ys = Set(pins.map { parity($0.position.y) })
                if xs.count > 1 || ys.count > 1 || xs.contains(nil) || ys.contains(nil) { return halfStep }
            }
        }
        return step
    }

    private mutating func layOut() {
        unitsPerGrid = PartDefinition.unitsPerGrid(for: symbol)
        let pins = visiblePins
        origin = .zero
        if unitsPerGrid == PartDefinition.step, let first = pins.first {
            origin = KiCadSymbolPoint(PartDefinition.parity(first.position.x) == 1 ? PartDefinition.halfStep : 0,
                                      PartDefinition.parity(first.position.y) == 1 ? PartDefinition.halfStep : 0)
        }
        var found: [Terminal] = []
        var used = Set<String>()
        for (k, pin) in pins.enumerated() {
            let place = self.place(of: pin.position)
            if let t = found.firstIndex(where: { $0.place == place }) {
                found[t].pins.append(pin)
                continue
            }
            var name = pin.shownNumber.isEmpty ? (pin.shownName.isEmpty ? "pin\(k + 1)" : pin.shownName) : pin.shownNumber
            if used.contains(name) {
                var n = 2
                while used.contains("\(name)#\(n)") { n += 1 }
                name = "\(name)#\(n)"
            }
            used.insert(name)
            found.append(Terminal(name: name, place: place, pins: [pin]))
        }
        // the hidden pins under a drawn one are wired with it
        for pin in symbol.pins(unit: unit, bodyStyle: bodyStyle) where !pin.visible {
            let place = self.place(of: pin.position)
            if let t = found.firstIndex(where: { $0.place == place }) { found[t].pins.append(pin) }
        }
        terminals = found
    }

    /// The grid point (from the part's anchor, before the part is turned) of a point of the symbol
    public func place(of point: KiCadSymbolPoint) -> GridPoint {
        func grid(_ v: Int) -> Int { Int((Double(v) / Double(unitsPerGrid)).rounded()) }
        return GridPoint(grid(point.x - origin.x), grid(point.y - origin.y))
    }

    /// The box round the unit's body and pins, in grid units from the anchor (before the part is turned)
    public var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        guard let b = symbol.graphics(unit: unit, bodyStyle: bodyStyle).bounds else { return (-1, -1, 1, 1) }
        let s = Double(unitsPerGrid)
        return (Double(b.min.x - origin.x) / s, Double(b.min.y - origin.y) / s, Double(b.max.x - origin.x) / s, Double(b.max.y - origin.y) / s)
    }

    // MARK: - Net names

    /// A pin's net where nothing names it, as KiCad names it (SCH_PIN::GetDefaultNetName): Net-(U1A-VBUS), with the
    /// pad's number too where the symbol has other pins of that name or the pin is not connected, Net-(U1-Pad3) for a
    /// pin without a name; unconnected-(…) for a pin left free or of the not-connected type
    public func defaultNetName(reference: String, pin: KiCadSymbol.Pin, unconnected: Bool) -> String {
        let free = unconnected || pin.type == .noConnect
        var name = free ? "unconnected-(" : "Net-("
        let (pinName, number) = (pin.shownName, pin.shownNumber)
        let others = symbol.pins(unit: unit, bodyStyle: bodyStyle)
        let hasMultiple = others.contains { $0.shownName == pinName && $0.shownNumber != number && free == ($0.type == .noConnect) }
        func escaped(_ text: String) -> String { text.replacingOccurrences(of: "/", with: "{slash}") }
        let pad = pin.padNumbers.first ?? number
        if !pinName.isEmpty && pinName != number {
            name += reference + unitSuffix + "-" + escaped(pinName)
            if free || hasMultiple { name += "-Pad" + escaped(pad) }
        } else {
            name += reference + "-Pad" + escaped(pad)
        }
        return name + ")"
    }
}

// MARK: - On the board

/// A package's pads as KiCad's netlist has them
struct PartPads {
    /// Each pad with its net as the schematic names it (none for a pad left free), its pin's function and type
    var pins: [(pad: String, net: String?, function: String, type: String)] = []
    /// Each pad's net's name where nothing else names it, and the name of the net it is alone on when left free
    var defaults: [String: (net: String, free: String)] = [:]
    /// Pads of pins that are not drawn (and are under none that is), so can be neither wired nor left free on
    /// purpose: each alone on a net named as KiCad names a pin's net
    var dangling: Set<String> = []
    /// Nets joined inside the part (its jumper pin groups)
    var joined: [(String, String)] = []
    var notes: [String] = []
}

extension PartDefinition {
    /// The pads of the package whose units (in their order) are `units`, each a part of the netlist with its
    /// terminals' nets: a pad for each number of each pin (a stacked pin's several), on its terminal's net; a pad of
    /// two pins once; a hidden power input on the net of its name; pads the part joins inside itself on one net
    static func pads(of units: [NetlistPart], reference: String, boardNet: (String) -> String) -> PartPads {
        var notes: [String] = []
        var joined: [(String, String)] = []
        guard let definition = units.first?.part else { return PartPads() }
        var pins: [(pad: String, net: String?, function: String, type: String)] = []
        var defaults: [String: (net: String, free: String)] = [:]
        var dangling = Set<String>()
        var place: [String: Int] = [:]
        func addPin(_ pin: KiCadSymbol.Pin, net: String?, of unit: PartDefinition) {
            let pads = pin.padNumbers
            let name = pin.shownName
            for pad in pads where !pad.isEmpty {
                // the pin's function as KiCad's netlist gives it: its name and its pad
                let function = name.isEmpty ? (pads.count > 1 ? pad : "") : name + "_" + pad
                var numbered = pin
                numbered.number = pad
                let names = (unit.defaultNetName(reference: reference, pin: numbered, unconnected: false),
                             unit.defaultNetName(reference: reference, pin: numbered, unconnected: true))
                if let k = place[pad] {
                    // a pad of several pins (a number given twice): one node on a net, as KiCad lists it; on two
                    // nets, the board's pad takes the one whose name comes first, as KiCad's does (two pins left
                    // free are each on a net of their own)
                    guard let net else {
                        if pins[k].net == nil, let other = defaults[pad], KiCadSymbol.strNumCmp(names.1, other.free) < 0 {
                            pins[k] = (pad, nil, function, pin.type.token)
                            defaults[pad] = names
                        }
                        continue
                    }
                    if let other = pins[k].net, other != net {
                        notes.append("\(reference)'s pins numbered \(pad) are on different nets (\(boardNet(other)) and \(boardNet(net))): its pad \(pad) "
                                     + "takes the first by name, as KiCad's netlist gives it")
                        if KiCadSymbol.strNumCmp(net, other) >= 0 { continue }
                    }
                    pins[k] = (pad, net, function, pin.type.token)
                } else {
                    place[pad] = pins.count
                    pins.append((pad, net, function, pin.type.token))
                }
                defaults[pad] = names
            }
        }
        for part in units {
            guard let unit = part.part else { continue }
            for terminal in unit.terminals {
                // (a pin of the not-connected type joins nothing, whatever is drawn onto it or stacked with it: it
                // is alone on a net of its own, as KiCad has it)
                for pin in terminal.pins { addPin(pin, net: pin.type == .noConnect ? nil : part.connections[terminal.name], of: unit) }
            }
            // a hidden power input is on the net of its name, as KiCad has it; another hidden pin on a net of its own
            for pin in unit.loosePins {
                let power = pin.type == .powerIn && !pin.shownName.isEmpty
                addPin(pin, net: power ? pin.shownName : nil, of: unit)
                if !power { dangling.formUnion(pin.padNumbers) }
            }
        }
        // pads joined inside the part (KiCad's jumper pin groups): one net
        for group in definition.symbol.jumperPinGroups {
            let members = group.compactMap { place[$0] }
            guard let net = members.compactMap({ pins[$0].net }).min(by: { KiCadSymbol.strNumCmp($0, $1) < 0 }) else { continue }
            for k in members {
                if let other = pins[k].net, other != net { joined.append((other, net)) }
                pins[k].net = net
            }
        }
        return PartPads(pins: pins, defaults: defaults, dangling: dangling.filter { pad in place[pad].map { pins[$0].net == nil } ?? false },
                        joined: joined, notes: notes)
    }

    /// Which of two pins' names KiCad gives a net (CONNECTION_SUBGRAPH::ResolveDrivers): one that is the pin's own
    /// before one made of its pad's number, then the first as text. Nil where neither pin has a name of its own,
    /// which JSpice orders its own way (by reference and pad, as numbers).
    static func prefers(_ a: String?, to b: String?) -> Bool? {
        let own: (String?) -> String? = { $0.flatMap { $0.contains("-Pad") ? nil : $0 } }
        switch (own(a), own(b)) {
        case (nil, nil): return nil
        case (.some, nil): return true
        case (nil, .some): return false
        case (.some(let x), .some(let y)): return x < y
        }
    }
}

// MARK: - A part of the user's own

extension PartDefinition {
    /// A pin of a box symbol
    public struct BoxPin: Hashable, Sendable {
        public var name: String
        public var number: String
        public var type: KiCadSymbol.PinType

        public init(name: String, number: String, type: KiCadSymbol.PinType = .passive) {
            (self.name, self.number, self.type) = (name, number, type)
        }
    }

    /// A box symbol with pins down its sides, as KiCad's library conventions draw a chip: the box about the origin,
    /// filled with the body's background colour, pins 2.54 mm long and 2.54 mm apart on the 2.54 mm grid, their
    /// names inside the box, the reference above it and the value below
    public static func boxSymbol(name: String, reference: String = "U", footprint: String = "", datasheet: String = "", description: String = "",
                                 left: [BoxPin] = [], right: [BoxPin] = [], top: [BoxPin] = [], bottom: [BoxPin] = []) -> KiCadSymbol {
        let step = PartDefinition.step
        let rows = max(left.count, right.count, 1)
        let columns = max(top.count, bottom.count)
        // the box wide enough for the names facing each other (a letter of KiCad's font is about a millimetre wide)
        let widest = (left.map(\.name.count).max() ?? 0) + (right.map(\.name.count).max() ?? 0)
        let halfWidth = max(2, (columns + 2) / 2 + 1, Int((Double(widest) * 1.1 / 2 / 2.54).rounded(.up)) + 1)
        let firstRow = -(rows / 2)                       // the first pin's row, in steps (y downwards)
        // and tall enough for the names of the pins on its top and bottom, which run up and down inside it
        func band(_ pins: [BoxPin]) -> Int { pins.isEmpty ? 0 : Int((Double(pins.map(\.name.count).max() ?? 0) * 1.1 / 2.54).rounded(.up)) }
        let (topEdge, bottomEdge) = ((firstRow - 1 - band(top)) * step, (firstRow + rows + band(bottom)) * step)
        var symbol = KiCadSymbol(name: name)
        symbol.pinNameOffset = 10160
        symbol[field: "Reference"] = reference.isEmpty ? "U" : reference
        symbol[field: "Value"] = name
        symbol[field: "Footprint"] = footprint
        symbol[field: "Datasheet"] = datasheet
        symbol[field: "Description"] = description
        for k in symbol.fields.indices {
            switch symbol.fields[k].name {
            case "Reference":
                symbol.fields[k].position = KiCadSymbolPoint(-halfWidth * step, topEdge - 12700)
                symbol.fields[k].effects.horizontal = .left
            case "Value":
                symbol.fields[k].position = KiCadSymbolPoint(-halfWidth * step, bottomEdge + 12700)
                symbol.fields[k].effects.horizontal = .left
            default:
                symbol.fields[k].visible = false
            }
        }
        var box = KiCadSymbol.Shape(kind: .rectangle)
        box.start = KiCadSymbolPoint(-halfWidth * step, topEdge)
        box.end = KiCadSymbolPoint(halfWidth * step, bottomEdge)
        box.stroke.width = 2540
        box.fill.type = .background
        symbol.items.append(KiCadSymbol.Item(unit: 1, bodyStyle: 1, drawing: .shape(box)))
        func add(_ pin: BoxPin, at position: KiCadSymbolPoint, _ orientation: KiCadSymbol.PinOrientation) {
            var p = KiCadSymbol.Pin()
            (p.name, p.number, p.type, p.position, p.orientation, p.length) = (pin.name.isEmpty ? "~" : pin.name, pin.number, pin.type, position, orientation, step)
            symbol.items.append(KiCadSymbol.Item(unit: 1, bodyStyle: 1, drawing: .pin(p)))
        }
        for (k, pin) in left.enumerated() { add(pin, at: KiCadSymbolPoint(-(halfWidth + 1) * step, (firstRow + k) * step), .right) }
        for (k, pin) in right.enumerated() { add(pin, at: KiCadSymbolPoint((halfWidth + 1) * step, (firstRow + k) * step), .left) }
        for (k, pin) in top.enumerated() { add(pin, at: KiCadSymbolPoint((k - (top.count - 1) / 2) * step, topEdge - step), .down) }
        for (k, pin) in bottom.enumerated() { add(pin, at: KiCadSymbolPoint((k - (bottom.count - 1) / 2) * step, bottomEdge + step), .up) }
        symbol.items = symbol.sortedItems()
        return symbol
    }
}

/// The parts the user has made, kept in one library file in KiCad's format (JSpice.kicad_sym), which KiCad's symbol
/// editor reads and its library table can hold
public enum PartLibrary {
    public static let name = "JSpice"

    public static var file: URL {
        if let path = ProcessInfo.processInfo.environment["JSPICE_PARTS"] { return URL(fileURLWithPath: path) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".jspice")
        return base.appendingPathComponent("JSpice/Parts/JSpice.kicad_sym")
    }

    /// Every part of the user's own, in the file's order
    public static func all(in file: URL = file) -> [KiCadSymbol] {
        guard let text = try? String(contentsOf: file, encoding: .utf8), let read = try? KiCadSymbol.readLibrary(text) else { return [] }
        let byName = Dictionary(read.symbols.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
        return read.symbols.map { symbol in
            var parents: [KiCadSymbol] = []
            var next = symbol.extends
            while let name = next, let parent = byName[name], parents.count < 32 {
                parents.append(parent)
                next = parent.extends
            }
            return symbol.flattened(parents: parents)
        }
    }

    /// Saves a part, replacing one of its name, the file written as KiCad writes a symbol library
    public static func save(_ symbol: KiCadSymbol, in file: URL = file) throws {
        try KiCadSymbolLibrary.save(symbol, to: file)
    }

    public static func delete(named name: String, in file: URL = file) throws {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let symbols = try KiCadSymbol.readLibrary(text).symbols.filter { $0.name != name && $0.extends != name }
        try KiCadSymbol.libraryText(symbols).write(to: file, atomically: true, encoding: .utf8)
    }
}

// MARK: - In a circuit

extension Element {
    /// A part's pins' ends: each terminal's place from the anchor `a`, the symbol's x along the part's axis and its y
    /// across it (mirrored when the part is flipped)
    public var partPins: [GridPoint] {
        guard let part else { return [] }
        let (x, y) = partAxes
        return part.terminals.map { a + x * $0.place.x + y * $0.place.y }
    }

    /// The directions on the schematic of the symbol's x (to the right as KiCad draws it) and y (downwards) axes
    public var partAxes: (x: GridPoint, y: GridPoint) { (axisDirection, perpendicular) }

    /// Whether the simulation has a model for the part (a part without one stamps nothing: its pins are open)
    public var isSimulated: Bool { kind != .part }

    /// The reference of the package the part is a unit of on a board (U1 for U1A), its own name otherwise
    public var packageReference: String { kind == .part ? (part?.reference(of: name) ?? name) : name }
}

extension Circuit {
    /// The parts the simulation leaves out, by name: those without a model, whose pins are open circuits
    public var unsimulatedParts: [String] {
        elements.filter { !$0.isSimulated }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The units of the package `reference` of the symbol `libraryID`
    public func units(ofPackage reference: String, libraryID: String) -> [Element] {
        elements.filter { $0.kind == .part && $0.part?.libraryID == libraryID && $0.packageReference == reference }
    }

    /// The name and unit for another part of `definition`'s symbol: the next unit of a package of it that is not
    /// whole yet (U1B after U1A), else the first unit of a new package (the lowest number free: U2A)
    public func nextUnit(of definition: PartDefinition) -> (name: String, unit: Int) {
        let prefix = definition.referencePrefix
        let parts = elements.filter { $0.kind == .part }
        if definition.unitCount > 1 {
            var packages: [String: Set<Int>] = [:]
            for element in parts where element.part?.libraryID == definition.libraryID {
                packages[element.packageReference, default: []].insert(element.part?.unit ?? 1)
            }
            for reference in packages.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                if let free = (1...definition.unitCount).first(where: { !(packages[reference]?.contains($0) ?? false) }) {
                    return (reference + KiCadSymbol.unitLetters(free), free)
                }
            }
        }
        let used = Set(elements.map(\.name)).union(parts.map(\.packageReference))
        var n = 1
        while used.contains("\(prefix)\(n)") { n += 1 }
        return ("\(prefix)\(n)" + (definition.unitCount > 1 ? KiCadSymbol.unitLetters(1) : ""), 1)
    }

    /// A name for a part that comes without one (a copy, pasted or duplicated): its symbol's reference letters, the
    /// lowest number whose package has no such unit yet, and its unit's letter (a copy of U1B where U1 is whole is U2B)
    func partName(for element: Element) -> String {
        guard let part = element.part else { return uniqueName(for: .part) }
        let (prefix, suffix) = (part.referencePrefix, part.unitSuffix)
        let names = Set(elements.map(\.name))
        // the references of everything else: other kinds' names, and other symbols' packages
        let taken = Set(elements.filter { $0.kind != .part || $0.part?.libraryID != part.libraryID }.map(\.packageReference))
        var n = 1
        while names.contains("\(prefix)\(n)\(suffix)") || taken.contains("\(prefix)\(n)") { n += 1 }
        return "\(prefix)\(n)\(suffix)"
    }

    /// A part of `definition` at `position`, its symbol's x axis along `direction` (to the right by default), named
    /// as `nextUnit` names it. Returns its id.
    @discardableResult
    public mutating func addPart(_ definition: PartDefinition, at position: GridPoint, direction: GridPoint = GridPoint(1, 0), flipped: Bool = false) -> UUID {
        let next = nextUnit(of: definition)
        var element = Element(kind: .part, name: next.name, a: position, b: position + direction, flipped: flipped)
        element.part = definition.unit(next.unit)
        return add(element)
    }

    /// Changes what every unit of a part's package shares (its value, footprint and datasheet)
    public mutating func updatePackage(of id: UUID, _ change: (inout PartDefinition) -> Void) {
        guard let element = self[id], element.kind == .part, let part = element.part else { return }
        let reference = element.packageReference
        for i in elements.indices where elements[i].kind == .part && elements[i].part?.libraryID == part.libraryID
            && elements[i].packageReference == reference {
            guard var definition = elements[i].part else { continue }
            change(&definition)
            elements[i].part = definition
        }
    }
}
