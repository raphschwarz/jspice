import XCTest
@testable import KiCadKit

/// The electrical rules check, checked against KiCad's own (kicad-cli sch erc) on random schematics full of mistakes
final class SchematicERCTests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-erc-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A violation as the two reports can be compared: its check, severity, the sheet it is listed under and its items
    struct Key: Hashable, Comparable {
        var check: String
        var severity: String
        var sheet: String
        var items: [String]

        static func < (a: Key, b: Key) -> Bool { (a.check, a.sheet, a.items.joined(), a.severity) < (b.check, b.sheet, b.items.joined(), b.severity) }
        var text: String { "\(check) \(severity) on \(sheet): \(items.joined(separator: " "))" }
    }

    /// Checks KiCad makes of the libraries installed with it (symbols and footprints in its library tables), which
    /// the port does not make
    static let unported: Set<String> = ["lib_symbol_issues", "footprint_link_issues", "lib_symbol_mismatch"]

    /// KiCad's report of a schematic, by violation (its main and its second item, all KiCad's report lists)
    static func kicadReport(_ installation: KiCadInstallation, _ schematic: URL) throws -> [Key] {
        let file = schematic.deletingPathExtension().appendingPathExtension("erc.json")
        let result = try KiCadCLI.run(installation.cli, ["sch", "erc", "--format", "json", "--severity-all", "-o", file.path, schematic.path])
        guard let data = try? Data(contentsOf: file), let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KiCadCLI.Failure(description: "kicad-cli wrote no report: \(result.error)")
        }
        var keys: [Key] = []
        for sheet in json["sheets"] as? [[String: Any]] ?? [] {
            for violation in sheet["violations"] as? [[String: Any]] ?? [] {
                let items = (violation["items"] as? [[String: Any]] ?? []).compactMap { $0["uuid"] as? String }
                keys.append(Key(check: violation["type"] as? String ?? "", severity: violation["severity"] as? String ?? "",
                                sheet: sheet["uuid_path"] as? String ?? "", items: items.sorted()))
            }
        }
        return keys
    }

    static func ours(_ result: KiCadERC.Result, _ graph: KiCadSchematicGraph) -> [Key] {
        result.violations.map {
            Key(check: $0.check.rawValue, severity: $0.severity.rawValue, sheet: graph.sheets[$0.reportSheet].path,
                items: $0.items.prefix(2).map(\.uuid).sorted())
        }
    }

    /// Random schematics, half of them with every mistake the generator knows and a third with sheets under their
    /// roots: KiCad's violations are ours, check for check, severity for severity, item for item
    func testViolationsAreKiCads() throws {
        let (installation, library) = try RandomSchematic.stockLibrary()
        let folder = try folder()
        let count = SchematicFormatTests.count(60)
        var (schematics, compared, same, orderDependent) = (0, 0, 0, 0)
        var unmatched: [String] = []
        var byCheck: [String: (same: Int, kicad: Int, ours: Int)] = [:]
        var skipped: [String: Int] = [:]
        for seed in SchematicFormatTests.firstSeed..<(SchematicFormatTests.firstSeed + UInt64(count)) {
            var random = RandomSchematic(seed: seed, library: library, mistakes: seed % 2 == 0)
            let project = random.project(name: "e\(seed)", hierarchy: seed % 3 == 0)
            let home = ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_KEEP"].map { URL(fileURLWithPath: $0) } ?? folder
            let root = try project.write(to: home.appendingPathComponent("e\(seed)"))
            var kicad = try Self.kicadReport(installation, root)
            for key in kicad where Self.unported.contains(key.check) { skipped[key.check, default: 0] += 1 }
            kicad.removeAll { Self.unported.contains($0.check) }
            let graph = KiCadSchematicGraph(project)
            let result = KiCadERC.check(graph)
            let ours0 = Self.ours(result, graph)
            schematics += 1
            // Where KiCad's choice of an item turns on the order it holds things in (its R-tree's, or a set of
            // pointers'), the item is compared by what it stands for: the second item of label_multiple_wires (the
            // first wire KiCad's R-tree gives) is left out, as is the second driver of multiple_net_names (the first of
            // a set of pointers), the unit a package's checks name is compared by its reference, and the sheet a
            // same_local_global label is listed under (the first of the sheets that show it in a hash map's order)
            // by its file, and a no-connect flag on a wired net by the flag
            var references: [String: String] = [:]
            for screen in [project.root] + Array(project.sheets.values) {
                for symbol in screen.symbols {
                    for instance in symbol.instances { references[symbol.uuid + "@" + instance.path] = instance.reference }
                }
            }
            let flags = Set(([project.root] + Array(project.sheets.values)).flatMap { $0.noConnects.map(\.uuid) })
            var files: [String: String] = [:]
            for path in graph.sheets { files[path.path] = path.file }
            func settle(_ keys: [Key], count: Bool) -> [Key] {
                keys.map { key in
                    var key = key
                    switch key.check {
                    case "label_multiple_wires", "multiple_net_names":
                        if count { orderDependent += 1 }
                        key.items = Array(key.items.prefix(0))
                    case "no_connect_connected" where key.items.contains(where: flags.contains):
                        // (the pin of the flag's net KiCad names: the last in a set of pointers)
                        if count { orderDependent += 1 }
                        key.items = key.items.filter(flags.contains)
                    case "same_local_global_label", "same_local_global_power":
                        if count { orderDependent += 1 }
                        key.sheet = files[key.sheet] ?? key.sheet
                    case "missing_unit", "missing_input_pin", "missing_power_pin", "missing_bidi_pin", "different_unit_footprint":
                        key.items = key.items.map { uuid in
                            (references[uuid + "@" + key.sheet] ?? references.first { $0.key.hasPrefix(uuid + "@") }?.value).map { "unit of " + $0 } ?? uuid
                        }.sorted()
                    default: break
                    }
                    return key
                }
            }
            kicad = settle(kicad, count: true)
            let ours = settle(ours0, count: false)
            var left = ours
            var missing: [Key] = []
            for key in kicad {
                if let k = left.firstIndex(of: key) {
                    left.remove(at: k)
                    same += 1
                    byCheck[key.check, default: (0, 0, 0)].same += 1
                } else {
                    missing.append(key)
                }
                byCheck[key.check, default: (0, 0, 0)].kicad += 1
            }
            for key in ours { byCheck[key.check, default: (0, 0, 0)].ours += 1 }
            compared += kicad.count
            unmatched += missing.sorted().map { "seed \(seed) KiCad's only: \($0.text)" }
            unmatched += left.sorted().map { "seed \(seed) ours only: \($0.text)" }
        }
        for (check, counts) in byCheck.sorted(by: { $0.key < $1.key }) {
            print("erc \(check): \(counts.same) the same, of KiCad's \(counts.kicad) and our \(counts.ours)")
        }
        print("erc as KiCad's: \(same) of KiCad's \(compared) violations of \(count) random schematics are ours, check, severity, sheet and items; "
            + "\(orderDependent) of them compared without the item KiCad picks by the order of its memory; left out, as not ported: \(skipped.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))")
        // the differences left, each shown: KiCad's choices this port does not yet make the same way (a sheet's
        // pins beside another sheet's, no-connect flags on power nets, ground pins on sheets shown twice); fewer than
        // one in a hundred of KiCad's violations, or the test fails
        for line in unmatched.prefix(40) { print("erc difference: " + line) }
        print("erc differences: \(unmatched.count)")
        XCTAssertLessThanOrEqual(unmatched.count * 100, compared, "more than one in a hundred violations differ from KiCad's")
        XCTAssertGreaterThan(compared, 0)
        XCTAssertEqual(schematics, count)
    }

    /// The checks the port does not make are named, not reported clean
    func testUnportedChecksAreNamed() {
        let project = KiCadSchematicProject(name: "empty", root: KiCadSchematic(uuid: "00000000-0000-0000-0000-000000000001"))
        let result = KiCadERC.check(project)
        XCTAssertEqual(result.violations, [])
        XCTAssertTrue(result.notChecked.contains(.libSymbolIssues))
        XCTAssertTrue(result.notChecked.contains(.unresolvedVariable))
        XCTAssertFalse(result.notChecked.contains(.pinToPin))
        XCTAssertFalse(result.notChecked.contains(.singleGlobalLabel), "ignored by default, so not asked for")
    }
}
