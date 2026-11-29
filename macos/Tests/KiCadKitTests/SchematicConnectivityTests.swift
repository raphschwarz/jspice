import XCTest
@testable import KiCadKit

/// The nets of a schematic as KiCad's connection graph makes and names them, checked against KiCad itself: the
/// netlist kicad-cli exports from the same schematic
final class SchematicConnectivityTests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-connectivity-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// KiCad's netlist of a schematic: its parts' values and footprints by reference, and its nets' nodes by name
    static func kicadNetlist(_ installation: KiCadInstallation, _ schematic: URL) throws -> (components: [String: [String]], nets: [String: [KiCadSchematicGraph.NetNode]]) {
        let file = schematic.deletingPathExtension().appendingPathExtension("net")
        let result = try KiCadCLI.run(installation.cli, ["sch", "export", "netlist", "--format", "kicadsexpr", "-o", file.path, schematic.path])
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw KiCadCLI.Failure(description: "kicad-cli exported no netlist: \(result.error)")
        }
        let root = try SExpr.parse(text)
        var components: [String: [String]] = [:]
        for comp in root["components"]?.all("comp") ?? [] {
            components[comp.value("ref") ?? ""] = [comp.value("value") ?? "", comp.value("footprint") ?? ""]
        }
        var nets: [String: [KiCadSchematicGraph.NetNode]] = [:]
        for net in root["nets"]?.all("net") ?? [] {
            nets[net.value("name") ?? "", default: []] += net.all("node").map {
                .init(reference: $0.value("ref") ?? "", pin: $0.value("pin") ?? "", function: $0.value("pinfunction") ?? "", type: $0.value("pintype") ?? "")
            }
        }
        return (components, nets)
    }

    /// Random schematics, with every mistake the generator knows and with sheets under their roots: the nets of each
    /// are KiCad's, name for name and node for node (each pad's reference, number, function and type), and the parts
    /// are KiCad's with their values and footprints
    func testNetsAreKiCads() throws {
        let (installation, library) = try RandomSchematic.stockLibrary()
        let folder = try folder()
        let count = SchematicFormatTests.count(60)
        var (schematics, nets, nodes, same, unordered) = (0, 0, 0, 0, 0)
        for seed in SchematicFormatTests.firstSeed..<(SchematicFormatTests.firstSeed + UInt64(count)) {
            var random = RandomSchematic(seed: seed, library: library, mistakes: seed % 2 == 0)
            let project = random.project(name: "n\(seed)", hierarchy: seed % 3 == 0)
            // (JSPICE_SCHEMATIC_KEEP: a folder the schematics are kept in)
            let home = ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_KEEP"].map { URL(fileURLWithPath: $0) } ?? folder
            let root = try project.write(to: home.appendingPathComponent("n\(seed)"))
            let kicad = try Self.kicadNetlist(installation, root)
            let graph = KiCadSchematicGraph(project)
            let ours = Dictionary(graph.nets().map { ($0.name, $0.nodes) }, uniquingKeysWith: { $0 + $1 })
            schematics += 1
            nets += kicad.nets.count
            nodes += kicad.nets.values.reduce(0) { $0 + $1.count }
            var differences: [String] = []
            // Where KiCad's choice turns on the order it holds things in, that choice is not KiCad's code but the order
            // of its memory, and is counted apart, not as a difference: (1) a net that two global names (global labels,
            // global power symbols) of different sheets name, joined through sheets' pins, takes the name of the one
            // that comes last in a hash set of pointers (propagateToNeighbors); (2) nets a pin names alike are told
            // apart by suffixes (_1, _2…) in the order of KiCad's R-tree of the sheet's items
            let screens = [project.root] + Array(project.sheets.values)
            var globals = Set(screens.flatMap { $0.labels.filter { $0.kind == .global }.map { KiCadSchematicGraph.escaped($0.text) } })
            for screen in screens {
                for symbol in screen.symbols where screen.libSymbol(of: symbol)?.power == .global { globals.insert(KiCadSchematicGraph.escaped(symbol.field("Value"))) }
            }
            var settled: Set<String> = []
            for name in Set(ours.keys).subtracting(kicad.nets.keys) where globals.contains(name) {
                if let other = kicad.nets.first(where: { $0.value == ours[name] && ours[$0.key] == nil && globals.contains($0.key) })?.key {
                    settled.formUnion([name, other])
                    unordered += 1
                }
            }
            func base(_ name: String) -> String { name.replacingOccurrences(of: "_[0-9]+$", with: "", options: .regularExpression) }
            let unsettled = Set(ours.keys).union(kicad.nets.keys).subtracting(settled).filter { ours[$0] != kicad.nets[$0] }
            for family in Set(unsettled.map(base)) {
                let names = Set(ours.keys).union(kicad.nets.keys).filter { base($0) == family }
                let (a, b) = (names.compactMap { ours[$0] }, names.compactMap { kicad.nets[$0] })
                func key(_ nodes: [KiCadSchematicGraph.NetNode]) -> String { nodes.map { "\($0.reference).\($0.pin)" }.joined(separator: ",") }
                if a.count == b.count && a.map(key).sorted() == b.map(key).sorted() {
                    settled.formUnion(names)
                    unordered += names.count
                }
            }
            // (and nets so renamed that their name is that of another net, which the netlist then makes one with it)
            let left = Set(ours.keys).union(kicad.nets.keys).subtracting(settled).filter { ours[$0] != kicad.nets[$0] }
            if !left.isEmpty && left.allSatisfy(globals.contains) {
                func pads(_ nets: [String: [KiCadSchematicGraph.NetNode]]) -> Set<String> {
                    Set(left.flatMap { (nets[$0] ?? []).map { "\($0.reference).\($0.pin)" } })
                }
                if pads(ours) == pads(kicad.nets) {
                    settled.formUnion(left)
                    unordered += left.count
                }
            }
            for name in Set(ours.keys).union(kicad.nets.keys).subtracting(settled).sorted() {
                let (a, b) = (ours[name] ?? [], kicad.nets[name] ?? [])
                if a == b { same += 1 } else { differences.append("\(name): ours \(a.map { "\($0.reference).\($0.pin) \($0.function) \($0.type)" }) KiCad's \(b.map { "\($0.reference).\($0.pin) \($0.function) \($0.type)" })") }
            }
            XCTAssertEqual(differences.prefix(4), [], "seed \(seed): \(differences.count) nets differ")
            let components = Dictionary(graph.components().map { ($0.reference, [$0.value, $0.footprint]) }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(components, kicad.components, "seed \(seed): the parts")
        }
        print("schematic nets as KiCad's: \(same) of \(nets) nets (\(nodes) nodes) of \(schematics) random schematics are, name for name and node for node, "
            + "those of kicad-cli sch export netlist; \(unordered) more are KiCad's nets "
            + "under a name KiCad picks by the order of its memory (another of their global names, or another suffix)")
        XCTAssertGreaterThan(nets, 0)
    }
}
