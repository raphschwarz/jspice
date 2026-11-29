import XCTest
@testable import CircuitKit

/// Transistors and diodes at DC against ngspice running the same `.model` cards. `crosscheck.py --devices` sweeps one
/// of a transistor's two sources (base or gate to emitter or source, collector or drain to emitter or source) while the
/// other holds, and records the currents into its base and collector (gate and drain), or sweeps the voltage across a
/// diode and records its current; JSpice solves each point here. Both solve the same equations (Gummel-Poon's, SPICE's
/// diode's, JFET's and level-1 MOSFET's) to convergence, so they agree to a few parts per million: what is left is how far
/// each converges.
final class DeviceModelTests: XCTestCase {
    struct Reference: Decodable {
        let ngspice: String
        let sweeps: [Sweep]
    }

    struct Sweep: Decodable {
        let id: String
        let note: String
        let kind: String
        let params: [String: Double]
        /// "vbe" or "vce" ("vgs" or "vds"): the source swept through `voltages`, the other held at `fixed`; "vd" across
        /// a diode
        let swept: String
        let fixed: Double
        let voltages: [Double]
        /// The currents into the transistor's base and collector (a JFET's gate and drain), or into the diode's anode
        let base: [Double]?
        let collector: [Double]?
        let gate: [Double]?
        let drain: [Double]?
        let anode: [Double]?
        /// °C, when not the parts' nominal 27 °C
        let temperature: Double?
    }

    /// Relative and absolute agreement asked of each current (the absolute part covers the picoamperes the two
    /// simulators' shunts to ground differ by)
    static let relative = 1e-5
    static let absolute = 5e-12

    /// The currents into the transistor's base and collector (gate and drain) with the sources at `vbe` and `vce`
    private func currents(_ sweep: Sweep, vbe: Double, vce: Double) throws -> (base: Double, collector: Double) {
        let kind = try XCTUnwrap(ElementKind(rawValue: sweep.kind))
        let fet = kind.isJFET || kind.isMOSFET
        let terminals = fet ? ["gate": "b", "drain": "c", "source": "GND"] : ["base": "b", "collector": "c", "emitter": "GND"]
        var circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "VBE", params: ["voltage": vbe], connections: ["plus": "b", "minus": "GND"]),
            NetlistPart(kind: .dcVoltage, name: "VCE", params: ["voltage": vce], connections: ["plus": "c", "minus": "GND"]),
            NetlistPart(kind: kind, name: "Q1", params: sweep.params, connections: terminals),
        ])
        if let temperature = sweep.temperature { circuit.settings.temperature = temperature }
        func index(_ name: String) throws -> Int { try XCTUnwrap(circuit.elements.firstIndex { $0.name == name }, name) }
        // long steps: the stored charges stop charging within three, and what is left is the DC solution
        let simulator = Simulator(circuit: circuit, timeStep: 1)
        for _ in 0..<4 { simulator.step() }
        let at = "\(sweep.id) at \(vbe) V, \(vce) V"
        XCTAssertFalse(simulator.isFailed, "\(at): \(simulator.problems)")
        // the transistor between the two sources (a source's current is what it delivers from its + terminal)
        let q1 = try index("Q1")
        XCTAssertEqual(simulator.terminalVoltage(q1, 0), vbe, accuracy: 1e-9, "\(at): control terminal")
        XCTAssertEqual(simulator.terminalVoltage(q1, 1), vce, accuracy: 1e-9, "\(at): output terminal")
        return (simulator.current(try index("VBE")), simulator.current(try index("VCE")))
    }

    /// The current into a diode's anode with `vd` across it
    private func current(_ sweep: Sweep, vd: Double) throws -> Double {
        let kind = try XCTUnwrap(ElementKind(rawValue: sweep.kind))
        var circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "VD", params: ["voltage": vd], connections: ["plus": "a", "minus": "GND"]),
            NetlistPart(kind: kind, name: "D1", params: sweep.params, connections: ["anode": "a", "cathode": "GND"]),
        ])
        if let temperature = sweep.temperature { circuit.settings.temperature = temperature }
        let simulator = Simulator(circuit: circuit, timeStep: 1)
        for _ in 0..<4 { simulator.step() }
        XCTAssertFalse(simulator.isFailed, "\(sweep.id) at \(vd) V: \(simulator.problems)")
        return simulator.current(try XCTUnwrap(circuit.elements.firstIndex { $0.name == "VD" }))
    }

    func testDevicesMatchNgspiceAtDC() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "spice-device-reference", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        var table = ["Devices at DC against \(reference.ngspice) (largest difference, parts per million of the current):"]
        func check(_ value: Double, _ expected: Double, _ what: String) -> Double {
            XCTAssertEqual(value, expected, accuracy: Self.relative * abs(expected) + Self.absolute, what)
            return abs(value - expected) / max(abs(expected), Self.absolute / Self.relative)
        }
        for sweep in reference.sweeps {
            if let anode = sweep.anode {
                var worst = 0.0
                for (k, v) in sweep.voltages.enumerated() {
                    worst = max(worst, check(try current(sweep, vd: v), anode[k], "\(sweep.id): current at \(v) V (\(sweep.note))"))
                }
                table.append("  " + sweep.id.padding(toLength: 18, withPad: " ", startingAt: 0) + String(format: "anode %8.3f ppm", worst * 1e6))
                continue
            }
            let jfet = ["njfet", "pjfet", "nmos", "pmos"].contains(sweep.kind)
            let base = try XCTUnwrap(jfet ? sweep.gate : sweep.base), collector = try XCTUnwrap(jfet ? sweep.drain : sweep.collector)
            let (control, output) = jfet ? ("gate", "drain") : ("base", "collector")
            var worstBase = 0.0, worstCollector = 0.0
            for (k, v) in sweep.voltages.enumerated() {
                let (vbe, vce) = sweep.swept == "vbe" || sweep.swept == "vgs" ? (v, sweep.fixed) : (sweep.fixed, v)
                let ours = try currents(sweep, vbe: vbe, vce: vce)
                let at = jfet ? "at VGS \(vbe) V, VDS \(vce) V (\(sweep.note))" : "at VBE \(vbe) V, VCE \(vce) V (\(sweep.note))"
                worstBase = max(worstBase, check(ours.base, base[k], "\(sweep.id): \(control) current \(at)"))
                worstCollector = max(worstCollector, check(ours.collector, collector[k], "\(sweep.id): \(output) current \(at)"))
            }
            table.append("  " + sweep.id.padding(toLength: 18, withPad: " ", startingAt: 0)
                         + "\(control) " + String(format: "%8.3f ppm  ", worstBase * 1e6)
                         + "\(output) " + String(format: "%8.3f ppm", worstCollector * 1e6))
        }
        print(table.joined(separator: "\n"))
    }

    /// An ammeter in series with each terminal of a transistor reads the current the terminal takes: the base's and
    /// the collector's from their sources, the emitter's their sum
    func testAmmetersReadATransistorsCurrents() throws {
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "VCC", params: ["voltage": 9], connections: ["plus": "vcc", "minus": "GND"]),
            NetlistPart(kind: .resistor, name: "RB", params: ["resistance": 470_000], connections: ["a": "vcc", "b": "vb"]),
            NetlistPart(kind: .ammeter, name: "AB", params: [:], connections: ["in": "vb", "out": "b"]),
            NetlistPart(kind: .resistor, name: "RC", params: ["resistance": 2200], connections: ["a": "vcc", "b": "vc"]),
            NetlistPart(kind: .ammeter, name: "AC", params: [:], connections: ["in": "vc", "out": "c"]),
            NetlistPart(kind: .npn, name: "Q1", params: ["beta": 200], connections: ["base": "b", "collector": "c", "emitter": "e"]),
            NetlistPart(kind: .ammeter, name: "AE", params: [:], connections: ["in": "e", "out": "GND"]),
        ])
        func index(_ name: String) throws -> Int { try XCTUnwrap(circuit.elements.firstIndex { $0.name == name }, name) }
        let simulator = Simulator(circuit: circuit, timeStep: 1e-4)
        for _ in 0..<20 { simulator.step() }
        let q1 = try index("Q1")
        let vb = simulator.terminalVoltage(q1, 0), vc = simulator.terminalVoltage(q1, 1)
        let base = (9 - vb) / 470_000, collector = (9 - vc) / 2200
        let readings = "AB \(simulator.current(try index("AB"))) A, AC \(simulator.current(try index("AC"))) A, AE "
            + "\(simulator.current(try index("AE"))) A; through RB \(base) A, RC \(collector) A, Q1 \(simulator.current(q1)) A"
        XCTAssertEqual(simulator.current(try index("AB")), base, accuracy: base * 1e-6, readings)
        XCTAssertEqual(simulator.current(try index("AC")), collector, accuracy: collector * 1e-6, readings)
        XCTAssertEqual(simulator.current(try index("AE")), base + collector, accuracy: collector * 1e-6, readings)
    }

    /// A manufacturer's card, read from a netlist, is the transistor it describes: every parameter JSpice models kept
    /// under its own key, and what it leaves out named
    func testImportedCardKeepsEveryParameter() throws {
        let text = """
        card import
        VCC vcc 0 12
        Q1 vcc b 0 QX
        RB vcc b 1meg
        .model QX NPN(IS=6.734f XTI=3 EG=1.11 VAF=74.03 BF=416.4 NE=1.259 ISE=6.734f IKF=66.78m XTB=1.5 BR=.7371
        + NC=2 ISC=0 IKR=0 RC=1 CJC=3.638p MJC=.3085 VJC=.75 FC=.5 CJE=4.493p MJE=.2593 VJE=.75 TR=239.5n TF=301.2p
        + ITF=.4 VTF=4 XTF=2 RB=10 PTF=12)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        let q1 = try XCTUnwrap(imported.parts.first { $0.name == "Q1" })
        XCTAssertEqual(q1.params["vaf"], 74.03)
        XCTAssertEqual(q1.params["beta"], 416.4)
        XCTAssertEqual(try XCTUnwrap(q1.params["ikf"]), 66.78e-3, accuracy: 1e-15)
        XCTAssertEqual(q1.params["rb"], 10)
        XCTAssertEqual(try XCTUnwrap(q1.params["tr"]), 239.5e-9, accuracy: 1e-20)
        XCTAssertEqual(q1.params["br"], 0.7371)
        XCTAssertEqual(q1.params["cjc"], 3.638e-12)
        XCTAssertEqual(q1.params["ptf"], 12, "excess phase is the transistor's too")
        XCTAssertFalse(imported.warnings.contains { $0.contains("PTF") }, "\(imported.warnings)")
        // and it exports as the same card
        let (circuit, _) = try SpiceNetlist.circuit(from: text)
        let deck = SpiceNetlist.export(circuit)
        for word in ["VAF=74.03", "BF=416.4", "IKF=0.06678", "RB=10", "RC=1", "TR=2.395e-07", "XTB=1.5", "BR=0.7371"] {
            XCTAssertTrue(deck.contains(word), "\(word) in \(deck)")
        }
    }

    /// A diode's card the same way: a rectifier's (BV at its rating) stays a diode, one breaking down below 40 V is
    /// drawn as a Zener, and both export as the cards they were (a Zener's BV included at JSpice's default)
    func testImportedDiodeCardKeepsEveryParameter() throws {
        let text = """
        diode cards
        V1 in 0 SIN(0 10 1k)
        R1 in a 1k
        D1 a 0 DR
        R2 in z 1k
        D2 0 z DZ
        .model DR D(IS=2.5n RS=0.6 N=1.8 CJO=4p M=0.33 VJ=0.7 TT=6n BV=100 IBV=100n IKF=0.1 EG=1.11 XTI=3 TCV=0)
        .model DZ D(IS=1f N=1.1 RS=2 BV=5.1 IBV=5m NBV=1.5 CJO=50p ISR=1n CTA=1m)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        let d1 = try XCTUnwrap(imported.parts.first { $0.name == "D1" })
        XCTAssertEqual(d1.kind, .diode)
        XCTAssertEqual(d1.params["rs"], 0.6)
        XCTAssertEqual(d1.params["bv"], 100)
        XCTAssertEqual(try XCTUnwrap(d1.params["ibv"]), 100e-9, accuracy: 1e-20)
        XCTAssertEqual(d1.params["ikf"], 0.1)
        XCTAssertEqual(d1.params["m"], 0.33)
        let d2 = try XCTUnwrap(imported.parts.first { $0.name == "D2" })
        XCTAssertEqual(d2.kind, .zener)
        XCTAssertEqual(d2.params["breakdown"], 5.1)
        XCTAssertEqual(d2.params["nbv"], 1.5)
        XCTAssertEqual(d2.params["isr"], 1e-9)
        XCTAssertTrue(imported.warnings.contains { $0.contains("D2") && $0.contains("CTA") && !$0.contains("ISR") }, "\(imported.warnings)")
        XCTAssertFalse(imported.warnings.contains { $0.contains("D1") }, "TCV=0 makes no difference: \(imported.warnings)")
        let (circuit, _) = try SpiceNetlist.circuit(from: text)
        let deck = SpiceNetlist.export(circuit)
        for word in ["RS=0.6", "BV=100", "IBV=1e-07", "IKF=0.1", "M=0.33", "VJ=0.7", "TT=6e-09", "BV=5.1", "IBV=0.005", "NBV=1.5"] {
            XCTAssertTrue(deck.contains(word), "\(word) in \(deck)")
        }
        // a drawn Zener at its defaults keeps its breakdown voltage
        let drawn = try SchematicLayout.layout([
            NetlistPart(kind: .zener, name: "DZ1", params: [:], connections: ["anode": "GND", "cathode": "z"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 1000], connections: ["a": "z", "b": "GND"]),
        ])
        XCTAssertTrue(SpiceNetlist.export(drawn).contains("BV=5.1 IBV=0.005"), SpiceNetlist.export(drawn))
    }

    /// A diode card's sidewall (per unit of the perimeter PJ, from the line or its model, times M), recombination and
    /// tunnelling currents and temperature coefficients are read and written back as a card ngspice reads the same
    func testImportedDiodeSidewallAndTunnelling() throws {
        let text = """
        sidewall
        V1 in 0 5
        R1 in a 1k
        D1 a 0 DS PJ=4
        D2 a 0 DS 2 M=3
        D3 a 0 DP
        .model DS D(IS=1e-14 JSW=2e-15 NS=1.2 CJO=1p CJSW=0.5p PHP=0.8 MJSW=0.25 FCS=0.6 ISR=3e-11 NR=2.2 JTUN=1e-13
        + JTUNSW=4e-14 NTUN=25 XTITUN=4 KEG=0.9 TCV=0.01 TRS=2m TRS2=1e-5 TTT1=3m TTT2=1e-5 TM1=1m TM2=5e-6 RS=2)
        .model DP D(IS=1e-14 ISW=1e-15 PJ=2)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        XCTAssertTrue(imported.warnings.isEmpty, "\(imported.warnings)")
        func p(_ name: String, _ key: String) throws -> Double {
            try XCTUnwrap(imported.parts.first { $0.name == name }?.params[key], "\(name) \(key)")
        }
        // the line's perimeter
        XCTAssertEqual(try p("D1", "isw"), 8e-15, accuracy: 1e-27)
        XCTAssertEqual(try p("D1", "cjsw"), 2e-12, accuracy: 1e-24)
        XCTAssertEqual(try p("D1", "jtunsw"), 1.6e-13, accuracy: 1e-25)
        XCTAssertEqual(try p("D1", "jtun"), 1e-13, accuracy: 1e-25)
        for (key, value) in [("ns", 1.2), ("vjsw", 0.8), ("mjsw", 0.25), ("fcs", 0.6), ("isr", 3e-11), ("nr", 2.2), ("ntun", 25),
                             ("xtitun", 4), ("keg", 0.9), ("tcv", 0.01), ("trs1", 2e-3), ("trs2", 1e-5), ("ttt1", 3e-3),
                             ("ttt2", 1e-5), ("tm1", 1e-3), ("tm2", 5e-6)] {
            XCTAssertEqual(try p("D1", key), value, accuracy: abs(value) * 1e-12, key)
        }
        // no perimeter, no sidewall; an area of 2 and M of 3 scale the junction's currents
        XCTAssertEqual(try p("D2", "isw"), 0)
        XCTAssertEqual(try p("D2", "cjsw"), 0)
        XCTAssertEqual(try p("D2", "jtun"), 6e-13, accuracy: 1e-25)
        XCTAssertEqual(try p("D2", "isr"), 18e-11, accuracy: 1e-23)
        XCTAssertEqual(try p("D2", "rs"), 2.0 / 6, accuracy: 1e-12)
        // the model's perimeter, and ISW for JSW
        XCTAssertEqual(try p("D3", "isw"), 2e-15, accuracy: 1e-27)
        // written back for a perimeter of 1
        let (circuit, _) = try SpiceNetlist.circuit(from: text)
        let deck = SpiceNetlist.export(circuit)
        for word in ["JSW=8e-15", "NS=1.2", "CJP=2e-12", "PHP=0.8", "MJSW=0.25", "FCS=0.6", "ISR=3e-11", "NR=2.2", "JTUN=1e-13",
                     "JTUNSW=1.6e-13", "NTUN=25", "XTITUN=4", "KEG=0.9", "TCV=0.01", "TRS1=0.002", "TRS2=1e-05", "TTT1=0.003",
                     "TM1=0.001", "TM2=5e-06", "PJ=1"] {
            XCTAssertTrue(deck.contains(word), "\(word) in \(deck)")
        }
        let reread = SpiceNetlist.parse(deck)
        XCTAssertEqual(reread.parts.first { $0.name == "D1" }?.params["isw"] ?? 0, 8e-15, accuracy: 1e-27)
        XCTAssertTrue(reread.warnings.isEmpty, "\(reread.warnings)")
    }

    /// A transistor's substrate junction, excess phase and resistances' temperature coefficients are read from its card
    /// and written back; a fourth node on its line, when not ground, is its substrate terminal; what is still left out
    /// is named
    func testImportedSubstrateAndExcessPhase() throws {
        let text = """
        substrate
        VCC vcc 0 5
        VEE vee 0 -5
        VB b 0 0.7
        Q1 vcc b 0 vee QS
        Q2 vcc b 0 0 QS 2
        Q3 vcc b 0 QL
        .model QS NPN(IS=1e-15 BF=120 TF=0.4n PTF=30 ISS=2e-14 NS=1.1 CCS=3p PS=0.6 MS=0.4 RB=50 TRB1=2m TRC1=1m RC=5
        + TIKF1=1m TLEV=0)
        .model QL PNP(IS=1e-15 BF=80 ISS=1e-14 SUBS=-1)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        let q1 = try XCTUnwrap(imported.parts.first { $0.name == "Q1" })
        XCTAssertEqual(q1.params["substrate"], 1)
        XCTAssertEqual(q1.connections["substrate"], "vee")
        XCTAssertEqual(q1.params["ptf"], 30)
        XCTAssertEqual(q1.params["iss"], 2e-14)
        XCTAssertEqual(q1.params["ns"], 1.1)
        XCTAssertEqual(q1.params["cjs"], 3e-12, "CCS is CJS")
        XCTAssertEqual(q1.params["vjs"], 0.6)
        XCTAssertEqual(q1.params["mjs"], 0.4)
        XCTAssertEqual(q1.params["trb1"], 2e-3)
        XCTAssertEqual(q1.params["trc1"], 1e-3)
        XCTAssertTrue(imported.warnings.contains { $0.contains("Q1") && $0.contains("TIKF1") }, "\(imported.warnings)")
        XCTAssertFalse(imported.warnings.contains { $0.contains("ISS") || $0.contains("TRB1") || $0.contains("TLEV") }, "\(imported.warnings)")
        // a substrate at ground is where JSpice has it without a terminal; the area scales its junction too
        let q2 = try XCTUnwrap(imported.parts.first { $0.name == "Q2" })
        XCTAssertNil(q2.params["substrate"])
        XCTAssertEqual(try XCTUnwrap(q2.params["iss"]), 4e-14, accuracy: 1e-24)
        XCTAssertEqual(try XCTUnwrap(q2.params["cjs"]), 6e-12, accuracy: 1e-22)
        XCTAssertEqual(imported.parts.first { $0.name == "Q3" }?.params["subs"], -1)
        let (circuit, _) = try SpiceNetlist.circuit(from: text)
        let drawn = try XCTUnwrap(circuit.elements.first { $0.name == "Q1" })
        XCTAssertEqual(drawn.terminalNames, ["base", "collector", "emitter", "substrate"])
        XCTAssertEqual(drawn.posts.count, 4)
        // the substrate junction, reverse biased from -5 V, takes nothing to speak of; the transistor works
        let point = try XCTUnwrap(Simulator.operatingPoint(circuit))
        let index = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "Q1" })
        XCTAssertEqual(point.terminalVoltage(index, 3), -5, accuracy: 1e-6)
        XCTAssertGreaterThan(point.current(index), 1e-4)
        let deck = SpiceNetlist.export(circuit)
        XCTAssertTrue(deck.contains("Q1 vcc b 0 vee Q_Q1"), deck)
        XCTAssertTrue(deck.contains("Q2 vcc b 0 Q_Q2"), deck)
        for word in ["PTF=30", "ISS=2e-14", "NS=1.1", "CJS=3e-12", "VJS=0.6", "MJS=0.4", "TRB1=0.002", "TRC1=0.001", "SUBS=-1"] {
            XCTAssertTrue(deck.contains(word), "\(word) in \(deck)")
        }
    }

    /// A MOSFET card of level 2 or 3 keeps its level and its channel's size, with what ngspice works out of its process
    /// parameters; its bulk on a net of its own is a fourth terminal; and it exports as a card ngspice reads the same
    func testImportedMOSFETCardsKeepTheirLevelAndBulk() throws {
        let text = """
        mos levels
        VDD vdd 0 5
        VB bb 0 -1
        VG g 0 2
        M1 vdd g 0 bb N3 W=40u L=2u AD=120p AS=160p PD=46u PS=48u
        M2 vdd g 0 0 N2 W=30u L=2.5u
        M3 vdd g 0 0 N9 W=30u L=2.5u
        .model N3 NMOS(LEVEL=3 TOX=25n NSUB=2e16 U0=580 VMAX=1.8e5 XJ=0.25u LD=0.2u THETA=0.06 ETA=0.4 KAPPA=0.5 CJSW=4e-10
        + MJSW=0.3 JS=1e-4)
        .model N2 NMOS(LEVEL=2 VTO=0.7 TOX=30n UCRIT=6e4 UEXP=0.12 LAMBDA=0.02)
        .model N9 NMOS(LEVEL=49 VTO=0.7)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        let m1 = try XCTUnwrap(imported.parts.first { $0.name == "M1" })
        XCTAssertEqual(m1.params["level"], 3)
        XCTAssertEqual(m1.params["bulk"], 1)
        XCTAssertEqual(m1.connections["bulk"], "bb")
        XCTAssertEqual(try XCTUnwrap(m1.params["l"]), 1.6e-6, accuracy: 1e-15, "L less twice LD")
        XCTAssertEqual(try XCTUnwrap(m1.params["w"]), 40e-6, accuracy: 1e-15)
        XCTAssertEqual(m1.params["theta"], 0.06)
        XCTAssertEqual(try XCTUnwrap(m1.params["cbdsw"]), 4e-10 * 46e-6, accuracy: 1e-24)
        XCTAssertEqual(try XCTUnwrap(m1.params["saturationCurrent"]), 1.2e-14, accuracy: 1e-24)
        XCTAssertEqual(try XCTUnwrap(m1.params["saturationCurrentS"]), 1.6e-14, accuracy: 1e-24)
        // the oxide's capacitance for the whole channel, and KP from U0
        let perArea = 3.9 * 8.854214871e-12 / 25e-9
        XCTAssertEqual(try XCTUnwrap(m1.params["cox"]), perArea * 40e-6 * 1.6e-6, accuracy: 1e-22)
        XCTAssertEqual(try XCTUnwrap(m1.params["beta"]), 580e-4 * perArea * 40 / 1.6, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(m1.params["threshold"]), 0.3, accuracy: 0.15, "worked out from NSUB")
        XCTAssertFalse(imported.warnings.contains { $0.contains("M1") }, "\(imported.warnings)")
        let m2 = try XCTUnwrap(imported.parts.first { $0.name == "M2" })
        XCTAssertEqual(m2.params["level"], 2)
        XCTAssertNil(m2.params["bulk"])
        XCTAssertEqual(m2.params["ucrit"], 6e4)
        XCTAssertEqual(m2.params["lambda"], 0.02)
        // a level JSpice has not is said, and read as level 1
        XCTAssertTrue(imported.warnings.contains { $0.contains("M3") && $0.contains("level 49") }, "\(imported.warnings)")
        XCTAssertNil(imported.parts.first { $0.name == "M3" }?.params["level"])
        // drawn, the bulk is a terminal, and the deck has it as the fourth node with the card's level
        let (circuit, _) = try SpiceNetlist.circuit(from: text)
        let drawn = try XCTUnwrap(circuit.elements.first { $0.name == "M1" })
        XCTAssertEqual(drawn.terminalNames, ["gate", "drain", "source", "bulk"])
        XCTAssertEqual(drawn.posts.count, 4)
        XCTAssertEqual(try XCTUnwrap(circuit.elements.first { $0.name == "M2" }).posts.count, 3)
        let simulator = Simulator(circuit: circuit, timeStep: 1e-9)
        for _ in 0..<50 { simulator.step() }
        XCTAssertFalse(simulator.isFailed, "\(simulator.problems)")
        let index = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "M1" })
        XCTAssertEqual(simulator.terminalVoltage(index, 3), -1, accuracy: 1e-6, "the bulk on its own net")
        let deck = SpiceNetlist.export(circuit)
        XCTAssertTrue(deck.contains("M1 vdd g 0 bb M_M1 L=2e-06 W=4e-05 PD="), deck)
        for word in ["LEVEL=3", "THETA=0.06", "ETA=0.4", "KAPPA=0.5", "NSUB=2e+16", "LD=2e-07", "CJSW=1 MJSW=0.3", "JS=1", "LEVEL=2", "UCRIT=60000"] {
            XCTAssertTrue(deck.contains(word), "\(word) in \(deck)")
        }
        // and the exported deck reads back as the same transistor
        let again = SpiceNetlist.parse(deck)
        let back = try XCTUnwrap(again.parts.first { $0.name == "M1" })
        for key in ["level", "bulk", "l", "w", "theta", "eta", "kappa", "nsub", "xj", "ld", "vmax", "threshold", "beta", "gamma", "phi", "cox",
                    "cbdsw", "cbssw", "saturationCurrent", "saturationCurrentS"] {
            let (was, now) = (m1.params[key] ?? 0, back.params[key] ?? 0)
            XCTAssertEqual(now, was, accuracy: 2e-5 * abs(was), "\(key) (a deck's numbers have six digits)")
        }
    }

    /// The internal nodes a transistor's resistances add: none at JSpice's defaults, one for each resistance given
    func testResistancesAddInternalNodes() throws {
        func nodes(_ params: [String: Double]) throws -> Int {
            let circuit = try SchematicLayout.layout([
                NetlistPart(kind: .dcVoltage, name: "V1", params: ["voltage": 5], connections: ["plus": "vcc", "minus": "GND"]),
                NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 100_000], connections: ["a": "vcc", "b": "b"]),
                NetlistPart(kind: .npn, name: "Q1", params: params, connections: ["base": "b", "collector": "vcc", "emitter": "GND"]),
            ])
            let simulator = Simulator(circuit: circuit, timeStep: 1e-5)
            return simulator.nodes(of: try XCTUnwrap(circuit.elements.firstIndex { $0.name == "Q1" })).count
        }
        XCTAssertEqual(try nodes([:]), 3)
        XCTAssertEqual(try nodes(["rb": 10]), 4)
        XCTAssertEqual(try nodes(["rb": 10, "rc": 1, "re": 0.5]), 6)
    }
}
