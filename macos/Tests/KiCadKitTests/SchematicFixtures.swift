import XCTest
@testable import KiCadKit

/// A random number generator with a seed, so that a schematic that shows a difference can be made again (SplitMix64)
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Random schematics of KiCad's stock symbols for checking the writer, the connectivity and the electrical rules
/// check against KiCad itself: parts on a grid in every orientation, their pins wired in groups, labels of every kind,
/// power symbols and flags, no-connect flags, junctions, sub-sheets, and (when asked) the mistakes the rules check is
/// there to find: pins left free, outputs wired together, power inputs nothing drives, labels on nothing, wires that
/// end nowhere, no-connect flags on wired pins, references given twice, units of a package left out.
struct RandomSchematic {
    static let palette = ["Device:R", "Device:R", "Device:C", "Device:C_Polarized", "Device:LED", "Device:D", "Device:L",
                          "Device:Q_NPN", "Device:R_Potentiometer", "Amplifier_Operational:LM358", "74xx:74HC00",
                          "74xx:74HC04", "Connector_Generic:Conn_01x04", "Regulator_Linear:L7805", "Timer:NE555P",
                          "Device:Q_NMOS", "Amplifier_Operational:TL072", "Switch:SW_Push", "74xx:74HC74",
                          "Connector:USB_C_Receptacle_USB2.0_16P", "Device:Crystal", "Comparator:LM393"]
    static let powers = ["power:GND", "power:+5V", "power:+3V3", "power:PWR_FLAG", "power:GND", "power:VCC"]

    var generator: SeededGenerator
    var library: KiCadSymbolLibrary
    var mistakes: Bool
    var symbols: [String: KiCadSymbol] = [:]
    var counters: [String: Int] = [:]
    var seed: UInt64

    init(seed: UInt64, library: KiCadSymbolLibrary, mistakes: Bool) {
        (self.seed, generator, self.library, self.mistakes) = (seed, SeededGenerator(seed: seed), library, mistakes)
    }

    mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &generator) < p }
    mutating func pick<T>(_ items: [T]) -> T { items[Int.random(in: 0..<items.count, using: &generator)] }

    mutating func uuid() -> String {
        let (a, b) = (generator.next(), generator.next())
        let h = String(format: "%016llx%016llx", a, b)
        func part(_ from: Int, _ length: Int) -> String {
            String(h[h.index(h.startIndex, offsetBy: from)..<h.index(h.startIndex, offsetBy: from + length)])
        }
        return [part(0, 8), part(8, 4), part(12, 4), part(16, 4), part(20, 12)].joined(separator: "-")
    }

    mutating func symbol(_ id: String) -> KiCadSymbol? {
        if let known = symbols[id] { return known }
        guard let symbol = try? library.symbol(id) else { return nil }
        symbols[id] = symbol
        return symbol
    }

    mutating func reference(_ symbol: KiCadSymbol) -> String {
        let prefix = symbol.referencePrefix
        counters[prefix, default: 0] += 1
        return prefix + (prefix.hasPrefix("#") ? String(format: "%02d", counters[prefix]!) : String(counters[prefix]!))
    }

    /// A placed symbol with its fields where the library symbol has them and a pin for each of the library's
    mutating func place(_ id: String, _ lib: KiCadSymbol, at position: KiCadSymbolPoint, unit: Int, reference: String, root: String,
                        transform: KiCadSchematic.Transform) -> KiCadSchematic.Symbol {
        var symbol = KiCadSchematic.Symbol(libID: id, uuid: uuid())
        (symbol.position, symbol.unit, symbol.transform) = (position, unit, transform)
        for name in KiCadSymbol.mandatoryFields {
            var field = lib.field(name) ?? KiCadSymbol.Field(name: name, text: "", visible: false)
            field.position = KiCadSymbolPoint(position.x + field.position.x, position.y + field.position.y)
            if name == "Reference" { field.text = reference }
            symbol.fields.append(field)
        }
        for item in lib.sortedItems() where item.bodyStyle <= 1 {
            if let pin = item.pin { symbol.pins.append(.init(number: pin.number, uuid: uuid())) }
        }
        symbol.instances = [.init(path: root, reference: reference, unit: unit)]
        return symbol
    }

    /// One sheet's worth of parts, wires and labels. `path` is the sheet path its symbols' instances are on.
    mutating func sheet(uuid sheetID: String, path: String, parts: Int, ports: [String] = []) -> KiCadSchematic {
        var sheet = KiCadSchematic(uuid: sheetID)
        sheet.paper = "A2"
        let step = 25400
        var pins: [(point: KiCadSymbolPoint, type: KiCadSymbol.PinType, power: Bool)] = []
        var placed: [(id: String, reference: String, units: Int, footprint: String)] = []
        var cell = 0
        func origin(_ cell: Int) -> KiCadSymbolPoint { KiCadSymbolPoint((8 + (cell % 12) * 16) * step, (8 + (cell / 12) * 16) * step) }
        for _ in 0..<parts {
            let id = chance(0.22) ? pick(RandomSchematic.powers) : pick(RandomSchematic.palette)
            guard let lib = symbol(id) else { continue }
            if !sheet.libSymbols.contains(where: { $0.name == id }) { sheet.libSymbols.append(.init(name: id, symbol: lib)) }
            var reference = reference(lib)
            if mistakes && chance(0.04), let other = placed.last(where: { $0.id == id }) { reference = other.reference }
            if mistakes && chance(0.02) { reference = lib.referencePrefix + "?" }
            // every unit of a package, or (a mistake) some of them
            var units = Array(1...max(lib.unitCount, 1))
            if mistakes && units.count > 1 && chance(0.4) { units = units.filter { _ in chance(0.6) } }
            placed.append((id, reference, lib.unitCount, lib.footprint))
            for unit in units {
                let transform = KiCadSchematic.Transform(angle: pick([0, 0, 90, 180, 270]), mirrorX: chance(0.15), mirrorY: chance(0.1))
                var symbol = place(id, lib, at: origin(cell), unit: unit, reference: reference, root: path, transform: transform)
                if mistakes && unit > 1 && chance(0.1) { symbol.fields[2].text = "Package_DIP:DIP-8_W7.62mm" }
                if chance(0.05) { symbol.excludedFromBoard = true }
                if chance(0.05) { symbol.doNotPopulate = true }
                cell += 1
                for pin in lib.items(unit: unit, bodyStyle: 1).compactMap(\.pin) {
                    pins.append((symbol.place(pin.position), pin.type, lib.isPower))
                }
                sheet.symbols.append(symbol)
            }
        }
        guard !pins.isEmpty else { return sheet }
        // wires: groups of pins joined, each to the group's first by a wire with one corner; three wire ends at a
        // point get a junction (now and then left out); a pin now and then left free, with or without a flag
        var free = Array(pins.indices)
        free.shuffle(using: &generator)
        var ends: [KiCadSymbolPoint: Int] = [:]
        func wire(_ a: KiCadSymbolPoint, _ b: KiCadSymbolPoint, _ sheet: inout KiCadSchematic, _ id: String) {
            guard a != b else { return }
            sheet.wires.append(.init(start: a, end: b, uuid: id))
            ends[a, default: 0] += 1
            ends[b, default: 0] += 1
        }
        var names = ["SIG", "CLK", "OUT", "IN", "Vref", "sig", "A0", "D+", "~{RESET}", "net/1"]
        while free.count > 1 {
            let size = min(free.count, pick([1, 2, 2, 2, 3, 3, 4]))
            let group = Array(free.prefix(size))
            free.removeFirst(size)
            let first = pins[group[0]].point
            if size == 1 {
                // a pin alone: free (a mistake unless flagged), flagged, on a label, or on a wire that ends nowhere
                switch Int.random(in: 0..<(mistakes ? 6 : 3), using: &generator) {
                case 0: sheet.noConnects.append(.init(position: first, uuid: uuid()))
                case 1:
                    var label = KiCadSchematic.Label(kind: chance(0.5) ? .global : .local, text: pick(names), position: first, uuid: uuid())
                    label.spin = pick([.left, .right, .up, .bottom])
                    sheet.labels.append(label)
                case 2:
                    let end = KiCadSymbolPoint(first.x + step * pick([-2, 2]), first.y)
                    wire(first, end, &sheet, uuid())
                    sheet.labels.append(.init(kind: chance(0.3) ? .global : .local, text: pick(names), position: end, uuid: uuid()))
                case 3:
                    wire(first, KiCadSymbolPoint(first.x, first.y + step * pick([-3, 3])), &sheet, uuid())
                default: break
                }
                continue
            }
            for k in group.dropFirst() {
                let p = pins[k].point
                if p.x == first.x || p.y == first.y || chance(0.1) {
                    wire(p, first, &sheet, uuid())
                } else {
                    let corner = chance(0.5) ? KiCadSymbolPoint(p.x, first.y) : KiCadSymbolPoint(first.x, p.y)
                    wire(p, corner, &sheet, uuid())
                    wire(corner, first, &sheet, uuid())
                }
            }
            if chance(0.25) {
                var label = KiCadSchematic.Label(kind: chance(0.4) ? .global : .local, text: pick(names), position: first, uuid: uuid())
                label.spin = pick([.left, .right, .up, .bottom])
                sheet.labels.append(label)
            }
            if mistakes && chance(0.08) { sheet.noConnects.append(.init(position: pins[group[1]].point, uuid: uuid())) }
            if chance(0.1), let wire = sheet.wires.last {
                // a label in the middle of a wire
                let middle = KiCadSymbolPoint((wire.start.x + wire.end.x) / 2 / 12700 * 12700, (wire.start.y + wire.end.y) / 2 / 12700 * 12700)
                if (middle.x == wire.start.x || middle.y == wire.start.y) && (middle.x == wire.end.x || middle.y == wire.end.y) {
                    sheet.labels.append(.init(kind: .local, text: pick(names), position: middle, uuid: uuid()))
                }
            }
        }
        for (point, count) in ends.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) where count >= 3 {
            if !mistakes || chance(0.9) { sheet.junctions.append(.init(position: point, uuid: uuid())) }
        }
        // hierarchical labels for the sheet's ports, on pins or (a mistake) on nothing
        for port in ports {
            let anchor = mistakes && chance(0.15) ? KiCadSymbolPoint(step * 210, step * (10 + sheet.labels.count)) : pins[Int.random(in: 0..<pins.count, using: &generator)].point
            var label = KiCadSchematic.Label(kind: .hierarchical, text: port, position: anchor, uuid: uuid())
            label.shape = pick([.input, .output, .bidirectional, .passive])
            sheet.labels.append(label)
        }
        if mistakes {
            // what lies about: a label, a flag and a wire on nothing, a junction on a wire's middle
            if chance(0.3) { sheet.labels.append(.init(kind: pick([.local, .global]), text: pick(names), position: KiCadSymbolPoint(step * 214, step * 4), uuid: uuid())) }
            if chance(0.2) { sheet.noConnects.append(.init(position: KiCadSymbolPoint(step * 218, step * 4), uuid: uuid())) }
            if chance(0.2) { wire(KiCadSymbolPoint(step * 222, step * 4), KiCadSymbolPoint(step * 226, step * 4), &sheet, uuid()) }
            if chance(0.2), let w = sheet.wires.first, w.start.y == w.end.y, abs(w.start.x - w.end.x) >= 2 * step {
                let middle = KiCadSymbolPoint(min(w.start.x, w.end.x) + step, w.start.y)
                sheet.junctions.append(.init(position: middle, uuid: uuid()))
                wire(middle, KiCadSymbolPoint(middle.x, middle.y + step), &sheet, uuid())
            }
        }
        names.removeAll()
        return sheet
    }

    /// A project: a root sheet, and now and then sheets under it (one of them shown twice), their pins wired or not
    mutating func project(name: String, hierarchy: Bool) -> KiCadSchematicProject {
        let rootID = uuid()
        var root = sheet(uuid: rootID, path: "/" + rootID, parts: Int.random(in: 4...14, using: &generator))
        var project = KiCadSchematicProject(name: name, root: root)
        guard hierarchy else { return project }
        let step = 25400
        var page = 2
        let files = chance(0.5) ? ["sub1.kicad_sch", "sub2.kicad_sch"] : ["sub1.kicad_sch"]
        var shown: [(file: String, sheetID: String)] = []
        for file in files { shown.append((file, uuid())) }
        if chance(0.5) { shown.append((files[0], uuid())) }
        for file in files {
            let ports = ["IN", "OUT", "EN"].filter { _ in chance(0.8) }
            let paths = shown.filter { $0.file == file }.map { "/" + rootID + "/" + $0.sheetID }
            var sub = sheet(uuid: uuid(), path: paths[0], parts: Int.random(in: 3...8, using: &generator), ports: ports)
            sub.rootPage = nil
            // each symbol's reference on each path the sheet is shown by
            for k in sub.symbols.indices {
                let first = sub.symbols[k].instances[0]
                for (n, path) in paths.enumerated().dropFirst() {
                    let lib = sub.libSymbol(of: sub.symbols[k])
                    let again = sub.symbols[..<k].first { $0.instances[0].reference == first.reference }?.instances[n].reference
                    sub.symbols[k].instances.append(.init(path: path, reference: again ?? lib.map { reference($0) } ?? first.reference, unit: first.unit))
                }
            }
            project.sheets[file] = sub
            for (n, entry) in shown.enumerated() where entry.file == file {
                var box = KiCadSchematic.Sheet(position: KiCadSymbolPoint(step * (234 + n * 14), step * 20), size: KiCadSymbolPoint(step * 8, step * 6),
                                               uuid: entry.sheetID, name: mistakes && chance(0.1) ? "Sub" : "Sub\(n + 1)", file: file)
                var pinPorts = ports
                if mistakes && chance(0.2) { pinPorts.append("EXTRA") }
                if mistakes && chance(0.2) && !pinPorts.isEmpty { pinPorts.removeFirst() }
                for (k, port) in pinPorts.enumerated() {
                    var pin = KiCadSchematic.SheetPin(name: port, position: KiCadSymbolPoint(box.position.x, box.position.y + step * (1 + k)), side: .left, uuid: uuid())
                    pin.shape = pick([.input, .output, .bidirectional, .passive])
                    box.pins.append(pin)
                    // wired to one of the root's wires' ends, to a label, or (a mistake) to nothing
                    let end = KiCadSymbolPoint(pin.position.x - step * 2, pin.position.y)
                    switch Int.random(in: 0..<(mistakes ? 4 : 3), using: &generator) {
                    case 0:
                        root.wires.append(.init(start: pin.position, end: end, uuid: uuid()))
                        root.labels.append(.init(kind: .local, text: "H\(k)", position: end, uuid: uuid()))
                    case 1:
                        if let target = root.wires.randomElement(using: &generator) {
                            root.wires.append(.init(start: pin.position, end: target.start, uuid: uuid()))
                        }
                    case 2:
                        root.labels.append(.init(kind: .global, text: "G\(k)", position: pin.position, uuid: uuid()))
                    default: break
                    }
                }
                box.instances = [.init(path: "/" + rootID, page: "\(page)")]
                page += 1
                root.sheets.append(box)
            }
        }
        project.root = root
        return project
    }

    /// The symbol libraries of the installed KiCad, or a skip (a failure where KiCad is required)
    static func stockLibrary() throws -> (KiCadInstallation, KiCadSymbolLibrary) {
        let installation = try KiCadIntegrationTests.kicad()
        guard installation.symbols() != nil else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("KiCad's symbol libraries are not installed") }
            throw XCTSkip("KiCad's symbol libraries are not installed")
        }
        return (installation, KiCadSymbolLibrary(installation: installation))
    }
}
