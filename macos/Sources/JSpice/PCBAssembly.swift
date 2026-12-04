import SwiftUI
import KiCadKit

/// Building the board by hand: the line of parts being placed (one value and footprint), lit on the board with the
/// rest darkened, and the footprints already placed, kept for each board between sessions
final class PCBAssembly: ObservableObject {
    @Published var active = false
    /// The sides of the board shown: both (side by side, where they fit at a size to work by; else the side most of
    /// the value lit is on), or the top or the bottom alone
    enum Sides: String, CaseIterable, Identifiable {
        case both, top, bottom
        var id: Self { self }
        var title: String {
            switch self {
            case .both: return "Both Sides"
            case .top: return "Top"
            case .bottom: return "Bottom"
            }
        }
    }
    @Published var sides: Sides = Sides(rawValue: UserDefaults.standard.string(forKey: "pcbAssemblySides") ?? "") ?? .both {
        didSet { UserDefaults.standard.set(sides.rawValue, forKey: "pcbAssemblySides") }
    }
    /// The line lit (HandAssemblyLine.id)
    @Published var current: String?
    /// The footprints placed, by id
    @Published var placed: Set<String> = [] {
        didSet { if let key { UserDefaults.standard.set(Array(placed).sorted(), forKey: key) } }
    }
    private var key: String?

    /// The footprints placed on the board in `file`, as kept
    func load(_ file: URL?) {
        let key = file.map { "pcbAssemblyPlaced:" + $0.standardizedFileURL.path }
        guard key != self.key else { return }
        self.key = nil
        placed = Set(key.flatMap { UserDefaults.standard.stringArray(forKey: $0) } ?? [])
        self.key = key
    }

    func toggle(_ footprint: String) {
        if placed.contains(footprint) { placed.remove(footprint) } else { placed.insert(footprint) }
    }
}

/// The hand assembly drawn over the board: everything darkened but the footprints of the line lit, those boxed in
/// orange with their references written large (dashed where they are underneath, on the side not shown), and a
/// green tick on each footprint placed
struct PCBAssemblyPainter {
    let picture: KiCadBoardPicture
    let view: PCBTransform
    let side: PCBSide
    let lit: Set<String>
    let placed: Set<String>

    static let tint = Color.orange

    /// How much everything but the value lit is darkened: less while no value is lit
    static func dimming(lit: Bool) -> Double { lit ? 0.6 : 0.35 }

    /// Round the board, the view's background darkened as the board is: the board's picture shows no edge against it
    static func surround(lit: Bool) -> Color { Color(white: PCBPainter.backgroundLevel * (1 - dimming(lit: lit))) }

    func draw(_ context: GraphicsContext) {
        let b = picture.bounds
        let a = view.point(KiCadPoint(b.minX, b.minY)), c = view.point(KiCadPoint(b.maxX, b.maxY))
        let all = CGRect(x: min(a.x, c.x), y: min(a.y, c.y), width: abs(a.x - c.x), height: abs(a.y - c.y)).insetBy(dx: -40, dy: -40)
        func rect(_ footprint: KiCadBoardPicture.Footprint) -> CGRect {
            let box = footprint.box
            let p = view.point(KiCadPoint(box.minX, box.minY)), q = view.point(KiCadPoint(box.maxX, box.maxY))
            return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y)).insetBy(dx: -3, dy: -3)
        }
        let litFootprints = picture.footprints.filter { lit.contains($0.uuid) }
        // the rest darkened, the footprints lit cut out of it
        var dark = Path(all)
        for f in litFootprints { dark.addRoundedRect(in: rect(f), cornerSize: CGSize(width: 4, height: 4)) }
        context.fill(dark, with: .color(Color.black.opacity(Self.dimming(lit: !litFootprints.isEmpty))), style: FillStyle(eoFill: true))

        for f in litFootprints {
            let r = rect(f)
            let shape = Path(roundedRect: r, cornerRadius: 4)
            let hidden = f.isOnBack != (side == .back)
            context.stroke(shape, with: .color(Self.tint), style: StrokeStyle(lineWidth: 2.5, dash: hidden ? [6, 4] : []))
            let size = max(11, min(22, min(r.width, r.height) * 0.45))
            context.draw(Text(f.reference).font(.system(size: size, weight: .bold)).foregroundStyle(Self.tint),
                         at: CGPoint(x: r.midX, y: r.minY - size * 0.75))
        }
        for f in picture.footprints where placed.contains(f.uuid) {
            let r = rect(f)
            let d = max(10, min(18, min(r.width, r.height) * 0.6))
            let center = CGPoint(x: r.midX, y: r.midY)
            context.fill(Path(ellipseIn: CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)), with: .color(Color.green.opacity(0.9)))
            var tick = Path()
            tick.move(to: CGPoint(x: center.x - d * 0.25, y: center.y))
            tick.addLine(to: CGPoint(x: center.x - d * 0.05, y: center.y + d * 0.2))
            tick.addLine(to: CGPoint(x: center.x + d * 0.27, y: center.y - d * 0.22))
            context.stroke(tick, with: .color(.white), style: StrokeStyle(lineWidth: max(1.5, d * 0.12), lineCap: .round, lineJoin: .round))
        }
    }
}

/// The board as the hand assembly shows it: both sides at once, where they fit (side by side or one above the other,
/// whichever is the larger, at no less than 3 points a millimetre and half the size of one side alone), else one: the
/// side chosen, or the one most of the value lit is on; with the choice of sides above it
struct PCBAssemblyBoard<Single: View, Side: View>: View {
    @ObservedObject var assembly: PCBAssembly
    let picture: KiCadBoardPicture
    /// One side, filling the space and zoomable as the board view is
    let single: (PCBSide, Color) -> Single
    /// One side at a scale, for two of them
    let side: (PCBSide, CGFloat) -> Side

    /// The side most of the value lit is on
    private var litSide: PCBSide {
        let line = HandAssembly.lines(picture.footprints).first { $0.id == assembly.current }
        guard let line else { return .front }
        return line.underneath * 2 > line.footprints.count ? .back : .front
    }

    /// Round the boards: darkened as they are
    private var surround: Color {
        let lit = HandAssembly.lines(picture.footprints).contains { $0.id == assembly.current }
        return PCBAssemblyPainter.surround(lit: lit)
    }

    var body: some View {
        GeometryReader { g in
            let b = picture.bounds
            let w = max(1, b.width), h = max(1, b.height)
            let one = min((g.size.width - 40) / w, (g.size.height - 80) / h)
            let across = min((g.size.width - 70) / 2 / w, (g.size.height - 90) / h)
            let down = min((g.size.width - 40) / w, (g.size.height - 130) / 2 / h)
            let two = max(across, down)
            let fits = two >= max(3, one * 0.5)
            VStack(spacing: 0) {
                HStack {
                    Picker("Sides", selection: $assembly.sides) {
                        ForEach(PCBAssembly.Sides.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Both sides of the board at once, where the window has room for them; or the top or the bottom alone")
                    if assembly.sides == .both && !fits {
                        Text("Too little room for both: showing the \(litSide == .back ? "bottom" : "top"), where this value goes")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                Divider()
                if assembly.sides == .both && fits {
                    let layout = across >= down ? AnyLayout(HStackLayout(spacing: 30)) : AnyLayout(VStackLayout(spacing: 20))
                    layout {
                        ForEach([PCBSide.front, .back]) { s in
                            VStack(spacing: 4) {
                                Text(s == .front ? "Top" : "Bottom, seen from underneath").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                                side(s, max(1, two))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(surround)
                } else {
                    single(assembly.sides == .top ? .front : assembly.sides == .bottom ? .back : litSide, surround)
                }
            }
        }
    }
}

/// The hand assembly in the side panel, when it is on
struct PCBAssemblyHost: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var board: BoardController
    @ObservedObject var assembly: PCBAssembly

    var body: some View {
        if assembly.active, let picture = board.picture {
            PCBAssemblySection(editor: editor, board: board, editing: board.editing, assembly: assembly, picture: picture)
        }
    }
}

/// Hand assembly: the board's parts in lines of one value and footprint, in the order of soldering them; the line
/// chosen (or that of the part clicked on the board) lit on the board, its references to tick off as they are placed
struct PCBAssemblySection: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var board: BoardController
    @ObservedObject var editing: PCBEditing
    @ObservedObject var assembly: PCBAssembly
    let picture: KiCadBoardPicture

    private var lines: [HandAssemblyLine] { HandAssembly.lines(picture.footprints) }

    /// The footprints selected on the board or in the schematic
    private var selectedFootprints: Set<String> {
        Set(board.partsOfFootprint.filter { !editor.selection.isDisjoint(with: $0.value) }.keys).union(editing.footprintSelection)
    }

    var body: some View {
        let lines = self.lines
        let index = lines.firstIndex { $0.id == assembly.current }
        Section {
            if let index {
                current(lines[index], index: index, of: lines.count)
            } else {
                Text("Choose a value below, or click a part on the board: its places light up.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let clicked = clickedFootprint {
                Text("\(clicked.reference): \(clicked.value)  ·  \(packageName(clicked.libID))\(clicked.isOnBack ? "  ·  underneath" : "")")
                    .font(.callout.weight(.medium)).foregroundStyle(.primary)
            }
            ForEach(lines) { line in row(line) }
            let done = lines.reduce(0) { $0 + $1.footprints.filter(assembly.placed.contains).count }
            let total = lines.reduce(0) { $0 + $1.footprints.count }
            HStack {
                Text("\(done) of \(total) parts placed").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Start Over") { assembly.placed.subtract(lines.flatMap(\.footprints)) }
                    .controlSize(.small)
                    .disabled(done == 0)
            }
        } header: {
            HStack {
                Text("Hand assembly")
                Spacer()
                Button("Done") { assembly.active = false }.controlSize(.small)
            }
        }
        .onAppear {
            assembly.load(board.boardFile)
            if assembly.current == nil || index == nil { assembly.current = lines.first { !$0.footprints.allSatisfy(assembly.placed.contains) }?.id }
        }
        .onChange(of: selectedFootprints) { _, selected in
            // (a part clicked on the board: its line lit)
            if let f = selected.first, let line = lines.first(where: { $0.footprints.contains(f) }) { assembly.current = line.id }
        }
    }

    private var clickedFootprint: KiCadBoardPicture.Footprint? {
        let selected = selectedFootprints
        guard selected.count == 1, let uuid = selected.first else { return nil }
        return picture.footprints.first { $0.uuid == uuid }
    }

    private func packageName(_ libID: String) -> String { libID.split(separator: ":").last.map(String.init) ?? libID }

    private func current(_ line: HandAssemblyLine, index: Int, of count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(line.value).font(.title2.weight(.semibold)).foregroundStyle(.primary)
                Text("× \(line.footprints.count)").font(.title3).foregroundStyle(.secondary)
                Spacer()
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0)
                    .help("The value before")
                Text("\(index + 1) of \(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(index + 1 >= count)
                    .help("The next value")
            }
            Text(line.package).font(.caption).foregroundStyle(.secondary)
            if line.underneath > 0 {
                Label("\(line.underneath) underneath: turn the board over (dashed)", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.orange)
            }
            // each place, to tick off as it is soldered
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(line.footprints.indices, id: \.self) { i in
                    let footprint = line.footprints[i]
                    Toggle(line.references[i], isOn: Binding(get: { assembly.placed.contains(footprint) }, set: { _ in assembly.toggle(footprint) }))
                        .toggleStyle(.checkbox)
                }
            }
            HStack {
                Button("All Placed") {
                    assembly.placed.formUnion(line.footprints)
                    step(1)
                }
                .disabled(line.footprints.allSatisfy(assembly.placed.contains))
                .help("These are all soldered: on to the next value")
                Button("Select on Board") { board.select(footprints: Set(line.footprints)) }
                    .help("Select them, to move or edit them together")
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func row(_ line: HandAssemblyLine) -> some View {
        let done = line.footprints.filter(assembly.placed.contains).count
        return Button {
            assembly.current = line.id
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: done == line.footprints.count ? "checkmark.circle.fill" : done > 0 ? "circle.lefthalf.filled" : "circle")
                    .foregroundStyle(done == line.footprints.count ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.value).font(.callout).foregroundStyle(.primary)
                    Text(line.package + "  ·  " + line.references.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("\(done)/\(line.footprints.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(line.id == assembly.current ? PCBAssemblyPainter.tint.opacity(0.25) : nil)
    }

    private func step(_ by: Int) {
        let lines = self.lines
        guard let i = lines.firstIndex(where: { $0.id == assembly.current }) else { return }
        let j = i + by
        if lines.indices.contains(j) { assembly.current = lines[j].id }
    }
}

/// What is inside, made again as the hand assembly changes (the board view itself does not watch it)
struct PCBAssemblyWatch<Content: View>: View {
    @ObservedObject var assembly: PCBAssembly
    @ViewBuilder let content: (PCBAssembly) -> Content

    var body: some View { content(assembly) }
}
