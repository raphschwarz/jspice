import Foundation
import XCTest
import KiCadKit
@testable import KiCadRouter

/// The port's transmission line calculations against KiCad's own code: tools/kicad-reference/build.sh compiles
/// KiCad 10.0.8's transmission line classes into kicad-transline, which runs random lines of every kind (microstrip,
/// coupled microstrips, stripline, coupled striplines, coplanar waveguide with and without a ground plane) as KiCad's
/// PCB Calculator runs them, analysed and synthesised, and random tracks and differential pairs as the Board Setup's
/// Tuning Profiles page works out their width, gap or delay. The port, given the same numbers, must write the same
/// fields, give the same result lines and mark the same fields, each number to the last bit of its double.
/// Fixtures/kicad-transline.json has 60 cases of each kind; KICAD_TRANSLINE_REFERENCE names another such file, a
/// larger one say (CI's has 2000 of each).
///
/// The bits are the same where the arithmetic and the math library are the reference's: on Linux, where both are
/// glibc's, and where CI builds KiCad's code. Elsewhere (macOS's libm) pow, exp, log and the hyperbolic functions may
/// differ in their last bit, which a synthesis' rounds of Newton's method can carry anywhere (one round more or
/// fewer), so the two comparisons are made on Linux only.
final class TranslineTests: XCTestCase {
    /// Whether the math library is the reference's (glibc)
    static var sameMathLibrary: Bool {
        #if os(Linux)
        return true
        #else
        return false
        #endif
    }

    static func reference() throws -> [[String: Any]] {
        let url = ProcessInfo.processInfo.environment["KICAD_TRANSLINE_REFERENCE"].map(URL.init(fileURLWithPath:))
            ?? Bundle.module.url(forResource: "kicad-transline", withExtension: "json", subdirectory: "Fixtures")
        let data = try Data(contentsOf: try XCTUnwrap(url, "the reference is missing"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    static func double(_ any: Any?) -> Double? {
        (any as? String).flatMap { UInt64($0, radix: 16) }.map(Double.init(bitPattern:))
    }

    static let parameters = Dictionary(uniqueKeysWithValues: TranslineParameter.allCases.map { ("\($0)", $0) })

    /// Whether the port's number is KiCad's: the same bits (or both no number)
    static func same(_ ours: Double, _ theirs: Double) -> Bool {
        ours.bitPattern == theirs.bitPattern || (ours.isNaN && theirs.isNaN)
    }

    /// How far a number is off, as a fraction of KiCad's
    static func off(_ ours: Double, _ theirs: Double) -> Double {
        if ours.bitPattern == theirs.bitPattern || (ours.isNaN && theirs.isNaN) || ours == theirs { return 0 }
        if !ours.isFinite || !theirs.isFinite { return .infinity }
        return abs(ours - theirs) / max(abs(ours), abs(theirs))
    }

    func testLinesAsThePCBCalculatorRunsThem() throws {
        try XCTSkipUnless(Self.sameMathLibrary, "KiCad's numbers are compared bit for bit where the math library is the reference's, on Linux")
        var checked = 0, numbers = 0, hangs = 0
        var worst = 0.0
        var byKind: [String: Int] = [:]
        var differences: [String] = []
        for c in try Self.reference() {
            guard let name = c["line"] as? String, let kind = PCBCalculatorLine.Kind(rawValue: name) else { continue }
            let op = c["op"] as? String ?? ""
            let gap = c["gap"] as? Bool ?? false
            var line = PCBCalculatorLine(kind)
            for (key, value) in c["fields"] as? [String: Any] ?? [:] {
                guard let p = Self.parameters[key], let v = Self.double(value) else { return XCTFail("a field of the reference: \(key)") }
                line.properties[p] = v
            }
            if op == "synthesize" { line.synthesize(gap: gap) } else { line.analyze() }
            // (a line KiCad never came to the end of: the port has come to its own end, which is all there is to say)
            if c["hang"] as? Bool == true {
                hangs += 1
                continue
            }
            checked += 1
            byKind["\(name) \(op)", default: 0] += 1
            let label = "\(name) \(op)\(gap ? " (gap)" : "") #\(checked)"
            for (key, value) in c["written"] as? [String: Any] ?? [:] {
                guard let p = Self.parameters[key], let theirs = Self.double(value) else { continue }
                let ours = line.properties[p] ?? .nan
                numbers += 1
                worst = max(worst, Self.off(ours, theirs))
                if !Self.same(ours, theirs) { differences.append("\(label): \(key) \(ours) for KiCad's \(theirs)") }
            }
            let results = (c["results"] as? [Any] ?? []).compactMap(Self.double)
            if results.count != line.results.count {
                differences.append("\(label): \(line.results.count) result lines for KiCad's \(results.count)")
            } else {
                for (i, theirs) in results.enumerated() {
                    numbers += 1
                    worst = max(worst, Self.off(line.results[i], theirs))
                    if !Self.same(line.results[i], theirs) {
                        differences.append("\(label): result \(i) \(line.results[i]) for KiCad's \(theirs)")
                    }
                }
            }
            var levels: [String: Int] = [:]
            for (p, s) in line.status where PCBCalculatorLine.dialog.contains(p) { levels["\(p)"] = s.rawValue }
            let theirs = (c["levels"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
            if levels != theirs { differences.append("\(label): fields marked \(levels.sorted { $0.key < $1.key }) for KiCad's \(theirs.sorted { $0.key < $1.key })") }
        }
        print("TranslineTests: \(checked) lines as the PCB Calculator runs them (\(byKind.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))), \(numbers) numbers, the furthest off by \(worst) of itself; \(hangs) KiCad did not end")
        XCTAssertGreaterThan(checked, 0)
        XCTAssert(differences.isEmpty, "\(differences.count) differences from KiCad's transmission lines:\n" + differences.prefix(30).joined(separator: "\n"))
    }

    func testWidthsAsTheTuningProfilesPageWorksThemOut() throws {
        try XCTSkipUnless(Self.sameMathLibrary, "KiCad's numbers are compared bit for bit where the math library is the reference's, on Linux")
        var checked = 0, numbers = 0, hangs = 0
        var worst = 0.0
        var byKind: [String: Int] = [:]
        var differences: [String] = []
        for c in try Self.reference() {
            guard let name = c["profile"] as? String else { continue }
            if c["hang"] as? Bool == true {
                hangs += 1
                continue
            }
            var board = TrackImpedance.BoardParameters()
            board.dielectricConstant = try XCTUnwrap(Self.double(c["er"]))
            board.topDielectricLayerThickness = try XCTUnwrap(Self.double(c["top"]))
            board.bottomDielectricLayerThickness = try XCTUnwrap(Self.double(c["bottom"]))
            board.signalLayerThickness = try XCTUnwrap(Self.double(c["signal"]))
            board.lossTangent = try XCTUnwrap(Self.double(c["lossTangent"]))
            let targetZ = try XCTUnwrap(Self.double(c["targetZ"]))
            let width = (c["width"] as? NSNumber)?.intValue ?? 0
            let gap = (c["gap"] as? NSNumber)?.intValue ?? 0
            let calculation: TrackImpedance.Calculation
            switch c["calculation"] as? String {
            case "width": calculation = .width
            case "gap": calculation = .gap
            default: calculation = .delay
            }
            let microstrip = name == "microstrip" || name == "coupledMicrostrip"
            let results: [TranslineParameter: TranslineResult]
            if name == "microstrip" || name == "stripline" {
                results = TrackImpedance.singleResults(microstrip: microstrip, board: board, targetZ: targetZ, calculation: calculation,
                                                       width: width)
            } else {
                results = TrackImpedance.differentialResults(
                    microstrip: microstrip, board: board, targetZ: targetZ, calculation: calculation,
                    width: calculation == .width ? 0.0 : Double(width) / 1e6 / 1000.0,
                    gap: calculation == .gap ? 0.0 : Double(gap) / 1e6 / 1000.0)
            }
            checked += 1
            byKind["\(name) \(c["calculation"] as? String ?? "")", default: 0] += 1
            for (key, value) in c["results"] as? [String: Any] ?? [:] {
                guard let p = Self.parameters[key], let r = value as? [String: Any], let theirs = Self.double(r["value"]) else { continue }
                let status = (r["status"] as? NSNumber)?.intValue ?? 0
                // (a result KiCad's calculation does not give is written as nothing)
                let ours = results[p] ?? TranslineResult(0.0)
                numbers += 1
                worst = max(worst, Self.off(ours.value, theirs))
                if !Self.same(ours.value, theirs) || ours.status.rawValue != status {
                    differences.append("\(name) \(calculation) #\(checked): \(key) \(ours.value) (\(ours.status)) for KiCad's \(theirs) (\(status))")
                }
            }
        }
        print("TranslineTests: \(checked) tracks and pairs as the Tuning Profiles page works them out (\(byKind.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))), \(numbers) numbers, the furthest off by \(worst) of itself; \(hangs) KiCad did not end")
        XCTAssertGreaterThan(checked, 0)
        XCTAssert(differences.isEmpty, "\(differences.count) differences from KiCad's calculations:\n" + differences.prefix(30).joined(separator: "\n"))
    }

    /// The width for an impedance from a board's own stackup: the page's reading of the stackup (the dielectrics
    /// between a layer and its reference planes, their permittivity and loss by thickness) on a four layer board,
    /// and the widths then synthesised analysed back to the impedance asked for
    func testWidthFromAStackup() throws {
        // F.Cu 35 µm, prepreg 0.2 mm of 4.2, In1.Cu, core 1.0 mm of 4.6 in two sublayers, In2.Cu, prepreg, B.Cu
        func copper(_ name: String) -> BoardStackup.Item {
            var item = BoardStackup.Item(.copper)
            item.layer = name
            return item
        }
        func dielectric(_ subs: [(Int, Double, Double)]) -> BoardStackup.Item {
            var item = BoardStackup.Item(.dielectric)
            item.sublayers = subs.map { s in
                var sub = BoardStackup.Sublayer()
                (sub.thickness, sub.epsilonR, sub.lossTangent) = s
                return sub
            }
            return item
        }
        var mask = BoardStackup.Item(.solderMask)
        mask.layer = "F.Mask"
        let stackup = BoardStackup(items: [mask, copper("F.Cu"), dielectric([(200_000, 4.2, 0.02)]), copper("In1.Cu"),
                                           dielectric([(400_000, 4.6, 0.01), (600_000, 4.4, 0.03)]), copper("In2.Cu"),
                                           dielectric([(200_000, 4.2, 0.02)]), copper("B.Cu")])

        // the microstrip's dielectric: the prepreg under F.Cu
        let front = try TrackImpedance.boardParameters(stackup, layer: "F.Cu")
        XCTAssertEqual(front.topDielectricLayerThickness, 0.0002, accuracy: 1e-12)
        XCTAssertEqual(front.dielectricConstant, 4.2, accuracy: 1e-12)
        XCTAssertEqual(front.signalLayerThickness, 0.000035, accuracy: 1e-12)
        // over In2.Cu instead: the prepreg and the core's sublayers, averaged by thickness
        let far = try TrackImpedance.boardParameters(stackup, layer: "F.Cu", bottom: "In2.Cu")
        XCTAssertEqual(far.topDielectricLayerThickness, 0.0012, accuracy: 1e-12)
        XCTAssertEqual(far.dielectricConstant, (0.2 * 4.2 + 0.4 * 4.6 + 0.6 * 4.4) / 1.2, accuracy: 1e-12)
        XCTAssertEqual(far.lossTangent, (0.2 * 0.02 + 0.4 * 0.01 + 0.6 * 0.03) / 1.2, accuracy: 1e-12)
        // the stripline's: the prepreg above In1.Cu, the core below
        let inner = try TrackImpedance.boardParameters(stackup, layer: "In1.Cu")
        XCTAssertEqual(inner.topDielectricLayerThickness, 0.0002, accuracy: 1e-12)
        XCTAssertEqual(inner.bottomDielectricLayerThickness, 0.001, accuracy: 1e-12)
        XCTAssertEqual(inner.dielectricConstant, (0.2 * 4.2 + 0.4 * 4.6 + 0.6 * 4.4) / 1.2, accuracy: 1e-12)

        // the widths, analysed back
        let w50 = try TrackImpedance.width(stackup: stackup, layer: "F.Cu", targetZ: 50)
        let back = TrackImpedance.singleResults(microstrip: true, board: w50.board, targetZ: 50, calculation: .delay, width: w50.width)
        // (the width is cut to a whole nanometre, so the impedance is the one asked for to a few thousandths of an ohm)
        XCTAssertEqual(back[.physWidth]?.value ?? 0, Double(w50.width) / 1e9, accuracy: 1e-12)
        XCTAssertGreaterThan(w50.width, 100_000)
        XCTAssertLessThan(w50.width, 1_000_000)

        let s50 = try TrackImpedance.width(stackup: stackup, layer: "In1.Cu", targetZ: 50)
        let strip = Stripline()
        strip[.skinDepth] = 1
        strip[.epsilonR] = s50.board.dielectricConstant
        strip[.t] = s50.board.signalLayerThickness
        strip[.striplineA] = s50.board.topDielectricLayerThickness
        strip[.h] = s50.board.topDielectricLayerThickness + s50.board.signalLayerThickness + s50.board.bottomDielectricLayerThickness
        strip[.physLen] = 1
        strip[.frequency] = 1e9
        strip[.sigma] = 1.0 / TrackImpedance.rho
        strip[.muRC] = 1
        strip[.physWidth] = Double(s50.width) / 1e9
        strip.analyse()
        XCTAssertEqual(strip[.z0], 50, accuracy: 0.01)

        // a pair's width at a gap, then its gap at that width: the gap it was given
        let pair = try TrackImpedance.differentialPair(stackup: stackup, layer: "F.Cu", targetZ: 100, calculation: .width, gap: 200_000)
        let again = try TrackImpedance.differentialPair(stackup: stackup, layer: "F.Cu", targetZ: 100, calculation: .gap, width: pair.width)
        XCTAssertEqual(Double(again.gap), 200_000, accuracy: 200)
        let innerPair = try TrackImpedance.differentialPair(stackup: stackup, layer: "In2.Cu", targetZ: 100, calculation: .width, gap: 200_000)
        XCTAssertGreaterThan(innerPair.width, 0)

        // what the page refuses, in its words
        XCTAssertThrowsError(try TrackImpedance.width(stackup: stackup, layer: "F.Cu", targetZ: 0)) {
            XCTAssertEqual(($0 as? TrackImpedance.Failure)?.message, "Target impedance must be greater than 0")
        }
        XCTAssertThrowsError(try TrackImpedance.width(stackup: stackup, layer: "In1.Cu", top: "In2.Cu", targetZ: 50)) {
            XCTAssertEqual(($0 as? TrackImpedance.Failure)?.message, "Top reference layer must be above signal layer in board stackup")
        }
        XCTAssertThrowsError(try TrackImpedance.differentialPair(stackup: stackup, layer: "F.Cu", targetZ: 100, calculation: .width)) {
            XCTAssertEqual(($0 as? TrackImpedance.Failure)?.message, "Diff pair gap must be greater than 0 to calculate width")
        }
        // a two layer board's default stackup: a microstrip over the back layer
        let two = BoardStackup.defaultStackup(nil, activeCopperLayers: 2)
        let w2 = try TrackImpedance.width(stackup: two, layer: "F.Cu", targetZ: 50)
        XCTAssertGreaterThan(w2.width, 1_000_000)
    }

    /// A width for an impedance, and a pair's width at a gap, worked out from a four layer board's stackup and applied
    /// to its Default net class: KiCad's pcbnew reads the class's track width and its differential pair width and
    /// gap from the project as they were applied (tools/kicad-reference/fablimits.py; JSPICE_REQUIRE_KICAD: fail
    /// without KiCad's pcbnew module and kicad-cli)
    func testKiCadReadsTheSizesApplied() throws {
        let board = KiCadProject.newBoard(title: "impedance", date: Date(timeIntervalSince1970: 0), copperLayers: 4)
        KiCadProject.addOutline(board, KiCadBox(minX: 0, minY: 0, maxX: 40, maxY: 30))
        let stackup = BoardEditing(board: board, project: nil).impedanceStackup
        XCTAssertEqual(stackup.items.filter { $0.kind == .copper }.compactMap(\.layer), ["F.Cu", "In1.Cu", "In2.Cu", "B.Cu"])
        let single = try TrackImpedance.width(stackup: stackup, layer: "F.Cu", targetZ: 50)
        let pair = try TrackImpedance.differentialPair(stackup: stackup, layer: "In1.Cu", targetZ: 100, calculation: .width, gap: 150_000)
        XCTAssertEqual(pair.gap, 150_000)

        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(KiCadProject.projectFile(name: "impedance").utf8)) as? [String: Any])
        var netClass = try XCTUnwrap(KiCadProject.netClasses(in: project).first { $0.name == "Default" })
        netClass.trackWidth = Double(single.width) / 1e6
        KiCadProject.setNetClass(netClass, in: &project)
        KiCadProject.setDiffPair(width: Double(pair.width) / 1e6, gap: Double(pair.gap) / 1e6, ofNetClass: "Default", in: &project)
        XCTAssertEqual(KiCadProject.diffPair(ofNetClass: "Default", in: project).width, Double(pair.width) / 1e6)
        XCTAssertEqual(KiCadProject.diffPair(ofNetClass: "Default", in: project).gap, 0.15)
        XCTAssertEqual(KiCadProject.diffPair(ofNetClass: "Other", in: project).gap, 0.25)
        // a class the project has not yet: added, with the pair's sizes
        var other = project
        KiCadProject.setDiffPair(width: 0.11, gap: 0.19, ofNetClass: "USB", in: &other)
        XCTAssertEqual(KiCadProject.diffPair(ofNetClass: "USB", in: other).width, 0.11)
        XCTAssertEqual(KiCadProject.netClasses(in: other).map(\.name), ["Default", "USB"])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-impedance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("impedance.kicad_pcb")
        try FabricationLimitsTests.write(board, project, rules: nil, to: file)
        guard let read = try FabricationLimitsTests.kicadChecks([file]) else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { return XCTFail("KiCad 10's pcbnew and kicad-cli are needed") }
            throw XCTSkip("KiCad's pcbnew module or kicad-cli is not installed")
        }
        let kicad = try XCTUnwrap((read[file.path] as? [String: Any])?["defaultNetClass"] as? [String: Any])
        XCTAssertEqual((kicad["trackWidth"] as? NSNumber)?.intValue, single.width)
        XCTAssertEqual((kicad["diffPairWidth"] as? NSNumber)?.intValue, pair.width)
        XCTAssertEqual((kicad["diffPairGap"] as? NSNumber)?.intValue, pair.gap)
        XCTAssertEqual((read[file.path] as? [String: Any])?["copperLayers"] as? [String], ["F.Cu", "In1.Cu", "In2.Cu", "B.Cu"])
    }
}
