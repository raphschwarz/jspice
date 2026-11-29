import Foundation
import XCTest
import KiCadKit
@testable import KiCadRouter

/// The board houses' limits as design rules (KiCadKit's FabricationLimits): what they are and where they are from,
/// how they are applied to a board's project and rules file, and, against KiCad itself, that KiCad holds what was
/// applied and finds what breaks it.
///
/// Against KiCad (tools/kicad-reference/fablimits.py, with KiCad 10's pcbnew module and kicad-cli;
/// JSPICE_REQUIRE_KICAD: fail without them):
/// - each service's limits applied to a new project: KiCad's pcbnew reads the same constraints from the project
///   (board.GetDesignSettings()), and on a board with, for each limit, something made to break it by `margin`,
///   kicad-cli's design rules check, with the rules file the port wrote beside the board, finds each (so it took
///   every rule of the file), and the port's check finds what kicad-cli's finds, in its words;
/// - each limit on its own (a project of no other constraints, a rules file of that rule alone): of two boards, one
///   with something `margin` on the wrong side of the limit and one with it `margin` on the right side, kicad-cli's
///   check finds a violation of the limit's kind on the first and none on the second, and the port's check agrees
///   with it on both.
final class FabricationLimitsTests: XCTestCase {
    /// How far from a limit the boards are made: two microns under it, and two over
    static let margin = 0.002

    static var all: [FabricationLimits] {
        KiCadFabrication.Maker.allCases.flatMap(\.services)
    }

    // MARK: - What the limits are, and how they are applied

    func testEveryLimitHasItsSource() throws {
        XCTAssertTrue(KiCadFabrication.Maker.generic.services.isEmpty)
        for maker in [KiCadFabrication.Maker.jlcpcb, .pcbway, .oshpark] { XCTAssertFalse(maker.services.isEmpty, maker.title) }
        let hosts: [KiCadFabrication.Maker: [String]] = [.jlcpcb: ["jlcpcb.com"], .pcbway: ["www.pcbway.com", "pcbwayfile.s3.us-west-2.amazonaws.com"],
                                                         .oshpark: ["docs.oshpark.com"]]
        var count = 0
        for service in Self.all {
            XCTAssertEqual(Set(service.limits.map(\.id)).count, service.limits.count, "\(service.id): its limits' names")
            XCTAssertNotNil(service.maker.service(copperLayers: service.copperLayers.lowerBound))
            for limit in service.limits {
                count += 1
                let what = "\(service.id) \(limit.id)"
                XCTAssertGreaterThan(limit.millimetres, 0, what)
                XCTAssertFalse(limit.statement.isEmpty, what)
                // its source: a page of the house's own, and the day it was fetched
                let url = try XCTUnwrap(URL(string: limit.source.url), what)
                XCTAssertEqual(url.scheme, "https", what)
                XCTAssertTrue(hosts[service.maker]?.contains(url.host ?? "") ?? false, "\(what): \(limit.source.url)")
                XCTAssertNotNil(limit.source.fetched.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression), what)
                // a constraint KiCad's Board Setup has, or a rule
                XCTAssertTrue((limit.constraint != nil) != (limit.rule != nil), what)
                if let key = limit.constraint { XCTAssertNotNil(FabricationLimits.kicadDefaults[key], what) }
                XCTAssertFalse(FabricationLimits.violationTypes(of: limit.constraint ?? limit.rule?.constraint ?? "").isEmpty, what)
            }
            // its rules file: as KiCad's Custom Rules page takes it, nothing to say against it
            let text = service.designRules(applyingTo: nil)
            let board = KiCadProject.newBoard(title: "limits", copperLayers: 4)
            let messages = DesignRulesCheck.check(text, board: board)
            XCTAssertTrue(messages.filter { $0.severity != .info }.isEmpty, "\(service.id): \(messages)")
            XCTAssertTrue(BoardDRC(board: board, project: nil, designRules: text).unsupported.isEmpty, service.id)
        }
        print("FabricationLimitsTests: \(count) limits of \(Self.all.count) services of 3 board houses, each with its source")
    }

    func testApplyingOnlyTightens() throws {
        let service = try XCTUnwrap(KiCadFabrication.Maker.jlcpcb.service(copperLayers: 2))
        XCTAssertEqual(service.service, "2-layer-1oz")
        XCTAssertEqual(KiCadFabrication.Maker.jlcpcb.service(copperLayers: 4)?.service, "multilayer-1oz")
        // (a count none of a house's services makes: the nearest)
        XCTAssertEqual(KiCadFabrication.Maker.pcbway.service(copperLayers: 6)?.service, "4-layer")
        XCTAssertEqual(KiCadFabrication.Maker.oshpark.service(copperLayers: 8)?.service, "6-layer")
        XCTAssertEqual(KiCadFabrication.Maker.oshpark.service(copperLayers: 2)?.service, "2-layer")
        XCTAssertNil(KiCadFabrication.Maker.generic.service(copperLayers: 2))
        func rules(_ p: [String: Any]) -> [String: Double] {
            (((p["board"] as? [String: Any])?["design_settings"] as? [String: Any])?["rules"] as? [String: Any] ?? [:])
                .compactMapValues { ($0 as? NSNumber)?.doubleValue }
        }
        // a project with no constraints of its own: KiCad's kept where they are tighter than the house's
        var project: [String: Any] = ["net_settings": ["classes": [["name": "Default", "clearance": 0.2]]]]
        XCTAssertFalse(service.isMet(project: project, designRules: nil))
        let changed = service.apply(to: &project)
        var r = rules(project)
        XCTAssertEqual(r["min_track_width"], 0.2)             // KiCad's 0.2, JLCPCB's 0.1
        XCTAssertEqual(r["min_clearance"], 0.1)               // KiCad's 0, JLCPCB's 0.1
        XCTAssertEqual(r["min_via_annular_width"], 0.5)       // KiCad's 0.5, JLCPCB's 0.05
        XCTAssertEqual(r["min_text_height"], 1.0)             // KiCad's 0.8, JLCPCB's 1.0
        XCTAssertEqual(r["min_text_thickness"], 0.15)
        XCTAssertEqual(r["min_copper_edge_clearance"], 0.5)
        XCTAssertEqual(Set(changed), ["min_clearance", "min_text_height", "min_text_thickness"])
        XCTAssertNotNil(project["net_settings"])
        // the user's own, tighter and looser
        var own: [String: Any] = ["board": ["design_settings": ["rules": ["min_track_width": 0.05, "min_clearance": 0.3, "max_error": 0.005],
                                                                "track_widths": [0.0, 0.3]]]]
        service.apply(to: &own)
        r = rules(own)
        XCTAssertEqual(r["min_track_width"], 0.1)
        XCTAssertEqual(r["min_clearance"], 0.3)
        XCTAssertEqual(r["max_error"], 0.005)
        XCTAssertNotNil(((own["board"] as? [String: Any])?["design_settings"] as? [String: Any])?["track_widths"])
        // asked to loosen: the house's, whatever they were
        service.apply(to: &own, loosening: true)
        r = rules(own)
        XCTAssertEqual(r["min_clearance"], 0.1)
        XCTAssertEqual(r["min_via_annular_width"], 0.05)
        XCTAssertEqual(r["min_copper_edge_clearance"], 0.2)

        // how each limit stands against a board's rules
        let fresh = service.comparison(project: nil, designRules: nil)
        XCTAssertEqual(fresh.first { $0.limit.id == "track_width" }?.standing, .tighter)
        XCTAssertEqual(fresh.first { $0.limit.id == "track_width" }?.current, 0.2)
        XCTAssertEqual(fresh.first { $0.limit.id == "clearance" }?.standing, .looser)
        XCTAssertEqual(fresh.first { $0.limit.id == "pth_annular" }?.standing, .missing)
        let text = service.designRules(applyingTo: nil)
        XCTAssertTrue(service.isMet(project: project, designRules: text))
        XCTAssertEqual(service.comparison(project: project, designRules: text).first { $0.limit.id == "pth_annular" }?.standing, .same)
        XCTAssertEqual(service.comparison(project: project, designRules: text).first { $0.limit.id == "clearance" }?.standing, .same)
    }

    func testTheRulesFilesSectionIsReplaced() throws {
        let jlc = try XCTUnwrap(KiCadFabrication.Maker.jlcpcb.service(copperLayers: 2))
        let pcbway = try XCTUnwrap(KiCadFabrication.Maker.pcbway.service(copperLayers: 2))
        let flex = try XCTUnwrap(KiCadFabrication.Maker.oshpark.services.first { $0.service == "flex" })
        let own = "(version 1)\n# mine\n(rule \"HV\"\n\t(constraint clearance (min 1.5mm))\n\t(condition \"A.NetClass == 'HV'\"))\n"

        // a board with no rules file: the version, then the section
        let first = jlc.designRules(applyingTo: nil)
        XCTAssertTrue(first.hasPrefix("(version 1)\n" + FabricationLimits.sectionStart + " JLCPCB, 2 layers, 1 oz\n"))
        XCTAssertTrue(first.contains("(rule \"JLCPCB: PTH annular ring\"\n\t(constraint annular_width (min 0.18mm))\n\t(condition \"A.Type == 'Pad' && A.isPlated()\"))"))
        XCTAssertTrue(first.contains("# Read 2026-11-29 from https://jlcpcb.com/capabilities/pcb-capabilities"))
        XCTAssertEqual(FabricationLimits.sectionTitle(in: first), "JLCPCB, 2 layers, 1 oz")
        XCTAssertEqual(jlc.designRules(applyingTo: first), first)
        XCTAssertEqual(FabricationLimits.removingSection(from: first), "(version 1)\n")

        // a board with rules of its own: the section after the version, before them (theirs go before the house's)
        let merged = jlc.designRules(applyingTo: own)
        XCTAssertTrue(merged.hasPrefix("(version 1)\n" + FabricationLimits.sectionStart))
        XCTAssertTrue(merged.hasSuffix("\n# mine\n(rule \"HV\"\n\t(constraint clearance (min 1.5mm))\n\t(condition \"A.NetClass == 'HV'\"))\n"))
        XCTAssertEqual(FabricationLimits.removingSection(from: merged), own)
        // another house's in its place, the board's own as they were
        let other = pcbway.designRules(applyingTo: merged)
        XCTAssertEqual(FabricationLimits.sectionTitle(in: other), "PCBWay, 2 layers, 1 oz")
        XCTAssertFalse(other.contains("JLCPCB"))
        XCTAssertEqual(FabricationLimits.removingSection(from: other), own)
        XCTAssertEqual(other.components(separatedBy: FabricationLimits.sectionStart).count, 2)
        // every rule of each service is in its section once, a greatest size as a max
        // (limits of one rule are one rule of several constraints, a greatest size a max beside its least)
        XCTAssertTrue(other.contains("(rule \"PCBWay: PTH Hole Size\"\n\t(constraint hole_size (min 0.2mm) (max 6.35mm))\n\t(condition \"A.Type != 'Via' && A.isPlated()\"))"))
        XCTAssertTrue(other.contains("(rule \"PCBWay: Minimum Trace Width and Spacing (outer layer)\"\n\t(constraint track_width (min 0.127mm))\n\t(constraint clearance (min 0.127mm))\n\t(layer outer)\n\t(condition \"A.Type == 'Track'\"))"))
        XCTAssertTrue(other.contains("(rule \"PCBWay: Pad Size\"\n\t(constraint hole_size (min 0.5mm))\n\t(constraint annular_width (min 0.25mm))\n\t(condition \"A.Type == 'Pad' && A.isPlated()\"))"))
        for service in Self.all {
            let text = service.designRules(applyingTo: own)
            for limit in service.limits where limit.rule != nil {
                XCTAssertEqual(text.components(separatedBy: "(rule \"\(service.maker.title): \(limit.rule!.name)\"\n").count, 2, "\(service.id) \(limit.id)")
            }
        }
        // a trace or spacing of PCBWay's rules file that is no more than its page's has no rule (it would let through
        // what the page's constraint does not), and the service says so
        let four = try XCTUnwrap(KiCadFabrication.Maker.pcbway.service(copperLayers: 4))
        XCTAssertFalse(four.limits.contains { $0.id == "outer_track_width" || $0.id == "inner_clearance" })
        XCTAssertTrue(four.notes.contains { $0.contains("outer layers' trace 0.09 mm") })
        XCTAssertTrue(pcbway.limits.contains { $0.id == "outer_track_width" })
        XCTAssertFalse(pcbway.limits.contains { $0.id == "inner_track_width" })
        // and JLCPCB's pads' rule only where its spacing is less
        XCTAssertTrue(jlc.limits.contains { $0.id == "smd_pad_to_pad" })
        XCTAssertFalse(try XCTUnwrap(KiCadFabrication.Maker.jlcpcb.services.first { $0.service == "2-layer-2oz" }).limits.contains { $0.id == "smd_pad_to_pad" })
        // a service with one rule; and the section's text read back
        XCTAssertTrue(flex.designRules(applyingTo: nil).contains("(constraint hole_size (min 0.508mm))"))
        XCTAssertEqual(FabricationLimits.section(in: merged), jlc.rulesSection)
    }

    /// A board checked against a house's limits alone: what breaks them is found whatever the board's own rules are
    func testABoardAgainstAHousesLimitsAlone() throws {
        let service = try XCTUnwrap(KiCadFabrication.Maker.jlcpcb.service(copperLayers: 2))
        var probes = ProbeBoard()
        // a track narrower than JLCPCB's 0.1 mm, two tracks closer than its 0.1 mm, a plated pad's ring under its 0.18 mm
        let narrow = probes.trackWidth(0.09, layer: "F.Cu")
        let close = probes.trackClearance(0.08, layer: "F.Cu")
        let ring = probes.pthAnnular(0.17)
        // and what it makes: a track of 0.15 mm, tracks 0.15 mm apart, a ring of 0.2 mm
        let fine = [probes.trackWidth(0.15, layer: "F.Cu"), probes.trackClearance(0.15, layer: "F.Cu"), probes.pthAnnular(0.2)]
        let board = try probes.board()
        // the board's own rules: looser than the house's (a 0.05 mm track and gap), with net classes of their own
        let own: [String: Any] = ["board": ["design_settings": ["rules": ["min_track_width": 0.05, "min_clearance": 0.05,
                                                                          "min_via_annular_width": 0.05, "min_copper_edge_clearance": 0.01],
                                                                "rule_severities": ["track_width": "ignore"]]],
                                  "net_settings": ["classes": [["name": "Default", "clearance": 0.05, "track_width": 0.2]]]]
        let mine = BoardDRC(board: board, project: own, designRules: nil).report()
        XCTAssertTrue(mine.violations.filter { ["track_width", "clearance", "annular_width"].contains($0.type) }.isEmpty)

        let alone = service.alone(project: own)
        let found = service.violations(in: BoardDRC(board: board, project: alone.project, designRules: alone.designRules).report())
        func has(_ type: String, _ probe: Probe) -> Bool { found.contains { $0.type == type && probe.involves($0.items.map(\.uuid)) } }
        XCTAssertTrue(has("track_width", narrow))
        XCTAssertTrue(has("clearance", close))
        XCTAssertTrue(has("annular_width", ring))
        for probe in fine { XCTAssertFalse(found.contains { probe.involves($0.items.map(\.uuid)) }, "\(found)") }
        XCTAssertEqual(found.count, 3, "\(found)")
        // (the board's own project as it was)
        XCTAssertEqual(FabricationLimits.constraint("min_track_width", in: own), 0.05)
    }

    // MARK: - Against KiCad

    /// fablimits.py's reading of `files`: KiCad's constraints of each, and kicad-cli's report beside each; nil where
    /// KiCad's pcbnew module or kicad-cli is not to be had
    static func kicadChecks(_ files: [URL]) throws -> [String: Any]? {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent("../../tools/kicad-reference/fablimits.py").standardized
        var out: [String: Any] = [:]
        // (a few dozen boards at a time: a command line has its limits)
        for start in stride(from: 0, to: files.count, by: 40) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", script.path, "check"] + files[start..<min(start + 40, files.count)].map(\.path)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let part = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            out.merge(part) { a, _ in a }
        }
        return out
    }

    /// Where the boards go: a folder of their own, taken away afterwards; or FABLIMITS_KEEP's, kept to look at
    static func workFolder() throws -> (URL, kept: Bool) {
        if let keep = ProcessInfo.processInfo.environment["FABLIMITS_KEEP"] {
            let dir = URL(fileURLWithPath: keep)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return (dir, true)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-fablimits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, false)
    }

    static func report(_ board: URL) throws -> KiCadFabrication.DRCReport {
        try KiCadFabrication.parseDRC(Data(contentsOf: board.deletingPathExtension().appendingPathExtension("drc")))
    }

    /// A project with no constraints to speak of: every one of the Board Setup's nothing, a Default net class of no
    /// clearance
    static func permissiveProject(name: String) throws -> [String: Any] {
        let text = KiCadProject.projectFile(name: name, netClasses: [KiCadProject.NetClass(name: "Default", trackWidth: 0.2, clearance: 0)])
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        project["board"] = ["design_settings": ["rules": FabricationLimits.kicadDefaults.mapValues { _ in 0.0 }]]
        return project
    }

    static func write(_ board: KiCadBoard, _ project: [String: Any], rules: String?, to url: URL) throws {
        try board.write(to: url)
        try JSONSerialization.data(withJSONObject: project, options: [.prettyPrinted, .sortedKeys])
            .write(to: url.deletingPathExtension().appendingPathExtension("kicad_pro"))
        if let rules { try Data(rules.utf8).write(to: url.deletingPathExtension().appendingPathExtension("kicad_dru")) }
    }

    func testKiCadHoldsEachServicesLimitsAndFindsWhatBreaksThem() throws {
        let (dir, kept) = try Self.workFolder()
        defer { if !kept { try? FileManager.default.removeItem(at: dir) } }
        var written: [(service: FabricationLimits, file: URL, probes: [(FabricationLimits.Limit, Probe)], project: [String: Any])] = []
        for service in Self.all {
            // the limits applied as the app applies them: to a new project (KiCad's own constraints where it has
            // none), asked to make each the house's, and to a board with no rules file
            // (its net class of no clearance of its own, so that the house's is the one that counts)
            let standard = KiCadProject.projectFile(name: service.id, netClasses: [KiCadProject.NetClass(name: "Default", trackWidth: 0.25, clearance: 0)])
            var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(standard.utf8)) as? [String: Any])
            service.apply(to: &project, loosening: true)
            let rules = service.designRules(applyingTo: nil)
            // a board with, for each limit, something that breaks it by the margin
            var board = ProbeBoard()
            var probes: [(FabricationLimits.Limit, Probe)] = []
            for limit in service.limits {
                let value = limit.isMaximum ? limit.millimetres + Self.margin : limit.millimetres - Self.margin
                if let probe = board.probe(for: limit, value: value) { probes.append((limit, probe)) }
            }
            let file = dir.appendingPathComponent("\(service.id).kicad_pcb")
            try Self.write(try board.board(), project, rules: rules, to: file)
            written.append((service, file, probes, project))
        }
        guard let read = try Self.kicadChecks(written.map(\.file)) else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { return XCTFail("KiCad 10's pcbnew and kicad-cli are needed") }
            throw XCTSkip("KiCad's pcbnew module or kicad-cli is not installed")
        }
        var constraints = 0, found = 0
        for (service, file, probes, project) in written {
            // KiCad's own reading of the project's constraints: the house's, to the nanometre
            let kicad = try XCTUnwrap((read[file.path] as? [String: Any])?["constraints"] as? [String: Any], service.id)
            // (and the board's four copper layers)
            XCTAssertEqual((read[file.path] as? [String: Any])?["copperLayers"] as? [String], ["F.Cu", "In1.Cu", "In2.Cu", "B.Cu"])
            for limit in service.limits {
                guard let key = limit.constraint else { continue }
                let theirs = try XCTUnwrap((kicad[key] as? NSNumber)?.intValue, "\(service.id) \(key)")
                XCTAssertEqual(theirs, Int((limit.millimetres * 1e6).rounded()), "\(service.id): \(key) as KiCad reads it")
                constraints += 1
            }
            // (and the constraints the house has no limit for: KiCad's own, as the port takes them)
            for (key, value) in FabricationLimits.kicadDefaults where !service.limits.contains(where: { $0.constraint == key }) {
                XCTAssertEqual((kicad[key] as? NSNumber)?.intValue, Int((value * 1e6).rounded()), "\(service.id): \(key), KiCad's own")
                XCTAssertEqual(FabricationLimits.constraint(key, in: project), value)
            }
            // kicad-cli's check, with the rules file: each limit's violation found
            let report = try Self.report(file)
            for (limit, probe) in probes {
                let types = FabricationLimits.violationTypes(of: limit.constraint ?? limit.rule?.constraint ?? "")
                let hit = report.violations.contains { types.contains($0.type) && probe.involves($0.items.map(\.uuid)) }
                XCTAssertTrue(hit, "\(service.id): kicad-cli finds nothing of \(limit.id) (\(limit.millimetres) mm) broken by \(Self.margin) mm")
                if hit { found += 1 }
            }
        }
        // the port's check of the same boards: kicad-cli's violations, in its words
        let (summary, boards, differences) = try DRCTests.compare(written.map(\.file))
        XCTAssertEqual(boards, written.count)
        XCTAssertFalse(summary.contains("does not follow"), summary)
        XCTAssert(differences.isEmpty, "\(differences.count) differences from KiCad's DRC:\n" + differences.prefix(30).joined(separator: "\n"))
        print("FabricationLimitsTests: \(written.count) services' limits applied: \(constraints) constraints as KiCad's pcbnew reads them, \(found) limits broken by \(Self.margin) mm found by kicad-cli with the rules file; the port's check: \(summary)")
    }

    func testEachLimitOnItsOwnJustBelowAndJustAbove() throws {
        let (dir, kept) = try Self.workFolder()
        defer { if !kept { try? FileManager.default.removeItem(at: dir) } }

        // each different limit once (a limit several services share is one), by the kind of violation it gives
        struct One { let maker: KiCadFabrication.Maker; let limit: FabricationLimits.Limit; let services: [String] }
        var unique: [String: One] = [:]
        var order: [String] = []
        for service in Self.all {
            for limit in service.limits {
                let key = (limit.constraint ?? FabricationLimits.ruleText([limit], maker: service.maker)) + " \(limit.millimetres)"
                if let one = unique[key] {
                    unique[key] = One(maker: one.maker, limit: one.limit, services: one.services + [service.id])
                } else {
                    unique[key] = One(maker: service.maker, limit: limit, services: [service.id])
                    order.append(key)
                }
            }
        }
        var byType: [String: [One]] = [:]
        var unprobed: [String] = []
        for key in order {
            let one = unique[key]!
            var trial = ProbeBoard()
            guard trial.probe(for: one.limit, value: one.limit.millimetres) != nil else {
                unprobed.append("\(one.maker.title) \(one.limit.id)")
                continue
            }
            byType[FabricationLimits.violationTypes(of: one.limit.constraint ?? one.limit.rule?.constraint ?? "")[0], default: []].append(one)
        }
        // boards of one limit of each kind at a time, so that no two limits on a board are of one kind: each limit
        // is then the only rule of its kind there is
        struct Case { let one: One; let below: Probe; let above: Probe }
        var groups: [(below: URL, above: URL, cases: [Case])] = []
        let rounds = byType.values.map(\.count).max() ?? 0
        for round in 0..<rounds {
            var project = try Self.permissiveProject(name: "limit-\(round)")
            var rules = "(version 1)\n"
            var below = ProbeBoard(), above = ProbeBoard()
            var cases: [Case] = []
            for type in byType.keys.sorted() {
                guard round < byType[type]!.count else { continue }
                let one = byType[type]![round]
                let m = one.limit.millimetres, d = Self.margin
                if let key = one.limit.constraint {
                    var board = project["board"] as! [String: Any]
                    var design = board["design_settings"] as! [String: Any]
                    var r = design["rules"] as! [String: Any]
                    r[key] = m
                    design["rules"] = r
                    board["design_settings"] = design
                    project["board"] = board
                } else if one.limit.rule != nil {
                    rules += FabricationLimits.ruleText([one.limit], maker: one.maker) + "\n"
                }
                // (a greatest size is broken from above)
                let wrong = one.limit.isMaximum ? m + d : m - d, right = one.limit.isMaximum ? m - d : m + d
                cases.append(Case(one: one, below: below.probe(for: one.limit, value: wrong)!, above: above.probe(for: one.limit, value: right)!))
            }
            let b = dir.appendingPathComponent("limit-\(round)-below.kicad_pcb"), a = dir.appendingPathComponent("limit-\(round)-above.kicad_pcb")
            try Self.write(try below.board(), project, rules: rules, to: b)
            try Self.write(try above.board(), project, rules: rules, to: a)
            groups.append((b, a, cases))
        }
        let files = groups.flatMap { [$0.below, $0.above] }
        guard try Self.kicadChecks(files) != nil else {
            if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil { return XCTFail("KiCad 10's pcbnew and kicad-cli are needed") }
            throw XCTSkip("KiCad's pcbnew module or kicad-cli is not installed")
        }
        var checked = 0
        for group in groups {
            let below = try Self.report(group.below), above = try Self.report(group.above)
            let ourBelow = BoardDRC(board: try KiCadBoard.read(group.below), projectURL: group.below.deletingPathExtension().appendingPathExtension("kicad_pro"))
            let ourAbove = BoardDRC(board: try KiCadBoard.read(group.above), projectURL: group.above.deletingPathExtension().appendingPathExtension("kicad_pro"))
            XCTAssertTrue(ourBelow.unsupported.isEmpty, "\(ourBelow.unsupported)")
            let oursBelow = ourBelow.report(), oursAbove = ourAbove.report()
            for c in group.cases {
                let limit = c.one.limit
                let types = FabricationLimits.violationTypes(of: limit.constraint ?? limit.rule?.constraint ?? "")
                let what = "\(c.one.maker.title) \(limit.id) (\(limit.millimetres) mm; \(c.one.services.joined(separator: ", ")))"
                func hits(_ r: KiCadFabrication.DRCReport, _ p: Probe) -> Bool {
                    r.violations.contains { types.contains($0.type) && p.involves($0.items.map(\.uuid)) }
                }
                XCTAssertTrue(hits(below, c.below), "\(what): kicad-cli does not find it broken \(Self.margin) mm on the wrong side")
                XCTAssertFalse(hits(above, c.above), "\(what): kicad-cli finds it broken \(Self.margin) mm on the right side")
                XCTAssertTrue(hits(oursBelow, c.below), "\(what): the port does not find it broken \(Self.margin) mm on the wrong side")
                XCTAssertFalse(hits(oursAbove, c.above), "\(what): the port finds it broken \(Self.margin) mm on the right side")
                checked += 1
            }
        }
        // and the port's check of every one of the boards is kicad-cli's, in its words
        let (summary, boards, differences) = try DRCTests.compare(files)
        XCTAssertEqual(boards, files.count)
        XCTAssertFalse(summary.contains("does not follow"), summary)
        XCTAssert(differences.isEmpty, "\(differences.count) differences from KiCad's DRC:\n" + differences.prefix(30).joined(separator: "\n"))
        print("FabricationLimitsTests: \(checked) different limits, each on its own on \(files.count) boards: broken \(Self.margin) mm on the wrong side found, and \(Self.margin) mm on the right side not, by kicad-cli and by the port alike; without a board of their own: \(Set(unprobed).sorted().joined(separator: ", ")); the port's check: \(summary)")
        XCTAssertGreaterThan(checked, 60)
    }
}

// MARK: - Boards made to break a limit, or just not

/// What a board has to try a limit with: its items, by their ids
struct Probe {
    var items: [String]
    func involves(_ uuids: [String]) -> Bool { uuids.contains { items.contains($0) } }
}

/// A four layer board of probes, each in a place of its own
struct ProbeBoard {
    private var nodes: [String] = []
    private var cells = 0
    private var references = 0
    /// The board's edge, which the edge probes go by: its left side, x = 0
    static let size = (width: 140.0, height: 140.0)

    private mutating func place() -> (x: Double, y: Double) {
        defer { cells += 1 }
        return (12 + 12 * Double(cells % 10), 12 + 12 * Double(cells / 10))
    }

    private static func n(_ v: Double) -> String {
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private mutating func track(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, width: Double, layer: String, net: String) -> String {
        let id = KiCadBoard.newUUID()
        nodes.append("(segment (start \(Self.n(x1)) \(Self.n(y1))) (end \(Self.n(x2)) \(Self.n(y2))) (width \(Self.n(width))) (layer \"\(layer)\") (net \"\(net)\") (uuid \"\(id)\"))")
        return id
    }

    private mutating func via(_ x: Double, _ y: Double, size: Double, drill: Double, net: String) -> String {
        let id = KiCadBoard.newUUID()
        nodes.append("(via (at \(Self.n(x)) \(Self.n(y))) (size \(Self.n(size))) (drill \(Self.n(drill))) (layers \"F.Cu\" \"B.Cu\") (net \"\(net)\") (uuid \"\(id)\"))")
        return id
    }

    /// A footprint of one pad: `pad` its kind, shape, size, drill and layers as the board's file has them
    private mutating func pad(_ x: Double, _ y: Double, _ pad: String, net: String?) -> String {
        let id = KiCadBoard.newUUID()
        references += 1
        func field(_ name: String, _ value: String, _ layer: String) -> String {
            "(property \"\(name)\" \"\(value)\" (at 0 0 0) (layer \"\(layer)\") (hide yes) (uuid \"\(KiCadBoard.newUUID())\") (effects (font (size 1 1) (thickness 0.15))))"
        }
        nodes.append("(footprint \"\" (layer \"F.Cu\") (uuid \"\(KiCadBoard.newUUID())\") (at \(Self.n(x)) \(Self.n(y))) "
            + field("Reference", "P\(references)", "F.SilkS") + " " + field("Value", "", "F.Fab") + " "
            + field("Datasheet", "", "F.Fab") + " " + field("Description", "", "F.Fab")
            + " (pad \(pad)\(net.map { " (net \"\($0)\")" } ?? "") (uuid \"\(id)\")) (embedded_fonts no))")
        return id
    }

    private static func pth(size: Double, drill: Double, extra: String = "") -> String {
        "\"1\" thru_hole circle (at 0 0) (size \(n(size)) \(n(size))) (drill \(n(drill))) (layers \"*.Cu\" \"*.Mask\")\(extra)"
    }

    private static func npth(drill: Double) -> String {
        "\"\" np_thru_hole circle (at 0 0) (size \(n(drill)) \(n(drill))) (drill \(n(drill))) (layers \"*.Cu\" \"*.Mask\")"
    }

    // MARK: The probes

    /// A track `w` wide
    mutating func trackWidth(_ w: Double, layer: String) -> Probe {
        let p = place()
        return Probe(items: [track(p.x - 2, p.y, p.x + 2, p.y, width: w, layer: layer, net: "A")])
    }

    /// Two tracks of different nets `gap` apart
    mutating func trackClearance(_ gap: Double, layer: String) -> Probe {
        let p = place()
        let a = track(p.x - 2, p.y, p.x + 2, p.y, width: 0.3, layer: layer, net: "A")
        let b = track(p.x - 2, p.y + 0.3 + gap, p.x + 2, p.y + 0.3 + gap, width: 0.3, layer: layer, net: "B")
        return Probe(items: [a, b])
    }

    /// Two surface-mount pads of different nets `gap` apart
    mutating func smdPads(_ gap: Double) -> Probe {
        let p = place()
        let smd = "\"1\" smd rect (at 0 0) (size 1 1) (layers \"F.Cu\" \"F.Mask\" \"F.Paste\")"
        return Probe(items: [pad(p.x, p.y, smd, net: "A"), pad(p.x + 1 + gap, p.y, smd, net: "B")])
    }

    /// A plated pad and a track of another net, their copper `gap` apart
    mutating func pthPadToTrack(_ gap: Double) -> Probe {
        let p = place()
        let a = pad(p.x, p.y, Self.pth(size: 2, drill: 1), net: "A")
        let b = track(p.x - 2, p.y + 1 + gap + 0.15, p.x + 2, p.y + 1 + gap + 0.15, width: 0.3, layer: "F.Cu", net: "B")
        return Probe(items: [a, b])
    }

    /// A via `d` across
    mutating func viaDiameter(_ d: Double) -> Probe {
        let p = place()
        return Probe(items: [via(p.x, p.y, size: d, drill: d / 2, net: "A")])
    }

    /// A via with a hole of `d`
    mutating func viaHole(_ d: Double) -> Probe {
        let p = place()
        return Probe(items: [via(p.x, p.y, size: d + 1, drill: d, net: "A")])
    }

    /// A plated pad with a hole of `d`; with `castellated`, a castellated one
    mutating func pthHole(_ d: Double, castellated: Bool = false) -> Probe {
        let p = place()
        return Probe(items: [pad(p.x, p.y, Self.pth(size: d + 1, drill: d, extra: castellated ? " (property pad_prop_castellated)" : ""), net: "A")])
    }

    /// A hole of `d` with no plating
    mutating func npthHole(_ d: Double) -> Probe {
        let p = place()
        return Probe(items: [pad(p.x, p.y, Self.npth(drill: d), net: nil)])
    }

    /// A slot `w` wide, plated or not
    mutating func slot(_ w: Double, plated: Bool) -> Probe {
        let p = place()
        let l = 2 * w + 1
        let text = plated
            ? "\"1\" thru_hole oval (at 0 0) (size \(Self.n(w + 1)) \(Self.n(l + 1))) (drill oval \(Self.n(w)) \(Self.n(l))) (layers \"*.Cu\" \"*.Mask\")"
            : "\"\" np_thru_hole oval (at 0 0) (size \(Self.n(w)) \(Self.n(l))) (drill oval \(Self.n(w)) \(Self.n(l))) (layers \"*.Cu\" \"*.Mask\")"
        return Probe(items: [pad(p.x, p.y, text, net: plated ? "A" : nil)])
    }

    /// A via with a ring of `a`
    mutating func viaAnnular(_ a: Double) -> Probe {
        let p = place()
        return Probe(items: [via(p.x, p.y, size: 0.5 + 2 * a, drill: 0.5, net: "A")])
    }

    /// A plated pad with a ring of `a`
    mutating func pthAnnular(_ a: Double) -> Probe {
        let p = place()
        return Probe(items: [pad(p.x, p.y, Self.pth(size: 1 + 2 * a, drill: 1), net: "A")])
    }

    /// Two vias, their holes `gap` apart
    mutating func viaHoles(_ gap: Double, sameNet: Bool) -> Probe {
        let p = place()
        return Probe(items: [via(p.x, p.y, size: 0.52, drill: 0.5, net: "A"), via(p.x + 0.5 + gap, p.y, size: 0.52, drill: 0.5, net: sameNet ? "A" : "B")])
    }

    /// Two plated pads of different nets, their holes `gap` apart
    mutating func padHoles(_ gap: Double) -> Probe {
        let p = place()
        return Probe(items: [pad(p.x, p.y, Self.pth(size: 1.02, drill: 1), net: "A"), pad(p.x + 1 + gap, p.y, Self.pth(size: 1.02, drill: 1), net: "B")])
    }

    /// A via's hole and a track of another net `gap` apart
    mutating func viaHoleToTrack(_ gap: Double) -> Probe {
        let p = place()
        let a = via(p.x, p.y, size: 0.62, drill: 0.6, net: "A")
        let b = track(p.x - 2, p.y + 0.3 + gap + 0.1, p.x + 2, p.y + 0.3 + gap + 0.1, width: 0.2, layer: "F.Cu", net: "B")
        return Probe(items: [a, b])
    }

    /// A pad's hole (plated or not) and a track of another net `gap` apart, on `layer`
    mutating func padHoleToTrack(_ gap: Double, plated: Bool, layer: String) -> Probe {
        let p = place()
        let a = pad(p.x, p.y, plated ? Self.pth(size: 1.02, drill: 1) : Self.npth(drill: 1), net: plated ? "A" : nil)
        let b = track(p.x - 2, p.y + 0.5 + gap + 0.1, p.x + 2, p.y + 0.5 + gap + 0.1, width: 0.2, layer: layer, net: "B")
        return Probe(items: [a, b])
    }

    /// A hole with no plating and a surface-mount pad `gap` apart
    mutating func npthHoleToPad(_ gap: Double) -> Probe {
        let p = place()
        let a = pad(p.x, p.y, Self.npth(drill: 1), net: nil)
        let b = pad(p.x + 0.5 + gap + 0.5, p.y, "\"1\" smd rect (at 0 0) (size 1 1) (layers \"F.Cu\" \"F.Mask\" \"F.Paste\")", net: "B")
        return Probe(items: [a, b])
    }

    /// A track `gap` from the board's left edge
    mutating func edge(_ gap: Double) -> Probe {
        let p = place()
        return Probe(items: [track(gap + 0.15, p.y, gap + 0.15, p.y + 3, width: 0.3, layer: "F.Cu", net: "A")])
    }

    /// A silkscreen text `h` high, or `thickness` thick
    mutating func text(height h: Double, thickness: Double) -> Probe {
        let p = place()
        let id = KiCadBoard.newUUID()
        nodes.append("(gr_text \"R1\" (at \(Self.n(p.x)) \(Self.n(p.y)) 0) (layer \"F.SilkS\") (uuid \"\(id)\") (effects (font (size \(Self.n(h)) \(Self.n(h))) (thickness \(Self.n(thickness))))))")
        return Probe(items: [id])
    }

    /// What tries `limit`, made at `value` (mm); nil for a limit with no board of its own (a connection's width, a
    /// micro via's sizes)
    mutating func probe(for limit: FabricationLimits.Limit, value v: Double) -> Probe? {
        switch limit.id {
        case "track_width", "outer_track_width": return trackWidth(v, layer: "F.Cu")
        case "inner_track_width": return trackWidth(v, layer: "In1.Cu")
        case "clearance", "outer_clearance": return trackClearance(v, layer: "F.Cu")
        case "inner_clearance": return trackClearance(v, layer: "In1.Cu")
        case "smd_pad_to_pad", "pad_to_pad": return smdPads(v)
        case "pad_to_track": return pthPadToTrack(v)
        case "via_diameter": return viaDiameter(v)
        case "hole", "via_hole", "drill_min", "drill_max": return viaHole(v)
        case "pth_hole_min", "pth_hole_max", "pad_hole": return pthHole(v)
        case "castellated_hole": return pthHole(v, castellated: true)
        case "npth_hole": return npthHole(v)
        case "plated_slot", "slot": return slot(v, plated: true)
        case "npth_slot": return slot(v, plated: false)
        case "via_annular": return viaAnnular(v)
        case "pth_annular", "pad_annular": return pthAnnular(v)
        case "hole_to_hole": return viaHoles(v, sameNet: false)
        case "via_to_via": return viaHoles(v, sameNet: true)
        case "pad_hole_to_hole": return padHoles(v)
        // (a hole with no pad round it: a via's hole is never nearer a track than its pad, which a clearance stops first)
        case "hole_clearance": return padHoleToTrack(v, plated: false, layer: "F.Cu")
        case "via_to_track": return viaHoleToTrack(v)
        case "pth_to_track": return padHoleToTrack(v, plated: true, layer: "F.Cu")
        case "inner_pth_to_copper": return padHoleToTrack(v, plated: true, layer: "In1.Cu")
        case "npth_to_track": return padHoleToTrack(v, plated: false, layer: "F.Cu")
        case "npth_to_copper": return npthHoleToPad(v)
        case "edge_clearance", "track_to_edge": return edge(v)
        case "text_height": return text(height: v, thickness: 0.15)
        case "text_thickness": return text(height: 2, thickness: v)
        default: return nil
        }
    }

    /// The board: four copper layers, its outline a rectangle from the origin, the probes on it
    func board() throws -> KiCadBoard {
        let board = KiCadProject.newBoard(title: "limits", date: Date(timeIntervalSince1970: 0), copperLayers: 4)
        KiCadProject.addOutline(board, KiCadBox(minX: 0, minY: 0, maxX: Self.size.width, maxY: Self.size.height))
        for text in nodes {
            let node = try SExpr.parse(text)
            switch node.head {
            case "footprint": board.add(node)
            case "segment", "via": board.addCopper(node)
            default: board.addDrawing(node)
            }
        }
        return board
    }
}
