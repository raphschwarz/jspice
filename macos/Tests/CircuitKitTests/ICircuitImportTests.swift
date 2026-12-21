import XCTest
@testable import CircuitKit

final class ICircuitImportTests: XCTestCase {
    private let header = "$ 1 32 0.00390625 0 5 50 White 2016 2016 false\n\n"

    private func parts(_ body: String) throws -> (parts: [NetlistPart], warnings: [String]) {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + body)
        return (Netlist.netlist(from: circuit), warnings)
    }

    private func part(_ parts: [NetlistPart], _ kind: ElementKind, where test: (NetlistPart) -> Bool = { _ in true }) throws -> NetlistPart {
        try XCTUnwrap(parts.first { $0.kind == kind && test($0) }, "no \(kind)")
    }

    /// An op-amp's inputs are two iCircuit grid steps from its axis, one JSpice unit: wired to where they were
    func testOpAmpKeepsItsConnections() throws {
        let (parts, warnings) = try parts("""
        a 576 384 704 384 0 5 0 1000000
        g 576 416 576 480 0
        r 672 256 576 256 0 100000
        w 576 352 544 352 0
        w 576 256 544 256 0
        w 544 352 544 256 0
        w 704 384 704 256 0
        w 704 256 672 256 0
        """)
        XCTAssertEqual(warnings, [])
        let amp = try part(parts, .opAmp)
        let feedback = try part(parts, .resistor)
        XCTAssertEqual(feedback.params["resistance"], 100_000)
        XCTAssertEqual(amp.connections["plus"], "GND")
        XCTAssertEqual(amp.connections["minus"], feedback.connections["b"])
        XCTAssertEqual(amp.connections["out"], feedback.connections["a"])
        XCTAssertNotEqual(amp.connections["minus"], amp.connections["out"])
        // a 0 to 5 V output swing
        XCTAssertEqual(amp.params["limit"], 2.5)
        XCTAssertEqual(amp.params["midpoint"], 2.5)
    }

    /// A swapped op-amp (flag 1) has its non-inverting input on the other side
    func testSwappedOpAmp() throws {
        let (parts, _) = try parts("""
        a 384 224 512 224 1 15 -15 1000000
        g 384 192 384 128 0
        r 384 256 256 256 0 1000
        """)
        let amp = try part(parts, .opAmp)
        let r = try part(parts, .resistor)
        XCTAssertEqual(amp.connections["plus"], "GND")
        XCTAssertEqual(amp.connections["minus"], r.connections["a"])
    }

    func testTransistorsKeepTheirPins() throws {
        let (parts, _) = try parts("""
        t 544 384 608 384 0 1 0 0 100
        g 608 416 608 480 0
        r 608 352 608 224 0 1000
        t 672 384 736 384 0 -1 0 0 50
        r 736 352 736 224 0 2000
        r 736 416 736 544 0 3000
        r 480 384 544 384 0 4000
        """)
        let npn = try part(parts, .npn)
        let pnp = try part(parts, .pnp)
        func resistor(_ ohms: Double) throws -> NetlistPart { try part(parts, .resistor) { $0.params["resistance"] == ohms } }
        XCTAssertEqual(npn.params["beta"], 100)
        XCTAssertEqual(npn.connections["emitter"], "GND")
        XCTAssertEqual(npn.connections["collector"], try resistor(1000).connections["a"])
        XCTAssertEqual(npn.connections["base"], try resistor(4000).connections["b"])
        // a PNP's emitter is on the collector's side of an NPN drawn the same way
        XCTAssertEqual(pnp.connections["emitter"], try resistor(2000).connections["a"])
        XCTAssertEqual(pnp.connections["collector"], try resistor(3000).connections["a"])
    }

    func testPotentiometerWiper() throws {
        let (parts, _) = try parts("""
        174 64 320 64 384 0 20000 0.25 Resistance
        w 96 352 224 352 0
        r 224 352 288 352 0 1000
        g 64 384 64 448 0
        """)
        let pot = try part(parts, .potentiometer)
        let r = try part(parts, .resistor)
        XCTAssertEqual(pot.params["resistance"], 20_000)
        XCTAssertEqual(pot.params["position"], 0.25)
        XCTAssertEqual(pot.connections["wiper"], r.connections["a"])
        XCTAssertEqual(pot.connections["b"], "GND")
    }

    func testSourcesAndLabels() throws {
        let (circuit, _) = try ICircuitImport.circuit(from: header + """
        v 224 288 224 224 0 0 2 -5 0 0 0.5
        g 224 288 224 352 0
        v 384 448 384 384 0 2 100 1 0.5 0 0.25
        g 384 448 384 512 0
        220 224 224 224 160 0 inverting%20buffer
        220 384 384 384 320 0 inverting%20buffer
        R 160 608 160 544 0 1 50 2 0 0 0.5
        """)
        let parts = Netlist.netlist(from: circuit)
        let dc = try part(parts, .dcVoltage)
        let square = try part(parts, .squareVoltage)
        let sine = try part(parts, .acVoltage)
        XCTAssertEqual(dc.params["voltage"], -5)
        XCTAssertEqual(dc.connections["minus"], "GND")
        XCTAssertEqual(square.params["high"], 1.5)
        XCTAssertEqual(square.params["low"], -0.5)
        XCTAssertEqual(square.params["duty"], 0.25)
        // the two labels of the same name join the sources' positive ends
        XCTAssertEqual(dc.connections["plus"], square.connections["plus"])
        XCTAssertTrue(circuit.elements.contains { $0.kind == .netLabel && $0.name == "inverting buffer" })
        // a rail: a source from ground
        XCTAssertEqual(sine.params["amplitude"], 2)
        XCTAssertEqual(sine.params["frequency"], 50)
        XCTAssertEqual(sine.connections["minus"], "GND")
    }

    func testWhatIsLeftOutIsNamed() throws {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + """
        r 0 0 64 0 0 1000
        156 448 736 448 800 0
        156 640 736 640 800 0
        x 1024 896 1952 1696 9 20 X
        v 0 64 0 0 0 3 10 5 0 0 0.5
        o 0 0 0 0 1 1 5 1 -5 5 E1.2 0
        """)
        XCTAssertEqual(circuit.elements.filter { $0.kind == .resistor }.count, 1)
        XCTAssertTrue(warnings.contains("2 JK flip-flops left out: JSpice has no such part"), "\(warnings)")
        XCTAssertTrue(warnings.contains("1 text label left out"), "\(warnings)")
        XCTAssertTrue(warnings.contains("Triangle source made a sine wave"), "\(warnings)")
    }

    func testRecognisesTheFormat() {
        XCTAssertTrue(ICircuitImport.isICircuit(header + "r 0 0 64 0 0 1000\n"))
        XCTAssertFalse(ICircuitImport.isICircuit("{\"elements\": []}"))
        XCTAssertThrowsError(try ICircuitImport.circuit(from: "* a SPICE deck\nR1 1 0 1k\n"))
    }
}
