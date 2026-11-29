import AppKit
import CircuitKit
import KiCadKit

/// A part without a simulation model drawn as KiCad draws its symbol: the body's shapes, the pins with their
/// decorations, and the pins' names and numbers where KiCad lays them out (KiCadSymbol.graphics), turned and
/// mirrored with the part
/// What KiCad draws for each part's unit, worked out once (a symbol of a hundred pins is a few hundred shapes)
private final class PartGraphicsCache: @unchecked Sendable {
    private var entries: [String: (symbol: KiCadSymbol, graphics: KiCadSymbolGraphics)] = [:]
    private let lock = NSLock()

    func graphics(of part: PartDefinition) -> KiCadSymbolGraphics {
        let key = "\(part.libraryID)|\(part.unit)|\(part.bodyStyle)"
        lock.lock()
        defer { lock.unlock() }
        if let cached = entries[key], cached.symbol == part.symbol { return cached.graphics }
        let graphics = part.symbol.graphics(unit: part.unit, bodyStyle: part.bodyStyle)
        if entries.count > 400 { entries.removeAll() }
        entries[key] = (part.symbol, graphics)
        return graphics
    }
}

extension SymbolRenderer {
    private static let partGraphics = PartGraphicsCache()

    /// The part's frame on screen: where a point of its symbol is, and how many points a symbol's unit is
    private struct PartFrame {
        let origin: CGPoint
        let xAxis: CGPoint
        let yAxis: CGPoint
        let scale: CGFloat
        let symbolOrigin: KiCadSymbolPoint

        init(_ element: Element, _ part: PartDefinition, at a: CGPoint, unit u: CGFloat) {
            let axes = element.partAxes
            origin = a
            xAxis = CGPoint(x: CGFloat(axes.x.x), y: CGFloat(axes.x.y))
            yAxis = CGPoint(x: CGFloat(axes.y.x), y: CGFloat(axes.y.y))
            scale = u / CGFloat(part.unitsPerGrid)
            symbolOrigin = part.origin
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = (x - CGFloat(symbolOrigin.x)) * scale, dy = (y - CGFloat(symbolOrigin.y)) * scale
            return CGPoint(x: origin.x + xAxis.x * dx + yAxis.x * dy, y: origin.y + xAxis.y * dx + yAxis.y * dy)
        }

        func point(_ p: KiCadSymbolPoint) -> CGPoint { point(CGFloat(p.x), CGFloat(p.y)) }

        /// A direction of the symbol on screen
        func direction(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: xAxis.x * x + yAxis.x * y, y: xAxis.y * x + yAxis.y * y)
        }
    }

    static func drawPart(_ element: Element, at a: CGPoint, _ b: CGPoint, unit u: CGFloat, style: SymbolStyle, in ctx: CGContext) {
        guard let part = element.part else {
            // a part whose symbol was lost: a box with a question mark
            let box = CGRect(x: a.x - 0.8 * u, y: a.y - 0.8 * u, width: 1.6 * u, height: 1.6 * u)
            ctx.setStrokeColor(style.fill.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.stroke(box)
            drawText("?", at: a, size: 0.9 * u, color: style.fill, anchor: 0.5, bold: true, in: ctx)
            return
        }
        let graphics = partGraphics.graphics(of: part)
        let frame = PartFrame(element, part, at: a, unit: u)
        let scale = frame.scale
        func width(_ w: Int) -> CGFloat { max(CGFloat(w) * scale, 0.8) }
        func color(_ c: KiCadSymbolColor?, _ fallback: RGBA) -> RGBA {
            c.map { RGBA(CGFloat($0.red) / 255, CGFloat($0.green) / 255, CGFloat($0.blue) / 255, CGFloat($0.alpha)) } ?? fallback
        }
        /// The fill of a closed shape: the body's background tint, the outline's colour, or the shape's own
        func fillColor(_ fill: KiCadSymbol.FillType, _ own: KiCadSymbolColor?, stroke: RGBA) -> RGBA? {
            switch fill {
            case .none: return nil
            case .outline: return stroke
            case .background: return style.fill.withAlpha(style.fill.a * 0.08)
            case .color, .hatch, .reverseHatch, .crossHatch: return color(own, style.fill.withAlpha(style.fill.a * 0.08))
            }
        }
        func dash(_ style: KiCadSymbol.LineStyle, _ w: CGFloat) {
            switch style {
            case .dash: ctx.setLineDash(phase: 0, lengths: [5 * w, 3 * w])
            case .dot: ctx.setLineDash(phase: 0, lengths: [w, 3 * w])
            case .dashDot: ctx.setLineDash(phase: 0, lengths: [5 * w, 3 * w, w, 3 * w])
            case .dashDotDot: ctx.setLineDash(phase: 0, lengths: [5 * w, 3 * w, w, 3 * w, w, 3 * w])
            case .default, .solid: ctx.setLineDash(phase: 0, lengths: [])
            }
        }
        func paint(_ path: CGPath, stroke: RGBA, lineWidth: CGFloat, fill: RGBA?, lineStyle: KiCadSymbol.LineStyle = .default) {
            if let fill {
                ctx.addPath(path)
                ctx.setFillColor(fill.cgColor)
                ctx.fillPath()
            }
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(lineWidth)
            dash(lineStyle, lineWidth)
            ctx.strokePath()
        }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // the pins take their terminals' colours (their voltages, while the circuit runs)
        var pinColor: [GridPoint: RGBA] = [:]
        for (k, terminal) in part.terminals.enumerated() where k < style.terminalColors.count { pinColor[terminal.place] = style.terminalColors[k] }

        // filled shapes first, as KiCad draws a body's background under everything
        for pass in 0..<2 {
            for line in graphics.lines where (line.role == .body && line.fill == .background) == (pass == 0) {
                guard let first = line.points.first else { continue }
                let path = CGMutablePath()
                path.move(to: frame.point(first))
                for p in line.points.dropFirst() { path.addLine(to: frame.point(p)) }
                if line.closed { path.closeSubpath() }
                var stroke = color(line.strokeColor, style.fill)
                if line.role == .pin, let last = line.points.last, let own = pinColor[part.place(of: last)] ?? pinColor[part.place(of: first)] { stroke = own }
                paint(path, stroke: stroke, lineWidth: width(line.width), fill: line.closed ? fillColor(line.fill, line.fillColor, stroke: stroke) : nil,
                      lineStyle: line.style)
            }
        }
        for circle in graphics.circles {
            let c = frame.point(circle.center), r = CGFloat(circle.radius) * scale
            let stroke = color(circle.strokeColor, style.fill)
            paint(CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil), stroke: stroke,
                  lineWidth: width(circle.width), fill: fillColor(circle.fill, circle.fillColor, stroke: stroke))
        }
        for arc in graphics.arcs {
            // along the arc from its start to its end, in the symbol's own frame
            let sweep = arc.endAngle - arc.startAngle
            let steps = max(6, Int(sweep / 6))
            let path = CGMutablePath()
            for k in 0...steps {
                let angle = (arc.startAngle + sweep * Double(k) / Double(steps)) * .pi / 180
                let p = frame.point(CGFloat(arc.center.x) + CGFloat(arc.radius) * CGFloat(cos(angle)), CGFloat(arc.center.y) + CGFloat(arc.radius) * CGFloat(sin(angle)))
                if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            let stroke = color(arc.strokeColor, style.fill)
            paint(path, stroke: stroke, lineWidth: width(arc.width), fill: fillColor(arc.fill, arc.fillColor, stroke: stroke))
        }
        for bezier in graphics.beziers {
            let path = CGMutablePath()
            path.move(to: frame.point(bezier.start))
            path.addCurve(to: frame.point(bezier.end), control1: frame.point(bezier.control1), control2: frame.point(bezier.control2))
            let stroke = color(bezier.strokeColor, style.fill)
            paint(path, stroke: stroke, lineWidth: width(bezier.width), fill: fillColor(bezier.fill, bezier.fillColor, stroke: stroke))
        }
        ctx.setLineDash(phase: 0, lengths: [])

        // texts: each kept level or upright and readable, anchored as KiCad anchors it
        for label in graphics.labels {
            let size = CGFloat(label.size) * scale
            guard size >= 3.5 else { continue }
            // the middle of the text's height, from its anchor: a text set on its bottom is above it, one set on its
            // top below (a text that reads upwards has its top to the left)
            let half = CGFloat(label.size) / 2
            let shift: CGFloat = label.verticalJustify == .bottom ? -half : label.verticalJustify == .top ? half : 0
            let middle = label.vertical ? frame.point(CGFloat(label.position.x) + shift, CGFloat(label.position.y))
                : frame.point(CGFloat(label.position.x), CGFloat(label.position.y) + shift)
            // the way the text runs on screen, and so which end its anchor is
            let run = label.vertical ? frame.direction(0, -1) : frame.direction(1, 0)
            var anchor: CGFloat = label.horizontal == .left ? 0 : label.horizontal == .right ? 1 : 0.5
            let upright = abs(run.y) > 0.5
            if (upright && run.y > 0) || (!upright && run.x < 0) { anchor = 1 - anchor }
            var tint = color(label.color, style.fill)
            if label.role == .pinNumber { tint = tint.withAlpha(tint.a * 0.7) }
            let plain = KiCadSymbol.plainText(label.text)
            var text = ""
            for (k, character) in plain.text.enumerated() {
                text.append(character)
                // an overbar (~{RESET}) as a combining overline on each letter it covers
                if plain.overbars.contains(where: { $0.contains(k) }) { text.append("\u{0305}") }
            }
            let rows = text.components(separatedBy: "\n")
            for (row, string) in rows.enumerated() where !string.isEmpty {
                let offset = (CGFloat(row) - CGFloat(rows.count - 1) / 2) * size * 1.3
                ctx.saveGState()
                ctx.translateBy(x: middle.x, y: middle.y)
                if upright { ctx.rotate(by: -.pi / 2) }
                drawText(string, at: CGPoint(x: 0, y: offset), size: size, color: tint, anchor: anchor, bold: label.bold, in: ctx)
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    /// Segments that stand for the part when it is clicked: its box's edges, and lines across it so that a click
    /// anywhere inside selects it
    static func partSegments(_ element: Element, a: CGPoint, b: CGPoint, unit u: CGFloat) -> [(CGPoint, CGPoint)] {
        guard let part = element.part else { return [(a, b)] }
        let bounds = part.bounds
        let axes = element.partAxes
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: a.x + (CGFloat(axes.x.x) * CGFloat(x) + CGFloat(axes.y.x) * CGFloat(y)) * u,
                    y: a.y + (CGFloat(axes.x.y) * CGFloat(x) + CGFloat(axes.y.y) * CGFloat(y)) * u)
        }
        let c = [point(bounds.minX, bounds.minY), point(bounds.maxX, bounds.minY), point(bounds.maxX, bounds.maxY), point(bounds.minX, bounds.maxY)]
        var result = [(c[0], c[1]), (c[1], c[2]), (c[2], c[3]), (c[3], c[0])]
        let lines = max(Int((bounds.maxY - bounds.minY).rounded()), 2)
        for k in 1..<lines {
            let t = CGFloat(k) / CGFloat(lines)
            result.append((CGPoint(x: c[0].x + (c[3].x - c[0].x) * t, y: c[0].y + (c[3].y - c[0].y) * t),
                           CGPoint(x: c[1].x + (c[2].x - c[1].x) * t, y: c[1].y + (c[2].y - c[1].y) * t)))
        }
        return result
    }
}
