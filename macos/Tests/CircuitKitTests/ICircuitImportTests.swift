import XCTest
@testable import CircuitKit

final class ICircuitImportTests: XCTestCase {
    private let header = "$ 1 32 0.00390625 0 5 50 White 2016 2016 false\n\n"

    private func parts(_ body: String) throws -> (parts: [NetlistPart], warnings: [String]) {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + body)
        return (NetlistExtractor.netlist(from: circuit), warnings)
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
        let parts = NetlistExtractor.netlist(from: circuit)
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
        S 448 736 448 800 0 1 false 0 2
        S 640 736 640 800 0 1 false 0 2
        x 1024 896 1952 1696 9 20 X
        v 0 64 0 0 0 7 10 5 0 0 0.5
        """)
        XCTAssertEqual(circuit.elements.filter { $0.kind == .resistor }.count, 1)
        XCTAssertTrue(warnings.contains("2 two-way switches left out: JSpice has no such part"), "\(warnings)")
        XCTAssertFalse(warnings.contains { $0.contains("text") }, "\(warnings)")
        XCTAssertTrue(warnings.contains("Variable source made a sine wave"), "\(warnings)")
    }

    /// Text labels become notes with their words, spaces and pluses decoded, and their size
    func testTextBecomesNotes() throws {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + """
        r 0 0 64 0 0 1000
        x 3936 1568 3968 1568 8 20 inver%20seX%2Binverse%20Y
        x 4640 1120 4672 1120 8 39 dome
        """)
        XCTAssertTrue(warnings.isEmpty, "\(warnings)")
        let notes = circuit.elements.filter { $0.kind == .text }
        XCTAssertEqual(notes.map(\.name).sorted(), ["dome", "inver seX+inverse Y"])
        XCTAssertTrue(notes.allSatisfy { $0.posts.isEmpty })
        let big = try XCTUnwrap(notes.first { $0.name == "dome" })
        let small = try XCTUnwrap(notes.first { $0.name != "dome" })
        XCTAssertGreaterThan(big[param: "size"], small[param: "size"])
        // notes are not parts: the netlist has only the resistor
        XCTAssertEqual(NetlistExtractor.netlist(from: circuit).count, 1)
    }

    /// Triangle and sawtooth sources keep their shape, and their phase: iCircuit's start a cycle at their lowest
    func testTriangleAndSawtoothSources() throws {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + """
        v 0 64 0 0 0 3 10 5 0 0 0.5
        g 0 64 0 128 0
        v 128 64 128 0 0 4 10 5 1 0 0.5
        g 128 64 128 128 0
        """)
        XCTAssertEqual(warnings, [])
        let sources = circuit.elements.filter { $0.kind == .acVoltage }
        XCTAssertEqual(sources.map { $0[param: "shape"] }, [1, 2])
        for source in sources {
            // at t = 0, at its lowest
            let angle = source[param: "phase"] * .pi / 180
            XCTAssertEqual(source[param: "offset"] + source[param: "amplitude"] * Simulator.wave(Int(source[param: "shape"]), at: angle),
                           source[param: "offset"] - source[param: "amplitude"], accuracy: 1e-9)
        }
        let simulator = Simulator(circuit: circuit, timeStep: 1e-4)
        simulator.step()
        let triangle = try XCTUnwrap(circuit.elements.firstIndex { $0[param: "shape"] == 1 })
        XCTAssertEqual(simulator.voltageAcross(triangle), -5, accuracy: 0.05)
    }

    func testWaveShapes() {
        XCTAssertEqual(Simulator.wave(1, at: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(1, at: .pi / 2), 1, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(1, at: 3 * .pi / 2), -1, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(2, at: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(2, at: .pi / 2), 0.5, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(2, at: 1.5 * .pi), -0.5, accuracy: 1e-12)
        XCTAssertEqual(Simulator.wave(0, at: .pi / 2), 1, accuracy: 1e-12)
    }

    /// A JK flip-flop becomes a block, its five pins wired to where iCircuit had them
    func testJKFlipFlopBecomesABlock() throws {
        let (circuit, warnings) = try ICircuitImport.circuit(from: header + """
        156 448 736 448 800 0
        r 352 736 448 736 0 1001
        r 352 768 448 768 0 1002
        r 352 800 448 800 0 1003
        r 544 736 640 736 0 1004
        r 544 800 640 800 0 1005
        """)
        XCTAssertEqual(warnings, [])
        let block = try XCTUnwrap(circuit.elements.first { $0.kind == .block })
        XCTAssertEqual(block.block?.terminalNames.sorted(), ["CLK", "J", "K", "Q", "QB"])
        let parts = NetlistExtractor.netlist(from: circuit)
        let flipFlop = try XCTUnwrap(parts.first { $0.kind == .block })
        func end(_ ohms: Double, _ terminal: String) -> String? {
            parts.first { $0.kind == .resistor && $0.params["resistance"] == ohms }?.connections[terminal]
        }
        XCTAssertEqual(flipFlop.connections["J"], end(1001, "b"))
        XCTAssertEqual(flipFlop.connections["CLK"], end(1002, "b"))
        XCTAssertEqual(flipFlop.connections["K"], end(1003, "b"))
        XCTAssertEqual(flipFlop.connections["Q"], end(1004, "a"))
        XCTAssertEqual(flipFlop.connections["QB"], end(1005, "a"))
        XCTAssertEqual(Set(["J", "CLK", "K", "Q", "QB"].compactMap { flipFlop.connections[$0] }).count, 5)
    }

    /// Toggling: J and K high, Q changes on each falling edge of the clock
    func testJKFlipFlopToggles() throws {
        let (circuit, _) = try ICircuitImport.circuit(from: header + """
        156 448 736 448 800 0
        R 352 736 288 736 0 0 40 5 0 0 0.5
        R 352 800 288 800 0 0 40 5 0 0 0.5
        w 352 736 448 736 0
        w 352 800 448 800 0
        R 352 768 288 768 0 2 100 2.5 2.5 0 0.5
        w 352 768 448 768 0
        220 544 736 608 736 0 Q
        x 448 640 480 640 8 20 toggles%20at%20each%20fall
        """)
        // (a note in the circuit changes nothing in the simulation)
        XCTAssertTrue(circuit.elements.contains { $0.kind == .text })
        let simulator = Simulator(circuit: circuit, timeStep: 1e-4)
        let label = try XCTUnwrap(circuit.elements.firstIndex { $0.kind == .netLabel && $0.name == "Q" })
        // the clock (100 Hz) falls at 5 ms, 15 ms, 25 ms…: Q settles to opposite levels between successive falls
        var levels: [Double] = []
        for k in 1...4 {
            while simulator.time < Double(k) * 0.01 + 0.004 { simulator.step() }
            levels.append(simulator.voltageAcross(label))
        }
        for (x, y) in zip(levels, levels.dropFirst()) { XCTAssertGreaterThan(abs(x - y), 2.5, "\(levels)") }
    }

    /// Each trace of a scope becomes a scope: on the part, or on a label at the free end of a wire
    func testScopes() throws {
        let (circuit, _) = try ICircuitImport.circuit(from: header + """
        r 0 0 64 0 0 1000
        w 64 0 128 0 0
        g 0 0 0 64 0
        o 0 0 0 0 1 1 5 1 -5 5 E0.2 0 E1.2 1 E2.2 2
        """)
        XCTAssertEqual(circuit.scopes.count, 2)
        let resistor = try XCTUnwrap(circuit.elements.first { $0.kind == .resistor })
        XCTAssertEqual(circuit.scopes.first?.elementID, resistor.id)
        let label = try XCTUnwrap(circuit.elements.first { $0.kind == .netLabel })
        XCTAssertEqual(label.name, "Scope 1")
        XCTAssertEqual(circuit.scopes.last?.elementID, label.id)
        // at the wire's free end, not where it meets the resistor
        let wire = try XCTUnwrap(circuit.elements.first { $0.kind == .wire })
        XCTAssertEqual(label.a, wire.b)
    }

    func testRecognisesTheFormat() {
        XCTAssertTrue(ICircuitImport.isICircuit(header + "r 0 0 64 0 0 1000\n"))
        XCTAssertFalse(ICircuitImport.isICircuit("{\"elements\": []}"))
        XCTAssertThrowsError(try ICircuitImport.circuit(from: "* a SPICE deck\nR1 1 0 1k\n"))
    }
}
