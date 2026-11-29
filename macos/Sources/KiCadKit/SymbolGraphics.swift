// SPDX-License-Identifier: GPL-3.0-or-later
//
// What KiCad draws for a unit of a symbol: its body's shapes, its pins with their decorations, and the pins' names
// and numbers where KiCad lays them out. Follows KiCad 10.0.8:
//   eeschema/sch_pin.cpp (SCH_PIN::PlotPinType, SCH_PIN::PlotPinTexts, internalPinDecoSize, externalPinDecoSize),
//   eeschema/lib_symbol.cpp (LIB_SYMBOL::Plot, GetBodyBoundingBox), eeschema/sch_shape.cpp (SCH_SHAPE::Plot),
//   eeschema/sch_text.cpp and sch_textbox.cpp (their Plot), eeschema/default_values.h
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

/// A unit of a symbol as drawn, in the symbol's internal units (1/10000 mm), y downwards
public struct KiCadSymbolGraphics: Sendable, Hashable {
    public enum Role: Sendable, Hashable { case body, pin, pinName, pinNumber, text }

    public struct Line: Sendable, Hashable {
        public var points: [KiCadSymbolPoint]
        public var closed = false
        /// The pen's width, the default pen's where the symbol gives none
        public var width: Int
        public var style = KiCadSymbol.LineStyle.default
        public var fill = KiCadSymbol.FillType.none
        public var strokeColor: KiCadSymbolColor?
        public var fillColor: KiCadSymbolColor?
        public var cornerRadius = 0
        public var role = Role.body
    }

    public struct Circle: Sendable, Hashable {
        public var center: KiCadSymbolPoint
        public var radius: Int
        public var width: Int
        public var fill = KiCadSymbol.FillType.none
        public var strokeColor: KiCadSymbolColor?
        public var fillColor: KiCadSymbolColor?
        public var role = Role.body
    }

    /// An arc from `start` to `end`, clockwise on screen about `center`
    public struct Arc: Sendable, Hashable {
        public var start: KiCadSymbolPoint
        public var mid: KiCadSymbolPoint
        public var end: KiCadSymbolPoint
        public var center: KiCadSymbolPoint
        public var radius: Int
        /// Degrees from the x axis towards y (downwards), the end's after the start's
        public var startAngle: Double
        public var endAngle: Double
        public var width: Int
        public var fill = KiCadSymbol.FillType.none
        public var strokeColor: KiCadSymbolColor?
        public var fillColor: KiCadSymbolColor?
    }

    public struct Bezier: Sendable, Hashable {
        public var start: KiCadSymbolPoint
        public var control1: KiCadSymbolPoint
        public var control2: KiCadSymbolPoint
        public var end: KiCadSymbolPoint
        public var width: Int
        public var fill = KiCadSymbol.FillType.none
        public var strokeColor: KiCadSymbolColor?
        public var fillColor: KiCadSymbolColor?
    }

    public struct Label: Sendable, Hashable {
        public var text: String
        /// Where the text is anchored, by its justification
        public var position: KiCadSymbolPoint
        /// Upwards (KiCad's vertical text reads from the bottom up)
        public var vertical = false
        public var horizontal = KiCadSymbol.Justify.center
        public var verticalJustify = KiCadSymbol.VerticalJustify.center
        /// The letters' height
        public var size: Int
        public var bold = false
        public var italic = false
        public var color: KiCadSymbolColor?
        public var role = Role.text
    }

    public var lines: [Line] = []
    public var circles: [Circle] = []
    public var arcs: [Arc] = []
    public var beziers: [Bezier] = []
    public var labels: [Label] = []

    public init() {}

    /// The box round everything drawn but the texts: the lines' and curves' points, the circles and the arcs' extents
    public var bounds: (min: KiCadSymbolPoint, max: KiCadSymbolPoint)? {
        var xs: [Int] = [], ys: [Int] = []
        func add(_ p: KiCadSymbolPoint) { xs.append(p.x); ys.append(p.y) }
        for line in lines { line.points.forEach(add) }
        for c in circles {
            add(KiCadSymbolPoint(c.center.x - c.radius, c.center.y - c.radius))
            add(KiCadSymbolPoint(c.center.x + c.radius, c.center.y + c.radius))
        }
        for arc in arcs {
            add(arc.start); add(arc.end)
            // the points where the arc passes an axis direction
            var quadrant = (arc.startAngle / 90).rounded(.up) * 90
            while quadrant < arc.endAngle {
                let radians = quadrant * .pi / 180
                add(KiCadSymbolPoint(arc.center.x + Int((Double(arc.radius) * cos(radians)).rounded()),
                                     arc.center.y + Int((Double(arc.radius) * sin(radians)).rounded())))
                quadrant += 90
            }
        }
        for b in beziers { [b.start, b.control1, b.control2, b.end].forEach(add) }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        return (KiCadSymbolPoint(minX, minY), KiCadSymbolPoint(maxX, maxY))
    }
}

extension KiCadSymbol {
    /// KiCad's default pen (DEFAULT_LINE_WIDTH_MILS)
    public static let defaultLineWidth = mils(6)
    /// The gap between a pin and its number or name: KiCad's text offset for pins (24 mil by the schematic's text
    /// offset ratio, 0.15), its margin (PIN_TEXT_MARGIN) and the pen
    public static let pinTextOffset = mils(Int((24 * 0.15).rounded())) + mils(4) + defaultLineWidth
    /// The size of a pin's decorations (the circle of an inverted pin, a clock's wedge): the schematic's pin symbol
    /// size, 25 mil unless a project sets another
    public static let pinSymbolSize = mils(25)
    /// The cross drawn at the end of a pin that is not to be connected (TARGET_PIN_RADIUS)
    public static let noConnectSize = mils(15)

    static func penWidth(_ stroke: Stroke) -> Int { stroke.width > 0 ? stroke.width : defaultLineWidth }

    /// What KiCad draws for `unit` in `bodyStyle` (LIB_SYMBOL::Plot): the body's shapes and texts, then each pin (hidden
    /// pins too if asked) with its name and number
    public func graphics(unit: Int, bodyStyle: Int = 1, hiddenPins: Bool = false) -> KiCadSymbolGraphics {
        var g = KiCadSymbolGraphics()
        for item in items(unit: unit, bodyStyle: bodyStyle) where !item.isPrivate {
            switch item.drawing {
            case .shape(let shape):
                let width = KiCadSymbol.penWidth(shape.stroke)
                switch shape.kind {
                case .rectangle:
                    let (a, b) = (shape.start, shape.end)
                    var line = KiCadSymbolGraphics.Line(points: [a, KiCadSymbolPoint(b.x, a.y), b, KiCadSymbolPoint(a.x, b.y)], closed: true, width: width)
                    (line.style, line.fill, line.strokeColor, line.fillColor) = (shape.stroke.style, shape.fill.type, shape.stroke.color, shape.fill.color)
                    line.cornerRadius = shape.cornerRadius
                    g.lines.append(line)
                case .poly:
                    // a point given twice running is one point; an outline that ends where it starts is closed
                    var points = shape.points.enumerated().filter { $0.offset == 0 || $0.element != shape.points[$0.offset - 1] }.map(\.element)
                    var closed = shape.fill.type != .none
                    while points.count > 2, points.first == points.last {
                        points.removeLast()
                        closed = true
                    }
                    var line = KiCadSymbolGraphics.Line(points: points, closed: closed, width: width)
                    (line.style, line.fill, line.strokeColor, line.fillColor) = (shape.stroke.style, shape.fill.type, shape.stroke.color, shape.fill.color)
                    g.lines.append(line)
                case .circle:
                    var circle = KiCadSymbolGraphics.Circle(center: shape.start, radius: shape.radius, width: width)
                    (circle.fill, circle.strokeColor, circle.fillColor) = (shape.fill.type, shape.stroke.color, shape.fill.color)
                    g.circles.append(circle)
                case .arc:
                    let angles = shape.arcAngles
                    var arc = KiCadSymbolGraphics.Arc(start: shape.start, mid: shape.arcMid, end: shape.end, center: shape.center, radius: shape.radius,
                                                      startAngle: angles.start, endAngle: angles.end, width: width)
                    (arc.fill, arc.strokeColor, arc.fillColor) = (shape.fill.type, shape.stroke.color, shape.fill.color)
                    g.arcs.append(arc)
                case .bezier:
                    var bezier = KiCadSymbolGraphics.Bezier(start: shape.start, control1: shape.control1, control2: shape.control2, end: shape.end, width: width)
                    (bezier.fill, bezier.strokeColor, bezier.fillColor) = (shape.fill.type, shape.stroke.color, shape.fill.color)
                    g.beziers.append(bezier)
                }
            case .text(let text):
                if text.text.allSatisfy(\.isWhitespace) { continue }
                var label = KiCadSymbolGraphics.Label(text: text.text, position: text.position, size: text.effects.height)
                // (a symbol's text is level or upright: KiCad draws one at any angle but 0 upright)
                label.vertical = text.angle.truncatingRemainder(dividingBy: 360) != 0
                (label.horizontal, label.verticalJustify) = (text.effects.horizontal, text.effects.vertical)
                (label.bold, label.italic, label.color) = (text.effects.bold, text.effects.italic, text.effects.color)
                g.labels.append(label)
            case .textBox(let box):
                let (a, b) = (box.start, box.end)
                var line = KiCadSymbolGraphics.Line(points: [a, KiCadSymbolPoint(b.x, a.y), b, KiCadSymbolPoint(a.x, b.y)], closed: true,
                                                    width: KiCadSymbol.penWidth(box.stroke))
                (line.style, line.fill, line.strokeColor, line.fillColor) = (box.stroke.style, box.fill.type, box.stroke.color, box.fill.color)
                g.lines.append(line)
                // the text inside its margins, by its justification
                let (left, right) = (min(a.x, b.x) + box.marginLeft, max(a.x, b.x) - box.marginRight)
                let (top, bottom) = (min(a.y, b.y) + box.marginTop, max(a.y, b.y) - box.marginBottom)
                let x = box.effects.horizontal == .left ? left : box.effects.horizontal == .right ? right : (left + right) / 2
                let y = box.effects.vertical == .top ? top : box.effects.vertical == .bottom ? bottom : (top + bottom) / 2
                if box.text.allSatisfy(\.isWhitespace) { continue }
                var label = KiCadSymbolGraphics.Label(text: box.text, position: KiCadSymbolPoint(x, y), size: box.effects.height)
                label.vertical = Int(box.angle.rounded()) % 180 != 0
                (label.horizontal, label.verticalJustify) = (box.effects.horizontal, box.effects.vertical)
                (label.bold, label.italic, label.color) = (box.effects.bold, box.effects.italic, box.effects.color)
                g.labels.append(label)
            case .pin(let pin):
                guard pin.visible || hiddenPins else { continue }
                KiCadSymbol.draw(pin, into: &g)
                KiCadSymbol.label(pin, nameOffset: pinNameOffset, number: showPinNumbers, name: showPinNames, into: &g)
            }
        }
        return g
    }

    /// SCH_PIN::PlotPinType: the pin's line, with its shape's decoration and the cross of a pin not to be connected
    static func draw(_ pin: Pin, into g: inout KiCadSymbolGraphics) {
        let width = defaultLineWidth
        let position = pin.position
        var (mapX, mapY) = (0, 0)
        var (x1, y1) = (position.x, position.y)
        switch pin.orientation {
        case .up: y1 = position.y - pin.length; mapY = 1
        case .down: y1 = position.y + pin.length; mapY = -1
        case .left: x1 = position.x - pin.length; mapX = 1
        case .right: x1 = position.x + pin.length; mapX = -1
        }
        func line(_ points: [(Int, Int)]) {
            var l = KiCadSymbolGraphics.Line(points: points.map { KiCadSymbolPoint($0.0, $0.1) }, width: width)
            l.role = .pin
            g.lines.append(l)
        }
        let external = pinSymbolSize
        let `internal` = pinSymbolSize
        if pin.shape == .inverted || pin.shape == .invertedClock {
            var circle = KiCadSymbolGraphics.Circle(center: KiCadSymbolPoint(mapX * external + x1, mapY * external + y1), radius: external, width: width)
            circle.role = .pin
            g.circles.append(circle)
            line([(mapX * external * 2 + x1, mapY * external * 2 + y1), (position.x, position.y)])
        } else if pin.shape == .fallingEdgeClock {
            if mapY == 0 {
                line([(x1, y1 + `internal`), (x1 + mapX * `internal` * 2, y1), (x1, y1 - `internal`)])
            } else {
                line([(x1 + `internal`, y1), (x1, y1 + mapY * `internal` * 2), (x1 - `internal`, y1)])
            }
            line([(mapX * `internal` * 2 + x1, mapY * `internal` * 2 + y1), (position.x, position.y)])
        } else {
            line([(x1, y1), (position.x, position.y)])
        }
        if pin.shape == .clock || pin.shape == .invertedClock || pin.shape == .clockLow {
            if mapY == 0 {
                line([(x1, y1 + `internal`), (x1 - mapX * `internal` * 2, y1), (x1, y1 - `internal`)])
            } else {
                line([(x1 + `internal`, y1), (x1, y1 - mapY * `internal` * 2), (x1 - `internal`, y1)])
            }
        }
        if pin.shape == .inputLow || pin.shape == .clockLow {
            if mapY == 0 {
                line([(x1 + mapX * external * 2, y1), (x1 + mapX * external * 2, y1 - external * 2), (x1, y1)])
            } else {
                line([(x1, y1 + mapY * external * 2), (x1 - external * 2, y1 + mapY * external * 2), (x1, y1)])
            }
        }
        if pin.shape == .outputLow {
            if mapY == 0 {
                line([(x1, y1 - external * 2), (x1 + mapX * external * 2, y1)])
            } else {
                line([(x1 - external * 2, y1), (x1, y1 + mapY * external * 2)])
            }
        } else if pin.shape == .nonLogic {
            line([(x1 - (mapX + mapY) * external, y1 - (mapY - mapX) * external), (x1 + (mapX + mapY) * external, y1 + (mapY - mapX) * external)])
            line([(x1 - (mapX - mapY) * external, y1 - (mapY + mapX) * external), (x1 + (mapX - mapY) * external, y1 + (mapY + mapX) * external)])
        }
        if pin.type == .noConnect {
            let d = noConnectSize
            line([(position.x - d, position.y - d), (position.x + d, position.y + d)])
            line([(position.x + d, position.y - d), (position.x - d, position.y + d)])
        }
    }

    /// SCH_PIN::PlotPinTexts: the name inside the body past the pin's root (or above the pin where the symbol's pin
    /// name offset is 0), the number above the pin (below it where the name is above)
    static func label(_ pin: Pin, nameOffset inside: Int, number showNumber: Bool, name showName: Bool, into g: inout KiCadSymbolGraphics) {
        let name = pin.shownName, number = pin.shownNumber
        let drawName = showName && !name.isEmpty && pin.nameSize != 0
        let drawNumber = showNumber && !number.isEmpty && pin.numberSize != 0
        guard drawName || drawNumber else { return }
        let offset = pinTextOffset
        let position = pin.position
        let root = pin.root
        let (x1, y1) = (root.x, root.y)
        func text(_ string: String, _ x: Int, _ y: Int, vertical: Bool, _ h: Justify, _ v: VerticalJustify, size: Int, role: KiCadSymbolGraphics.Role) {
            var label = KiCadSymbolGraphics.Label(text: string, position: KiCadSymbolPoint(x, y), size: size)
            (label.vertical, label.horizontal, label.verticalJustify, label.role) = (vertical, h, v, role)
            g.labels.append(label)
        }
        let horizontalPin = pin.orientation == .left || pin.orientation == .right
        let (midX, midY) = ((x1 + position.x) / 2, (y1 + position.y) / 2)
        if inside != 0 {
            if horizontalPin {
                if drawName {
                    if pin.orientation == .right {
                        text(name, x1 + inside, y1, vertical: false, .left, .center, size: pin.nameSize, role: .pinName)
                    } else {
                        text(name, x1 - inside, y1, vertical: false, .right, .center, size: pin.nameSize, role: .pinName)
                    }
                }
                if drawNumber { text(number, midX, y1 - offset, vertical: false, .center, .bottom, size: pin.numberSize, role: .pinNumber) }
            } else {
                if drawName {
                    if pin.orientation == .down {
                        text(name, x1, y1 + inside, vertical: true, .right, .center, size: pin.nameSize, role: .pinName)
                    } else {
                        text(name, x1, y1 - inside, vertical: true, .left, .center, size: pin.nameSize, role: .pinName)
                    }
                }
                if drawNumber { text(number, x1 - offset, midY, vertical: true, .center, .bottom, size: pin.numberSize, role: .pinNumber) }
            }
        } else if horizontalPin {
            if drawName { text(name, midX, y1 - offset, vertical: false, .center, .bottom, size: pin.nameSize, role: .pinName) }
            if drawNumber {
                if drawName {
                    text(number, midX, y1 + offset, vertical: false, .center, .top, size: pin.numberSize, role: .pinNumber)
                } else {
                    text(number, midX, y1 - offset, vertical: false, .center, .bottom, size: pin.numberSize, role: .pinNumber)
                }
            }
        } else {
            if drawName { text(name, x1 - offset, midY, vertical: true, .center, .bottom, size: pin.nameSize, role: .pinName) }
            if drawNumber {
                if drawName {
                    text(number, x1 + offset, midY, vertical: true, .center, .top, size: pin.numberSize, role: .pinNumber)
                } else {
                    text(number, x1 - offset, midY, vertical: true, .center, .bottom, size: pin.numberSize, role: .pinNumber)
                }
            }
        }
    }

    /// A text of a symbol without KiCad's markup, with the spans its overbars cover (~{RESET} is RESET with a bar
    /// over it; _{x} and ^{x} are x)
    public static func plainText(_ text: String) -> (text: String, overbars: [Range<Int>]) {
        guard text.contains("{") else { return (text, []) }
        var out: [Character] = []
        var bars: [Range<Int>] = []
        var open: [Int?] = []  // for each brace open: where its overbar starts, nil for the others
        let characters = Array(text)
        var i = 0
        while i < characters.count {
            let c = characters[i]
            if (c == "~" || c == "_" || c == "^"), i + 1 < characters.count, characters[i + 1] == "{" {
                open.append(c == "~" ? out.count : nil)
                i += 2
            } else if c == "}", !open.isEmpty {
                if let start = open.removeLast(), start < out.count { bars.append(start..<out.count) }
                i += 1
            } else {
                out.append(c)
                i += 1
            }
        }
        return (String(out), bars)
    }
}
