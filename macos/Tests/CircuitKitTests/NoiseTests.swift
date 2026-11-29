import XCTest
@testable import CircuitKit

/// Noise analysis: thermal, shot and flicker (1/f) noise through the linearised circuit, against ngspice's .noise and
/// textbook results
final class NoiseTests: XCTestCase {
    struct Reference: Decodable {
        let ngspice: String
        let noise: [Case]
    }

    struct Case: Decodable {
        let id: String
        let note: String
        let source: String
        let settle: Double
        let part: String
        let terminal: String
        let frequencies: [Double]
        let density: [Double]
        let parts: [Part]
        /// °C, when not the parts' nominal 27 °C
        let temperature: Double?
    }

    struct Part: Decodable {
        let kind: String
        let name: String
        let params: [String: Double]
        let connections: [String: String]
    }

    func testNoiseMatchesNgspice() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "spice-ac-reference", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        var table = ["Noise against \(reference.ngspice) (largest difference in output density):"]
        for test in reference.noise {
            let parts = try test.parts.map { part -> NetlistPart in
                NetlistPart(kind: try XCTUnwrap(ElementKind(rawValue: part.kind)), name: part.name, params: part.params,
                            connections: part.connections)
            }
            var circuit = try SchematicLayout.layout(parts)
            if let temperature = test.temperature { circuit.settings.temperature = temperature }
            let source = try XCTUnwrap(circuit.elements.firstIndex { $0.name == test.source }, test.id)
            let simulator = Simulator.settled(circuit, holding: source, duration: test.settle)
            let model = try XCTUnwrap(simulator.smallSignalModel(), test.id)
            let index = try XCTUnwrap(circuit.elements.firstIndex { $0.name == test.part }, test.id)
            let terminal = try XCTUnwrap(circuit.elements[index].kind.terminalNames.firstIndex(of: test.terminal), test.id)
            let node = simulator.nodes(of: index)[terminal]
            let result = try XCTUnwrap(model.noise(plus: node, minus: 0, input: source, sources: simulator.noiseSources(),
                                                    frequencies: test.frequencies), test.id)
            var worst = 0.0
            for (k, density) in result.output.enumerated() {
                let error = 20 * log10(density / test.density[k])
                if abs(error) > abs(worst) { worst = error }
                XCTAssertEqual(error, 0, accuracy: 0.01, "\(test.id) at \(test.frequencies[k]) Hz")
            }
            table.append("  " + test.id.padding(toLength: 22, withPad: " ", startingAt: 0) + String(format: "%9.6f dB", worst))
        }
        print(table.joined(separator: "\n"))
    }

    func testResistorAndCapacitorGiveKTOverC() throws {
        // all of a resistor's noise across a capacitor, over every frequency, is √(kT/C) whatever the resistance
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .acVoltage, name: "V1", params: ["amplitude": 1, "frequency": 1000], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 1000], connections: ["a": "in", "b": "out"]),
            NetlistPart(kind: .capacitor, name: "C1", params: ["capacitance": 1e-9], connections: ["a": "out", "b": "GND"]),
        ])
        let source = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "V1" })
        let simulator = Simulator.settled(circuit, holding: source, duration: 1e-4)
        let model = try XCTUnwrap(simulator.smallSignalModel())
        let node = simulator.nodes(of: try XCTUnwrap(circuit.elements.firstIndex { $0.name == "C1" }))[0]
        let frequencies = FrequencySweep.logarithmic(from: 1, to: 1e10, pointsPerDecade: 200)
        let result = try XCTUnwrap(model.noise(plus: node, minus: 0, input: source, sources: simulator.noiseSources(), frequencies: frequencies))
        let kT = 1.602176634e-19 * Simulator.thermalVoltage
        XCTAssertEqual(result.total, (kT / 1e-9).squareRoot(), accuracy: 0.01 * (kT / 1e-9).squareRoot())
        XCTAssertEqual(result.contributions.first?.label, "R1")
        // in the passband the input-referred noise is the resistor's own, √(4kTR)
        XCTAssertEqual(try XCTUnwrap(result.input?.first), (4 * kT * 1000).squareRoot(), accuracy: 1e-12)
    }

    /// A JFET card's NLEV 3 and GDSNOI (its channel's noise from its charge, as ngspice's) are read and written back
    func testJFETChannelNoiseLevelIsKept() throws {
        let text = """
        jfet noise
        VDD vdd 0 12
        RD vdd d 2.2k
        J1 d 0 0 JN
        .model JN NJF(VTO=-2 BETA=1m NLEV=3 GDSNOI=1.4)
        .end
        """
        let imported = SpiceNetlist.parse(text)
        XCTAssertTrue(imported.warnings.isEmpty, "\(imported.warnings)")
        let j1 = try XCTUnwrap(imported.parts.first { $0.name == "J1" })
        XCTAssertEqual(j1.params["nlev"], 3)
        XCTAssertEqual(j1.params["gdsnoi"], 1.4)
        let deck = SpiceNetlist.export(try SpiceNetlist.circuit(from: text).circuit)
        XCTAssertTrue(deck.contains("NLEV=3") && deck.contains("GDSNOI=1.4"), deck)
    }

    /// Flicker noise is KF times the current to the power AF over the frequency: a diode's 1/f noise against its shot
    /// noise, its corner where the two are equal, and the part it is listed under
    func testFlickerNoiseOfADiode() throws {
        func noise(kf: Double) throws -> (result: SmallSignalModel.NoiseResult, current: Double) {
            let circuit = try SchematicLayout.layout([
                NetlistPart(kind: .acVoltage, name: "V1", params: ["amplitude": 1, "offset": 5, "frequency": 1000], connections: ["plus": "in", "minus": "GND"]),
                NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 10_000, "noiseless": 1], connections: ["a": "in", "b": "a"]),
                NetlistPart(kind: .diode, name: "D1", params: ["kf": kf, "af": 1, "cj0": 0], connections: ["anode": "a", "cathode": "GND"]),
            ])
            let source = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "V1" })
            let simulator = Simulator.settled(circuit, holding: source, duration: 1e-3)
            let model = try XCTUnwrap(simulator.smallSignalModel())
            let d1 = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "D1" })
            let result = try XCTUnwrap(model.noise(plus: simulator.nodes(of: d1)[0], minus: 0, input: source, sources: simulator.noiseSources(),
                                                    frequencies: [1, 10, 100, 1e5]))
            return (result, simulator.current(d1))
        }
        let quiet = try noise(kf: 0), loud = try noise(kf: 3.2e-16)
        XCTAssertFalse(quiet.result.contributions.contains { $0.label.contains("flicker") })
        XCTAssertTrue(loud.result.contributions.contains { $0.label == "D1 flicker" })
        // shot noise 2qI and flicker noise KF I / f share the path to the output: their densities' ratio is KF / (2q f)
        let q = 1.602176634e-19
        for (k, f) in loud.result.frequencies.enumerated() {
            let ratio = pow(loud.result.output[k] / quiet.result.output[k], 2)
            XCTAssertEqual(ratio, 1 + 3.2e-16 / (2 * q * f), accuracy: 1e-6 * ratio, "at \(f) Hz")
        }
        XCTAssertGreaterThan(loud.current, 3e-4)
    }

    /// A MOSFET's flicker noise is over its gate's area times the square of its oxide's capacitance per area: a card's
    /// KF, read for a transistor's W and L, is kept so that JSpice's whole gate capacitance gives the same
    func testImportedMOSFETFlickerIsScaledToItsGate() throws {
        let (w, l, ld, tox, kf) = (10e-6, 2e-6, 0.1e-6, 2e-8, 1e-25)
        let effective = l - 2 * ld
        let perArea = 3.9 * 8.854214871e-12 / tox
        let card = SpiceMOSFET.parameters(fromCard: ["VTO": 1, "KP": 5e-5, "TOX": tox, "LD": ld, "KF": kf, "AF": 1.2], pmos: false, w: w, l: l)
        let element = Element(kind: .nmos, a: GridPoint(0, 0), b: GridPoint(2, 0), params: card.params)
        let model = SpiceMOSFET(element, kelvin: Simulator.nominalKelvin, vt: Simulator.thermalVoltage)
        XCTAssertEqual(model.af, 1.2)
        // KF / (W Leff Cox²), as ngspice has it
        XCTAssertEqual(model.kf / model.flickerScale, kf / (w * effective * perArea * perArea), accuracy: 1e-9 * kf / (w * effective * perArea * perArea))
        // without TOX ngspice takes a 100 nm oxide, per area
        let bare = SpiceMOSFET.parameters(fromCard: ["VTO": 1, "KP": 5e-5, "KF": kf], pmos: false, w: w, l: l)
        let plain = SpiceMOSFET(Element(kind: .nmos, a: GridPoint(0, 0), b: GridPoint(2, 0), params: bare.params),
                                kelvin: Simulator.nominalKelvin, vt: Simulator.thermalVoltage)
        let assumed = 3.9 * 8.854214871e-12 / 1e-7
        XCTAssertEqual(plain.kf / plain.flickerScale, kf / (w * l * assumed * assumed), accuracy: 1e-9 * kf / (w * l * assumed * assumed))
    }

    func testOpAmpInputNoise() throws {
        // a TL072 follower: its 18 nV/√Hz at the output, and the same referred to its input
        let circuit = try SchematicLayout.layout([
            NetlistPart(kind: .acVoltage, name: "VIN", params: ["amplitude": 1, "frequency": 1000], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .opAmp, name: "U1", params: Examples.model(.opAmp, "TL072"), connections: ["plus": "in", "minus": "out", "out": "out"]),
        ])
        let source = try XCTUnwrap(circuit.elements.firstIndex { $0.name == "VIN" })
        let simulator = Simulator.settled(circuit, holding: source, duration: 1e-3)
        let model = try XCTUnwrap(simulator.smallSignalModel())
        let node = simulator.nodes(of: try XCTUnwrap(circuit.elements.firstIndex { $0.name == "U1" }))[2]
        let result = try XCTUnwrap(model.noise(plus: node, minus: 0, input: source, sources: simulator.noiseSources(), frequencies: [100, 1000]))
        XCTAssertEqual(result.output[1], 18e-9, accuracy: 0.1e-9)
        XCTAssertEqual(try XCTUnwrap(result.input?[1]), 18e-9, accuracy: 0.1e-9)
        XCTAssertEqual(result.contributions.first?.label, "U1")
    }
}
