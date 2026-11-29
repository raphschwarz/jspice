import XCTest
@testable import CircuitKit
import KiCadKit

/// A schematic of KiCad's own symbols (connectors, a dual op-amp in its units, QFNs with exposed pads and stacked
/// pins, a chip with a pin number given twice, one with pins not to be connected, a part of the user's own with a
/// hidden power pin) taken to a board and to a netlist, and both checked by KiCad itself
final class GenericPartKiCadTests: XCTestCase {
    static let script = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        .appendingPathComponent("../../tools/kicad-reference").standardized

    /// tools/kicad-reference/parts.py run with `args` by the Python KiCad's pcbnew module is for
    static func run(_ args: [String]) throws -> Data? {
        let process = Process()
        let system = "/usr/bin/python3"
        process.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: system) ? system : "/usr/bin/env")
        process.arguments = (process.executableURL?.path == system ? [] : ["python3"]) + [script.appendingPathComponent("parts.py").path] + args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    /// KiCad with its symbol libraries, or a skip (a failure where JSPICE_REQUIRE_KICAD is set)
    static func kicad() throws -> (KiCadInstallation, KiCadSymbolLibrary) {
        let required = ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil
        guard let installation = KiCadInstallation.find(), installation.problem == nil else {
            if required { XCTFail("KiCad is not installed") }
            throw XCTSkip("KiCad is not installed")
        }
        let symbols = KiCadSymbolLibrary(installation: installation)
        guard symbols.libraries["Connector"] != nil else {
            if required { XCTFail("KiCad's symbol libraries are not installed") }
            throw XCTSkip("KiCad's symbol libraries are not installed")
        }
        return (installation, symbols)
    }

    /// A folder for the test's files (JSPICE_PARTS_KEEP names one to keep them in, for looking at them in KiCad)
    func folder() throws -> URL {
        if let keep = ProcessInfo.processInfo.environment["JSPICE_PARTS_KEEP"] {
            let url = URL(fileURLWithPath: keep).appendingPathComponent(name.filter { $0.isLetter })
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-part-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The stock libraries in the project's own table, so KiCad checks each footprint against its library even where
    /// it has never been run
    static func footprints(_ installation: KiCadInstallation, in folder: URL) throws -> KiCadFootprintLibrary {
        if let stock = installation.footprints, let names = try? FileManager.default.contentsOfDirectory(atPath: stock.path) {
            let rows = names.filter { $0.hasSuffix(".pretty") }.sorted().map { name in
                SExpr("lib", SExpr("name", String(name.dropLast(7))), SExpr("type", "KiCad"),
                      SExpr("uri", stock.appendingPathComponent(name).path), SExpr("options", ""), SExpr("descr", ""))
            }
            try SExpr("fp_lib_table", [SExpr("version", 7)] + rows).formatted(.libraryTable)
                .write(to: folder.appendingPathComponent("fp-lib-table"), atomically: true, encoding: .utf8)
        }
        return KiCadFootprintLibrary(installation: installation, projectFolder: folder)
    }

    /// The parts, each with a footprint (its symbol's own, or the first its symbol's filters and its number of pads
    /// allow, as KiCad's footprint assignment offers them), wired by labels on some pins and wires between others,
    /// the rest left free. Pins of one number are on one net.
    static func circuit(_ symbols: KiCadSymbolLibrary, _ footprints: KiCadFootprintLibrary) throws -> Circuit {
        var circuit = Circuit()
        let ids = ["Connector:USB_C_Receptacle_USB2.0_16P", "Interface_USB:CP2102C-Axx-xQFN24", "Amplifier_Operational:LM358",
                   "Amplifier_Operational:LM358", "Amplifier_Operational:LM358", "74xx_IEEE:74LS49", "Interface:SLB9660xT",
                   "Interface_USB:CP2102N-Axx-xQFN24", "Connector:Conn_01x04_Pin"]
        var column = 0
        func place(_ definition: PartDefinition) throws {
            var definition = definition
            // (a symbol with neither a footprint nor filters: the package its datasheet gives)
            if definition.libraryID == "74xx_IEEE:74LS49" { definition.footprint = "Package_DIP:DIP-14_W7.62mm" }
            // (and of the receptacles the connector's filters allow, one that needs no cut in the board's edge)
            if definition.symbol.name.hasPrefix("USB_C_Receptacle") { definition.footprint = "Connector_USB:USB_C_Receptacle_HRO_TYPE-C-31-M-12" }
            if definition.footprint.isEmpty {
                let pads = Set(definition.symbol.allPins.flatMap(\.pin.padNumbers)).count
                definition.footprint = try XCTUnwrap(footprints.footprints(passing: definition.symbol.footprintFilters, pads: pads, limit: 1).first,
                                                     "no footprint of \(pads) pads passes \(definition.symbol.footprintFilters) for \(definition.libraryID)")
            }
            circuit.addPart(definition, at: GridPoint(column * 60, 0))
            column += 1
        }
        for id in ids {
            let (library, _) = try XCTUnwrap(KiCadFootprintLibrary.split(id))
            try place(PartDefinition(library: library, symbol: try symbols.symbol(id)))
        }
        var own = GenericPartTests.sensor()
        own.footprint = "Package_DIP:DIP-14_W7.62mm"
        try place(own)
        // labels: grounds and supplies by the pins' names, every third other pin on one of five signals; pins of a
        // number met before on that number's net
        var signal = 0
        for element in circuit.elements where element.kind == .part {
            guard let part = element.part else { continue }
            var netOfNumber: [String: String] = [:]
            for (k, terminal) in part.terminals.enumerated() {
                let names = Set(terminal.pins.map { $0.shownName.uppercased() })
                var net: String?
                if !names.isDisjoint(with: ["GND", "VSS", "V-", "SHIELD"]) {
                    net = "GND"
                } else if !names.isDisjoint(with: ["VBUS", "VDD", "VCC", "V+", "VIO", "VREGIN"]) {
                    net = "+5V"
                } else if k % 3 == 0 {
                    net = "S\(signal % 5)"
                    signal += 1
                }
                for number in terminal.pins.flatMap(\.padNumbers) {
                    if let known = netOfNumber[number] { net = known } else if let net { netOfNumber[number] = net }
                }
                guard let net else { continue }
                let point = element.posts[k]
                if net == "GND" {
                    circuit.add(Element(kind: .ground, a: point, b: point + GridPoint(0, 1)))
                } else {
                    circuit.add(Element(kind: .netLabel, name: net, a: point, b: point + GridPoint(1, 0)))
                }
            }
        }
        // wires: the first op-amp as a follower, and a free pin of each of two parts to one of the next
        func free(_ name: String, _ skip: Int = 0) throws -> GridPoint {
            let element = try XCTUnwrap(circuit.elements.first { $0.name == name }, name)
            let taken = Set(circuit.elements.filter { $0.kind != .part }.flatMap { [$0.a, $0.b] })
            return try XCTUnwrap(element.posts.filter { !taken.contains($0) }.dropFirst(skip).first, name)
        }
        let follower = try XCTUnwrap(circuit.elements.first { $0.name == "U2A" })
        let out = try XCTUnwrap(follower.part?.terminals.firstIndex { $0.pins.contains { $0.type == .output } })
        let minus = try XCTUnwrap(follower.part?.terminals.firstIndex { $0.pins.contains { $0.shownName == "-" } })
        circuit.elements.removeAll { $0.kind != .part && ($0.a == follower.posts[out] || $0.a == follower.posts[minus]) }
        circuit.add(Element(kind: .wire, a: follower.posts[out], b: follower.posts[minus]))
        circuit.add(Element(kind: .wire, a: try free("U1"), b: try free("U4")))
        circuit.add(Element(kind: .wire, a: try free("J2"), b: try free("U5", 1)))
        return circuit
    }

    /// The board made from the schematic, read by KiCad's pcbnew: every part there with its reference, value and
    /// footprint, every pad on the net of the pin of its number; and KiCad's design rules check finds nothing wrong
    /// with it but the connections not yet routed
    func testKiCadFindsEachPadOnItsPinsNet() throws {
        let (installation, symbols) = try Self.kicad()
        let folder = try folder()
        let footprints = try Self.footprints(installation, in: folder)
        let circuit = try Self.circuit(symbols, footprints)
        XCTAssertEqual(circuit.elements.filter { $0.kind == .part }.map(\.name),
                       ["J1", "U1", "U2A", "U2B", "U2C", "U3", "U4", "U5", "J2", "U6"])
        let (board, made) = PCBSync.newBoard(circuit, title: "Parts", library: footprints)
        XCTAssertEqual(made.report.errors, [])
        XCTAssertEqual(made.unassigned, [])
        let file = folder.appendingPathComponent("parts.kicad_pcb")
        try board.write(to: file)
        try KiCadProject.projectFile(name: "parts").write(to: folder.appendingPathComponent("parts.kicad_pro"), atomically: true, encoding: .utf8)

        guard let data = try Self.run(["pads", file.path]) else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("KiCad's pcbnew Python module did not read the board") }
            throw XCTSkip("KiCad's pcbnew Python module is not there")
        }
        struct Read: Decodable {
            struct Footprint: Decodable { var value: String; var footprint: String; var path: String; var pads: [String: String] }
            var footprints: [String: Footprint]
        }
        let read = try JSONDecoder().decode(Read.self, from: data)
        let components = made.netlist.components.filter { !$0.excludeFromBoard }
        XCTAssertEqual(Set(read.footprints.keys), Set(components.map(\.reference)))
        var (pads, connected, free, padsWithoutPins) = (0, 0, 0, 0)
        for component in components {
            let footprint = try XCTUnwrap(read.footprints[component.reference], component.reference)
            XCTAssertEqual(footprint.value, component.value, component.reference)
            XCTAssertEqual(footprint.footprint, component.footprint, component.reference)
            XCTAssertEqual(footprint.path, component.path, component.reference)
            for (pad, pin) in component.pins {
                XCTAssertEqual(footprint.pads[pad], pin.net, "\(component.reference) pad \(pad)")
                pads += 1
                if pin.net.hasPrefix("unconnected-") { free += 1 } else { connected += 1 }
            }
            // a pad no pin has the number of is on no net
            for (pad, net) in footprint.pads where component.pins[pad] == nil && !pad.isEmpty {
                XCTAssertEqual(net, "", "\(component.reference) pad \(pad)")
                padsWithoutPins += 1
            }
        }
        // the units of a package are one footprint, the exposed pad and the stacked pins' pads have their nets
        let amp = try XCTUnwrap(components.first { $0.reference == "U2" })
        XCTAssertEqual(amp.ids.count, 3)
        XCTAssertEqual(Set(amp.pins.keys), Set((1...8).map(String.init)))
        let qfn = try XCTUnwrap(components.first { $0.reference == "U1" })
        XCTAssertEqual(qfn.pins["25"]?.net, "GND", "the exposed pad")
        XCTAssertGreaterThan(pads, 100)

        let drc = try KiCadFabrication(installation: installation).drc(file)
        let types = Dictionary(grouping: drc.violations, by: \.type).mapValues(\.count)
        print("generic parts board: \(components.count) footprints, \(pads) pads on their pins' nets as KiCad's pcbnew reads them (\(connected) connected, "
            + "\(free) left free), \(padsWithoutPins) pads without a pin on no net; kicad-cli drc: \(drc.violations.count) violations \(types), "
            + "\(drc.unconnected.count) unrouted connections")
        XCTAssertEqual(drc.violations.map { "\($0.type): \($0.description)" }, [])
        XCTAssertGreaterThan(drc.unconnected.count, 0, "nothing is routed yet")
    }

    /// The same schematic written as a KiCad schematic (the symbols embedded as KiCad embeds them, a label or a wire
    /// where JSpice has one, KiCad's no-connect flag on each pin JSpice leaves free) and its netlist exported by
    /// KiCad itself: the same parts with their values and footprints, the same pads on the same nets under the same
    /// names where the schematic names them, the same pins' functions and types
    func testKiCadsOwnNetlistOfTheSchematicIsOurs() throws {
        let (installation, symbols) = try Self.kicad()
        let folder = try folder()
        let footprints = try Self.footprints(installation, in: folder)
        let circuit = try Self.circuit(symbols, footprints)
        let ours = PCBNetlistBuilder.netlist(circuit).netlist
        let schematic = folder.appendingPathComponent("parts.kicad_sch")
        try Self.kicadSchematic(circuit).write(to: schematic, atomically: true, encoding: .utf8)
        guard let data = try Self.run(["netlist", schematic.path]) else {
            XCTFail("kicad-cli did not export the schematic's netlist")
            return
        }
        struct Exported: Decodable {
            struct Component: Decodable { var value: String; var footprint: String }
            var components: [String: Component]
            var nets: [String: [[String]]]
        }
        let kicad = try JSONDecoder().decode(Exported.self, from: data)
        XCTAssertEqual(Set(kicad.components.keys), Set(ours.components.map(\.reference)))
        for component in ours.components {
            XCTAssertEqual(kicad.components[component.reference]?.value, component.value, component.reference)
            XCTAssertEqual(kicad.components[component.reference]?.footprint, component.footprint, component.reference)
        }
        // each pad's net, function and type in KiCad's netlist
        var theirs: [String: (net: String, function: String, type: String)] = [:]
        // (a pad of two pins left on two nets is in both in KiCad's netlist: the board's pad is on the first of them,
        // as the netlist lists its nets, by name)
        for (net, nodes) in kicad.nets.sorted(by: { KiCadSymbol.strNumCmp($0.key, $1.key) < 0 }) {
            for node in nodes where theirs[node[0] + "." + node[1]] == nil { theirs[node[0] + "." + node[1]] = (net, node[2], node[3]) }
        }
        var mine: [String: (net: String, function: String, type: String)] = [:]
        for component in ours.components {
            for (pad, pin) in component.pins { mine[component.reference + "." + pad] = (pin.net, pin.function, pin.type) }
        }
        XCTAssertEqual(Set(theirs.keys), Set(mine.keys), "the same pads in both")
        // and the netlist file JSpice exports for KiCad says the same, node for node
        let exported = try SExpr.parse(KiCadNetlist.export(circuit, title: "Parts", date: Date(timeIntervalSince1970: 0)).text)
        var written: [String: [String]] = [:]
        for net in exported["nets"]?.all("net") ?? [] {
            for node in net.all("node") {
                written[(node.value("ref") ?? "") + "." + (node.value("pin") ?? "")] =
                    [net.value("name") ?? "", node.value("pinfunction") ?? "", node.value("pintype") ?? ""]
            }
        }
        XCTAssertEqual(written, mine.mapValues { [$0.net, $0.function, $0.type] }, "the exported netlist's nodes")
        XCTAssertEqual(Set((exported["components"]?.all("comp") ?? []).compactMap { $0.value("ref") }), Set(kicad.components.keys))
        var (named, sameName, groups) = (0, 0, 0)
        for (pad, pin) in mine {
            guard let other = theirs[pad] else { continue }
            XCTAssertEqual(pin.function, other.function, "\(pad)'s function")
            XCTAssertEqual(pin.type, other.type, "\(pad)'s type")
        }
        // the same pads together on each net; and the same name, where a label, a ground, a hidden power pin or a
        // pin left free names the net (a net nothing names is named after one of its pins: KiCad's choice of which
        // is its own)
        let myNets = Dictionary(grouping: mine.keys, by: { mine[$0]!.net })
        let theirNets = Dictionary(grouping: theirs.keys, by: { theirs[$0]!.net })
        let (mySets, theirSets) = (Set(myNets.values.map { Set($0) }), Set(theirNets.values.map { Set($0) }))
        XCTAssertEqual(mySets.subtracting(theirSets).map { $0.sorted() }, theirSets.subtracting(mySets).map { $0.sorted() }, "the same pads joined (ours, KiCad's)")
        for (name, pads) in myNets {
            groups += 1
            let other = theirs[pads[0]]?.net ?? ""
            if name == other { sameName += 1 } else { print("generic parts netlist: \(name) is \(other) in KiCad's") }
            if !name.hasPrefix("Net-(") {
                named += 1
                XCTAssertEqual(name, other, "the net of \(pads.sorted().prefix(3))")
            }
        }
        print("generic parts netlist: \(ours.components.count) parts, \(mine.count) pads in \(groups) nets as in KiCad's own netlist of the schematic "
            + "(kicad-cli sch export netlist): the same pads joined, the same functions and types; \(named) nets named by the schematic or by a free pin, "
            + "all under KiCad's names; \(sameName) of \(groups) names the same in all")
    }

    // MARK: - The schematic as KiCad's

    static func uuid(_ text: String) -> String { KiCadNetlist.uuid(text).uuidString.lowercased() }

    /// The circuit's parts without models, with its labels, grounds and wires on their pins, as a KiCad schematic:
    /// each part where KiCad's own units put its pins, a global label at each labelled pin, a wire from pin to pin
    /// where JSpice has one, and a no-connect flag on every pin left free
    static func kicadSchematic(_ circuit: Circuit) throws -> String {
        let root = uuid("root")
        var out = "(kicad_sch (version 20260306) (generator \"eeschema\") (generator_version \"10.0\") (uuid \"\(root)\") (paper \"A0\")"
        // the symbols, each once, named Library:Name as a schematic names them
        var seen = Set<String>()
        out += "(lib_symbols"
        func libID(_ part: PartDefinition) -> String { part.library.isEmpty ? "JSpice:" + part.symbol.name : part.libraryID }
        for element in circuit.elements where element.kind == .part {
            guard let part = element.part, seen.insert(libID(part)).inserted else { continue }
            let text = part.symbol.compactText
            let head = "(symbol " + SExpr.quoted(part.symbol.name)
            XCTAssertTrue(text.hasPrefix(head))
            out += "(symbol " + SExpr.quoted(libID(part)) + text.dropFirst(head.count)
        }
        out += ")"
        // where each grid point with a pin on it is in KiCad's sheet
        var place: [GridPoint: (x: Double, y: Double)] = [:]
        var pins: [(point: GridPoint, visible: Bool)] = []
        for (k, element) in circuit.elements.filter({ $0.kind == .part }).enumerated() {
            guard let part = element.part else { continue }
            let origin = (x: 101.6 + Double(k) * 101.6, y: 406.4)
            for (t, terminal) in part.terminals.enumerated() {
                let pin = terminal.pins[0]
                place[element.posts[t]] = (origin.x + Double(pin.position.x) / 10000, origin.y + Double(pin.position.y) / 10000)
                pins.append((element.posts[t], true))
            }
            let reference = element.packageReference
            out += "(symbol (lib_id \(SExpr.quoted(libID(part)))) (at \(origin.x) \(origin.y) 0) (unit \(part.unit)) (exclude_from_sim no) (in_bom yes) (on_board yes) (dnp no)"
            out += " (uuid \"\(element.id.uuidString.lowercased())\")"
            for (name, value) in [("Reference", reference), ("Value", part.value), ("Footprint", part.footprint), ("Datasheet", part.datasheet),
                                  ("Description", part.symbol.summary)] {
                out += "(property \(SExpr.quoted(name)) \(SExpr.quoted(value)) (at \(origin.x) \(origin.y) 0) (effects (font (size 1.27 1.27))))"
            }
            out += "(instances (project \"parts\" (path \"/\(root)\" (reference \(SExpr.quoted(reference))) (unit \(part.unit))))))"
        }
        var used = Set<GridPoint>()
        for (k, element) in circuit.elements.enumerated() {
            switch element.kind {
            case .netLabel, .ground:
                guard let p = place[element.a] else { continue }
                used.insert(element.a)
                let name = element.kind == .ground ? "GND" : element.name
                out += "(global_label \(SExpr.quoted(name)) (shape input) (at \(p.x) \(p.y) 0) (effects (font (size 1.27 1.27))) (uuid \"\(uuid("label \(k)"))\"))"
            case .wire:
                guard let a = place[element.a], let b = place[element.b] else { continue }
                used.formUnion([element.a, element.b])
                out += "(wire (pts (xy \(a.x) \(a.y)) (xy \(b.x) \(b.y))) (stroke (width 0) (type default)) (uuid \"\(uuid("wire \(k)"))\"))"
            default:
                break
            }
        }
        for (k, pin) in pins.enumerated() where !used.contains(pin.point) {
            guard let p = place[pin.point] else { continue }
            out += "(no_connect (at \(p.x) \(p.y)) (uuid \"\(uuid("nc \(k)"))\"))"
        }
        out += "(sheet_instances (path \"/\" (page \"1\"))) (embedded_fonts no))"
        return SExpr.prettify(out, .compactTextProperties)
    }
}
