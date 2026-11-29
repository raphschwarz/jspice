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
/// counted. FABRICATION_BOARD keeps to the boards whose names contain it; FABRICATION_KEEP names a folder to write the
/// files that differ to.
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

        init?(_ url: URL) {
            guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [String: String] else { return nil }
            version = json["version"] as? String ?? ""
            protel = json["protel"] as? Bool ?? false
            separate = json["separate"] as? Bool ?? true
            self.files = files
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

    /// The package for a board house, made without KiCad: the Gerbers and drill files in a folder of their own, the
    /// position file and the bill of materials, as each maker asks for them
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
        XCTAssertNotNil(generic.package.drc)
        XCTAssertNil(generic.package.step)
        XCTAssertNil(generic.package.render)
        let positions = try String(contentsOf: try XCTUnwrap(generic.package.positions), encoding: .utf8)
        XCTAssertTrue(positions.hasPrefix("Ref,Val,Package,PosX,PosY,Rot,Side\n"))
        let jlc = try BoardFabrication().package(file, into: out.appendingPathComponent("jlcpcb"), maker: .jlcpcb, bom: bom)
        XCTAssertTrue(jlc.package.gerbers.contains { $0.pathExtension == "gtl" })
        XCTAssertTrue(jlc.package.gerbers.contains { $0.pathExtension == "gm1" })
        XCTAssertEqual(jlc.package.drill.filter { !$0.lastPathComponent.contains("-in") && !$0.lastPathComponent.contains("front-") }.map(\.lastPathComponent),
                       [file.deletingPathExtension().lastPathComponent + ".drl"])
        let cpl = try String(contentsOf: try XCTUnwrap(jlc.package.positions), encoding: .utf8)
        XCTAssertTrue(cpl.hasPrefix("Designator,Mid X,Mid Y,Layer,Rotation\n"))
        if !bom.isEmpty {
            let text = try String(contentsOf: try XCTUnwrap(jlc.package.bom), encoding: .utf8)
            XCTAssertTrue(text.hasPrefix("Comment,Designator,Footprint,LCSC Part #\n"))
        }
        if let zip = generic.package.zip { XCTAssertTrue(fm.fileExists(atPath: zip.path)) }
    }
}
