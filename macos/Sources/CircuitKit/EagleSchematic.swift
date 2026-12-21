import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import KiCadKit

/// Reads an Eagle schematic (.sch, the XML Eagle has written since version 6, Fusion's electronics included) into a
/// circuit that runs.
///
/// Eagle's own nets are the connections: every pin a net segment touches, on every sheet (a net's name joins it across
/// sheets), and the power pins of gates left unplaced, joined to the net of their name as Eagle joins them. Each part's
/// gates become JSpice parts that simulate where the symbol says what they are: resistors, capacitors, inductors,
/// diodes, LEDs, transistors, op-amps and comparators (with the maker's model where the value or device names one,
/// TL072 or MMBT3904), potentiometers and trimmers, switches, switched jacks and voltage regulators, their values read
/// as Eagle writes them (4k7, 3n9, 100kB). Anything else keeps its Eagle symbol, drawn as Eagle draws it with its
/// pad numbers, as a part without a model. The power flags name the supply nets: each one whose name is a voltage
/// (+12V, -5V, 3V3) gets a DC source, so the circuit runs as soon as it opens.
///
/// The drawing keeps Eagle's arrangement: each part where Eagle has it, turned the way its pins point, with nets
/// between nearby pins drawn as wires and the long runs as labels.
public enum EagleSchematic {
    public enum ImportError: Error, CustomStringConvertible {
        case notEagle
        case binary
        case unreadable(String)
        case empty

        public var description: String {
            switch self {
            case .notEagle: return "The file is not an Eagle schematic"
            case .binary: return "This is an Eagle file from before version 6, in Eagle's old binary format. Open it in Eagle 6 or later (or Fusion) and save it again to have it in XML."
            case .unreadable(let why): return "The schematic can't be read: \(why)"
            case .empty: return "The schematic has no parts to import"
            }
        }
    }

    public struct Import {
        public var circuit: Circuit
        /// What was assumed or left out: parts without a model, values not understood, supplies added
        public var notes: [String]
    }

    /// Whether `data` looks like an Eagle XML file (a schematic or a board)
    public static func isEagle(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        return head.contains("<eagle")
    }

    /// Whether `data` is one of Eagle's pre-6 binary files
    static func isBinaryEagle(_ data: Data) -> Bool {
        // the old format's files start with a block whose first bytes are 0x10 0x80 (or 0x10 0x00 in the oldest)
        data.count > 2 && data[data.startIndex] == 0x10 && (data[data.startIndex + 1] & 0x7F) == 0
    }

    /// The circuit of an Eagle schematic file's contents
    public static func circuit(from data: Data) throws -> Import {
        guard isEagle(data) else { throw isBinaryEagle(data) ? ImportError.binary : ImportError.notEagle }
        let root = try XMLTree.parse(data)
        guard let schematic = root.first("drawing")?.first("schematic") else {
            if root.first("drawing")?.first("board") != nil {
                throw ImportError.unreadable("it is an Eagle board (.brd), not a schematic")
            }
            throw ImportError.unreadable("it has no schematic")
        }
        var reader = Reader(schematic)
        return try reader.read()
    }

    /// Each pad's net as Eagle's board takes it from the schematic, by part and pad: the nets its pins are on, and a
    /// supply pin wired to nothing on the net of its name. A part's pads left free are not listed.
    public static func padNets(from data: Data) throws -> [String: [String: String]] {
        guard isEagle(data) else { throw ImportError.notEagle }
        guard let schematic = try XMLTree.parse(data).first("drawing")?.first("schematic") else { throw ImportError.unreadable("it has no schematic") }
        var reader = Reader(schematic)
        reader.readLibraries()
        reader.readParts()
        reader.readSheets()
        var result: [String: [String: String]] = [:]
        for name in reader.partOrder {
            guard let part = reader.parts[name], let set = reader.deviceSet(of: part), let device = set.devices[part.device],
                  device.package != nil else { continue }
            for gate in set.gates {
                for pin in reader.libraries[part.library]?.symbols[gate.symbol]?.pins ?? [] {
                    var net = reader.pinNet["\(name).\(gate.name).\(pin.name)"]
                    if net == nil && (pin.direction == "pwr" || pin.direction == "sup") { net = pin.shownName }
                    guard let net else { continue }
                    for pad in device.connects["\(gate.name).\(pin.name)"] ?? [] { result[name, default: [:]][pad] = net }
                }
            }
        }
        return result
    }

    // MARK: - Eagle's file

    struct Pin {
        var name: String
        var x: Double
        var y: Double
        /// "in", "out", "io", "oc", "hiz", "pas", "pwr", "sup", "nc"
        var direction: String
        var length: String
        var rotation: String
        var visible: String
        var function: String

        /// The name as drawn: Eagle's "@2" suffix (for several pins of one name) taken off
        var shownName: String {
            if let at = name.firstIndex(of: "@"), at != name.startIndex { return String(name[..<at]) }
            return name
        }
    }

    struct Symbol {
        var name: String
        var node: XMLTree.Node
        var pins: [Pin]
    }

    struct Gate {
        var name: String
        var symbol: String
        /// "must", "can", "next", "request", "always"
        var addLevel: String
        /// Where it stands in the device, from its first gate: where Eagle puts it when it is added
        var x = 0.0
        var y = 0.0
    }

    struct Device {
        var name: String
        var package: String?
        /// "gate.pin" to the pads it is wired to
        var connects: [String: [String]]
    }

    struct DeviceSet {
        var name: String
        var prefix: String
        var gates: [Gate]
        var devices: [String: Device]
        /// Whether its parts take a value of their own (a resistor's); if not, their value is the device's name
        var userValue = false
    }

    struct Library {
        var name: String
        /// Its name for its packages' footprints: its name, or where another library of the file has that name too
        /// (Eagle's managed libraries, told apart by their URNs), its name and its URN's number
        var label: String
        var symbols: [String: Symbol]
        var deviceSets: [String: DeviceSet]
    }

    struct Part {
        var name: String
        var library: String
        var deviceSet: String
        var device: String
        var technology: String
        var value: String?
    }

    struct Instance {
        var part: String
        var gate: String
        var x: Double
        var y: Double
        var rotation: String
        var sheet: Int
    }

    /// Eagle's rotation of a part ("R90", "MR180", "SMR270"): turned anticlockwise, then mirrored left to right
    struct Transform {
        var x = 0.0
        var y = 0.0
        var angle = 0.0
        var mirror = false

        init(x: Double = 0, y: Double = 0, rotation: String) {
            self.x = x
            self.y = y
            mirror = rotation.contains("M")
            if let r = rotation.firstIndex(of: "R") {
                angle = Double(rotation[rotation.index(after: r)...]) ?? 0
            }
        }

        func apply(_ px: Double, _ py: Double) -> (x: Double, y: Double) {
            let c = cos(angle * .pi / 180), s = sin(angle * .pi / 180)
            let rx = px * c - py * s, ry = px * s + py * c
            return (x + (mirror ? -rx : rx), y + ry)
        }
    }

    // MARK: - Reading

    struct Reader {
        let schematic: XMLTree.Node
        var libraries: [String: Library] = [:]
        var parts: [String: Part] = [:]
        var partOrder: [String] = []
        var instances: [Instance] = []
        /// "part.gate.pin" to the net's name
        var pinNet: [String: String] = [:]
        var netNames = Set<String>()
        /// Nets with a supply symbol's pin on them
        var supplyNets = Set<String>()
        var notes: [String] = []

        init(_ schematic: XMLTree.Node) {
            self.schematic = schematic
        }

        static func libraryKey(_ name: String, _ urn: String?) -> String {
            urn.map { name + "|" + $0 } ?? name
        }

        mutating func readLibraries() {
            for library in schematic.first("libraries")?.all("library") ?? [] {
                let name = library["name"] ?? ""
                var symbols: [String: Symbol] = [:]
                for symbol in library.first("symbols")?.all("symbol") ?? [] {
                    let pins = symbol.all("pin").map { pin in
                        Pin(name: pin["name"] ?? "", x: pin.double("x"), y: pin.double("y"), direction: pin["direction"] ?? "io",
                            length: pin["length"] ?? "long", rotation: pin["rot"] ?? "R0", visible: pin["visible"] ?? "both",
                            function: pin["function"] ?? "none")
                    }
                    symbols[symbol["name"] ?? ""] = Symbol(name: symbol["name"] ?? "", node: symbol, pins: pins)
                }
                var sets: [String: DeviceSet] = [:]
                for set in library.first("devicesets")?.all("deviceset") ?? [] {
                    let gates = (set.first("gates")?.all("gate") ?? []).map {
                        Gate(name: $0["name"] ?? "", symbol: $0["symbol"] ?? "", addLevel: $0["addlevel"] ?? "next", x: $0.double("x"), y: $0.double("y"))
                    }
                    var devices: [String: Device] = [:]
                    for device in set.first("devices")?.all("device") ?? [] {
                        var connects: [String: [String]] = [:]
                        for connect in device.first("connects")?.all("connect") ?? [] {
                            let pads = (connect["pad"] ?? "").split(separator: " ").map(String.init)
                            connects["\(connect["gate"] ?? "").\(connect["pin"] ?? "")"] = pads
                        }
                        let deviceName = device["name"] ?? ""
                        devices[deviceName] = Device(name: deviceName, package: device["package"], connects: connects)
                    }
                    sets[set["name"] ?? ""] = DeviceSet(name: set["name"] ?? "", prefix: set["prefix"] ?? "", gates: gates, devices: devices,
                                                       userValue: set["uservalue"] == "yes")
                }
                libraries[Self.libraryKey(name, library["urn"])] = Library(name: name, label: name, symbols: symbols, deviceSets: sets)
            }
            let labels = EagleSchematic.libraryLabels(libraries.keys.map { key in
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? parts[1] : nil)
            })
            for (key, label) in labels { libraries[key]?.label = label }
        }

        mutating func readParts() {
            for part in schematic.first("parts")?.all("part") ?? [] {
                let name = part["name"] ?? ""
                guard !name.isEmpty else { continue }
                var key = Self.libraryKey(part["library"] ?? "", part["library_urn"])
                if libraries[key] == nil { key = part["library"] ?? "" }
                parts[name] = Part(name: name, library: key, deviceSet: part["deviceset"] ?? "", device: part["device"] ?? "",
                                   technology: part["technology"] ?? "", value: part["value"])
                partOrder.append(name)
            }
        }

        mutating func readSheets() {
            for (index, sheet) in (schematic.first("sheets")?.all("sheet") ?? []).enumerated() {
                for instance in sheet.first("instances")?.all("instance") ?? [] {
                    instances.append(Instance(part: instance["part"] ?? "", gate: instance["gate"] ?? "", x: instance.double("x"),
                                              y: instance.double("y"), rotation: instance["rot"] ?? "R0", sheet: index))
                }
                for net in sheet.first("nets")?.all("net") ?? [] {
                    let name = net["name"] ?? ""
                    netNames.insert(name)
                    for segment in net.all("segment") {
                        for ref in segment.all("pinref") {
                            let key = "\(ref["part"] ?? "").\(ref["gate"] ?? "").\(ref["pin"] ?? "")"
                            pinNet[key] = name
                            if let pin = pin(part: ref["part"] ?? "", gate: ref["gate"] ?? "", name: ref["pin"] ?? ""), pin.direction == "sup" {
                                supplyNets.insert(name)
                            }
                        }
                    }
                }
            }
            if schematic.first("sheets")?.all("sheet").count ?? 0 > 1 { notes.append("Sheets laid side by side, nets of one name joined across them as in Eagle.") }
            if schematic.descendants("moduleinst").count > 0 {
                notes.append("Module instances (Eagle's hierarchical design) aren't imported: only the main sheets are.")
            }
        }

        func deviceSet(of part: Part) -> DeviceSet? {
            libraries[part.library]?.deviceSets[part.deviceSet]
        }

        func symbol(of part: Part, gate: String) -> Symbol? {
            guard let set = deviceSet(of: part), let g = set.gates.first(where: { $0.name == gate }) else { return nil }
            return libraries[part.library]?.symbols[g.symbol]
        }

        func pin(part: String, gate: String, name: String) -> Pin? {
            guard let p = parts[part] else { return nil }
            return symbol(of: p, gate: gate)?.pins.first { $0.name == name }
        }

        mutating func read() throws -> Import {
            readLibraries()
            readParts()
            readSheets()
            var builder = Builder(reader: self)
            return try builder.build()
        }
    }

    // MARK: - Recognising parts

    /// What a gate is in JSpice
    enum Role: Hashable {
        case supply
        case powerGate
        case resistor, bead, capacitor, inductor
        case diode, zener, led
        case npn, pnp, nmos, pmos, njfet, pjfet
        case opAmp, comparator
        case potentiometer(wiper: String, ends: [String])
        case jack(tip: String, normal: String, sleeve: String)
        case pushButton, toggleSwitch
        case regulator
        case generic
    }

    static func normalized(_ s: String) -> String {
        s.uppercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
    }

    /// The pin among `pins` that a name in `names` (normalized) gives, or a pattern
    static func find(_ pins: [Pin], _ pattern: String) -> Pin? {
        pins.first { normalized($0.shownName).range(of: pattern, options: .regularExpression) != nil }
    }

    // MARK: - Values

    /// A value as Eagle's parts give it: "4k7", "3n9", "2.4K", "22U", "100nF", "1M" (mega: Eagle values are never
    /// SPICE's milli), "4R7", "0.1uF"
    static func number(_ text: String) -> Double? {
        // a rating, a tolerance or a dielectric after the value: "10u/25V", "100n 50V", "22uF 16V", "1k 1%", "100n X7R"
        let words = text.split(whereSeparator: { $0 == "/" || $0 == " " }).map { String($0).uppercased() }
        func isRating(_ word: String) -> Bool {
            word.range(of: #"^[0-9.]+(V|VDC|%|W|MW)$"#, options: .regularExpression) != nil
                || ["X7R", "X5R", "X7S", "Y5V", "NP0", "NPO", "C0G", "COG", "FILM", "MLCC", "ELKO", "TANT", "BP", "NP"].contains(word)
        }
        if words.count > 1, words.dropFirst().allSatisfy(isRating) { return quantity(String(words[0])) }
        return quantity(text)
    }

    static func quantity(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        for unit in ["OHMS", "OHM", "Ω", "Ω", "HZ"] where s.uppercased().hasSuffix(unit) { s = String(s.dropLast(unit.count)) }
        s = s.replacingOccurrences(of: " ", with: "")
        // "100nF", "10uH", "5V": a unit letter after a multiplier or a digit
        if s.count > 1, let last = s.last, "FHV".contains(last.uppercased()) {
            let before = s[s.index(before: s.endIndex)...].startIndex
            if before > s.startIndex, "0123456789pPnNuUµμmkKMGR".contains(s[s.index(before: before)]) { s = String(s.dropLast()) }
        }
        let pattern = #"^([0-9]*\.?[0-9]+)(MEG|Meg|meg|[pPnNuUµμmkKMGR])?([0-9]*)$"#
        guard let match = s.range(of: pattern, options: .regularExpression), match == s.startIndex..<s.endIndex else { return nil }
        let regex = try? NSRegularExpression(pattern: pattern)
        guard let result = regex?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func group(_ i: Int) -> String {
            guard let range = Range(result.range(at: i), in: s) else { return "" }
            return String(s[range])
        }
        let multiplier: Double
        switch group(2) {
        case "p", "P": multiplier = 1e-12
        case "n", "N": multiplier = 1e-9
        case "u", "U", "µ", "μ": multiplier = 1e-6
        case "m": multiplier = 1e-3
        case "k", "K": multiplier = 1e3
        case "M", "MEG", "Meg", "meg": multiplier = 1e6
        case "G": multiplier = 1e9
        default: multiplier = 1
        }
        let fraction = group(3)
        if !fraction.isEmpty && group(1).contains(".") { return nil }
        guard let value = Double(group(1) + (fraction.isEmpty ? "" : "." + fraction)) else { return nil }
        return value * multiplier
    }

    /// A potentiometer's value and taper: "100kB", "B100K", "10k lin", "A50k" (A audio, B linear, as Alpha marks them)
    static func potentiometer(_ text: String) -> (resistance: Double, audio: Bool?)? {
        var s = text.trimmingCharacters(in: .whitespaces)
        var audio: Bool?
        let upper = s.uppercased()
        for (word, isAudio) in [("LOG", true), ("LIN", false), ("AUDIO", true)] where upper.contains(word) {
            audio = isAudio
            s = s.replacingOccurrences(of: word, with: "", options: .caseInsensitive)
        }
        s = s.trimmingCharacters(in: .whitespaces)
        if let value = number(s) { return (value, audio) }
        if let first = s.first, "AaBb".contains(first), let value = number(String(s.dropFirst())) {
            return (value, first.uppercased() == "A")
        }
        if let last = s.last, "AaBb".contains(last), let value = number(String(s.dropLast())) {
            return (value, last.uppercased() == "A")
        }
        return nil
    }

    /// The maker's model of `kind` that a part's names give: the value, the device set with its technology, the
    /// device's name ("TL072CP", "MMBT3904" for a 2N3904 in SOT-23, "78L*" with "05")
    static func model(_ kind: ElementKind, names: [String]) -> PartModel? {
        let models = kind.models.filter { !["GENERIC", "IDEAL", "WHITE"].contains($0.name.uppercased()) && !$0.name.hasPrefix("Generic") }
        func key(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }
        var candidates: [String] = []
        for name in names where !name.isEmpty {
            var k = key(name)
            candidates.append(k)
            // surface-mount names of through-hole parts: MMBT3904 is a 2N3904, BC847 a BC547, MMBF5457 a 2N5457
            if k.hasPrefix("MMBT") || k.hasPrefix("MMBF") || k.hasPrefix("PMBT") { k = "2N" + k.dropFirst(4) }
            if k.hasPrefix("BC8") { k = "BC5" + k.dropFirst(3) }
            if k.hasPrefix("SMBJ") || k.hasPrefix("MMBD") { k = "1N" + k.dropFirst(4) }
            candidates.append(k)
        }
        var best: (model: PartModel, length: Int)?
        for model in models {
            for name in [model.name] + model.aliases {
                let m = key(name)
                guard m.count >= 3 else { continue }
                for candidate in candidates where candidate == m || candidate.hasPrefix(m) || (m.count >= 5 && candidate.contains(m)) {
                    if best == nil || m.count > best!.length { best = (model, m.count) }
                }
            }
        }
        return best?.model
    }

    // MARK: - Building the circuit

    struct Built {
        var part: NetlistPart
        /// Each terminal's place in Eagle's drawing, in grid units (y downwards)
        var places: [String: (x: Double, y: Double)]
        /// The Eagle sheet it is drawn on
        var sheet = 0
        /// The Eagle part it is (all or a gate of): the board's reference
        var reference = ""
        /// Its place among the part's units, from 0
        var unit = 0
        /// Each terminal's pads on the Eagle package (empty for a part without a model, whose pins are numbered by
        /// their pads), nil where the part has no package
        var pads: [String: [String]]?
        /// The Eagle package as a footprint ("Eagle_TomW:R0603")
        var footprint: String?
        /// Eagle's value for the part ("TL072CP", "10K")
        var value = ""
        /// Not on the board: a supply standing for what the board's connector brings, a part Eagle has no package for
        var offBoard = false
    }

    /// A footprint's name for an Eagle library's package: "Eagle_TomW:R0603" (KiCad's library nicknames take letters,
    /// digits, - and _)
    /// Each library's label for its footprints (`Library.label`), by `Reader.libraryKey`
    static func libraryLabels(_ libraries: [(name: String, urn: String?)]) -> [String: String] {
        let counts = Dictionary(libraries.map { ($0.name, 1) }, uniquingKeysWith: +)
        var labels: [String: String] = [:]
        for (name, urn) in libraries {
            let number = urn.map { String($0.reversed().prefix { $0.isNumber }.reversed()) } ?? ""
            labels[Reader.libraryKey(name, urn)] = (counts[name] ?? 0) > 1 && !number.isEmpty ? "\(name)_\(number)" : name
        }
        return labels
    }

    static func footprintID(library: String, package: String) -> String {
        let clean = String(library.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        // (a name KiCad can split and keep as a file's: no colons or slashes)
        let name = String(package.map { "/\\:".contains($0) ? "_" : $0 })
        return "Eagle_\(clean.isEmpty ? "library" : clean):\(name)"
    }

    struct Builder {
        let reader: Reader
        var notes: [String]
        var built: [Built] = []
        /// Each part's next unit for pins of its own (an op-amp's supply pins in the gate of one amplifier)
        var nextUnit: [String: Int] = [:]
        var generic: [String: PartDefinition] = [:]
        var unsimulated: [String] = []
        var unread: [String] = []
        var unmodelled: [String] = []
        var beads: [String] = []

        init(reader: Reader) {
            self.reader = reader
            notes = reader.notes
        }

        static func isGroundNet(_ name: String) -> Bool {
            let s = normalized(name)
            return ["GND", "AGND", "DGND", "PGND", "SGND", "GNDA", "GNDD", "GROUND", "0V", "0", "AGROUND", "DGROUND"].contains(s)
                || s.hasPrefix("GND")
        }

        /// A supply's voltage from its net's name: "+12V", "-5V", "5V", "3V3", "+3.3V" (VCC or VDD say none: left undriven)
        static func supplyVoltage(_ name: String) -> Double? {
            let s = normalized(name)
            if let match = s.range(of: #"^([+-]?)(\d+)(?:[V.](\d+))?V?$"#, options: .regularExpression), match == s.startIndex..<s.endIndex {
                let sign = s.hasPrefix("-") ? -1.0 : 1.0
                let digits = s.filter { $0.isNumber || $0 == "." || $0 == "V" }.replacingOccurrences(of: "V", with: ".")
                let trimmed = digits.hasSuffix(".") ? String(digits.dropLast()) : digits
                return Double(trimmed).map { $0 * sign }
            }
            return nil
        }

        /// The net a pin is on: Eagle's net, or for a power pin wired to nothing, the net of its name (Eagle's
        /// implicit supply connection, which its board has too)
        func net(part: String, gate: String, pin: Pin) -> String? {
            if let net = reader.pinNet["\(part).\(gate).\(pin.name)"] { return net }
            if pin.direction == "pwr" || pin.direction == "sup" { return pin.shownName }
            return nil
        }

        mutating func build() throws -> Import {
            let byPart = Dictionary(grouping: reader.instances, by: \.part)
            for name in reader.partOrder {
                guard let part = reader.parts[name], let set = reader.deviceSet(of: part), let instances = byPart[name] else { continue }
                var roles: [String: Role] = [:]
                for gate in set.gates {
                    guard let symbol = reader.libraries[part.library]?.symbols[gate.symbol] else { continue }
                    roles[gate.name] = role(of: part, set: set, gate: gate, symbol: symbol)
                }
                let modelled = roles.values.contains { ![.supply, .powerGate, .generic].contains($0) }
                let hasPackage = set.devices[part.device]?.package != nil
                nextUnit[name] = set.gates.count
                let first = instances[0]
                let firstGate = set.gates.first { $0.name == first.gate }
                for (index, gate) in set.gates.enumerated() {
                    guard let symbol = reader.libraries[part.library]?.symbols[gate.symbol], var role = roles[gate.name], role != .supply
                    else { continue }
                    // an op-amp's supply pins: a part without a model, wired to its supplies, on the board with the
                    // op-amps of its package
                    let supplyUnit = role == .powerGate
                    if supplyUnit { role = .generic }
                    var instance = instances.first { $0.gate == gate.name }
                    if instance == nil, supplyUnit || symbol.pins.allSatisfy({ $0.direction == "pwr" || $0.direction == "sup" }), hasPackage {
                        // a gate Eagle leaves off the drawing, wired by its pins' names: drawn where Eagle would add it
                        instance = Instance(part: name, gate: gate.name, x: first.x + gate.x - (firstGate?.x ?? 0),
                                            y: first.y + gate.y - (firstGate?.y ?? 0), rotation: "R0", sheet: first.sheet)
                    }
                    // other gates left off (an unused amplifier): their pads free, as on Eagle's board
                    guard let instance else { continue }
                    let elementName = set.gates.count > 1 ? name + KiCadSymbol.unitLetters(index + 1) : name
                    add(part: part, set: set, gate: gate, unit: index + 1, symbol: symbol, role: role, instance: instance, name: elementName,
                        modelled: modelled && supplyUnit)
                }
            }
            addSupplies()
            tieGrounds()
            guard built.contains(where: { $0.part.kind != .dcVoltage }) else { throw ImportError.empty }
            summarize()
            return Import(circuit: try layout(), notes: notes)
        }

        // MARK: Roles

        func role(of part: Part, set: DeviceSet, gate: Gate, symbol: Symbol) -> Role {
            let pins = symbol.pins
            guard !pins.isEmpty else { return .supply }
            if pins.allSatisfy({ $0.direction == "sup" }) { return .supply }
            if set.gates.count > 1 && pins.allSatisfy({ $0.direction == "pwr" }) { return .powerGate }
            let signal = pins.filter { $0.direction != "pwr" }
            let words = [symbol.name, set.name, gate.name, part.value ?? "", part.device].map(normalized)
            let text = words.joined(separator: " ")
            let prefix = normalized(set.prefix.isEmpty ? String(part.name.prefix { $0.isLetter }) : set.prefix)
            func has(_ word: String) -> Bool { text.contains(word) }
            let names = Set(signal.map { normalized($0.shownName) })

            // op-amps and comparators: two inputs and an output
            if find(signal, #"^(-|−|-IN|IN-|INV|INN|-INPUT|IN−)[A-D0-9]?$"#) != nil,
               find(signal, #"^(\+|\+IN|IN\+|NONINV|INP|\+INPUT)[A-D0-9]?$"#) != nil,
               find(signal, #"^(OUT|O|VOUT|OUTPUT|Q)[A-D0-9]?$"#) != nil, signal.count == 3 {
                return EagleSchematic.model(.comparator, names: modelNames(part, set)) != nil || has("COMPARATOR") ? .comparator : .opAmp
            }
            if signal.count >= 3, EagleSchematic.model(.regulator, names: modelNames(part, set)) != nil
                || has("REGULATOR") || has("78XX") || has("79XX") || has("LM317") || has("LM337") || has("1117") {
                if find(signal, #"^(VI|IN|VIN|I|INPUT)$"#) != nil, find(signal, #"^(VO|OUT|VOUT|O|OUTPUT)$"#) != nil,
                   find(pins, #"^(GND|COM|COMMON|ADJ|ADJ/GND|GND/ADJ|G)$"#) != nil {
                    return .regulator
                }
            }
            if signal.count == 2 {
                let anode = names.contains { ["A", "ANODE", "+"].contains($0) }
                let cathode = names.contains { ["C", "K", "CATHODE", "-"].contains($0) }
                if has("LED") && anode && cathode { return .led }
                if (has("DIODE") || has("ZENER") || prefix == "D" || prefix == "ZD" || has("SCHOTTKY")) && anode && cathode
                    && !has("BRIDGE") {
                    let zener = has("ZENER") || has("ZD") || has("BZX") || has("BZT") || has("1N47") || has("1N52") || prefix == "ZD"
                    return zener ? .zener : .diode
                }
                if has("BEAD") || has("FERRITE") || prefix == "FB" { return .bead }
                if prefix.hasPrefix("R") && !has("POT") && !has("TRIM") || symbol.name.uppercased().hasPrefix("R-")
                    || symbol.name.uppercased() == "R" || has("RESISTOR") {
                    if !has("LDR") && !has("THERM") && !has("NTC") && !has("PTC") && !has("FUSE") { return .resistor }
                }
                if prefix == "C" || prefix == "CP" || symbol.name.uppercased().hasPrefix("C-") || symbol.name.uppercased() == "C"
                    || has("CAPACITOR") || has("CAP") || has("CPOL") || has("ELKO") {
                    return .capacitor
                }
                if (prefix == "L" || has("INDUCTOR") || symbol.name.uppercased() == "L" || has("CHOKE")) && !has("LED") { return .inductor }
                if has("SWITCH") || has("SPST") || has("BUTTON") || has("PUSH") || has("TACT") || prefix == "S" || prefix == "SW" {
                    return has("PUSH") || has("BUTTON") || has("TACT") || has("MOMENT") ? .pushButton : .toggleSwitch
                }
            }
            if signal.count == 3 {
                if names == ["B", "C", "E"] || names == ["BASE", "COLLECTOR", "EMITTER"] {
                    if has("PNP") { return .pnp }
                    if has("NPN") { return .npn }
                    if EagleSchematic.model(.pnp, names: modelNames(part, set)) != nil { return .pnp }
                    return .npn
                }
                if names == ["G", "D", "S"] || names == ["GATE", "DRAIN", "SOURCE"] {
                    let pChannel = has("PMOS") || has("PCH") || has("P-CH") || has("PFET") || has("MOSFET-P") || has("-P")
                        || EagleSchematic.model(.pmos, names: modelNames(part, set)) != nil
                    if has("JFET") || has("J-FET") || EagleSchematic.model(.njfet, names: modelNames(part, set)) != nil {
                        return pChannel ? .pjfet : .njfet
                    }
                    return pChannel ? .pmos : .nmos
                }
                let pot = has("POT") || has("TRIM") || has("SLIDER") || has("FADER") || ["VR", "RV", "P", "POT", "TR"].contains(prefix)
                    || (prefix == "R" && signal.count == 3)
                if pot, let (wiper, ends) = potentiometerPins(signal) { return .potentiometer(wiper: wiper, ends: ends) }
                if has("JACK") || has("PJ301") || has("THONK") || has("PJ398") {
                    if let t = find(signal, "^(T|TIP)$"), let s = find(signal, "^(S|SLEEVE|GND)$"),
                       let n = find(signal, "^(N|SW|SWITCH|NORMAL|TN|TS)$") {
                        return .jack(tip: t.name, normal: n.name, sleeve: s.name)
                    }
                    // Thonkiconn's lugs as their libraries number them: 1 sleeve, 2 the switch (normal), 3 tip
                    if names == ["1", "2", "3"] { return .jack(tip: "3", normal: "2", sleeve: "1") }
                }
            }
            if signal.count == 4 && names.isSuperset(of: ["A", "E", "S"]) && (has("POT") || ["VR", "RV", "P", "POT", "R"].contains(prefix)) {
                // a potentiometer with a pin for its case
                let three = signal.filter { ["A", "E", "S"].contains(normalized($0.shownName)) }
                if let (wiper, ends) = potentiometerPins(three) { return .potentiometer(wiper: wiper, ends: ends) }
            }
            return .generic
        }

        /// The value Eagle shows for a part: its own, or (where its device set takes none) the device's name, the
        /// set's with its technology for * (or after it) and its package variant for ? (or after it): "78L05F"
        static func shownValue(_ part: Part, _ set: DeviceSet) -> String {
            if let value = part.value { return value }
            guard !set.userValue else { return "" }
            var name = set.name.contains("*") ? set.name.replacingOccurrences(of: "*", with: part.technology) : set.name + part.technology
            name = name.contains("?") ? name.replacingOccurrences(of: "?", with: part.device) : name + part.device
            return name
        }

        func modelNames(_ part: Part, _ set: DeviceSet) -> [String] {
            [part.value ?? "", set.name.replacingOccurrences(of: "*", with: part.technology), part.deviceSet + part.device,
             set.name.replacingOccurrences(of: "*", with: "")]
        }

        /// A potentiometer's wiper and ends: Eagle's S (Schleifer) between A and E, W between CW and CCW, else the one
        /// pin standing off the line of the other two
        func potentiometerPins(_ pins: [Pin]) -> (String, [String])? {
            guard pins.count == 3 else { return nil }
            if let s = find(pins, "^(S|W|WIPER|SLIDER|2W)$") {
                return (s.name, pins.filter { $0.name != s.name }.map(\.name))
            }
            for (k, pin) in pins.enumerated() {
                let others = pins.enumerated().filter { $0.offset != k }.map(\.element)
                let (p, q) = (others[0], others[1])
                let collinearX = abs(p.x - q.x) < 0.01 && abs(pin.x - p.x) > 0.01
                let collinearY = abs(p.y - q.y) < 0.01 && abs(pin.y - p.y) > 0.01
                if collinearX || collinearY { return (pin.name, [p.name, q.name]) }
            }
            return nil
        }

        // MARK: Parts

        mutating func add(part: Part, set: DeviceSet, gate: Gate, unit: Int, symbol: Symbol, role: Role, instance: Instance, name: String,
                          modelled: Bool = false) {
            let transform = Transform(x: instance.x, y: instance.y, rotation: instance.rotation)
            let device = set.devices[part.device]
            let footprint = device?.package.map { EagleSchematic.footprintID(library: reader.libraries[part.library]?.label ?? "", package: $0) }
            func place(_ pin: Pin) -> (x: Double, y: Double) {
                let p = transform.apply(pin.x, pin.y)
                return (p.x / 2.54, -p.y / 2.54)
            }
            func pin(_ pinName: String) -> Pin? { symbol.pins.first { $0.name == pinName } }
            var connections: [String: String] = [:]
            var places: [String: (x: Double, y: Double)] = [:]
            var used: [String: String] = [:]
            func wire(_ terminal: String, _ pinName: String?) {
                guard let pinName, let p = pin(pinName) else { return }
                used[terminal] = pinName
                places[terminal] = place(p)
                if let net = net(part: part.name, gate: gate.name, pin: p) { connections[terminal] = net }
            }
            func first(_ pattern: String) -> String? { find(symbol.pins, pattern)?.name }
            let value = part.value ?? ""
            let models = modelNames(part, set)
            var kind: ElementKind
            var params: [String: Double] = [:]
            var netlistPart: NetlistPart
            switch role {
            case .supply, .powerGate:
                return
            case .resistor, .bead:
                kind = .resistor
                if role == .bead {
                    params["resistance"] = 0.1
                    beads.append(name)
                } else if let r = number(value) {
                    params["resistance"] = r
                } else {
                    unread.append(Self.quoted(name, value))
                }
                let two = symbol.pins.filter { $0.direction != "pwr" }
                wire("a", two[0].name)
                wire("b", two[1].name)
            case .capacitor:
                kind = .capacitor
                if let c = number(value), c < 10 { params["capacitance"] = c } else { unread.append(Self.quoted(name, value)) }
                let two = symbol.pins.filter { $0.direction != "pwr" }
                let plus = two.first { $0.shownName == "+" } ?? two[0]
                wire("a", plus.name)
                wire("b", two.first { $0.name != plus.name }?.name)
            case .inductor:
                kind = .inductor
                if let l = number(value) { params["inductance"] = l } else { unread.append(Self.quoted(name, value)) }
                let two = symbol.pins.filter { $0.direction != "pwr" }
                wire("a", two[0].name)
                wire("b", two[1].name)
            case .diode, .zener, .led:
                kind = role == .led ? .led : role == .zener ? .zener : .diode
                if let model = EagleSchematic.model(kind, names: models) {
                    params = model.values
                } else if kind == .zener, let v = zenerVoltage(models) {
                    params["breakdown"] = v
                } else if kind == .diode && !value.isEmpty && value.uppercased() != "DIODE" {
                    unmodelled.append("\(name) (\(value))")
                }
                if kind == .led {
                    let text = models.joined(separator: " ").uppercased()
                    for (word, color) in [("RED", 0.0), ("GREEN", 1), ("GRN", 1), ("BLUE", 2), ("BLU", 2), ("YELLOW", 3), ("YEL", 3),
                                          ("WHITE", 4), ("WHT", 4)] where text.contains(word) {
                        params["color"] = color
                    }
                }
                wire("anode", first("^(A|ANODE|\\+)$"))
                wire("cathode", first("^(C|K|CATHODE|-)$"))
            case .npn, .pnp, .nmos, .pmos, .njfet, .pjfet:
                let kinds: [Role: ElementKind] = [.npn: .npn, .pnp: .pnp, .nmos: .nmos, .pmos: .pmos, .njfet: .njfet, .pjfet: .pjfet]
                kind = kinds[role] ?? .npn
                if let model = EagleSchematic.model(kind, names: models) {
                    params = model.values
                } else if !value.isEmpty {
                    unmodelled.append("\(name) (\(value))")
                }
                if kind.isBipolar {
                    wire("base", first("^(B|BASE)$"))
                    wire("collector", first("^(C|COLLECTOR)$"))
                    wire("emitter", first("^(E|EMITTER)$"))
                } else {
                    wire("gate", first("^(G|GATE)$"))
                    wire("drain", first("^(D|DRAIN)$"))
                    wire("source", first("^(S|SOURCE)$"))
                }
            case .opAmp, .comparator:
                kind = role == .comparator ? .comparator : .opAmp
                if let model = EagleSchematic.model(kind, names: models) {
                    params = model.values
                } else {
                    let label = [value, set.name].first { !$0.isEmpty } ?? name
                    unmodelled.append("\(name) (\(label))")
                }
                if kind == .opAmp, let rails = supplyRails(of: part, set: set) {
                    // the output swings within the supplies it is on, short of them by what the maker's model is
                    // (written for ±15 V, or for a single supply twice its midpoint): an MCP6002 on 5 V, a TL072 on ±12 V
                    let midpoint = params["midpoint"] ?? 0, limit = params["limit"] ?? 15
                    let half = midpoint > 0.5 ? midpoint : max(15, limit)
                    params["midpoint"] = (rails.high + rails.low) / 2
                    params["limit"] = max((rails.high - rails.low) / 2 - max(half - limit, 0), 0.1)
                }
                let signal = symbol.pins.filter { $0.direction != "pwr" }
                wire("minus", find(signal, #"^(-|−|-IN|IN-|INV|INN|-INPUT|IN−)[A-D0-9]?$"#)?.name)
                wire("plus", find(signal, #"^(\+|\+IN|IN\+|NONINV|INP|\+INPUT)[A-D0-9]?$"#)?.name)
                wire("out", find(signal, #"^(OUT|O|VOUT|OUTPUT|Q)[A-D0-9]?$"#)?.name)
            case .potentiometer(let wiper, let ends):
                kind = .potentiometer
                if let (r, audio) = EagleSchematic.potentiometer(value) ?? EagleSchematic.potentiometer(set.name) {
                    params["resistance"] = r
                    if let audio { params["taper"] = audio ? 1 : 0 }
                } else {
                    unread.append(Self.quoted(name, value))
                }
                wire("a", ends[0])
                wire("b", ends[1])
                wire("wiper", wiper)
            case .jack(let tip, let normal, let sleeve):
                kind = .jack
                wire("tip", tip)
                wire("normal", normal)
                wire("sleeve", sleeve)
            case .pushButton, .toggleSwitch:
                kind = role == .pushButton ? .pushButton : .toggleSwitch
                let two = symbol.pins.filter { $0.direction != "pwr" }
                wire("a", two[0].name)
                wire("b", two[1].name)
            case .regulator:
                kind = .regulator
                if let model = EagleSchematic.model(.regulator, names: models) {
                    params = model.values
                } else {
                    unmodelled.append("\(name) (\([value, set.name].first { !$0.isEmpty } ?? ""))")
                }
                wire("in", first("^(VI|IN|VIN|I|INPUT)$"))
                wire("out", first("^(VO|OUT|VOUT|O|OUTPUT)$"))
                // the common pin: one of several GND pins (78xx in SOT-89 has two) that is wired
                let commons = symbol.pins.filter { normalized($0.shownName).range(of: "^(GND|COM|COMMON|ADJ|ADJ/GND|GND/ADJ|G)$", options: .regularExpression) != nil }
                let common = commons.first { net(part: part.name, gate: gate.name, pin: $0) != nil } ?? commons.first
                wire("common", common?.name)
            case .generic:
                kind = .part
                let definition = genericDefinition(part: part, set: set).unit(unit)
                var terminalPlaces: [String: (x: Double, y: Double)] = [:]
                for terminal in definition.terminals {
                    // the Eagle pin each KiCad pin came from: the pin's name and pad
                    guard let kicadPin = terminal.pins.first,
                          let eaglePin = symbol.pins.first(where: { pinNumber(of: $0, gate: gate, in: part, set: set) == kicadPin.number })
                    else { continue }
                    terminalPlaces[terminal.name] = place(eaglePin)
                    let nets = terminal.pins.compactMap { k in
                        symbol.pins.first { pinNumber(of: $0, gate: gate, in: part, set: set) == k.number }
                            .flatMap { net(part: part.name, gate: gate.name, pin: $0) }
                    }
                    if let net = nets.first { connections[terminal.name] = net }
                }
                places = terminalPlaces
                netlistPart = NetlistPart(kind: .part, name: name, connections: connections, id: UUID())
                netlistPart.part = definition
                built.append(Built(part: netlistPart, places: places, sheet: instance.sheet, reference: part.name, unit: unit - 1,
                                   pads: footprint == nil ? nil : [:], footprint: footprint, offBoard: footprint == nil))
                if !modelled { unsimulated.append(name + (value.isEmpty ? "" : " (\(value))")) }
                return
            }
            netlistPart = NetlistPart(kind: kind, name: name, params: params, connections: connections, id: UUID())
            // each terminal's pads; the gate's other pins on the net of a terminal (a regulator's second ground pin)
            // with it, those on other nets (an op-amp's supply pins drawn in one of its amplifiers, a pot's case) on
            // a part of their own, so every pad has its net
            var pads: [String: [String]]?
            if let device, device.package != nil {
                var map: [String: [String]] = [:]
                for (terminal, pinName) in used { map[terminal] = device.connects["\(gate.name).\(pinName)"] ?? [] }
                var rest: [Pin] = []
                for p in symbol.pins where !used.values.contains(p.name) {
                    guard let numbers = device.connects["\(gate.name).\(p.name)"], !numbers.isEmpty,
                          let n = net(part: part.name, gate: gate.name, pin: p) else { continue }
                    if let terminal = connections.sorted(by: { $0.key < $1.key }).first(where: { $0.value == n })?.key {
                        map[terminal, default: []] += numbers
                    } else {
                        rest.append(p)
                    }
                }
                pads = map
                if !rest.isEmpty { addPins(rest, of: part, set: set, gate: gate, place: place, footprint: footprint, sheet: instance.sheet) }
            }
            built.append(Built(part: netlistPart, places: places, sheet: instance.sheet, reference: part.name, unit: unit - 1,
                               pads: pads, footprint: footprint, value: Builder.shownValue(part, set), offBoard: pads == nil))
        }

        /// Pins of a gate that its JSpice part has no terminals for (an op-amp's supply pins drawn with one of its
        /// amplifiers), as a part of their own: a box with those pins, numbered by their pads
        mutating func addPins(_ pins: [Pin], of part: Part, set: DeviceSet, gate: Gate, place: (Pin) -> (x: Double, y: Double),
                              footprint: String?, sheet: Int) {
            let device = set.devices[part.device]
            var boxPins: [PartDefinition.BoxPin] = []
            var connections: [String: String] = [:]
            var places: [String: (x: Double, y: Double)] = [:]
            for pin in pins {
                for pad in device?.connects["\(gate.name).\(pin.name)"] ?? [] {
                    let type: KiCadSymbol.PinType = pin.direction == "pwr" ? .powerIn : pin.direction == "sup" ? .powerOut : .passive
                    boxPins.append(PartDefinition.BoxPin(name: pin.shownName, number: pad, type: type))
                    connections[pad] = net(part: part.name, gate: gate.name, pin: pin)
                    places[pad] = place(pin)
                }
            }
            let unit = nextUnit[part.name] ?? set.gates.count
            nextUnit[part.name] = unit + 1
            let library = reader.libraries[part.library]?.name ?? "Eagle"
            let symbol = PartDefinition.boxSymbol(name: "\(set.name.replacingOccurrences(of: "*", with: part.technology)) \(gate.name) pins",
                                                  reference: set.prefix.isEmpty ? "U" : set.prefix, footprint: footprint ?? "",
                                                  description: "\(part.name)'s pins drawn with \(gate.name) in Eagle", left: boxPins)
            var netlistPart = NetlistPart(kind: .part, name: part.name + KiCadSymbol.unitLetters(unit + 1), connections: connections, id: UUID())
            netlistPart.part = PartDefinition(library: library, symbol: symbol)
            built.append(Built(part: netlistPart, places: places, sheet: sheet, reference: part.name, unit: unit, pads: [:],
                               footprint: footprint, offBoard: footprint == nil))
        }

        /// The supplies a part's power pins are on, where their nets' names say their voltages (+12V, -12V, 5V, GND): an
        /// op-amp's, whichever of its gates draws them
        func supplyRails(of part: Part, set: DeviceSet) -> (high: Double, low: Double)? {
            var volts: [Double] = []
            for gate in set.gates {
                for pin in reader.libraries[part.library]?.symbols[gate.symbol]?.pins ?? [] where pin.direction == "pwr" {
                    guard let net = net(part: part.name, gate: gate.name, pin: pin) else { continue }
                    if Topology.isGroundName(net) || Self.isGroundNet(net) {
                        volts.append(0)
                    } else if let v = Self.supplyVoltage(net) {
                        volts.append(v)
                    } else {
                        return nil
                    }
                }
            }
            guard let high = volts.max(), let low = volts.min(), high > low else { return nil }
            return (high, low)
        }

        /// A part's name with the value Eagle gives it, for a note
        static func quoted(_ name: String, _ value: String) -> String {
            value.isEmpty ? "\(name) (no value)" : "\(name) (\"\(value)\")"
        }

        func zenerVoltage(_ names: [String]) -> Double? {
            for name in names {
                // BZX55C5V1, 1N4733 (5.1 V) are named by their voltage
                if let range = name.uppercased().range(of: #"\d+V\d+"#, options: .regularExpression) {
                    let text = name.uppercased()[range].replacingOccurrences(of: "V", with: ".")
                    if let v = Double(text) { return v }
                }
            }
            return nil
        }

        /// A pin's pad numbers on the part's device, joined, or its name where the device has no package
        func pinNumber(of pin: Pin, gate: Gate, in part: Part, set: DeviceSet) -> String {
            let pads = set.devices[part.device]?.connects["\(gate.name).\(pin.name)"] ?? []
            return pads.first ?? pin.shownName
        }

        // MARK: Parts without a model, with their Eagle symbol

        mutating func genericDefinition(part: Part, set: DeviceSet) -> PartDefinition {
            let key = "\(part.library)/\(set.name)/\(part.device)/\(part.technology)/\(part.value ?? "")"
            if let known = generic[key] { return known }
            let library = reader.libraries[part.library]
            let device = set.devices[part.device]
            var name = set.name.replacingOccurrences(of: "*", with: part.technology) + part.device
            if name.isEmpty { name = part.name }
            var symbol = KiCadSymbol(name: name)
            symbol[field: "Reference"] = set.prefix.isEmpty ? String(part.name.prefix { $0.isLetter }) : set.prefix
            symbol[field: "Value"] = Builder.shownValue(part, set)
            symbol[field: "Description"] = "Eagle: \(library?.name ?? "") \(set.name) \(part.device)" + (device?.package.map { ", package \($0)" } ?? "")
            if let package = device?.package { symbol[field: "Footprint"] = EagleSchematic.footprintID(library: library?.label ?? "", package: package) }
            symbol.unitCount = max(set.gates.count, 1)
            var showNames = false, showNumbers = false
            for (index, gate) in set.gates.enumerated() {
                guard let eagle = library?.symbols[gate.symbol] else { continue }
                let unit = set.gates.count > 1 ? index + 1 : 1
                for item in Self.graphics(eagle.node) {
                    switch item {
                    case .field(let field, let position, let angle):
                        guard unit == 1, let k = symbol.fields.firstIndex(where: { $0.name == field }) else { continue }
                        symbol.fields[k].position = position
                        symbol.fields[k].angle = angle
                        symbol.fields[k].effects.horizontal = .left
                        symbol.fields[k].effects.vertical = .bottom
                    case .drawing(let drawing):
                        symbol.items.append(KiCadSymbol.Item(unit: unit, bodyStyle: 1, drawing: drawing))
                    }
                }
                for pin in eagle.pins {
                    if ["both", "pin"].contains(pin.visible) { showNames = true }
                    if ["both", "pad"].contains(pin.visible) { showNumbers = true }
                    var p = KiCadSymbol.Pin()
                    p.position = Self.point(pin.x, pin.y)
                    switch pin.rotation.filter({ $0.isNumber }) {
                    case "90": p.orientation = .up
                    case "180": p.orientation = .left
                    case "270": p.orientation = .down
                    default: p.orientation = .right
                    }
                    p.length = ["point": 0, "short": 25400, "middle": 50800, "long": 76200][pin.length] ?? 76200
                    p.type = ["in": .input, "out": .output, "io": .bidirectional, "oc": .openCollector, "hiz": .triState,
                              "pas": .passive, "pwr": .powerIn, "sup": .powerOut, "nc": .noConnect][pin.direction] ?? .unspecified
                    p.shape = ["dot": .inverted, "clk": .clock, "dotclk": .invertedClock][pin.function] ?? .line
                    let shown = pin.shownName
                    p.name = shown.hasPrefix("!") ? "~{\(shown.dropFirst().replacingOccurrences(of: "!", with: ""))}" : shown
                    let pads = device?.connects["\(gate.name).\(pin.name)"] ?? []
                    p.number = pads.first ?? shown
                    // a pin wired to several pads: the others hidden under it, as KiCad's libraries stack them
                    symbol.items.append(KiCadSymbol.Item(unit: unit, bodyStyle: 1, drawing: .pin(p)))
                    for pad in pads.dropFirst() {
                        var hidden = p
                        hidden.number = pad
                        hidden.visible = false
                        symbol.items.append(KiCadSymbol.Item(unit: unit, bodyStyle: 1, drawing: .pin(hidden)))
                    }
                }
            }
            symbol.showPinNames = showNames
            symbol.showPinNumbers = showNumbers
            symbol.pinNameOffset = KiCadSymbol.mils(20)
            let definition = PartDefinition(library: library?.name ?? "Eagle", symbol: symbol)
            generic[key] = definition
            return definition
        }

        enum Graphic {
            case field(String, KiCadSymbolPoint, Double)
            case drawing(KiCadSymbol.Drawing)
        }

        /// Eagle's millimetres (y upwards) to KiCad's internal units (y downwards)
        static func point(_ x: Double, _ y: Double) -> KiCadSymbolPoint {
            KiCadSymbolPoint(Int((x * 10000).rounded()), Int((-y * 10000).rounded()))
        }

        static func graphics(_ symbol: XMLTree.Node) -> [Graphic] {
            var result: [Graphic] = []
            for node in symbol.children {
                let width = Int((node.double("width") * 10000).rounded())
                switch node.name {
                case "wire":
                    var shape = KiCadSymbol.Shape(kind: .poly)
                    let (x1, y1, x2, y2) = (node.double("x1"), node.double("y1"), node.double("x2"), node.double("y2"))
                    let curve = node.double("curve")
                    if curve != 0 {
                        // an arc of `curve` degrees, anticlockwise from the first end: as a polyline
                        let chord = hypot(x2 - x1, y2 - y1)
                        let angle = curve * .pi / 180
                        let radius = chord / (2 * sin(abs(angle) / 2))
                        let (mx, my) = ((x1 + x2) / 2, (y1 + y2) / 2)
                        let h = radius * cos(angle / 2) * (curve > 0 ? 1 : -1)
                        let (nx, ny) = (-(y2 - y1) / chord, (x2 - x1) / chord)
                        let (cx, cy) = (mx + nx * h, my + ny * h)
                        let start = atan2(y1 - cy, x1 - cx)
                        let steps = max(4, Int(abs(curve) / 10))
                        shape.points = (0...steps).map { k in
                            let a = start + angle * Double(k) / Double(steps)
                            return point(cx + radius * cos(a), cy + radius * sin(a))
                        }
                    } else {
                        shape.points = [point(x1, y1), point(x2, y2)]
                    }
                    shape.stroke.width = width
                    result.append(.drawing(.shape(shape)))
                case "circle":
                    var shape = KiCadSymbol.Shape(kind: .circle)
                    let (x, y, r) = (node.double("x"), node.double("y"), node.double("radius"))
                    shape.start = point(x, y)
                    shape.end = point(x + r, y)
                    shape.stroke.width = width
                    if width == 0 { shape.fill.type = .outline }
                    result.append(.drawing(.shape(shape)))
                case "rectangle":
                    var shape = KiCadSymbol.Shape(kind: .poly)
                    let (x1, y1, x2, y2) = (node.double("x1"), node.double("y1"), node.double("x2"), node.double("y2"))
                    let turn = Transform(x: (x1 + x2) / 2, y: (y1 + y2) / 2, rotation: node["rot"] ?? "R0")
                    let corners = [(x1, y1), (x2, y1), (x2, y2), (x1, y2), (x1, y1)].map { c in
                        turn.apply(c.0 - (x1 + x2) / 2, c.1 - (y1 + y2) / 2)
                    }
                    shape.points = corners.map { point($0.x, $0.y) }
                    shape.stroke.width = 0
                    shape.fill.type = .outline
                    result.append(.drawing(.shape(shape)))
                case "polygon":
                    var shape = KiCadSymbol.Shape(kind: .poly)
                    let vertices = node.all("vertex").map { point($0.double("x"), $0.double("y")) }
                    guard let first = vertices.first else { continue }
                    shape.points = vertices + [first]
                    shape.stroke.width = width
                    shape.fill.type = .outline
                    result.append(.drawing(.shape(shape)))
                case "text":
                    let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let position = point(node.double("x"), node.double("y"))
                    let angle = Double((node["rot"] ?? "R0").filter { $0.isNumber || $0 == "." }) ?? 0
                    if text.uppercased() == ">NAME" || text.uppercased() == ">PART" {
                        result.append(.field("Reference", position, angle))
                    } else if text.uppercased() == ">VALUE" {
                        result.append(.field("Value", position, angle))
                    } else if !text.isEmpty && !text.hasPrefix(">") {
                        var t = KiCadSymbol.Text()
                        t.text = text
                        t.position = position
                        t.angle = angle
                        let size = Int((max(node.double("size"), 0.5) * 10000).rounded())
                        t.effects.height = size
                        t.effects.width = size
                        t.effects.horizontal = .left
                        t.effects.vertical = .bottom
                        result.append(.drawing(.text(t)))
                    }
                default:
                    break
                }
            }
            return result
        }

        // MARK: Supplies

        /// Nets an output drives: a regulator's, an amplifier's
        var drivenNets: Set<String> {
            var driven = Set<String>()
            for b in built where [.regulator, .opAmp, .comparator].contains(b.part.kind) {
                if let out = b.part.connections["out"] { driven.insert(out) }
            }
            return driven
        }

        /// Grounds of other names (AGND, a virtual ground VGND that nothing drives) tied to ground for the simulation
        /// by 0 V sources off the board, so that the board keeps them the nets Eagle's has
        mutating func tieGrounds() {
            let driven = drivenNets
            let nets = Set(built.flatMap { $0.part.connections.values })
            let grounds = nets.filter { net in
                !Topology.isGroundName(net) && (Self.isGroundNet(net) || normalized(net).contains("GND")) && !driven.contains(net)
            }
            for net in grounds.sorted() {
                let source = NetlistPart(kind: .dcVoltage, params: ["voltage": 0], connections: ["plus": net, "minus": "GND"], id: UUID())
                built.append(Built(part: source, places: [:], offBoard: true))
            }
            if !grounds.isEmpty {
                notes.append("\(grounds.sorted().joined(separator: ", ")) tied to ground by 0 V sources for the simulation (off the board, which keeps them their own nets).")
            }
        }

        mutating func addSupplies() {
            // a net a regulator or an amplifier puts out (a -5 V reference buffered by an op-amp) is driven already
            let driven = drivenNets
            var added: [String] = []
            var unknown: [String] = []
            let used = Set(built.flatMap { $0.part.connections.values })
            for net in reader.supplyNets.sorted() where !Topology.isGroundName(net) && !Self.isGroundNet(net) && !driven.contains(net) && used.contains(net) {
                guard let volts = Self.supplyVoltage(net) else {
                    unknown.append(net)
                    continue
                }
                // the supply stands for what the board's power connector brings: off the board
                let source = volts >= 0
                    ? NetlistPart(kind: .dcVoltage, params: ["voltage": volts], connections: ["plus": net, "minus": "GND"], id: UUID())
                    : NetlistPart(kind: .dcVoltage, params: ["voltage": -volts], connections: ["plus": "GND", "minus": net], id: UUID())
                built.append(Built(part: source, places: [:], offBoard: true))
                added.append(net)
            }
            if !added.isEmpty {
                notes.append("Supplies \(added.joined(separator: ", ")) are driven by DC sources (off the board), added from Eagle's power flags.")
            }
            if !unknown.isEmpty {
                notes.append("\(unknown.joined(separator: ", ")): power flags without a voltage in their name, left undriven; add a DC source for each.")
            }
        }

        mutating func summarize() {
            func list(_ names: [String]) -> String {
                let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return sorted.prefix(12).joined(separator: ", ") + (sorted.count > 12 ? " and \(sorted.count - 12) more" : "")
            }
            if !unsimulated.isEmpty {
                notes.append("Without a simulation model, kept with their Eagle symbols (their pins open): \(list(unsimulated)).")
            }
            if !unmodelled.isEmpty {
                notes.append("No maker's model found, so a generic one is used: \(list(unmodelled)).")
            }
            if !unread.isEmpty {
                notes.append("Values not understood, so the default is used: \(list(unread)).")
            }
            if !beads.isEmpty {
                notes.append("Ferrite beads simulated as 0.1 Ω: \(list(beads)).")
            }
        }

        // MARK: Placement

        /// The circuit drawn with each part where Eagle has it, turned the way its pins point
        func layout() throws -> Circuit {
            // sheets side by side
            var offsets: [Int: Double] = [:]
            let sheets = Dictionary(grouping: reader.instances, by: \.sheet)
            var right = 0.0
            for sheet in sheets.keys.sorted() {
                let xs = sheets[sheet]!.map { $0.x / 2.54 }
                offsets[sheet] = right - (xs.min() ?? 0)
                right += (xs.max() ?? 0) - (xs.min() ?? 0) + 30
            }
            var placements: [SchematicLayout.Placement?] = []
            for b in built {
                let dx = offsets[b.sheet] ?? 0
                var places = b.places
                for (k, v) in places { places[k] = (v.x + dx, v.y) }
                placements.append(Self.fit(b.part, places))
            }
            var circuit = try SchematicLayout.layout(built.map(\.part), placements: placements)
            // the board: each Eagle part on its package, its units together, as Eagle's board has it
            var design = PCBDesign()
            let unitCounts = Dictionary(built.map { ($0.reference, 1) }, uniquingKeysWith: +)
            for b in built {
                guard let id = b.part.id?.uuidString else { continue }
                if b.offBoard { design.offBoard.insert(id) }
                guard let pads = b.pads else { continue }
                design.pads[id] = pads
                if let footprint = b.footprint { design.footprints[id] = footprint }
                // Eagle's value on its board ("TL072CP", "10K", "TL072_SMD", or none), as the part's there while its
                // resistance, capacitance or inductance is the one it came with (one JSpice took for an unread value too)
                if b.part.kind != .part, let element = circuit.elements.first(where: { $0.id == b.part.id }) {
                    let quantity = PCBNetlistBuilder.valueQuantities[element.kind].flatMap { element.params[$0] }
                    design.values[id] = PCBDesign.ForeignValue(text: b.value, quantity: quantity)
                }
                if (unitCounts[b.reference] ?? 1) > 1 { design.units[id] = PCBDesign.Unit(package: b.reference, unit: b.unit) }
            }
            circuit.pcb = design
            return circuit
        }

        /// The turn and place of `part` whose terminals come nearest the pins' places in Eagle's drawing
        static func fit(_ part: NetlistPart, _ places: [String: (x: Double, y: Double)]) -> SchematicLayout.Placement? {
            guard !places.isEmpty else { return nil }
            let offset = part.kind.defaultOffset
            var best: (error: Double, placement: SchematicLayout.Placement)?
            let directions = [GridPoint(1, 0), GridPoint(0, 1), GridPoint(-1, 0), GridPoint(0, -1)]
            for turn in 0..<4 {
                // the default offset turned a quarter at a time (clockwise on screen)
                var b = offset
                for _ in 0..<turn { b = GridPoint(-b.y, b.x) }
                if b == .zero { b = directions[turn] }
                for flipped in [false, true] {
                    var element = Element(kind: part.kind, a: .zero, b: b, params: part.params, flipped: flipped)
                    element.part = part.part
                    let posts = element.posts
                    let names = element.terminalNames
                    var pairs: [(GridPoint, (x: Double, y: Double))] = []
                    for (k, name) in names.enumerated() where k < posts.count {
                        if let place = places[name] { pairs.append((posts[k], place)) }
                    }
                    guard !pairs.isEmpty else { continue }
                    let n = Double(pairs.count)
                    let px = pairs.map { Double($0.0.x) }.reduce(0, +) / n, py = pairs.map { Double($0.0.y) }.reduce(0, +) / n
                    let ex = pairs.map { $0.1.x }.reduce(0, +) / n, ey = pairs.map { $0.1.y }.reduce(0, +) / n
                    var error = 0.0
                    for (post, place) in pairs {
                        let u = (Double(post.x) - px, Double(post.y) - py), v = (place.x - ex, place.y - ey)
                        error += (u.0 - v.0) * (u.0 - v.0) + (u.1 - v.1) * (u.1 - v.1)
                    }
                    // the unflipped turn wins a tie (a two-terminal part is the same either way)
                    if flipped { error += 1e-6 }
                    let shift = GridPoint(Int((ex - px).rounded()), Int((ey - py).rounded()))
                    let placement = SchematicLayout.Placement(a: shift, b: b + shift, flipped: flipped)
                    if best == nil || error < best!.error { best = (error, placement) }
                }
            }
            return best?.placement
        }
    }
}

// MARK: - XML

/// A small DOM over Foundation's XMLParser: Eagle's files are a few megabytes at most
enum XMLTree {
    final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Node] = []
        var text = ""

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        subscript(_ key: String) -> String? { attributes[key] }

        func double(_ key: String) -> Double { attributes[key].flatMap(Double.init) ?? 0 }

        func first(_ name: String) -> Node? { children.first { $0.name == name } }

        func all(_ name: String) -> [Node] { children.filter { $0.name == name } }

        func descendants(_ name: String) -> [Node] {
            children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) }
        }
    }

    final class Builder: NSObject, XMLParserDelegate {
        var stack: [Node] = []
        var root: Node?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let node = Node(name: elementName, attributes: attributes)
            stack.last?.children.append(node)
            if stack.isEmpty { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }
    }

    static func parse(_ data: Data) throws -> Node {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        let builder = Builder()
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw EagleSchematic.ImportError.unreadable(parser.parserError.map { "\($0.localizedDescription)" } ?? "not well-formed XML")
        }
        return root
    }
}
