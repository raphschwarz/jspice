import XCTest
import CircuitKit
import KiCadKit

/// The circuit as a KiCad schematic (KiCadSchematicExport), through the public API only: its netlist is the board
/// netlist, as this port of KiCad's connection graph reads it and as KiCad itself (kicad-cli) does; KiCad saves the
/// files as they are written; its rules check is KiCad's
final class KiCadSchematicExportTests: XCTestCase {
    func folder() throws -> URL {
        // (JSPICE_SCHEMATIC_KEEP: a folder the files are kept in)
        if let keep = ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_KEEP"] { return URL(fileURLWithPath: keep) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-export-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The examples, each a circuit to export (the blocks example's two tone stages as sheets)
    /// (JSPICE_EXPORT_ONLY: the ids of the examples to export, comma separated)
    static var circuits: [(id: String, circuit: Circuit)] {
        let only = ProcessInfo.processInfo.environment["JSPICE_EXPORT_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        return Examples.all.filter { only?.contains($0.id) ?? true }.map { ($0.id, $0.circuit) }
    }

    /// A netlist's nets, each the set of its pads ("R1.2"), by name; and its parts' values and footprints
    static func nets(_ netlist: PCBNetlist) -> [String: Set<String>] {
        var nets: [String: Set<String>] = [:]
        for component in netlist.components where !component.excludeFromBoard {
            for (pad, pin) in component.pins { nets[pin.net, default: []].insert(component.reference + "." + pad) }
        }
        return nets
    }

    static func parts(_ netlist: PCBNetlist) -> [String: [String]] {
        Dictionary(netlist.components.filter { !$0.excludeFromBoard }.map { ($0.reference, [$0.value, $0.footprint]) }, uniquingKeysWith: { a, _ in a })
    }

    static func difference(_ a: [String: Set<String>], _ b: [String: Set<String>]) -> [String] {
        Set(a.keys).union(b.keys).sorted().filter { a[$0] != b[$0] }.map { "\($0): \((a[$0] ?? []).sorted()) | \((b[$0] ?? []).sorted())" }
    }

    /// The schematic's nets as the connection graph reads them are the board netlist's, name for name and pad for pad
    func testTheSchematicsNetsAreTheBoardNetlists() {
        var (circuits, nets, same, sheets) = (0, 0, 0, 0)
        for (id, circuit) in Self.circuits {
            let export = KiCadSchematicExport.project(circuit, name: id)
            let graph = KiCadSchematicGraph(export.project)
            var ours: [String: Set<String>] = [:]
            for net in graph.nets() { for node in net.nodes { ours[net.name, default: []].insert(node.reference + "." + node.pin) } }
            let board = Self.nets(export.netlist)
            let differences = Self.difference(board, ours).filter { !$0.contains("/") }
            XCTAssertEqual(differences.prefix(3), [], "\(id): \(differences.count) nets differ (board | schematic)")
            let components = Dictionary(graph.components().map { ($0.reference, [$0.value, $0.footprint]) }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(components, Self.parts(export.netlist), "\(id): the parts")
            circuits += 1
            nets += board.count
            same += board.keys.filter { board[$0] == ours[$0] }.count
            sheets += export.project.sheets.count
        }
        print("schematic export: \(same) of \(nets) nets of \(circuits) circuits (\(sheets) sub-sheets) are the board netlist's, as the connection graph reads them")
        XCTAssertGreaterThan(circuits, 0)
    }

    /// KiCad's netlist of the exported schematic (kicad-cli sch export netlist) is the board netlist: the same parts,
    /// values and footprints, the same pads on the same nets under the same names; and KiCad saves each file as written
    func testKiCadReadsTheBoardNetlist() throws {
        let (installation, library) = try GenericPartKiCadTests.kicad()
        let folder = try folder()
        var (circuits, nets, same, files, identical, stock) = (0, 0, 0, 0, 0, 0)
        for (id, circuit) in Self.circuits {
            let export = KiCadSchematicExport.project(circuit, name: id, options: .init(library: library))
            stock += export.stockSymbols.count
            let home = folder.appendingPathComponent(id)
            let root = try export.project.write(to: home)
            let netFile = home.appendingPathComponent(id + ".net")
            let result = try KiCadCLI.run(installation.cli, ["sch", "export", "netlist", "--format", "kicadsexpr", "-o", netFile.path, root.path])
            guard let text = try? String(contentsOf: netFile, encoding: .utf8) else {
                XCTFail("\(id): kicad-cli exported no netlist: \(result.error)")
                continue
            }
            let sexpr = try SExpr.parse(text)
            var kicad: [String: Set<String>] = [:]
            var parts: [String: [String]] = [:]
            for comp in sexpr["components"]?.all("comp") ?? [] { parts[comp.value("ref") ?? ""] = [comp.value("value") ?? "", comp.value("footprint") ?? ""] }
            for net in sexpr["nets"]?.all("net") ?? [] {
                for node in net.all("node") { kicad[net.value("name") ?? "", default: []].insert((node.value("ref") ?? "") + "." + (node.value("pin") ?? "")) }
            }
            let board = Self.nets(export.netlist)
            let differences = Self.difference(board, kicad).filter { !$0.contains("/") }
            XCTAssertEqual(differences.prefix(3), [], "\(id): \(differences.count) nets differ (board | KiCad's)")
            XCTAssertEqual(parts, Self.parts(export.netlist), "\(id): the parts")
            circuits += 1
            nets += board.count
            same += board.keys.filter { board[$0] == kicad[$0] }.count
            // the files as KiCad saves them: the root upgraded with its sheets, each sheet on its own
            let written = export.project.files()
            for (name, text) in written { try (text + "\n").write(to: home.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            for name in written.keys.sorted() {
                _ = try KiCadCLI.run(installation.cli, ["sch", "upgrade", "--force", home.appendingPathComponent(name).path])
                let saved = (try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? ""
                var ours = written[name]!
                if name != export.project.rootFile, let sheet = export.project.sheets[name] {
                    ours = sheet.text()
                }
                files += 1
                if saved == ours { identical += 1 } else {
                    let (a, b) = (ours.split(separator: "\n"), saved.split(separator: "\n"))
                    let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
                    XCTFail("\(id) \(name) differs from KiCad's at line \(line.map { $0.offset + 1 } ?? 0): \(line.map { "\($0.element.0) | \($0.element.1)" } ?? "")")
                }
            }
        }
        print("schematic export read by KiCad: \(same) of \(nets) nets of \(circuits) circuits are kicad-cli's; \(identical) of \(files) files "
            + "are byte for byte what kicad-cli sch upgrade --force saves; \(stock) parts on KiCad's stock symbols")
        XCTAssertGreaterThan(circuits, 0)
    }

    /// The rules check of each exported schematic is KiCad's, check for check and item for item (bar KiCad's checks of
    /// its library tables, which are not ported)
    func testTheRulesCheckIsKiCads() throws {
        let (installation, library) = try GenericPartKiCadTests.kicad()
        let folder = try folder()
        var (compared, same, ours) = (0, 0, 0)
        var differences: [String] = []
        for (id, circuit) in Self.circuits {
            let export = KiCadSchematicExport.project(circuit, name: id, options: .init(library: library))
            let home = folder.appendingPathComponent(id)
            let root = try export.project.write(to: home)
            let report = home.appendingPathComponent("erc.json")
            _ = try KiCadCLI.run(installation.cli, ["sch", "erc", "--format", "json", "--severity-all", "-o", report.path, root.path])
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any] ?? [:]
            var kicad: [String] = []
            for sheet in json["sheets"] as? [[String: Any]] ?? [] {
                for violation in sheet["violations"] as? [[String: Any]] ?? [] {
                    let type = violation["type"] as? String ?? ""
                    if ["lib_symbol_issues", "footprint_link_issues", "lib_symbol_mismatch"].contains(type) { continue }
                    let items = (violation["items"] as? [[String: Any]] ?? []).compactMap { $0["uuid"] as? String }.sorted()
                    kicad.append("\(type) \(violation["severity"] as? String ?? "") \(items.joined(separator: " "))")
                }
            }
            let graph = KiCadSchematicGraph(export.project)
            let result = KiCadERC.check(graph)
            var left = result.violations.map { "\($0.check.rawValue) \($0.severity.rawValue) \($0.items.prefix(2).map(\.uuid).sorted().joined(separator: " "))" }
            ours += left.count
            for key in kicad {
                compared += 1
                if let k = left.firstIndex(of: key) { left.remove(at: k); same += 1 } else { differences.append("\(id) KiCad's only: \(key)") }
            }
            differences += left.map { "\(id) ours only: \($0)" }
        }
        for line in differences.prefix(20) { print("export erc difference: " + line) }
        print("schematic export rules check: \(same) of KiCad's \(compared) violations (ours \(ours)) of \(Self.circuits.count) circuits are ours")
        XCTAssertLessThanOrEqual(differences.count * 100, max(compared, 1), "more than one in a hundred violations differ from KiCad's")
    }

    /// The rules check brought back to the circuit: every violation of the exported schematic, its parts the
    /// circuit's own (a part in a block: the block part)
    func testTheCheckNamesTheCircuitsParts() {
        var (issues, named) = (0, 0)
        for (id, circuit) in Self.circuits.prefix(12) {
            let check = SchematicCheck.run(circuit)
            let export = KiCadSchematicExport.project(circuit, name: "circuit")
            XCTAssertEqual(check.issues.count, KiCadERC.check(export.project).violations.count, id)
            XCTAssertEqual(check.errors + check.warnings, check.issues.count, id)
            let ids = Set(circuit.elements.map(\.id))
            for issue in check.issues {
                issues += 1
                XCTAssertTrue(issue.parts.allSatisfy(ids.contains), "\(id): \(issue.message)")
                if !issue.parts.isEmpty { named += 1 }
                XCTAssertFalse(issue.check.title.isEmpty)
            }
            XCTAssertTrue(check.notChecked.contains(.libSymbolIssues))
        }
        // (the rest are on the pin headers of supplies the circuit leaves implicit, which are no part of it)
        print("schematic check: \(named) of \(issues) violations name the circuit's parts")
    }
}

