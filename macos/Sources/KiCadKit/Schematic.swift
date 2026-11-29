// SPDX-License-Identifier: GPL-3.0-or-later
//
// A KiCad schematic: a sheet's symbols, wires, junctions, labels, no-connect flags and sub-sheets, held as KiCad's
// SCH_SCREEN holds them and written as KiCad's own writer writes them, so that a schematic JSpice exports is, byte for
// byte, the file KiCad saves when it has read it. Follows KiCad 10.0.8:
//   eeschema/sch_io/kicad_sexpr/sch_io_kicad_sexpr.cpp (Format, saveSymbol, saveField, saveSheet, saveJunction,
//     saveNoConnect, saveLine, saveText, saveInstances), sch_io_kicad_sexpr_lib_cache.cpp (SaveSymbol),
//   eeschema/sch_symbol.cpp (SetOrientation, GetOrientation, UpdatePins), libs/kimath/src/transform.cpp,
//   common/page_info.cpp (PAGE_INFO::Format), common/title_block.cpp (TITLE_BLOCK::Format),
//   common/eda_text.cpp (EDA_TEXT::Format), include/core/typeinfo.h (the order of a sheet's items)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

/// One sheet of a KiCad schematic (a .kicad_sch file): KiCad's SCH_SCREEN. Lengths are KiCad's schematic internal
/// units (1/10000 mm), y downwards.
public struct KiCadSchematic: Hashable, Sendable {
    /// SEXPR_SCHEMATIC_FILE_VERSION of KiCad 10.0.8
    public static let fileVersion = 20260306

    /// A symbol's place on the sheet: KiCad's TRANSFORM (x' = x1·x + y1·y, y' = x2·x + y2·y)
    public struct Transform: Hashable, Sendable {
        public var x1 = 1, y1 = 0, x2 = 0, y2 = 1

        public init() {}
        public init(x1: Int, y1: Int, x2: Int, y2: Int) { (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2) }

        /// A turn of 0, 90, 180 or 270 degrees (counter-clockwise on the sheet), then a mirror about the x axis or the y
        /// axis: SCH_SYMBOL::SetOrientation, as KiCad's parser applies a file's angle and mirror
        public init(angle: Int, mirrorX: Bool = false, mirrorY: Bool = false) {
            self.init()
            let counterClockwise = Transform(x1: 0, y1: 1, x2: -1, y2: 0), clockwise = Transform(x1: 0, y1: -1, x2: 1, y2: 0)
            switch ((angle % 360) + 360) % 360 {
            case 90: apply(counterClockwise)
            case 180: apply(counterClockwise); apply(counterClockwise)
            case 270: apply(clockwise)
            default: break
            }
            if mirrorX { apply(Transform(x1: 1, y1: 0, x2: 0, y2: -1)) }
            if mirrorY { apply(Transform(x1: -1, y1: 0, x2: 0, y2: 1)) }
        }

        mutating func apply(_ t: Transform) {
            self = Transform(x1: x1 * t.x1 + x2 * t.y1, y1: y1 * t.x1 + y2 * t.y1, x2: x1 * t.x2 + x2 * t.y2, y2: y1 * t.x2 + y2 * t.y2)
        }

        public func callAsFunction(_ p: KiCadSymbolPoint) -> KiCadSymbolPoint {
            KiCadSymbolPoint(x1 * p.x + y1 * p.y, x2 * p.x + y2 * p.y)
        }

        /// The angle and mirror KiCad writes for the transform (SCH_SYMBOL::GetOrientation: the first of its list that
        /// gives it)
        public var orientation: (angle: Int, mirrorX: Bool, mirrorY: Bool) {
            let candidates: [(Int, Bool, Bool)] = [(0, false, false), (90, false, false), (180, false, false), (270, false, false),
                                                   (0, true, false), (90, true, false), (270, true, false), (0, false, true),
                                                   (90, false, true), (180, false, true), (270, false, true)]
            for (angle, mx, my) in candidates where Transform(angle: angle, mirrorX: mx, mirrorY: my) == self { return (angle, mx, my) }
            return (0, false, false)
        }
    }

    public struct TitleBlock: Hashable, Sendable {
        public var title = ""
        public var date = ""
        public var revision = ""
        public var company = ""
        /// Comments 1 to 9
        public var comments: [String] = []

        public init(title: String = "", date: String = "", revision: String = "", company: String = "", comments: [String] = []) {
            (self.title, self.date, self.revision, self.company, self.comments) = (title, date, revision, company, comments)
        }

        public var isEmpty: Bool { title.isEmpty && date.isEmpty && revision.isEmpty && company.isEmpty && comments.allSatisfy(\.isEmpty) }
    }

    /// A symbol of the sheet's own copy of the libraries (lib_symbols), under the name the sheet's symbols use it by
    /// ("Device:R")
    public struct LibSymbol: Hashable, Sendable {
        public var name: String
        public var symbol: KiCadSymbol

        public init(name: String, symbol: KiCadSymbol) { (self.name, self.symbol) = (name, symbol) }
    }

    /// A symbol's reference and unit on one sheet path of a project
    public struct SymbolInstance: Hashable, Sendable {
        public var project: String
        /// "/root-uuid/sheet-uuid…"
        public var path: String
        public var reference: String
        public var unit: Int

        public init(project: String = "", path: String, reference: String, unit: Int) {
            (self.project, self.path, self.reference, self.unit) = (project, path, reference, unit)
        }
    }

    public struct SymbolPin: Hashable, Sendable {
        public var number: String
        public var uuid: String
        public var alternate: String?

        public init(number: String, uuid: String, alternate: String? = nil) { (self.number, self.uuid, self.alternate) = (number, uuid, alternate) }
    }

    /// A placed symbol: KiCad's SCH_SYMBOL
    public struct Symbol: Hashable, Sendable {
        /// The symbol's name in the libraries, "Library:Name"
        public var libID: String
        /// The name of its copy in the sheet's lib_symbols, where not `libID`
        public var libName: String?
        public var position = KiCadSymbolPoint.zero
        public var transform = Transform()
        public var unit = 1
        public var bodyStyle = 1
        public var excludedFromSim = false
        public var excludedFromBOM = false
        public var excludedFromBoard = false
        public var excludedFromPositionFiles = false
        public var doNotPopulate = false
        public var fieldsAutoplaced = false
        public var uuid: String
        /// Reference, Value, Footprint, Datasheet, Description, then the rest; positions are the sheet's
        public var fields: [KiCadSymbol.Field] = []
        /// The pins of every unit, in the library symbol's order
        public var pins: [SymbolPin] = []
        public var instances: [SymbolInstance] = []

        public init(libID: String, uuid: String) { (self.libID, self.uuid) = (libID, uuid) }

        public func field(_ name: String) -> String { fields.first { $0.name == name }?.text ?? "" }
    }

    public struct Wire: Hashable, Sendable {
        public var start: KiCadSymbolPoint
        public var end: KiCadSymbolPoint
        public var uuid: String

        public init(start: KiCadSymbolPoint, end: KiCadSymbolPoint, uuid: String) { (self.start, self.end, self.uuid) = (start, end, uuid) }
    }

    public struct Junction: Hashable, Sendable {
        public var position: KiCadSymbolPoint
        public var uuid: String

        public init(position: KiCadSymbolPoint, uuid: String) { (self.position, self.uuid) = (position, uuid) }
    }

    public struct NoConnect: Hashable, Sendable {
        public var position: KiCadSymbolPoint
        public var uuid: String

        public init(position: KiCadSymbolPoint, uuid: String) { (self.position, self.uuid) = (position, uuid) }
    }

    public enum LabelKind: Int, Hashable, Sendable { case local, global, hierarchical }

    /// The shape of a global or hierarchical label, or of a sheet's pin: KiCad's LABEL_FLAG_SHAPE
    public enum LabelShape: String, Hashable, Sendable {
        case input, output, bidirectional, triState = "tri_state", passive
    }

    /// Which way a label's text runs from its point: KiCad's SPIN_STYLE
    public enum Spin: Int, Hashable, Sendable {
        case left, up, right, bottom

        /// The angle a file gives (0 right, 90 up, 180 left, 270 down)
        public var angle: Int {
            switch self {
            case .right: return 0
            case .up: return 90
            case .left: return 180
            case .bottom: return 270
            }
        }
    }

    public struct Label: Hashable, Sendable {
        public var kind: LabelKind
        public var text: String
        public var position: KiCadSymbolPoint
        public var spin = Spin.right
        public var shape = LabelShape.input
        public var uuid: String

        public init(kind: LabelKind, text: String, position: KiCadSymbolPoint, uuid: String) {
            (self.kind, self.text, self.position, self.uuid) = (kind, text, position, uuid)
        }
    }

    /// A note on the sheet: KiCad's SCH_TEXT
    public struct Text: Hashable, Sendable {
        public var text: String
        public var position: KiCadSymbolPoint
        public var uuid: String

        public init(text: String, position: KiCadSymbolPoint, uuid: String) { (self.text, self.position, self.uuid) = (text, position, uuid) }
    }

    public enum Side: Int, Hashable, Sendable { case left, right, top, bottom }

    public struct SheetPin: Hashable, Sendable {
        public var name: String
        public var shape = LabelShape.passive
        public var position: KiCadSymbolPoint
        public var side: Side
        public var uuid: String

        public init(name: String, position: KiCadSymbolPoint, side: Side, uuid: String) {
            (self.name, self.position, self.side, self.uuid) = (name, position, side, uuid)
        }
    }

    public struct SheetInstance: Hashable, Sendable {
        public var project: String
        public var path: String
        public var page: String

        public init(project: String = "", path: String, page: String) { (self.project, self.path, self.page) = (project, path, page) }
    }

    /// A sub-sheet drawn on this one: KiCad's SCH_SHEET
    public struct Sheet: Hashable, Sendable {
        public var position: KiCadSymbolPoint
        public var size: KiCadSymbolPoint
        public var uuid: String
        public var name: String
        /// The sub-sheet's file, relative to this one's
        public var file: String
        public var pins: [SheetPin] = []
        public var instances: [SheetInstance] = []
        public var excludedFromSim = false
        public var excludedFromBOM = false
        public var excludedFromBoard = false
        public var doNotPopulate = false

        public init(position: KiCadSymbolPoint, size: KiCadSymbolPoint, uuid: String, name: String, file: String) {
            (self.position, self.size, self.uuid, self.name, self.file) = (position, size, uuid, name, file)
        }
    }

    public var uuid: String
    /// "A4", "A3", "USLetter"…, or "User" with `customSize`
    public var paper = "A4"
    public var portrait = false
    /// A "User" page's width and height in millimetres
    public var customSize: (width: Double, height: Double)? {
        get { customWidth.map { ($0, customHeight ?? 0) } }
        set { (customWidth, customHeight) = (newValue?.width, newValue?.height) }
    }
    var customWidth: Double?
    var customHeight: Double?
    public var titleBlock = TitleBlock()
    public var libSymbols: [LibSymbol] = []
    public var texts: [Text] = []
    public var junctions: [Junction] = []
    public var noConnects: [NoConnect] = []
    public var wires: [Wire] = []
    public var labels: [Label] = []
    public var symbols: [Symbol] = []
    public var sheets: [Sheet] = []
    /// The page number of a project's root sheet (nil for a sub-sheet's file, whose page its parent's sheet gives)
    public var rootPage: String? = "1"

    public init(uuid: String) { self.uuid = uuid }

    public func libSymbol(of symbol: Symbol) -> KiCadSymbol? {
        let name = symbol.libName ?? symbol.libID
        return libSymbols.first { $0.name == name }?.symbol
    }

    /// Standard page sizes in millimetres, landscape (common/page_info.cpp)
    public static let pageSizes: [String: (width: Double, height: Double)] = [
        "A5": (210, 148), "A4": (297, 210), "A3": (420, 297), "A2": (594, 420), "A1": (841, 594), "A0": (1189, 841),
        "A": (279.4, 215.9), "B": (431.8, 279.4), "C": (558.8, 431.8), "D": (863.6, 558.8), "E": (1117.6, 863.6),
        "USLetter": (279.4, 215.9), "USLegal": (355.6, 215.9), "USLedger": (431.8, 279.4),
    ]

    /// The page's width and height in millimetres
    public var pageSize: (width: Double, height: Double) {
        if paper == "User", let customSize { return customSize }
        let size = KiCadSchematic.pageSizes[paper] ?? (297, 210)
        return portrait ? (size.height, size.width) : size
    }
}

// MARK: - Where a symbol's pins are

extension KiCadSchematic.Symbol {
    /// The point of the sheet a point of the library symbol is at
    public func place(_ point: KiCadSymbolPoint) -> KiCadSymbolPoint {
        let p = transform(point)
        return KiCadSymbolPoint(p.x + position.x, p.y + position.y)
    }
}

// MARK: - Writing

extension KiCadSchematic {
    /// The sheet as KiCad writes it. `project` is the name of the project the file is part of (its .kicad_pro's name),
    /// which KiCad gives every instance of the project on saving.
    public func text(project: String? = nil, generatorVersion: String = "10.0") -> String {
        func xy(_ p: KiCadSymbolPoint) -> String { KiCadSymbol.units(p.x) + " " + KiCadSymbol.units(p.y) }
        var out = "(kicad_sch (version \(KiCadSchematic.fileVersion)) (generator \"eeschema\") (generator_version \(SExpr.quoted(generatorVersion)))"
        out += "(uuid \(SExpr.quoted(uuid)))"
        out += "(paper \(SExpr.quoted(paper))"
        if paper == "User", let customSize { out += " \(KiCadSymbol.double(customSize.width)) \(KiCadSymbol.double(customSize.height))" }
        if paper != "User" && portrait { out += " portrait" }
        out += ")"
        if !titleBlock.isEmpty {
            out += "(title_block"
            if !titleBlock.title.isEmpty { out += "(title \(SExpr.quoted(titleBlock.title)))" }
            if !titleBlock.date.isEmpty { out += "(date \(SExpr.quoted(titleBlock.date)))" }
            if !titleBlock.revision.isEmpty { out += "(rev \(SExpr.quoted(titleBlock.revision)))" }
            if !titleBlock.company.isEmpty { out += "(company \(SExpr.quoted(titleBlock.company)))" }
            for (k, comment) in titleBlock.comments.prefix(9).enumerated() where !comment.isEmpty {
                out += "(comment \(k + 1) \(SExpr.quoted(comment)))"
            }
            out += ")"
        }
        // the sheet's copy of the libraries, by name (a std::map's order)
        out += "(lib_symbols"
        for entry in libSymbols.sorted(by: { KiCadSymbol.codeUnitsPrecede($0.name, $1.name) }) {
            var symbol = entry.symbol
            // a library's name is no part of the names of a symbol's units (SaveSymbol with a library item name)
            let unitName = symbol.name
            symbol.name = entry.name
            symbol.write(to: &out, unitName: unitName)
        }
        out += ")"
        // the items by type, then by id (SCH_IO_KICAD_SEXPR::Format's multiset)
        func ordered<T>(_ items: [T], _ id: KeyPath<T, String>) -> [T] { items.sorted { $0[keyPath: id] < $1[keyPath: id] } }
        func effects() -> String { "(effects (font (size 1.27 1.27)))" }
        for text in ordered(texts, \.uuid) {
            out += "(text \(SExpr.quoted(text.text)) (exclude_from_sim no) (at \(xy(text.position)) 0)"
            out += effects() + "(uuid \(SExpr.quoted(text.uuid))))"
        }
        for junction in ordered(junctions, \.uuid) {
            out += "(junction (at \(xy(junction.position))) (diameter 0) (color 0 0 0 0) (uuid \(SExpr.quoted(junction.uuid))))"
        }
        for flag in ordered(noConnects, \.uuid) {
            out += "(no_connect (at \(xy(flag.position))) (uuid \(SExpr.quoted(flag.uuid))))"
        }
        for wire in ordered(wires, \.uuid) {
            out += "(wire (pts (xy \(xy(wire.start))) (xy \(xy(wire.end)))) (stroke (width 0) (type default)) (uuid \(SExpr.quoted(wire.uuid))))"
        }
        for kind in [LabelKind.local, .global, .hierarchical] {
            for label in ordered(labels.filter { $0.kind == kind }, \.uuid) {
                out += "(\(kind == .local ? "label" : kind == .global ? "global_label" : "hierarchical_label") \(SExpr.quoted(label.text))"
                if kind != .local { out += "(shape \(label.shape.rawValue))" }
                out += "(at \(xy(label.position)) \(label.spin.angle))"
                // the text is justified by the way it runs (SCH_LABEL_BASE::SetSpinStyle)
                let (horizontal, vertical): (String, String)
                switch (kind, label.spin) {
                case (.local, .right), (.local, .up): (horizontal, vertical) = (" left", " bottom")
                case (.local, _): (horizontal, vertical) = (" right", " bottom")
                case (_, .right), (_, .up): (horizontal, vertical) = (" left", "")
                default: (horizontal, vertical) = (" right", "")
                }
                out += "(effects (font (size 1.27 1.27)) (justify\(horizontal)\(vertical)))"
                out += "(uuid \(SExpr.quoted(label.uuid)))"
                if kind == .global {
                    // every global label has the field its sheet references are shown in
                    out += "(property \"Intersheetrefs\" \"${INTERSHEET_REFS}\" (at \(xy(label.position)) 0) (hide yes) (show_name no) (do_not_autoplace no)"
                    out += "(effects (font (size 1.27 1.27))))"
                }
                out += ")"
            }
        }
        for symbol in ordered(symbols, \.uuid) {
            let orientation = symbol.transform.orientation
            out += "(symbol"
            if let libName = symbol.libName, libName != symbol.libID { out += "(lib_name \(SExpr.quoted(libName)))" }
            out += "(lib_id \(SExpr.quoted(symbol.libID))) (at \(xy(symbol.position)) \(orientation.angle))"
            if orientation.mirrorX || orientation.mirrorY { out += "(mirror \(orientation.mirrorX ? "x" : "") \(orientation.mirrorY ? "y" : ""))" }
            // the unit of the first sheet path the screen is on
            out += "(unit \(symbol.unit))(body_style \(symbol.bodyStyle))"
            out += KiCadSymbol.bool("exclude_from_sim", symbol.excludedFromSim)
            out += KiCadSymbol.bool("in_bom", !symbol.excludedFromBOM)
            out += KiCadSymbol.bool("on_board", !symbol.excludedFromBoard)
            out += KiCadSymbol.bool("in_pos_files", !symbol.excludedFromPositionFiles)
            out += KiCadSymbol.bool("dnp", symbol.doNotPopulate)
            if symbol.fieldsAutoplaced { out += "(fields_autoplaced yes)" }
            out += "(uuid \(SExpr.quoted(symbol.uuid)))"
            for field in symbol.fields { KiCadSchematic.write(field, to: &out) }
            for pin in symbol.pins {
                out += "(pin \(SExpr.quoted(pin.number)) (uuid \(SExpr.quoted(pin.uuid)))"
                if let alternate = pin.alternate, !alternate.isEmpty { out += "(alternate \(SExpr.quoted(alternate)))" }
                out += ")"
            }
            if !symbol.instances.isEmpty {
                out += "(instances"
                // by project (the root sheet's id, a std::map's order), each project's by path
                let roots = Dictionary(grouping: symbol.instances, by: { String($0.path.split(separator: "/").first ?? "") })
                for root in roots.keys.sorted() {
                    let instances = (roots[root] ?? []).sorted { $0.path < $1.path }
                    out += "(project \(SExpr.quoted(project ?? instances[0].project))"
                    for instance in instances {
                        out += "(path \(SExpr.quoted(instance.path)) (reference \(SExpr.quoted(instance.reference))) (unit \(instance.unit)))"
                    }
                    out += ")"
                }
                out += ")"
            }
            out += ")"
        }
        for sheet in ordered(sheets, \.uuid) {
            out += "(sheet (at \(xy(sheet.position))) (size \(xy(sheet.size)))"
            out += KiCadSymbol.bool("exclude_from_sim", sheet.excludedFromSim)
            out += KiCadSymbol.bool("in_bom", !sheet.excludedFromBOM)
            out += KiCadSymbol.bool("on_board", !sheet.excludedFromBoard)
            out += KiCadSymbol.bool("dnp", sheet.doNotPopulate)
            out += "(stroke (width 0.1524) (type solid)) (fill (color 0 0 0 0))"
            out += "(uuid \(SExpr.quoted(sheet.uuid)))"
            // the sheet's name above its top left corner and its file below its bottom left one, as KiCad places them
            // (SCH_SHEET::AutoplaceFields)
            var name = KiCadSymbol.Field(name: "Sheetname", text: sheet.name)
            name.position = KiCadSymbolPoint(sheet.position.x, sheet.position.y - 7116)
            (name.effects.horizontal, name.effects.vertical) = (.left, .bottom)
            var file = KiCadSymbol.Field(name: "Sheetfile", text: sheet.file)
            file.position = KiCadSymbolPoint(sheet.position.x, sheet.position.y + sheet.size.y + 5846)
            (file.effects.horizontal, file.effects.vertical) = (.left, .top)
            KiCadSchematic.write(name, to: &out)
            KiCadSchematic.write(file, to: &out)
            for pin in sheet.pins {
                let angle: Int
                switch pin.side {
                case .left: angle = 180
                case .right: angle = 0
                case .top: angle = 90
                case .bottom: angle = 270
                }
                out += "(pin \(SExpr.quoted(pin.name)) \(pin.shape.rawValue) (at \(xy(pin.position)) \(angle)) (uuid \(SExpr.quoted(pin.uuid)))"
                out += "(effects (font (size 1.27 1.27)) (justify \(pin.side == .right || pin.side == .top ? "right" : "left"))))"
            }
            if !sheet.instances.isEmpty {
                out += "(instances"
                var last: String?
                for (k, instance) in sheet.instances.enumerated() {
                    let root = String(instance.path.split(separator: "/").first ?? "")
                    if root != last {
                        out += "(project \(SExpr.quoted(project ?? instance.project))"
                        last = root
                    }
                    out += "(path \(SExpr.quoted(instance.path)) (page \(SExpr.quoted(instance.page))))"
                    let next = k + 1 < sheet.instances.count ? String(sheet.instances[k + 1].path.split(separator: "/").first ?? "") : nil
                    if next != root { out += ")" }
                }
                out += ")"
            }
            out += ")"
        }
        if let rootPage {
            out += "(sheet_instances (path \"/\" (page \(SExpr.quoted(rootPage)))))"
            // (KiCad writes a schematic's embedded fonts with the root sheet of a schematic that has no project file)
            if project == nil { out += "(embedded_fonts no)" }
        }
        out += ")"
        return SExpr.prettify(out)
    }

    /// A field of a placed symbol or a sheet (SCH_IO_KICAD_SEXPR::saveField; a sheet's y runs downwards, as the file's)
    static func write(_ field: KiCadSymbol.Field, to out: inout String) {
        out += "(property \(field.isPrivate ? "private" : "") \(SExpr.quoted(field.name)) \(SExpr.quoted(field.text)) "
        out += "(at \(KiCadSymbol.units(field.position.x)) \(KiCadSymbol.units(field.position.y)) \(String(format: "%g", field.angle)))"
        if !field.visible { out += "(hide yes)" }
        out += KiCadSymbol.bool("show_name", field.showName)
        out += KiCadSymbol.bool("do_not_autoplace", !field.canAutoplace)
        KiCadSymbol.write(field.effects, to: &out)
        out += ")"
    }
}

// MARK: - A project's sheets

/// A schematic of one or more sheets: the root sheet's file and the files of the sheets under it, by their names as
/// the sheets that show them give them (KiCad's SCHEMATIC with its hierarchy)
public struct KiCadSchematicProject: Hashable, Sendable {
    /// The project's name: the root file's, without its extension
    public var name: String
    public var root: KiCadSchematic
    /// The sub-sheets' files by name ("amplifier.kicad_sch"), each once however many sheets show it
    public var sheets: [String: KiCadSchematic] = [:]

    public init(name: String, root: KiCadSchematic, sheets: [String: KiCadSchematic] = [:]) {
        (self.name, self.root, self.sheets) = (name, root, sheets)
    }

    /// The root sheet's file name
    public var rootFile: String { name + ".kicad_sch" }

    /// The files as KiCad writes them, by name
    public func files() -> [String: String] {
        var files = [rootFile: root.text(project: name)]
        for (file, sheet) in sheets { files[file] = sheet.text(project: name) }
        return files
    }

    /// Writes the project's schematic files into `folder`, with a project file (by which KiCad knows the project's
    /// name, which every instance in the files carries) where there is none yet; returns the root sheet's file
    @discardableResult
    public func write(to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let projectFile = folder.appendingPathComponent(name + ".kicad_pro")
        if !FileManager.default.fileExists(atPath: projectFile.path) {
            try KiCadProject.projectFile(name: name).write(to: projectFile, atomically: true, encoding: .utf8)
        }
        for (file, text) in files() {
            try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return folder.appendingPathComponent(rootFile)
    }
}
