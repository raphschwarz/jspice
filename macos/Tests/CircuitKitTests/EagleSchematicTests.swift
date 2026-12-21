import XCTest
import KiCadKit
@testable import CircuitKit

/// Eagle schematics read into circuits that run: values as Eagle writes them, makers' models from part names, Eagle's
/// nets kept exactly through the layout, supplies from the power flags
final class EagleSchematicTests: XCTestCase {
    // MARK: - Values and models

    func testValuesAsEagleWritesThem() {
        let cases: [(String, Double)] = [("10k", 10e3), ("4k7", 4.7e3), ("3n9", 3.9e-9), ("22U", 22e-6), ("100nF", 100e-9), ("1M", 1e6),
                                         ("2.4K", 2.4e3), ("4R7", 4.7), ("470", 470), ("0.1uF", 0.1e-6), ("1u", 1e-6), ("100pF", 100e-12),
                                         ("10 k", 10e3), ("47K", 47e3), ("1MEG", 1e6), ("10uH", 10e-6),
                                         ("10u/25V", 10e-6), ("100n 50V", 100e-9), ("22uF 16V", 22e-6), ("1k 1%", 1e3), ("100n X7R", 100e-9)]
        for (text, value) in cases {
            guard let read = EagleSchematic.number(text) else { return XCTFail("\(text) not read") }
            XCTAssertEqual(read, value, accuracy: value * 1e-9, text)
        }
        for text in ["C", "", "R-EU", "SLIDER_35MM-3021N", "4.7k7", "C 50V"] { XCTAssertNil(EagleSchematic.number(text), text) }
    }

    func testPotentiometerTapers() {
        XCTAssertEqual(EagleSchematic.potentiometer("100kB")?.resistance, 100e3)
        XCTAssertEqual(EagleSchematic.potentiometer("100kB")?.audio, false)
        XCTAssertEqual(EagleSchematic.potentiometer("A50k")?.audio, true)
        XCTAssertEqual(EagleSchematic.potentiometer("10k log")?.audio, true)
        XCTAssertEqual(EagleSchematic.potentiometer("10k")?.resistance, 10e3)
        XCTAssertNil(EagleSchematic.potentiometer("10k")?.audio)
    }

    func testMakersModelsFromPartNames() {
        XCTAssertEqual(EagleSchematic.model(.opAmp, names: ["TL072CP"])?.name, "TL072")
        XCTAssertEqual(EagleSchematic.model(.opAmp, names: ["", "MCP6002"])?.name, "MCP6002")
        XCTAssertEqual(EagleSchematic.model(.npn, names: ["", "MMBT3904"])?.name, "2N3904")
        XCTAssertEqual(EagleSchematic.model(.regulator, names: ["", "78L05"])?.name, "78L05")
        XCTAssertEqual(EagleSchematic.model(.diode, names: ["1N4148W"])?.name, "1N4148")
        XCTAssertNil(EagleSchematic.model(.opAmp, names: ["", "PIC16F1825"]))
    }

    func testRotationsAsEagleTurnsParts() {
        // turned anticlockwise, then mirrored left to right
        let p = EagleSchematic.Transform(x: 10, y: 20, rotation: "MR90").apply(2, 0)
        XCTAssertEqual(p.x, 10, accuracy: 1e-9)
        XCTAssertEqual(p.y, 22, accuracy: 1e-9)
        let q = EagleSchematic.Transform(rotation: "MR0").apply(2, 1)
        XCTAssertEqual(q.x, -2, accuracy: 1e-9)
        XCTAssertEqual(q.y, 1, accuracy: 1e-9)
        let r = EagleSchematic.Transform(rotation: "R270").apply(0, 2)
        XCTAssertEqual(r.x, 2, accuracy: 1e-9)
        XCTAssertEqual(r.y, 0, accuracy: 1e-12)
    }

    // MARK: - A whole schematic

    func testAmplifierRunsWithEaglesNets() throws {
        let imported = try EagleSchematic.circuit(from: Data(Self.amplifier.utf8))
        let circuit = imported.circuit
        func element(_ name: String) -> Element? { circuit.elements.first { $0.name == name } }

        // the op-amp's first gate, as Eagle names it, with the TL072's model; its supply gate, placed or not, a part
        // of its own with the supply pins, so that every pad of the package is on its net
        let amp = try XCTUnwrap(element("U1A"))
        XCTAssertEqual(amp.kind, .opAmp)
        let tl072 = try XCTUnwrap(ElementKind.opAmp.model(named: "TL072"))
        for (key, value) in tl072.values { XCTAssertEqual(amp.params[key], value, key) }
        let supplyGate = try XCTUnwrap(circuit.elements.first { $0.kind == .part && $0.name.hasPrefix("U1") })
        XCTAssertEqual(Set(supplyGate.terminalNames), ["8", "4"])
        XCTAssertEqual(element("R3")?.params["resistance"], 100e3)
        XCTAssertEqual(element("C1")?.params["capacitance"] ?? 0, 3.9e-9, accuracy: 1e-18)
        // the header has no model: it keeps its Eagle symbol, its terminals named by its pads
        let header = try XCTUnwrap(element("J1"))
        XCTAssertEqual(header.kind, .part)
        XCTAssertEqual(header.terminalNames, ["A1", "A2", "A3"])
        XCTAssertEqual(header.part?.symbol.referencePrefix, "J")
        // +12V drives the divider; -12V too, as the header uses it
        let sources = circuit.elements.filter { $0.kind == .dcVoltage }
        XCTAssertEqual(sources.count, 2)
        // ...off the board, which has Eagle's parts and no others
        for source in sources { XCTAssertTrue(circuit.pcb?.offBoard.contains(source.id.uuidString) == true, source.name) }
        XCTAssertTrue(imported.notes.contains { $0.contains("+12V") && $0.contains("-12V") })
        XCTAssertTrue(imported.notes.contains { $0.contains("J1") })

        // the drawing connects exactly Eagle's nets: none joined, none split
        var drawn: [String: Set<String>] = [:]
        var eagle: [String: Set<String>] = [:]
        for part in NetlistExtractor.netlist(from: circuit) {
            for (terminal, net) in part.connections {
                guard let wanted = circuit.netNames["\(part.name).\(terminal)"] else { continue }
                drawn[net, default: []].insert(wanted)
                eagle[wanted, default: []].insert(net)
            }
        }
        for (net, wanted) in drawn { XCTAssertEqual(wanted.count, 1, "\(net) joins \(wanted.sorted())") }
        for (net, found) in eagle { XCTAssertEqual(found.count, 1, "\(net) is drawn as \(found.count) nets") }
        XCTAssertEqual(circuit.netNames["J1.A1"], "OUT")
        XCTAssertEqual(circuit.netNames["J1.A3"], "GND")
        XCTAssertEqual(circuit.netNames["U1A.plus"], "IN")

        // it runs: 12 V × 10k / 110k into a gain of two
        let simulator = Simulator(circuit: circuit, timeStep: 1e-5)
        while simulator.time < 0.02 && !simulator.isFailed { simulator.step() }
        XCTAssertFalse(simulator.isFailed, simulator.problems.joined(separator: " "))
        XCTAssertEqual(simulator.voltage(at: amp.posts[2]), 2 * 12 * 10 / 110, accuracy: 0.02)
    }

    /// The board JSpice makes from the imported schematic is Eagle's: each part under its own name, in its own package,
    /// each pad on the net Eagle's board has it on, so that Eagle's .brd links to it part for part
    func testBoardIsEaglesPadForPad() throws {
        let data = Data(Self.amplifier.utf8)
        let circuit = try EagleSchematic.circuit(from: data).circuit
        let eagle = try EagleSchematic.padNets(from: data)
        let board = PCBNetlistBuilder.netlist(circuit).netlist.components.filter { !$0.excludeFromBoard }
        XCTAssertEqual(Set(board.map(\.reference)), ["R1", "R2", "R3", "R4", "C1", "U1", "J1"])
        for component in board {
            var pads: [String: String] = [:]
            for (pad, pin) in component.pins where !pin.net.hasPrefix("unconnected-") { pads[pad] = pin.net }
            XCTAssertEqual(pads, eagle[component.reference], component.reference)
        }
        let u1 = try XCTUnwrap(board.first { $0.reference == "U1" })
        XCTAssertEqual(u1.footprint, "Eagle_test:SO8")
        XCTAssertEqual(u1.value, "TL072CP")
        // Eagle's own text for a value ("10K", not "10k"), until the part's resistance is changed here
        XCTAssertEqual(board.first { $0.reference == "R2" }?.value, "10K")
        var changed = circuit
        let r2 = try XCTUnwrap(changed.elements.firstIndex { $0.name == "R2" })
        changed.elements[r2].params["resistance"] = 22e3
        XCTAssertEqual(PCBNetlistBuilder.netlist(changed).netlist.components.first { $0.reference == "R2" }?.value, "22k")
        // the supply pins of the gate left off the sheet, on the nets of their names, as Eagle joins them
        XCTAssertEqual(eagle["U1"]?["8"], "V+")
        XCTAssertEqual(eagle["U1"]?["4"], "V-")
    }

    /// Eagle's board brought in for the imported schematic: each package a footprint where Eagle has it, linked to its
    /// part, its pads on their nets, the copper ending on them as on Eagle's board (on the bottom too, mirrored)
    func testEagleBoardLinkedToTheSchematic() throws {
        let circuit = try EagleSchematic.circuit(from: Data(Self.amplifier.utf8)).circuit
        let imported = try EagleBoard.board(from: Data(Self.amplifierBoard.utf8), for: circuit, title: "amp")
        let board = imported.board
        XCTAssertTrue(imported.notes.isEmpty, imported.notes.joined(separator: "; "))
        let linked = board.footprints.filter { $0.path != nil }
        XCTAssertEqual(Set(linked.map(\.reference)), ["R1", "R2", "R3", "R4", "C1", "U1", "J1"])
        XCTAssertEqual(board.footprints.count, 8, "and the mounting hole")
        func footprint(_ reference: String) throws -> KiCadFootprint { try XCTUnwrap(board.footprints.first { $0.reference == reference }) }
        XCTAssertEqual(try footprint("U1").libID, "Eagle_test:SO8")
        XCTAssertEqual(try footprint("U1").value, "TL072CP")
        XCTAssertEqual(KiCadFootprint.normalize360(try footprint("U1").rotation), 270)
        XCTAssertFalse(try footprint("R1").isOnBack)
        XCTAssertTrue(try footprint("R3").isOnBack)
        XCTAssertTrue(try footprint("R4").isOnBack)
        XCTAssertEqual(try footprint("R1").position.x - (try footprint("C1").position.x), -20, accuracy: 1e-9)

        // every pad on the net the schematic (and Eagle's board) has it on
        let pads = try EagleSchematic.padNets(from: Data(Self.amplifier.utf8))
        for f in linked {
            for pad in f.pads { XCTAssertEqual(pad.net, pads[f.reference]?[pad.number], "\(f.reference).\(pad.number)") }
        }
        // the tracks (an arc among them) and the via end on pads of their nets: on the bottom's parts too
        var ends: [(KiCadPoint, String?)] = []
        for track in board.tracks { ends += [(track.start, track.net), (track.end, track.net)] }
        XCTAssertEqual(board.tracks.count, 5)
        XCTAssertEqual(board.root.all("arc").count, 1)
        XCTAssertEqual(board.vias.count, 1)
        let via = try XCTUnwrap(board.vias.first)
        XCTAssertEqual(via.net, "IN")
        for (point, net) in ends {
            let onPad = board.footprints.flatMap(\.pads).contains { $0.net == net && $0.position.distance(to: point) < 1e-6 }
            XCTAssertTrue(onPad || via.position.distance(to: point) < 1e-6, "a track of \(net ?? "") ends on nothing at \(point)")
        }
        // the pads' shapes, and the rings Eagle's design rules make round their holes
        let j1 = try footprint("J1")
        XCTAssertEqual(j1.pads(numbered: "A1").first?.shape, "rect")
        XCTAssertEqual(j1.pads(numbered: "A2").first?.node["chamfer_ratio"]?.number(at: 0) ?? 0, 0.2929, accuracy: 1e-9)
        XCTAssertEqual(j1.pads(numbered: "A3").first?.size.width ?? 0, 1 + 2 * 0.254, accuracy: 1e-9)
        XCTAssertEqual(try footprint("U1").pads(numbered: "1").first?.shape, "roundrect")
        // the pour, the outline, the hole
        XCTAssertEqual(board.zones.map(\.net), ["GND"])
        XCTAssertEqual(board.root.all("gr_line").filter { $0.value("layer") == "Edge.Cuts" }.count, 4)
        XCTAssertEqual(try footprint("H1").pads.first?.type, "np_thru_hole")
        // Eagle's packages as the board's own libraries, and its net classes
        XCTAssertEqual(Set(imported.libraries["Eagle_test"]?.keys.map { $0 } ?? []), ["R0603", "SO8", "HDR3"])
        XCTAssertEqual(imported.netClasses.first { $0.name == "power" }?.patterns, ["+12V"])

        // linked as JSpice links its boards: bringing the board up to date again changes nothing
        let again = PCBSync.sync(imported.circuit, board: board.copy(), library: Packages(libraries: imported.libraries))
        XCTAssertTrue(again.report.actions.isEmpty, again.report.actions.map(\.text).joined(separator: "; "))
        XCTAssertTrue(again.applied.isEmpty)
    }

    struct Packages: KiCadFootprintSource {
        let libraries: [String: [String: SExpr]]
        func footprint(_ libID: String) throws -> SExpr {
            let parts = libID.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let f = libraries[parts[0]]?[parts[1]] else { throw CocoaError(.fileNoSuchFile) }
            return f.copy()
        }
    }

    func testEaglePlacementKept() throws {
        let circuit = try EagleSchematic.circuit(from: Data(Self.amplifier.utf8)).circuit
        func element(_ name: String) -> Element { circuit.elements.first { $0.name == name }! }
        // R3 stands upright in Eagle (R90), R1 lies along the op-amp's feedback path (R0): so in JSpice
        let r3 = element("R3"), r1 = element("R1")
        XCTAssertEqual(r3.a.x, r3.b.x)
        XCTAssertEqual(r1.a.y, r1.b.y)
        // and the op-amp is right of the divider, as in Eagle
        XCTAssertGreaterThan(element("U1A").a.x, r3.a.x)
    }

    /// An op-amp swings within the supplies its power pins are on: a TL072 on ±12 V short of them as on ±15 V, on a
    /// single 5 V supply about its half
    func testOpAmpSwingsWithinItsSupplies() throws {
        func amp(_ plus: String, _ minus: String) throws -> Element {
            let text = Self.amplifier.replacingOccurrences(of: "\"V+\"", with: "\"\(plus)\"").replacingOccurrences(of: "\"V-\"", with: "\"\(minus)\"")
            return try XCTUnwrap(EagleSchematic.circuit(from: Data(text.utf8)).circuit.elements.first { $0.name == "U1A" })
        }
        let split = try amp("+12V", "-12V")
        XCTAssertEqual(split.params["midpoint"] ?? 99, 0, accuracy: 1e-9)
        XCTAssertEqual(split.params["limit"] ?? 0, 10.5, accuracy: 1e-9)
        let single = try amp("5V", "GND")
        XCTAssertEqual(single.params["midpoint"] ?? 0, 2.5, accuracy: 1e-9)
        XCTAssertEqual(single.params["limit"] ?? 0, 1, accuracy: 1e-9)
        // supplies whose voltage the names don't give: the model as it is
        XCTAssertEqual(try amp("V+", "V-").params["limit"], ElementKind.opAmp.model(named: "TL072")?.values["limit"])
    }

    /// Two libraries of one name (Eagle's managed libraries, told apart by their URNs): each package its own
    /// footprint, the schematic's and the board's alike
    func testLibrariesOfOneName() throws {
        func twice(_ text: String, element: String) -> String {
            text.replacingOccurrences(of: "<library name=\"test\">", with: "<library name=\"test\" urn=\"urn:adsk.eagle:library:7\">")
                .replacingOccurrences(of: "</libraries>", with: "<library name=\"test\" urn=\"urn:adsk.eagle:library:9\"><packages><package name=\"SO8\"/></packages></library>\n</libraries>")
                .replacingOccurrences(of: "<\(element) name=\"U1\" library=\"test\"", with: "<\(element) name=\"U1\" library=\"test\" library_urn=\"urn:adsk.eagle:library:7\"")
        }
        let circuit = try EagleSchematic.circuit(from: Data(twice(Self.amplifier, element: "part").utf8)).circuit
        let u1 = try XCTUnwrap(PCBNetlistBuilder.netlist(circuit).netlist.components.first { $0.reference == "U1" })
        XCTAssertEqual(u1.footprint, "Eagle_test_7:SO8")
        let imported = try EagleBoard.board(from: Data(twice(Self.amplifierBoard, element: "element").utf8), for: circuit, title: "amp")
        let footprint = try XCTUnwrap(imported.board.footprints.first { $0.reference == "U1" })
        XCTAssertEqual(footprint.libID, "Eagle_test_7:SO8")
        XCTAssertEqual(footprint.pads.count, 8)
        XCTAssertNotNil(imported.libraries["Eagle_test_7"]?["SO8"])
    }

    func testNotEagle() {
        XCTAssertThrowsError(try EagleSchematic.circuit(from: Data("EESchema Schematic File Version 4".utf8)))
        XCTAssertThrowsError(try EagleSchematic.circuit(from: Data([0x10, 0x80, 0x00, 0x00]))) { error in
            guard case EagleSchematic.ImportError.binary = error else { return XCTFail("\(error)") }
        }
        let board = #"<?xml version="1.0"?><eagle version="9.6.2"><drawing><board/></drawing></eagle>"#
        XCTAssertThrowsError(try EagleSchematic.circuit(from: Data(board.utf8)))
    }

    /// A non-inverting amplifier of a TL072's first gate fed from a divider off +12 V, with a three-pin header
    /// (pads A1–A3, one a grid step apart, the middle one on -12 V beside one on ground)
    static let amplifier = """
    <?xml version="1.0" encoding="utf-8"?>
    <!DOCTYPE eagle SYSTEM "eagle.dtd">
    <eagle version="9.6.2">
    <drawing>
    <schematic>
    <libraries>
    <library name="test">
    <packages><package name="R0603"/><package name="SO8"/><package name="HDR3"/></packages>
    <symbols>
    <symbol name="R">
    <wire x1="-2.54" y1="-0.889" x2="2.54" y2="-0.889" width="0.254" layer="94"/>
    <wire x1="2.54" y1="0.889" x2="-2.54" y2="0.889" width="0.254" layer="94"/>
    <wire x1="2.54" y1="-0.889" x2="2.54" y2="0.889" width="0.254" layer="94"/>
    <wire x1="-2.54" y1="-0.889" x2="-2.54" y2="0.889" width="0.254" layer="94"/>
    <text x="-3.81" y="1.4986" size="1.778" layer="95">&gt;NAME</text>
    <pin name="1" x="-5.08" y="0" visible="off" length="short" direction="pas" swaplevel="1"/>
    <pin name="2" x="5.08" y="0" visible="off" length="short" direction="pas" swaplevel="1" rot="R180"/>
    </symbol>
    <symbol name="C">
    <rectangle x1="-2.032" y1="-2.032" x2="2.032" y2="-1.524" layer="94"/>
    <rectangle x1="-2.032" y1="-1.016" x2="2.032" y2="-0.508" layer="94"/>
    <pin name="1" x="0" y="2.54" visible="off" length="short" direction="pas" rot="R270"/>
    <pin name="2" x="0" y="-5.08" visible="off" length="short" direction="pas" rot="R90"/>
    </symbol>
    <symbol name="OPAMP">
    <wire x1="-5.08" y1="5.08" x2="-5.08" y2="-5.08" width="0.4064" layer="94"/>
    <wire x1="-5.08" y1="-5.08" x2="5.08" y2="0" width="0.4064" layer="94"/>
    <wire x1="5.08" y1="0" x2="-5.08" y2="5.08" width="0.4064" layer="94"/>
    <pin name="-IN" x="-7.62" y="2.54" visible="pad" length="short" direction="in"/>
    <pin name="+IN" x="-7.62" y="-2.54" visible="pad" length="short" direction="in"/>
    <pin name="OUT" x="7.62" y="0" visible="pad" length="short" direction="out" rot="R180"/>
    </symbol>
    <symbol name="PWR+-">
    <pin name="V+" x="0" y="7.62" visible="pad" length="middle" direction="pwr" rot="R270"/>
    <pin name="V-" x="0" y="-7.62" visible="pad" length="middle" direction="pwr" rot="R90"/>
    </symbol>
    <symbol name="HEADER3">
    <wire x1="-1.27" y1="3.81" x2="-1.27" y2="-3.81" width="0.4064" layer="94"/>
    <circle x="0" y="0" radius="0.5" width="0" layer="94"/>
    <text x="-1.27" y="5.08" size="1.778" layer="95">&gt;NAME</text>
    <text x="1.27" y="-1.27" size="1.27" layer="94">pins</text>
    <pin name="1" x="-5.08" y="2.54" visible="pad" length="middle" direction="pas"/>
    <pin name="2" x="-5.08" y="0" visible="pad" length="middle" direction="pas"/>
    <pin name="3" x="-5.08" y="-2.54" visible="pad" length="middle" direction="pas"/>
    </symbol>
    <symbol name="+12V"><pin name="+12V" x="0" y="-2.54" visible="off" length="short" direction="sup" rot="R90"/></symbol>
    <symbol name="-12V"><pin name="-12V" x="0" y="2.54" visible="off" length="short" direction="sup" rot="R270"/></symbol>
    <symbol name="GND"><pin name="GND" x="0" y="2.54" visible="off" length="short" direction="sup" rot="R270"/></symbol>
    </symbols>
    <devicesets>
    <deviceset name="R-EU_" prefix="R" uservalue="yes">
    <gates><gate name="G$1" symbol="R" x="0" y="0"/></gates>
    <devices><device name="R0603" package="R0603"><connects><connect gate="G$1" pin="1" pad="1"/><connect gate="G$1" pin="2" pad="2"/></connects><technologies><technology name=""/></technologies></device></devices>
    </deviceset>
    <deviceset name="C-EU" prefix="C" uservalue="yes">
    <gates><gate name="G$1" symbol="C" x="0" y="0"/></gates>
    <devices><device name="C0603" package="R0603"><connects><connect gate="G$1" pin="1" pad="1"/><connect gate="G$1" pin="2" pad="2"/></connects><technologies><technology name=""/></technologies></device></devices>
    </deviceset>
    <deviceset name="TL072" prefix="U">
    <gates><gate name="A" symbol="OPAMP" x="0" y="0"/><gate name="B" symbol="OPAMP" x="0" y="20"/><gate name="P" symbol="PWR+-" x="20" y="0" addlevel="request"/></gates>
    <devices><device name="" package="SO8"><connects>
    <connect gate="A" pin="-IN" pad="2"/><connect gate="A" pin="+IN" pad="3"/><connect gate="A" pin="OUT" pad="1"/>
    <connect gate="B" pin="-IN" pad="6"/><connect gate="B" pin="+IN" pad="5"/><connect gate="B" pin="OUT" pad="7"/>
    <connect gate="P" pin="V+" pad="8"/><connect gate="P" pin="V-" pad="4"/>
    </connects><technologies><technology name=""/></technologies></device></devices>
    </deviceset>
    <deviceset name="HEADER3" prefix="J">
    <gates><gate name="G$1" symbol="HEADER3" x="0" y="0"/></gates>
    <devices><device name="" package="HDR3"><connects><connect gate="G$1" pin="1" pad="A1"/><connect gate="G$1" pin="2" pad="A2"/><connect gate="G$1" pin="3" pad="A3"/></connects><technologies><technology name=""/></technologies></device></devices>
    </deviceset>
    <deviceset name="+12V" prefix="SUPPLY"><gates><gate name="1" symbol="+12V" x="0" y="0"/></gates><devices><device name=""><technologies><technology name=""/></technologies></device></devices></deviceset>
    <deviceset name="-12V" prefix="SUPPLY"><gates><gate name="1" symbol="-12V" x="0" y="0"/></gates><devices><device name=""><technologies><technology name=""/></technologies></device></devices></deviceset>
    <deviceset name="GND" prefix="GND"><gates><gate name="1" symbol="GND" x="0" y="0"/></gates><devices><device name=""><technologies><technology name=""/></technologies></device></devices></deviceset>
    </devicesets>
    </library>
    </libraries>
    <parts>
    <part name="R1" library="test" deviceset="R-EU_" device="R0603" value="10k"/>
    <part name="R2" library="test" deviceset="R-EU_" device="R0603" value="10K"/>
    <part name="R3" library="test" deviceset="R-EU_" device="R0603" value="100k"/>
    <part name="R4" library="test" deviceset="R-EU_" device="R0603" value="10k"/>
    <part name="C1" library="test" deviceset="C-EU" device="C0603" value="3n9"/>
    <part name="U1" library="test" deviceset="TL072" device="" value="TL072CP"/>
    <part name="J1" library="test" deviceset="HEADER3" device=""/>
    <part name="SUPPLY1" library="test" deviceset="+12V" device=""/>
    <part name="SUPPLY2" library="test" deviceset="-12V" device=""/>
    <part name="GND1" library="test" deviceset="GND" device=""/>
    <part name="GND2" library="test" deviceset="GND" device=""/>
    </parts>
    <sheets>
    <sheet>
    <instances>
    <instance part="R3" gate="G$1" x="20.32" y="66.04" rot="R90"/>
    <instance part="R4" gate="G$1" x="20.32" y="45.72" rot="R90"/>
    <instance part="C1" gate="G$1" x="30.48" y="43.18"/>
    <instance part="U1" gate="A" x="50.8" y="55.88" rot="MR180"/>
    <instance part="R1" gate="G$1" x="53.34" y="71.12"/>
    <instance part="R2" gate="G$1" x="38.1" y="71.12" rot="R90"/>
    <instance part="J1" gate="G$1" x="81.28" y="55.88"/>
    <instance part="SUPPLY1" gate="1" x="20.32" y="78.74"/>
    <instance part="SUPPLY2" gate="1" x="68.58" y="45.72"/>
    <instance part="GND1" gate="1" x="20.32" y="35.56"/>
    <instance part="GND2" gate="1" x="38.1" y="81.28" rot="R180"/>
    </instances>
    <nets>
    <net name="+12V" class="0"><segment><pinref part="R3" gate="G$1" pin="2"/><pinref part="SUPPLY1" gate="1" pin="+12V"/></segment></net>
    <net name="-12V" class="0"><segment><pinref part="J1" gate="G$1" pin="2"/><pinref part="SUPPLY2" gate="1" pin="-12V"/></segment></net>
    <net name="GND" class="0">
    <segment><pinref part="R4" gate="G$1" pin="1"/><pinref part="GND1" gate="1" pin="GND"/><pinref part="C1" gate="G$1" pin="2"/></segment>
    <segment><pinref part="R2" gate="G$1" pin="2"/><pinref part="GND2" gate="1" pin="GND"/></segment>
    <segment><pinref part="J1" gate="G$1" pin="3"/></segment>
    </net>
    <net name="IN" class="0"><segment><pinref part="R3" gate="G$1" pin="1"/><pinref part="R4" gate="G$1" pin="2"/><pinref part="C1" gate="G$1" pin="1"/><pinref part="U1" gate="A" pin="+IN"/></segment></net>
    <net name="N$1" class="0"><segment><pinref part="U1" gate="A" pin="-IN"/><pinref part="R1" gate="G$1" pin="1"/><pinref part="R2" gate="G$1" pin="1"/></segment></net>
    <net name="OUT" class="0"><segment><pinref part="U1" gate="A" pin="OUT"/><pinref part="R1" gate="G$1" pin="2"/><pinref part="J1" gate="G$1" pin="1"/></segment></net>
    </nets>
    </sheet>
    </sheets>
    </schematic>
    </drawing>
    </eagle>
    """

    static let amplifierBoard = """
    <?xml version="1.0" encoding="utf-8"?>
    <eagle version="9.6.2">
    <drawing>
    <board>
    <plain>
    <wire x1="0" y1="0" x2="50" y2="0" width="0" layer="20"/>
    <wire x1="50" y1="0" x2="50" y2="30" width="0" layer="20"/>
    <wire x1="50" y1="30" x2="0" y2="30" width="0" layer="20"/>
    <wire x1="0" y1="30" x2="0" y2="0" width="0" layer="20"/>
    <text x="35" y="3" size="1.5" layer="21">AMP</text>
    <hole x="3" y="3" drill="3"/>
    </plain>
    <libraries>
    <library name="test">
    <packages>
    <package name="R0603">
    <description>0603 chip</description>
    <smd name="1" x="-0.8" y="0" dx="0.9" dy="0.8" layer="1"/>
    <smd name="2" x="0.8" y="0" dx="0.9" dy="0.8" layer="1"/>
    <wire x1="-0.3" y1="0.5" x2="0.3" y2="0.5" width="0.127" layer="21"/>
    <text x="-1" y="1" size="0.8" layer="25">&gt;NAME</text>
    <text x="-1" y="-1.8" size="0.8" layer="27">&gt;VALUE</text>
    </package>
    <package name="SO8">
    <smd name="1" x="-1.905" y="-2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="2" x="-0.635" y="-2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="3" x="0.635" y="-2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="4" x="1.905" y="-2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="5" x="1.905" y="2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="6" x="0.635" y="2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="7" x="-0.635" y="2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <smd name="8" x="-1.905" y="2.7" dx="0.6" dy="1.5" layer="1" roundness="50"/>
    <wire x1="2.4" y1="1.9" x2="2.4" y2="-1.9" width="0.2" layer="51" curve="-180"/>
    <circle x="-1.6" y="-1.2" radius="0.3" width="0" layer="21"/>
    <text x="-2.5" y="3.8" size="1" layer="25">&gt;NAME</text>
    </package>
    <package name="HDR3">
    <pad name="A1" x="0" y="2.54" drill="1" shape="square"/>
    <pad name="A2" x="0" y="0" drill="1" shape="octagon"/>
    <pad name="A3" x="0" y="-2.54" drill="1"/>
    <rectangle x1="-1.27" y1="-3.81" x2="1.27" y2="3.81" layer="51"/>
    </package>
    </packages>
    </library>
    </libraries>
    <designrules name="default">
    <param name="mdWireWire" value="8mil"/>
    <param name="rvPadTop" value="0.25"/>
    <param name="rlMinPadTop" value="10mil"/>
    <param name="rlMaxPadTop" value="20mil"/>
    <param name="rvViaOuter" value="0.25"/>
    <param name="rlMinViaOuter" value="8mil"/>
    <param name="rlMaxViaOuter" value="20mil"/>
    <param name="msWidth" value="10mil"/>
    </designrules>
    <classes>
    <class number="0" name="default" width="0.254" drill="0.6"><clearance class="0" value="0.2"/></class>
    <class number="1" name="power" width="0.5" drill="0.6"><clearance class="1" value="0.3"/></class>
    </classes>
    <elements>
    <element name="R1" library="test" package="R0603" value="10k" x="10" y="10"/>
    <element name="R2" library="test" package="R0603" value="10K" x="10" y="20" rot="R90"/>
    <element name="R3" library="test" package="R0603" value="100k" x="20" y="10" rot="MR0"/>
    <element name="R4" library="test" package="R0603" value="10k" x="20" y="20" rot="MR90" smashed="yes">
    <attribute name="NAME" x="22" y="23" size="1" layer="26" rot="MR0"/>
    </element>
    <element name="C1" library="test" package="R0603" value="3n9" x="30" y="10"/>
    <element name="U1" library="test" package="SO8" value="TL072CP" x="30" y="22" rot="R270"/>
    <element name="J1" library="test" package="HDR3" value="" x="45" y="15"/>
    </elements>
    <signals>
    <signal name="OUT"><contactref element="R1" pad="2"/><contactref element="U1" pad="1"/><contactref element="J1" pad="A1"/>
    <wire x1="10.8" y1="10" x2="45" y2="17.54" width="0.254" layer="1"/>
    </signal>
    <signal name="N$1"><contactref element="R1" pad="1"/><contactref element="R2" pad="1"/><contactref element="U1" pad="2"/>
    <wire x1="9.2" y1="10" x2="10" y2="19.2" width="0.254" layer="1" curve="30"/>
    </signal>
    <signal name="IN"><contactref element="R3" pad="1"/><contactref element="R4" pad="2"/><contactref element="C1" pad="1"/><contactref element="U1" pad="3"/>
    <wire x1="20.8" y1="10" x2="25" y2="10" width="0.254" layer="16"/>
    <via x="25" y="10" extent="1-16" drill="0.4"/>
    <wire x1="25" y1="10" x2="29.2" y2="10" width="0.254" layer="1"/>
    <wire x1="20" y1="20.8" x2="25" y2="10" width="0.254" layer="16"/>
    </signal>
    <signal name="+12V" class="1"><contactref element="R3" pad="2"/></signal>
    <signal name="V+"><contactref element="U1" pad="8"/></signal>
    <signal name="V-"><contactref element="U1" pad="4"/></signal>
    <signal name="-12V"><contactref element="J1" pad="A2"/></signal>
    <signal name="GND"><contactref element="R4" pad="1"/><contactref element="C1" pad="2"/><contactref element="R2" pad="2"/><contactref element="J1" pad="A3"/>
    <polygon width="0.3" layer="16" isolate="0.3" rank="1">
    <vertex x="1" y="1"/><vertex x="49" y="1"/><vertex x="49" y="29"/><vertex x="1" y="29"/>
    </polygon>
    </signal>
    </signals>
    </board>
    </drawing>
    </eagle>
    """
}
