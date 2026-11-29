// SPDX-License-Identifier: GPL-3.0-or-later
//
// Symbols and symbol libraries written as KiCad writes them, so that a library JSpice saves reads in KiCad as one
// KiCad saved. Follows KiCad 10.0.8:
//   eeschema/sch_io/kicad_sexpr/sch_io_kicad_sexpr_lib_cache.cpp (Save, SaveSymbol, saveField, savePin, saveText,
//     saveTextBox, saveDcmInfoAsFields, formatLibraryHeader)
//   eeschema/sch_io/kicad_sexpr/sch_io_kicad_sexpr_common.cpp (formatArc, formatCircle, formatRect, formatBezier,
//     formatPoly, formatFill), common/eda_text.cpp (EDA_TEXT::Format), common/stroke_params.cpp (STROKE_PARAMS::Format)
//   eeschema/sch_item.cpp, sch_shape.cpp, sch_pin.cpp, sch_text.cpp, sch_textbox.cpp and common/eda_shape.cpp (the
//     order of a unit's items: SCH_ITEM::operator< and each item's compare), common/string_utils.cpp (StrNumCmp)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

extension KiCadSymbol {
    /// A library file of `symbols` as KiCad saves it (SCH_IO_KICAD_SEXPR_LIB_CACHE::Save): root symbols before those
    /// derived from them, by name
    public static func libraryText(_ symbols: [KiCadSymbol], generatorVersion: String = "10.0") -> String {
        var byName: [String: KiCadSymbol] = [:]
        for symbol in symbols { byName[symbol.name] = symbol }
        func depth(_ symbol: KiCadSymbol) -> Int {
            var (depth, current, seen) = (0, symbol, Set<String>())
            while let parent = current.extends.flatMap({ byName[$0] }), seen.insert(current.name).inserted {
                depth += 1
                current = parent
            }
            return depth
        }
        let ordered = byName.values.map { (symbol: $0, depth: depth($0)) }.sorted { a, b in
            a.depth != b.depth ? a.depth < b.depth : codeUnitsPrecede(a.symbol.name, b.symbol.name)
        }
        var out = "(kicad_symbol_lib (version \(fileVersion)) (generator \"kicad_symbol_editor\") (generator_version \(SExpr.quoted(generatorVersion)))"
        for entry in ordered {
            // a derived symbol without keywords or footprint filters of its own is saved with those it inherits
            // (LIB_SYMBOL::GetKeyWords, GetFPFilters)
            var (keywords, filters) = (entry.symbol.keywords, entry.symbol.footprintFilters)
            var (current, seen) = (entry.symbol, Set<String>())
            while keywords.isEmpty || filters.isEmpty, let parent = current.extends.flatMap({ byName[$0] }), seen.insert(current.name).inserted {
                if keywords.isEmpty { keywords = parent.keywords }
                if filters.isEmpty { filters = parent.footprintFilters }
                current = parent
            }
            entry.symbol.write(to: &out, keywords: keywords, footprintFilters: filters)
        }
        out += ")"
        return SExpr.prettify(out)
    }

    /// The symbol alone, as KiCad writes it in a library (SaveSymbol), on one line
    public var compactText: String {
        var out = ""
        write(to: &out)
        return out
    }

    /// The symbol alone, as KiCad writes it in a library, laid out as KiCad lays files out
    public var text: String { SExpr.prettify(compactText) }

    static func units(_ value: Int) -> String {
        let mm = Double(value) / Double(unitsPerMM)
        if mm != 0 && abs(mm) <= 0.0001 {
            var s = String(format: "%.10f", mm)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s
        }
        return String(format: "%.10g", mm)
    }

    /// A point as a file has it: y upwards
    static func units(_ point: KiCadSymbolPoint) -> String { units(point.x) + " " + units(-point.y) }

    /// FormatDouble2Str
    static func double(_ value: Double) -> String {
        if value != 0 && abs(value) <= 0.0001 {
            var s = String(format: "%.16f", value)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s
        }
        return String(format: "%.10g", value)
    }

    static func bool(_ name: String, _ value: Bool) -> String { "(\(name) \(value ? "yes" : "no"))" }

    static func color(_ c: KiCadSymbolColor) -> String { "\(c.red) \(c.green) \(c.blue) \(double(c.alpha))" }

    func write(to out: inout String, keywords: String? = nil, footprintFilters: [String]? = nil, unitName: String? = nil) {
        let (keywords, footprintFilters) = (keywords ?? self.keywords, footprintFilters ?? self.footprintFilters)
        let quotedName = SExpr.quoted(name)
        if let parent = extends {
            out += "(symbol \(quotedName) (extends \(SExpr.quoted(parent)))"
            for field in fields { KiCadSymbol.write(field, to: &out) }
            KiCadSymbol.writeLibraryFields(keywords: keywords, footprintFilters: footprintFilters, to: &out)
            out += KiCadSymbol.bool("embedded_fonts", embeddedFonts)
            out += ")"
            return
        }
        out += "(symbol \(quotedName)"
        if let power { out += "(power \(power.rawValue))" }
        if bodyStyleCount > 1 {
            out += "(body_styles "
            if deMorgan {
                out += "demorgan"
            } else {
                for style in bodyStyleNames { out += SExpr.quoted(style) + " " }
            }
            out += ")"
        }
        if !showPinNumbers { out += "(pin_numbers (hide yes))" }
        if pinNameOffset != KiCadSymbol.defaultPinNameOffset || !showPinNames {
            out += "(pin_names"
            if pinNameOffset != KiCadSymbol.defaultPinNameOffset { out += "(offset \(KiCadSymbol.units(pinNameOffset)))" }
            if !showPinNames { out += "(hide yes)" }
            out += ")"
        }
        out += KiCadSymbol.bool("exclude_from_sim", excludedFromSim)
        out += KiCadSymbol.bool("in_bom", !excludedFromBOM)
        out += KiCadSymbol.bool("on_board", !excludedFromBoard)
        out += KiCadSymbol.bool("in_pos_files", !excludedFromPositionFiles)
        out += KiCadSymbol.bool("duplicate_pin_numbers_are_jumpers", duplicatePinNumbersAreJumpers)
        if !jumperPinGroups.isEmpty {
            out += "(jumper_pin_groups"
            for group in jumperPinGroups {
                out += "("
                for pad in group { out += SExpr.quoted(pad) + " " }
                out += ")"
            }
            out += ")"
        }
        for field in fields { KiCadSymbol.write(field, to: &out) }
        if unitsLocked { KiCadSymbol.write(Field(name: "ki_locked", text: ""), to: &out) }
        KiCadSymbol.writeLibraryFields(keywords: keywords, footprintFilters: footprintFilters, to: &out)

        // the draw items by unit and body style, each group in KiCad's order
        var groups: [[Int]: [Item]] = [:]
        for item in sortedItems() { groups[[item.unit, item.bodyStyle], default: []].append(item) }
        var unitPrefix = SExpr.quoted(unitName ?? name)
        unitPrefix.removeLast()
        for key in groups.keys.sorted(by: { $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] < $1[1] }) {
            out += "(symbol \(unitPrefix)_\(key[0])_\(key[1])\""
            if let unitName = unitNames[key[0]] { out += "(unit_name \(SExpr.quoted(unitName)))" }
            for item in groups[key] ?? [] { KiCadSymbol.write(item, to: &out) }
            out += ")"
        }
        out += KiCadSymbol.bool("embedded_fonts", embeddedFonts)
        out += ")"
    }

    /// saveDcmInfoAsFields: the keywords and the footprint filters as hidden properties
    static func writeLibraryFields(keywords: String, footprintFilters: [String], to out: inout String) {
        if !keywords.isEmpty { KiCadSymbol.write(Field(name: "ki_keywords", text: keywords, visible: false), to: &out) }
        if !footprintFilters.isEmpty {
            // spaces are not handled in footprint filters' names: escaped
            let text = footprintFilters.map { $0.replacingOccurrences(of: " ", with: "{space}") }.joined(separator: " ")
            KiCadSymbol.write(Field(name: "ki_fp_filters", text: text, visible: false), to: &out)
        }
    }

    static func write(_ field: Field, to out: inout String) {
        out += "(property \(field.isPrivate ? "private" : "") \(SExpr.quoted(field.name)) \(SExpr.quoted(field.text)) "
        out += "(at \(units(field.position.x)) \(units(-field.position.y)) \(String(format: "%g", field.angle)))"
        out += bool("show_name", field.showName)
        out += bool("do_not_autoplace", !field.canAutoplace)
        if !field.visible { out += "(hide yes)" }
        write(field.effects, to: &out)
        out += ")"
    }

    /// EDA_TEXT::Format
    static func write(_ effects: Effects, to out: inout String) {
        out += "(effects (font"
        if let face = effects.face, !face.isEmpty { out += "(face \(SExpr.quoted(face)))" }
        out += "(size \(units(effects.height)) \(units(effects.width)))"
        if effects.lineSpacing != 1 { out += "(line_spacing \(double(effects.lineSpacing)))" }
        if effects.thickness != 0 { out += "(thickness \(units(effects.thickness)))" }
        if effects.bold { out += "(bold yes)" }
        if effects.italic { out += "(italic yes)" }
        if let color = effects.color { out += "(color \(self.color(color)))" }
        out += ")"
        if effects.horizontal != .center || effects.vertical != .center {
            out += "(justify"
            if effects.horizontal != .center { out += effects.horizontal == .left ? " left" : " right" }
            if effects.vertical != .center { out += effects.vertical == .top ? " top" : " bottom" }
            out += ")"
        }
        if let link = effects.hyperlink, !link.isEmpty { out += "(href \(SExpr.quoted(link)))" }
        out += ")"
    }

    static func write(_ stroke: Stroke, to out: inout String) {
        out += "(stroke (width \(units(stroke.width))) (type \(stroke.style.token))"
        if let color = stroke.color { out += " (color \(self.color(color)))" }
        out += ")"
    }

    static func write(_ fill: Fill, to out: inout String) {
        switch fill.type {
        case .color, .hatch, .reverseHatch, .crossHatch:
            out += "(fill (type \(fill.type.token)) (color \(color(fill.color ?? KiCadSymbolColor(red: 0, green: 0, blue: 0, alpha: 0)))))"
        default:
            out += "(fill (type \(fill.type.token)))"
        }
    }

    static func write(_ item: Item, to out: inout String) {
        let privacy = item.isPrivate ? "private" : ""
        switch item.drawing {
        case .shape(let shape):
            switch shape.kind {
            case .arc:
                out += "(arc \(privacy) (start \(units(shape.start))) (mid \(units(shape.arcMid))) (end \(units(shape.end)))"
            case .circle:
                out += "(circle \(privacy) (center \(units(shape.start))) (radius \(units(shape.radius)))"
            case .rectangle:
                out += "(rectangle \(privacy) (start \(units(shape.start))) (end \(units(shape.end)))"
                if shape.cornerRadius > 0 { out += "(radius \(units(shape.cornerRadius)))" }
            case .bezier:
                out += "(bezier \(privacy) (pts "
                for p in [shape.start, shape.control1, shape.control2, shape.end] { out += "(xy \(units(p)))" }
                out += ")"
            case .poly:
                out += "(polyline \(privacy) (pts "
                for p in shape.points { out += "(xy \(units(p)))" }
                out += ")"
            }
            write(shape.stroke, to: &out)
            write(shape.fill, to: &out)
            out += ")"
        case .pin(let pin):
            out += "(pin \(pin.type.token) \(pin.shape.token) (at \(units(pin.position.x)) \(units(-pin.position.y)) \(pin.orientation.degrees))"
            out += " (length \(units(pin.length)))"
            if !pin.visible { out += "(hide yes)" }
            out += "(name \(SExpr.quoted(pin.name)) (effects (font (size \(units(pin.nameSize)) \(units(pin.nameSize))))))"
            out += "(number \(SExpr.quoted(pin.number)) (effects (font (size \(units(pin.numberSize)) \(units(pin.numberSize))))))"
            for alternate in pin.alternates where !alternate.name.isEmpty {
                out += "(alternate \(SExpr.quoted(alternate.name)) \(alternate.type.token) \(alternate.shape.token))"
            }
            out += ")"
        case .text(let text):
            out += "(text \(privacy) \(SExpr.quoted(text.text)) (at \(units(text.position.x)) \(units(-text.position.y)) \(Int((text.angle * 10).rounded())))"
            write(text.effects, to: &out)
            out += ")"
        case .textBox(let box):
            out += "(text_box \(privacy) \(SExpr.quoted(box.text))"
            let size = KiCadSymbolPoint(box.end.x - box.start.x, box.end.y - box.start.y)
            out += "(at \(units(box.start.x)) \(units(-box.start.y)) \(String(format: "%.10g", box.angle))) (size \(units(size.x)) \(units(-size.y)))"
            out += " (margins \(units(box.marginLeft)) \(units(box.marginTop)) \(units(box.marginRight)) \(units(box.marginBottom)))"
            write(box.stroke, to: &out)
            write(box.fill, to: &out)
            write(box.effects, to: &out)
            out += ")"
        }
    }
}

// MARK: - The order of a symbol's items

extension KiCadSymbol {
    /// The items in the order KiCad keeps and saves them: shapes, texts, text boxes and pins (KICAD_T's order), each
    /// kind by SCH_ITEM::operator<, items that compare equal staying as they were
    public func sortedItems() -> [Item] {
        items.enumerated().sorted { a, b in
            let c = KiCadSymbol.compare(a.element, b.element)
            return c != 0 ? c < 0 : a.offset < b.offset
        }.map(\.element)
    }

    mutating func sortItems() { items = sortedItems() }

    static func typeOrder(_ item: Item) -> Int {
        switch item.drawing {
        case .shape: return 0
        case .text: return 1
        case .textBox: return 2
        case .pin: return 3
        }
    }

    static func compare(_ a: Item, _ b: Item) -> Int {
        let (ta, tb) = (typeOrder(a), typeOrder(b))
        if ta != tb { return ta - tb }
        // SCH_ITEM::compare
        if a.unit != b.unit { return a.unit - b.unit }
        if a.bodyStyle != b.bodyStyle { return a.bodyStyle - b.bodyStyle }
        if a.isPrivate != b.isPrivate { return a.isPrivate ? 1 : -1 }
        switch (a.drawing, b.drawing) {
        case (.shape(let x), .shape(let y)):
            if x.position.x != y.position.x { return x.position.x - y.position.x }
            if x.position.y != y.position.y { return x.position.y - y.position.y }
            return compare(x, y)
        case (.pin(let x), .pin(let y)):
            // SCH_PIN::compare
            if x.number != y.number { return strNumCmp(x.number, y.number) }
            if x.position.x != y.position.x { return x.position.x - y.position.x }
            if x.position.y != y.position.y { return x.position.y - y.position.y }
            if x.length != y.length { return x.length - y.length }
            if x.orientation != y.orientation { return x.orientation.rawValue - y.orientation.rawValue }
            if x.shape != y.shape { return x.shape.rawValue - y.shape.rawValue }
            if x.type != y.type { return x.type.rawValue - y.type.rawValue }
            if x.visible != y.visible { return (x.visible ? 0 : 1) - (y.visible ? 0 : 1) }
            if x.numberSize != y.numberSize { return x.numberSize - y.numberSize }
            if x.nameSize != y.nameSize { return x.nameSize - y.nameSize }
            if x.alternates.count != y.alternates.count { return x.alternates.count - y.alternates.count }
            for (p, q) in zip(x.alternates, y.alternates) {
                if p.name != q.name { return codeUnitsPrecede(p.name, q.name) ? -1 : 1 }
                if p.type != q.type { return p.type.rawValue - q.type.rawValue }
                if p.shape != q.shape { return p.shape.rawValue - q.shape.rawValue }
            }
            return 0
        case (.text(let x), .text(let y)):
            // SCH_TEXT::compare (its last word, the items' ids, is no order a file keeps)
            if x.position.x != y.position.x { return x.position.x - y.position.x }
            if x.position.y != y.position.y { return x.position.y - y.position.y }
            return 0
        case (.textBox(let x), .textBox(let y)):
            if x.start.x != y.start.x { return x.start.x - y.start.x }
            if x.start.y != y.start.y { return x.start.y - y.start.y }
            if abs(x.end.x - y.end.x) > 2 { return x.end.x - y.end.x }
            if abs(x.end.y - y.end.y) > 2 { return x.end.y - y.end.y }
            return 0
        default:
            return 0
        }
    }

    /// EDA_SHAPE::Compare
    static func compare(_ x: Shape, _ y: Shape) -> Int {
        func e(_ a: Int, _ b: Int) -> Int? { abs(a - b) > 2 ? a - b : nil }
        func point(_ a: KiCadSymbolPoint, _ b: KiCadSymbolPoint) -> Int? { e(a.x, b.x) ?? e(a.y, b.y) }
        // a polyline's start and end are not its points: KiCad leaves them at the origin
        let (xs, xe) = x.kind == .poly ? (KiCadSymbolPoint.zero, KiCadSymbolPoint.zero) : (x.start, x.end)
        let (ys, ye) = y.kind == .poly ? (KiCadSymbolPoint.zero, KiCadSymbolPoint.zero) : (y.start, y.end)
        if let c = point(xs, ys) ?? point(xe, ye) { return c }
        if x.kind != y.kind { return x.kind.rawValue - y.kind.rawValue }
        switch x.kind {
        case .rectangle:
            if x.cornerRadius != y.cornerRadius { return x.cornerRadius - y.cornerRadius }
        case .arc:
            if let c = point(x.arcMid, y.arcMid) { return c }
        case .bezier:
            if let c = point(x.control1, y.control1) ?? point(x.control2, y.control2) { return c }
        case .poly:
            if x.points.count != y.points.count { return x.points.count - y.points.count }
            for (p, q) in zip(x.points, y.points) {
                if let c = point(p, q) { return c }
            }
        case .circle:
            break
        }
        if let c = e(x.stroke.width, y.stroke.width) { return c }
        if x.stroke.style != y.stroke.style { return x.stroke.style.rawValue - y.stroke.style.rawValue }
        if x.fill.type != y.fill.type { return x.fill.type.rawValue - y.fill.type.rawValue }
        return 0
    }

    /// StrNumCmp: strings compared with their runs of digits as numbers
    public static func strNumCmp(_ a: String, _ b: String, ignoreCase: Bool = false) -> Int {
        let (s1, s2) = (Array(a.unicodeScalars), Array(b.unicodeScalars))
        var (i, j) = (0, 0)
        func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }
        while i < s1.count && j < s2.count {
            var (c1, c2) = (s1[i].value, s2[j].value)
            if isDigit(s1[i]) && isDigit(s2[j]) {
                var (n1, n2) = (0, 0)
                repeat { n1 = n1 &* 10 &+ Int(s1[i].value) - 48; i += 1 } while i < s1.count && isDigit(s1[i])
                repeat { n2 = n2 &* 10 &+ Int(s2[j].value) - 48; j += 1 } while j < s2.count && isDigit(s2[j])
                if n1 < n2 { return -1 }
                if n1 > n2 { return 1 }
                c1 = i < s1.count ? s1[i].value : 0
                c2 = j < s2.count ? s2[j].value : 0
            }
            if ignoreCase {
                let (u1, u2) = (upper(c1), upper(c2))
                if u1 != u2 { return u1 < u2 ? -1 : 1 }
            } else {
                if c1 < c2 { return -1 }
                if c1 > c2 { return 1 }
            }
            if i < s1.count { i += 1 }
            if j < s2.count { j += 1 }
        }
        if i == s1.count && j != s2.count { return -1 }
        if i != s1.count && j == s2.count { return 1 }
        return 0
    }

    static func upper(_ c: UInt32) -> UInt32 { c >= 97 && c <= 122 ? c - 32 : c }
}

// MARK: - Embedding

/// A symbol in a document: as the text KiCad would write for it, as KiCad's schematics embed their symbols
extension KiCadSymbol: Codable {
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        try self.init(try SExpr.parse(text))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(compactText)
    }
}
