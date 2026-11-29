// SPDX-License-Identifier: GPL-3.0-or-later
//
// A symbol of a KiCad symbol library, held as KiCad's LIB_SYMBOL holds it and read as KiCad's parser reads it.
// Follows KiCad 10.0.8:
//   eeschema/sch_io/kicad_sexpr/sch_io_kicad_sexpr_parser.cpp (ParseLib, parseLibSymbol, parseProperty, parseSymbolArc,
//     parseSymbolBezier, parseSymbolCircle, parseSymbolPin, parseSymbolPolyLine, parseSymbolRectangle,
//     parseSymbolText, parseSymbolTextBox, parseEDA_TEXT, parseFill, parsePinNames, parsePinNumbers, parseBodyStyles)
//   eeschema/lib_symbol.cpp (LIB_SYMBOL::Flatten, GetUnitDrawItems, PruneBodyStyleDrawItems), eeschema/sch_pin.cpp,
//   common/eda_shape.cpp (SetArcGeometry, GetArcMid, CalcArcAngles, GetRadius), common/stroke_params.cpp (ParseStroke),
//   libs/kimath/src/trigo.cpp (CalcArcCenter, RotatePoint), common/string_utils.cpp (ExpandStackedPinNotation)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

/// A point of a symbol in KiCad's schematic internal units (1/10000 mm), y downwards as KiCad holds symbols in memory
/// (a library file's y runs upwards; the reader turns it over, as KiCad's does)
public struct KiCadSymbolPoint: Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(_ x: Int, _ y: Int) { self.x = x; self.y = y }

    public static let zero = KiCadSymbolPoint(0, 0)
}

/// A colour of a symbol's stroke, fill or text: red, green and blue of 255, and alpha
public struct KiCadSymbolColor: Hashable, Sendable {
    public var red: Int
    public var green: Int
    public var blue: Int
    public var alpha: Double

    public init(red: Int, green: Int, blue: Int, alpha: Double) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }
}

/// A library symbol: KiCad's LIB_SYMBOL
public struct KiCadSymbol: Hashable, Sendable {
    /// KiCad's schematic internal units in a millimetre
    public static let unitsPerMM = 10000
    /// A mil in internal units
    public static func mils(_ mils: Int) -> Int { mils * 254 }
    /// KiCad's default pin name offset (DEFAULT_PIN_NAME_OFFSET, 20 mil)
    public static let defaultPinNameOffset = mils(20)
    /// The fields every symbol has, in KiCad's order (MANDATORY_FIELDS)
    public static let mandatoryFields = ["Reference", "Value", "Footprint", "Datasheet", "Description"]

    public enum Power: String, Hashable, Sendable { case global, local }

    public enum Justify: Int, Hashable, Sendable { case left = -1, center = 0, right = 1 }
    public enum VerticalJustify: Int, Hashable, Sendable { case top = -1, center = 0, bottom = 1 }

    /// A text's font and placement: KiCad's EDA_TEXT attributes as a file holds them
    public struct Effects: Hashable, Sendable {
        public var face: String?
        public var height = KiCadSymbol.mils(50)
        public var width = KiCadSymbol.mils(50)
        public var lineSpacing = 1.0
        /// 0: KiCad chooses the thickness
        public var thickness = 0
        public var bold = false
        public var italic = false
        public var color: KiCadSymbolColor?
        public var horizontal = Justify.center
        public var vertical = VerticalJustify.center
        public var hyperlink: String?

        public init() {}
    }

    /// A property of the symbol: KiCad's SCH_FIELD
    public struct Field: Hashable, Sendable {
        public var name: String
        public var text: String
        public var position = KiCadSymbolPoint.zero
        /// Degrees
        public var angle = 0.0
        public var isPrivate = false
        public var visible = true
        public var showName = false
        public var canAutoplace = true
        public var effects = Effects()

        public init(name: String, text: String, visible: Bool = true) {
            self.name = name; self.text = text; self.visible = visible
        }

        /// One of the fields every symbol has
        public var isMandatory: Bool { KiCadSymbol.mandatoryFields.contains(name) }
    }

    public enum LineStyle: Int, Hashable, Sendable {
        case `default` = -1, solid, dash, dot, dashDot, dashDotDot

        public var token: String {
            switch self {
            case .default: return "default"
            case .solid: return "solid"
            case .dash: return "dash"
            case .dot: return "dot"
            case .dashDot: return "dash_dot"
            case .dashDotDot: return "dash_dot_dot"
            }
        }
    }

    public struct Stroke: Hashable, Sendable {
        /// 0: the default line width
        public var width = KiCadSymbol.mils(6)
        public var style = LineStyle.default
        public var color: KiCadSymbolColor?

        public init() {}
    }

    public enum FillType: Int, Hashable, Sendable {
        case none = 1, outline, background, color, hatch, reverseHatch, crossHatch

        public var token: String {
            switch self {
            case .none: return "none"
            case .outline: return "outline"
            case .background: return "background"
            case .color: return "color"
            case .hatch: return "hatch"
            case .reverseHatch: return "reverse_hatch"
            case .crossHatch: return "cross_hatch"
            }
        }
    }

    public struct Fill: Hashable, Sendable {
        public var type = FillType.none
        public var color: KiCadSymbolColor?

        public init() {}
    }

    /// KiCad's SHAPE_T, in its order
    public enum ShapeKind: Int, Hashable, Sendable { case rectangle = 1, arc, circle, poly, bezier }

    /// A graphic of the symbol's body: KiCad's SCH_SHAPE
    public struct Shape: Hashable, Sendable {
        public var kind: ShapeKind
        /// A rectangle's corners, an arc's ends (as KiCad winds it), a circle's centre and a point on it, a Bezier's ends
        public var start = KiCadSymbolPoint.zero
        public var end = KiCadSymbolPoint.zero
        /// An arc's centre, worked out from its three points as KiCad works it out
        public var center = KiCadSymbolPoint.zero
        /// The arc's three points as its file gave them (KiCad keeps them, and writes the middle one back unless the
        /// arc has changed since)
        public var arcSource: ArcSource?
        public var control1 = KiCadSymbolPoint.zero
        public var control2 = KiCadSymbolPoint.zero
        /// A polyline's points
        public var points: [KiCadSymbolPoint] = []
        /// A rectangle's rounded corners
        public var cornerRadius = 0
        public var stroke = Stroke()
        public var fill = Fill()

        public struct ArcSource: Hashable, Sendable {
            public var start: KiCadSymbolPoint
            public var mid: KiCadSymbolPoint
            public var end: KiCadSymbolPoint
            public var center: KiCadSymbolPoint
        }

        public init(kind: ShapeKind) { self.kind = kind }
    }

    /// KiCad's ELECTRICAL_PINTYPE, in its order
    public enum PinType: Int, Hashable, Sendable, CaseIterable {
        case input, output, bidirectional, triState, passive, free, unspecified, powerIn, powerOut, openCollector
        case openEmitter, noConnect

        /// The type as symbol libraries and netlists write it
        public var token: String {
            switch self {
            case .input: return "input"
            case .output: return "output"
            case .bidirectional: return "bidirectional"
            case .triState: return "tri_state"
            case .passive: return "passive"
            case .free: return "free"
            case .unspecified: return "unspecified"
            case .powerIn: return "power_in"
            case .powerOut: return "power_out"
            case .openCollector: return "open_collector"
            case .openEmitter: return "open_emitter"
            case .noConnect: return "no_connect"
            }
        }

        /// The type as KiCad's dialogs name it
        public var title: String {
            switch self {
            case .input: return "Input"
            case .output: return "Output"
            case .bidirectional: return "Bidirectional"
            case .triState: return "Tri-state"
            case .passive: return "Passive"
            case .free: return "Free"
            case .unspecified: return "Unspecified"
            case .powerIn: return "Power input"
            case .powerOut: return "Power output"
            case .openCollector: return "Open collector"
            case .openEmitter: return "Open emitter"
            case .noConnect: return "Unconnected"
            }
        }

        public init?(token: String) {
            if token == "unconnected" { self = .noConnect; return }
            guard let type = PinType.allCases.first(where: { $0.token == token }) else { return nil }
            self = type
        }
    }

    /// KiCad's GRAPHIC_PINSHAPE, in its order
    public enum PinShape: Int, Hashable, Sendable, CaseIterable {
        case line, inverted, clock, invertedClock, inputLow, clockLow, outputLow, fallingEdgeClock, nonLogic

        public var token: String {
            switch self {
            case .line: return "line"
            case .inverted: return "inverted"
            case .clock: return "clock"
            case .invertedClock: return "inverted_clock"
            case .inputLow: return "input_low"
            case .clockLow: return "clock_low"
            case .outputLow: return "output_low"
            case .fallingEdgeClock: return "edge_clock_high"
            case .nonLogic: return "non_logic"
            }
        }

        public init?(token: String) {
            guard let shape = PinShape.allCases.first(where: { $0.token == token }) else { return nil }
            self = shape
        }
    }

    /// Which way a pin runs from its end (where wires join) to the body: KiCad's PIN_ORIENTATION, in its order
    public enum PinOrientation: Int, Hashable, Sendable {
        case right, left, up, down

        /// The angle a library file gives
        public var degrees: Int {
            switch self {
            case .right: return 0
            case .up: return 90
            case .left: return 180
            case .down: return 270
            }
        }

        /// One internal unit along the pin, from its end towards the body (y downwards)
        public var direction: KiCadSymbolPoint {
            switch self {
            case .right: return KiCadSymbolPoint(1, 0)
            case .left: return KiCadSymbolPoint(-1, 0)
            case .up: return KiCadSymbolPoint(0, -1)
            case .down: return KiCadSymbolPoint(0, 1)
            }
        }
    }

    public struct PinAlternate: Hashable, Sendable {
        public var name: String
        public var type: PinType
        public var shape: PinShape

        public init(name: String, type: PinType, shape: PinShape) { (self.name, self.type, self.shape) = (name, type, shape) }
    }

    /// A pin: KiCad's SCH_PIN in a library symbol
    public struct Pin: Hashable, Sendable {
        public var type = PinType.unspecified
        public var shape = PinShape.line
        /// The pin's end, where wires join it
        public var position = KiCadSymbolPoint.zero
        public var orientation = PinOrientation.right
        public var length = KiCadSymbol.mils(100)
        public var visible = true
        public var name = ""
        public var number = ""
        public var nameSize = KiCadSymbol.mils(50)
        public var numberSize = KiCadSymbol.mils(50)
        /// The other functions the pin can be given, by name in KiCad's order
        public var alternates: [PinAlternate] = []

        public init() {}

        /// The name as drawn: none for KiCad's "~" (SCH_PIN::GetShownName)
        public var shownName: String { name == "~" ? "" : name }
        /// The number as drawn (SCH_PIN::GetShownNumber)
        public var shownNumber: String { number == "~" ? "" : number }

        /// Where the pin meets the body
        public var root: KiCadSymbolPoint {
            let d = orientation.direction
            return KiCadSymbolPoint(position.x + d.x * length, position.y + d.y * length)
        }

        /// The pads the pin stands for: its number, or each number of KiCad's stacked notation ([1,2,5-7])
        public var padNumbers: [String] { KiCadSymbol.expandStackedPinNotation(shownNumber).numbers }
    }

    /// A text of the symbol's body: KiCad's SCH_TEXT
    public struct Text: Hashable, Sendable {
        public var text = ""
        public var position = KiCadSymbolPoint.zero
        /// Degrees (a file gives tenths of a degree)
        public var angle = 0.0
        public var effects = Effects()

        public init() {}
    }

    /// A text in a box: KiCad's SCH_TEXTBOX
    public struct TextBox: Hashable, Sendable {
        public var text = ""
        public var start = KiCadSymbolPoint.zero
        public var end = KiCadSymbolPoint.zero
        public var angle = 0.0
        public var marginLeft = 0
        public var marginTop = 0
        public var marginRight = 0
        public var marginBottom = 0
        public var stroke = Stroke()
        public var fill = Fill()
        public var effects = Effects()

        public init() {}
    }

    public enum Drawing: Hashable, Sendable {
        case shape(Shape)
        case text(Text)
        case textBox(TextBox)
        case pin(Pin)
    }

    /// One thing drawn, in the unit (0: every unit) and body style (0: every style) it belongs to
    public struct Item: Hashable, Sendable {
        public var unit: Int
        public var bodyStyle: Int
        public var isPrivate = false
        public var drawing: Drawing

        public init(unit: Int, bodyStyle: Int, drawing: Drawing) {
            self.unit = unit; self.bodyStyle = bodyStyle; self.drawing = drawing
        }

        public var pin: Pin? { if case .pin(let pin) = drawing { return pin } else { return nil } }
    }

    public var name: String
    /// The symbol this one is derived from, in the same library (nil once flattened)
    public var extends: String?
    public var power: Power?
    /// KiCad's De Morgan pair of body styles
    public var deMorgan = false
    /// The body styles' names, where the symbol names them
    public var bodyStyleNames: [String] = []
    public var showPinNumbers = true
    public var showPinNames = true
    public var pinNameOffset = KiCadSymbol.defaultPinNameOffset
    public var excludedFromSim = false
    public var excludedFromBOM = false
    public var excludedFromBoard = false
    public var excludedFromPositionFiles = false
    public var duplicatePinNumbersAreJumpers = false
    /// Pins joined inside the part, by number, each group in order
    public var jumperPinGroups: [[String]] = []
    /// The fields, the mandatory ones first, then the others in their file's order
    public var fields: [Field]
    public var keywords = ""
    public var footprintFilters: [String] = []
    /// Units that are not interchangeable (KiCad's ki_locked)
    public var unitsLocked = false
    public var unitCount = 1
    public var unitNames: [Int: String] = [:]
    public var items: [Item] = []
    public var embeddedFonts = false

    public init(name: String) {
        self.name = name
        fields = [Field(name: "Reference", text: "U"), Field(name: "Value", text: name),
                  Field(name: "Footprint", text: "", visible: false), Field(name: "Datasheet", text: "", visible: false),
                  Field(name: "Description", text: "", visible: false)]
    }

    // MARK: - What a symbol says

    public func field(_ name: String) -> Field? { fields.first { $0.name == name } }

    public subscript(field name: String) -> String {
        get { field(name)?.text ?? "" }
        set {
            if let k = fields.firstIndex(where: { $0.name == name }) {
                fields[k].text = newValue
            } else {
                fields.append(Field(name: name, text: newValue, visible: false))
            }
        }
    }

    /// The reference's prefix: "U", "J", "#PWR"
    public var referencePrefix: String { self[field: "Reference"] }
    public var value: String { self[field: "Value"] }
    public var footprint: String { self[field: "Footprint"] }
    public var datasheet: String { self[field: "Datasheet"] }
    public var summary: String { self[field: "Description"] }

    public var isPower: Bool { power != nil }
    public var isDerived: Bool { extends != nil }

    /// LIB_SYMBOL::GetBodyStyleCount
    public var bodyStyleCount: Int { deMorgan ? 2 : max(1, bodyStyleNames.count) }

    /// A unit's name as KiCad shows it: its own, or A, B, … Z, AA (LIB_SYMBOL::GetUnitDisplayName, LetterSubReference)
    public func unitName(_ unit: Int) -> String {
        if let name = unitNames[unit] { return name }
        return KiCadSymbol.unitLetters(unit)
    }

    /// A, B, … Z, AA, AB… for units 1, 2, … (LIB_SYMBOL::LetterSubReference)
    public static func unitLetters(_ unit: Int) -> String {
        var suffix = ""
        var u = unit
        repeat {
            u -= 1
            suffix = String(UnicodeScalar(UInt8(65 + (u % 26 + 26) % 26))) + suffix
            u /= 26
        } while u > 0
        return suffix
    }

    /// What is drawn for a unit in a body style: its own items and those every unit or style shares
    public func items(unit: Int, bodyStyle: Int = 1) -> [Item] {
        items.filter { ($0.unit == 0 || $0.unit == unit) && ($0.bodyStyle == 0 || $0.bodyStyle == bodyStyle) }
    }

    /// A unit's pins (LIB_SYMBOL::GetGraphicalPins)
    public func pins(unit: Int, bodyStyle: Int = 1) -> [Pin] { items(unit: unit, bodyStyle: bodyStyle).compactMap(\.pin) }

    /// Every pin of the first body style, each with its unit (0: on every unit)
    public var allPins: [(unit: Int, pin: Pin)] {
        items.compactMap { item in
            guard item.bodyStyle <= 1, let pin = item.pin else { return nil }
            return (item.unit, pin)
        }
    }

    // MARK: - Stacked pins

    /// A pin number's pads: KiCad's ExpandStackedPinNotation ("[1,2,5-7]" is 1, 2, 5, 6 and 7; "[A1-A3]" A1, A2, A3)
    public static func expandStackedPinNotation(_ number: String) -> (numbers: [String], valid: Bool) {
        let hasOpen = number.contains("["), hasClose = number.contains("]")
        let bracketed = number.hasPrefix("[") && number.hasSuffix("]") && number.count >= 2
        if (hasOpen || hasClose) && !bracketed { return ([number], false) }
        guard bracketed else { return ([number], true) }
        let inner = number.dropFirst().dropLast()
        var expanded: [String] = []
        for piece in inner.split(separator: ",", omittingEmptySubsequences: false) {
            let part = piece.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            if let dash = part.firstIndex(of: "-") {
                let first = part[..<dash].trimmingCharacters(in: .whitespaces)
                let last = part[part.index(after: dash)...].trimmingCharacters(in: .whitespaces)
                let (prefixA, a) = alphaNumericPin(first), (prefixB, b) = alphaNumericPin(last)
                guard prefixA == prefixB, a != -1, b != -1, a <= b else { return ([number], false) }
                for k in a...b { expanded.append(prefixA + String(k)) }
            } else {
                expanded.append(part)
            }
        }
        return expanded.isEmpty ? ([number], false) : (expanded, true)
    }

    /// ParseAlphaNumericPin: a pin number's letters and the number after them (-1 if there is none)
    static func alphaNumericPin(_ text: String) -> (prefix: String, number: Int) {
        let scalars = Array(text.unicodeScalars)
        var split = scalars.count
        while split > 0, scalars[split - 1].value >= 48, scalars[split - 1].value <= 57 { split -= 1 }
        guard split < scalars.count else { return (text, -1) }
        var prefix = String.UnicodeScalarView()
        prefix.append(contentsOf: scalars[..<split])
        var digits = String.UnicodeScalarView()
        digits.append(contentsOf: scalars[split...])
        return (String(prefix), Int(String(digits)) ?? -1)
    }
}

// MARK: - Reading

extension KiCadSymbol {
    public struct ReadError: Error, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// The newest symbol library format read and written (SEXPR_SYMBOL_LIB_FILE_VERSION)
    public static let fileVersion = 20251024

    /// A library's symbols as KiCad's parser reads them (ParseLib), by name; a symbol read twice is its last reading
    public static func readLibrary(_ text: String) throws -> (version: Int, symbols: [KiCadSymbol]) {
        let root = try SExpr.parse(text)
        guard root.head == "kicad_symbol_lib" else { throw ReadError("not a symbol library") }
        let version = root["version"]?.text(at: 0).flatMap(Int.init) ?? fileVersion
        if version > fileVersion { throw ReadError("the library is of a newer KiCad (\(version))") }
        var symbols: [KiCadSymbol] = []
        var places: [String: Int] = [:]
        for node in root.all("symbol") {
            let symbol = try KiCadSymbol(node, version: version)
            if let k = places[symbol.name] {
                symbols[k] = symbol
            } else {
                places[symbol.name] = symbols.count
                symbols.append(symbol)
            }
        }
        return (version, symbols)
    }

    /// A symbol from its (symbol …) list, as parseLibSymbol reads it
    public init(_ node: SExpr, version: Int = KiCadSymbol.fileVersion) throws {
        guard node.head == "symbol", let rawName = node.text(at: 0) else { throw ReadError("not a symbol") }
        var name = rawName.replacingOccurrences(of: "{slash}", with: "/")
        // LIB_ID::Parse: a library's nickname before a colon is not part of the symbol's name
        if let colon = name.firstIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        self.init(name: name)
        fields[0].text = ""
        fields[1].text = ""
        var declaredStyles = false
        for child in node.arguments.dropFirst() where child.isList {
            switch child.head ?? "" {
            case "power":
                power = child.text(at: 0) == "local" ? .local : .global
            case "body_styles":
                declaredStyles = true
                for token in child.arguments {
                    if token.kind == .symbol && token.text == "demorgan" { deMorgan = true } else { bodyStyleNames.append(token.text) }
                }
            case "pin_names":
                for token in child.arguments {
                    if !token.isList { if token.text == "hide" { showPinNames = false }; continue }
                    if token.head == "offset" { pinNameOffset = KiCadSymbol.units(token.text(at: 0)) }
                    if token.head == "hide" { showPinNames = token.text(at: 0) != "yes" }
                }
            case "pin_numbers":
                for token in child.arguments {
                    if !token.isList { if token.text == "hide" { showPinNumbers = false }; continue }
                    if token.head == "hide" { showPinNumbers = token.text(at: 0) != "yes" }
                }
            case "exclude_from_sim": excludedFromSim = child.text(at: 0) == "yes"
            case "in_bom": excludedFromBOM = child.text(at: 0) != "yes"
            case "on_board": excludedFromBoard = child.text(at: 0) != "yes"
            case "in_pos_files": excludedFromPositionFiles = child.text(at: 0) != "yes"
            case "duplicate_pin_numbers_are_jumpers": duplicatePinNumbersAreJumpers = child.text(at: 0) == "yes"
            case "jumper_pin_groups":
                for group in child.arguments where group.isList {
                    // a std::set of names
                    jumperPinGroups.append(Set(group.items.map(\.text)).sorted { KiCadSymbol.codeUnitsPrecede($0, $1) })
                }
            case "property":
                try readProperty(child, version: version)
            case "extends":
                extends = child.text(at: 0)?.replacingOccurrences(of: "{slash}", with: "/")
            case "symbol":
                guard let unitName = child.text(at: 0)?.replacingOccurrences(of: "{slash}", with: "/"), unitName.hasPrefix(name) else {
                    throw ReadError("\(name): invalid symbol unit name prefix")
                }
                let suffix = unitName.dropFirst(name.count + 1).split(separator: "_")
                guard suffix.count == 2, let unit = Int(suffix[0]), let style = Int(suffix[1]) else {
                    throw ReadError("\(name): invalid symbol unit name suffix \(unitName)")
                }
                if unit > unitCount { unitCount = unit }
                for inner in child.arguments.dropFirst() where inner.isList {
                    if inner.head == "unit_name" {
                        if let text = inner.text(at: 0) { unitNames[unit] = text }
                    } else if let drawing = try KiCadSymbol.readDrawing(inner, version: version, symbol: &self) {
                        var item = Item(unit: unit, bodyStyle: style, drawing: drawing)
                        item.isPrivate = inner.items.count > 1 && inner.items[1].kind == .symbol && inner.items[1].text == "private"
                        items.append(item)
                    }
                }
            case "arc", "bezier", "circle", "pin", "polyline", "rectangle", "text", "text_box":
                if let drawing = try KiCadSymbol.readDrawing(child, version: version, symbol: &self) {
                    var item = Item(unit: 1, bodyStyle: 1, drawing: drawing)
                    item.isPrivate = child.items.count > 1 && child.items[1].kind == .symbol && child.items[1].text == "private"
                    items.append(item)
                }
            case "embedded_fonts": embeddedFonts = child.text(at: 0) == "yes"
            case "embedded_files": break
            default:
                throw ReadError("\(name): unexpected \(child.head ?? "")")
            }
        }
        // before the body styles were declared, a symbol with anything in a second style had De Morgan's pair
        if version < 20250827 && !declaredStyles && bodyStyleCount < 2 {
            deMorgan = items.contains { $0.bodyStyle > 1 }
        }
        // the declaration wins over the drawings (PruneBodyStyleDrawItems)
        let styles = bodyStyleCount
        items.removeAll { $0.bodyStyle > styles }
        sortItems()
    }

    /// parseProperty: a mandatory field replaces the symbol's own, KiCad's ki_ properties are the symbol's keywords,
    /// footprint filters and lock, any other is a field of the user's (renamed name_1… if its name is taken)
    mutating func readProperty(_ node: SExpr, version: Int) throws {
        var index = 1
        var isPrivate = false
        if node.items.count > 1, node.items[1].kind == .symbol, node.items[1].text == "private" {
            isPrivate = true
            index = 2
        }
        guard node.items.count > index + 1, !node.items[index].isList, !node.items[index + 1].isList else {
            throw ReadError("\(name): invalid property")
        }
        var fieldName = node.items[index].text
        if fieldName.isEmpty { throw ReadError("\(name): empty property name") }
        let mandatory = KiCadSymbol.mandatoryFields.first { $0.caseInsensitiveCompare(fieldName) == .orderedSame }
        if let mandatory { fieldName = mandatory }
        var value = node.items[index + 1].text
        if version < 20250318 && value == "~" { value = "" }
        var field = Field(name: fieldName, text: value)
        field.isPrivate = isPrivate
        for child in node.items.dropFirst(index + 2) where child.isList {
            switch child.head ?? "" {
            case "at":
                field.position = KiCadSymbol.point(child)
                field.angle = child.number(at: 2) ?? 0
            case "hide": field.visible = child.text(at: 0) != "yes"
            case "effects": KiCadSymbol.readEffects(child, into: &field.effects, visible: &field.visible)
            case "show_name": field.showName = KiCadSymbol.maybeAbsentBool(child)
            case "do_not_autoplace": field.canAutoplace = !KiCadSymbol.maybeAbsentBool(child)
            default: break
            }
        }
        if mandatory != nil, let k = fields.firstIndex(where: { $0.name == fieldName }) {
            fields[k] = field
        } else if fieldName == "ki_keywords" {
            keywords = value
        } else if fieldName == "ki_description" {
            self[field: "Description"] = value
        } else if fieldName == "ki_fp_filters" {
            footprintFilters = value.split(whereSeparator: { " \t\r\n".contains($0) }).map { KiCadSymbol.unescape(String($0)) }
        } else if fieldName == "ki_locked" {
            unitsLocked = true
        } else {
            if fields.contains(where: { $0.name == fieldName }) {
                guard let free = (1..<10).lazy.map({ "\(fieldName)_\($0)" }).first(where: { n in !self.fields.contains { $0.name == n } }) else { return }
                field.name = free
            }
            fields.append(field)
        }
    }

    /// "hide", "(hide)", "(hide yes)": parseMaybeAbsentBool with true for absent
    static func maybeAbsentBool(_ node: SExpr) -> Bool { node.text(at: 0).map { $0 == "yes" } ?? true }

    /// A length of a file, in internal units (parseInternalUnits)
    static func units(_ text: String?) -> Int {
        let value = (text.flatMap(Double.init) ?? 0) * Double(unitsPerMM)
        let limit = Double(Int32.max) * 0.7071
        return Int(min(max(value, -limit), limit).rounded())
    }

    /// A point of a file (its y upwards) in internal units, y downwards (parseXY with the y inverted)
    static func point(_ node: SExpr, at index: Int = 0) -> KiCadSymbolPoint {
        KiCadSymbolPoint(units(node.text(at: index)), -units(node.text(at: index + 1)))
    }

    static func color(_ node: SExpr) -> KiCadSymbolColor {
        KiCadSymbolColor(red: Int(node.text(at: 0) ?? "") ?? 0, green: Int(node.text(at: 1) ?? "") ?? 0,
                         blue: Int(node.text(at: 2) ?? "") ?? 0, alpha: min(max(node.number(at: 3) ?? 0, 0), 1))
    }

    /// parseEDA_TEXT: the file's default is centred both ways
    static func readEffects(_ node: SExpr, into effects: inout Effects, visible: inout Bool) {
        effects.horizontal = .center
        effects.vertical = .center
        for child in node.arguments {
            if !child.isList {
                if child.text == "hide" { visible = false }
                continue
            }
            switch child.head ?? "" {
            case "font":
                for item in child.arguments {
                    if !item.isList {
                        if item.text == "bold" { effects.bold = true }
                        if item.text == "italic" { effects.italic = true }
                        continue
                    }
                    switch item.head ?? "" {
                    case "face": effects.face = item.text(at: 0)
                    case "size":
                        effects.height = units(item.text(at: 0))
                        effects.width = units(item.text(at: 1))
                    case "thickness": effects.thickness = units(item.text(at: 0))
                    case "bold": effects.bold = maybeAbsentBool(item)
                    case "italic": effects.italic = maybeAbsentBool(item)
                    case "color": effects.color = color(item)
                    case "line_spacing": effects.lineSpacing = item.number(at: 0) ?? 1
                    default: break
                    }
                }
            case "justify":
                for item in child.arguments {
                    switch item.text {
                    case "left": effects.horizontal = .left
                    case "right": effects.horizontal = .right
                    case "top": effects.vertical = .top
                    case "bottom": effects.vertical = .bottom
                    default: break
                    }
                }
            case "href": effects.hyperlink = child.text(at: 0)
            case "hide": visible = !maybeAbsentBool(child)
            default: break
            }
        }
    }

    static func readStroke(_ node: SExpr) -> Stroke {
        var stroke = Stroke()
        for child in node.arguments where child.isList {
            switch child.head ?? "" {
            case "width": stroke.width = Int(((child.number(at: 0) ?? 0) * Double(unitsPerMM)).rounded())
            case "type":
                switch child.text(at: 0) ?? "" {
                case "dash": stroke.style = .dash
                case "dot": stroke.style = .dot
                case "dash_dot": stroke.style = .dashDot
                case "dash_dot_dot": stroke.style = .dashDotDot
                case "solid": stroke.style = .solid
                default: stroke.style = .default
                }
            case "color": stroke.color = color(child)
            default: break
            }
        }
        return stroke
    }

    static func readFill(_ node: SExpr) -> Fill {
        var fill = Fill()
        for child in node.arguments where child.isList {
            switch child.head ?? "" {
            case "type":
                switch child.text(at: 0) ?? "" {
                case "outline": fill.type = .outline
                case "background": fill.type = .background
                case "color": fill.type = .color
                case "hatch": fill.type = .hatch
                case "reverse_hatch": fill.type = .reverseHatch
                case "cross_hatch": fill.type = .crossHatch
                default: fill.type = .none
                }
            case "color": fill.color = color(child)
            default: break
            }
        }
        return fill
    }

    /// ParseSymbolDrawItem (a hidden text, which KiCad no longer has, becomes a hidden field of the symbol)
    static func readDrawing(_ node: SExpr, version: Int, symbol: inout KiCadSymbol) throws -> Drawing? {
        switch node.head ?? "" {
        case "arc":
            var shape = Shape(kind: .arc)
            var (start, mid, end) = (KiCadSymbolPoint(1, 0), KiCadSymbolPoint(1, 1), KiCadSymbolPoint(0, 1))
            var hasMid = false
            for child in node.arguments where child.isList {
                switch child.head ?? "" {
                case "start": start = point(child)
                case "mid": mid = point(child); hasMid = true
                case "end": end = point(child)
                case "stroke": shape.stroke = readStroke(child)
                case "fill": shape.fill = readFill(child)
                default: break
                }
            }
            guard hasMid else { throw ReadError("\(symbol.name): an arc without its middle point (a library older than KiCad 6's)") }
            shape.setArcGeometry(start: start, mid: mid, end: end)
            return .shape(shape)
        case "bezier":
            var shape = Shape(kind: .bezier)
            for child in node.arguments where child.isList {
                switch child.head ?? "" {
                case "pts":
                    let points = child.all("xy").map { point($0) }
                    if points.count > 0 { shape.start = points[0] }
                    if points.count > 1 { shape.control1 = points[1] }
                    if points.count > 2 { shape.control2 = points[2] }
                    if points.count > 3 { shape.end = points[3] }
                case "stroke": shape.stroke = readStroke(child)
                case "fill": shape.fill = readFill(child)
                default: break
                }
            }
            return .shape(shape)
        case "circle":
            var shape = Shape(kind: .circle)
            var center = KiCadSymbolPoint.zero
            var radius = 1
            for child in node.arguments where child.isList {
                switch child.head ?? "" {
                case "center": center = point(child)
                case "radius": radius = units(child.text(at: 0))
                case "stroke": shape.stroke = readStroke(child)
                case "fill": shape.fill = readFill(child)
                default: break
                }
            }
            shape.start = center
            shape.end = KiCadSymbolPoint(center.x + radius, center.y)
            return .shape(shape)
        case "polyline":
            var shape = Shape(kind: .poly)
            for child in node.arguments where child.isList {
                switch child.head ?? "" {
                case "pts": shape.points = child.all("xy").map { point($0) }
                case "stroke": shape.stroke = readStroke(child)
                case "fill": shape.fill = readFill(child)
                default: break
                }
            }
            return .shape(shape)
        case "rectangle":
            var shape = Shape(kind: .rectangle)
            for child in node.arguments where child.isList {
                switch child.head ?? "" {
                case "start": shape.start = point(child)
                case "end": shape.end = point(child)
                case "radius": shape.cornerRadius = Int((child.number(at: 0) ?? 0) * Double(unitsPerMM))
                case "stroke": shape.stroke = readStroke(child)
                case "fill": shape.fill = readFill(child)
                default: break
                }
            }
            return .shape(shape)
        case "pin":
            var pin = Pin()
            guard let type = node.text(at: 0).flatMap(PinType.init(token:)), let shape = node.text(at: 1).flatMap(PinShape.init(token:)) else {
                throw ReadError("\(symbol.name): a pin of an unknown type or shape")
            }
            pin.type = type
            pin.shape = shape
            var alternates: [String: PinAlternate] = [:]
            for child in node.arguments.dropFirst(2) {
                if !child.isList {
                    if child.text == "hide" { pin.visible = false }
                    continue
                }
                switch child.head ?? "" {
                case "at":
                    pin.position = point(child)
                    switch Int(child.text(at: 2) ?? "") ?? -1 {
                    case 0: pin.orientation = .right
                    case 90: pin.orientation = .up
                    case 180: pin.orientation = .left
                    case 270: pin.orientation = .down
                    default: throw ReadError("\(symbol.name): a pin at an angle other than 0, 90, 180 or 270")
                    }
                case "length": pin.length = units(child.text(at: 0))
                case "hide": pin.visible = child.text(at: 0) != "yes"
                case "name", "number":
                    var text = child.text(at: 0) ?? ""
                    if version < 20250318 && text == "~" { text = "" }
                    var effects = Effects()
                    var visible = true
                    if let node = child["effects"] { readEffects(node, into: &effects, visible: &visible) }
                    if child.head == "name" {
                        pin.name = text
                        if child["effects"] != nil { pin.nameSize = effects.height }
                    } else {
                        pin.number = text
                        if child["effects"] != nil { pin.numberSize = effects.height }
                    }
                case "alternate":
                    guard let name = child.text(at: 0), let type = child.text(at: 1).flatMap(PinType.init(token:)),
                          let shape = child.text(at: 2).flatMap(PinShape.init(token:)) else {
                        throw ReadError("\(symbol.name): an invalid alternate pin")
                    }
                    alternates[name] = PinAlternate(name: name, type: type, shape: shape)
                default: break
                }
            }
            // a std::map by name
            pin.alternates = alternates.values.sorted { codeUnitsPrecede($0.name, $1.name) }
            return .pin(pin)
        case "text":
            var text = Text()
            var index = 1
            if node.items.count > 1, node.items[1].kind == .symbol, node.items[1].text == "private" { index = 2 }
            guard node.items.count > index, !node.items[index].isList else { throw ReadError("\(symbol.name): invalid text") }
            text.text = node.items[index].text
            var visible = true
            for child in node.items.dropFirst(index + 1) where child.isList {
                switch child.head ?? "" {
                case "at":
                    text.position = point(child)
                    text.angle = (child.number(at: 2) ?? 0) / 10
                case "effects": readEffects(child, into: &text.effects, visible: &visible)
                default: break
                }
            }
            if !visible {
                var field = Field(name: "Field\(symbol.fields.count + 1)", text: text.text, visible: false)
                field.position = text.position
                field.effects = text.effects
                symbol.fields.append(field)
                return nil
            }
            return .text(text)
        case "text_box":
            var box = TextBox()
            var index = 1
            if node.items.count > 1, node.items[1].kind == .symbol, node.items[1].text == "private" { index = 2 }
            guard node.items.count > index, !node.items[index].isList else { throw ReadError("\(symbol.name): invalid text box") }
            box.text = node.items[index].text
            var (position, end, size) = (KiCadSymbolPoint.zero, KiCadSymbolPoint.zero, KiCadSymbolPoint.zero)
            var (foundEnd, foundSize, foundMargins) = (false, false, false)
            var visible = true
            for child in node.items.dropFirst(index + 1) where child.isList {
                switch child.head ?? "" {
                case "start": position = point(child)
                case "end": end = point(child); foundEnd = true
                case "at":
                    position = point(child)
                    box.angle = child.number(at: 2) ?? 0
                case "size": size = point(child); foundSize = true
                case "stroke": box.stroke = readStroke(child)
                case "fill": box.fill = readFill(child)
                case "margins":
                    box.marginLeft = units(child.text(at: 0))
                    box.marginTop = units(child.text(at: 1))
                    box.marginRight = units(child.text(at: 2))
                    box.marginBottom = units(child.text(at: 3))
                    foundMargins = true
                case "effects": readEffects(child, into: &box.effects, visible: &visible)
                default: break
                }
            }
            box.start = position
            if foundEnd {
                box.end = end
            } else if foundSize {
                box.end = KiCadSymbolPoint(position.x + size.x, position.y + size.y)
            } else {
                throw ReadError("\(symbol.name): a text box without a size")
            }
            if !foundMargins {
                // GetLegacyTextMargin: the stroke's width and a fraction of the text's height
                let margin = Int((Double(box.stroke.width) / 2 + Double(box.effects.height) * 0.75).rounded())
                (box.marginLeft, box.marginTop, box.marginRight, box.marginBottom) = (margin, margin, margin, margin)
            }
            return .textBox(box)
        default:
            throw ReadError("\(symbol.name): unexpected \(node.head ?? "")")
        }
    }

    /// UnescapeString for the escapes KiCad's writer makes in footprint filters ({space}, {slash}…)
    static func unescape(_ text: String) -> String {
        guard text.contains("{") else { return text }
        var out = text
        for (escape, plain) in escapes { out = out.replacingOccurrences(of: escape, with: plain) }
        return out
    }

    static let escapes: [(String, String)] = [
        ("{space}", " "), ("{dblquote}", "\""), ("{quote}", "'"), ("{lt}", "<"), ("{gt}", ">"), ("{backslash}", "\\"),
        ("{slash}", "/"), ("{bar}", "|"), ("{comma}", ","), ("{colon}", ":"), ("{dollar}", "$"), ("{tab}", "\t"),
        ("{return}", "\n"), ("{brace}", "{"),
    ]

    /// wxString's order on Linux and macOS: by code point
    static func codeUnitsPrecede(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) { $0.value < $1.value }
    }
}

// MARK: - Arcs

extension KiCadSymbol.Shape {
    /// EDA_SHAPE::SetArcGeometry: the centre from the three points, the ends swapped where the file winds the arc
    /// the other way from KiCad
    public mutating func setArcGeometry(start: KiCadSymbolPoint, mid: KiCadSymbolPoint, end: KiCadSymbolPoint) {
        arcSource = nil
        self.start = start
        self.end = end
        center = KiCadSymbol.arcCenter(start, mid, end)
        let computed = arcMid
        arcSource = ArcSource(start: start, mid: mid, end: end, center: center)
        let (dx, dy) = (Double(computed.x - mid.x), Double(computed.y - mid.y))
        let (cx, cy) = (Double(computed.x - center.x), Double(computed.y - center.y))
        if dx * dx + dy * dy > cx * cx + cy * cy { swap(&self.start, &self.end) }
    }

    /// EDA_SHAPE::GetArcMid: the middle point its file gave while the arc is as it was read, else worked out
    public var arcMid: KiCadSymbolPoint {
        if let source = arcSource, source.start == start, source.end == end, source.center == center { return source.mid }
        let (a, b) = arcAngles
        return KiCadSymbol.rotate(start, around: center, degrees: -(b - a) / 2)
    }

    /// EDA_SHAPE::CalcArcAngles: the angles of the start and the end from the centre, in degrees, the end's after the
    /// start's (y downwards, so the arc runs clockwise on screen from start to end)
    public var arcAngles: (start: Double, end: Double) {
        let a = KiCadSymbol.angle(Double(start.x - center.x), Double(start.y - center.y))
        var b = KiCadSymbol.angle(Double(end.x - center.x), Double(end.y - center.y))
        if b == a { b = a + 360 }
        while b < a { b += 360 }
        return (a, b)
    }

    /// EDA_SHAPE::GetRadius, for arcs and circles
    public var radius: Int {
        let from = kind == .arc ? center : start
        let to = kind == .arc ? start : end
        let r = (Double(from.x - to.x) * Double(from.x - to.x) + Double(from.y - to.y) * Double(from.y - to.y)).squareRoot()
        return max(1, Int(r.rounded()))
    }

    /// EDA_SHAPE::getPosition
    public var position: KiCadSymbolPoint {
        switch kind {
        case .arc: return center
        case .poly: return points.first ?? .zero
        default: return start
        }
    }
}

extension KiCadSymbol {
    /// EDA_ANGLE of a vector: its angle in degrees, exact on the axes
    static func angle(_ x: Double, _ y: Double) -> Double {
        if x == 0 && y == 0 { return 0 }
        if y == 0 { return x >= 0 ? 0 : -180 }
        if x == 0 { return y >= 0 ? 90 : -90 }
        if x == y { return x >= 0 ? 45 : -135 }
        if x == -y { return x >= 0 ? -45 : 135 }
        return atan2(y, x) * 180 / .pi
    }

    /// RotatePoint about a centre: KiCad's rotation, exact at the right angles
    static func rotate(_ point: KiCadSymbolPoint, around center: KiCadSymbolPoint, degrees: Double) -> KiCadSymbolPoint {
        var angle = degrees.truncatingRemainder(dividingBy: 360)
        if angle < 0 { angle += 360 }
        let (x, y) = (point.x - center.x, point.y - center.y)
        let rotated: KiCadSymbolPoint
        if angle == 0 {
            rotated = KiCadSymbolPoint(x, y)
        } else if angle == 90 {
            rotated = KiCadSymbolPoint(y, -x)
        } else if angle == 180 {
            rotated = KiCadSymbolPoint(-x, -y)
        } else if angle == 270 {
            rotated = KiCadSymbolPoint(-y, x)
        } else {
            let radians = angle * .pi / 180
            let (sine, cosine) = (sin(radians), cos(radians))
            rotated = KiCadSymbolPoint(Int((Double(y) * sine + Double(x) * cosine).rounded()),
                                       Int((Double(y) * cosine - Double(x) * sine).rounded()))
        }
        return KiCadSymbolPoint(rotated.x + center.x, rotated.y + center.y)
    }

    /// CalcArcCenter from an arc's start, middle and end, rounded to internal units
    static func arcCenter(_ start: KiCadSymbolPoint, _ mid: KiCadSymbolPoint, _ end: KiCadSymbolPoint) -> KiCadSymbolPoint {
        let c = arcCenter((Double(start.x), Double(start.y)), (Double(mid.x), Double(mid.y)), (Double(end.x), Double(end.y)))
        let limit = Double(Int32.max - 100)
        return KiCadSymbolPoint(Int(min(max(c.0, -limit), limit).rounded()), Int(min(max(c.1, -limit), limit).rounded()))
    }

    static func arcCenter(_ aStart: (Double, Double), _ aMid: (Double, Double), _ aEnd: (Double, Double)) -> (Double, Double) {
        let xs = [aStart.0, aMid.0, aEnd.0], ys = [aStart.1, aMid.1, aEnd.1]
        if xs.max()! - xs.min()! < 5 && ys.max()! - ys.min()! < 5 {
            return ((aStart.0 + aMid.0 + aEnd.0) / 3, (aStart.1 + aMid.1 + aEnd.1) / 3)
        }
        let yDelta21 = aMid.1 - aStart.1
        var xDelta21 = aMid.0 - aStart.0
        let yDelta32 = aEnd.1 - aMid.1
        var xDelta32 = aEnd.0 - aMid.0
        if (xDelta21 == 0 && yDelta32 == 0) || (yDelta21 == 0 && xDelta32 == 0) {
            return ((aStart.0 + aEnd.0) / 2, (aStart.1 + aEnd.1) / 2)
        }
        let epsilon = Double.ulpOfOne
        if xDelta21 == 0 { xDelta21 = epsilon }
        if xDelta32 == 0 { xDelta32 = -epsilon }
        var aSlope = yDelta21 / xDelta21
        var bSlope = yDelta32 / xDelta32
        func norm(_ x: Double, _ y: Double) -> Double { (x * x + y * y).squareRoot() }
        let daSlope = aSlope * norm(0.5 / yDelta21, 0.5 / xDelta21)
        let dbSlope = bSlope * norm(0.5 / yDelta32, 0.5 / xDelta32)
        if aSlope == bSlope {
            if aStart == aEnd {
                return ((aStart.0 + aMid.0) / 2, (aStart.1 + aMid.1) / 2)
            }
            aSlope += epsilon
            bSlope -= epsilon
        }
        if aSlope == 0 { aSlope = 1e-10 }
        if bSlope == 0 { bSlope = 1e-10 }
        // the centre, and with it the error that rounding the points to internal units leaves in each term (KiCad's
        // d… variables): a round number within that error is taken for the centre
        let abSlopeStartEndY = aSlope * bSlope * (aStart.1 - aEnd.1)
        let dabSlopeStartEndY = abSlopeStartEndY * ((daSlope / aSlope * daSlope / aSlope) + (dbSlope / bSlope * dbSlope / bSlope)
            + (0.5.squareRoot() / (aStart.1 - aEnd.1) * 0.5.squareRoot() / (aStart.1 - aEnd.1))).squareRoot()
        let bSlopeStartMidX = bSlope * (aStart.0 + aMid.0)
        let dbSlopeStartMidX = bSlopeStartMidX * ((dbSlope / bSlope * dbSlope / bSlope)
            + (0.5.squareRoot() / (aStart.0 + aMid.0) * 0.5.squareRoot() / (aStart.0 + aMid.0))).squareRoot()
        let aSlopeMidEndX = aSlope * (aMid.0 + aEnd.0)
        let daSlopeMidEndX = aSlopeMidEndX * ((daSlope / aSlope * daSlope / aSlope)
            + (0.5.squareRoot() / (aMid.0 + aEnd.0) * 0.5.squareRoot() / (aMid.0 + aEnd.0))).squareRoot()
        let twiceBASlopeDiff = 2 * (bSlope - aSlope)
        let dtwiceBASlopeDiff = 2 * (dbSlope * dbSlope + daSlope * daSlope).squareRoot()
        let centerNumeratorX = abSlopeStartEndY + bSlopeStartMidX - aSlopeMidEndX
        let dCenterNumeratorX = (dabSlopeStartEndY * dabSlopeStartEndY + dbSlopeStartMidX * dbSlopeStartMidX
            + daSlopeMidEndX * daSlopeMidEndX).squareRoot()
        let centerX = (abSlopeStartEndY + bSlopeStartMidX - aSlopeMidEndX) / twiceBASlopeDiff
        let dCenterX = centerX * ((dCenterNumeratorX / centerNumeratorX * dCenterNumeratorX / centerNumeratorX)
            + (dtwiceBASlopeDiff / twiceBASlopeDiff * dtwiceBASlopeDiff / twiceBASlopeDiff)).squareRoot()
        let centerNumeratorY = (aStart.0 + aMid.0) / 2.0 - centerX
        let dCenterNumeratorY = (1.0 / 8.0 + dCenterX * dCenterX).squareRoot()
        let centerFirstTerm = centerNumeratorY / aSlope
        let dcenterFirstTermY = centerFirstTerm * ((dCenterNumeratorY / centerNumeratorY * dCenterNumeratorY / centerNumeratorY)
            + (daSlope / aSlope * daSlope / aSlope)).squareRoot()
        let centerY = centerFirstTerm + (aStart.1 + aMid.1) / 2.0
        let dCenterY = (dcenterFirstTermY * dcenterFirstTermY + 1.0 / 8.0).squareRoot()
        let rounded100X = ((centerX + 50) / 100).rounded(.down) * 100, rounded100Y = ((centerY + 50) / 100).rounded(.down) * 100
        let rounded10X = ((centerX + 5) / 10).rounded(.down) * 10, rounded10Y = ((centerY + 5) / 10).rounded(.down) * 10
        if abs(rounded100X - centerX) < dCenterX && abs(rounded100Y - centerY) < dCenterY { return (rounded100X, rounded100Y) }
        if abs(rounded10X - centerX) < dCenterX && abs(rounded10Y - centerY) < dCenterY { return (rounded10X, rounded10Y) }
        return (centerX, centerY)
    }
}

// MARK: - Derived symbols

extension KiCadSymbol {
    /// LIB_SYMBOL::Flatten: the symbol with what it inherits, its parents given from the nearest to the root. The
    /// root's drawings and settings, each derived symbol's mandatory fields where it gives them, its other fields
    /// over the parent's of the same name, and its keywords and footprint filters where it has any.
    public func flattened(parents: [KiCadSymbol]) -> KiCadSymbol {
        guard isDerived, let root = parents.last else {
            var copy = self
            copy.extends = nil
            return copy
        }
        var flat = root
        flat.extends = nil
        for derived in parents.dropLast().reversed() + [self] {
            for name in KiCadSymbol.mandatoryFields {
                if let field = derived.field(name), !field.text.isEmpty, let k = flat.fields.firstIndex(where: { $0.name == name }) {
                    flat.fields[k] = field
                }
            }
            for field in derived.fields where !field.isMandatory {
                flat.fields.removeAll { $0.name == field.name }
                flat.fields.append(field)
            }
            if !derived.keywords.isEmpty { flat.keywords = derived.keywords }
            if !derived.footprintFilters.isEmpty { flat.footprintFilters = derived.footprintFilters }
        }
        flat.name = name
        return flat
    }
}
