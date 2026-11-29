import XCTest
@testable import KiCadKit

/// Schematics written as KiCad writes them, checked against KiCad itself (kicad-cli)
final class SchematicFormatTests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-schematic-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// How many random schematics a test makes: JSPICE_SCHEMATIC_COUNT, or `fallback`
    static func count(_ fallback: Int) -> Int {
        ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_COUNT"].flatMap(Int.init) ?? fallback
    }

    /// The first seed: JSPICE_SCHEMATIC_SEED, or 1
    static var firstSeed: UInt64 { ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_SEED"].flatMap(UInt64.init) ?? 1 }

    func testTransformsAreKiCads() {
        // SCH_SYMBOL::SetOrientation's matrices
        XCTAssertEqual(KiCadSchematic.Transform(angle: 90)(KiCadSymbolPoint(10, 0)), KiCadSymbolPoint(0, -10))
        XCTAssertEqual(KiCadSchematic.Transform(angle: 270)(KiCadSymbolPoint(10, 0)), KiCadSymbolPoint(0, 10))
        XCTAssertEqual(KiCadSchematic.Transform(angle: 180)(KiCadSymbolPoint(10, 5)), KiCadSymbolPoint(-10, -5))
        XCTAssertEqual(KiCadSchematic.Transform(angle: 0, mirrorX: true)(KiCadSymbolPoint(10, 5)), KiCadSymbolPoint(10, -5))
        XCTAssertEqual(KiCadSchematic.Transform(angle: 0, mirrorY: true)(KiCadSymbolPoint(10, 5)), KiCadSymbolPoint(-10, 5))
        // every transform has one way of being written, which gives it back
        for angle in [0, 90, 180, 270] {
            for (mx, my) in [(false, false), (true, false), (false, true), (true, true)] {
                let transform = KiCadSchematic.Transform(angle: angle, mirrorX: mx, mirrorY: my)
                let o = transform.orientation
                XCTAssertEqual(KiCadSchematic.Transform(angle: o.angle, mirrorX: o.mirrorX, mirrorY: o.mirrorY), transform)
                XCTAssertFalse(o.mirrorX && o.mirrorY)
            }
        }
    }

    /// Random schematics, each written and then read and saved again by KiCad (kicad-cli sch upgrade --force): KiCad's
    /// file is the one written, byte for byte, for the root sheet and for every sheet under it
    func testSchematicsAreWrittenAsKiCadWritesThem() throws {
        let (installation, library) = try RandomSchematic.stockLibrary()
        let folder = try folder()
        var (files, identical, symbols) = (0, 0, 0)
        let count = Self.count(40)
        for seed in Self.firstSeed..<(Self.firstSeed + UInt64(count)) {
            var random = RandomSchematic(seed: seed, library: library, mistakes: seed % 2 == 0)
            let project = random.project(name: "s\(seed)", hierarchy: seed % 3 == 0)
            let home = folder.appendingPathComponent("s\(seed)")
            let root = try project.write(to: home)
            let written = project.files()
            // (a blank line after each file, which only a file KiCad has saved again is without: every file compared
            // below is KiCad's own writing)
            for (name, text) in written { try (text + "\n").write(to: home.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            let result = try KiCadCLI.run(installation.cli, ["sch", "upgrade", "--force", root.path])
            XCTAssertEqual(result.status, 0, "seed \(seed): \(result.error)")
            symbols += project.root.symbols.count + project.sheets.values.reduce(0) { $0 + $1.symbols.count }
            for (name, text) in written.sorted(by: { $0.key < $1.key }) {
                var ours = text
                if let sheet = project.sheets[name] {
                    // KiCad saves the sheets under a root when they are changed, not when their root is upgraded: each
                    // is saved here as a schematic of its own (its symbols' instances those of the project it came
                    // from, the first of them by path giving the reference shown)
                    let saved = try KiCadCLI.run(installation.cli, ["sch", "upgrade", "--force", home.appendingPathComponent(name).path])
                    XCTAssertEqual(saved.status, 0, "seed \(seed) \(name): \(saved.error)")
                    var alone = sheet
                    for k in alone.symbols.indices {
                        for n in alone.symbols[k].instances.indices { alone.symbols[k].instances[n].project = project.name }
                        if let first = alone.symbols[k].instances.min(by: { $0.path < $1.path }) {
                            alone.symbols[k].fields[0].text = first.reference
                            alone.symbols[k].unit = first.unit
                        }
                    }
                    ours = alone.text()
                }
                let kicad = (try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? ""
                files += 1
                if ours == kicad {
                    identical += 1
                } else {
                    let (a, b) = (ours.split(separator: "\n", omittingEmptySubsequences: false), kicad.split(separator: "\n", omittingEmptySubsequences: false))
                    let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
                    XCTFail("seed \(seed) \(name) differs from KiCad's at line \(line.map { $0.offset + 1 } ?? min(a.count, b.count)): "
                        + "\(line.map { "\($0.element.0) | \($0.element.1)" } ?? "lengths \(a.count) and \(b.count)")")
                    if let keep = ProcessInfo.processInfo.environment["JSPICE_SCHEMATIC_KEEP"] {
                        try? ours.write(toFile: keep + "/" + name, atomically: true, encoding: .utf8)
                        try? kicad.write(toFile: keep + "/" + name + ".kicad", atomically: true, encoding: .utf8)
                    }
                }
            }
        }
        print("schematics written as KiCad writes them: \(identical) of \(files) files of \(count) random schematics (\(symbols) symbols) "
            + "are byte for byte what kicad-cli sch upgrade --force saves")
        XCTAssertGreaterThan(files, 0)
    }

    /// KiCad plots every sheet of a schematic into one PDF
    func testSchematicsArePlottedToPDF() throws {
        let (installation, library) = try RandomSchematic.stockLibrary()
        var random = RandomSchematic(seed: 3, library: library, mistakes: false)
        let project = random.project(name: "plot", hierarchy: true)
        let pdf = try folder().appendingPathComponent("plot.pdf")
        try project.exportPDF(installation: installation, to: pdf)
        let data = try Data(contentsOf: pdf)
        XCTAssertEqual(String(decoding: data.prefix(5), as: UTF8.self), "%PDF-")
        let pages = String(decoding: data, as: UTF8.self).components(separatedBy: "/Type /Page\n").count - 1
            + String(decoding: data, as: UTF8.self).components(separatedBy: "/Type /Page ").count - 1
        print("schematic plotted: \(data.count) bytes, \(pages) page objects for \(project.sheets.count + 1) sheet files")
    }
}

