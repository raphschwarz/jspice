import SwiftUI
import AppKit
import KiCadKit
import KiCadRouter

/// The footprint editor, as KiCad's Footprint Editor works (KiCadRouter's FootprintEditor): a footprint of KiCad's
/// libraries, or one of the board's (Edit Footprint), on a board of its own, its pads placed and renumbered, its
/// drawings and texts drawn, its items moved, turned and deleted, its pads' and its own properties set, checked as
/// KiCad's footprint checker checks it, and saved into its library as KiCad writes it, as another footprint, or back
/// onto the board (Update Footprint on Board). The board's footprints are updated from their libraries with Update
/// from Library (KiCad's Update Footprints from Library).
@MainActor
final class PCBFootprintEditorModel: ObservableObject, Identifiable {
    enum Tool: String, CaseIterable, Identifiable {
        case select, pad, line, rectangle, circle, text, renumber
        var id: String { rawValue }

        var title: String {
            switch self {
            case .select: return "Select"
            case .pad: return "Pad"
            case .line: return "Line"
            case .rectangle: return "Rectangle"
            case .circle: return "Circle"
            case .text: return "Text"
            case .renumber: return "Renumber"
            }
        }

        var symbol: String {
            switch self {
            case .select: return "cursorarrow"
            case .pad: return "circle.circle"
            case .line: return "line.diagonal"
            case .rectangle: return "rectangle"
            case .circle: return "circle"
            case .text: return "textformat"
            case .renumber: return "number"
            }
        }
    }

    /// The footprint being edited (none yet: one is to be opened from a library)
    @Published private(set) var editor: FootprintEditor?
    @Published private(set) var picture = KiCadBoardPicture()
    @Published var selection: Set<String> = []
    @Published var tool = Tool.select {
        didSet { finishTool() }
    }
    @Published var layer = "F.SilkS"
    @Published var textToPlace = "Text"
    @Published var renumberStart = 1
    @Published var renumberStep = 1
    @Published var renumberPrefix = ""
    @Published var message: String?
    @Published var violations: [FootprintChecks.Violation]?
    @Published var query = ""
    @Published private(set) var matches: [String] = []
    /// A shape's first point, while its second is to be clicked
    @Published private(set) var started: KiCadPoint?
    @Published var saveAsLibrary = ""
    @Published var saveAsName = ""

    let library: KiCadFootprintLibrary?
    weak var editing: PCBEditing?
    /// What the Renumber Pads tool has been told of the pointer since it started (its run, one change)
    private var renumbering: [FootprintEditor.PadEnumerationEvent] = []

    static let layers = ["F.Cu", "B.Cu", "F.SilkS", "B.SilkS", "F.Fab", "B.Fab", "F.CrtYd", "B.CrtYd", "F.Mask", "B.Mask",
                         "F.Paste", "B.Paste", "Dwgs.User", "Cmts.User", "Edge.Cuts"]
    /// The grid points are put on (the footprint editor's 0.05 mm)
    static let grid = 0.05

    init(editor: FootprintEditor?, library: KiCadFootprintLibrary?, editing: PCBEditing?) {
        self.editor = editor
        self.library = library
        self.editing = editing
        saveAsLibrary = library?.libraries.keys.sorted().first ?? ""
        refresh()
    }

    var title: String {
        guard let editor else { return "Footprint Editor" }
        return editor.link != nil ? "\(editor.name) (from the board)" : editor.libID
    }

    func refresh() {
        guard let editor else { return }
        picture = KiCadBoardPicture(editor.board)
        let box = picture.bounds
        if box.width < 1 || box.height < 1 { picture.bounds = KiCadBox(minX: -5, minY: -5, maxX: 5, maxY: 5) }
        saveAsName = editor.name
        objectWillChange.send()
    }

    static func snapped(_ p: KiCadPoint) -> KiCadPoint {
        KiCadPoint((p.x / grid).rounded() * grid, (p.y / grid).rounded() * grid)
    }

    // MARK: - Opening

    func search() {
        let q = query
        matches = library?.search(q, limit: 40) ?? []
    }

    /// A footprint of the libraries opened (LoadFootprintFromLibrary)
    func open(_ libID: String) {
        guard let library else { return }
        do {
            editor = FootprintEditor(library: try library.footprint(libID), libID: libID)
            selection = []
            violations = nil
            message = nil
            refresh()
        } catch {
            message = "\(error)"
        }
    }

    // MARK: - Tools

    private func finishTool() {
        started = nil
        renumbering = []
        renumberChanged = false
        dragging = false
    }

    func click(at point: KiCadPoint, slop: Double, extending: Bool) {
        guard let editor else { return }
        let p = Self.snapped(point)
        switch tool {
        case .select:
            if let id = editor.item(at: point, slop: slop) {
                if extending { selection.formSymmetricDifference([id]) } else { selection = [id] }
            } else if !extending {
                selection = []
            }
        case .pad:
            selection = [editor.placePad(at: p)]
        case .line, .rectangle, .circle:
            guard let start = started else {
                started = p
                return
            }
            started = nil
            let kind: BoardShape.Kind = tool == .line ? .segment : tool == .rectangle ? .rectangle : .circle
            var shape = BoardShape(kind: kind, layer: layer, width: editor.lineWidths.width(layer))
            shape.start = IPoint(Int((start.x * 1e6).rounded()), Int((start.y * 1e6).rounded()))
            shape.end = IPoint(Int((p.x * 1e6).rounded()), Int((p.y * 1e6).rounded()))
            guard shape.start != shape.end else { return }
            selection = [editor.addShape(shape)]
        case .text:
            selection = [editor.addText(textToPlace, at: p, layer: layer)]
        case .renumber:
            // (EnumeratePads: the pointer moved there, then clicked)
            let p = BoardEditing.nm(point)
            // (the collector's five pixels, of the slop's four)
            renumber([.motion(p), .click(p)], slop: slop * 5 / 4)
            return
        }
        refresh()
    }

    /// The Renumber Pads tool told of the pointer's `events` (EnumeratePads: the pads under a click or a drag each
    /// given the next number, one clicked again given back the one it had), the whole run one change, the pads it
    /// renumbered selected; `slop` (mm) the five pixels KiCad's collector finds pads within
    func renumber(_ events: [FootprintEditor.PadEnumerationEvent], slop: Double) {
        guard let editor else { return }
        // (the run so far taken back, and made again with these events too: one change)
        if renumberChanged { editor.undo() }
        renumbering += events
        renumberChanged = editor.enumeratePads(renumbering, start: renumberStart, step: renumberStep, prefix: renumberPrefix,
                                               accuracy: Int((slop * 1e6).rounded()), activeLayer: layer)
        selection = Set(editor.renumberedPads)
        refresh()
    }

    /// A drag of the Renumber Pads tool: pressed at `start`, held past the drag threshold to `point` (mm)
    func renumberDrag(from start: KiCadPoint, to point: KiCadPoint, ended: Bool, slop: Double) {
        let p = BoardEditing.nm(point)
        var events: [FootprintEditor.PadEnumerationEvent] = []
        if !dragging {
            let s = BoardEditing.nm(start)
            events += [.motion(s), .down(s)]
            dragging = true
        }
        events.append(ended ? .up(p) : .drag(p))
        if ended { dragging = false }
        renumber(events, slop: slop)
    }

    private var dragging = false
    private var renumberChanged = false

    func moveSelection(by delta: KiCadPoint) {
        guard let editor, !selection.isEmpty else { return }
        let d = Self.snapped(delta)
        guard d != .zero else { return }
        editor.move(Array(selection), by: d)
        refresh()
    }

    /// The selection turned 90° counterclockwise about the first item's place (EDIT_TOOL's Rotate, R)
    func rotateSelection() {
        guard let editor, let first = selection.sorted().first, let node = editor.item(first) else { return }
        let at = node["at"] ?? node["start"] ?? node["center"]
        let c = KiCadPoint(at?.number(at: 0) ?? 0, at?.number(at: 1) ?? 0)
        editor.rotate(Array(selection), about: c, degrees: 90)
        refresh()
    }

    func deleteSelection() {
        guard let editor, !selection.isEmpty else { return }
        editor.delete(Array(selection))
        selection = []
        refresh()
    }

    func duplicateSelection() {
        guard let editor, !selection.isEmpty else { return }
        selection = Set(editor.duplicate(Array(selection), by: KiCadPoint(1, 1)))
        refresh()
    }

    func undo() { finishTool(); editor?.undo(); selection = []; refresh() }
    func redo() { finishTool(); editor?.redo(); selection = []; refresh() }

    func check() {
        violations = editor?.check()
    }

    // MARK: - Properties

    /// The pad selected, if one is alone
    var selectedPad: String? {
        guard selection.count == 1, let id = selection.first, editor?.padNumbers[id] != nil else { return nil }
        return id
    }

    func setPad(_ id: String, _ p: PadProperties) {
        guard let editor else { return }
        if !editor.setPadProperties(id, p) { message = "The pad's properties were not taken." }
        refresh()
    }

    func setLibraryProperties(name: String, description: String, keywords: String) {
        editor?.setLibraryProperties(name: name, description: description, keywords: keywords)
        refresh()
    }

    func setField(_ name: String, _ text: String) {
        guard let editor, var p = editor.footprintProperties, let i = p.fields.firstIndex(where: { $0.name == name }) else { return }
        p.fields[i].text = text
        editor.setFootprintProperties(p)
        refresh()
    }

    // MARK: - Saving

    /// Save: a board's footprint back onto the board (Update Footprint on Board), else into its library
    func save() {
        guard let editor else { return }
        if editor.link != nil {
            guard let editing else { return }
            Task {
                let done = await editing.place { session in session.updateFootprint(from: editor) }
                message = done ? "The board's footprint was updated." : "The footprint is no longer on the board."
            }
            return
        }
        guard let library else { return }
        do {
            try editor.save(in: library)
            message = "Saved \(editor.libID)."
        } catch {
            message = "\(error)"
        }
        refresh()
    }

    /// Save As: into `saveAsLibrary` as `saveAsName`
    func saveAs() {
        guard let editor, let library else { return }
        do {
            try editor.saveAs(library: saveAsLibrary, name: saveAsName, in: library)
            message = "Footprint '\(editor.name)' added to '\(saveAsLibrary)'."
        } catch {
            message = "\(error)"
        }
        refresh()
    }
}

extension PCBEditing {
    /// The footprint editor opened on the board's footprint `uuid` (Edit Footprint: LoadFootprintFromBoard)
    func footprintEditor(for uuid: String) async -> PCBFootprintEditorModel? {
        if !isReady { await prepareNow() }
        let editor = await withSession { session in FootprintEditor(board: session.board.copy(), footprint: uuid) }
        let library = await controller?.footprintLibrary()
        guard let editor else { return nil }
        return PCBFootprintEditorModel(editor: editor, library: library, editing: self)
    }

    /// The footprint editor opened with no footprint yet, to open one of the libraries
    func footprintEditor() async -> PCBFootprintEditorModel {
        PCBFootprintEditorModel(editor: nil, library: await controller?.footprintLibrary(), editing: self)
    }

    /// The footprints `uuids` (all the board's, empty) updated from their libraries as KiCad's Update Footprints from
    /// Library updates them, with its own options, as one change; what it reports
    func updateFootprintsFromLibrary(_ uuids: Set<String>) async -> [String] {
        guard let library = await controller?.footprintLibrary() else { return [] }
        let report = ReportBox()
        _ = await place { session in
            let (edit, lines) = session.updateFootprintsFromLibrary(library, uuids: uuids.isEmpty ? nil : uuids)
            report.lines = lines.lines
            return edit
        }
        return report.lines
    }
}

/// What a change made on the router's queue reports back
private final class ReportBox: @unchecked Sendable {
    var lines: [String] = []
}

/// The footprint editor's sheet
struct PCBFootprintEditorSheet: View {
    @ObservedObject var model: PCBFootprintEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 40
    @State private var dragStart: KiCadPoint?
    /// The canvas's size as last laid out, and whether the footprint has been fitted into it once
    @State private var canvasSize = CGSize.zero
    @State private var fitted = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                if model.editor == nil {
                    opener
                } else {
                    canvas
                    Divider()
                    PCBFootprintEditorPanel(model: model).frame(width: 300)
                }
            }
            if let message = model.message {
                Divider()
                Text(message).font(.callout).foregroundStyle(.secondary).padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 1000, minHeight: 680)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text(model.title).font(.headline)
            if model.editor != nil {
                Divider().frame(height: 18)
                Picker("Tool", selection: $model.tool) {
                    ForEach(PCBFootprintEditorModel.Tool.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help("Select and drag items; place pads (from the last pad placed, numbered on); draw lines, rectangles and circles on the layer chosen; place texts; renumber pads by clicking them in order")
                Picker("Layer", selection: $model.layer) {
                    ForEach(PCBFootprintEditorModel.layers, id: \.self) { Text(PCBNames.layer($0)).tag($0) }
                }
                .labelsHidden().fixedSize()
                if model.tool == .text {
                    TextField("Text", text: $model.textToPlace).frame(width: 120)
                }
                if model.tool == .renumber {
                    TextField("Prefix", text: $model.renumberPrefix).frame(width: 50)
                    // (DIALOG_ENUM_PADS' spin controls: 0 to 999 each)
                    Stepper("From \(model.renumberStart)", value: $model.renumberStart, in: 0...999)
                    Stepper("By \(model.renumberStep)", value: $model.renumberStep, in: 0...999)
                }
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!(model.editor?.canUndo ?? false)).help("Undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!(model.editor?.canRedo ?? false)).help("Redo")
                Button { model.rotateSelection() } label: { Image(systemName: "rotate.left") }
                    .disabled(model.selection.isEmpty).help("Rotate the selection 90° (R)")
                Button { model.duplicateSelection() } label: { Image(systemName: "plus.square.on.square") }
                    .disabled(model.selection.isEmpty).help("Duplicate the selection")
                Button { model.deleteSelection() } label: { Image(systemName: "trash") }
                    .disabled(model.selection.isEmpty).help("Delete the selection (⌫)")
                Button { scale = max(5, scale * 0.8) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out")
                Button { fit() } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                    .help("Zoom to fit the footprint")
                Button { scale = min(400, scale * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in")
            }
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private var opener: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Open a footprint of KiCad's libraries").font(.headline)
            HStack {
                TextField("Search the libraries", text: $model.query).onSubmit { model.search() }
                Button("Search") { model.search() }
            }
            List(model.matches, id: \.self) { id in
                Button(id) { model.open(id) }.buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let bounds = model.picture.bounds
            // (a margin round the footprint, and where the view is larger than that, the footprint in its middle)
            let marginX = max(Self.margin, (Double(geometry.size.width - 1) / Double(scale) - (bounds.maxX - bounds.minX)) / 2)
            let marginY = max(Self.margin, (Double(geometry.size.height - 1) / Double(scale) - (bounds.maxY - bounds.minY)) / 2)
            let box = KiCadBox(minX: bounds.minX - marginX, minY: bounds.minY - marginY, maxX: bounds.maxX + marginX, maxY: bounds.maxY + marginY)
            let view = PCBTransform(bounds: box, scale: scale, mirrored: false)
            ScrollView([.horizontal, .vertical]) {
                Canvas { context, _ in
                    PCBPainter(picture: model.picture, view: view, side: .front, selected: [], drc: nil).draw(context)
                    drawSelection(context, view)
                    if let start = model.started {
                        let p = view.point(start)
                        context.stroke(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.accentColor), lineWidth: 1.5)
                    }
                    // (the footprint's anchor)
                    let o = view.point(.zero)
                    var cross = Path()
                    cross.move(to: CGPoint(x: o.x - 8, y: o.y))
                    cross.addLine(to: CGPoint(x: o.x + 8, y: o.y))
                    cross.move(to: CGPoint(x: o.x, y: o.y - 8))
                    cross.addLine(to: CGPoint(x: o.x, y: o.y + 8))
                    context.stroke(cross, with: .color(.white.opacity(0.6)), lineWidth: 1)
                }
                .frame(width: max(view.size.width, geometry.size.width), height: max(view.size.height, geometry.size.height))
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .local)
                    .onChanged { drag in
                        // (Renumber Pads: the pads dragged over numbered as the pointer goes)
                        guard model.tool == .renumber else { return }
                        model.renumberDrag(from: view.board(drag.startLocation), to: view.board(drag.location), ended: false,
                                           slop: 5 / Double(scale))
                    }
                    .onEnded { drag in
                        if model.tool == .renumber {
                            model.renumberDrag(from: view.board(drag.startLocation), to: view.board(drag.location), ended: true,
                                               slop: 5 / Double(scale))
                            return
                        }
                        guard model.tool == .select else { return }
                        let a = view.board(drag.startLocation), b = view.board(drag.location)
                        if model.selection.isEmpty || model.editor?.item(at: a, slop: 4 / Double(scale)).map({ model.selection.contains($0) }) != true {
                            model.click(at: a, slop: 4 / Double(scale), extending: false)
                        }
                        model.moveSelection(by: KiCadPoint(b.x - a.x, b.y - a.y))
                    })
                .onTapGesture(coordinateSpace: .local) { location in
                    focused = true
                    let flags = NSEvent.modifierFlags
                    model.click(at: view.board(location), slop: 4 / Double(scale), extending: flags.contains(.shift) || flags.contains(.command))
                }
            }
            .background(PCBPainter.background)
            .onAppear {
                canvasSize = geometry.size
                if !fitted {
                    fitted = true
                    fit()
                }
            }
            .onChange(of: geometry.size) { _, size in canvasSize = size }
            .focusable()
            .focused($focused)
            .onKeyPress(phases: .down) { press in
                switch press.characters {
                case "r", "R": model.rotateSelection(); return .handled
                case "\u{7F}", "\u{8}": model.deleteSelection(); return .handled
                default:
                    if press.key == .escape {
                        model.tool = .select
                        model.selection = []
                        return .handled
                    }
                    return .ignored
                }
            }
        }
    }

    /// The margin kept round the footprint, mm
    private static let margin = 4.0

    /// The footprint and its margin fitted into the canvas
    private func fit() {
        let bounds = model.picture.bounds
        let width = bounds.maxX - bounds.minX + 2 * Self.margin, height = bounds.maxY - bounds.minY + 2 * Self.margin
        guard width > 0, height > 0, canvasSize.width > 1, canvasSize.height > 1 else { return }
        scale = min(400, max(5, min((canvasSize.width - 1) / CGFloat(width), (canvasSize.height - 1) / CGFloat(height))))
    }

    /// The items selected outlined
    private func drawSelection(_ context: GraphicsContext, _ view: PCBTransform) {
        guard let editor = model.editor, !model.selection.isEmpty else { return }
        let fp = KiCadFootprint(editor.footprint, board: editor.board)
        for pad in fp.pads where model.selection.contains(pad.uuid) {
            context.stroke(view.path(pad.outline, closed: true), with: .color(.accentColor), lineWidth: 2)
        }
        for drawing in fp.drawings where model.selection.contains(drawing.node.value("uuid") ?? "") {
            let closed = ["rect", "circle", "poly"].contains(drawing.kind)
            context.stroke(view.path(drawing.points, closed: closed), with: .color(.accentColor), lineWidth: 2)
        }
        for text in editor.footprint.items where (text.head == "fp_text" || text.head == "property") && model.selection.contains(text.value("uuid") ?? "") {
            guard let at = text["at"] else { continue }
            let p = view.point(KiCadPoint(at.number(at: 0) ?? 0, at.number(at: 1) ?? 0))
            context.stroke(Path(CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}

/// The footprint editor's side panel: its properties, the pad selected, its checks, and saving it
private struct PCBFootprintEditorPanel: View {
    @ObservedObject var model: PCBFootprintEditorModel
    @State private var name = ""
    @State private var description = ""
    @State private var keywords = ""
    @State private var reference = ""
    @State private var value = ""
    @State private var pad: PadProperties?
    /// Whether the fields hold the footprint's values yet (nothing is taken from them before)
    @State private var loaded = false
    private enum Field: Hashable { case name, description, keywords, reference, value }
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                footprint
                Divider()
                padSection
                Divider()
                checks
                Divider()
                saving
            }
            .padding(12)
        }
        .onAppear(perform: load)
        .onChange(of: model.picture.footprints.first?.reference) { _, _ in load() }
        .onChange(of: model.selection) { _, _ in loadPad() }
        .onChange(of: focus) { _, _ in commit() }
    }

    /// What was typed taken, on Return or on leaving a field: only what differs from the footprint's
    private func commit() {
        guard loaded, let editor = model.editor else { return }
        // (a footprint has a name: an emptied one is put back)
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = editor.name }
        if name != editor.name || description != (editor.footprint.value("descr") ?? "") || keywords != (editor.footprint.value("tags") ?? "") {
            model.setLibraryProperties(name: name, description: description, keywords: keywords)
        }
        guard let now = model.editor else { return }
        let fp = KiCadFootprint(now.footprint, board: now.board)
        if reference != fp.reference { model.setField("Reference", reference) }
        if value != fp.value { model.setField("Value", value) }
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.callout).foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
    }

    private func field(_ title: String, _ text: Binding<String>, _ which: Field) -> some View {
        GridRow {
            label(title)
            TextField("", text: text).focused($focus, equals: which).onSubmit(commit).help(text.wrappedValue)
        }
    }

    private func load() {
        guard let editor = model.editor else { return }
        name = editor.name
        description = editor.footprint.value("descr") ?? ""
        keywords = editor.footprint.value("tags") ?? ""
        let fp = KiCadFootprint(editor.footprint, board: editor.board)
        reference = fp.reference
        value = fp.value
        loaded = true
        loadPad()
    }

    private func loadPad() {
        pad = model.selectedPad.flatMap { model.editor?.padProperties($0) }
    }

    private var footprint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Footprint").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                field("Name", $name, .name)
                field("Description", $description, .description)
                field("Keywords", $keywords, .keywords)
                field("Reference", $reference, .reference)
                field("Value", $value, .value)
            }
        }
    }

    @ViewBuilder private var padSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pad").font(.headline)
            if let id = model.selectedPad, pad != nil {
                let p = Binding(get: { pad ?? PadProperties() }, set: { pad = $0 })
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        label("Number")
                        TextField("", text: p.number).frame(width: 64)
                    }
                    GridRow {
                        label("Type")
                        Picker("", selection: p.type) {
                            ForEach(PCBPadPropertiesSheet.types, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        label("Shape")
                        Picker("", selection: p.shape) {
                            ForEach(PCBPadPropertiesSheet.shapes, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        label("Size")
                        HStack(spacing: 4) {
                            TextField("", value: p.size.x, format: .number.precision(.fractionLength(0...4))).frame(width: 64)
                                .help("Width")
                            Text("×").foregroundStyle(.secondary)
                            TextField("", value: p.size.y, format: .number.precision(.fractionLength(0...4))).frame(width: 64)
                                .help("Height")
                            Text("mm").foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        label("Hole")
                        HStack(spacing: 4) {
                            TextField("", value: p.drill.x, format: .number.precision(.fractionLength(0...4))).frame(width: 64)
                            Text("mm").foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Apply to Pad") { if let pad { model.setPad(id, pad) } }
            } else {
                Text("Select a pad to set its properties.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var checks: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Checks").font(.headline)
                Spacer()
                Button("Check Footprint") { model.check() }
                    .help("Check the footprint: courtyards, attributes, pads, shorting pads, net ties, silkscreen clipped by the mask")
            }
            if let violations = model.violations {
                // (as the checker's dialog lists them: errors, then warnings, those its severities ignore left out)
                let listed = FootprintChecks.reported(violations)
                if listed.isEmpty {
                    Text("No problems found.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(listed.indices, id: \.self) { i in
                    let v = listed[i]
                    Button {
                        model.selection = Set(v.violation.items)
                    } label: {
                        Text(v.text)
                            .font(.callout).multilineTextAlignment(.leading)
                            .foregroundStyle(v.severity == "error" ? Color.red : Color.orange)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private var saving: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Save").font(.headline)
            if model.editor?.link != nil {
                Button("Update Footprint on Board") { model.save() }
                    .help("Replace the board's footprint with this one")
            } else {
                Button("Save to \(model.editor?.libraryName ?? "its library")") { model.save() }
                    .disabled(model.library?.libraries[model.editor?.libraryName ?? ""] == nil)
                    .help("Save the footprint into its library")
            }
            if let library = model.library {
                Text("A copy, in a library").font(.callout).foregroundStyle(.secondary).padding(.top, 4)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        label("Library")
                        Picker("", selection: $model.saveAsLibrary) {
                            ForEach(library.libraries.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        label("Name")
                        TextField("", text: $model.saveAsName)
                    }
                }
                Button("Save As") { model.saveAs() }
                    .help("The footprint saved into the library chosen under the name given (its value too, where it was its name)")
            }
        }
    }
}
