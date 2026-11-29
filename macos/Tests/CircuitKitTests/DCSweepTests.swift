import XCTest
@testable import CircuitKit

/// DC sweeps against ngspice's .dc of the same circuits (`crosscheck.py --dc`): a source, a resistor or the
/// temperature stepped, one axis or two nested, capacitors open and inductors shorted. Both solve the same equations to
/// convergence at every point, so they agree to a few parts per million of each voltage and current.
final class DCSweepTests: XCTestCase {
    struct Reference: Decodable {
        let ngspice: String
        let cases: [Case]
    }

    struct Case: Decodable {
        let id: String
        let note: String
        let axes: [Axis]
        /// Points on each curve and curves; the values run curve after curve
        let points: Int
        let curves: Int
        let probes: [Probe]
        let currents: [Current]
        let parts: [Part]
        /// The relative agreement asked of this case, when not `relative`, and the absolute one of its voltages, when
        /// not `absoluteVoltage` (where the reference deck is itself an approximation: see the case's note)
        let tolerance: Double?
        let absolute: Double?
    }

    struct Axis: Decodable {
        /// The part stepped; nil: the temperature
        let part: String?
        let start: Double
        let stop: Double
        let step: Double
    }

    struct Probe: Decodable {
        let net: String
        let part: String
        let terminal: String
        let values: [Double]
    }

    struct Current: Decodable {
        /// A voltage source: the current it delivers from its plus terminal
        let source: String
        let values: [Double]
    }

    struct Part: Decodable {
        let kind: String
        let name: String
        let params: [String: Double]
        let connections: [String: String]
    }

    /// Agreement asked of each voltage and current: relative, and an absolute part for values near zero (a voltage of
    /// nanovolts across the shunts to ground, a current of picoamperes through them: ngspice also shunts a bipolar
    /// transistor's collector to its substrate, at ground, with gmin, 12 pA at 12 V)
    static let relative = 2e-6
    static let absoluteVoltage = 2e-9
    static let absoluteCurrent = 2e-11

    private func circuit(_ parts: [Part]) throws -> Circuit {
        try SchematicLayout.layout(parts.map { part -> NetlistPart in
            NetlistPart(kind: try XCTUnwrap(ElementKind(rawValue: part.kind)), name: part.name, params: part.params,
                        connections: part.connections)
        })
    }

    private func sweep(_ test: Case, in circuit: Circuit) throws -> DCSweep {
        func axis(_ a: Axis) throws -> DCSweep.Axis {
            guard let part = a.part else { return DCSweep.Axis(elementID: nil, start: a.start, stop: a.stop, step: a.step) }
            let element = try XCTUnwrap(circuit.elements.first { $0.name == part }, "\(test.id): \(part)")
            return DCSweep.Axis(elementID: element.id, start: a.start, stop: a.stop, step: a.step)
        }
        return DCSweep(primary: try axis(test.axes[0]), secondary: test.axes.count > 1 ? try axis(test.axes[1]) : nil)
    }

    func testDCSweepsMatchNgspice() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "spice-dc-reference", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        var table = ["DC sweeps against \(reference.ngspice) (largest difference, parts per million):"]
        var points = 0
        for test in reference.cases {
            let circuit = try circuit(test.parts)
            let sweep = try sweep(test, in: circuit)
            XCTAssertNil(sweep.problem(in: circuit), test.id)
            let result = Simulator.dcSweep(circuit, sweep)
            XCTAssertEqual(result.problems, [], test.id)
            XCTAssertEqual(result.unconverged, 0, "\(test.id): points not solved")
            XCTAssertEqual(result.values.count, test.points, "\(test.id): points on a curve")
            XCTAssertEqual(result.curves.count, test.curves, "\(test.id): curves")
            guard result.values.count == test.points, result.curves.count == test.curves else { continue }
            points += test.points * test.curves
            var worstVoltage = 0.0, worstCurrent = 0.0
            let relative = test.tolerance ?? Self.relative
            let absoluteVoltage = test.absolute ?? Self.absoluteVoltage
            for probe in test.probes {
                let index = try XCTUnwrap(circuit.elements.firstIndex { $0.name == probe.part }, test.id)
                let terminal = try XCTUnwrap(circuit.elements[index].kind.terminalNames.firstIndex(of: probe.terminal), test.id)
                for curve in 0..<test.curves {
                    let ours = result.terminalVoltages(index, terminal, curve: curve)
                    for k in 0..<test.points {
                        let expected = probe.values[curve * test.points + k]
                        XCTAssertEqual(ours[k], expected, accuracy: relative * abs(expected) + absoluteVoltage,
                                       "\(test.id): V(\(probe.net)) at point \(k) of curve \(curve) (\(result.values[k]))")
                        worstVoltage = max(worstVoltage, abs(ours[k] - expected) / max(abs(expected), absoluteVoltage / relative))
                    }
                }
            }
            for current in test.currents {
                let index = try XCTUnwrap(circuit.elements.firstIndex { $0.name == current.source }, test.id)
                for curve in 0..<test.curves {
                    let ours = result.values(.current, of: index, curve: curve)
                    for k in 0..<test.points {
                        let expected = current.values[curve * test.points + k]
                        XCTAssertEqual(ours[k], expected, accuracy: relative * abs(expected) + Self.absoluteCurrent,
                                       "\(test.id): I(\(current.source)) at point \(k) of curve \(curve) (\(result.values[k]))")
                        worstCurrent = max(worstCurrent, abs(ours[k] - expected) / max(abs(expected), Self.absoluteCurrent / relative))
                    }
                }
            }
            table.append("  " + test.id.padding(toLength: 28, withPad: " ", startingAt: 0)
                         + String(format: "%3d x %3d  voltages %8.4f ppm  currents %8.4f ppm", test.curves, test.points,
                                  worstVoltage * 1e6, worstCurrent * 1e6))
        }
        table.append("  \(reference.cases.count) circuits, \(points) points")
        print(table.joined(separator: "\n"))
    }

    /// An axis's values are counted as ngspice counts them: by adding the step, the stop included when a whole number
    /// of steps reaches it (within rounding), whichever way the step's sign points
    func testAxisValues() {
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 0, stop: 1, step: 0.25).values, [0, 0.25, 0.5, 0.75, 1])
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 0, stop: 0.3, step: 0.1).values.count, 4, "0.1 added three times is 0.3 within rounding")
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 1, stop: 0, step: 0.5).values, [1, 0.5, 0])
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 1, stop: 0, step: -0.5).values, [1, 0.5, 0])
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 0, stop: 1, step: 0.4).values.count, 3)
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 2, stop: 2, step: 1).values, [2])
        XCTAssertEqual(DCSweep.Axis(elementID: nil, start: 0, stop: 1, step: 0).values, [])
    }

    /// At DC a capacitor is open and an inductor a short that still reads its current; a sine source rests at its
    /// offset and a square wave at its low level
    func testReactiveParts() throws {
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "V1", params: ["voltage": 0], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .inductor, name: "L1", params: ["inductance": 0.1], connections: ["a": "in", "b": "mid"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 1000], connections: ["a": "mid", "b": "out"]),
            NetlistPart(kind: .capacitor, name: "C1", params: ["capacitance": 1e-6, "initialVoltage": 3], connections: ["a": "out", "b": "GND"]),
            NetlistPart(kind: .resistor, name: "R2", params: ["resistance": 3000], connections: ["a": "out", "b": "sq"]),
            NetlistPart(kind: .squareVoltage, name: "V2", params: ["low": 1, "high": 5, "frequency": 100], connections: ["plus": "sq", "minus": "ac"]),
            NetlistPart(kind: .acVoltage, name: "V3", params: ["offset": 0.5, "amplitude": 2, "frequency": 50], connections: ["plus": "ac", "minus": "GND"]),
        ])
        func index(_ name: String) throws -> Int { try XCTUnwrap(circuit.elements.firstIndex { $0.name == name }) }
        let sweep = DCSweep(primary: .init(elementID: circuit.elements[try index("V1")].id, start: 0, stop: 8, step: 4))
        let result = Simulator.dcSweep(circuit, sweep)
        XCTAssertEqual(result.problems, [])
        XCTAssertEqual(result.unconverged, 0)
        let out = result.values(.voltage, of: try index("C1"), curve: 0)
        let coil = result.values(.current, of: try index("L1"), curve: 0)
        let coilVoltage = result.values(.voltage, of: try index("L1"), curve: 0)
        for (k, v) in result.values.enumerated() {
            // V1 through 1 kΩ, and V2 + V3 at rest (1.5 V) through 3 kΩ, to the open capacitor's node (each node shunted
            // to ground by 1 TΩ, which takes a few nanovolts)
            XCTAssertEqual(out[k], (3 * v + 1.5) / 4, accuracy: 1e-7)
            XCTAssertEqual(coil[k], (v - 1.5) / 4000, accuracy: 1e-10, "the inductor carries the current from V1 on")
            XCTAssertEqual(coilVoltage[k], 0, accuracy: 1e-12)
        }
        XCTAssertEqual(result.values(.current, of: try index("C1"), curve: 0).map { abs($0) }.max() ?? 1, 0, accuracy: 1e-15)
        // and the operating point alone
        let point = try XCTUnwrap(Simulator.operatingPoint(circuit))
        XCTAssertEqual(point.voltageAcross(try index("C1")), (3 * 0 + 1.5) / 4, accuracy: 1e-7)
        XCTAssertEqual(point.time, 0, "time stands still at DC")
    }

    /// A circuit with hysteresis is traced in the sweep's direction, each point from the one before: a Schmitt trigger
    /// of two transistors switches at different inputs going up and coming down
    func testHysteresisFollowsTheSweep() throws {
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "VCC", params: ["voltage": 9], connections: ["plus": "vcc", "minus": "GND"]),
            NetlistPart(kind: .dcVoltage, name: "VIN", params: ["voltage": 0], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .resistor, name: "RB", params: ["resistance": 10_000], connections: ["a": "in", "b": "b1"]),
            NetlistPart(kind: .npn, name: "Q1", params: [:], connections: ["base": "b1", "collector": "c1", "emitter": "e"]),
            NetlistPart(kind: .resistor, name: "RC1", params: ["resistance": 4700], connections: ["a": "vcc", "b": "c1"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 22_000], connections: ["a": "c1", "b": "b2"]),
            NetlistPart(kind: .resistor, name: "R2", params: ["resistance": 47_000], connections: ["a": "b2", "b": "GND"]),
            NetlistPart(kind: .npn, name: "Q2", params: [:], connections: ["base": "b2", "collector": "out", "emitter": "e"]),
            NetlistPart(kind: .resistor, name: "RC2", params: ["resistance": 2200], connections: ["a": "vcc", "b": "out"]),
            NetlistPart(kind: .resistor, name: "RE", params: ["resistance": 1000], connections: ["a": "e", "b": "GND"]),
        ])
        func index(_ name: String) throws -> Int { try XCTUnwrap(circuit.elements.firstIndex { $0.name == name }) }
        let vin = circuit.elements[try index("VIN")].id
        let q2 = try index("Q2")
        func threshold(from start: Double, to stop: Double) throws -> Double {
            let result = Simulator.dcSweep(circuit, DCSweep(primary: .init(elementID: vin, start: start, stop: stop, step: 0.01)))
            XCTAssertEqual(result.problems, [])
            XCTAssertEqual(result.unconverged, 0)
            let out = result.terminalVoltages(q2, 1, curve: 0)
            let high = out[0] > 7.5
            return result.values[try XCTUnwrap(out.firstIndex { ($0 > 7.5) != high })]
        }
        let rising = try threshold(from: 0, to: 5), falling = try threshold(from: 5, to: 0)
        XCTAssertGreaterThan(rising, falling + 0.1, "switches on at \(rising) V going up and off at \(falling) V coming down")
    }

    /// What a sweep cannot run on is said, not tried
    func testProblems() throws {
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .dcVoltage, name: "V1", params: ["voltage": 5], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 1000], connections: ["a": "in", "b": "GND"]),
            NetlistPart(kind: .capacitor, name: "C1", params: [:], connections: ["a": "in", "b": "GND"]),
        ])
        let v1 = try XCTUnwrap(circuit.elements.first { $0.name == "V1" }).id
        let c1 = try XCTUnwrap(circuit.elements.first { $0.name == "C1" }).id
        XCTAssertNil(DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 1)).problem(in: circuit))
        XCTAssertNotNil(DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 0)).problem(in: circuit))
        XCTAssertNotNil(DCSweep(primary: .init(elementID: UUID(), start: 0, stop: 5, step: 1)).problem(in: circuit))
        XCTAssertNotNil(DCSweep(primary: .init(elementID: c1, start: 0, stop: 5, step: 1)).problem(in: circuit), "a capacitor has nothing a DC sweep steps")
        XCTAssertNil(DCSweep(primary: .init(elementID: c1, parameter: "capacitance", start: 1e-9, stop: 5e-9, step: 1e-9)).problem(in: circuit),
                     "any parameter of a part can be named")
        XCTAssertNotNil(DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 1),
                                secondary: .init(elementID: v1, start: 0, stop: 5, step: 1)).problem(in: circuit))
        XCTAssertNotNil(DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 1e-6)).problem(in: circuit), "too many points")
        let result = Simulator.dcSweep(circuit, DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 0)))
        XCTAssertFalse(result.problems.isEmpty)
        XCTAssertTrue(result.curves.isEmpty)
        // a sweep that is stopped says so, with the points it reached
        var visited = 0
        let stopped = Simulator.dcSweep(circuit, DCSweep(primary: .init(elementID: v1, start: 0, stop: 5, step: 1))) {
            visited += 1
            return visited > 3
        }
        XCTAssertTrue(stopped.stopped)
        XCTAssertEqual(stopped.curves.first?.converged.count, 3)
    }

    /// A deck's .dc line becomes the circuit's sweep, and is written back: a source, a nested pair, a resistor and the
    /// temperature; a 0 V source it sweeps stays a source
    func testSpiceNetlistDC() throws {
        let text = """
        dc sweep
        VCE c 0 0
        IB 0 b 10u
        Q1 c b 0 QX
        RL c out 1k
        VO out 0 DC 0
        .model QX NPN(IS=1e-14 BF=120)
        .param top=5
        .dc VCE 0 {top} 0.5 IB 10u 30u 10u
        .end
        """
        let imported = SpiceNetlist.parse(text)
        XCTAssertEqual(imported.dc.map(\.name), ["VCE", "IB"])
        XCTAssertEqual(imported.dc.first, SpiceNetlist.DCAxis(name: "VCE", start: 0, stop: 5, step: 0.5))
        XCTAssertEqual(imported.dc.last?.stop ?? 0, 30e-6, accuracy: 1e-15)
        XCTAssertEqual(imported.parts.first { $0.name == "VCE" }?.kind, .dcVoltage, "swept: a source, not an ammeter")
        XCTAssertEqual(imported.parts.first { $0.name == "VO" }?.kind, .ammeter)
        let (circuit, warnings) = try SpiceNetlist.circuit(from: text)
        XCTAssertEqual(warnings, [])
        let sweep = try XCTUnwrap(circuit.dcSweep)
        XCTAssertEqual(circuit[try XCTUnwrap(sweep.primary.elementID)]?.name, "VCE")
        XCTAssertEqual(circuit[try XCTUnwrap(sweep.secondary?.elementID)]?.name, "IB")
        XCTAssertEqual(sweep.primary.values.count, 11)
        XCTAssertEqual(sweep.secondary?.values.count, 3)
        let deck = SpiceNetlist.export(circuit)
        XCTAssertTrue(deck.contains(".dc VCE 0 5 0.5 IB 1e-05 3e-05 1e-05"), deck)
        // it runs: at 5 V the source feeds 5 mA to the load and the collector 120 times each curve's base current
        let result = Simulator.dcSweep(circuit, sweep)
        XCTAssertEqual(result.problems, [])
        XCTAssertEqual(result.unconverged, 0)
        let vce = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "VCE" })
        let last = (0..<3).map { result.values(.current, of: vce, curve: $0).last ?? 0 }
        for (k, current) in last.enumerated() {
            XCTAssertEqual(current, 5e-3 + 120 * Double(k + 1) * 10e-6, accuracy: 2e-6, "curve \(k)")
        }
        // the sweep is saved with the circuit
        let saved = try JSONDecoder().decode(Circuit.self, from: JSONEncoder().encode(circuit))
        XCTAssertEqual(saved.dcSweep, sweep)

        // a resistor, and the temperature
        let other = """
        more sweeps
        V1 in 0 5
        R1 in out 1k
        R2 out 0 1k
        .dc R2 500 2k 500 TEMP -40 85 25
        .end
        """
        let (second, _) = try SpiceNetlist.circuit(from: other)
        let axes = try XCTUnwrap(second.dcSweep)
        XCTAssertEqual(second[try XCTUnwrap(axes.primary.elementID)]?.name, "R2")
        XCTAssertNil(axes.secondary?.elementID)
        XCTAssertTrue(SpiceNetlist.export(second).contains(".dc R2 500 2000 500 TEMP -40 85 25"), SpiceNetlist.export(second))
        // a .dc of something that is not there is said, and left out
        let (third, said) = try SpiceNetlist.circuit(from: "t\nV1 in 0 5\nR1 in 0 1k\n.dc VX 0 1 0.1\n.end\n")
        XCTAssertNil(third.dcSweep)
        XCTAssertTrue(said.contains { $0.contains(".dc") }, "\(said)")
        // a sweep SPICE's .dc has no word for is left out of the deck, with a comment
        var pot = second
        pot.dcSweep = DCSweep(primary: .init(elementID: try XCTUnwrap(axes.primary.elementID), parameter: "ratedPower", start: 0.1, stop: 1, step: 0.1))
        XCTAssertFalse(SpiceNetlist.export(pot).contains("\n.dc"))
    }
}
