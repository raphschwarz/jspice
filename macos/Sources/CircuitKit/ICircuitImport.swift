import Foundation

/// Reads circuits saved by iCircuit (.icircuit files): the text format of Paul Falstad's circuit simulator, drawn at
/// twice its scale. Each line is one element: a letter or number for its type, the two points it is drawn between,
/// its flags, then its values. A "$" line holds the simulator's settings, "o" lines its scopes.
///
/// The drawing is kept: an iCircuit grid step (32 pixels) is two JSpice grid units, so a 64-pixel resistor becomes a
/// four-unit one. Where a JSpice part's pins don't fall where iCircuit's did (an op-amp's inputs are one unit either
/// side of its axis here, two there), short wires join them, so every connection of the file is made.
///
/// Scopes become JSpice scopes: on the part iCircuit watched, or, for a wire, on a net label put at its end. A JK
/// flip-flop becomes a block of a D flip-flop and NAND gates. Parts with no JSpice counterpart are left out and named
/// in the warnings; so is text.
public enum ICircuitImport {
    public enum ImportError: Error, CustomStringConvertible {
        case notICircuit
        case empty

        public var description: String {
            switch self {
            case .notICircuit: return "This isn't an iCircuit file: it should start with a \"$\" settings line."
            case .empty: return "The file holds no parts that JSpice can draw."
            }
        }
    }

    /// iCircuit pixels per JSpice grid unit
    static let pixelsPerUnit = 16.0

    /// Whether the text looks like an iCircuit (or Falstad) circuit: its first line is the "$" settings line
    public static func isICircuit(_ text: String) -> Bool {
        guard let first = text.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return false }
        return first.trimmingCharacters(in: .whitespaces).hasPrefix("$ ")
    }

    /// The circuit drawn by an iCircuit file, and what was left out of it
    public static func circuit(from text: String) throws -> (circuit: Circuit, warnings: [String]) {
        guard isICircuit(text) else { throw ImportError.notICircuit }
        var reader = Reader()
        let lines = text.split(whereSeparator: \.isNewline).map { String($0) }
        var i = 0
        while i < lines.count {
            let tokens = lines[i].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            i += 1
            guard let type = tokens.first else { continue }
            // an output's name is on the line after it
            var label: String?
            if type == "O", i < lines.count, lines[i].hasPrefix(">") {
                label = String(lines[i].dropFirst()).trimmingCharacters(in: .whitespaces)
                i += 1
            }
            reader.read(type: type, tokens: tokens, label: label)
        }
        guard reader.circuit.elements.contains(where: { $0.kind != .wire }) else { throw ImportError.empty }
        reader.addScopes()
        reader.moveToOrigin()
        return (reader.circuit, reader.warnings)
    }

    /// A point in iCircuit's pixels
    struct Point {
        var x: Double
        var y: Double

        static func + (l: Point, r: Point) -> Point { Point(x: l.x + r.x, y: l.y + r.y) }
        static func - (l: Point, r: Point) -> Point { Point(x: l.x - r.x, y: l.y - r.y) }
        static func * (l: Point, s: Double) -> Point { Point(x: l.x * s, y: l.y * s) }

        var grid: GridPoint {
            GridPoint(Int((x / ICircuitImport.pixelsPerUnit).rounded()), Int((y / ICircuitImport.pixelsPerUnit).rounded()))
        }
    }

    /// One element line's geometry, as Falstad's simulator works it out
    struct Line {
        let p1: Point
        let p2: Point
        let flags: Int
        /// Its values: the tokens after the flags
        let values: [String]

        var length: Double { hypot(p2.x - p1.x, p2.y - p1.y) }

        /// Unit vector at right angles: "above" a left-to-right element (Falstad's interpPoint with a positive offset)
        var normal: Point {
            let n = max(length, 1e-9)
            return Point(x: (p2.y - p1.y) / n, y: -(p2.x - p1.x) / n)
        }

        /// Falstad's dsign: the sign of the axis the element runs along
        var dsign: Double {
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            return dy == 0 ? (dx < 0 ? -1 : 1) : (dy < 0 ? -1 : 1)
        }

        /// A unit grid step along the element, from p1 toward p2
        var gridDirection: GridPoint {
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            if dx == 0 && dy == 0 { return GridPoint(0, 1) }
            return abs(dx) >= abs(dy) ? GridPoint(dx < 0 ? -1 : 1, 0) : GridPoint(0, dy < 0 ? -1 : 1)
        }

        func value(_ index: Int, default fallback: Double = 0) -> Double {
            index < values.count ? Double(values[index]) ?? fallback : fallback
        }

        func text(from index: Int) -> String {
            guard index < values.count else { return "" }
            let joined = values[index...].joined(separator: " ")
            return (joined.removingPercentEncoding ?? joined).trimmingCharacters(in: .whitespaces)
        }
    }

    struct Reader {
        var circuit = Circuit()
        var skipped: [String: Int] = [:]
        var approximations: [String] = []
        var outputNames: Set<String> = []
        /// Per element line of the file, in order (as scopes count them, from 0): the element made of it
        var fileElements: [UUID?] = []
        /// The element lines scopes watch
        var scopedLines: [Int] = []
        var jkBlocks: [Int: BlockDefinition] = [:]

        var warnings: [String] {
            var list: [String] = []
            var seen: Set<String> = []
            for note in approximations where seen.insert(note).inserted {
                let count = approximations.filter { $0 == note }.count
                list.append(count == 1 ? note : "\(count) × " + note)
            }
            for (name, count) in skipped.sorted(by: { $0.key < $1.key }) {
                let plural = name.hasSuffix("ch") || name.hasSuffix("s") ? name + "es" : name + "s"
                list.append("\(count) \(count == 1 ? name : plural) left out: JSpice has no such part")
            }
            return list
        }

        mutating func skip(_ name: String) { skipped[name, default: 0] += 1 }

        mutating func read(type: String, tokens: [String], label: String?) {
            switch type {
            case "$", ">", "%", "?", "h", "!", "B", "#", "&": return
            case "o":
                // "E<line>.<value> <colour>" for each trace
                for token in tokens where token.hasPrefix("E") {
                    if let line = Int(token.dropFirst().split(separator: ".").first ?? "") { scopedLines.append(line) }
                }
                return
            default: break
            }
            let before = circuit.elements.count
            defer { fileElements.append(circuit.elements.count > before ? circuit.elements[before].id : nil) }
            guard tokens.count >= 6, let x1 = Double(tokens[1]), let y1 = Double(tokens[2]), let x2 = Double(tokens[3]),
                  let y2 = Double(tokens[4]) else {
                approximations.append("A line that couldn't be read was left out: \(tokens.joined(separator: " ").prefix(40))")
                return
            }
            let line = Line(p1: Point(x: x1, y: y1), p2: Point(x: x2, y: y2), flags: Int(tokens[5]) ?? 0,
                            values: Array(tokens.dropFirst(6)))
            switch type {
            case "w":
                add(.wire, line.p1.grid, line.p2.grid)
            case "g":
                circuit.add(Element(kind: .ground, a: line.p1.grid, b: line.p1.grid + line.gridDirection))
            case "r":
                twoTerminal(.resistor, line, ["resistance": line.value(0, default: 1000)])
            case "c":
                var params = ["capacitance": line.value(0, default: 1e-6)]
                let v0 = line.value(1)
                if v0 != 0 { params["initialVoltage"] = v0 }
                twoTerminal(.capacitor, line, params)
            case "l":
                twoTerminal(.inductor, line, ["inductance": line.value(0, default: 1)])
            case "d":
                twoTerminal(.diode, line, [:])
            case "z":
                twoTerminal(.zener, line, ["breakdown": line.value(1, default: 5.6)])
            case "162":
                twoTerminal(.led, line, ["color": Double(ledColor(r: line.value(1, default: 1), g: line.value(2), b: line.value(3)).rawValue)])
            case "v":
                source(line, rail: false)
            case "R":
                source(line, rail: true)
            case "i":
                twoTerminal(.currentSource, line, ["current": line.value(0, default: 0.01)])
            case "s":
                // position 0 is closed; a momentary switch is a push button
                let closed = line.value(0) == 0
                let momentary = line.values.count > 1 && line.values[1] == "true"
                twoTerminal(momentary ? .pushButton : .toggleSwitch, line, [:], closed: momentary ? false : closed)
            case "p":
                twoTerminal(.probe, line, [:])
            case "174":
                potentiometer(line)
            case "a":
                opAmp(line)
            case "t":
                transistor(line)
            case "f":
                mosfet(line)
            case "150", "151", "152", "153", "154":
                gate(line, type: type)
            case "I":
                inverter(line)
            case "220", "207":
                // a named node: every one with the same name is the same net
                let name = line.text(from: 0)
                netLabel(name.isEmpty ? "N" : name, line)
            case "O":
                // an output: a named point whose voltage iCircuit shows
                var name = label?.isEmpty == false ? label! : "OUT"
                if outputNames.contains(name) {
                    var n = 2
                    while outputNames.contains("\(name) \(n)") { n += 1 }
                    name = "\(name) \(n)"
                }
                outputNames.insert(name)
                netLabel(name, line)
            case "x":
                note(line)
            case "156":
                jkFlipFlop(line)
            default:
                skip(Self.partName(type))
            }
        }

        /// A text label becomes a note. Its size is a font size in the file's pixels; flag 1 centres it on its point.
        mutating func note(_ line: Line) {
            let words = line.text(from: 1)
            guard !words.isEmpty else { return }
            let fontPixels = max(line.value(0, default: 24), 1)
            // a note of size 1 is drawn 0.7 grid units high
            let size = min(max(fontPixels / ICircuitImport.pixelsPerUnit / 0.7, 0.5), 4)
            var a = line.p1.grid
            if line.flags & 1 != 0 {
                let longest = words.components(separatedBy: .newlines).map(\.count).max() ?? 0
                a = a + GridPoint(-Int((Double(longest) * 0.55 * 0.7 * size / 2).rounded()), 0)
            }
            circuit.add(Element(kind: .text, name: words, a: a, b: a + GridPoint(1, 0), params: ["size": size]))
        }

        static func partName(_ type: String) -> String {
            switch type {
            case "S": return "two-way switch"
            case "T": return "transformer"
            case "j": return "JFET"
            case "m": return "memristor"
            case "L": return "logic input"
            case "M": return "logic output"
            case "A": return "antenna"
            case "155": return "D flip-flop"
            case "157": return "seven-segment display"
            case "159", "160": return "analog switch"
            case "163", "164": return "counter"
            case "165": return "555 timer"
            case "169": return "tapped transformer"
            case "170": return "sweep source"
            case "173": return "triode"
            case "178": return "relay"
            default: return "part of type \(type)"
            }
        }

        // MARK: - Placing parts

        mutating func add(_ kind: ElementKind, _ a: GridPoint, _ b: GridPoint) {
            guard a != b || kind != .wire else { return }
            circuit.add(Element(kind: kind, a: a, b: b))
        }

        mutating func twoTerminal(_ kind: ElementKind, _ line: Line, _ params: [String: Double], closed: Bool = false) {
            var element = Element(kind: kind, a: line.p1.grid, b: line.p2.grid, params: params, closed: closed)
            if element.a == element.b { element.b = element.a + line.gridDirection * 4 }
            circuit.add(element)
        }

        mutating func netLabel(_ name: String, _ line: Line) {
            circuit.add(Element(kind: .netLabel, name: name, a: line.p1.grid, b: line.p1.grid + line.gridDirection))
        }

        /// Places a part whose pins are worked out by `Element.posts`, mirrored whichever way puts them nearer the file's,
        /// and wires each pin that doesn't land on the file's to where it was
        mutating func place(_ element: Element, pins: [Point], mirrorable: Bool = true) {
            let targets = pins.map(\.grid)
            var best = element
            if mirrorable {
                var mirrored = element
                mirrored.flipped.toggle()
                if distance(mirrored.posts, targets) < distance(element.posts, targets) { best = mirrored }
            }
            circuit.add(best)
            for (post, target) in zip(best.posts, targets) where post != target {
                add(.wire, post, target)
            }
        }

        func distance(_ posts: [GridPoint], _ targets: [GridPoint]) -> Int {
            zip(posts, targets).reduce(0) { $0 + abs($1.0.x - $1.1.x) + abs($1.0.y - $1.1.y) }
        }

        /// A part drawn with its inputs at `a`: at most four grid units long, as JSpice draws them, with a wire on to
        /// where its output was
        func compact(_ kind: ElementKind, _ line: Line, params: [String: Double]) -> Element {
            let a = line.p1.grid
            let direction = line.gridDirection
            let full = line.p2.grid
            let span = abs(full.x - a.x) + abs(full.y - a.y)
            let b = span > 4 ? a + direction * 4 : full
            return Element(kind: kind, a: a, b: b, params: params)
        }

        // MARK: - Sources

        mutating func source(_ line: Line, rail: Bool) {
            // waveform, frequency, peak, bias, phase (radians), duty
            let waveform = Int(line.value(0))
            let frequency = line.value(1, default: 40)
            let peak = line.value(2, default: 5)
            let bias = line.value(3)
            let phase = line.value(4)
            let duty = line.value(5, default: 0.5)
            var kind = ElementKind.dcVoltage
            var params: [String: Double] = [:]
            switch waveform {
            case 0:
                params = ["voltage": peak + bias]
            case 2:
                kind = .squareVoltage
                params = ["high": bias + peak, "low": bias - peak, "frequency": frequency, "duty": min(max(duty, 0.01), 0.99)]
            case 5:
                kind = .squareVoltage
                params = ["high": bias + peak, "low": bias, "frequency": frequency, "duty": min(max(duty, 0.01), 0.99)]
            case 6:
                kind = .noiseVoltage
                params = ["amplitude": peak]
            default:
                // iCircuit's triangle starts a cycle at its lowest, its sawtooth at its lowest and rising: JSpice's
                // start through 0, rising, as its sine does (a quarter and a half of a cycle on)
                var shape = 0.0, shift = 0.0
                switch waveform {
                case 1: break
                case 3: (shape, shift) = (1, 270)
                case 4: (shape, shift) = (2, 180)
                default:
                    approximations.append("\(waveform == 7 ? "Variable" : "Waveform \(waveform)") source made a sine wave")
                }
                let degrees = (phase * 180 / .pi + shift).truncatingRemainder(dividingBy: 360)
                kind = .acVoltage
                params = ["amplitude": peak, "frequency": frequency, "offset": bias, "phase": degrees < 0 ? degrees + 360 : degrees]
                if shape > 0 { params["shape"] = shape }
            }
            if rail {
                // a rail is a source from ground to its one terminal, p1; its label points toward p2
                let top = line.p1.grid
                let direction = line.gridDirection
                let bottom = top + direction * 4
                circuit.add(Element(kind: kind, a: bottom, b: top, params: params))
                circuit.add(Element(kind: .ground, a: bottom, b: bottom + direction))
            } else {
                // p1 is the negative terminal, p2 the positive
                twoTerminal(kind, line, params)
            }
        }

        // MARK: - Parts with three pins or more

        mutating func potentiometer(_ line: Line) {
            let p1 = line.p1, p2 = line.p2
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            let flip = line.flags & 2 != 0
            var offset: Double
            if (abs(dx) > abs(dy)) != flip {
                offset = dx < 0 ? dy : -dy
            } else {
                offset = dy > 0 ? dx : -dx
            }
            if offset == 0 { offset = line.flags & 4 != 0 ? -32 : 32 }
            let middle = (p1 + p2) * 0.5
            let wiper = middle + line.normal * offset
            let params = ["resistance": line.value(0, default: 10_000), "position": min(max(line.value(1, default: 0.5), 0), 1)]
            place(Element(kind: .potentiometer, a: p1.grid, b: p2.grid, params: params), pins: [p1, p2, wiper])
        }

        mutating func opAmp(_ line: Line) {
            let small = line.flags & 2 != 0
            var hs = (small ? 16.0 : 32.0) * line.dsign
            if line.flags & 1 != 0 { hs = -hs }
            let minus = line.p1 + line.normal * hs
            let plus = line.p1 - line.normal * hs
            let high = line.value(0, default: 15), low = line.value(1, default: -15)
            var params = ["limit": max(abs(high - low) / 2, 0.1)]
            if high + low != 0 { params["midpoint"] = (high + low) / 2 }
            let gbw = line.value(2)
            if gbw > 0 { params["gbw"] = gbw }
            place(compact(.opAmp, line, params: params), pins: [minus, plus, line.p2])
        }

        mutating func transistor(_ line: Line) {
            let pnp = line.value(0, default: 1) < 0
            var sign = line.dsign
            if line.flags & 1 != 0 { sign = -sign }
            let hs = 32 * sign * (pnp ? -1 : 1)
            let collector = line.p2 + line.normal * hs
            let emitter = line.p2 - line.normal * hs
            var params: [String: Double] = [:]
            let beta = line.value(3)
            if beta > 0 { params["beta"] = beta }
            place(Element(kind: pnp ? .pnp : .npn, a: line.p1.grid, b: line.p2.grid, params: params),
                  pins: [line.p1, collector, emitter])
        }

        mutating func mosfet(_ line: Line) {
            let pChannel = line.flags & 1 != 0
            var hs = 32 * line.dsign
            if line.flags & 8 != 0 { hs = -hs }
            let source = line.p2 - line.normal * hs
            let drain = line.p2 + line.normal * hs
            var params: [String: Double] = [:]
            let threshold = abs(line.value(0))
            if threshold > 0 { params["threshold"] = threshold }
            let beta = line.value(1)
            if beta > 0 { params["beta"] = beta }
            place(Element(kind: pChannel ? .pmos : .nmos, a: line.p1.grid, b: line.p2.grid, params: params),
                  pins: [line.p1, drain, source])
        }

        mutating func gate(_ line: Line, type: String) {
            let inputs = Int(line.value(0, default: 2))
            guard inputs == 2 else {
                skip("logic gate with \(inputs) inputs")
                return
            }
            // JSpice's functions: NAND, NOR, AND, OR, XOR, XNOR
            let function: Double = ["150": 2, "151": 0, "152": 3, "153": 1, "154": 4][type] ?? 0
            let supply = line.value(2, default: 5)
            let hs = 32.0
            let first = line.p1 - line.normal * hs
            let second = line.p1 + line.normal * hs
            place(compact(.logicGate, line, params: ["function": function, "supply": supply]), pins: [first, second, line.p2])
        }

        /// An inverter, as a NAND gate with its inputs joined
        mutating func inverter(_ line: Line) {
            let supply = line.value(1, default: 5)
            let gate = compact(.logicGate, line, params: ["function": 0, "supply": supply])
            circuit.add(gate)
            let posts = gate.posts
            add(.wire, posts[0], line.p1.grid)
            add(.wire, posts[1], line.p1.grid)
            add(.wire, posts[2], line.p2.grid)
        }

        // MARK: - JK flip-flops

        /// A JK flip-flop as iCircuit draws it: J, CLK and K down its left side two grid steps apart, Q and Q̄ (and R
        /// between them) down its right, six units across. JSpice has a D flip-flop (a CD4013), so it becomes a block of
        /// one and NAND gates: D = J·Q̄ + K̄·Q, clocked on the falling edge as iCircuit's is (unless set to the rising).
        mutating func jkFlipFlop(_ line: Line) {
            let hasReset = line.flags & 2 != 0
            let risingEdge = line.flags & 4 != 0
            let invertReset = line.flags & 8 != 0
            let variant = (hasReset ? 1 : 0) | (risingEdge ? 2 : 0) | (invertReset ? 4 : 0)
            let supply = line.value(1, default: 5) > 0.5 ? line.value(1, default: 5) : 5
            let definition: BlockDefinition
            if let made = jkBlocks[variant] {
                definition = made
            } else {
                guard let made = Self.jkBlock(reset: hasReset, risingEdge: risingEdge, invertReset: invertReset, supply: supply) else {
                    skip("JK flip-flop")
                    return
                }
                definition = made
                jkBlocks[variant] = made
            }
            if line.flags & ~0xE != 0 { approximations.append("A turned or mirrored JK flip-flop was drawn upright") }
            let x = line.p1.grid.x, y = line.p1.grid.y
            var block = Element(kind: .block, name: "", a: GridPoint(x + 4, y), b: GridPoint(x + 4, y + definition.chipPackage.length))
            block.block = definition
            circuit.add(block)
            // where iCircuit had each pin
            var targets = ["J": GridPoint(x, y), "CLK": GridPoint(x, y + 2), "K": GridPoint(x, y + 4),
                           "Q": GridPoint(x + 6, y), "QB": GridPoint(x + 6, y + 4)]
            if hasReset { targets["R"] = GridPoint(x + 6, y + 2) }
            // each pin wired out to a column of its own (odd, off iCircuit's grid, so it meets nothing else), along
            // to its row and in to where it was
            var left = 0, right = 0
            for (name, post) in zip(definition.terminalNames, block.posts) {
                guard let target = targets[name] else { continue }
                let onLeft = post.x < x + 4
                let column = onLeft ? x - 1 - 2 * left : x + 9 + 2 * right
                if onLeft { left += 1 } else { right += 1 }
                add(.wire, post, GridPoint(column, post.y))
                add(.wire, GridPoint(column, post.y), GridPoint(column, target.y))
                add(.wire, GridPoint(column, target.y), target)
            }
        }

        static func jkBlock(reset: Bool, risingEdge: Bool, invertReset: Bool, supply: Double) -> BlockDefinition? {
            let logic: [String: Double] = ["supply": supply]
            func nand(_ name: String, _ x: String, _ y: String, _ out: String) -> NetlistPart {
                NetlistPart(kind: .logicGate, name: name, params: logic.merging(["function": 0]) { $1 },
                            connections: ["in1": x, "in2": y, "out": out])
            }
            func port(_ name: String, right: Bool) -> NetlistPart {
                NetlistPart(kind: .port, name: name, params: ["side": right ? 2 : 1], connections: ["net": name])
            }
            var parts = [port("J", right: false), port("CLK", right: false), port("K", right: false),
                         port("Q", right: true), port("QB", right: true)]
            if reset { parts.append(port("R", right: true)) }
            let clock = risingEdge ? "CLK" : "CLKB"
            if !risingEdge { parts.append(nand("U1", "CLK", "CLK", "CLKB")) }
            parts += [nand("U2", "K", "K", "KB"), nand("U3", "J", "QB", "SET"), nand("U4", "KB", "Q", "HOLD"),
                      nand("U5", "SET", "HOLD", "D")]
            var resetNet = "GND"
            if reset {
                resetNet = invertReset ? "RB" : "R"
                if invertReset { parts.append(nand("U6", "R", "R", "RB")) }
            }
            parts.append(NetlistPart(kind: .flipFlop, name: "FF", params: logic,
                                     connections: ["d": "D", "clock": clock, "set": "GND", "reset": resetNet, "q": "Q", "qbar": "QB"]))
            guard let inner = try? SchematicLayout.layout(parts) else { return nil }
            return inner.asBlock(named: "JK flip-flop")
        }

        // MARK: - Scopes

        /// A scope on each part a trace of iCircuit's watched; on a wire, a net label at its end is watched
        mutating func addScopes() {
            var labelCount = 0
            var watched: Set<UUID> = []
            for line in scopedLines {
                guard line >= 0, line < fileElements.count, let id = fileElements[line],
                      let index = circuit.elements.firstIndex(where: { $0.id == id }) else { continue }
                let element = circuit.elements[index]
                var target = element.id
                switch element.kind {
                case .ground, .block, .text:
                    // (a block's voltage reads nothing: its pins' nets are what to watch)
                    continue
                case .wire:
                    // the end with a label already, or else the end fewest things meet (an output lead's free end)
                    let ends = [element.b, element.a]
                    if let label = circuit.elements.first(where: { $0.kind == .netLabel && ends.contains($0.a) }) {
                        target = label.id
                    } else {
                        func meeting(_ p: GridPoint) -> Int { circuit.elements.filter { $0.posts.contains(p) }.count }
                        let end = meeting(element.a) < meeting(element.b) ? element.a : element.b
                        let other = end == element.a ? element.b : element.a
                        let outward = GridPoint((end.x - other.x).signum(), (end.y - other.y).signum())
                        labelCount += 1
                        var name = "Scope \(labelCount)"
                        while circuit.elements.contains(where: { $0.kind == .netLabel && $0.name == name }) {
                            labelCount += 1
                            name = "Scope \(labelCount)"
                        }
                        target = circuit.add(Element(kind: .netLabel, name: name, a: end,
                                                     b: end + (outward == .zero ? GridPoint(0, -1) : outward)))
                    }
                default:
                    break
                }
                if watched.insert(target).inserted {
                    circuit.scopes.append(ScopeSpec(elementID: target, quantity: .voltage))
                }
            }
        }

        // MARK: -

        func ledColor(r: Double, g: Double, b: Double) -> LEDColor {
            LEDColor.allCases.min { lhs, rhs in
                func d(_ c: LEDColor) -> Double {
                    let (cr, cg, cb) = c.rgb
                    return pow(cr - r, 2) + pow(cg - g, 2) + pow(cb - b, 2)
                }
                return d(lhs) < d(rhs)
            } ?? .red
        }

        /// Moves the drawing so that it starts near the grid's origin
        mutating func moveToOrigin() {
            let points = circuit.elements.flatMap(\.extentPoints)
            guard let minX = points.map(\.x).min(), let minY = points.map(\.y).min() else { return }
            let shift = GridPoint(2 - minX, 2 - minY)
            for i in circuit.elements.indices {
                circuit.elements[i].a = circuit.elements[i].a + shift
                circuit.elements[i].b = circuit.elements[i].b + shift
            }
        }
    }
}
