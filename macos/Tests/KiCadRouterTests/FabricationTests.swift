import Foundation
import XCTest
import KiCadKit
@testable import KiCadRouter

/// A board's fabrication files as kicad-cli writes them, against the port's writers': tools/kicad-reference/
/// fabrication.py has kicad-cli make each board's Gerbers (with their job file), Excellon drill files and position
/// file with the options JSpice's fabrication package asks for (NAME.fabrication next to NAME.kicad_pcb: each file's
/// name and text, the lines that say when it was made left out), and BoardFabrication must write the same files, byte
/// for byte, but for those lines: a Gerber's %TF.CreationDate and "G04 Created by KiCad", a drill file's "; DRILL file"
/// and "; #@! TF.CreationDate", and the job file's "CreationDate" (what differs between two runs of kicad-cli on one
/// board). KICAD_BOARD_REFERENCE names a folder of such boards (or several, separated by colons; a board with no
/// .fabrication beside it has the script make one, where KiCad is installed); with none, Fixtures/fabrication
/// (fabrication.py --boards': blind, buried and micro vias, oval holes, pads of every shape with their own solder mask
/// and paste margins, footprints on the back at odd angles, not fitted and left out of the position file, texts of
/// every justification, drawings on copper with solder mask openings, dashed and dotted lines, a dimension, a zone;
/// and three of the other fixtures' boards: teardrops, a rules file, pads kept only on the layers connected to them).
/// A board with something the port does not write as KiCad does (PlotBoard.unsupported: a text in another font, a
/// knockout text, a minimum solder mask web…) is compared all the same; it may differ only if it has, and is
/// counted. The board's drawings for fabrication and assembly and its drill maps (PDF and SVG) are checked the same way
/// against the SHA-256 of kicad-cli's that the script keeps (testDrawingsAsKiCadMakesThem). FABRICATION_BOARD keeps to
/// the boards whose names contain it; FABRICATION_KEEP names a folder to write the files that differ to.
final class FabricationTests: XCTestCase {
    private static var folders: [URL] {
        if let f = ProcessInfo.processInfo.environment["KICAD_BOARD_REFERENCE"] {
            return f.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        }
        return ["fabrication"].compactMap { Bundle.module.url(forResource: $0, withExtension: nil, subdirectory: "Fixtures") }
    }

    /// The lines that say when a file was made, which KiCad writes anew each time
    static func isDateLine(_ line: Substring) -> Bool {
        line.hasPrefix("%TF.CreationDate,") || line.hasPrefix("G04 Created by KiCad (") || line.hasPrefix("; DRILL file ")
            || line.hasPrefix("; #@! TF.CreationDate,") || line.drop(while: { $0 == " " }).hasPrefix("\"CreationDate\": ")
    }

    static func withoutDates(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { !isDateLine($0) }.joined(separator: "\n")
    }

    struct Reference {
        var version = ""
        var protel = false
        var separate = true
        var files: [String: String] = [:]
        /// The drawings' digests (SHA-256 in hex) and sizes, their date lines left out
        var drawings: [String: (sha256: String, bytes: Int)] = [:]

        init?(_ url: URL) {
            guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [String: String] else { return nil }
            version = json["version"] as? String ?? ""
            protel = json["protel"] as? Bool ?? false
            separate = json["separate"] as? Bool ?? true
            self.files = files
            for (name, value) in json["drawings"] as? [String: [String: Any]] ?? [:] {
                if let digest = value["sha256"] as? String, let bytes = value["bytes"] as? Int { drawings[name] = (digest, bytes) }
            }
        }
    }

    /// kicad-cli's files of a board: those beside it, or made now by the script on a copy of it (nil without KiCad)
    static func reference(_ file: URL) throws -> Reference? {
        let beside = file.deletingPathExtension().appendingPathExtension("fabrication")
        if let r = Reference(beside) { return r }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("jspice-fabrication-" + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        for ext in ["kicad_pcb", "kicad_pro", "kicad_dru"] {
            let source = file.deletingPathExtension().appendingPathExtension(ext)
            if fm.fileExists(atPath: source.path) { try fm.copyItem(at: source, to: tmp.appendingPathComponent(source.lastPathComponent)) }
        }
        let copy = tmp.appendingPathComponent(file.lastPathComponent)
        guard try ZoneEditingTests.run("fabrication.py", [copy.path]) != nil else { return nil }
        return Reference(copy.deletingPathExtension().appendingPathExtension("fabrication"))
    }

    /// The port's files of a board, as the reference's options ask for them: by name, the date lines left out
    static func ours(_ file: URL, _ reference: Reference) throws -> (files: [String: String], unsupported: Set<String>) {
        var fab = BoardFabrication()
        fab.version = reference.version
        let board = try fab.read(file)
        var options = BoardPlotOptions()
        options.subtractMaskFromSilk = true
        options.useProtelExtensions = reference.protel
        var files: [String: String] = [:]
        for f in fab.gerbers(board, layers: BoardFabrication.fabricationLayers(board), options: options) { files[f.name] = withoutDates(f.text) }
        for f in fab.drill(board, separate: reference.separate) { files[f.name] = withoutDates(f.text) }
        files[board.baseName + "-positions.csv"] = fab.positions(board)
        return (files, board.unsupported)
    }

    func testFilesAsKiCadWritesThem() throws {
        let env = ProcessInfo.processInfo.environment
        let only = env["FABRICATION_BOARD"]
        let boards = try Self.folders.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .filter { $0.pathExtension == "kicad_pcb" && (only == nil || $0.lastPathComponent.contains(only!)) }
            .sorted { $0.path < $1.path }
        var compared = 0, identical = 0, files = 0, bytes = 0, withoutReference = 0
        var differences: [String] = []
        var notMade: [String: Int] = [:]
        var notMadeBoards = 0
        for file in boards {
            guard let reference = try Self.reference(file) else {
                withoutReference += 1
                continue
            }
            let name = file.deletingPathExtension().lastPathComponent
            let (ours, unsupported) = try Self.ours(file, reference)
            compared += 1
            var different: [String] = []
            for (fileName, theirs) in reference.files.sorted(by: { $0.key < $1.key }) {
                files += 1
                bytes += theirs.utf8.count
                guard let mine = ours[fileName] else {
                    different.append("\(fileName) not written")
                    continue
                }
                if mine != theirs {
                    let a = theirs.split(separator: "\n", omittingEmptySubsequences: false), b = mine.split(separator: "\n", omittingEmptySubsequences: false)
                    let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.count, b.count)
                    different.append("\(fileName) from line \(line + 1) (KiCad's \(a.count) lines, ours \(b.count))")
                    if let keep = env["FABRICATION_KEEP"] {
                        let folder = URL(fileURLWithPath: keep).appendingPathComponent(name)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try theirs.write(to: folder.appendingPathComponent(fileName + ".kicad"), atomically: true, encoding: .utf8)
                        try mine.write(to: folder.appendingPathComponent(fileName + ".ours"), atomically: true, encoding: .utf8)
                    }
                }
            }
            for fileName in ours.keys.sorted() where reference.files[fileName] == nil { different.append("\(fileName) written, not by KiCad") }
            if different.isEmpty {
                identical += 1
            } else if !unsupported.isEmpty {
                // (what the port says it does not write as KiCad does: counted, by what it is)
                notMadeBoards += 1
                for u in unsupported { notMade[u, default: 0] += 1 }
            } else {
                differences.append("\(name): " + different.joined(separator: "; "))
            }
        }
        print("FabricationTests: \(compared) boards, \(files) files of kicad-cli's (\(bytes) bytes); \(identical) boards' files the same to the byte"
              + (notMadeBoards > 0 ? "; \(notMadeBoards) with what the port does not write as KiCad does (\(notMade.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")))" : "")
              + (withoutReference > 0 ? "; \(withoutReference) with no files of KiCad's" : ""))
        if compared == 0 && env["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("no board with kicad-cli's fabrication files") }
        if env["KICAD_BOARD_REFERENCE"] == nil {
            // (the fixtures: all of them, each the same to the byte)
            XCTAssertGreaterThan(compared, 0)
            XCTAssertEqual(identical, compared, "the fixtures' files are KiCad's")
        }
        XCTAssertTrue(differences.isEmpty, "\(differences.count) boards' files differ from kicad-cli's:\n" + differences.prefix(30).joined(separator: "\n"))
    }

    /// A drawing's bytes without the line that says when it was made (an SVG's title, a PDF's /CreationDate: what
    /// differs between two runs of kicad-cli on one board)
    static func drawingWithoutDate(_ data: Data) -> [UInt8] {
        let lines = Array(data).split(separator: 0x0A, omittingEmptySubsequences: false).filter { line in
            let text = String(decoding: line, as: UTF8.self)
            return !(text.hasPrefix("<title>SVG Image created as ") && text.hasSuffix(" </title>")) && !text.hasPrefix("/CreationDate (D:")
        }
        return Array(lines.joined(separator: [0x0A]))
    }

    /// The port's drawings of a board as the reference's options ask for them (fabrication.py's drawings: the
    /// fabrication and assembly drawings, the drill maps as PDF and SVG; the PDFs uncompressed)
    static func ourDrawings(_ file: URL, _ reference: Reference) throws -> (files: [String: [UInt8]], unsupported: Set<String>) {
        var fab = BoardFabrication()
        fab.version = reference.version
        let board = try fab.read(file)
        var files: [String: [UInt8]] = [:]
        var made = fab.drawings(board, compressed: false)
        made += fab.drillMaps(board, separate: reference.separate, format: .pdf, compressed: false)
        made += fab.drillMaps(board, separate: reference.separate, format: .svg)
        for f in made { files[f.name] = drawingWithoutDate(f.data) }
        return (files, board.unsupported)
    }

    /// The drawings for fabrication and assembly as kicad-cli makes them (the PDFs with their streams uncompressed,
    /// as KiCad writes them with DebugPDFWriter set), against the port's (SVGPlotter, PDFPlotter, the drill map), byte
    /// for byte but for the line that says when each was made: their SHA-256 and sizes, which fabrication.py keeps
    func testDrawingsAsKiCadMakesThem() throws {
        let env = ProcessInfo.processInfo.environment
        let only = env["FABRICATION_BOARD"]
        let boards = try Self.folders.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .filter { $0.pathExtension == "kicad_pcb" && (only == nil || $0.lastPathComponent.contains(only!)) }
            .sorted { $0.path < $1.path }
        var compared = 0, identical = 0, files = 0, bytes = 0
        var differences: [String] = []
        var notMade: [String: Int] = [:]
        var notMadeBoards = 0
        for file in boards {
            guard let reference = try Self.reference(file), !reference.drawings.isEmpty else { continue }
            let name = file.deletingPathExtension().lastPathComponent
            let (ours, unsupported) = try Self.ourDrawings(file, reference)
            compared += 1
            var different: [String] = []
            for (fileName, theirs) in reference.drawings.sorted(by: { $0.key < $1.key }) {
                files += 1
                bytes += theirs.bytes
                guard let mine = ours[fileName] else {
                    different.append("\(fileName) not made")
                    continue
                }
                if mine.count != theirs.bytes || SHA256.hex(mine) != theirs.sha256 {
                    different.append("\(fileName) (KiCad's \(theirs.bytes) bytes, ours \(mine.count))")
                    if let keep = env["FABRICATION_KEEP"] {
                        let folder = URL(fileURLWithPath: keep).appendingPathComponent(name)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(mine).write(to: folder.appendingPathComponent(fileName + ".ours"))
                    }
                }
            }
            for fileName in ours.keys.sorted() where reference.drawings[fileName] == nil { different.append("\(fileName) made, not by KiCad") }
            if different.isEmpty {
                identical += 1
            } else if !unsupported.isEmpty {
                notMadeBoards += 1
                for u in unsupported { notMade[u, default: 0] += 1 }
            } else {
                differences.append("\(name): " + different.joined(separator: "; "))
            }
        }
        print("FabricationTests drawings: \(compared) boards, \(files) drawings of kicad-cli's (\(bytes) bytes); \(identical) boards' drawings the same to the byte"
              + (notMadeBoards > 0 ? "; \(notMadeBoards) with what the port does not draw as KiCad does (\(notMade.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")))" : ""))
        if compared == 0 && env["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("no board with kicad-cli's drawings") }
        if env["KICAD_BOARD_REFERENCE"] == nil {
            XCTAssertGreaterThan(compared, 0)
            XCTAssertEqual(identical, compared, "the fixtures' drawings are KiCad's")
        }
        XCTAssertTrue(differences.isEmpty, "\(differences.count) boards' drawings differ from kicad-cli's:\n" + differences.prefix(30).joined(separator: "\n"))
    }

    /// The SHA-256 the drawings are known by (the test's own): FIPS 180-4's examples
    func testSHA256() {
        XCTAssertEqual(SHA256.hex(Array("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex([]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    /// A PDF's streams compressed by the port's deflate (or the system's zlib) are the uncompressed file's once
    /// inflated, its other objects the same: a fixture's fabrication drawing, both ways
    func testCompressedPDF() throws {
        guard let folder = Bundle.module.url(forResource: "fabrication", withExtension: nil, subdirectory: "Fixtures"),
              let file = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter({ $0.pathExtension == "kicad_pcb" }).sorted(by: { $0.path < $1.path }).first else {
            return XCTFail("no fixture board")
        }
        let fab = BoardFabrication()
        let board = try fab.read(file)
        func streams(_ data: Data) -> [[UInt8]] {
            let bytes = Array(data)
            var out: [[UInt8]] = []
            let start = Array(">>\nstream\n".utf8), end = Array("\nendstream\n".utf8)
            var i = 0
            while let s = Self.find(start, in: bytes, from: i), let e = Self.find(end, in: bytes, from: s + start.count) {
                out.append(Array(bytes[(s + start.count)..<e]))
                i = e + end.count
            }
            return out
        }
        let raw = fab.drawings(board, compressed: false).filter { $0.name.hasSuffix(".pdf") }
        let packed = fab.drawings(board, compressed: true).filter { $0.name.hasSuffix(".pdf") }
        XCTAssertEqual(raw.map(\.name), packed.map(\.name))
        for (r, p) in zip(raw, packed) {
            let a = streams(r.data), b = streams(p.data)
            XCTAssertEqual(a.count, b.count, r.name)
            XCTAssertGreaterThan(a.count, 0)
            for (x, y) in zip(a, b) { XCTAssertEqual(Inflate.zlib(y), x, r.name) }
            XCTAssertLessThan(p.data.count, r.data.count, r.name)
        }
        // (the port's own deflate, where the system's zlib is not reached: what it makes inflates back)
        let text = Array(String(repeating: "0.784314 0.203922 0.203922 rg 41102.4 62995 l ", count: 200).utf8) + Array(0...255)
        XCTAssertEqual(Inflate.zlib(Deflate.ownZlib(text)), text)
        XCTAssertEqual(Inflate.zlib(Deflate.ownZlib([])), [])
    }

    static func find(_ needle: [UInt8], in hay: [UInt8], from: Int) -> Int? {
        guard needle.count <= hay.count else { return nil }
        var i = from
        while i + needle.count <= hay.count {
            if hay[i] == needle[0] && Array(hay[i..<(i + needle.count)]) == needle { return i }
            i += 1
        }
        return nil
    }

    /// Both engines' packages have the same files: kicad-cli's (KiCadFabrication.package, without the STEP model and
    /// the picture) and the port's (BoardFabrication.package), the drill maps among the drill files and the drawings
    /// by the same names
    func testBothEnginesMakeTheSameFiles() throws {
        guard let kicad = KiCadInstallation.find(), kicad.major >= 10 else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { XCTFail("no KiCad 10") }
            return
        }
        guard let folder = Bundle.module.url(forResource: "fabrication", withExtension: nil, subdirectory: "Fixtures"),
              let source = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter({ $0.pathExtension == "kicad_pcb" }).sorted(by: { $0.path < $1.path }).first else {
            return XCTFail("no fixture board")
        }
        let fm = FileManager.default
        let out = fm.temporaryDirectory.appendingPathComponent("jspice-engines-" + UUID().uuidString)
        defer { try? fm.removeItem(at: out) }
        // (kicad-cli on a copy of the board, with its project and rules, which it may leave settings beside)
        let copies = out.appendingPathComponent("board")
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        for ext in ["kicad_pcb", "kicad_pro", "kicad_dru"] {
            let f = source.deletingPathExtension().appendingPathExtension(ext)
            if fm.fileExists(atPath: f.path) { try fm.copyItem(at: f, to: copies.appendingPathComponent(f.lastPathComponent)) }
        }
        let file = copies.appendingPathComponent(source.lastPathComponent)
        for maker in [KiCadFabrication.Maker.generic, .jlcpcb] {
            let theirs = try KiCadFabrication(installation: kicad).package(file, into: out.appendingPathComponent("kicad-\(maker)"),
                                                                           maker: maker, step: false, render: false)
            let ours = try BoardFabrication().package(file, into: out.appendingPathComponent("port-\(maker)"), maker: maker).package
            XCTAssertEqual(ours.drill.map(\.lastPathComponent), theirs.drill.map(\.lastPathComponent), "\(maker)")
            XCTAssertEqual(ours.gerbers.map(\.lastPathComponent), theirs.gerbers.map(\.lastPathComponent), "\(maker)")
            XCTAssertEqual(ours.drawings.map(\.lastPathComponent).sorted(), theirs.drawings.map(\.lastPathComponent).sorted(), "\(maker)")
            XCTAssertEqual(theirs.drawings.count, 5)
            XCTAssertTrue(theirs.drill.contains { $0.lastPathComponent.hasSuffix("-drl_map.pdf") })
        }
    }

    /// A Gerber file's project id is made of the board file's name (GbrMakeProjectGUIDfromString), as kicad-cli wrote
    /// it of Fixtures/boards/random-2-15.kicad_pcb
    func testProjectGUID() {
        XCTAssertEqual(GerberPlotter.projectGUID("random-2-15.kicad_pcb"), "72616e64-6f6d-42d3-922d-31352e6b6963")
        XCTAssertEqual(GerberPlotter.projectGUID("a.kicad_pcb"), "612e6b69-6361-4645-9f70-636258585858")
    }

    /// The object attributes' texts: what a Gerber file reserves written as \\uXXXX, and what is not ASCII
    func testAttributeStrings() {
        XCTAssertEqual(GerberPlotter.formatString("V,CC*%\\"), "V\\u002CCC\\u002A\\u0025\\u005C")
        XCTAssertEqual(GerberPlotter.formatString("µ"), "\\u00B5")
        XCTAssertEqual(GerberPlotter.formatString("\"quoted, kept\""), "\"quoted, kept\"")
    }

    /// References in the position file's order (StrNumCmp): their numbers as numbers
    func testReferenceOrder() {
        XCTAssertEqual(PlaceFile.strNumCmp("R2", "R10"), -1)
        XCTAssertEqual(PlaceFile.strNumCmp("R10", "R2"), 1)
        XCTAssertEqual(PlaceFile.strNumCmp("C1", "R1"), -1)
        XCTAssertEqual(PlaceFile.strNumCmp("U1", "U1"), 0)
        XCTAssertEqual(PlaceFile.strNumCmp("U1", "U1A"), -1)
    }

    /// The package for a board house, made without KiCad: the Gerbers and drill files with their maps in a folder of
    /// their own, the drawings in another, the position file and the bill of materials, as each maker asks for them
    func testPackage() throws {
        guard let folder = Bundle.module.url(forResource: "fabrication", withExtension: nil, subdirectory: "Fixtures"),
              let file = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter({ $0.pathExtension == "kicad_pcb" }).sorted(by: { $0.path < $1.path }).first else {
            return XCTFail("no fixture board")
        }
        let fm = FileManager.default
        let out = fm.temporaryDirectory.appendingPathComponent("jspice-package-" + UUID().uuidString)
        defer { try? fm.removeItem(at: out) }
        let board = try KiCadBoard.read(file)
        let bom = KiCadFabrication.bom(board)
        let generic = try BoardFabrication().package(file, into: out.appendingPathComponent("generic"), maker: .generic, bom: bom)
        XCTAssertEqual(generic.unsupported, [])
        let copper = KiCadConnectivity(board).copperLayers.count
        // (a file for each layer asked for, and the job file)
        XCTAssertEqual(generic.package.gerbers.count, copper + 7 + 1)
        XCTAssertTrue(generic.package.gerbers.allSatisfy { ["gbr", "gbrjob"].contains($0.pathExtension) })
        XCTAssertTrue(generic.package.drill.contains { $0.lastPathComponent.hasSuffix("-PTH.drl") })
        XCTAssertTrue(generic.package.drill.contains { $0.lastPathComponent.hasSuffix("-NPTH.drl") })
        XCTAssertTrue(generic.package.drill.contains { $0.lastPathComponent.hasSuffix("-PTH-drl_map.pdf") })
        XCTAssertEqual(generic.package.drawings.map(\.lastPathComponent).sorted(),
                       ["assembly-back.pdf", "assembly-back.svg", "assembly-front.pdf", "assembly-front.svg", "fabrication.pdf"]
                        .map { file.deletingPathExtension().lastPathComponent + "-" + $0 })
        XCTAssertTrue(generic.package.drawings.allSatisfy { fm.fileExists(atPath: $0.path) })
        XCTAssertNotNil(generic.package.drc)
        XCTAssertNil(generic.package.step)
        XCTAssertNil(generic.package.render)
        let positions = try String(contentsOf: try XCTUnwrap(generic.package.positions), encoding: .utf8)
        XCTAssertTrue(positions.hasPrefix("Ref,Val,Package,PosX,PosY,Rot,Side\n"))
        let jlc = try BoardFabrication().package(file, into: out.appendingPathComponent("jlcpcb"), maker: .jlcpcb, bom: bom)
        XCTAssertTrue(jlc.package.gerbers.contains { $0.pathExtension == "gtl" })
        XCTAssertTrue(jlc.package.gerbers.contains { $0.pathExtension == "gm1" })
        XCTAssertEqual(jlc.package.drill.filter { !$0.lastPathComponent.contains("-in") && !$0.lastPathComponent.contains("front-") }.map(\.lastPathComponent),
                       [file.deletingPathExtension().lastPathComponent + "-drl_map.pdf", file.deletingPathExtension().lastPathComponent + ".drl"])
        let cpl = try String(contentsOf: try XCTUnwrap(jlc.package.positions), encoding: .utf8)
        XCTAssertTrue(cpl.hasPrefix("Designator,Mid X,Mid Y,Layer,Rotation\n"))
        if !bom.isEmpty {
            let text = try String(contentsOf: try XCTUnwrap(jlc.package.bom), encoding: .utf8)
            XCTAssertTrue(text.hasPrefix("Comment,Designator,Footprint,LCSC Part #\n"))
        }
        if let zip = generic.package.zip { XCTAssertTrue(fm.fileExists(atPath: zip.path)) }
    }
}

/// SHA-256 (FIPS 180-4), for the drawings' digests
enum SHA256 {
    static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
        0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
        0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    static func hex(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in (0..<8).reversed() { data.append(UInt8((bitLength >> (UInt64(i) * 8)) & 0xFF)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + 4 * i
                w[i] = UInt32(data[j]) << 24 | UInt32(data[j + 1]) << 16 | UInt32(data[j + 2]) << 8 | UInt32(data[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
            }
            h = [h[0] &+ a, h[1] &+ b, h[2] &+ c, h[3] &+ d, h[4] &+ e, h[5] &+ f, h[6] &+ g, h[7] &+ hh]
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

/// An inflater of zlib streams (RFC 1950 and 1951: stored, fixed and dynamic Huffman blocks), for the PDFs' streams;
/// nil for a stream that is not one
enum Inflate {
    static func zlib(_ data: [UInt8]) -> [UInt8]? {
        guard data.count >= 6, (UInt16(data[0]) << 8 | UInt16(data[1])) % 31 == 0, data[0] & 0x0F == 8 else { return nil }
        var pos = 2, bit = 0
        func bits(_ n: Int) -> Int? {
            var v = 0
            for k in 0..<n {
                guard pos < data.count else { return nil }
                if (data[pos] >> UInt8(bit)) & 1 == 1 { v |= 1 << k }
                bit += 1
                if bit == 8 { bit = 0; pos += 1 }
            }
            return v
        }
        /// A Huffman table of code lengths: codes by (length, code)
        func table(_ lengths: [Int]) -> [Int: Int] {
            var count = [Int](repeating: 0, count: 16)
            for l in lengths where l > 0 { count[l] += 1 }
            var next = [Int](repeating: 0, count: 16)
            var code = 0
            for l in 1..<16 {
                code = (code + count[l - 1]) << 1
                next[l] = code
            }
            var t: [Int: Int] = [:]
            for (symbol, l) in lengths.enumerated() where l > 0 {
                t[l << 16 | next[l]] = symbol
                next[l] += 1
            }
            return t
        }
        func decode(_ t: [Int: Int]) -> Int? {
            var code = 0
            for l in 1..<16 {
                guard let b = bits(1) else { return nil }
                code = code << 1 | b
                if let s = t[l << 16 | code] { return s }
            }
            return nil
        }
        let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
                        6145, 8193, 12289, 16385, 24577]
        let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
        var out: [UInt8] = []
        var last = 0
        repeat {
            guard let final = bits(1), let type = bits(2) else { return nil }
            last = final
            if type == 0 {
                if bit != 0 { bit = 0; pos += 1 }
                guard pos + 4 <= data.count else { return nil }
                let len = Int(data[pos]) | Int(data[pos + 1]) << 8
                pos += 4
                guard pos + len <= data.count else { return nil }
                out += data[pos..<(pos + len)]
                pos += len
                continue
            }
            var lit: [Int: Int], dist: [Int: Int]
            if type == 1 {
                lit = table((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
                dist = table([Int](repeating: 5, count: 30))
            } else if type == 2 {
                guard let hlit = bits(5), let hdist = bits(5), let hclen = bits(4) else { return nil }
                let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<(hclen + 4) { guard let v = bits(3) else { return nil }; cl[order[i]] = v }
                let clt = table(cl)
                var lengths: [Int] = []
                while lengths.count < hlit + 257 + hdist + 1 {
                    guard let s = decode(clt) else { return nil }
                    switch s {
                    case 0...15: lengths.append(s)
                    case 16: guard let p = lengths.last, let r = bits(2) else { return nil }; lengths += [Int](repeating: p, count: 3 + r)
                    case 17: guard let r = bits(3) else { return nil }; lengths += [Int](repeating: 0, count: 3 + r)
                    default: guard let r = bits(7) else { return nil }; lengths += [Int](repeating: 0, count: 11 + r)
                    }
                }
                lit = table(Array(lengths[0..<(hlit + 257)]))
                dist = table(Array(lengths[(hlit + 257)...]))
            } else {
                return nil
            }
            while true {
                guard let s = decode(lit) else { return nil }
                if s < 256 { out.append(UInt8(s)); continue }
                if s == 256 { break }
                let li = s - 257
                guard li < lengthBase.count, let le = bits(lengthExtra[li]), let d = decode(dist), d < distBase.count,
                      let de = bits(distExtra[d]) else { return nil }
                let length = lengthBase[li] + le, distance = distBase[d] + de
                guard distance <= out.count else { return nil }
                for _ in 0..<length { out.append(out[out.count - distance]) }
            }
        } while last == 0
        if bit != 0 { pos += 1 }
        guard pos + 4 <= data.count else { return nil }
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in out { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let adler = UInt32(data[pos]) << 24 | UInt32(data[pos + 1]) << 16 | UInt32(data[pos + 2]) << 8 | UInt32(data[pos + 3])
        return adler == (b << 16 | a) ? out : nil
    }
}
