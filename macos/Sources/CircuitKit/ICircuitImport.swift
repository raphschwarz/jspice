import Foundation

/// Reads circuits saved by iCircuit (.icircuit files): the text format of Paul Falstad's circuit simulator, drawn at
/// twice its scale. Each line is one element: a letter or number for its type, the two points it is drawn between,
/// its flags, then its values. A "$" line holds the simulator's settings, "o" lines its scopes.
///
/// The drawing is kept: an iCircuit grid step (32 pixels) is two JSpice grid units, so a 64-pixel resistor becomes a
/// four-unit one. Where a JSpice part's pins don't fall where iCircuit's did (an op-amp's inputs are one unit either
/// side of its axis here, two there), short wires join them, so every connection of the file is made.
///
/// Parts with no JSpice counterpart are left out and named in the warnings; so are text, scopes and settings.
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
        var textCount = 0
        var scopeCount = 0
        var approximations: [String] = []
        var outputNames: Set<String> = []

        var warnings: [String] {
            var list: [String] = []
            var seen: Set<String> = []
            for note in approximations where seen.insert(note).inserted {
                let count = approximations.filter { $0 == note }.count
                list.append(count == 1 ? note : "\(count) × " + note)
            }
            for (name, count) in skipped.sorted(by: { $0.key < $1.key }) {
                list.append("\(count) \(name)\(count == 1 ? "" : "s") left out: JSpice has no such part")
            }
            if textCount > 0 { list.append("\(textCount) text label\(textCount == 1 ? "" : "s") left out") }
            if scopeCount > 0 { list.append("\(scopeCount) scope\(scopeCount == 1 ? "" : "s") left out: add scopes to the parts you want to watch") }
            return list
        }

        mutating func skip(_ name: String) { skipped[name, default: 0] += 1 }

        mutating func read(type: String, tokens: [String], label: String?) {
            switch type {
            case "$", ">", "%", "?", "h", "!", "B", "#", "&": return
            case "o": scopeCount += 1; return
            default: break
            }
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
                textCount += 1
            default:
                skip(Self.partName(type))
            }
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
            case "156": return "JK flip-flop"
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
                if waveform != 1 {
                    let names = [3: "Triangle", 4: "Sawtooth", 7: "Variable"]
                    approximations.append("\(names[waveform] ?? "Waveform \(waveform)") source made a sine wave")
                }
                kind = .acVoltage
                params = ["amplitude": peak, "frequency": frequency, "offset": bias,
                          "phase": (phase * 180 / .pi).truncatingRemainder(dividingBy: 360)]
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
