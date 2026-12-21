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
                                         ("10 k", 10e3), ("47K", 47e3), ("1MEG", 1e6), ("10uH", 10e-6)]
        for (text, value) in cases {
            guard let read = EagleSchematic.number(text) else { return XCTFail("\(text) not read") }
            XCTAssertEqual(read, value, accuracy: value * 1e-9, text)
        }
        for text in ["C", "", "R-EU", "SLIDER_35MM-3021N", "4.7k7"] { XCTAssertNil(EagleSchematic.number(text), text) }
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

        // the op-amp's first gate, as Eagle names it, with the TL072's model; its supply gate left out
        let amp = try XCTUnwrap(element("U1A"))
        XCTAssertEqual(amp.kind, .opAmp)
        let tl072 = try XCTUnwrap(ElementKind.opAmp.model(named: "TL072"))
        for (key, value) in tl072.values { XCTAssertEqual(amp.params[key], value, key) }
        XCTAssertNil(element("U1P"))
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
}
