// SPDX-License-Identifier: GPL-3.0-or-later
//
// What a KiCad schematic connects: its pins, wires, junctions, labels and sheet pins gathered into nets, the nets
// named, across every sheet of the hierarchy, as KiCad's connection graph gathers and names them; and the netlist
// KiCad exports from that. Follows KiCad 10.0.8:
//   eeschema/connection_graph.cpp (CONNECTION_GRAPH::Recalculate, updateItemConnectivity, updateSymbolConnectivity,
//     buildItemSubGraphs, resolveAllDrivers, collectAllDriverValues, generateGlobalPowerPinSubGraphs,
//     processSubGraphs, buildConnectionGraph, propagateToNeighbors; CONNECTION_SUBGRAPH::ResolveDrivers,
//     GetDriverPriority, driverName, Absorb, AddItem), eeschema/sch_connection.cpp (Clone, recacheName, IsDriver),
//   eeschema/sch_pin.cpp (GetDefaultNetName, IsGlobalPower, IsLocalPower, IsStacked, ConnectionPropagatesTo),
//   eeschema/sch_line.cpp, sch_label.cpp (UpdateDanglingState, HitTest), eeschema/sch_screen.cpp (TestDanglingEnds,
//     GetSheets, GetBusesAndWires), eeschema/sch_sheet_path.cpp (BuildSheetList, SortByPageNumbers,
//     PathHumanReadable, Cmp), eeschema/sch_sheet.cpp (ComparePageNum), libs/kimath/src/trigo.cpp (TestSegmentHit),
//   eeschema/netlist_exporters/netlist_exporter_xml.cpp (makeListOfNets, makeSymbols), common/string_utils.cpp
//     (EscapeString for net names)
// Buses (bus wires, bus entries, bus labels and aliases), text variables in labels and net classes are not ported.
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

/// The connection graph of a schematic: KiCad's CONNECTION_GRAPH, for schematics without buses
public final class KiCadSchematicGraph {
    public typealias Point = KiCadSymbolPoint

    /// One showing of a sheet: KiCad's SCH_SHEET_PATH
    public struct SheetPath: Hashable, Sendable {
        /// The root sheet's id, then each sheet's down to this one
        public var ids: [String]
        /// The sheets' names below the root
        public var names: [String]
        /// The sheet's file ("" for the root's)
        public var file: String
        public var page: String
        var virtualPage = 0

        /// "/root-id/sheet-id…", as symbols' instances name it (KIID_PATH::AsString)
        public var path: String { "/" + ids.joined(separator: "/") }
        /// "/", "/Amplifier/": the prefix of the sheet's own nets' names (PathHumanReadable)
        public var humanReadable: String { "/" + names.map { KiCadSchematicGraph.escaped($0) + "/" }.joined() }
        /// The same as a report shows it, the sheets' names as they are
        public var title: String { "/" + names.map { $0 + "/" }.joined() }
    }

    public enum NodeKind: Int, Sendable { case pin, wire, junction, noConnect, label, sheetPin }

    /// CONNECTION_SUBGRAPH::PRIORITY
    enum Priority: Int, Comparable {
        case invalid = -1, none, pin, sheetPin, hierLabel, localLabel, localPowerPin, globalPowerPin, global
        static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    /// SCH_CONNECTION, for a net
    final class Connection {
        var name = ""
        var suffix = ""
        var sheet: Int
        weak var driver: Node?
        var isNet = false
        unowned let graph: KiCadSchematicGraph

        init(sheet: Int, graph: KiCadSchematicGraph) { (self.sheet, self.graph) = (sheet, graph) }

        func clone(_ other: Connection) {
            (name, suffix, sheet, driver, isNet) = (other.name, other.suffix, other.sheet, other.driver, other.isNet)
        }

        /// SCH_CONNECTION::Name: with the sheet's path unless a global label or an ordinary pin names the net
        func fullName(ignoreSheet: Bool = false) -> String {
            let cached = name.isEmpty ? "<NO NET>" : name + suffix
            if ignoreSheet || !isNet { return cached }
            var prepend = true
            if let driver {
                if driver.kind == .label && driver.labelKind == .global { prepend = false }
                if driver.kind == .pin { prepend = driver.isLocalPower }
            }
            return prepend ? graph.sheets[sheet].humanReadable + cached : cached
        }
    }

    /// An item of a sheet on one of the sheet's paths: a pin of a symbol, a wire, a junction, a no-connect flag, a
    /// label or a sheet's pin
    public final class Node {
        public let kind: NodeKind
        /// The index of its sheet path in `sheets`
        public let sheet: Int
        /// The item's id in its file (a pin's own)
        public let uuid: String
        public internal(set) var position: Point
        /// A wire's other end
        public internal(set) var end: Point
        /// Its place in the order KiCad holds items in (the order of their making)
        let serial: Int
        // a pin's
        public internal(set) var symbolIndex = -1
        public internal(set) var pin = KiCadSymbol.Pin()
        var library: KiCadSymbol?
        var pinUnit = 0
        // a label's or a sheet pin's
        public internal(set) var labelKind = KiCadSchematic.LabelKind.local
        public internal(set) var text = ""
        public internal(set) var shape = KiCadSchematic.LabelShape.input
        /// A sheet pin's sheet, by its index among its screen's sheets
        var sheetIndex = -1
        var connected: [Node] = []
        var subgraph: Subgraph?
        var subgraphCode = 0
        var connection: Connection
        public internal(set) var startDangling = true
        public internal(set) var endDangling = true
        public internal(set) var dangling = true
        unowned let graph: KiCadSchematicGraph

        init(_ kind: NodeKind, sheet: Int, uuid: String, position: Point, graph: KiCadSchematicGraph) {
            (self.kind, self.sheet, self.uuid, self.position, self.end, self.graph) = (kind, sheet, uuid, position, position, graph)
            serial = graph.nodes.count
            connection = Connection(sheet: sheet, graph: graph)
        }

        func connect(_ other: Node) {
            if !connected.contains(where: { $0 === other }) { connected.append(other) }
        }

        /// The placed symbol a pin is of
        public var symbol: KiCadSchematic.Symbol? {
            kind == .pin ? graph.screens[graph.sheets[sheet].file]?.symbols[symbolIndex] : nil
        }

        /// The symbol's reference on the node's sheet path (SCH_SYMBOL::GetRef), with its unit's letter if asked
        public func reference(withUnit: Bool = false) -> String {
            guard let symbol else { return "" }
            return graph.reference(symbol, sheet: sheet, library: library, withUnit: withUnit)
        }

        public var type: KiCadSymbol.PinType { pin.type }
        /// SCH_PIN::IsGlobalPower: a power symbol's power input, or (as older libraries have them) a part's power
        /// input that is not drawn
        public var isGlobalPower: Bool {
            guard kind == .pin, pin.type == .powerIn, let library else { return false }
            if library.power == .global { return true }
            if library.power == .local { return false }
            return !pin.visible
        }
        public var isLocalPower: Bool { kind == .pin && pin.type == .powerIn && library?.power == .local }
        public var isPower: Bool { isGlobalPower || isLocalPower }
        var symbolIsPower: Bool { library?.isPower ?? false }

        /// SCH_PIN::IsStacked: pins of one symbol at one point with one name, of one type (or one of them passive)
        func isStacked(_ other: Node) -> Bool {
            func loose(_ t: KiCadSymbol.PinType) -> Bool { t == .passive || t == .free }
            return sheet == other.sheet && symbolIndex == other.symbolIndex && position == other.position && pin.name == other.pin.name
                && (pin.type == other.pin.type || loose(pin.type) || loose(other.pin.type))
        }

        /// SCH_ITEM::ConnectionPropagatesTo: a pin of the not-connected type joins nothing
        var propagates: Bool { !(kind == .pin && pin.type == .noConnect) }

        var isDriver: Bool { kind == .pin || kind == .label || kind == .sheetPin }

        /// The net's name the node is on, as the netlist has it (SCH_CONNECTION::Name of its subgraph's driver)
        public var netName: String { graph.resolved(subgraph)?.driverConnection?.fullName() ?? "" }
    }

    /// CONNECTION_SUBGRAPH: the items of one sheet path joined by wires
    final class Subgraph {
        let code: Int
        let sheet: Int
        var items: [Node] = []
        var drivers: [Node] = []
        var hierPins: [Node] = []
        var hierPorts: [Node] = []
        var noConnect: Node?
        var driver: Node?
        var driverConnection: Connection?
        var absorbed = false
        weak var absorbedBy: Subgraph?
        var absorbedSubgraphs: [Subgraph] = []
        var dirty = false
        var strongDriver = false
        var localDriver = false
        var multipleDrivers = false
        weak var hierParent: Subgraph?
        var hierChildren: [Subgraph] = []
        unowned let graph: KiCadSchematicGraph

        init(code: Int, sheet: Int, graph: KiCadSchematicGraph) { (self.code, self.sheet, self.graph) = (code, sheet, graph) }

        /// The items in KiCad's order (a std::set of pointers: the order the items were made in)
        var ordered: [Node] { items.sorted { $0.serial < $1.serial } }
        var orderedDrivers: [Node] { drivers.sorted { $0.serial < $1.serial } }

        func add(_ item: Node) {
            if !items.contains(where: { $0 === item }) { items.append(item) }
            if item.isDriver && !drivers.contains(where: { $0 === item }) { drivers.append(item) }
            if item.kind == .sheetPin && !hierPins.contains(where: { $0 === item }) { hierPins.append(item) }
            if item.kind == .label && item.labelKind == .hierarchical && !hierPorts.contains(where: { $0 === item }) { hierPorts.append(item) }
        }

        /// CONNECTION_SUBGRAPH::driverName
        func name(of item: Node) -> String {
            switch item.kind {
            case .pin: return graph.defaultNetName(item, forceNoConnect: noConnect != nil)
            default: return KiCadSchematicGraph.escaped(item.text)
            }
        }

        var netName: String {
            guard driver != nil, !dirty, let driverConnection else { return "" }
            return driverConnection.fullName()
        }

        /// CONNECTION_SUBGRAPH::ResolveDrivers
        @discardableResult
        func resolveDrivers() -> Bool {
            var highest = Priority.invalid
            var candidates: [Node] = []
            var strong: [Node] = []
            driver = nil
            for item in orderedDrivers {
                let priority = graph.priority(item)
                if priority == .pin && item.reference().hasPrefix("#") { continue }
                if priority >= .hierLabel { strong.append(item) }
                if priority > highest {
                    candidates = [item]
                    highest = priority
                } else if !candidates.isEmpty && priority == highest {
                    candidates.append(item)
                }
            }
            if highest >= .hierLabel { strongDriver = true }
            localDriver = highest < .globalPowerPin
            if !candidates.isEmpty {
                // pins of power symbols first (global, then local), then a sheet's output pins, then names that are a
                // pin's own before those made of its pad, then by name
                func precedes(_ a: Node, _ b: Node) -> Bool {
                    if a.kind == .pin && b.kind == .pin {
                        let (ag, bg) = (a.library?.power == .global, b.library?.power == .global)
                        if ag != bg { return ag }
                        let (al, bl) = (a.library?.power == .local, b.library?.power == .local)
                        if al != bl { return al }
                    }
                    if a.kind == .sheetPin && b.kind == .sheetPin && a.shape != b.shape {
                        if a.shape == .output { return true }
                        if b.shape == .output { return false }
                    }
                    let (an, bn) = (name(of: a), name(of: b))
                    let (aLow, bLow) = (an.contains("-Pad"), bn.contains("-Pad"))
                    if aLow != bLow { return !aLow }
                    return KiCadSchematicGraph.precedes(an, bn)
                }
                driver = candidates.enumerated().sorted { precedes($0.element, $1.element) || (!precedes($1.element, $0.element) && $0.offset < $1.offset) }
                    .first?.element
            }
            if strong.count > 1 { multipleDrivers = true }
            if strongDriver { drivers = strong }
            if let driver {
                driverConnection = driver.connection
                driver.connection.name = name(of: driver)
                driver.connection.isNet = true
                driver.connection.driver = driver
            } else {
                driverConnection = nil
            }
            return driver != nil
        }

        /// CONNECTION_SUBGRAPH::Absorb
        func absorb(_ other: Subgraph) {
            for item in other.items {
                item.subgraphCode = code
                item.subgraph = self
                add(item)
            }
            absorbedSubgraphs.append(other)
            absorbedSubgraphs += other.absorbedSubgraphs
            multipleDrivers = multipleDrivers || other.multipleDrivers
            (other.absorbed, other.dirty, other.driver, other.driverConnection) = (true, false, nil, nil)
            other.absorbedBy = self
            for child in other.absorbedSubgraphs { child.absorbedBy = self }
        }

        func updateItemConnections() {
            guard let driverConnection else { return }
            for item in items where item.connection !== driverConnection { item.connection.clone(driverConnection) }
        }
    }

    public private(set) var sheets: [SheetPath] = []
    var screens: [String: KiCadSchematic] = [:]
    var libraries: [String: [String: KiCadSymbol]] = [:]
    public private(set) var nodes: [Node] = []
    var subgraphs: [Subgraph] = []
    var driverSubgraphs: [Subgraph] = []
    var globalPowerPins: [Node] = []
    var netNameToSubgraphs: [String: [Subgraph]] = [:]
    var sheetToSubgraphs: [Int: [Subgraph]] = [:]
    var localLabelCache = Set<String>()
    var globalLabelCache = Set<String>()
    var netCodes: [String: Int] = [:]
    /// The nets: each name's subgraphs (CONNECTION_GRAPH::GetNetMap), in the order they were first named
    var netMap: [(name: String, subgraphs: [Subgraph])] = []
    var lastSubgraphCode = 1
    /// The nodes of each sheet path, in the order of their making
    var nodesOfSheet: [[Node]] = []
    /// Each sheet path's parent's index (-1 for the root) and the index among the parent's screen's sheets of the sheet it shows
    var parents: [(parent: Int, sheet: Int)] = []
    /// The sheet paths in the order of their making, depth first (SCHEMATIC::BuildUnorderedSheetList), by index
    var unorderedSheets: [Int] = []

    public let project: KiCadSchematicProject

    public init(_ project: KiCadSchematicProject) {
        self.project = project
        screens[""] = project.root
        for (file, sheet) in project.sheets { screens[file] = sheet }
        for (file, screen) in screens {
            libraries[file] = Dictionary(screen.libSymbols.map { ($0.name, $0.symbol) }, uniquingKeysWith: { a, _ in a })
        }
        buildSheetList()
        for index in sheets.indices { updateItemConnectivity(sheet: index) }
        buildConnectionGraph()
    }

    // MARK: Names

    /// EscapeString for a net's name: a slash is the hierarchy's
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "/", with: "{slash}").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
    }

    /// wxString's order: by code point
    static func precedes(_ a: String, _ b: String) -> Bool { a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) }

    func library(of symbol: KiCadSchematic.Symbol, file: String) -> KiCadSymbol? { libraries[file]?[symbol.libName ?? symbol.libID] }

    /// The symbol's reference and unit on a sheet path: its instance's there, else its reference field's
    func instance(_ symbol: KiCadSchematic.Symbol, sheet: Int) -> (reference: String, unit: Int) {
        let path = sheets[sheet].path
        if let found = symbol.instances.first(where: { $0.path == path }) {
            return (found.reference.isEmpty ? symbol.field("Reference") : found.reference, found.unit)
        }
        return (symbol.field("Reference"), symbol.unit)
    }

    func reference(_ symbol: KiCadSchematic.Symbol, sheet: Int, library: KiCadSymbol?, withUnit: Bool = false) -> String {
        let found = instance(symbol, sheet: sheet)
        guard withUnit, let library, library.unitCount > 1 else { return found.reference }
        return found.reference + library.unitName(found.unit)
    }

    func priority(_ item: Node) -> Priority {
        switch item.kind {
        case .sheetPin: return .sheetPin
        case .label: return item.labelKind == .hierarchical ? .hierLabel : item.labelKind == .local ? .localLabel : .global
        case .pin:
            if item.isGlobalPower { return .globalPowerPin }
            if item.isLocalPower { return .localPowerPin }
            guard let symbol = item.symbol else { return .none }
            if symbol.excludedFromBoard || (item.library?.referencePrefix.hasPrefix("#") ?? false) { return .none }
            return .pin
        default: return .none
        }
    }

    /// boost's hash of a UUID's sixteen bytes (KIID::Hash), for the net names of symbols without a number
    static func hash(uuid: String) -> UInt64 {
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        var seed: UInt64 = 0
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            let byte = UInt64(hex[index..<next], radix: 16) ?? 0
            seed ^= byte &+ 0x9e37_79b9 &+ (seed << 6) &+ (seed >> 2)
            index = next
        }
        return seed
    }

    /// SCH_PIN::GetDefaultNetName
    func defaultNetName(_ node: Node, forceNoConnect: Bool) -> String {
        guard let symbol = node.symbol else { return "" }
        let pin = node.pin
        if node.isGlobalPower || node.isLocalPower {
            if node.symbolIsPower { return KiCadSchematicGraph.escaped(symbol.field("Value")) }
            return KiCadSchematicGraph.escaped(pin.name)
        }
        let unconnected = forceNoConnect || pin.type == .noConnect
        var name = unconnected ? "unconnected-(" : "Net-("
        let unit = instance(symbol, sheet: node.sheet).unit
        let pins = node.library?.items.filter { ($0.unit == 0 || $0.unit == unit) && ($0.bodyStyle == 0 || $0.bodyStyle == symbol.bodyStyle) }.compactMap(\.pin) ?? []
        let hasMultiple = pins.contains { $0.shownName == pin.shownName && $0.shownNumber != pin.shownNumber && unconnected == ($0.type == .noConnect) }
        let (shownName, shownNumber) = (pin.shownName, pin.shownNumber)
        let effectivePad = pin.padNumbers.first ?? shownNumber
        let reference = reference(symbol, sheet: node.sheet, library: node.library)
        if reference.hasSuffix("?") {
            name += reference + String(format: "-%08x", UInt32(truncatingIfNeeded: KiCadSchematicGraph.hash(uuid: symbol.uuid)))
            name += "-Pad" + (effectivePad != shownNumber && !effectivePad.isEmpty ? effectivePad : pin.number) + ")"
        } else if !shownName.isEmpty && shownName != shownNumber {
            name += self.reference(symbol, sheet: node.sheet, library: node.library, withUnit: true) + "-" + KiCadSchematicGraph.escaped(shownName)
            if unconnected || hasMultiple { name += "-Pad" + KiCadSchematicGraph.escaped(effectivePad) }
            name += ")"
        } else {
            name += reference + "-Pad" + KiCadSchematicGraph.escaped(effectivePad) + ")"
        }
        return name
    }

    func resolved(_ subgraph: Subgraph?) -> Subgraph? {
        var found = subgraph
        while let current = found, current.absorbed, let by = current.absorbedBy { found = by }
        return found
    }

    // MARK: The sheets

    /// SCH_SHEET::ComparePageNum
    static func comparePages(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let (na, nb) = (Int(a), Int(b))
        if let na, let nb { return na < nb ? -1 : 1 }
        if na != nil { return -1 }
        if nb != nil { return 1 }
        return KiCadSymbol.strNumCmp(a, b) < 0 ? -1 : 1
    }

    /// The sheet paths: the root, then its sheets depth first (a screen's sheets by place, as SCH_SCREEN::GetSheets
    /// gives them), then by page
    private func buildSheetList() {
        var list: [(path: SheetPath, parent: Int, sheet: Int)] = []
        func build(_ path: SheetPath, parent: Int, sheet: Int, depth: Int) {
            var path = path
            path.virtualPage = list.count + 1
            let index = list.count
            list.append((path, parent, sheet))
            guard depth < 32, let screen = screens[path.file] else { return }
            let children = screen.sheets.enumerated().sorted { a, b in
                if a.element.position.x != b.element.position.x { return a.element.position.x < b.element.position.x }
                if a.element.position.y != b.element.position.y { return a.element.position.y < b.element.position.y }
                return a.element.uuid < b.element.uuid
            }
            for (k, child) in children where child.file != path.file && screens[child.file] != nil {
                let page = child.instances.first { $0.path == path.path }?.page ?? ""
                build(SheetPath(ids: path.ids + [child.uuid], names: path.names + [child.name], file: child.file, page: page),
                      parent: index, sheet: k, depth: depth + 1)
            }
        }
        build(SheetPath(ids: [project.root.uuid], names: [], file: "", page: project.root.rootPage ?? "1"), parent: -1, sheet: -1, depth: 0)
        let order = list.indices.sorted { a, b in
            let c = KiCadSchematicGraph.comparePages(list[a].path.page, list[b].path.page)
            return c != 0 ? c < 0 : list[a].path.virtualPage < list[b].path.virtualPage
        }
        var place = [Int](repeating: 0, count: list.count)
        for (new, old) in order.enumerated() { place[old] = new }
        sheets = order.map { list[$0].path }
        parents = order.map { (list[$0].parent < 0 ? -1 : place[list[$0].parent], list[$0].sheet) }
        unorderedSheets = list.indices.map { place[$0] }
        nodesOfSheet = Array(repeating: [], count: sheets.count)
    }

    /// The index of the sheet path a sheet of `sheet`'s screen shows
    func child(of sheet: Int, sheetIndex: Int) -> Int? {
        sheets.indices.first { parents[$0].parent == sheet && parents[$0].sheet == sheetIndex }
    }

    // MARK: What touches what

    /// TestSegmentHit
    static func segmentHit(_ p: Point, _ a: Point, _ b: Point, _ distance: Int) -> Bool {
        let (xmin, xmax, ymin, ymax) = (min(a.x, b.x), max(a.x, b.x), min(a.y, b.y), max(a.y, b.y))
        if ymin - p.y > distance || p.y - ymax > distance { return false }
        if xmin - p.x > distance || p.x - xmax > distance { return false }
        if a.x == b.x && p.y > ymin && p.y < ymax { return abs(a.x - p.x) <= distance }
        if a.y == b.y && p.x > xmin && p.x < xmax { return abs(a.y - p.y) <= distance }
        // the point's distance from the segment, squared (SEG::SquaredDistance)
        let (dx, dy) = (Double(b.x - a.x), Double(b.y - a.y))
        let length = dx * dx + dy * dy
        var t = length == 0 ? 0 : (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / length
        t = min(max(t, 0), 1)
        let (nx, ny) = ((Double(a.x) + t * dx).rounded(), (Double(a.y) + t * dy).rounded())
        let d = (nx - Double(p.x)) * (nx - Double(p.x)) + (ny - Double(p.y)) * (ny - Double(p.y))
        return d < Double((distance + 1) * (distance + 1))
    }

    /// Whether a point is on a segment, its ends included (IsPointOnSegment)
    static func onSegment(_ p: Point, _ a: Point, _ b: Point) -> Bool {
        let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        guard cross == 0 else { return false }
        return p.x >= min(a.x, b.x) && p.x <= max(a.x, b.x) && p.y >= min(a.y, b.y) && p.y <= max(a.y, b.y)
    }

    /// CONNECTION_GRAPH::updateItemConnectivity for one sheet path, then the sheet's dangling ends
    /// (SCH_SCREEN::TestDanglingEnds): what is at one point is joined, a junction joins the wires it is on, a label
    /// the wire it is on
    private func updateItemConnectivity(sheet index: Int) {
        guard let screen = screens[sheets[index].file] else { return }
        var map: [Point: [Node]] = [:]
        var made: [Node] = []
        func make(_ kind: NodeKind, _ uuid: String, _ position: Point) -> Node {
            let node = Node(kind, sheet: index, uuid: uuid, position: position, graph: self)
            nodes.append(node)
            made.append(node)
            return node
        }
        // the screen's items, in the order a file has them
        var wires: [Node] = []
        for junction in screen.junctions.sorted(by: { $0.uuid < $1.uuid }) {
            map[junction.position, default: []].append(make(.junction, junction.uuid, junction.position))
        }
        for flag in screen.noConnects.sorted(by: { $0.uuid < $1.uuid }) {
            map[flag.position, default: []].append(make(.noConnect, flag.uuid, flag.position))
        }
        for wire in screen.wires.sorted(by: { $0.uuid < $1.uuid }) {
            let node = make(.wire, wire.uuid, wire.start)
            node.end = wire.end
            node.connection.isNet = true
            wires.append(node)
            map[wire.start, default: []].append(node)
            map[wire.end, default: []].append(node)
        }
        var labels: [Node] = []
        for kind in [KiCadSchematic.LabelKind.local, .global, .hierarchical] {
            for label in screen.labels.filter({ $0.kind == kind }).sorted(by: { $0.uuid < $1.uuid }) {
                let node = make(.label, label.uuid, label.position)
                (node.labelKind, node.text, node.shape) = (label.kind, label.text, label.shape)
                labels.append(node)
                map[label.position, default: []].append(node)
            }
        }
        for (k, symbol) in screen.symbols.enumerated().sorted(by: { $0.element.uuid < $1.element.uuid }) {
            guard let library = library(of: symbol, file: sheets[index].file) else { continue }
            let unit = instance(symbol, sheet: index).unit
            var pinsByNumber: [String: [Node]] = [:]
            var pins: [Node] = []
            // the pins of the unit shown on this path (and those every unit has), in the symbol's own order
            var ids = Dictionary(grouping: symbol.pins, by: \.number)
            for item in library.sortedItems() where item.bodyStyle == 0 || item.bodyStyle == symbol.bodyStyle {
                guard let pin = item.pin else { continue }
                // (each of the library's pins takes the first of the file's ids for its number: SCH_SYMBOL::UpdatePins)
                var id = symbol.uuid + "/" + pin.number
                if var known = ids[pin.number], !known.isEmpty {
                    id = known.removeFirst().uuid
                    ids[pin.number] = known
                }
                guard item.unit == 0 || item.unit == unit else { continue }
                let node = make(.pin, id, symbol.place(pin.position))
                (node.symbolIndex, node.pin, node.library, node.pinUnit) = (k, pin, library, item.unit)
                node.connection.isNet = true
                if node.isGlobalPower {
                    node.connection.name = defaultNetName(node, forceNoConnect: false)
                    globalPowerPins.append(node)
                }
                map[node.position, default: []].append(node)
                pinsByNumber[pin.number, default: []].append(node)
                pins.append(node)
            }
            // pins the symbol joins inside itself
            func link(_ group: [Node]) {
                for a in group { for b in group where a !== b { a.connect(b) } }
            }
            if library.duplicatePinNumbersAreJumpers { for group in pinsByNumber.values { link(group) } }
            for group in library.jumperPinGroups {
                var found: [Node] = []
                for number in group {
                    let pin = pins.first { $0.pin.number == number } ?? pins.first { $0.pin.padNumbers.contains(number) }
                    if let pin, !found.contains(where: { $0 === pin }) { found.append(pin) }
                }
                link(found)
            }
        }
        var sheetPins: [Node] = []
        for (k, sheet) in screen.sheets.enumerated().sorted(by: { $0.element.uuid < $1.element.uuid }) {
            for pin in sheet.pins {
                let node = make(.sheetPin, pin.uuid, pin.position)
                (node.text, node.shape, node.sheetIndex) = (pin.name, pin.shape, k)
                sheetPins.append(node)
                map[pin.position, default: []].append(node)
            }
        }
        // a label on two or more wires joins them all; a junction the wires through it
        for label in labels {
            let over = wires.filter { $0.position == label.position || $0.end == label.position
                || KiCadSchematicGraph.segmentHit(label.position, $0.position, $0.end, 1) }
            if over.count >= 2 { map[label.position, default: []] += over }
        }
        for junction in made where junction.kind == .junction {
            for wire in wires where wire.position != junction.position && wire.end != junction.position
                && KiCadSchematicGraph.onSegment(junction.position, wire.position, wire.end) {
                map[junction.position, default: []].append(wire)
            }
        }
        for (_, items) in map {
            for a in items {
                for b in items where a !== b && a.propagates && b.propagates { a.connect(b) }
            }
        }
        // dangling ends: a wire's end with nothing else at it; a label or a sheet's pin on no pin, flag, label or wire
        var ends: [Point: [Node]] = [:]
        for node in made {
            ends[node.position, default: []].append(node)
            if node.kind == .wire { ends[node.end, default: []].append(node) }
        }
        for wire in wires {
            wire.startDangling = !(ends[wire.position] ?? []).contains { $0 !== wire }
            wire.endDangling = !(ends[wire.end] ?? []).contains { $0 !== wire }
        }
        for label in labels + sheetPins {
            var pinOrFlag = false
            for other in ends[label.position] ?? [] where other !== label {
                switch other.kind {
                case .pin, .noConnect:
                    pinOrFlag = true
                    label.dangling = false
                    if other.kind == .noConnect && label.kind == .label { label.connect(other) }
                case .label, .sheetPin:
                    label.dangling = false
                    if label.kind == .label { label.connect(other) }
                default: break
                }
                if pinOrFlag { break }
            }
            if !pinOrFlag, let wire = wires.first(where: { KiCadSchematicGraph.segmentHit(label.position, $0.position, $0.end, 1) }) {
                label.dangling = false
                if label.kind == .label {
                    label.connect(wire)
                    wire.connect(label)
                }
            }
        }
        nodesOfSheet[index] = made
    }

    // MARK: The graph

    private func netCode(_ name: String) -> Int {
        if let code = netCodes[name] { return code }
        netCodes[name] = netCodes.count + 1
        return netCodes.count
    }

    /// CONNECTION_GRAPH::buildConnectionGraph
    private func buildConnectionGraph() {
        // buildItemSubGraphs: what is joined, sheet path by sheet path
        for item in nodes where item.subgraphCode == 0 {
            let subgraph = Subgraph(code: lastSubgraphCode, sheet: item.sheet, graph: self)
            lastSubgraphCode += 1
            subgraph.add(item)
            (item.subgraphCode, item.subgraph) = (subgraph.code, subgraph)
            var members = item.connected.filter { $0.subgraphCode == 0 }
            var queued = Set(members.map(ObjectIdentifier.init))
            var k = 0
            while k < members.count {
                let connected = members[k]
                k += 1
                if connected.kind == .noConnect { subgraph.noConnect = connected }
                guard connected.subgraphCode == 0 else { continue }
                (connected.subgraphCode, connected.subgraph) = (subgraph.code, subgraph)
                subgraph.add(connected)
                for next in connected.connected where next.subgraphCode == 0 && queued.insert(ObjectIdentifier(next)).inserted {
                    members.append(next)
                }
            }
            subgraph.dirty = true
            subgraphs.append(subgraph)
        }
        // resolveAllDrivers
        for subgraph in subgraphs where subgraph.dirty {
            for item in subgraph.ordered {
                if item.kind == .noConnect || (item.kind == .pin && item.pin.type == .noConnect) { subgraph.noConnect = item }
            }
            subgraph.resolveDrivers()
            subgraph.dirty = false
        }
        driverSubgraphs = subgraphs.filter { $0.driver != nil }
        // collectAllDriverValues
        for subgraph in driverSubgraphs {
            guard let connection = subgraph.driverConnection, let driver = subgraph.driver else { continue }
            netNameToSubgraphs[connection.fullName(), default: []].append(subgraph)
            subgraph.dirty = true
            if subgraph.strongDriver {
                let name = connection.fullName(ignoreSheet: true)
                switch driver.kind {
                case .label where driver.labelKind != .global: localLabelCache.insert("\(subgraph.sheet)|" + name)
                case .label: globalLabelCache.insert(name)
                case .pin where driver.isGlobalPower: globalLabelCache.insert(name)
                case .pin where driver.isLocalPower: localLabelCache.insert("\(subgraph.sheet)|" + name)
                default: break
                }
            }
        }
        generateGlobalPowerPinSubgraphs()
        processSubgraphs()
        driverSubgraphs.removeAll { $0.absorbed }
        let globalSubgraphs = driverSubgraphs.filter { !$0.localDriver }
        sheetToSubgraphs = Dictionary(grouping: driverSubgraphs, by: \.sheet)
        for subgraph in driverSubgraphs { subgraph.updateItemConnections() }

        // subgraphs that a global label or power pin of one name is on are one net: its name is that of the one with
        // the strongest driver, then the first by name
        if !globalSubgraphs.isEmpty {
            var root: [ObjectIdentifier: Subgraph] = [:]
            func find(_ s: Subgraph) -> Subgraph {
                var current = s
                while let next = root[ObjectIdentifier(current)], next !== current { current = next }
                return current
            }
            func prefer(_ a: Subgraph, _ b: Subgraph) -> Bool {
                let (pa, pb) = (priority(a.driver!), priority(b.driver!))
                if pa != pb { return pa > pb }
                return KiCadSchematicGraph.precedes(a.driverConnection!.fullName(), b.driverConnection!.fullName())
            }
            var named: [(name: String, subgraphs: [Subgraph])] = []
            var place: [String: Int] = [:]
            for subgraph in globalSubgraphs {
                for driver in subgraph.orderedDrivers where priority(driver) >= .globalPowerPin {
                    let name = subgraph.name(of: driver)
                    if let k = place[name] { named[k].subgraphs.append(subgraph) } else {
                        place[name] = named.count
                        named.append((name, [subgraph]))
                    }
                }
            }
            var joined: [Subgraph] = []
            for entry in named where entry.subgraphs.count >= 2 {
                for other in entry.subgraphs.dropFirst() {
                    for s in [entry.subgraphs[0], other] where root[ObjectIdentifier(s)] == nil {
                        root[ObjectIdentifier(s)] = s
                        joined.append(s)
                    }
                    let (a, b) = (find(entry.subgraphs[0]), find(other))
                    if a === b { continue }
                    if prefer(a, b) { root[ObjectIdentifier(b)] = a } else { root[ObjectIdentifier(a)] = b }
                }
            }
            for subgraph in joined {
                let top = find(subgraph)
                if subgraph === top || subgraph.driverConnection!.fullName() == top.driverConnection!.fullName() { continue }
                subgraph.driverConnection!.clone(top.driverConnection!)
            }
        }
        // the hierarchy: each net's name carried through sheet pins and hierarchical labels
        for subgraph in driverSubgraphs where subgraph.dirty {
            if !subgraph.localDriver && subgraph.multipleDrivers {
                for driver in subgraph.orderedDrivers where driver !== subgraph.driver {
                    let secondary = subgraph.name(of: driver)
                    if secondary == subgraph.driverConnection!.fullName() { continue }
                    let secondaryIsGlobal = priority(driver) >= .globalPowerPin
                    for candidate in globalSubgraphs where candidate !== subgraph {
                        if !secondaryIsGlobal && candidate.sheet != subgraph.sheet { continue }
                        for candidateDriver in candidate.orderedDrivers where candidate.name(of: candidateDriver) == secondary {
                            candidate.driverConnection!.clone(subgraph.driverConnection!)
                            candidate.dirty = false
                            propagateToNeighbors(candidate, force: false)
                        }
                    }
                }
            }
            propagateToNeighbors(subgraph, force: false)
        }
        for subgraph in driverSubgraphs where subgraph.dirty { propagateToNeighbors(subgraph, force: true) }
        // a pin alone on its net is not connected, and named so
        for subgraph in driverSubgraphs {
            if !subgraph.strongDriver && subgraph.drivers.count == 1, let driver = subgraph.driver, driver.kind == .pin {
                subgraph.driverConnection!.name = defaultNetName(driver, forceNoConnect: true)
            }
            subgraph.dirty = false
            subgraph.updateItemConnections()
        }
        netNameToSubgraphs = [:]
        var places: [String: Int] = [:]
        for subgraph in driverSubgraphs {
            let name = subgraph.driverConnection!.fullName()
            netNameToSubgraphs[name, default: []].append(subgraph)
            let key = subgraph.netName
            if let k = places[key] { netMap[k].subgraphs.append(subgraph) } else {
                places[key] = netMap.count
                netMap.append((key, [subgraph]))
            }
        }
    }

    /// CONNECTION_GRAPH::generateGlobalPowerPinSubGraphs: power pins nothing is drawn onto are on the net of their name
    private func generateGlobalPowerPinSubgraphs() {
        let sorted = globalPowerPins.sorted { a, b in
            if a.sheet != b.sheet {
                let (pa, pb) = (sheets[a.sheet].ids, sheets[b.sheet].ids)
                if pa.count != pb.count { return pa.count < pb.count }
                for (x, y) in zip(pa, pb) where x != y { return x < y }
            }
            let (ra, rb) = (a.reference(), b.reference())
            if ra != rb { return KiCadSchematicGraph.precedes(ra, rb) }
            return KiCadSchematicGraph.precedes(a.pin.number, b.pin.number)
        }
        var byCode: [Int: Subgraph] = [:]
        for pin in sorted {
            if !pin.connected.isEmpty && pin.library?.power != .global { continue }
            guard pin.subgraphCode == 0 || pin.subgraph == nil else { continue }
            pin.connection.name = pin.library?.power == .global ? (pin.symbol?.field("Value") ?? "") : pin.pin.shownName
            let code = netCode(pin.connection.fullName())
            if let subgraph = byCode[code] {
                subgraph.add(pin)
                (pin.subgraphCode, pin.subgraph) = (subgraph.code, subgraph)
            } else {
                let subgraph = Subgraph(code: lastSubgraphCode, sheet: pin.sheet, graph: self)
                lastSubgraphCode += 1
                subgraph.add(pin)
                subgraph.resolveDrivers()
                subgraphs.append(subgraph)
                driverSubgraphs.append(subgraph)
                byCode[code] = subgraph
                (pin.subgraphCode, pin.subgraph) = (subgraph.code, subgraph)
            }
        }
    }

    /// CONNECTION_GRAPH::processSubGraphs: nets named alike by weak drivers told apart, and the subgraphs of a sheet
    /// that labels or power pins of one name are on made one
    private func processSubgraphs() {
        sheetToSubgraphs = Dictionary(grouping: driverSubgraphs, by: \.sheet)
        var invalidated: [Subgraph] = []
        for subgraph in driverSubgraphs where !subgraph.absorbed {
            guard let connection = subgraph.driverConnection else { continue }
            var name = connection.fullName()
            func promoteSheetPin() {
                guard subgraph.driver?.kind == .sheetPin else { return }
                if (netNameToSubgraphs[connection.fullName(ignoreSheet: true)] ?? []).contains(where: { $0.sheet == subgraph.sheet }) { return }
                subgraph.strongDriver = true
            }
            if !subgraph.strongDriver {
                if (netNameToSubgraphs[name] ?? []).count > 1 {
                    var suffix = 1
                    var newName: String
                    repeat {
                        connection.suffix = "_\(suffix)"
                        suffix += 1
                        newName = connection.fullName()
                    } while netNameToSubgraphs[newName] != nil
                    netNameToSubgraphs[name]?.removeAll { $0 === subgraph }
                    netNameToSubgraphs[newName, default: []].append(subgraph)
                    name = newName
                    promoteSheetPin()
                } else if subgraph.driver != nil {
                    promoteSheetPin()
                }
            }
            _ = netCode(name)
            subgraph.dirty = true
            guard subgraph.strongDriver else { continue }
            let candidates = (sheetToSubgraphs[subgraph.sheet] ?? []).filter { !$0.absorbed && $0.strongDriver && $0 !== subgraph }
            // the names to look for: the net's own, and those of its other labels and power pins
            var toCheck = [connection.fullName(ignoreSheet: true)]
            func addNames(of other: Subgraph, driver: Node?, own: String) {
                for possible in other.ordered where possible !== driver {
                    guard possible.kind == .label || (possible.kind == .pin && possible.isPower) else { continue }
                    let found = other.name(of: possible)
                    if found != own { toCheck.append(found) }
                }
            }
            addNames(of: subgraph, driver: subgraph.driver, own: connection.fullName(ignoreSheet: true))
            var k = 0
            while k < toCheck.count {
                let test = toCheck[k]
                k += 1
                for candidate in candidates where !candidate.absorbed && candidate !== subgraph {
                    guard let candidateConnection = candidate.driverConnection else { continue }
                    var match = candidateConnection.fullName(ignoreSheet: true) == test
                    if !match && candidate.multipleDrivers {
                        for driver in candidate.orderedDrivers where driver !== candidate.driver && driver.kind != .sheetPin {
                            if driver.kind == .pin {
                                if driver.isPower && defaultNetName(driver, forceNoConnect: false) == test { match = true; break }
                            } else if subgraph.name(of: driver) == test {
                                match = true
                                break
                            }
                        }
                    }
                    if match {
                        addNames(of: candidate, driver: candidate.driver, own: candidateConnection.fullName(ignoreSheet: true))
                        subgraph.absorb(candidate)
                        if !invalidated.contains(where: { $0 === subgraph }) { invalidated.append(subgraph) }
                    }
                }
            }
        }
        for subgraph in invalidated where !subgraph.absorbed {
            if subgraph.resolveDrivers() { _ = netCode(subgraph.driverConnection!.fullName()) }
        }
    }

    private func recache(_ subgraph: Subgraph, oldName: String) {
        netNameToSubgraphs[oldName]?.removeAll { $0 === subgraph }
        netNameToSubgraphs[subgraph.driverConnection!.fullName(), default: []].append(subgraph)
    }

    /// CONNECTION_GRAPH::propagateToNeighbors: a net that goes through sheet pins and hierarchical labels takes, on
    /// every sheet, the name of its strongest driver (of equals, the one highest in the hierarchy, then first by name)
    private func propagateToNeighbors(_ subgraph: Subgraph, force: Bool) {
        if !force && !subgraph.hierPorts.isEmpty && !subgraph.hierPins.isEmpty { return }
        if subgraph.hierPorts.isEmpty && subgraph.hierPins.isEmpty {
            subgraph.dirty = false
            return
        }
        var visited: [Subgraph] = [subgraph]
        var search: [Subgraph] = []
        func seen(_ s: Subgraph) -> Bool { visited.contains { $0 === s } }
        func visit(_ parent: Subgraph) {
            for pin in parent.hierPins.sorted(by: { $0.serial < $1.serial }) {
                guard let childSheet = child(of: parent.sheet, sheetIndex: pin.sheetIndex) else { continue }
                for candidate in sheetToSubgraphs[childSheet] ?? [] {
                    if !candidate.strongDriver || candidate.hierPorts.isEmpty || seen(candidate) { continue }
                    if candidate.hierPorts.contains(where: { candidate.name(of: $0) == parent.name(of: pin) }) {
                        candidate.hierParent = parent
                        if !parent.hierChildren.contains(where: { $0 === candidate }) { parent.hierChildren.append(candidate) }
                        search.append(candidate)
                    }
                }
            }
            for label in parent.hierPorts.sorted(by: { $0.serial < $1.serial }) {
                let up = parents[parent.sheet]
                guard up.parent >= 0 else { continue }
                for candidate in sheetToSubgraphs[up.parent] ?? [] {
                    if candidate.hierPins.isEmpty || seen(candidate) { continue }
                    if candidate.hierPins.contains(where: { $0.sheetIndex == up.sheet && parent.name(of: label) == candidate.name(of: $0) }) {
                        if !parent.hierChildren.contains(where: { $0 === candidate }) { parent.hierChildren.append(candidate) }
                        search.append(candidate)
                    }
                }
            }
        }
        visit(subgraph)
        var k = 0
        while k < search.count {
            let child = search[k]
            k += 1
            if !seen(child) {
                visited.append(child)
                visit(child)
            }
            child.dirty = false
        }
        var best = subgraph
        var highest = subgraph.driver.map(priority) ?? .none
        var bestIsStrong = highest >= .hierLabel
        var bestName = subgraph.driverConnection!.fullName()
        if highest < .globalPowerPin {
            for other in visited where other !== subgraph {
                let p = other.driver.map(priority) ?? .none
                let strong = p >= .hierLabel
                let name = other.driverConnection!.fullName()
                let (shorter, asGood) = (sheets[other.sheet].ids.count < sheets[best.sheet].ids.count, sheets[other.sheet].ids.count <= sheets[best.sheet].ids.count)
                if p >= .globalPowerPin || (!bestIsStrong && strong) || (p > highest && strong) || (p == highest && strong && shorter)
                    || (bestIsStrong == strong && asGood && p == highest && KiCadSchematicGraph.precedes(name, bestName)) {
                    (best, highest, bestIsStrong, bestName) = (other, p, strong, name)
                }
            }
        }
        let connection = best.driverConnection!
        for other in visited {
            let old = other.driverConnection!.fullName()
            if other.driverConnection !== connection { other.driverConnection!.clone(connection) }
            if old != connection.fullName() { recache(other, oldName: old) }
        }
        subgraph.dirty = false
    }
}

// MARK: - The netlist

extension KiCadSchematicGraph {
    /// A part of the netlist: KiCad's netlist's "comp"
    public struct Component: Hashable, Sendable {
        public var reference: String
        public var value: String
        public var footprint: String
        public var libraryID: String
        /// The symbols' paths ("/sheet-id/symbol-id"), a unit's each
        public var paths: [String]
        public var doNotPopulate: Bool
        public var excludedFromBOM: Bool
    }

    public struct NetNode: Hashable, Sendable {
        public var reference: String
        public var pin: String
        public var function: String
        public var type: String
    }

    public struct Net: Hashable, Sendable {
        public var name: String
        public var nodes: [NetNode]
    }

    /// The nets as KiCad's netlist for the board lists them (NETLIST_EXPORTER_XML::makeListOfNets with GNL_OPT_KICAD):
    /// by name, each with the pads of its pins (a stacked pin's each), power symbols' and the pins of what is left
    /// off the board left out
    public func nets() -> [Net] {
        struct Entry { var reference: String; var node: Node }
        var records: [(name: String, hasNoConnect: Bool, entries: [Entry])] = []
        for (name, subgraphs) in netMap where !subgraphs.isEmpty {
            var record = (name: name, hasNoConnect: false, entries: [Entry]())
            for subgraph in subgraphs {
                if subgraph.noConnect?.kind == .noConnect { record.hasNoConnect = true }
                for item in subgraph.ordered where item.kind == .pin {
                    guard let symbol = item.symbol, !symbol.excludedFromBoard else { continue }
                    record.entries.append(Entry(reference: item.reference(), node: item))
                }
            }
            records.append(record)
        }
        records = records.enumerated().sorted {
            let c = KiCadSymbol.strNumCmp($0.element.name, $1.element.name)
            return c != 0 ? c < 0 : $0.offset < $1.offset
        }.map(\.element)
        var nets: [Net] = []
        for record in records {
            var entries = record.entries.enumerated().sorted { a, b in
                if a.element.reference != b.element.reference { return KiCadSchematicGraph.precedes(a.element.reference, b.element.reference) }
                let (x, y) = (a.element.node.pin.shownNumber, b.element.node.pin.shownNumber)
                return x != y ? KiCadSchematicGraph.precedes(x, y) : a.offset < b.offset
            }.map(\.element)
            var unique: [Entry] = []
            for entry in entries where !(unique.last.map { $0.reference == entry.reference && $0.node.pin.shownNumber == entry.node.pin.shownNumber } ?? false) {
                unique.append(entry)
            }
            entries = unique
            var allStacked = true
            if entries.count > 1, let first = entries.first?.node {
                allStacked = entries.dropFirst().allSatisfy {
                    $0.node.sheet == first.sheet && $0.node.symbolIndex == first.symbolIndex && $0.node.position == first.position && $0.node.pin.name == first.pin.name
                }
            }
            var net = Net(name: record.name, nodes: [])
            for entry in entries where !entry.reference.hasPrefix("#") {
                let numbers = entry.node.pin.padNumbers
                let base = entry.node.pin.shownName
                for number in numbers {
                    var type = entry.node.pin.type.token
                    if record.hasNoConnect && (entries.count == 1 || allStacked) { type += "+no_connect" }
                    net.nodes.append(NetNode(reference: entry.reference, pin: number,
                                             function: base.isEmpty ? (numbers.count > 1 ? number : "") : base + "_" + number, type: type))
                }
            }
            if !net.nodes.isEmpty { nets.append(net) }
        }
        return nets
    }

    /// The parts as KiCad's netlist lists them (NETLIST_EXPORTER_XML::makeSymbols, findNextSymbol, addSymbolFields),
    /// sheet path by sheet path: on each, one symbol per reference (the units of a package, or symbols given one
    /// reference, by the first of them by id), power symbols and what is left off the board left out, with the value
    /// and footprint KiCad's scavenger picks from all the units of the reference (it goes through a sheet's symbols in
    /// the order of their ids here, where KiCad goes through them in its R-tree's order: only units given different
    /// values or footprints can tell the two apart)
    public func components() -> [Component] {
        var found: [Component] = []
        for (index, sheet) in sheets.enumerated() {
            guard let screen = screens[sheet.file] else { continue }
            var chosen: [KiCadSchematic.Symbol] = []
            for symbol in screen.symbols.sorted(by: { $0.uuid < $1.uuid }) {
                let reference = instance(symbol, sheet: index).reference
                if !chosen.contains(where: { KiCadSymbol.strNumCmp(instance($0, sheet: index).reference, reference, ignoreCase: true) == 0 }) {
                    chosen.append(symbol)
                }
            }
            chosen.sort { KiCadSymbol.strNumCmp(instance($0, sheet: index).reference, instance($1, sheet: index).reference, ignoreCase: true) < 0 }
            for symbol in chosen {
                let (reference, unit) = instance(symbol, sheet: index)
                guard !reference.hasPrefix("#"), let library = library(of: symbol, file: sheet.file), !symbol.excludedFromBoard else { continue }
                var (value, footprint) = (symbol.field("Value"), symbol.field("Footprint"))
                var paths = ["/" + (sheet.ids.dropFirst() + [symbol.uuid]).joined(separator: "/")]
                if library.unitCount > 1 {
                    (value, footprint) = ("", "")
                    var minUnit = unit
                    paths = []
                    for (other, otherSheet) in sheets.enumerated() {
                        for symbol2 in (screens[otherSheet.file]?.symbols ?? []).sorted(by: { $0.uuid < $1.uuid }) {
                            guard instance(symbol2, sheet: other).reference.lowercased() == reference.lowercased() else { continue }
                            // (the unit on the path of the symbol being written, as KiCad asks it)
                            let unit2 = instance(symbol2, sheet: index).unit
                            let (v, f) = (symbol2.field("Value"), symbol2.field("Footprint"))
                            if !v.isEmpty && (unit2 < minUnit || value.isEmpty) { value = v }
                            if !f.isEmpty && (unit2 < minUnit || footprint.isEmpty) { footprint = f }
                            minUnit = min(minUnit, unit2)
                            paths.append("/" + (otherSheet.ids.dropFirst() + [symbol2.uuid]).joined(separator: "/"))
                        }
                    }
                }
                found.append(Component(reference: reference, value: value, footprint: footprint, libraryID: symbol.libID, paths: paths,
                                       doNotPopulate: symbol.doNotPopulate, excludedFromBOM: symbol.excludedFromBOM))
            }
        }
        return found
    }

    /// The name of the net of each pad, by "reference.pad"
    public func padNets() -> [String: String] {
        var pads: [String: String] = [:]
        for net in nets() {
            for node in net.nodes where pads[node.reference + "." + node.pin] == nil { pads[node.reference + "." + node.pin] = net.name }
        }
        return pads
    }
}
