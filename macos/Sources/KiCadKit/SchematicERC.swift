// SPDX-License-Identifier: GPL-3.0-or-later
//
// KiCad's electrical rules check (ERC) on a schematic's connection graph: the checks KiCad runs, in its order, with its
// default severities and pin conflict matrix, each reporting the items KiCad's reports; and the report as KiCad makes
// it, markers on one sheet shown twice kept apart or made one as KiCad keeps or makes them one. Follows KiCad 10.0.8:
//   eeschema/erc/erc.cpp (ERC_TESTER::RunTests, TestDuplicateSheetNames, TestMultiunitFootprints, TestMissingUnits,
//     TestMultUnitPinConflicts, TestDuplicatePinNets, TestPinToPin, TestGroundPins, TestStackedPinNotation,
//     TestSimilarLabels, TestSameLocalGlobalLabel, TestFieldNameWhitespace, TestNoConnectPins, TestOffGridEndpoints,
//     TestLabelMultipleWires), eeschema/erc/erc_settings.cpp (the default pin map, severities and pin weights;
//     SHEETLIST_ERC_ITEMS_PROVIDER::visitMarkers, CompareMarkers), eeschema/erc/erc_item.cpp (the checks' keys and
//     titles), eeschema/erc/erc_report.cpp (WriteJsonReport: the sheet a violation is listed under),
//   eeschema/connection_graph.cpp (RunERC, ercCheckMultipleDrivers, ercCheckFloatingWires,
//     ercCheckDanglingWireEndpoints, ercCheckNoConnects, ercCheckLabels, ercCheckHierSheets, GetResolvedSubgraphName),
//   eeschema/sch_marker.cpp (SerializeToString), eeschema/sch_sheet_path.cpp (GetMultiUnitSymbols)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

/// KiCad's electrical rules check
public enum KiCadERC {
    public enum Severity: String, Hashable, Sendable, Comparable {
        case error, warning, ignore

        public static func < (a: Severity, b: Severity) -> Bool {
            let order: [Severity] = [.error, .warning, .ignore]
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    /// A check, by the key KiCad's reports and settings name it by (ERC_ITEM's settings keys)
    public enum Check: String, Hashable, Sendable, CaseIterable {
        case duplicateSheetNames = "duplicate_sheet_names"
        case endpointOffGrid = "endpoint_off_grid"
        case pinNotConnected = "pin_not_connected"
        case pinNotDriven = "pin_not_driven"
        case powerPinNotDriven = "power_pin_not_driven"
        case duplicatePins = "duplicate_pins"
        case pinToPin = "pin_to_pin"
        case hierLabelMismatch = "hier_label_mismatch"
        case fourWayJunction = "four_way_junction"
        case labelMultipleWires = "label_multiple_wires"
        case noConnectConnected = "no_connect_connected"
        case noConnectDangling = "no_connect_dangling"
        case labelDangling = "label_dangling"
        case isolatedPinLabel = "isolated_pin_label"
        case similarLabels = "similar_labels"
        case similarPower = "similar_power"
        case similarLabelAndPower = "similar_label_and_power"
        case singleGlobalLabel = "single_global_label"
        case sameLocalGlobalLabel = "same_local_global_label"
        case sameLocalGlobalPower = "same_local_global_power"
        case differentUnitFootprint = "different_unit_footprint"
        case differentUnitNet = "different_unit_net"
        case busDefinitionConflict = "bus_definition_conflict"
        case multipleNetNames = "multiple_net_names"
        case netNotBusMember = "net_not_bus_member"
        case busToBusConflict = "bus_to_bus_conflict"
        case busToNetConflict = "bus_to_net_conflict"
        case groundPinNotGround = "ground_pin_not_ground"
        case stackedPinName = "stacked_pin_name"
        case fieldNameWhitespace = "field_name_whitespace"
        case unresolvedVariable = "unresolved_variable"
        case undefinedNetclass = "undefined_netclass"
        case simulationModelIssue = "simulation_model_issue"
        case wireDangling = "wire_dangling"
        case libSymbolIssues = "lib_symbol_issues"
        case libSymbolMismatch = "lib_symbol_mismatch"
        case footprintLinkIssues = "footprint_link_issues"
        case footprintFilter = "footprint_filter"
        case missingUnit = "missing_unit"
        case missingInputPin = "missing_input_pin"
        case missingBidiPin = "missing_bidi_pin"
        case missingPowerPin = "missing_power_pin"
        case unconnectedWireEndpoint = "unconnected_wire_endpoint"

        /// KiCad's title for a violation of the check (ERC_ITEM)
        public var title: String {
            switch self {
            case .duplicateSheetNames: return "Duplicate sheet names within a given sheet"
            case .endpointOffGrid: return "Symbol pin or wire end off connection grid"
            case .pinNotConnected: return "Pin not connected"
            case .pinNotDriven: return "Input pin not driven by any Output pins"
            case .powerPinNotDriven: return "Input Power pin not driven by any Output Power pins"
            case .duplicatePins: return "Multiple pins with the same number on different nets"
            case .pinToPin: return "Conflict problem between pins"
            case .hierLabelMismatch: return "Mismatch between hierarchical labels and sheet pins"
            case .fourWayJunction: return "Four connection points are joined together"
            case .labelMultipleWires: return "Label connects more than one wire"
            case .noConnectConnected: return "A pin with a \"no connection\" flag is connected"
            case .noConnectDangling: return "Unconnected \"no connection\" flag"
            case .labelDangling: return "Label not connected"
            case .isolatedPinLabel: return "Label connected to only one pin"
            case .similarLabels: return "Labels are similar (lower/upper case difference only)"
            case .similarPower: return "Power pins are similar (lower/upper case difference only)"
            case .similarLabelAndPower: return "Power pin and label are similar (lower/upper case difference only)"
            case .singleGlobalLabel: return "Global label only appears once in the schematic"
            case .sameLocalGlobalLabel: return "Local and global labels have same name"
            case .sameLocalGlobalPower: return "Local power port and global power port have the same name"
            case .differentUnitFootprint: return "Different footprint assigned in another unit of the symbol"
            case .differentUnitNet: return "Different net assigned to a shared pin in another unit of the symbol"
            case .busDefinitionConflict: return "Conflict between bus alias definitions across schematic sheets"
            case .multipleNetNames: return "More than one name given to this bus or net"
            case .netNotBusMember: return "Net is graphically connected to a bus but not a bus member"
            case .busToBusConflict: return "Buses are graphically connected but share no bus members"
            case .busToNetConflict: return "Invalid connection between bus and net items"
            case .groundPinNotGround: return "Ground pin not connected to ground net"
            case .stackedPinName: return "Pin name resembles stacked pin"
            case .fieldNameWhitespace: return "Field name has leading or trailing whitespace"
            case .unresolvedVariable: return "Unresolved text variable"
            case .undefinedNetclass: return "Undefined netclass"
            case .simulationModelIssue: return "SPICE model issue"
            case .wireDangling: return "Wires not connected to anything"
            case .libSymbolIssues: return "Library symbol issue"
            case .libSymbolMismatch: return "Symbol doesn't match copy in library"
            case .footprintLinkIssues: return "Footprint link issue"
            case .footprintFilter: return "Assigned footprint doesn't match footprint filters"
            case .missingUnit: return "Symbol has units that are not placed"
            case .missingInputPin: return "Symbol has input pins that are not placed"
            case .missingBidiPin: return "Symbol has bidirectional pins that are not placed"
            case .missingPowerPin: return "Symbol has power input pins that are not placed"
            case .unconnectedWireEndpoint: return "Unconnected wire endpoint"
            }
        }

        /// The checks this port makes. The rest are KiCad's checks of what JSpice's schematics do not have (buses,
        /// text variables, net classes, simulation models) or of the libraries installed with KiCad (symbols and
        /// footprints found in library tables, footprint filters); the rules check says which of them it leaves
        /// out (`Result.notChecked`) rather than report them clean.
        public static let ported: Set<Check> = [
            .duplicateSheetNames, .endpointOffGrid, .pinNotConnected, .pinNotDriven, .powerPinNotDriven, .duplicatePins,
            .pinToPin, .hierLabelMismatch, .labelMultipleWires, .noConnectConnected, .noConnectDangling, .labelDangling,
            .isolatedPinLabel, .similarLabels, .similarPower, .similarLabelAndPower, .sameLocalGlobalLabel,
            .sameLocalGlobalPower, .differentUnitFootprint, .differentUnitNet, .multipleNetNames, .groundPinNotGround,
            .stackedPinName, .fieldNameWhitespace, .wireDangling, .missingUnit, .missingInputPin, .missingBidiPin,
            .missingPowerPin, .unconnectedWireEndpoint,
        ]
    }

    /// What a pair of connected pins of two types is (PIN_ERROR)
    public enum PinConflict: Hashable, Sendable { case ok, warning, error }

    public struct Settings: Hashable, Sendable {
        public var severities: [Check: Severity]
        /// By the two pins' types, KiCadSymbol.PinType's order
        public var pinMap: [[PinConflict]]
        /// The connection grid, in schematic units (50 mils)
        public var connectionGrid = 12700

        /// KiCad's defaults (ERC_SETTINGS::ERC_SETTINGS, ResetPinMap)
        public static let kicad: Settings = {
            var severities: [Check: Severity] = [:]
            for check in Check.allCases { severities[check] = .error }
            for check: Check in [.endpointOffGrid, .similarLabels, .similarPower, .similarLabelAndPower, .sameLocalGlobalLabel,
                                 .sameLocalGlobalPower, .groundPinNotGround, .isolatedPinLabel, .multipleNetNames, .netNotBusMember,
                                 .libSymbolIssues, .libSymbolMismatch, .footprintLinkIssues, .noConnectConnected, .noConnectDangling,
                                 .missingUnit, .missingInputPin, .missingBidiPin, .labelMultipleWires, .unconnectedWireEndpoint,
                                 .stackedPinName, .fieldNameWhitespace] {
                severities[check] = .warning
            }
            for check: Check in [.singleGlobalLabel, .footprintFilter, .simulationModelIssue, .fourWayJunction] { severities[check] = .ignore }
            // (pin_to_pin is a warning or an error by its pins; duplicate_pins is always an error)
            severities[.pinToPin] = .warning
            let (o, w, e) = (PinConflict.ok, PinConflict.warning, PinConflict.error)
            let map: [[PinConflict]] = [
                /*         I  O  Bi 3S Pas NIC UnS PwrI PwrO OC OE NC */
                /* I  */ [o, o, o, o, o, o, w, o, o, o, o, e],
                /* O  */ [o, e, o, w, o, o, w, o, e, e, e, e],
                /* Bi */ [o, o, o, o, o, o, w, o, w, o, w, e],
                /* 3S */ [o, w, o, o, o, o, w, w, e, w, w, e],
                /*Pas */ [o, o, o, o, o, o, w, o, o, o, o, e],
                /*NIC */ [o, o, o, o, o, o, o, o, o, o, o, e],
                /*UnS */ [w, w, w, w, w, o, w, w, w, w, w, e],
                /*PwrI*/ [o, o, o, w, o, o, w, o, o, o, o, e],
                /*PwrO*/ [o, e, w, e, o, o, w, o, e, e, e, e],
                /* OC */ [o, e, o, w, o, o, w, o, e, o, o, e],
                /* OE */ [o, e, w, w, o, o, w, o, e, o, o, e],
                /* NC */ [e, e, e, e, e, e, e, e, e, e, e, e],
            ]
            return Settings(severities: severities, pinMap: map)
        }()

        public init(severities: [Check: Severity], pinMap: [[PinConflict]]) { (self.severities, self.pinMap) = (severities, pinMap) }

        public func severity(_ check: Check) -> Severity { severities[check] ?? .ignore }
        public func enabled(_ check: Check) -> Bool { severity(check) != .ignore }
    }

    /// An item a violation names
    public struct Item: Hashable, Sendable {
        public enum Kind: String, Hashable, Sendable { case pin, wire, junction, noConnect, label, sheetPin, symbol, sheet, field }
        public var kind: Kind
        /// The item's id in its file (a pin's own, a field's symbol's)
        public var uuid: String
        /// The index of the sheet path it is on, in `KiCadSchematicGraph.sheets`
        public var sheet: Int
        public var position: KiCadSymbolPoint
        /// "Symbol U1 Pin 7 [GND, Power input, Line]", "Label 'CLK'", "Wire"…
        public var description: String
        /// A pin's or a symbol's reference on its sheet path, a pin's number
        public var reference: String = ""
        public var pin: String = ""
        /// A pin's symbol's id
        public var symbol: String = ""
    }

    public struct Violation: Hashable, Sendable {
        public var check: Check
        public var severity: Severity
        public var message: String
        public var items: [Item]
        /// Where KiCad puts its marker
        public var position: KiCadSymbolPoint
        /// The sheet path the violation is on (KiCad's sheet-specific path, else its main item's, else the root's)
        public var sheet: Int
        /// The sheet path KiCad's report lists it under (its main item's, else the root's)
        public var reportSheet: Int
    }

    public struct Result: Sendable {
        public var violations: [Violation]
        /// The checks the settings ask for that this port does not make: not reported clean, but not checked
        public var notChecked: [Check]
        public var errors: Int { violations.filter { $0.severity == .error }.count }
        public var warnings: Int { violations.filter { $0.severity == .warning }.count }
    }

    /// The rules check of a schematic, as kicad-cli sch erc runs it
    public static func check(_ project: KiCadSchematicProject, settings: Settings = .kicad) -> Result {
        check(KiCadSchematicGraph(project), settings: settings)
    }

    public static func check(_ graph: KiCadSchematicGraph, settings: Settings = .kicad) -> Result {
        var tester = Tester(graph: graph, settings: settings)
        tester.run()
        let notChecked = Check.allCases.filter { settings.enabled($0) && !Check.ported.contains($0) }
        return Result(violations: tester.report(), notChecked: notChecked)
    }
}

// MARK: - The checks

extension KiCadERC {
    /// A marker as KiCad makes one: its error, items, the screen it is put on and the sheet paths it names
    struct Marker {
        var check: Check
        var pinError: PinConflict?
        var message: String
        var items: [KiCadERC.Item]
        var position: KiCadSymbolPoint
        /// The screen (file) the marker is put on
        var screen: String
        var specificSheet: Int?
        var mainSheet: Int?
        var auxSheet: Int?
    }

    struct Tester {
        typealias Node = KiCadSchematicGraph.Node
        typealias Subgraph = KiCadSchematicGraph.Subgraph
        let graph: KiCadSchematicGraph
        let settings: Settings
        var markers: [Marker] = []

        init(graph: KiCadSchematicGraph, settings: Settings) { (self.graph, self.settings) = (graph, settings) }

        // MARK: Items

        func pinTypeName(_ type: KiCadSymbol.PinType) -> String {
            switch type {
            case .input: return "Input"
            case .output: return "Output"
            case .bidirectional: return "Bidirectional"
            case .triState: return "Tri-state"
            case .passive: return "Passive"
            case .free: return "Free"
            case .unspecified: return "Unspecified"
            case .powerIn: return "Power input"
            case .powerOut: return "Power output"
            case .openCollector: return "Open collector"
            case .openEmitter: return "Open emitter"
            case .noConnect: return "Unconnected"
            }
        }

        func item(_ node: Node) -> KiCadERC.Item {
            switch node.kind {
            case .pin:
                let reference = node.reference()
                let name = node.pin.shownName.isEmpty ? "" : node.pin.shownName + ", "
                return Item(kind: .pin, uuid: node.uuid, sheet: node.sheet, position: node.position,
                            description: "Symbol \(reference) Pin \(node.pin.shownNumber) [\(name)\(pinTypeName(node.pin.type))]",
                            reference: reference, pin: node.pin.shownNumber, symbol: node.symbol?.uuid ?? "")
            case .wire: return Item(kind: .wire, uuid: node.uuid, sheet: node.sheet, position: node.position, description: "Wire")
            case .junction: return Item(kind: .junction, uuid: node.uuid, sheet: node.sheet, position: node.position, description: "Junction")
            case .noConnect: return Item(kind: .noConnect, uuid: node.uuid, sheet: node.sheet, position: node.position, description: "No Connect")
            case .label:
                let kind = node.labelKind == .local ? "Label" : node.labelKind == .global ? "Global Label" : "Hierarchical Label"
                return Item(kind: .label, uuid: node.uuid, sheet: node.sheet, position: node.position, description: "\(kind) '\(node.text)'")
            case .sheetPin: return Item(kind: .sheetPin, uuid: node.uuid, sheet: node.sheet, position: node.position, description: "Hierarchical Sheet Pin \(node.text)")
            }
        }

        func symbolItem(_ symbol: KiCadSchematic.Symbol, sheet: Int) -> KiCadERC.Item {
            let library = graph.library(of: symbol, file: graph.sheets[sheet].file)
            let reference = graph.reference(symbol, sheet: sheet, library: library, withUnit: true)
            return Item(kind: .symbol, uuid: symbol.uuid, sheet: sheet, position: symbol.position,
                        description: "Symbol \(reference) [\(symbol.field("Value"))]", reference: graph.instance(symbol, sheet: sheet).reference,
                        symbol: symbol.uuid)
        }

        func sheetItem(_ box: KiCadSchematic.Sheet, sheet: Int) -> KiCadERC.Item {
            Item(kind: .sheet, uuid: box.uuid, sheet: sheet, position: box.position, description: "Hierarchical Sheet \(box.name)")
        }

        mutating func add(_ check: Check, _ items: [KiCadERC.Item], at position: KiCadSymbolPoint, screen sheet: Int, specific: Int?,
                          main: Int? = nil, aux: Int? = nil, message: String? = nil, pinError: PinConflict? = nil) {
            markers.append(Marker(check: check, pinError: pinError, message: message ?? check.title, items: items, position: position,
                                  screen: graph.sheets[sheet].file, specificSheet: specific, mainSheet: main, auxSheet: aux))
        }

        /// The nodes of a sheet path
        func nodes(_ sheet: Int) -> [Node] { graph.nodesOfSheet[sheet] }

        /// The pins of a placed symbol on a sheet path, in the library's order (SCH_SYMBOL::GetPins)
        func pins(ofSymbol index: Int, sheet: Int) -> [Node] { nodes(sheet).filter { $0.kind == .pin && $0.symbolIndex == index } }

        /// SCH_PIN::IsStacked, of pins as KiCad holds them (one object for a symbol, however many sheet paths show it)
        func stacked(_ a: Node, _ b: Node) -> Bool {
            func loose(_ t: KiCadSymbol.PinType) -> Bool { t == .passive || t == .free }
            return graph.sheets[a.sheet].file == graph.sheets[b.sheet].file && a.symbolIndex == b.symbolIndex && a.position == b.position
                && a.pin.name == b.pin.name && (a.pin.type == b.pin.type || loose(a.pin.type) || loose(b.pin.type))
        }

        func sameObject(_ a: Node, _ b: Node) -> Bool { a.kind == b.kind && a.uuid == b.uuid && graph.sheets[a.sheet].file == graph.sheets[b.sheet].file }

        func screen(_ sheet: Int) -> KiCadSchematic? { graph.screens[graph.sheets[sheet].file] }

        /// CONNECTION_GRAPH::GetResolvedSubgraphName
        func resolvedName(_ subgraph: Subgraph) -> String {
            for (name, subgraphs) in graph.netNameToSubgraphs where subgraphs.contains(where: { $0 === subgraph }) { return name }
            return subgraph.netName
        }

        /// The symbols of a sheet path's screen, in the order KiCad goes through them here (their ids')
        func symbols(_ sheet: Int) -> [(index: Int, symbol: KiCadSchematic.Symbol)] {
            (screen(sheet)?.symbols ?? []).enumerated().sorted { $0.element.uuid < $1.element.uuid }.map { ($0.offset, $0.element) }
        }

        // MARK: ERC_TESTER::RunTests

        mutating func run() {
            if settings.enabled(.duplicateSheetNames) { testDuplicateSheetNames() }
            runConnectionGraphERC()
            if settings.enabled(.differentUnitFootprint) { testMultiunitFootprints() }
            if settings.enabled(.missingUnit) || settings.enabled(.missingInputPin) || settings.enabled(.missingPowerPin)
                || settings.enabled(.missingBidiPin) { testMissingUnits() }
            if settings.enabled(.differentUnitNet) { testMultiUnitPinConflicts() }
            if settings.enabled(.duplicatePins) { testDuplicatePinNets() }
            if settings.enabled(.pinToPin) || settings.enabled(.powerPinNotDriven) || settings.enabled(.pinNotDriven) { testPinToPin() }
            if settings.enabled(.groundPinNotGround) { testGroundPins() }
            if settings.enabled(.stackedPinName) { testStackedPinNotation() }
            if settings.enabled(.similarLabels) || settings.enabled(.similarPower) || settings.enabled(.similarLabelAndPower) { testSimilarLabels() }
            if settings.enabled(.sameLocalGlobalLabel) || settings.enabled(.sameLocalGlobalPower) { testSameLocalGlobalLabel() }
            if settings.enabled(.fieldNameWhitespace) { testFieldNameWhitespace() }
            if settings.enabled(.noConnectConnected) { testNoConnectPins() }
            if settings.enabled(.endpointOffGrid) { testOffGridEndpoints() }
            if settings.enabled(.labelMultipleWires) { testLabelMultipleWires() }
        }

        /// The screens, each once (SCH_SCREENS), as sheet paths that show them
        var uniqueScreens: [Int] {
            var seen = Set<String>()
            return graph.unorderedSheets.filter { seen.insert(graph.sheets[$0].file).inserted }
        }

        mutating func testDuplicateSheetNames() {
            for sheet in uniqueScreens {
                let list = (screen(sheet)?.sheets ?? []).sorted { $0.uuid < $1.uuid }
                for i in list.indices {
                    for j in (i + 1)..<list.count where list[i].name.lowercased() == list[j].name.lowercased() {
                        add(.duplicateSheetNames, [sheetItem(list[i], sheet: sheet), sheetItem(list[j], sheet: sheet)], at: list[i].position,
                            screen: sheet, specific: nil)
                    }
                }
            }
        }

        // MARK: CONNECTION_GRAPH::RunERC

        mutating func runConnectionGraphERC() {
            var seenDrivers = Set<String>()
            for subgraph in graph.subgraphs where !subgraph.absorbed {
                if let driver = subgraph.driver {
                    let key = graph.sheets[driver.sheet].file + "|" + driver.uuid
                    if seenDrivers.contains(key) { continue }
                    seenDrivers.insert(key)
                }
                if settings.enabled(.multipleNetNames) { checkMultipleDrivers(subgraph) }
                subgraph.resolveDrivers()
                if settings.enabled(.wireDangling) { checkFloatingWires(subgraph) }
                if settings.enabled(.unconnectedWireEndpoint) { checkDanglingWireEndpoints(subgraph) }
                if settings.enabled(.noConnectConnected) || settings.enabled(.noConnectDangling) || settings.enabled(.pinNotConnected) {
                    checkNoConnects(subgraph)
                }
                if settings.enabled(.labelDangling) || settings.enabled(.isolatedPinLabel) { checkLabels(subgraph) }
            }
            if settings.enabled(.hierLabelMismatch) || settings.enabled(.pinNotConnected) { checkHierSheets() }
        }

        mutating func checkMultipleDrivers(_ subgraph: Subgraph) {
            guard subgraph.multipleDrivers, let primary = subgraph.driver else { return }
            for driver in subgraph.orderedDrivers where driver !== primary {
                guard driver.kind == .label || (driver.kind == .pin && driver.isPower) else { continue }
                let (primaryName, secondaryName) = (subgraph.name(of: primary), subgraph.name(of: driver))
                if primaryName == secondaryName { continue }
                add(.multipleNetNames, [item(primary), item(driver)], at: driver.position, screen: subgraph.sheet, specific: subgraph.sheet,
                    main: subgraph.sheet, aux: subgraph.sheet,
                    message: "Both \(primaryName) and \(secondaryName) are attached to the same items; \(primaryName) will be used in the netlist")
                return
            }
        }

        mutating func checkFloatingWires(_ subgraph: Subgraph) {
            guard subgraph.driver == nil else { return }
            let wires = subgraph.ordered.filter { $0.kind == .wire }
            guard let first = wires.first else { return }
            add(.wireDangling, wires.prefix(4).map(item), at: first.position, screen: subgraph.sheet, specific: subgraph.sheet)
        }

        mutating func checkDanglingWireEndpoints(_ subgraph: Subgraph) {
            for wire in subgraph.ordered where wire.kind == .wire {
                if wire.startDangling { add(.unconnectedWireEndpoint, [item(wire)], at: wire.position, screen: subgraph.sheet, specific: subgraph.sheet) }
                if wire.endDangling { add(.unconnectedWireEndpoint, [item(wire)], at: wire.end, screen: subgraph.sheet, specific: subgraph.sheet) }
            }
        }

        mutating func checkNoConnects(_ subgraph: Subgraph) {
            let sheet = subgraph.sheet
            var pin: Node?
            var uniquePins: [Node] = []
            var uniqueLabels: [Node] = []
            func process(_ other: Subgraph) {
                for item in other.ordered {
                    switch item.kind {
                    case .pin:
                        if other === subgraph { pin = item }
                        if !uniquePins.contains(where: { stacked(item, $0) || sameObject(item, $0) }) { uniquePins.append(item) }
                    case .label:
                        if !uniqueLabels.contains(where: { sameObject(item, $0) }) { uniqueLabels.append(item) }
                    default: break
                    }
                }
            }
            if let others = graph.netNameToSubgraphs[resolvedName(subgraph)] { for other in others { process(other) } } else { process(subgraph) }
            if let flag = subgraph.noConnect {
                if !subgraph.hierPins.isEmpty || !subgraph.hierPorts.isEmpty {
                    let clean = !subgraph.items.contains { $0.kind == .pin || ($0.kind == .label && $0.labelKind != .hierarchical) }
                    if clean { return }
                }
                if subgraph.hierPins.contains(where: { $0.position == flag.position }) { return }
                if subgraph.hierPorts.contains(where: { $0.position == flag.position }) { return }
                // a symbol's not-connected pin under the flag
                var firstPins: [Int: Node] = [:]
                for node in nodes(sheet) where node.kind == .pin && node.position == flag.position && firstPins[node.symbolIndex] == nil {
                    firstPins[node.symbolIndex] = node
                }
                if firstPins.values.contains(where: { $0.pin.type == .noConnect }) { return }
                if uniquePins.count > 1 && settings.enabled(.noConnectConnected) {
                    if let pin {
                        add(.noConnectConnected, [item(pin), item(flag)], at: pin.position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                    } else {
                        add(.noConnectConnected, [item(flag)], at: flag.position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                    }
                }
                if uniquePins.isEmpty && uniqueLabels.isEmpty && settings.enabled(.noConnectDangling) {
                    add(.noConnectDangling, [item(flag)], at: flag.position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                }
            } else {
                var hasOtherConnections = false
                var pins: [Node] = []
                for item in subgraph.ordered {
                    if item.kind == .pin {
                        if !hasOtherConnections && !pins.isEmpty && !item.symbolIsPower {
                            if pins.contains(where: { !stacked(item, $0) }) { hasOtherConnections = true }
                        }
                        pins.append(item)
                    } else if graph.priority(item) != .none {
                        hasOtherConnections = true
                    }
                }
                pin = pins.first
                if let power = pins.first(where: { $0.pin.type == .powerIn && !$0.isPower }) { pin = power }
                if let found = pin, !hasOtherConnections, !found.isPower, !found.symbolIsPower {
                    let (name, local) = (found.connection.fullName(), found.connection.fullName(ignoreSheet: true))
                    if graph.globalLabelCache.contains(name) || graph.localLabelCache.contains("\(sheet)|" + local) { hasOtherConnections = true }
                }
                if let found = pin, !hasOtherConnections, found.pin.type != .noConnect, found.pin.type != .free, settings.enabled(.pinNotConnected) {
                    add(.pinNotConnected, [item(found)], at: found.position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                }
                if pins.count > 1 {
                    for test in pins where test.symbolIsPower && test.connected.isEmpty && settings.enabled(.pinNotConnected) {
                        add(.pinNotConnected, [item(test)], at: test.position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                    }
                }
            }
        }

        mutating func checkLabels(_ subgraph: Subgraph) {
            guard subgraph.driverConnection != nil else { return }
            let sheet = subgraph.sheet
            var hasNoConnect = subgraph.noConnect != nil
            func pins(in s: Subgraph) -> Int { s.items.filter { $0.kind == .pin }.count }
            let pinCount = pins(in: subgraph)
            var labels: [KiCadSchematic.LabelKind: [Node]] = [:]
            for item in subgraph.ordered where item.kind == .label {
                labels[item.labelKind, default: []].append(item)
                if item.dangling {
                    if settings.enabled(.labelDangling) { add(.labelDangling, [self.item(item)], at: item.position, screen: sheet, specific: sheet) }
                    return
                }
            }
            if labels.isEmpty || pinCount > 1 { return }
            let netName = resolvedName(subgraph)
            for kind in [KiCadSchematic.LabelKind.local, .global, .hierarchical] {
                for text in labels[kind] ?? [] {
                    var (allPins, localPins) = (pinCount, pinCount)
                    var hasLocalHierarchy = false
                    if !subgraph.hierPins.isEmpty || !subgraph.hierPorts.isEmpty {
                        let ports = Set(subgraph.hierPorts.map { subgraph.name(of: $0) })
                        if subgraph.hierPins.count + ports.count > 1 { hasLocalHierarchy = true }
                    }
                    for neighbor in graph.netNameToSubgraphs[netName] ?? [] where neighbor !== subgraph {
                        if neighbor.noConnect != nil { hasNoConnect = true }
                        let pins = pins(in: neighbor)
                        allPins += pins
                        if neighbor.sheet == sheet {
                            localPins += pins
                            if !neighbor.hierPins.isEmpty || !neighbor.hierPorts.isEmpty { hasLocalHierarchy = true }
                        }
                    }
                    if allPins == 1 && !hasNoConnect && settings.enabled(.isolatedPinLabel) {
                        add(.isolatedPinLabel, [item(text)], at: text.position, screen: sheet, specific: sheet)
                    }
                    if allPins == 0 || (kind == .local && localPins == 0 && allPins > 1 && !hasNoConnect && !hasLocalHierarchy) {
                        if settings.enabled(.labelDangling) { add(.labelDangling, [item(text)], at: text.position, screen: sheet, specific: sheet) }
                    }
                }
            }
        }

        mutating func checkHierSheets() {
            for sheet in graph.sheets.indices {
                if sheet == graph.sheets.firstIndex(where: { $0.ids.count == 1 }) {
                    for label in nodes(sheet) where label.kind == .label && label.labelKind == .hierarchical && settings.enabled(.pinNotConnected) {
                        add(.pinNotConnected, [item(label)], at: label.position, screen: sheet, specific: nil,
                            message: "Hierarchical label '\(label.text)' in root sheet cannot be connected to non-existent parent sheet")
                    }
                }
                guard let screen = screen(sheet) else { continue }
                for (k, box) in screen.sheets.enumerated() {
                    var pins: [String: Node] = [:]
                    var order: [String] = []
                    for pin in nodes(sheet) where pin.kind == .sheetPin && pin.sheetIndex == k {
                        if settings.enabled(.hierLabelMismatch) {
                            if pins[pin.text] == nil { order.append(pin.text) }
                            pins[pin.text] = pin
                        }
                        if pin.dangling && settings.enabled(.pinNotConnected) {
                            add(.pinNotConnected, [item(pin)], at: pin.position, screen: sheet, specific: sheet, main: sheet)
                        }
                    }
                    guard settings.enabled(.hierLabelMismatch), let child = graph.child(of: sheet, sheetIndex: k) else { continue }
                    var labels: [String: Node] = [:]
                    var matched = Set<String>()
                    for label in nodes(child) where label.kind == .label && label.labelKind == .hierarchical {
                        if pins[label.text] == nil { labels[label.text] = label } else { matched.insert(label.text) }
                    }
                    for name in order.sorted(by: KiCadSchematicGraph.precedes) where !matched.contains(name) {
                        guard let pin = pins[name] else { continue }
                        add(.hierLabelMismatch, [item(pin)], at: pin.position, screen: sheet, specific: sheet, main: sheet,
                            message: "Sheet pin \(name) has no matching hierarchical label inside the sheet")
                    }
                    for name in labels.keys.sorted(by: KiCadSchematicGraph.precedes) {
                        let label = labels[name]!
                        add(.hierLabelMismatch, [item(label)], at: label.position, screen: child, specific: child, main: child,
                            message: "Hierarchical label \(name) has no matching sheet pin in the parent sheet")
                    }
                    _ = box
                }
            }
        }

        // MARK: Units of a package

        /// SCH_SHEET_LIST::GetMultiUnitSymbols: the units of each package by its reference
        func multiUnitSymbols() -> [(reference: String, units: [(symbol: KiCadSchematic.Symbol, index: Int, sheet: Int, unit: Int)])] {
            var map: [String: [(symbol: KiCadSchematic.Symbol, index: Int, sheet: Int, unit: Int)]] = [:]
            for sheet in graph.sheets.indices {
                for (index, symbol) in symbols(sheet) {
                    guard let library = graph.library(of: symbol, file: graph.sheets[sheet].file), library.unitCount > 1 else { continue }
                    let (reference, unit) = graph.instance(symbol, sheet: sheet)
                    if reference.hasSuffix("?") || reference.isEmpty { continue }
                    map[reference, default: []].append((symbol, index, sheet, unit))
                }
            }
            return map.keys.sorted(by: KiCadSchematicGraph.precedes).map { ($0, map[$0]!) }
        }

        mutating func testMultiunitFootprints() {
            for (_, units) in multiUnitSymbols() {
                guard let first = units.first(where: { !$0.symbol.field("Footprint").isEmpty }) else { continue }
                let footprint = first.symbol.field("Footprint")
                for second in units {
                    let other = second.symbol.field("Footprint")
                    if !other.isEmpty && other != footprint {
                        add(.differentUnitFootprint, [symbolItem(first.symbol, sheet: first.sheet), symbolItem(second.symbol, sheet: second.sheet)],
                            at: second.symbol.position, screen: second.sheet, specific: nil)
                    }
                }
            }
        }

        mutating func testMissingUnits() {
            for (_, units) in multiUnitSymbols() {
                let base = units[0]
                guard let library = graph.library(of: base.symbol, file: graph.sheets[base.sheet].file), units.count != library.unitCount else { continue }
                let missing = Set(1...library.unitCount).subtracting(units.map(\.unit)).sorted()
                func report(_ check: Check) {
                    add(check, [symbolItem(base.symbol, sheet: base.sheet)], at: base.symbol.position, screen: base.sheet, specific: base.sheet,
                        main: base.sheet)
                }
                if !missing.isEmpty && settings.enabled(.missingUnit) { report(.missingUnit) }
                var (power, input, bidi) = (false, false, false)
                for unit in missing {
                    for item in library.items where item.unit == 0 || item.unit == unit {
                        guard let pin = item.pin else { continue }
                        switch pin.type {
                        case .powerIn: power = true
                        case .bidirectional: bidi = true
                        case .input: input = true
                        default: break
                        }
                    }
                }
                if power && settings.enabled(.missingPowerPin) { report(.missingPowerPin) }
                if input && settings.enabled(.missingInputPin) { report(.missingInputPin) }
                if bidi && settings.enabled(.missingBidiPin) { report(.missingBidiPin) }
            }
        }

        mutating func testMultiUnitPinConflicts() {
            var pinToNet: [String: (net: String, pin: Node)] = [:]
            for (netName, subgraphs) in graph.netMap {
                for subgraph in subgraphs {
                    for pin in subgraph.ordered where pin.kind == .pin {
                        guard let library = pin.library, library.unitCount > 1 else { continue }
                        let name = pin.reference() + ":" + pin.pin.shownNumber
                        if let known = pinToNet[name] {
                            if known.net != netName {
                                add(.differentUnitNet, [item(pin), item(known.pin)], at: pin.position, screen: subgraph.sheet, specific: subgraph.sheet,
                                    main: subgraph.sheet, aux: subgraph.sheet)
                            }
                        } else {
                            pinToNet[name] = (netName, pin)
                        }
                    }
                }
            }
        }

        mutating func testDuplicatePinNets() {
            for sheet in graph.sheets.indices {
                for (index, symbol) in symbols(sheet) {
                    guard let library = graph.library(of: symbol, file: graph.sheets[sheet].file), !library.duplicatePinNumbersAreJumpers else { continue }
                    var byNumber: [String: [Node]] = [:]
                    for pin in pins(ofSymbol: index, sheet: sheet) { byNumber[pin.pin.number, default: []].append(pin) }
                    for number in byNumber.keys.sorted(by: KiCadSchematicGraph.precedes) {
                        let group = byNumber[number]!
                        guard group.count > 1 else { continue }
                        let first = group[0].connection.fullName()
                        if let conflict = group.dropFirst().first(where: { $0.connection.fullName() != first }) {
                            add(.duplicatePins, [item(group[0]), item(conflict)], at: group[0].position, screen: sheet, specific: sheet, main: sheet, aux: sheet)
                        }
                    }
                }
            }
        }

        // MARK: Pin to pin

        mutating func testPinToPin() {
            let weights: [KiCadSymbol.PinType: Int] = [.free: 11, .unspecified: 10, .passive: 9, .openCollector: 8, .openEmitter: 7, .input: 6,
                                                       .triState: 5, .bidirectional: 4, .output: 3, .powerIn: 2, .powerOut: 1, .noConnect: 0]
            let driving: Set<KiCadSymbol.PinType> = [.output, .powerOut, .passive, .triState, .bidirectional]
            for (_, subgraphs) in graph.netMap {
                var pins: [Node] = []
                var hasNoConnect = false
                for subgraph in subgraphs {
                    if subgraph.noConnect != nil { hasNoConnect = true }
                    pins += subgraph.ordered.filter { $0.kind == .pin }
                }
                pins = pins.enumerated().sorted { a, b in
                    let c = KiCadSymbol.strNumCmp(a.element.reference(), b.element.reference())
                    if c != 0 { return c < 0 }
                    let n = KiCadSymbol.strNumCmp(a.element.pin.number, b.element.pin.number)
                    if n != 0 { return n < 0 }
                    return a.offset < b.offset
                }.map(\.element)
                var needsDriver: Node?
                var hasDriver = false
                var powerInNeedingDrivers: [Node] = []
                let isPowerNet = pins.contains { $0.pin.type == .powerIn }
                var mismatches: [(Int, Int, PinConflict)] = []
                var weightOf: [Int: Int] = [:]
                for (r, ref) in pins.enumerated() {
                    let refType = ref.pin.type
                    if refType == .input || refType == .powerIn {
                        if refType == .powerIn { powerInNeedingDrivers.append(ref) }
                        if needsDriver == nil || (!needsDriver!.pin.visible && ref.pin.visible)
                            || (isPowerNet != (needsDriver!.pin.type == .powerIn) && isPowerNet == (refType == .powerIn)) {
                            needsDriver = ref
                        }
                    }
                    hasDriver = hasDriver || (isPowerNet ? refType == .powerOut : driving.contains(refType))
                    for t in (r + 1)..<pins.count {
                        let test = pins[t]
                        if stacked(ref, test) && ref.sheet == test.sheet { continue }
                        hasDriver = hasDriver || (isPowerNet ? test.pin.type == .powerOut : driving.contains(test.pin.type))
                        let conflict = settings.pinMap[refType.rawValue][test.pin.type.rawValue]
                        if conflict != .ok && settings.enabled(.pinToPin) {
                            mismatches.append((r, t, conflict))
                            weightOf[r] = weights[refType]
                            weightOf[t] = weights[test.pin.type]
                        }
                    }
                }
                // the pins by weight, heaviest first: a std::multimap filled through an inserter from a map ordered by
                // the pins' places, the order libstdc++'s insert with a hint gives equal weights
                var order: [(weight: Int, pin: Int)] = []
                var hint = 0
                for p in weightOf.keys.sorted() {
                    let k = weightOf[p]!
                    func upperBound() -> Int { order.firstIndex { k > $0.weight } ?? order.count }
                    func lowerBound() -> Int { order.firstIndex { !($0.weight > k) } ?? order.count }
                    let n = order.count
                    let place: Int
                    if hint == n {
                        place = n > 0 && !(k > order[n - 1].weight) ? n : upperBound()
                    } else if !(order[hint].weight > k) {
                        place = hint == 0 ? 0 : !(k > order[hint - 1].weight) ? hint : upperBound()
                    } else {
                        place = hint == n - 1 ? n : !(order[hint + 1].weight > k) ? hint + 1 : lowerBound()
                    }
                    order.insert((k, p), at: place)
                    hint = place + 1
                }
                for (_, p) in order {
                    if mismatches.isEmpty { break }
                    let pin = pins[p]
                    var nearest: Int?
                    var smallest = Double.infinity
                    var conflict = PinConflict.ok
                    mismatches.removeAll { m in
                        let other: Int
                        if m.0 == p { other = m.1 } else if m.1 == p { other = m.0 } else { return false }
                        if graph.sheets[pin.sheet].path != graph.sheets[pins[other].sheet].path {
                            if smallest.isInfinite {
                                nearest = other
                                conflict = m.2
                            }
                        } else {
                            let (dx, dy) = (Double(pin.position.x - pins[other].position.x), Double(pin.position.y - pins[other].position.y))
                            let distance = (dx * dx + dy * dy).squareRoot()
                            if smallest.isInfinite || distance < smallest {
                                smallest = distance
                                nearest = other
                                conflict = m.2
                            }
                        }
                        return true
                    }
                    if let nearest {
                        let other = pins[nearest]
                        add(.pinToPin, [item(pin), item(other)], at: pin.position, screen: pin.sheet, specific: pin.sheet, main: pin.sheet, aux: other.sheet,
                            message: "Pins of type \(pinTypeName(pin.pin.type)) and \(pinTypeName(other.pin.type)) are connected", pinError: conflict)
                    }
                }
                if let needsDriver, !hasDriver, !hasNoConnect {
                    let check: Check = isPowerNet ? .powerPinNotDriven : .pinNotDriven
                    if settings.enabled(check) {
                        let pin = isPowerNet && !powerInNeedingDrivers.isEmpty ? powerInNeedingDrivers[0] : needsDriver
                        add(check, [item(pin)], at: pin.position, screen: pin.sheet, specific: pin.sheet, main: pin.sheet)
                    }
                }
            }
        }

        mutating func testGroundPins() {
            func isGround(_ text: String) -> Bool {
                let upper = text.uppercased()
                return upper.contains("GND") || upper == "EARTH" || upper.hasPrefix("EARTH_") || upper == "VSS" || upper == "VSSA"
            }
            for sheet in graph.sheets.indices {
                for (index, _) in symbols(sheet) {
                    var hasGroundNet = false
                    var mismatched: [Node] = []
                    for pin in pins(ofSymbol: index, sheet: sheet) {
                        let netIsGround = isGround(pin.connection.fullName())
                        guard pin.pin.type == .powerOut || pin.pin.type == .powerIn else { continue }
                        if netIsGround { hasGroundNet = true }
                        if isGround(pin.pin.shownName) && !netIsGround { mismatched.append(pin) }
                    }
                    if hasGroundNet {
                        for pin in mismatched {
                            add(.groundPinNotGround, [item(pin)], at: pin.position, screen: sheet, specific: sheet, main: sheet,
                                message: "Pin \(pin.pin.shownName) not connected to ground net")
                        }
                    }
                }
            }
        }

        mutating func testStackedPinNotation() {
            for sheet in graph.sheets.indices {
                for (index, _) in symbols(sheet) {
                    for pin in pins(ofSymbol: index, sheet: sheet) where !KiCadSymbol.expandStackedPinNotation(pin.pin.number).valid {
                        add(.stackedPinName, [item(pin)], at: pin.position, screen: sheet, specific: sheet, main: sheet)
                    }
                }
            }
        }

        // MARK: Labels

        /// The text a power pin stands for: its symbol's value (or, for a part's own power pin, its name)
        func powerText(_ pin: Node) -> String {
            pin.isGlobalPower && !(pin.library?.power == .global) ? pin.pin.shownName : (pin.symbol?.field("Value") ?? "")
        }

        mutating func testSameLocalGlobalLabel() {
            var globals: [String: Node] = [:]
            var locals: [String: Node] = [:]
            for (_, subgraphs) in graph.netMap {
                for subgraph in subgraphs {
                    for item in subgraph.ordered {
                        if item.kind == .label && item.labelKind != .hierarchical {
                            if item.labelKind == .local {
                                if let known = locals[item.text], !(item.uuid < known.uuid) { continue }
                                locals[item.text] = item
                            } else {
                                if let known = globals[item.text], !(item.uuid < known.uuid) { continue }
                                globals[item.text] = item
                            }
                        } else if item.kind == .pin && item.isPower && item.symbol != nil {
                            let text = powerText(item)
                            if item.isGlobalPower {
                                if let known = globals[text], !(item.uuid < known.uuid) { continue }
                                globals[text] = item
                            } else {
                                if let known = locals[text], !(item.uuid < known.uuid) { continue }
                                locals[text] = item
                            }
                        }
                    }
                }
            }
            for text in globals.keys.sorted(by: KiCadSchematicGraph.precedes) {
                guard let local = locals[text], let global = globals[text] else { continue }
                let check: Check = global.kind == .pin && local.kind == .pin ? .sameLocalGlobalPower : .sameLocalGlobalLabel
                guard settings.enabled(check) else { continue }
                add(check, [item(global), item(local)], at: global.position, screen: global.sheet, specific: global.sheet, main: global.sheet, aux: local.sheet)
            }
        }

        mutating func testSimilarLabels() {
            var map: [String: [(text: String, node: Node)]] = [:]
            for (_, subgraphs) in graph.netMap {
                for subgraph in subgraphs {
                    for item in subgraph.ordered {
                        if item.kind == .label {
                            map[item.text.lowercased(), default: []].append((item.text, item))
                        } else if item.kind == .pin && item.isPower {
                            let text = item.symbol?.field("Value") ?? ""
                            map[text.lowercased(), default: []].append((text, item))
                        }
                    }
                }
            }
            for key in map.keys.sorted(by: KiCadSchematicGraph.precedes) {
                let entries = map[key]!.sorted { a, b in
                    let (pa, pb) = (graph.sheets[a.node.sheet].path, graph.sheets[b.node.sheet].path)
                    return pa != pb ? pa < pb : a.node.uuid < b.node.uuid
                }
                for i in entries.indices {
                    for j in (i + 1)..<entries.count {
                        let (a, b) = (entries[i], entries[j])
                        if a.text == b.text { continue }
                        if a.node.kind == .label && a.node.labelKind == .local && b.node.kind == .label && b.node.labelKind == .local
                            && a.node.sheet != b.node.sheet { continue }
                        let check: Check = a.node.kind == .pin && b.node.kind == .pin ? .similarPower
                            : (a.node.kind == .pin || b.node.kind == .pin) ? .similarLabelAndPower : .similarLabels
                        guard settings.enabled(check) else { continue }
                        add(check, [item(a.node), item(b.node)], at: a.node.position, screen: a.node.sheet, specific: a.node.sheet,
                            main: a.node.sheet, aux: b.node.sheet)
                    }
                }
            }
        }

        mutating func testFieldNameWhitespace() {
            for sheet in graph.sheets.indices {
                guard let screen = screen(sheet) else { continue }
                for (_, symbol) in symbols(sheet) {
                    for field in symbol.fields where field.name != field.name.trimmingCharacters(in: .whitespacesAndNewlines) {
                        var fieldItem = symbolItem(symbol, sheet: sheet)
                        (fieldItem.kind, fieldItem.description, fieldItem.position) = (.field, "Field '\(field.name)'", field.position)
                        add(.fieldNameWhitespace, [symbolItem(symbol, sheet: sheet), fieldItem], at: field.position, screen: sheet,
                            specific: sheet, main: sheet, aux: sheet)
                    }
                }
                _ = screen
            }
        }

        mutating func testNoConnectPins() {
            for sheet in graph.sheets.indices {
                var map: [KiCadSymbolPoint: [KiCadERC.Item]] = [:]
                var nc: [KiCadSymbolPoint: Bool] = [:]
                let all = nodes(sheet)
                for pin in all where pin.kind == .pin && pin.pin.type == .noConnect {
                    map[pin.position, default: []].append(item(pin))
                }
                func addOther(_ point: KiCadSymbolPoint, _ other: KiCadERC.Item) {
                    if map[point] != nil {
                        map[point]!.append(other)
                        nc[point] = false
                    }
                }
                for node in all where node.kind != .noConnect {
                    switch node.kind {
                    case .pin where node.pin.type != .noConnect: addOther(node.position, item(node))
                    case .wire:
                        addOther(node.position, item(node))
                        addOther(node.end, item(node))
                    case .pin: break
                    default: addOther(node.position, item(node))
                    }
                }
                for point in map.keys.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
                    let items = map[point]!
                    guard items.count > 1, nc[point] == false else { continue }
                    add(.noConnectConnected, Array(items.prefix(4)), at: point, screen: sheet, specific: sheet)
                }
            }
        }

        mutating func testOffGridEndpoints() {
            let grid = settings.connectionGrid
            func off(_ p: KiCadSymbolPoint) -> Bool { p.x % grid != 0 || p.y % grid != 0 }
            for sheet in uniqueScreens {
                for node in nodes(sheet) where node.kind == .wire {
                    if off(node.position) {
                        add(.endpointOffGrid, [item(node)], at: node.position, screen: sheet, specific: nil)
                    } else if off(node.end) {
                        add(.endpointOffGrid, [item(node)], at: node.end, screen: sheet, specific: nil)
                    }
                }
                for (index, symbol) in symbols(sheet) {
                    // (the pins of the unit the symbol shows where no sheet path is asked)
                    guard let library = graph.library(of: symbol, file: graph.sheets[sheet].file) else { continue }
                    for item in library.sortedItems() where (item.unit == 0 || item.unit == symbol.unit) && (item.bodyStyle == 0 || item.bodyStyle == symbol.bodyStyle) {
                        guard let pin = item.pin, pin.type != .noConnect else { continue }
                        let position = symbol.place(pin.position)
                        if off(position) {
                            var found = Item(kind: .pin, uuid: symbol.pins.first { $0.number == pin.number }?.uuid ?? symbol.uuid, sheet: sheet,
                                             position: position, description: "Symbol \(graph.instance(symbol, sheet: sheet).reference) Pin \(pin.shownNumber)")
                            found.reference = graph.instance(symbol, sheet: sheet).reference
                            found.pin = pin.shownNumber
                            found.symbol = symbol.uuid
                            add(.endpointOffGrid, [found], at: position, screen: sheet, specific: nil)
                            break
                        }
                    }
                    _ = index
                }
            }
        }

        mutating func testLabelMultipleWires() {
            for sheet in graph.sheets.indices {
                let all = nodes(sheet)
                var points: [KiCadSymbolPoint: [Node]] = [:]
                for label in all where label.kind == .label && label.labelKind == .local { points[label.position, default: []].append(label) }
                for point in points.keys.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
                    // (the wires whose boxes hold the point, as KiCad's R-tree finds them, but for those that end there)
                    let lines = all.filter { $0.kind == .wire && $0.position != point && $0.end != point
                        && point.x >= min($0.position.x, $0.end.x) && point.x <= max($0.position.x, $0.end.x)
                        && point.y >= min($0.position.y, $0.end.y) && point.y <= max($0.position.y, $0.end.y) }
                    guard lines.count > 1 else { continue }
                    add(.labelMultipleWires, [item(points[point]![0])] + lines.prefix(3).map(item), at: point, screen: sheet, specific: sheet)
                }
            }
        }

        // MARK: The report

        /// The markers as KiCad's report lists them: each screen's markers once (one at a point with the same error,
        /// items and sheet paths made one), a sheet-specific marker on its own sheet path only, the others on the first
        /// sheet path that shows their screen
        func report() -> [Violation] {
            var seenScreens = Set<String>()
            var violations: [Violation] = []
            let nilID = "00000000-0000-0000-0000-000000000000"
            for sheet in graph.unorderedSheets {
                let file = graph.sheets[sheet].file
                let first = seenScreens.insert(file).inserted
                var serialized = Set<String>()
                for marker in markers where marker.screen == file {
                    let key = [marker.check.rawValue, "\(marker.position.x)", "\(marker.position.y)", marker.items.first?.uuid ?? nilID,
                               marker.items.count > 1 ? marker.items[1].uuid : nilID,
                               marker.specificSheet.map { graph.sheets[$0].path } ?? "", marker.mainSheet.map { graph.sheets[$0].path } ?? "",
                               marker.auxSheet.map { graph.sheets[$0].path } ?? ""].joined(separator: "|")
                    guard serialized.insert(key).inserted else { continue }
                    if let specific = marker.specificSheet, specific != sheet { continue }
                    if !first && marker.specificSheet == nil { continue }
                    var severity = settings.severity(marker.check)
                    if marker.check == .pinToPin { severity = marker.pinError == .error ? .error : .warning }
                    if marker.check == .duplicatePins { severity = .error }
                    let root = graph.sheets.firstIndex { $0.ids.count == 1 } ?? 0
                    violations.append(Violation(check: marker.check, severity: severity, message: marker.message, items: marker.items,
                                                position: marker.position, sheet: marker.specificSheet ?? marker.mainSheet ?? sheet,
                                                reportSheet: marker.mainSheet ?? root))
                }
            }
            return violations
        }
    }
}
