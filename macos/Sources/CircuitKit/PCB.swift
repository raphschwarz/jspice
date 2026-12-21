import Foundation
import KiCadKit

/// What a circuit says about its printed circuit board beyond its parts and wires: the footprints chosen where JSpice's
/// own choice will not do, the parts left off the board or not fitted, and the chips' units as the board has them
/// packed, so that the board keeps its layout as the schematic changes. Saved with the circuit.
public struct PCBDesign: Codable, Hashable, Sendable {
    /// Each part's footprint where it is not the one JSpice would choose ("Resistor_SMD:R_1206_3216Metric"), by the
    /// part's id
    public var footprints: [String: String] = [:]
    /// A transistor's legs in the order of its footprint's pads ("EBC", "BCE", "GDS"), where not the part's own
    public var pinouts: [String: String] = [:]
    /// Parts not on the board (a probe, a source that stands for what is wired to the board)
    public var offBoard: Set<String> = []
    /// Parts on the board but not fitted
    public var doNotPopulate: Set<String> = []
    /// Each part's number at the board house that assembles it (an LCSC number, "C25804", for JLCPCB), by the part's
    /// id: the board's LCSC field, and the assembly bill of materials' part number
    public var partNumbers: [String: String] = [:]
    /// Each part's manufacturer's part number and its manufacturer, by the part's id: the board's MPN and Manufacturer
    /// fields, which a supplier's stock and prices are looked up by
    public var manufacturerPartNumbers: [String: String] = [:]
    public var manufacturers: [String: String] = [:]
    /// Each chip unit's package and place in it (U1, unit 0 for A), as the board has them
    public var units: [String: Unit] = [:]
    /// The references of what has none of its own in the schematic (packages of several units, pin headers for supplies),
    /// by the id the board links them by
    public var references: [String: String] = [:]
    /// Through-hole or surface-mount parts, where a part has no footprint of its own
    public var style: Style = .throughHole
    /// The board's file, relative to the circuit's (by default the circuit's name with .kicad_pcb)
    public var board: String?
    /// Copper layers for a new board: 2, 4 or 6
    public var copperLayers: Int = 2
    /// Each part's terminals' pads on a package another program made the board with (an Eagle board's), by the
    /// part's id: such a part goes on the board as that program's package, every pad where that program has it,
    /// its units (`units`: U1A, U1B and U1's supply pins) together on one footprint (`footprints`), rather than as
    /// JSpice would package it
    public var pads: [String: [String: [String]]] = [:]
    /// The value that program's board gives such a part ("TL072CP", "10K"), by the part's id: its value on the board
    /// too, as long as its resistance, capacitance or inductance is the one it came with
    public var values: [String: ForeignValue] = [:]

    public struct ForeignValue: Codable, Hashable, Sendable {
        public var text: String
        /// The part's resistance, capacitance or inductance when it was given `text` (nil: none, or none of its own)
        public var quantity: Double?

        public init(text: String, quantity: Double?) { (self.text, self.quantity) = (text, quantity) }
    }
    /// Each electrolytic's + terminal ("a" or "b") as its board has it, by the part's id: settled by the circuit's resting
    /// voltages when it first goes on the board, then kept, so that a change elsewhere that moves those voltages (an
    /// oscillator's, which rest nowhere for long) never turns it round under its tracks
    public var polarity: [String: String] = [:]
    /// Each electrolytic's voltage rating as its board has it, by the part's id: kept as the circuit's resting voltages
    /// move, unless they come to need a higher one (or the part is given its own)
    public var ratings: [String: Double] = [:]
    /// What the board had of each part when the two were last brought together, by the path its footprint is linked
    /// by: the common ground from which a difference is known to be the board's (to bring back to the schematic) or the
    /// schematic's (to take to the board)
    public var synced: [String: Synced] = [:]

    public struct Synced: Codable, Hashable, Sendable {
        public var reference: String
        public var value: String
        public var footprint: String
        public var doNotPopulate: Bool

        public init(reference: String, value: String, footprint: String, doNotPopulate: Bool) {
            (self.reference, self.value, self.footprint, self.doNotPopulate) = (reference, value, footprint, doNotPopulate)
        }
    }

    public struct Unit: Codable, Hashable, Sendable {
        public var package: String
        public var unit: Int

        public init(package: String, unit: Int) { self.package = package; self.unit = unit }
    }

    public enum Style: String, Codable, CaseIterable, Sendable, Identifiable {
        case throughHole
        case surfaceMount

        public var id: String { rawValue }
        public var title: String { self == .throughHole ? "Through-hole" : "Surface-mount" }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        footprints = try c.decodeIfPresent([String: String].self, forKey: .footprints) ?? [:]
        pinouts = try c.decodeIfPresent([String: String].self, forKey: .pinouts) ?? [:]
        offBoard = try c.decodeIfPresent(Set<String>.self, forKey: .offBoard) ?? []
        doNotPopulate = try c.decodeIfPresent(Set<String>.self, forKey: .doNotPopulate) ?? []
        partNumbers = try c.decodeIfPresent([String: String].self, forKey: .partNumbers) ?? [:]
        manufacturerPartNumbers = try c.decodeIfPresent([String: String].self, forKey: .manufacturerPartNumbers) ?? [:]
        manufacturers = try c.decodeIfPresent([String: String].self, forKey: .manufacturers) ?? [:]
        units = try c.decodeIfPresent([String: Unit].self, forKey: .units) ?? [:]
        references = try c.decodeIfPresent([String: String].self, forKey: .references) ?? [:]
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? .throughHole
        board = try c.decodeIfPresent(String.self, forKey: .board)
        copperLayers = try c.decodeIfPresent(Int.self, forKey: .copperLayers) ?? 2
        polarity = try c.decodeIfPresent([String: String].self, forKey: .polarity) ?? [:]
        ratings = try c.decodeIfPresent([String: Double].self, forKey: .ratings) ?? [:]
        synced = try c.decodeIfPresent([String: Synced].self, forKey: .synced) ?? [:]
        pads = try c.decodeIfPresent([String: [String: [String]]].self, forKey: .pads) ?? [:]
        values = try c.decodeIfPresent([String: ForeignValue].self, forKey: .values) ?? [:]
    }
}

/// The circuit as KiCad's board sees it: KiCad's netlist of the parts that go on the board (as the breadboard has them,
/// op-amps and gates packed into their chips with the supplies the chips need, supplies and what is wired from off
/// the board on pin headers), each on a footprint from KiCad's libraries with its pads numbered as KiCad numbers
/// them, each linked to the parts of the schematic it stands for by their ids
public enum PCBNetlistBuilder {
    public struct Result: Sendable {
        public var netlist: PCBNetlist
        /// The design with the packing and the references used, to keep them the same from one update to the next
        public var design: PCBDesign
        /// What to know: supplies the chips need that the circuit leaves implicit, electrolytics whose polarity the
        /// circuit's resting voltages could not settle
        public var notes: [String]
        /// The parts left without a footprint
        public var unassigned: [String]
        /// The schematic's parts each component stands for, by reference
        public var parts: [String: [UUID]]
        /// The board's net of each of the schematic's wires and net labels, by its id (for highlighting it on the board)
        public var wireNets: [UUID: String] = [:]
    }

    // footprints of KiCad's standard libraries
    static let resistorTHT = "Resistor_THT:R_Axial_DIN0207_L6.3mm_D2.5mm_P10.16mm_Horizontal"
    static let resistorSMD = "Resistor_SMD:R_0805_2012Metric"
    static let ceramicTHT = "Capacitor_THT:C_Disc_D5.0mm_W2.5mm_P5.00mm"
    static let ceramicSMD = "Capacitor_SMD:C_0805_2012Metric"
    static let inductorTHT = "Inductor_THT:L_Axial_L5.3mm_D2.2mm_P10.16mm_Horizontal_Vishay_IM-1"
    static let inductorSMD = "Inductor_SMD:L_0805_2012Metric"
    static let signalDiodeTHT = "Diode_THT:D_DO-35_SOD27_P7.62mm_Horizontal"
    static let signalDiodeSMD = "Diode_SMD:D_SOD-123"
    static let rectifierTHT = "Diode_THT:D_DO-41_SOD81_P10.16mm_Horizontal"
    static let rectifierSMD = "Diode_SMD:D_SMA"
    static let ledTHT = "LED_THT:LED_D5.0mm"
    static let ledSMD = "LED_SMD:LED_0805_2012Metric"
    static let to92 = "Package_TO_SOT_THT:TO-92_Inline"
    static let sot23 = "Package_TO_SOT_SMD:SOT-23"
    static let pot = "Potentiometer_THT:Potentiometer_Alpha_RD901F-40-00D_Single_Vertical"

    /// A radial electrolytic big enough for its capacitance
    static func electrolytic(_ farads: Double, _ style: PCBDesign.Style) -> String {
        if style == .surfaceMount {
            switch farads {
            case ..<27e-6: return "Capacitor_SMD:CP_Elec_4x5.4"
            case ..<56e-6: return "Capacitor_SMD:CP_Elec_5x5.4"
            case ..<120e-6: return "Capacitor_SMD:CP_Elec_6.3x5.4"
            case ..<270e-6: return "Capacitor_SMD:CP_Elec_8x6.2"
            default: return "Capacitor_SMD:CP_Elec_10x10"
            }
        }
        switch farads {
        case ..<56e-6: return "Capacitor_THT:CP_Radial_D5.0mm_P2.00mm"
        case ..<270e-6: return "Capacitor_THT:CP_Radial_D6.3mm_P2.50mm"
        case ..<560e-6: return "Capacitor_THT:CP_Radial_D8.0mm_P3.50mm"
        default: return "Capacitor_THT:CP_Radial_D10.0mm_P5.00mm"
        }
    }

    /// A chip's package: dual in line (0.3 in wide up to 28 pins, 0.6 in above), or small outline for surface mount
    static func chip(_ pins: Int, _ style: PCBDesign.Style) -> String {
        if style == .surfaceMount {
            switch pins {
            case 8: return "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm"
            case 14: return "Package_SO:SOIC-14_3.9x8.7mm_P1.27mm"
            case 16: return "Package_SO:SOIC-16_3.9x9.9mm_P1.27mm"
            case 18: return "Package_SO:SOIC-18W_7.5x11.6mm_P1.27mm"
            case 20: return "Package_SO:SOIC-20W_7.5x12.8mm_P1.27mm"
            case 24: return "Package_SO:SOIC-24W_7.5x15.4mm_P1.27mm"
            case 28: return "Package_SO:SOIC-28W_7.5x17.9mm_P1.27mm"
            default: break
            }
        }
        return "Package_DIP:DIP-\(pins)_W\(pins > 28 ? "15.24" : "7.62")mm"
    }

    /// A single row of 0.1 in header pins
    static func header(_ pins: Int) -> String {
        "Connector_PinHeader_2.54mm:PinHeader_1x" + String(format: "%02d", max(1, pins)) + "_P2.54mm_Vertical"
    }

    /// The parameter a part's value says (a resistor's resistance)
    static let valueQuantities: [ElementKind: String] = [.resistor: "resistance", .capacitor: "capacitance", .inductor: "inductance",
                                                         .potentiometer: "resistance"]

    /// A modelled part's value on a foreign package: the other program's (`given`: "TL072CP", "10K", or none) while
    /// the part's resistance, capacitance or inductance is the one it came with, else its own, a pot's with its taper,
    /// else what it is
    static func foreignValue(_ part: NetlistPart, given: PCBDesign.ForeignValue? = nil) -> String {
        if let given {
            guard let quantity = valueQuantities[part.kind] else { return given.text }
            if given.quantity == part.params[quantity] { return given.text }
        }
        switch part.kind {
        case .resistor: return compact(part.params["resistance"] ?? 0)
        case .capacitor: return compact(part.params["capacitance"] ?? 0)
        case .inductor: return compact(part.params["inductance"] ?? 0)
        case .potentiometer: return compact(part.params["resistance"] ?? 10_000) + ((part.params["taper"] ?? 0) >= 0.5 ? " A" : " B")
        default: return part.kind.displayName
        }
    }

    /// A value as KiCad's schematics write one: 10k, 4.7k, 100n, 10u
    public static func compact(_ value: Double) -> String {
        SI.format(value, unit: "").replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "µ", with: "u")
            .replacingOccurrences(of: "−", with: "-")
    }

    /// A net's name as it goes on the board: in ASCII
    static func boardNet(_ name: String) -> String {
        Topology.isGroundName(name) ? "GND" : name.replacingOccurrences(of: "−", with: "-")
    }

    struct Draft {
        var component: PCBNetlist.Component
        /// Each pad's net as the schematic names it, before unnamed nets are named for the board
        var nets: [String: String]
        var types: [String: (function: String, type: String)]
        var pads: [String]
        var parts: [UUID]
        /// Each pad's net's name where nothing else names it, for a part whose pins have names: KiCad's
        /// Net-(U1A-VBUS), and unconnected-(U1A-NC-Pad4) for the pad left free
        var defaultNets: [String: (net: String, free: String)] = [:]
        /// Pads of pins that are not drawn and so can be neither wired nor marked not connected: each alone on a net
        /// named as KiCad names a pin's net
        var dangling: Set<String> = []
    }

    /// The board netlist of `circuit`, as `design` (the circuit's own by default) would have it
    public static func netlist(_ circuit: Circuit, design: PCBDesign? = nil) -> Result {
        var design = design ?? circuit.pcb ?? PCBDesign()
        let style = design.style
        var packing: [UUID: (package: String, unit: Int)] = [:]
        for (id, unit) in design.units { if let uuid = UUID(uuidString: id) { packing[uuid] = (unit.package, unit.unit) } }
        // parts on another program's packages: kept out of JSpice's own packing, put on the board below
        let foreign = Set(design.pads.keys.compactMap { UUID(uuidString: $0) })
        for id in foreign { packing[id] = nil }
        let plan = Breadboard.plan(circuit, packing: packing, foreign: foreign)
        let elements = Dictionary(circuit.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var drafts: [Draft] = []
        // a foreign package's reference: its units' package (U1 for U1A, U1B), else the part's own name
        func foreignReference(_ part: NetlistPart) -> String { design.units[id(part).uuidString]?.package ?? part.name }
        var used = Set(plan.parts.map(\.name) + plan.packs.map(\.name) + plan.generic.compactMap { $0.part?.reference(of: $0.name) }
                       + plan.foreign.map(foreignReference))
        func fresh(_ prefix: String, key: String) -> String {
            if let kept = design.references[key], !kept.isEmpty, !used.contains(kept) {
                used.insert(kept)
                return kept
            }
            var k = 1
            while used.contains("\(prefix)\(k)") { k += 1 }
            used.insert("\(prefix)\(k)")
            return "\(prefix)\(k)"
        }
        func id(_ part: NetlistPart) -> UUID { part.id ?? KiCadNetlist.uuid("part " + part.name) }
        func hint(_ ids: [UUID]) -> KiCadPoint? {
            guard let e = ids.lazy.compactMap({ elements[$0] }).first else { return nil }
            return KiCadPoint(Double(e.a.x + e.b.x) / 2, Double(e.a.y + e.b.y) / 2)
        }
        func footprint(_ ids: [UUID], _ fallback: String) -> String {
            ids.lazy.compactMap { design.footprints[$0.uuidString] }.first ?? fallback
        }
        func add(reference: String, value: String, footprint: String, description: String, ids: [UUID],
                 nets: [(pad: String, net: String?, function: String, type: String)], parts: [UUID], fields: [(String, String)] = []) {
            var component = PCBNetlist.Component(reference: reference, value: value, footprint: footprint,
                                                 ids: ids.map { $0.uuidString.lowercased() }, pins: [:])
            component.fields = [("Datasheet", ""), ("Description", description)] + fields
            if let number = parts.lazy.compactMap({ design.partNumbers[$0.uuidString] }).first(where: { !$0.isEmpty }) {
                component.fields.append(("LCSC", number))
            }
            for (field, values) in [("MPN", design.manufacturerPartNumbers), ("Manufacturer", design.manufacturers)] {
                if let v = parts.lazy.compactMap({ values[$0.uuidString] }).first(where: { !$0.isEmpty }) {
                    component.fields.removeAll { $0.0 == field }
                    component.fields.append((field, v))
                }
            }
            component.placementHint = hint(parts)
            component.excludeFromBoard = parts.contains { design.offBoard.contains($0.uuidString) }
            component.doNotPopulate = parts.contains { design.doNotPopulate.contains($0.uuidString) }
            var draft = Draft(component: component, nets: [:], types: [:], pads: nets.map(\.pad), parts: parts)
            for pin in nets {
                if let net = pin.net, !net.isEmpty { draft.nets[pin.pad] = net }
                draft.types[pin.pad] = (pin.function, pin.type)
            }
            drafts.append(draft)
        }

        // chips: the package's pins, its units recorded for the next update
        var units: [String: PCBDesign.Unit] = [:]
        for pack in plan.packs {
            let netOfPin = plan.pins(pack)
            let ids = pack.units.map { id($0.part) }
            let supplies = Set(pack.package.supplies.map(\.pin))
            let outputs = Set(pack.package.units.compactMap { $0["out"] })
            let pins = (1...pack.package.pins).map { pin -> (pad: String, net: String?, function: String, type: String) in
                let type = supplies.contains(pin) ? "power_in" : outputs.contains(pin) ? "output" : netOfPin[pin] == nil ? "passive" : "input"
                return ("\(pin)", netOfPin[pin]?.net, netOfPin[pin]?.label ?? pack.package.labels[pin] ?? "", type)
            }
            let roles = pack.units.count > 1
                ? ": " + pack.units.map { "\(Character(UnicodeScalar(UInt8(65 + $0.unit)))) \($0.part.name)" }.joined(separator: ", ") : ""
            add(reference: pack.name, value: pack.package.title, footprint: footprint(ids, chip(pack.package.pins, style)),
                description: pack.package.title + roles, ids: ids, nets: pins, parts: ids)
            drafts[drafts.count - 1].component.units = pack.package.units.count > 1
                ? pack.package.units.enumerated().map { u, pins in
                    PCBNetlist.Unit(name: String(Character(UnicodeScalar(UInt8(65 + u)))), pins: pins.values.sorted().map(String.init))
                } : []
            for (part, unit) in pack.units { units[id(part).uuidString] = PCBDesign.Unit(package: pack.name, unit: unit) }
        }
        // transistors, pots, vactrols: pads in the order of their legs on their footprints
        for part in plan.inline {
            let partID = id(part)
            let (order, kind, title, _) = Breadboard.inline(part, facing: "")
            var fp: String
            var legs = order
            switch kind {
            case .transistor:
                fp = footprint([partID], style == .surfaceMount ? sot23 : to92)
                if fp.contains("SOT-23") || fp.contains("SOT-323") {
                    // JEDEC's small-outline order: B E C, G S D, D S G
                    switch part.kind {
                    case .npn, .pnp: legs = ["base", "emitter", "collector"]
                    case .nmos, .pmos: legs = ["gate", "source", "drain"]
                    default: legs = ["drain", "source", "gate"]
                    }
                }
            case .pot: fp = footprint([partID], pot)
            default: fp = footprint([partID], "")
            }
            if let pinout = design.pinouts[partID.uuidString], !pinout.isEmpty {
                let letter: [Character: String] = ["E": "emitter", "B": "base", "C": "collector", "D": "drain", "S": "source", "G": "gate"]
                let mapped = pinout.uppercased().compactMap { letter[$0] }
                if mapped.count == legs.count { legs = mapped }
            }
            // the part number alone ("2N3904", not the breadboard's "2N3904 (or any small NPN)"), as a board's value is
            var value = title.components(separatedBy: " (").first ?? title
            if part.kind == .potentiometer {
                value = compact(part.params["resistance"] ?? 10_000) + ((part.params["taper"] ?? 0) >= 0.5 ? " A" : " B")
            }
            let pins = legs.enumerated().map { (pad: "\($0.offset + 1)", net: part.connections[$0.element], function: $0.element, type: "passive") }
            add(reference: part.name, value: value, footprint: fp, description: part.kind.displayName, ids: [partID], nets: pins, parts: [partID])
        }
        // two-lead parts
        var polarity: [String: String] = [:]
        var ratings: [String: Double] = [:]
        var notes = plan.supplyNotes
        /// Nets joined inside a part (its jumper pin groups)
        var joined: [(String, String)] = []
        for part in plan.twoLead {
            let partID = id(part)
            let terminals = part.kind.terminalNames
            let (kind, title, _) = Breadboard.describe(part, plan.voltages)
            let net = { (terminal: String) in part.connections[terminal] }
            var pins: [(pad: String, net: String?, function: String, type: String)] = [("1", net(terminals[0]), terminals[0], "passive"),
                                                                                    ("2", net(terminals[1]), terminals[1], "passive")]
            var fp = ""
            var value = title
            var fields: [(String, String)] = []
            switch kind {
            case .resistor:
                fp = style == .surfaceMount ? resistorSMD : resistorTHT
                value = compact(part.params["resistance"] ?? 0)
            case .ceramic:
                fp = style == .surfaceMount ? ceramicSMD : ceramicTHT
                value = compact(part.params["capacitance"] ?? 0)
            case .electrolytic:
                let farads = part.params["capacitance"] ?? 0
                fp = electrolytic(farads, style)
                value = compact(farads)
                if let text = title.split(separator: " ").dropFirst(2).first, let needed = Double(text) {
                    // the rating the board has, while it is enough
                    let own = (part.params["ratedVoltage"] ?? 0) > 0
                    let rating = own ? needed : max(needed, design.ratings[partID.uuidString] ?? 0)
                    ratings[partID.uuidString] = rating
                    fields.append(("Voltage", SI.trimmed(rating, digits: 3) + "V"))
                }
                // + (pad 1) on the higher voltage, as the board first had it
                let (a, b) = (net(terminals[0]).flatMap { plan.voltages[$0] } ?? 0, net(terminals[1]).flatMap { plan.voltages[$0] } ?? 0)
                let higher = b > a ? terminals[1] : terminals[0]
                let key = partID.uuidString
                let plus = design.polarity[key].flatMap { terminals.contains($0) ? $0 : nil } ?? higher
                let minus = plus == terminals[0] ? terminals[1] : terminals[0]
                polarity[key] = plus
                if plus != higher && abs(a - b) > 0.5 && !plan.voltages.isEmpty {
                    notes.append("\(part.name)'s + lead is where its board first had it, but the circuit now rests \(SI.format(abs(a - b), unit: "V")) "
                                 + "higher at its other lead: turn it round (the inspector's Board section) if it should be")
                }
                pins = [("1", net(plus), "+", "passive"), ("2", net(minus), "-", "passive")]
            case .inductor:
                // an audio choke is too big for a small axial part: left for KiCad's footprint assignment
                if (part.params["inductance"] ?? 0) <= 1e-3 { fp = style == .surfaceMount ? inductorSMD : inductorTHT }
                value = compact(part.params["inductance"] ?? 0)
            case .diode, .zener, .led:
                // KiCad's diodes and LEDs: pad 1 the cathode, pad 2 the anode
                let rectifier = title.hasPrefix("1N40") || title.hasPrefix("1N54") || title.hasPrefix("1N58") || title.hasPrefix("1N47")
                fp = part.kind == .led ? (style == .surfaceMount ? ledSMD : ledTHT)
                    : rectifier ? (style == .surfaceMount ? rectifierSMD : rectifierTHT) : (style == .surfaceMount ? signalDiodeSMD : signalDiodeTHT)
                pins = [("1", net("cathode"), "K", "passive"), ("2", net("anode"), "A", "passive")]
            case .toggle, .button:
                // on the panel, wired to the board
                fp = header(2)
            default:
                fp = ""
            }
            add(reference: part.name, value: value, footprint: footprint([partID], fp), description: part.kind.displayName,
                ids: [partID], nets: pins, parts: [partID], fields: fields)
        }
        // parts without a simulation model: each package (the parts that are its units) on its own footprint, its
        // pads on the nets of the pins of their numbers, as KiCad's netlist has them (NETLIST_EXPORTER_XML)
        var packages: [(key: String, units: [NetlistPart])] = []
        for part in plan.generic {
            guard let definition = part.part else { continue }
            let key = definition.reference(of: part.name) + "|" + definition.libraryID
            if let k = packages.firstIndex(where: { $0.key == key }) { packages[k].units.append(part) } else { packages.append((key, [part])) }
        }
        for package in packages {
            let units = package.units.sorted { ($0.part?.unit ?? 1) < ($1.part?.unit ?? 1) }
            guard let definition = units.first?.part, let firstName = units.first?.name else { continue }
            let reference = definition.reference(of: firstName)
            let ids = units.map(id)
            let pads = PartDefinition.pads(of: units, reference: reference, boardNet: boardNet)
            let pins = pads.pins
            notes += pads.notes
            joined += pads.joined
            var fields = definition.symbol.fields.filter { !$0.isMandatory && !$0.name.hasPrefix("ki_") }.map { ($0.name, $0.text) }
            fields.removeAll { $0.0 == "LCSC" && ids.contains { design.partNumbers[$0.uuidString]?.isEmpty == false } }
            add(reference: reference, value: definition.value.isEmpty ? definition.symbol.name : definition.value,
                footprint: footprint(ids, definition.footprint), description: definition.symbol.summary, ids: ids, nets: pins, parts: ids, fields: fields)
            drafts[drafts.count - 1].component.fields[0].value = definition.datasheet
            drafts[drafts.count - 1].defaultNets = pads.defaults
            drafts[drafts.count - 1].dangling = pads.dangling
            if definition.symbol.excludedFromBoard { drafts[drafts.count - 1].component.excludeFromBoard = true }
            drafts[drafts.count - 1].component.excludeFromBOM = definition.symbol.excludedFromBOM
            drafts[drafts.count - 1].component.excludeFromPositionFiles = definition.symbol.excludedFromPositionFiles
            if definition.unitCount > 1 {
                drafts[drafts.count - 1].component.units = (1...definition.unitCount).map { u in
                    PCBNetlist.Unit(name: KiCadSymbol.unitLetters(u),
                                    pins: definition.symbol.items.filter { $0.unit == u && $0.bodyStyle <= 1 }.compactMap(\.pin).flatMap(\.padNumbers))
                }
            }
        }
        // parts on another program's packages (an Eagle board's): each package whole on its footprint, every pad on
        // the net of the terminal or pin it belongs to, as that program's board has it
        var foreignPackages: [(reference: String, parts: [NetlistPart])] = []
        for part in plan.foreign {
            let reference = foreignReference(part)
            if let k = foreignPackages.firstIndex(where: { $0.reference == reference }) {
                foreignPackages[k].parts.append(part)
            } else {
                foreignPackages.append((reference, [part]))
            }
        }
        for package in foreignPackages {
            let parts = package.parts.sorted { (design.units[id($0).uuidString]?.unit ?? 0) < (design.units[id($1).uuidString]?.unit ?? 0) }
            let ids = parts.map(id)
            var pins: [(pad: String, net: String?, function: String, type: String)] = []
            func pin(_ pad: String, _ net: String?, _ function: String, _ type: String) {
                if let k = pins.firstIndex(where: { $0.pad == pad }) {
                    if pins[k].net == nil, net != nil { pins[k] = (pad, net, function, type) }
                } else {
                    pins.append((pad, net, function, type))
                }
            }
            for part in parts {
                if part.kind == .part {
                    let pads = PartDefinition.pads(of: [part], reference: package.reference, boardNet: boardNet)
                    for p in pads.pins { pin(p.pad, p.net, p.function, p.type) }
                    notes += pads.notes
                    joined += pads.joined
                } else {
                    for (terminal, numbers) in (design.pads[id(part).uuidString] ?? [:]).sorted(by: { $0.key < $1.key }) {
                        for pad in numbers { pin(pad, part.connections[terminal], terminal, "passive") }
                    }
                }
                if let unit = design.units[id(part).uuidString] { units[id(part).uuidString] = unit }
            }
            pins.sort { KiCadSymbol.strNumCmp($0.pad, $1.pad) < 0 }
            let modelled = parts.first { $0.kind != .part }
            add(reference: package.reference,
                value: modelled.map { foreignValue($0, given: design.values[id($0).uuidString]) } ?? parts[0].part?.value ?? package.reference,
                footprint: footprint(ids, ""), description: modelled?.kind.displayName ?? parts[0].part?.symbol.summary ?? "",
                ids: ids, nets: pins, parts: ids)
        }
        // off the board: supplies, then sources, speakers and modules, each on a pin header
        for supply in plan.wiredSupplies {
            let key = KiCadNetlist.uuid("supply " + supply.net)
            let source = plan.parts.first { $0.kind == .dcVoltage && $0.connections.values.contains(supply.net) }
            let reference = fresh("J", key: key.uuidString.lowercased())
            add(reference: reference, value: "Power \(SI.format(supply.volts, unit: "V"))", footprint: footprint(source.map { [id($0)] } ?? [], header(2)),
                description: "Supply \(supply.name): + and common", ids: [key],
                nets: [("1", supply.net, "+", "power_in"), ("2", "GND", "common", "power_in")], parts: source.map { [id($0)] } ?? [])
        }
        for part in plan.offBoardParts {
            let terminals = part.terminalNames.filter { part.connections[$0] != nil }
            guard !terminals.isEmpty else { continue }
            let pins = terminals.enumerated().map { (pad: "\($0.offset + 1)", net: part.connections[$0.element], function: $0.element, type: "passive") }
            add(reference: part.name, value: Breadboard.offBoardTitle(part), footprint: footprint([id(part)], header(pins.count)),
                description: "Wired from off the board: " + terminals.joined(separator: ", "), ids: [id(part)], nets: pins, parts: [id(part)])
        }

        // nets the schematic leaves unnamed (N1, N2…, whose numbers move as it changes) named as KiCad names them,
        // after their first pad: Net-(R1-Pad2)
        let named = Set(circuit.elements.filter { $0.kind == .netLabel }.map { $0.name.trimmingCharacters(in: .whitespaces) })
            .union(circuit.netNames.values)
        func isUnnamed(_ net: String) -> Bool {
            net.count > 1 && net.first == "N" && net.dropFirst().allSatisfy(\.isNumber) && !named.contains(net)
        }
        // (nets joined inside a part are one net: the one named, else the first)
        var alias: [String: String] = [:]
        func resolved(_ net: String) -> String {
            var (net, steps) = (net, 0)
            while let next = alias[net], steps < 64 { (net, steps) = (next, steps + 1) }
            return net
        }
        for (a, b) in joined {
            let (ra, rb) = (resolved(a), resolved(b))
            guard ra != rb else { continue }
            if isUnnamed(rb) && !isUnnamed(ra) { alias[rb] = ra } else { alias[ra] = rb }
        }
        if !alias.isEmpty {
            for k in drafts.indices { drafts[k].nets = drafts[k].nets.mapValues(resolved) }
        }
        var firstPad: [String: (ref: String, pad: String)] = [:]
        var padNames: [String: [String: (net: String, free: String)]] = [:]
        for draft in drafts where !draft.defaultNets.isEmpty { padNames[draft.component.reference] = draft.defaultNets }
        for draft in drafts where !draft.component.excludeFromBoard {
            for (pad, net) in draft.nets where isUnnamed(net) {
                let candidate = (ref: draft.component.reference, pad: pad)
                // a pin with a name of its own names the net before one known by its pad alone, as KiCad chooses
                if let current = firstPad[net], let prefers = PartDefinition.prefers(padNames[candidate.ref]?[candidate.pad]?.net,
                                                                                      to: padNames[current.ref]?[current.pad]?.net) {
                    if prefers { firstPad[net] = candidate }
                    continue
                }
                if let current = firstPad[net] {
                    let r = candidate.ref.localizedStandardCompare(current.ref)
                    if r == .orderedAscending || (r == .orderedSame && candidate.pad.localizedStandardCompare(current.pad) == .orderedAscending) {
                        firstPad[net] = candidate
                    }
                } else {
                    firstPad[net] = candidate
                }
            }
        }
        func boardName(_ net: String) -> String {
            isUnnamed(net) ? firstPad[net].map { padNames[$0.ref]?[$0.pad]?.net ?? "Net-(\($0.ref)-Pad\($0.pad))" } ?? net : boardNet(net)
        }
        var components: [PCBNetlist.Component] = []
        var parts: [String: [UUID]] = [:]
        for draft in drafts {
            var component = draft.component
            for pad in draft.pads {
                let (function, type) = draft.types[pad] ?? ("", "passive")
                if let net = draft.nets[pad] {
                    let name = boardName(net)
                    component.pins[pad] = PCBNetlist.Pin(net: name, function: function, type: type)
                } else if draft.dangling.contains(pad), let own = draft.defaultNets[pad]?.net {
                    component.pins[pad] = PCBNetlist.Pin(net: own, function: function, type: type)
                } else {
                    // a pin left free: on a net of its own, as KiCad's schematic puts it
                    // (a pin of the not-connected type is its own mark: KiCad's netlist adds none to its type)
                    component.pins[pad] = PCBNetlist.Pin(net: draft.defaultNets[pad]?.free ?? "unconnected-(\(component.reference)-Pad\(pad))",
                                                         function: function, type: type == "no_connect" ? type : type + "+no_connect")
                }
            }
            components.append(component)
            parts[component.reference] = draft.parts
        }

        design.units = units
        design.polarity = polarity
        design.ratings = ratings
        var references: [String: String] = [:]
        for c in components where c.reference.hasPrefix("J") || c.ids.count > 1 { references[c.ids.first ?? ""] = c.reference }
        design.references = references
        return Result(netlist: PCBNetlist(components: components), design: design, notes: notes,
                      unassigned: components.filter { $0.footprint.isEmpty && !$0.excludeFromBoard }.map(\.reference), parts: parts,
                      wireNets: plan.wireNets.mapValues { boardName(resolved($0)) })
    }
}
