import XCTest
@testable import CircuitKit
import KiCadKit

/// Parts without a simulation model: KiCad symbols (and the user's own) in a schematic, through to the board
final class GenericPartTests: XCTestCase {
    typealias BoxPin = PartDefinition.BoxPin

    /// A sensor of the user's own: a box with pins of every sort a board cares about
    static func sensor(hiddenPin: Bool = true) -> PartDefinition {
        var symbol = PartDefinition.boxSymbol(name: "Sensor", reference: "U", footprint: "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm",
            left: [BoxPin(name: "VDD", number: "1", type: .powerIn), BoxPin(name: "SDA", number: "2", type: .bidirectional),
                   BoxPin(name: "SCL", number: "3", type: .input)],
            right: [BoxPin(name: "~{INT}", number: "4", type: .output), BoxPin(name: "NC", number: "5", type: .noConnect),
                    BoxPin(name: "OUT", number: "[6,7]", type: .output)],
            bottom: [BoxPin(name: "GND", number: "8", type: .powerIn)])
        // a hidden power input, as older libraries' chips have: on the net of its name
        if hiddenPin {
            var hidden = KiCadSymbol.Pin()
            (hidden.name, hidden.number, hidden.type, hidden.visible) = ("VCC", "9", .powerIn, false)
            hidden.position = KiCadSymbolPoint(0, -25400)
            symbol.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(hidden)))
            symbol.items = symbol.sortedItems()
        }
        return PartDefinition(library: "", symbol: symbol)
    }

    /// Two amplifiers and their supply: three units of one package
    static func dual() -> KiCadSymbol {
        var symbol = KiCadSymbol(name: "Dual")
        symbol[field: "Reference"] = "U"
        symbol[field: "Footprint"] = "Package_DIP:DIP-8_W7.62mm"
        func pin(_ unit: Int, _ name: String, _ number: String, _ x: Int, _ y: Int, _ o: KiCadSymbol.PinOrientation, _ type: KiCadSymbol.PinType) {
            var p = KiCadSymbol.Pin()
            (p.name, p.number, p.type, p.position, p.orientation) = (name, number, type, KiCadSymbolPoint(x * 25400, y * 25400), o)
            symbol.items.append(.init(unit: unit, bodyStyle: 1, drawing: .pin(p)))
        }
        for (unit, numbers) in [(1, ["3", "2", "1"]), (2, ["5", "6", "7"])] {
            pin(unit, "+", numbers[0], -3, -1, .right, .input)
            pin(unit, "-", numbers[1], -3, 1, .right, .input)
            pin(unit, "~", numbers[2], 3, 0, .left, .output)
        }
        pin(3, "V+", "8", -1, -3, .down, .powerIn)
        pin(3, "V-", "4", -1, 3, .up, .powerIn)
        symbol.unitCount = 3
        return symbol
    }

    func label(_ circuit: inout Circuit, _ net: String, at point: GridPoint) {
        circuit.add(Element(kind: .netLabel, name: net, a: point, b: point + GridPoint(1, 0)))
    }

    func post(_ circuit: Circuit, _ part: String, _ terminal: String) throws -> GridPoint {
        let element = try XCTUnwrap(circuit.elements.first { $0.name == part }, part)
        let index = try XCTUnwrap(element.terminalNames.firstIndex(of: terminal), "\(part).\(terminal): \(element.terminalNames)")
        return element.posts[index]
    }

    // MARK: - The grid

    func testAPartsPinsAreOnTheGrid() throws {
        // a box: 2.54 mm to the grid unit, from the symbol's origin
        let sensor = Self.sensor()
        XCTAssertEqual(sensor.unitsPerGrid, 25400)
        XCTAssertEqual(sensor.origin, .zero)
        XCTAssertEqual(sensor.terminalNames, ["1", "2", "3", "4", "5", "8", "[6,7]"], "in KiCad's order of pins; the hidden pin is not a terminal")
        for terminal in sensor.terminals {
            for pin in terminal.pins {
                XCTAssertEqual(pin.position.x, terminal.place.x * 25400)
                XCTAssertEqual(pin.position.y, terminal.place.y * 25400)
            }
        }
        // a resistor as KiCad draws it, its pins 3.81 mm either side of its middle: the anchor half a step from the
        // origin, the pins three grid units apart
        var resistor = KiCadSymbol(name: "R")
        for (k, y) in [-38100, 38100].enumerated() {
            var pin = KiCadSymbol.Pin()
            (pin.number, pin.position, pin.orientation, pin.length) = ("\(k + 1)", KiCadSymbolPoint(0, y), k == 0 ? .down : .up, 12700)
            resistor.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(pin)))
        }
        let r = PartDefinition(library: "Device", symbol: resistor)
        XCTAssertEqual(r.unitsPerGrid, 25400)
        XCTAssertEqual(r.origin, KiCadSymbolPoint(0, 12700))
        XCTAssertEqual(r.terminals.map(\.place), [GridPoint(0, -2), GridPoint(0, 1)])
        // inputs 2.54 mm apart about an output between two of them: only the 1.27 mm grid holds them all
        var gate = KiCadSymbol(name: "Gate")
        for (k, y) in [-38100, -12700, 12700, 38100].enumerated() {
            var pin = KiCadSymbol.Pin()
            (pin.number, pin.position) = ("\(k + 1)", KiCadSymbolPoint(-76200, y))
            gate.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(pin)))
        }
        var out = KiCadSymbol.Pin()
        (out.number, out.position, out.orientation) = ("5", KiCadSymbolPoint(76200, 0), .left)
        gate.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(out)))
        let g = PartDefinition(library: "", symbol: gate)
        XCTAssertEqual(g.unitsPerGrid, 12700)
        XCTAssertEqual(g.terminals.map(\.place), [GridPoint(-6, -3), GridPoint(-6, -1), GridPoint(-6, 1), GridPoint(-6, 3), GridPoint(6, 0)])
    }

    func testAPartIsTurnedAndFlippedLikeAnyOther() throws {
        var circuit = Circuit()
        let id = circuit.addPart(Self.sensor(), at: GridPoint(10, 10))
        let places = Self.sensor().terminals.map(\.place)
        XCTAssertEqual(circuit[id]?.posts, places.map { GridPoint(10, 10) + $0 })
        XCTAssertEqual(circuit[id]?.name, "U1")
        // a quarter turn clockwise about the part's own middle: each pin where a quarter turn takes it
        let before = try XCTUnwrap(circuit[id]?.posts)
        let extent = try XCTUnwrap(circuit[id]?.extentPoints)
        let pivot = GridPoint((extent.map(\.x).min()! + extent.map(\.x).max()!) / 2, (extent.map(\.y).min()! + extent.map(\.y).max()!) / 2)
        circuit.rotate([id])
        XCTAssertEqual(circuit[id]?.posts, before.map { $0.rotated(around: pivot) })
        // flipped: mirrored across its axis
        var flipped = Circuit()
        let other = flipped.addPart(Self.sensor(), at: GridPoint(10, 10))
        flipped.flip([other])
        XCTAssertEqual(flipped[other]?.posts, places.map { GridPoint(10 + $0.x, 10 - $0.y) })
        XCTAssertTrue(ElementKind.part.canFlip)
        XCTAssertFalse(ElementKind.part.isPlaceable, "placed from a symbol, not from the list of kinds")
    }

    // MARK: - Simulation and documents

    func testItsPinsAreOpenInTheSimulation() throws {
        var circuit = Circuit()
        circuit.add(Element(kind: .dcVoltage, name: "V1", a: GridPoint(0, 4), b: GridPoint(0, 0), params: ["voltage": 5]))
        circuit.add(Element(kind: .ground, a: GridPoint(0, 4), b: GridPoint(0, 5)))
        circuit.add(Element(kind: .resistor, name: "R1", a: GridPoint(0, 0), b: GridPoint(4, 0), params: ["resistance": 1000]))
        let id = circuit.addPart(Self.sensor(), at: GridPoint(20, 10))
        // its first two pins: one fed through the resistor, the next grounded
        let sda = try post(circuit, "U1", "1"), gnd = try post(circuit, "U1", "2")
        circuit.add(Element(kind: .wire, a: GridPoint(4, 0), b: sda))
        circuit.add(Element(kind: .ground, a: gnd, b: gnd + GridPoint(0, 1)))
        // and parts of one pin and of none (a test point, a logo) beside it
        var point = KiCadSymbol(name: "TestPoint")
        point[field: "Reference"] = "TP"
        var pin = KiCadSymbol.Pin()
        pin.number = "1"
        point.items.append(.init(unit: 1, bodyStyle: 1, drawing: .pin(pin)))
        let testPoint = circuit.addPart(PartDefinition(library: "Connector", symbol: point), at: GridPoint(4, 0))
        circuit.addPart(PartDefinition(library: "Graphic", symbol: KiCadSymbol(name: "Logo")), at: GridPoint(30, 30))
        XCTAssertEqual(circuit[testPoint]?.name, "TP1")
        XCTAssertEqual(circuit[testPoint]?.posts, [GridPoint(4, 0)])
        XCTAssertEqual(circuit.unsimulatedParts, ["TP1", "U1", "U2"])
        XCTAssertEqual(circuit[id]?.isSimulated, false)
        let simulator = Simulator(circuit: circuit, timeStep: 1e-4)
        for _ in 0..<20 { simulator.step() }
        XCTAssertFalse(simulator.isFailed)
        XCTAssertEqual(simulator.problems, [], "pins left open are no fault")
        // nothing flows into the pin: no drop across the resistor
        XCTAssertEqual(simulator.voltage(at: sda), 5, accuracy: 1e-6)
        XCTAssertEqual(simulator.voltage(at: GridPoint(0, 0)), 5, accuracy: 1e-9)
    }

    func testADocumentKeepsTheSymbolWhole() throws {
        var circuit = Circuit()
        circuit.addPart(Self.sensor(), at: GridPoint(3, 3))
        circuit.addPart(PartDefinition(library: "Amplifier", symbol: Self.dual()), at: GridPoint(20, 3), direction: GridPoint(0, 1), flipped: true)
        circuit.updatePackage(of: circuit.elements[0].id) { $0.value = "BME280"; $0.datasheet = "https://example.com/bme280.pdf" }
        let data = try JSONEncoder().encode(circuit)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("(symbol \\\"Sensor\\\""), "the symbol as KiCad writes it")
        let read = try JSONDecoder().decode(Circuit.self, from: data)
        XCTAssertEqual(read, circuit)
        XCTAssertEqual(read.elements.map(\.posts), circuit.elements.map(\.posts))
        XCTAssertEqual(read.elements[0].part?.value, "BME280")
        XCTAssertEqual(read.elements[0].part?.symbol.pins(unit: 1).count, 8)
        XCTAssertEqual(read.elements[1].part?.libraryID, "Amplifier:Dual")
    }

    // MARK: - Units

    func testUnitsArePlacedOneByOneAndAreOnePackage() throws {
        let definition = PartDefinition(library: "Amplifier", symbol: Self.dual())
        var circuit = Circuit()
        let ids = (0..<4).map { circuit.addPart(definition, at: GridPoint(10 * $0, 0)) }
        XCTAssertEqual(ids.compactMap { circuit[$0]?.name }, ["U1A", "U1B", "U1C", "U2A"])
        XCTAssertEqual(ids.compactMap { circuit[$0]?.part?.unit }, [1, 2, 3, 1])
        XCTAssertEqual(ids.compactMap { circuit[$0]?.packageReference }, ["U1", "U1", "U1", "U2"])
        XCTAssertEqual(circuit[ids[1]]?.terminalNames, ["5", "6", "7"])
        // a copy of a unit (pasted, without a name) is that unit of the next package without one
        var copy = try XCTUnwrap(circuit[ids[1]])
        (copy.id, copy.name) = (UUID(), "")
        let pasted = circuit.add(copy)
        XCTAssertEqual(circuit[pasted]?.name, "U2B")
        circuit.remove([pasted])
        // a unit deleted is the next one placed
        circuit.remove([ids[1]])
        XCTAssertEqual(circuit.nextUnit(of: definition).name, "U1B")
        circuit.addPart(definition, at: GridPoint(10, 0))
        label(&circuit, "IN", at: try post(circuit, "U1A", "3"))
        label(&circuit, "IN", at: try post(circuit, "U1B", "5"))
        label(&circuit, "V+", at: try post(circuit, "U1C", "8"))
        let out = try post(circuit, "U1A", "1"), minus = try post(circuit, "U1A", "2")
        circuit.add(Element(kind: .wire, a: out, b: minus))
        let board = PCBNetlistBuilder.netlist(circuit)
        let u1 = try XCTUnwrap(board.netlist.component(reference: "U1"))
        XCTAssertEqual(u1.ids.count, 3, "one footprint for the three units")
        XCTAssertEqual(u1.footprint, "Package_DIP:DIP-8_W7.62mm")
        XCTAssertEqual(u1.pins["3"]?.net, "IN")
        XCTAssertEqual(u1.pins["5"]?.net, "IN")
        XCTAssertEqual(u1.pins["8"]?.net, "V+")
        XCTAssertEqual(u1.pins["1"]?.net, u1.pins["2"]?.net)
        XCTAssertEqual(u1.pins["1"]?.net, "Net-(U1A--)", "named as KiCad names it: after the pin with a name (the unit's reference and the name), before one known by its pad")
        XCTAssertEqual(u1.pins["7"]?.net, "unconnected-(U1-Pad7)")
        XCTAssertEqual(u1.pins["6"]?.net, "unconnected-(U1B---Pad6)", "as KiCad names a free pin with a name: the unit's reference, the name, the pad")
        XCTAssertEqual(u1.units.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(u1.units.map(\.pins), [["1", "2", "3"], ["5", "6", "7"], ["4", "8"]])
        let u2 = try XCTUnwrap(board.netlist.component(reference: "U2"))
        XCTAssertEqual(Set(u2.pins.keys), ["1", "2", "3"], "only the pins of the units placed, as in KiCad's netlist")
    }

    // MARK: - The board's netlist

    func testThePadsTakeTheirPinsNetsByNumber() throws {
        var circuit = Circuit()
        circuit.addPart(Self.sensor(), at: GridPoint(10, 10))
        circuit.add(Element(kind: .resistor, name: "R1", a: GridPoint(0, 0), b: GridPoint(4, 0), params: ["resistance": 4700]))
        label(&circuit, "+3V3", at: try post(circuit, "U1", "1"))
        label(&circuit, "+3V3", at: GridPoint(0, 0))
        circuit.add(Element(kind: .wire, a: GridPoint(4, 0), b: try post(circuit, "U1", "2")))
        let gnd = try post(circuit, "U1", "8")
        circuit.add(Element(kind: .ground, a: gnd, b: gnd + GridPoint(0, 1)))
        label(&circuit, "OUT", at: try post(circuit, "U1", "[6,7]"))
        let board = PCBNetlistBuilder.netlist(circuit)
        let u1 = try XCTUnwrap(board.netlist.component(reference: "U1"))
        XCTAssertEqual(u1.value, "Sensor")
        XCTAssertEqual(u1.footprint, "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm")
        XCTAssertEqual(u1.pins["1"], PCBNetlist.Pin(net: "+3V3", function: "VDD_1", type: "power_in"))
        XCTAssertEqual(u1.pins["8"], PCBNetlist.Pin(net: "GND", function: "GND_8", type: "power_in"))
        // a net nothing names: after its pin that has a name, as KiCad names it, rather than after R1's pad
        XCTAssertEqual(u1.pins["2"], PCBNetlist.Pin(net: "Net-(U1-SDA)", function: "SDA_2", type: "bidirectional"))
        XCTAssertEqual(board.netlist.component(reference: "R1")?.pins["2"]?.net, "Net-(U1-SDA)")
        // pins left free, each on a net of its own named as KiCad names it
        XCTAssertEqual(u1.pins["3"], PCBNetlist.Pin(net: "unconnected-(U1-SCL-Pad3)", function: "SCL_3", type: "input+no_connect"))
        XCTAssertEqual(u1.pins["4"], PCBNetlist.Pin(net: "unconnected-(U1-~{INT}-Pad4)", function: "~{INT}_4", type: "output+no_connect"))
        XCTAssertEqual(u1.pins["5"], PCBNetlist.Pin(net: "unconnected-(U1-NC-Pad5)", function: "NC_5", type: "no_connect"))
        // a stacked pin: each of its pads
        XCTAssertEqual(u1.pins["6"], PCBNetlist.Pin(net: "OUT", function: "OUT_6", type: "output"))
        XCTAssertEqual(u1.pins["7"], PCBNetlist.Pin(net: "OUT", function: "OUT_7", type: "output"))
        // a hidden power input: on the net of its name
        XCTAssertEqual(u1.pins["9"], PCBNetlist.Pin(net: "VCC", function: "VCC_9", type: "power_in"))
        XCTAssertEqual(board.unassigned, [])
        // and in KiCad's netlist file
        let export = KiCadNetlist.export(circuit, title: "Parts", date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(export.text.contains("(pinfunction \"OUT_6\")"), export.text)
        XCTAssertTrue(export.text.contains("(footprint \"Package_SO:SOIC-8_3.9x4.9mm_P1.27mm\")"), export.text)
    }

    func testAPadOfTwoPinsAndPadsJoinedInside() throws {
        // a number given twice (two pins, one pad), and pads the part joins inside itself
        var symbol = PartDefinition.boxSymbol(name: "Odd", left: [BoxPin(name: "A", number: "1"), BoxPin(name: "A2", number: "1"), BoxPin(name: "B", number: "2")],
                                              right: [BoxPin(name: "C", number: "3"), BoxPin(name: "D", number: "4")])
        symbol.jumperPinGroups = [["3", "4"]]
        var circuit = Circuit()
        circuit.addPart(PartDefinition(library: "", symbol: symbol), at: GridPoint(10, 10))
        XCTAssertEqual(circuit.elements[0].terminalNames, ["1", "1#2", "2", "3", "4"])
        label(&circuit, "X", at: try post(circuit, "U1", "1"))
        label(&circuit, "X", at: try post(circuit, "U1", "1#2"))
        label(&circuit, "JOINED", at: try post(circuit, "U1", "3"))
        var board = PCBNetlistBuilder.netlist(circuit)
        var u1 = try XCTUnwrap(board.netlist.component(reference: "U1"))
        XCTAssertEqual(u1.pins["1"]?.net, "X")
        XCTAssertEqual(u1.pins["4"]?.net, "JOINED", "pad 4 is joined to pad 3 inside the part")
        XCTAssertEqual(board.notes, [])
        // the two pins of pad 1 on different nets: the pad takes the first by name, and the user is told
        let second = try post(circuit, "U1", "1#2")
        circuit.elements.removeAll { $0.kind == .netLabel && $0.a == second }
        label(&circuit, "W", at: try post(circuit, "U1", "1#2"))
        board = PCBNetlistBuilder.netlist(circuit)
        u1 = try XCTUnwrap(board.netlist.component(reference: "U1"))
        XCTAssertEqual(u1.pins["1"]?.net, "W")
        XCTAssertEqual(board.notes.count, 1)
    }

    func testANewBoardCarriesThePartAndTheBoardsChangesComeBack() throws {
        var circuit = Circuit()
        circuit.addPart(Self.sensor(hiddenPin: false), at: GridPoint(10, 10))
        label(&circuit, "+3V3", at: try post(circuit, "U1", "1"))
        let (board, made) = PCBSync.newBoard(circuit, title: "Parts", library: MadeUpFootprints())
        XCTAssertEqual(made.report.errors, [])
        let u1 = try XCTUnwrap(board.footprints.first { $0.reference == "U1" })
        XCTAssertEqual(u1.value, "Sensor")
        XCTAssertEqual(u1.libID, "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm")
        XCTAssertEqual(u1.pads(numbered: "1").first?.net, "+3V3")
        XCTAssertEqual(u1.pads(numbered: "3").first?.net, "unconnected-(U1-SCL-Pad3)")
        // the board's changes: its value, its footprint, its name
        u1.value = "BME280"
        u1.libID = "Package_DIP:DIP-8_W7.62mm"
        u1.reference = "U7"
        let result = PCBSync.sync(made.circuit, board: board, library: MadeUpFootprints())
        let part = try XCTUnwrap(result.circuit.elements.first { $0.kind == .part })
        XCTAssertEqual(part.name, "U7")
        XCTAssertEqual(part.part?.value, "BME280")
        XCTAssertEqual(part.part?.footprint, "Package_DIP:DIP-8_W7.62mm")
        XCTAssertTrue(PCBSync.status(result.circuit, board: board, library: MadeUpFootprints()).consistent)
        // and the schematic's: another value goes to the board
        var changed = result.circuit
        changed.updatePackage(of: part.id) { $0.value = "BMP390" }
        _ = PCBSync.sync(changed, board: board, library: MadeUpFootprints())
        XCTAssertEqual(board.footprints.first { $0.reference == "U7" }?.value, "BMP390")
    }

    /// Tidy Up draws the circuit again from its netlist: the parts without models come through it with their symbols,
    /// their units and every pin on the net it was on
    func testTidyUpKeepsThePartsAndTheirNets() throws {
        var circuit = Circuit()
        circuit.add(Element(kind: .dcVoltage, name: "V1", a: GridPoint(0, 4), b: GridPoint(0, 0), params: ["voltage": 5]))
        circuit.add(Element(kind: .ground, a: GridPoint(0, 4), b: GridPoint(0, 5)))
        circuit.add(Element(kind: .resistor, name: "R1", a: GridPoint(0, 0), b: GridPoint(4, 0), params: ["resistance": 1000]))
        circuit.addPart(Self.sensor(), at: GridPoint(20, 10))
        let dual = PartDefinition(library: "Amplifier", symbol: Self.dual())
        circuit.addPart(dual, at: GridPoint(40, 10))
        circuit.addPart(dual, at: GridPoint(40, 20))
        circuit.add(Element(kind: .wire, a: GridPoint(4, 0), b: try post(circuit, "U1", "2")))
        label(&circuit, "SCL", at: try post(circuit, "U1", "3"))
        label(&circuit, "SCL", at: try post(circuit, "U2A", "3"))
        circuit.add(Element(kind: .wire, a: try post(circuit, "U2A", "1"), b: try post(circuit, "U2B", "5")))
        let gnd = try post(circuit, "U1", "8")
        circuit.add(Element(kind: .ground, a: gnd, b: gnd + GridPoint(0, 1)))
        // the pads that are together on each net (Tidy Up gives the nets it joins by labels names of its own)
        func nets(_ circuit: Circuit) -> Set<Set<String>> {
            var pads: [String: Set<String>] = [:]
            for component in PCBNetlistBuilder.netlist(circuit).netlist.components {
                for (pad, pin) in component.pins { pads[pin.net, default: []].insert(component.reference + "." + pad) }
            }
            return Set(pads.values)
        }
        let tidy = try SchematicLayout.tidy(circuit)
        XCTAssertEqual(tidy.elements.filter { $0.kind == .part }.map(\.name).sorted(), ["U1", "U2A", "U2B"])
        XCTAssertEqual(tidy.elements.first { $0.name == "U2B" }?.part?.unit, 2)
        XCTAssertEqual(nets(tidy), nets(circuit))
        XCTAssertTrue(nets(circuit).contains(["R1.2", "U1.2"]))
        XCTAssertTrue(nets(circuit).contains(["U2.1", "U2.5"]))
    }

    // MARK: - A part of the user's own

    func testAPartOfTheUsersOwnIsALibraryKiCadReads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-parts-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("JSpice.kicad_sym")
        var symbol = Self.sensor().symbol
        symbol.items = symbol.sortedItems()
        try PartLibrary.save(symbol, in: file)
        try PartLibrary.save(Self.dual(), in: file)
        XCTAssertEqual(PartLibrary.all(in: file).map(\.name), ["Dual", "Sensor"])
        XCTAssertEqual(PartLibrary.all(in: file).last, symbol, "read back as it was made")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("(kicad_symbol_lib\n\t(version 20251024)\n\t(generator \"kicad_symbol_editor\")"))
        // KiCad reads the file and saves it back the same, byte for byte
        if let installation = KiCadInstallation.find(), installation.problem == nil {
            let saved = folder.appendingPathComponent("saved.kicad_sym")
            try KiCadCLI.run(installation.cli, ["sym", "upgrade", "--force", "-o", saved.path, file.path])
            XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), text)
        } else if ProcessInfo.processInfo.environment["JSPICE_REQUIRE_KICAD"] != nil {
            XCTFail("KiCad is not installed")
        }
        try PartLibrary.delete(named: "Dual", in: file)
        XCTAssertEqual(PartLibrary.all(in: file).map(\.name), ["Sensor"])
    }
}
