import XCTest
@testable import KiCadKit

/// KiCad's symbol libraries read and written as KiCad reads and writes them, checked against KiCad itself (kicad-cli)
final class SymbolLibraryTests: XCTestCase {
    /// The stock libraries to check: a few by default, those named in JSPICE_SYMBOL_LIBRARIES (comma separated), or
    /// every one with JSPICE_SYMBOL_LIBRARIES=all
    static func libraries(_ installation: KiCadInstallation) throws -> [URL] {
        guard let folder = installation.symbols(), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("KiCad's symbol libraries are not installed") }
            throw XCTSkip("KiCad's symbol libraries are not installed")
        }
        let all = names.filter { $0.hasSuffix(".kicad_sym") }.sorted()
        var chosen = ["Device", "Amplifier_Operational", "Connector", "74xx", "power", "Timer", "Regulator_Linear", "Graphic"]
        if let asked = ProcessInfo.processInfo.environment["JSPICE_SYMBOL_LIBRARIES"] {
            chosen = asked == "all" ? all.map { String($0.dropLast(10)) } : asked.split(separator: ",").map(String.init)
        }
        return chosen.filter { all.contains($0 + ".kicad_sym") }.map { folder.appendingPathComponent($0 + ".kicad_sym") }
    }

    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-symbol-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Each library read into the port's symbols and written back is, byte for byte, the file KiCad itself writes
    /// when it reads and saves the library (kicad-cli sym upgrade --force)
    func testLibrariesAreWrittenAsKiCadWritesThem() throws {
        let installation = try KiCadIntegrationTests.kicad()
        let folder = try folder()
        var (libraries, symbols, identical) = (0, 0, 0)
        for library in try Self.libraries(installation) {
            let saved = folder.appendingPathComponent(library.lastPathComponent)
            let result = try KiCadCLI.run(installation.cli, ["sym", "upgrade", "--force", "-o", saved.path, library.path])
            guard let kicad = try? String(contentsOf: saved, encoding: .utf8) else {
                XCTFail("kicad-cli did not save \(library.lastPathComponent): \(result.error)")
                continue
            }
            let read = try KiCadSymbol.readLibrary(try String(contentsOf: library, encoding: .utf8))
            let ours = KiCadSymbol.libraryText(read.symbols)
            libraries += 1
            symbols += read.symbols.count
            if ours == kicad {
                identical += 1
            } else {
                let (a, b) = (ours.split(separator: "\n", omittingEmptySubsequences: false), kicad.split(separator: "\n", omittingEmptySubsequences: false))
                let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
                XCTFail("\(library.lastPathComponent) differs from KiCad's at line \(line.map { $0.offset + 1 } ?? min(a.count, b.count)): "
                    + "\(line.map { "\($0.element.0) | \($0.element.1)" } ?? "lengths \(a.count) and \(b.count)")")
                if let keep = ProcessInfo.processInfo.environment["JSPICE_SYMBOL_KEEP"] {
                    try? ours.write(toFile: keep + "/" + library.lastPathComponent, atomically: true, encoding: .utf8)
                    try? kicad.write(toFile: keep + "/" + library.lastPathComponent + ".kicad", atomically: true, encoding: .utf8)
                }
            }
            try? FileManager.default.removeItem(at: saved)
        }
        print("symbol libraries written as KiCad writes them: \(identical) of \(libraries) libraries, \(symbols) symbols")
        XCTAssertGreaterThan(libraries, 0)
    }

    static let script = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        .appendingPathComponent("../../tools/kicad-reference").standardized

    /// tools/kicad-reference/symbols.py run with `args`: its standard output, nil where it failed
    static func run(_ args: [String]) throws -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.appendingPathComponent("symbols.py").path] + args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    struct Drawn: Decodable {
        struct Line: Decodable { var points: [[Double]]; var closed: Bool; var width: Double?; var rx: Double? }
        struct Circle: Decodable { var center: [Double]; var radius: Double }
        struct Arc: Decodable { var start: [Double]; var end: [Double]; var radius: Double }
        struct Text: Decodable { var x: Double; var y: Double; var anchor: String?; var rotation: Double; var size: Double; var text: String }
        var width: Double
        var height: Double
        var lines: [Line]
        var circles: [Circle]
        var arcs: [Arc]
        var texts: [Text]
    }

    /// Every unit and body style of every symbol, as the port draws it (its body's shapes, its pins and their
    /// decorations, the pins' names and numbers where KiCad lays them out), against KiCad's own drawing of it
    /// (kicad-cli sym export svg): the same lines, circles and arcs at the same points, and the same texts at the
    /// same places
    func testSymbolsAreDrawnAsKiCadDrawsThem() throws {
        let installation = try KiCadIntegrationTests.kicad()
        var (drawings, lines, circles, arcs, texts, pins, curved, failures) = (0, 0, 0, 0, 0, 0, 0, 0)
        func mm(_ p: KiCadSymbolPoint) -> (Double, Double) { (Double(p.x) / 10000, Double(p.y) / 10000) }
        for library in try Self.libraries(installation) {
            guard let data = try Self.run(["svg", library.path]) else {
                XCTFail("kicad-cli did not draw \(library.lastPathComponent)")
                continue
            }
            let drawn = try JSONDecoder().decode([String: Drawn].self, from: data)
            let read = try KiCadSymbol.readLibrary(try String(contentsOf: library, encoding: .utf8))
            let byName = Dictionary(read.symbols.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
            var seen = 0
            for raw in read.symbols {
                var parents: [KiCadSymbol] = []
                var next = raw.extends
                while let name = next, let parent = byName[name], parents.count < 20 { parents.append(parent); next = parent.extends }
                let symbol = raw.flattened(parents: parents)
                for unit in 1...max(1, symbol.unitCount) {
                    for style in 1...symbol.bodyStyleCount {
                        let file = Self.drawingName(symbol, unit: unit, style: style)
                        guard let kicad = drawn[file] else { continue }
                        seen += 1
                        drawings += 1
                        let ours = symbol.graphics(unit: unit, bodyStyle: style)
                        pins += symbol.pins(unit: unit, bodyStyle: style).filter(\.visible).count
                        let problems = Self.compare(ours, kicad, counted: &texts, curved: &curved)
                        lines += ours.lines.count
                        circles += ours.circles.count
                        arcs += ours.arcs.count
                        if !problems.isEmpty {
                            failures += 1
                            if failures <= 12 {
                                XCTFail("\(library.deletingPathExtension().lastPathComponent):\(file): " + problems.prefix(4).joined(separator: "; "))
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(seen, drawn.count, "\(library.lastPathComponent): every drawing of KiCad's is of a unit the port has")
        }
        print("symbols drawn as KiCad draws them: \(drawings - failures) of \(drawings) drawings (units and body styles), \(pins) pins, "
            + "\(lines) lines, \(circles) circles, \(arcs) arcs, \(texts) texts; \(curved) with Beziers or rounded rectangles compared by their other shapes")
        XCTAssertEqual(failures, 0)
        XCTAssertGreaterThan(drawings, 0)
    }

    /// What differs between the port's drawing of a unit and KiCad's
    static func compare(_ ours: KiCadSymbolGraphics, _ kicad: Drawn, counted texts: inout Int, curved: inout Int) -> [String] {
        typealias P = (x: Double, y: Double)
        func mm(_ p: KiCadSymbolPoint) -> P { (Double(p.x) / 10000, Double(p.y) / 10000) }
        // a point given twice running is one point; an outline that ends where it starts is closed
        func normalized(_ points: [P]) -> [P] {
            var out: [P] = []
            for p in points where out.isEmpty || out[out.count - 1] != p { out.append(p) }
            while out.count > 2, out[0] == out[out.count - 1] { out.removeLast() }
            return out
        }
        // (a rectangle of no width or no height is in a few symbols: KiCad's SVG leaves it out)
        let flat: (KiCadSymbolGraphics.Line) -> Bool = { $0.closed && $0.points.count == 4 && (Set($0.points.map(\.x)).count == 1 || Set($0.points.map(\.y)).count == 1) }
        let ourLines = ours.lines.filter { !flat($0) }.map { normalized($0.points.map(mm)) }
        let theirLines = kicad.lines.map { normalized($0.points.map { ($0[0], $0[1]) }) }
        func near(_ a: P, _ b: P, _ t: P, _ tolerance: Double = 0.00031) -> Bool {
            abs(a.x + t.x - b.x) < tolerance && abs(a.y + t.y - b.y) < tolerance
        }
        func same(_ line: [P], _ other: [P], _ t: P) -> Bool {
            let n = line.count
            guard n == other.count, n > 0 else { return false }
            if (0..<n).allSatisfy({ near(line[$0], other[$0], t) }) || (0..<n).allSatisfy({ near(line[$0], other[n - 1 - $0], t) }) { return true }
            guard n > 2 else { return false }
            // a closed outline may start anywhere, and go either way round
            for shift in 0..<n {
                if (0..<n).allSatisfy({ near(line[$0], other[($0 + shift) % n], t) }) { return true }
                if (0..<n).allSatisfy({ near(line[$0], other[(shift + n - $0) % n], t) }) { return true }
            }
            return false
        }
        // KiCad's SVG draws an arc from a centre, a radius and angles of its own working out: its ends and its radius
        // are those of the file to within some microns
        func sameArc(_ a: KiCadSymbolGraphics.Arc, _ k: Drawn.Arc, _ t: P) -> Bool {
            let (s, e) = ((k.start[0], k.start[1]), (k.end[0], k.end[1]))
            return (near(mm(a.start), s, t, 0.02) && near(mm(a.end), e, t, 0.02)) || (near(mm(a.start), e, t, 0.02) && near(mm(a.end), s, t, 0.02))
        }
        func center(_ c: Drawn.Circle) -> P { (c.center[0], c.center[1]) }

        // KiCad's drawing is moved to its page: by how far, from the line of ours of the most points (or a circle, or
        // an arc) found in it
        var candidates: [P] = []
        if let first = ourLines.max(by: { $0.count < $1.count }), !first.isEmpty {
            for line in theirLines where line.count == first.count {
                for p in line { candidates.append((p.x - first[0].x, p.y - first[0].y)) }
            }
        } else if let c = ours.circles.first {
            for k in kicad.circles { candidates.append((k.center[0] - mm(c.center).x, k.center[1] - mm(c.center).y)) }
        } else if let a = ours.arcs.first {
            for k in kicad.arcs { for p in [k.start, k.end] { candidates.append((p[0] - mm(a.start).x, p[1] - mm(a.start).y)) } }
        }
        let total = ourLines.count + ours.circles.count + ours.arcs.count
        guard total > 0 else { return kicad.lines.isEmpty && kicad.circles.isEmpty && kicad.arcs.isEmpty ? [] : ["KiCad draws shapes where the port draws none"] }
        // the lines by their number of points, so that each of ours is looked for among few
        var byCount: [Int: [[P]]] = [:]
        for line in theirLines { byCount[line.count, default: []].append(line) }
        func found(_ line: [P], _ t: P) -> Bool { (byCount[line.count] ?? []).contains { same(line, $0, t) } }
        let sample = Array(ourLines.sorted { $0.count > $1.count }.prefix(5))
        var t: P = (0, 0)
        var bestScore = -1
        for candidate in candidates {
            let score = sample.filter { found($0, candidate) }.count
            if score > bestScore { (bestScore, t) = (score, candidate) }
            if score == sample.count { break }
        }
        var problems: [String] = []
        let lost = ourLines.filter { !found($0, t) }
        if !lost.isEmpty {
            problems.append("\(lost.count) of \(ourLines.count) lines are not where KiCad draws them: \(lost.prefix(2).map { "\($0)" }.joined(separator: " and "))")
        }
        for c in ours.circles {
            let r = Double(c.radius) / 10000
            // (a circle smaller than the pen is a dot of the pen's width in KiCad's SVG)
            let dot = c.radius * 2 <= c.width
            if !kicad.circles.contains(where: { near(mm(c.center), center($0), t) && (dot || abs($0.radius - r) < 0.00011) }) {
                problems.append("a circle at \(mm(c.center)) of radius \(r) is not KiCad's: " + kicad.circles.prefix(3).map { "\($0.center[0] - t.x),\($0.center[1] - t.y) r \($0.radius)" }.joined(separator: " | "))
            }
        }
        for a in ours.arcs where !kicad.arcs.contains(where: { sameArc(a, $0, t) && abs($0.radius - Double(a.radius) / 10000) < 0.02 }) {
            problems.append("an arc from \(mm(a.start)) to \(mm(a.end)) of radius \(Double(a.radius) / 10000) is not KiCad's: "
                + kicad.arcs.prefix(3).map { "\($0.start[0] - t.x),\($0.start[1] - t.y) to \($0.end[0] - t.x),\($0.end[1] - t.y) r \($0.radius)" }.joined(separator: " | "))
        }
        // and nothing KiCad draws is missing: its lines but for the Beziers', which it draws as many short lines, and
        // the rounded rectangles'
        // (and for the braces KiCad draws round a stacked pin's numbers, which it sets one to a line: the port writes
        // such a number as its symbol has it)
        let stacked = ours.labels.contains { $0.role == .pinNumber && $0.text.hasPrefix("[") }
        if ours.beziers.isEmpty && !ours.lines.contains(where: { $0.cornerRadius > 0 }) && !stacked {
            var oursByCount: [Int: [[P]]] = [:]
            for line in ourLines { oursByCount[line.count, default: []].append(line) }
            let unmatched = theirLines.filter { k in !(oursByCount[k.count] ?? []).contains { same($0, k, t) } }
            if !unmatched.isEmpty {
                problems.append("\(unmatched.count) of KiCad's \(theirLines.count) lines are not drawn: "
                    + unmatched.prefix(2).map { l in "\(l.map { [(($0.x - t.x) * 10000).rounded() / 10000, (($0.y - t.y) * 10000).rounded() / 10000] })" }.joined(separator: " "))
            }
            let unmatchedCircles = kicad.circles.filter { k in !ours.circles.contains { near(mm($0.center), center(k), t) } }.count
            if unmatchedCircles > 0 { problems.append("\(unmatchedCircles) of KiCad's circles are not drawn") }
            let unmatchedArcs = kicad.arcs.filter { k in !ours.arcs.contains { sameArc($0, k, t) } }.count
            if unmatchedArcs > 0 { problems.append("\(unmatchedArcs) of KiCad's arcs are not drawn") }
        } else {
            curved += 1
        }
        // the pins' names and numbers, and the body's texts: where KiCad's drawing anchors each
        for label in ours.labels where !(label.role == .pinNumber && label.text.hasPrefix("[")) {
            let size = Double(label.size) / 10000
            let p = mm(label.position)
            let anchor = label.horizontal == .left ? "start" : label.horizontal == .right ? "end" : "middle"
            let rows = label.text.components(separatedBy: "\n")
            if rows.count > 1 {
                // a text of several lines: each line a text of KiCad's SVG, anchored the same way, about where the
                // text is
                let reach = Double(rows.count) * 2 * size + 0.001
                let all = rows.allSatisfy { row in
                    row.isEmpty || kicad.texts.contains { k in
                        k.text == row && k.anchor == anchor && abs(k.x - p.x - t.x) < reach && abs(k.y - p.y - t.y) < reach
                    }
                }
                if all { texts += 1 } else { problems.append("the lines of \"\(rows.joined(separator: " / "))\" are not about \(p)") }
                continue
            }
            // KiCad's SVG gives a text's baseline: below its middle by half its height, at its bottom (a text turned
            // upwards is turned about that point)
            let drop = label.verticalJustify == .center ? size / 2 : label.verticalJustify == .top ? size : 0
            let expected = (x: p.x + t.x, y: p.y + drop + t.y)
            let plain = KiCadSymbol.plainText(label.text).text
            let found = kicad.texts.contains { k in
                (k.text == label.text || k.text == plain) && abs(k.x - expected.x) < 0.0006 && abs(k.y - expected.y) < 0.0006
                    && k.anchor == anchor && (k.rotation != 0) == label.vertical
            }
            if found {
                texts += 1
            } else {
                let theirs = kicad.texts.filter { $0.text == label.text || $0.text == plain }.prefix(2)
                    .map { "\($0.x - t.x),\($0.y - t.y) \($0.anchor ?? "") \($0.rotation)" }.joined(separator: " or ")
                problems.append("\"\(label.text)\" (\(label.role)) is not at \(p.x),\(p.y) \(anchor)\(label.vertical ? " upwards" : "") size \(size): KiCad's at \(theirs)")
            }
        }
        return problems
    }

    // MARK: - The index

    /// What one pass over a library's bytes finds of each symbol is what reading the library whole finds, and a
    /// symbol read alone from its place in the file is the symbol read with its library
    func testTheIndexIsWhatTheLibrariesHold() throws {
        let installation = try KiCadIntegrationTests.kicad()
        var (symbols, derived) = (0, 0)
        for file in try Self.libraries(installation) {
            let name = file.deletingPathExtension().lastPathComponent
            let library = KiCadSymbolLibrary(libraries: [.init(name: name, file: file)])
            let read = try KiCadSymbol.readLibrary(try String(contentsOf: file, encoding: .utf8))
            let byName = Dictionary(read.symbols.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
            let entries = library.entries(in: name)
            XCTAssertEqual(entries.map(\.name), read.symbols.map(\.name), name)
            for (k, entry) in entries.enumerated() where k % 7 == 0 || entry.extends != nil && k % 3 == 0 {
                let raw = read.symbols[k]
                var parents: [KiCadSymbol] = []
                var next = raw.extends
                while let parent = next.flatMap({ byName[$0] }), parents.count < 20 { parents.append(parent); next = parent.extends }
                let whole = raw.flattened(parents: parents)
                XCTAssertEqual(try library.rawSymbol(entry.id), raw, entry.id)
                XCTAssertEqual(try library.symbol(entry.id), whole, entry.id)
                XCTAssertEqual(entry.extends, raw.extends, entry.id)
                XCTAssertEqual(entry.value, raw.value, entry.id)
                XCTAssertEqual(entry.reference, whole.referencePrefix, entry.id)
                XCTAssertEqual(entry.footprint, whole.footprint, entry.id)
                XCTAssertEqual(entry.summary, whole.summary, entry.id)
                XCTAssertEqual(entry.keywords, whole.keywords, entry.id)
                XCTAssertEqual(entry.footprintFilters.split(separator: " ").map { KiCadSymbol.unescape(String($0)) }, whole.footprintFilters, entry.id)
                XCTAssertEqual(entry.power, whole.isPower, entry.id)
                symbols += 1
                if raw.isDerived { derived += 1 }
            }
        }
        print("symbol index: \(symbols) symbols read from their places in their files (\(derived) derived, with what they inherit)")
        XCTAssertGreaterThan(symbols, 0)
    }

    /// KiCad's libraries are found through its tables, and searched by name, keywords and description
    func testTheLibrariesAreFoundAndSearched() throws {
        let installation = try KiCadIntegrationTests.kicad()
        _ = try Self.libraries(installation)
        let cache = try folder()
        let library = KiCadSymbolLibrary(installation: installation, cacheFolder: cache)
        XCTAssertNotNil(library.libraries["Device"])
        XCTAssertNotNil(library.libraries["Connector"])
        let entries = library.entries(in: "Timer")
        XCTAssertTrue(entries.contains { $0.name == "NE555P" })
        // the index is kept, and read back the same
        let again = KiCadSymbolLibrary(installation: installation, cacheFolder: cache)
        XCTAssertEqual(again.entries(in: "Timer"), entries)
        let found = KiCadSymbolLibrary.search(entries + library.entries(in: "Device"), "timer 555")
        XCTAssertTrue(found.contains { $0.name == "NE555P" }, "by keywords and description")
        XCTAssertEqual(KiCadSymbolLibrary.search(library.entries(in: "Device"), "R").first?.name, "R", "a name that is the query comes first")
        let symbol = try library.symbol("Timer:NE555P")
        XCTAssertEqual(symbol.allPins.count, 8)
        XCTAssertNil(symbol.extends)
        XCTAssertFalse(symbol.footprintFilters.isEmpty)
    }

    // MARK: - Without KiCad

    static func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A library KiCad saved (a few of its stock symbols: derived ones, units, De Morgan styles, arcs, Beziers, text
    /// boxes, hidden and stacked pins) read and written back is the same file, byte for byte
    func testAFixtureLibraryComesBackByteForByte() throws {
        let text = try Self.fixture("symbols.kicad_sym")
        let read = try KiCadSymbol.readLibrary(text)
        XCTAssertEqual(read.version, 20251024)
        XCTAssertEqual(KiCadSymbol.libraryText(read.symbols), text)
        // and each symbol alone, as a document embeds it
        for symbol in read.symbols {
            let data = try JSONEncoder().encode([symbol])
            XCTAssertEqual(try JSONDecoder().decode([KiCadSymbol].self, from: data), [symbol], symbol.name)
        }
    }

    /// The fixture library's symbols drawn as KiCad drew them (its drawings kept by tools/kicad-reference/symbols.py)
    func testTheFixtureSymbolsAreDrawnAsKiCadDrewThem() throws {
        let read = try KiCadSymbol.readLibrary(try Self.fixture("symbols.kicad_sym"))
        let drawn = try JSONDecoder().decode([String: Drawn].self, from: Data(try Self.fixture("symbols.json").utf8))
        let byName = Dictionary(read.symbols.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
        var (seen, texts, curved) = (0, 0, 0)
        for raw in read.symbols {
            var parents: [KiCadSymbol] = []
            var next = raw.extends
            while let parent = next.flatMap({ byName[$0] }), parents.count < 20 { parents.append(parent); next = parent.extends }
            let symbol = raw.flattened(parents: parents)
            for unit in 1...max(1, symbol.unitCount) {
                for style in 1...symbol.bodyStyleCount {
                    let file = Self.drawingName(symbol, unit: unit, style: style)
                    guard let kicad = drawn[file] else { continue }
                    seen += 1
                    let problems = Self.compare(symbol.graphics(unit: unit, bodyStyle: style), kicad, counted: &texts, curved: &curved)
                    XCTAssertEqual(problems, [], file)
                }
            }
        }
        XCTAssertEqual(seen, drawn.count)
        XCTAssertGreaterThan(texts, 100)
    }

    /// The name of kicad-cli's drawing of a unit in a body style
    static func drawingName(_ symbol: KiCadSymbol, unit: Int, style: Int) -> String {
        var file = symbol.name.replacingOccurrences(of: "/", with: " ") + "_unit\(unit)"
        if symbol.deMorgan {
            if style == 2 { file += "_demorgan" }
        } else if style <= symbol.bodyStyleNames.count {
            file += "_" + symbol.bodyStyleNames[style - 1].lowercased()
        }
        return file
    }

    func testWhatASymbolSays() throws {
        let read = try KiCadSymbol.readLibrary(try Self.fixture("symbols.kicad_sym"))
        let byName = Dictionary(read.symbols.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b })
        func whole(_ name: String) throws -> KiCadSymbol {
            let raw = try XCTUnwrap(byName[name])
            var parents: [KiCadSymbol] = []
            var next = raw.extends
            while let parent = next.flatMap({ byName[$0] }), parents.count < 20 { parents.append(parent); next = parent.extends }
            return raw.flattened(parents: parents)
        }
        // a derived symbol: its parent's drawings, its own fields
        let lm358 = try whole("LM358")
        XCTAssertNil(lm358.extends)
        XCTAssertEqual(lm358.unitCount, 3)
        XCTAssertEqual(lm358.pins(unit: 1).map(\.number).sorted(), ["1", "2", "3"])
        XCTAssertEqual(lm358.pins(unit: 3).map(\.number).sorted(), ["4", "8"])
        XCTAssertEqual(lm358.value, "LM358")
        XCTAssertEqual(lm358.referencePrefix, "U")
        XCTAssertTrue(lm358.footprintFilters.contains("DIP*W7.62mm*"))
        XCTAssertEqual(lm358.unitName(2), "B")
        // hidden power pins and De Morgan's body style
        let gate = try whole("74LS00")
        XCTAssertTrue(gate.deMorgan)
        XCTAssertEqual(gate.bodyStyleCount, 2)
        XCTAssertEqual(gate.pins(unit: 5).filter { $0.type == .powerIn }.map(\.name).sorted(), ["GND", "VCC"])
        // a resistor: pins 3.81 mm either side of its middle
        let r = try whole("R")
        XCTAssertEqual(r.pins(unit: 1).map(\.position).sorted { $0.y < $1.y }, [KiCadSymbolPoint(0, -38100), KiCadSymbolPoint(0, 38100)])
        XCTAssertFalse(r.showPinNumbers)
        XCTAssertEqual(r.pinNameOffset, 0)
        // a power symbol
        XCTAssertEqual(try whole("GND").power, .global)
    }

    func testStackedPinNumbers() {
        XCTAssertEqual(KiCadSymbol.expandStackedPinNotation("7").numbers, ["7"])
        XCTAssertEqual(KiCadSymbol.expandStackedPinNotation("[1,2,3]").numbers, ["1", "2", "3"])
        XCTAssertEqual(KiCadSymbol.expandStackedPinNotation("[1-3, 7]").numbers, ["1", "2", "3", "7"])
        XCTAssertEqual(KiCadSymbol.expandStackedPinNotation("[A1-A3]").numbers, ["A1", "A2", "A3"])
        XCTAssertFalse(KiCadSymbol.expandStackedPinNotation("[A1-B3]").valid)
        XCTAssertEqual(KiCadSymbol.expandStackedPinNotation("[A1-B3]").numbers, ["[A1-B3]"])
        XCTAssertFalse(KiCadSymbol.expandStackedPinNotation("1]").valid)
        XCTAssertEqual(KiCadSymbol.unitLetters(1), "A")
        XCTAssertEqual(KiCadSymbol.unitLetters(26), "Z")
        XCTAssertEqual(KiCadSymbol.unitLetters(27), "AA")
        XCTAssertLessThan(KiCadSymbol.strNumCmp("A2", "A10"), 0)
        XCTAssertGreaterThan(KiCadSymbol.strNumCmp("B1", "A10"), 0)
    }

    func testFootprintFilters() {
        XCTAssertTrue(KiCadFootprintFilter.matches("Resistor_SMD:R_0805_2012Metric", filters: ["R_*"]))
        XCTAssertFalse(KiCadFootprintFilter.matches("Potentiometer_THT:RV_Alps", filters: ["R_*"]))
        XCTAssertTrue(KiCadFootprintFilter.matches("Package_DIP:DIP-8_W7.62mm", filters: ["SOIC*3.9x4.9mm*P1.27mm*", "DIP*W7.62mm*"]))
        XCTAssertFalse(KiCadFootprintFilter.matches("Package_DIP:DIP-8_W10.16mm", filters: ["SOIC*3.9x4.9mm*P1.27mm*", "DIP*W7.62mm*"]))
        XCTAssertTrue(KiCadFootprintFilter.matches("Package_TO_SOT_SMD:SOT-23", filters: ["sot?23"]), "any case, ? for one character")
        XCTAssertTrue(KiCadFootprintFilter.matches("Connector_USB:USB_C_Receptacle_GCT_USB4085", filters: ["Connector_USB:USB_C*"]), "with the library where the filter names one")
        XCTAssertFalse(KiCadFootprintFilter.matches("Connector_USB:USB_C_Receptacle_GCT_USB4085", filters: ["USB_C"]), "the whole name must match")
        XCTAssertTrue(KiCadFootprintFilter.matches("Anything:At_All", filters: []))
    }

    /// A symbol made here and saved into a library file is a library KiCad reads and saves back the same, byte for
    /// byte: the file is one KiCad would have written
    func testALibraryWrittenHereIsOneKiCadWrites() throws {
        let installation = try KiCadIntegrationTests.kicad()
        let folder = try folder()
        var symbol = KiCadSymbol(name: "Sensor_Box")
        symbol[field: "Reference"] = "U"
        symbol[field: "Footprint"] = "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm"
        symbol[field: "Description"] = "A sensor, with \"quotes\" and a back\\slash"
        symbol.keywords = "sensor test"
        symbol.footprintFilters = ["SOIC*3.9x4.9mm*P1.27mm*"]
        symbol.pinNameOffset = 10160
        var box = KiCadSymbol.Shape(kind: .rectangle)
        (box.start, box.end) = (KiCadSymbolPoint(-50800, -76200), KiCadSymbolPoint(50800, 76200))
        box.stroke.width = 2540
        box.fill.type = .background
        symbol.items.append(.init(unit: 1, bodyStyle: 1, drawing: .shape(box)))
        var arc = KiCadSymbol.Shape(kind: .arc)
        arc.setArcGeometry(start: KiCadSymbolPoint(-12700, 0), mid: KiCadSymbolPoint(0, -12700), end: KiCadSymbolPoint(12700, 0))
        symbol.items.append(.init(unit: 1, bodyStyle: 1, drawing: .shape(arc)))
        for (k, name) in ["VDD", "SDA", "SCL", "~{INT}"].enumerated() {
            var pin = KiCadSymbol.Pin()
            (pin.name, pin.number, pin.type) = (name, "\(k + 1)", k == 0 ? .powerIn : .bidirectional)
            pin.position = KiCadSymbolPoint(-76200, (k - 2) * 25400)
            pin.alternates = k == 1 ? [.init(name: "MOSI", type: .input, shape: .line)] : []
            symbol.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(pin)))
        }
        let file = folder.appendingPathComponent("JSpice.kicad_sym")
        try KiCadSymbolLibrary.save(symbol, to: file)
        var derived = KiCadSymbol(name: "Sensor_Box_B")
        derived.extends = "Sensor_Box"
        derived[field: "Value"] = "Sensor_Box_B"
        try KiCadSymbolLibrary.save(derived, to: file)
        let ours = try String(contentsOf: file, encoding: .utf8)
        let saved = folder.appendingPathComponent("saved.kicad_sym")
        let result = try KiCadCLI.run(installation.cli, ["sym", "upgrade", "--force", "-o", saved.path, file.path])
        let kicad = try XCTUnwrap(try? String(contentsOf: saved, encoding: .utf8), result.error)
        let (a, b) = (ours.split(separator: "\n", omittingEmptySubsequences: false), kicad.split(separator: "\n", omittingEmptySubsequences: false))
        let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
        XCTAssertTrue(ours == kicad, "line \(line.map { "\($0.offset + 1): \($0.element.0) | \($0.element.1)" } ?? "counts \(a.count) and \(b.count)")")
        let library = KiCadSymbolLibrary(libraries: [.init(name: "JSpice", file: file)])
        XCTAssertEqual(try library.symbol("JSpice:Sensor_Box_B").pins(unit: 1).count, 4)
    }
}
