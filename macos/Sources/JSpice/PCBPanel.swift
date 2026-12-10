import AppKit
import SwiftUI
import KiCadKit
import KiCadRouter

/// Panelize: a panel of the board as saved (Panel), its description asked for and its outline drawn as it changes;
/// made, it is written beside the board as "NAME panel.kicad_pcb" and its fabrication files are offered
struct PCBPanelSheet: View {
    @ObservedObject var board: BoardController
    @State private var d = PanelDescription()
    /// The options seldom changed, shown or not
    @AppStorage("pcbPanelMoreOptions") private var showsMore = false
    @State private var second: URL?
    @State private var source: KiCadBoard?
    @State private var secondSource: KiCadBoard?
    @State private var preview: (polygons: [[[IPoint]]], vCuts: [(IPoint, IPoint)], box: IBox)?
    @State private var summary = ""
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Panelize").font(.headline)
            HStack(alignment: .top, spacing: 16) {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    countRow("Rows", $d.rows)
                    countRow("Columns", $d.columns)
                    GridRow {
                        Text("Separation").fixedSize().gridColumnAlignment(.trailing)
                        Picker("", selection: $d.separation) {
                            Text("Tabs and mouse bites").tag(PanelDescription.Separation.mouseBites)
                            Text("V-cuts").tag(PanelDescription.Separation.vCuts)
                        }
                        .labelsHidden()
                        .frame(width: 180, alignment: .leading)
                    }
                    numberRow("Spacing", $d.spacing, "mm")
                    GridRow {
                        Text("Rails").fixedSize().gridColumnAlignment(.trailing)
                        Picker("", selection: $d.rails) {
                            Text("Top and bottom").tag(PanelDescription.Rails.topBottom)
                            Text("Left and right").tag(PanelDescription.Rails.leftRight)
                            Text("Frame").tag(PanelDescription.Rails.frame)
                            Text("None").tag(PanelDescription.Rails.none)
                        }
                        .labelsHidden()
                        .frame(width: 180, alignment: .leading)
                    }
                    numberRow("Rail width", $d.railWidth, "mm")
                    // (what a panel is most often asked: above; the rest, with values that suit most board houses, here)
                    GridRow {
                        Button {
                            showsMore.toggle()
                        } label: {
                            Label("More Options", systemImage: showsMore ? "chevron.down" : "chevron.right")
                        }
                        .buttonStyle(.borderless)
                        .gridCellColumns(2)
                        .gridCellAnchor(.leading)
                        .help("Tabs and mouse bites, the V-cut layer, corners, fiducials, tooling holes, copies turned round, reference suffixes and a second board")
                    }
                    if showsMore {
                        if d.separation == .mouseBites {
                            numberRow("Tab width", $d.tabWidth, "mm")
                            countRow("Tabs on each edge", $d.tabCount)
                            numberRow("Mouse bite holes", $d.biteDiameter, "mm")
                            numberRow("Their pitch", $d.bitePitch, "mm")
                            numberRow("Set back into the board", $d.biteSetback, "mm")
                        } else {
                            GridRow {
                                Text("V-cut layer").fixedSize().gridColumnAlignment(.trailing)
                                TextField("", text: $d.vCutLayer).frame(width: 100)
                            }
                        }
                        numberRow("Corner radius", $d.cornerRadius, "mm")
                        GridRow {
                            Text("").fixedSize().gridColumnAlignment(.trailing)
                            Toggle("Fiducials on the rails", isOn: $d.fiducials)
                        }
                        numberRow("Tooling holes", $d.toolingHoleDiameter, "mm")
                        GridRow {
                            Text("Turned half round").fixedSize().gridColumnAlignment(.trailing)
                            Picker("", selection: $d.rotated) {
                                Text("None").tag(PanelDescription.Pattern.none)
                                Text("Every second row").tag(PanelDescription.Pattern.rows)
                                Text("Every second column").tag(PanelDescription.Pattern.columns)
                                Text("Checkerboard").tag(PanelDescription.Pattern.checkerboard)
                            }
                            .labelsHidden()
                            .frame(width: 180, alignment: .leading)
                        }
                        GridRow {
                            Text("Reference suffix").fixedSize().gridColumnAlignment(.trailing)
                            TextField("", text: $d.referenceSuffix, prompt: Text("-{n}")).frame(width: 100)
                                .help("After each part's reference in a copy: {n} the copy's number, {r} its row, {c} its column; empty to keep them")
                        }
                        GridRow {
                            Text("Second board").fixedSize().gridColumnAlignment(.trailing)
                            HStack {
                                Button(second?.lastPathComponent ?? "Choose…") { chooseSecond() }
                                if second != nil {
                                    Picker("", selection: $d.mixed) {
                                        Text("Every second row").tag(PanelDescription.Pattern.rows)
                                        Text("Every second column").tag(PanelDescription.Pattern.columns)
                                        Text("Checkerboard").tag(PanelDescription.Pattern.checkerboard)
                                    }
                                    .labelsHidden()
                                    .frame(width: 150, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    outline.frame(width: 300, height: 240)
                    Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { board.panelSheet = false; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Make Panel") {
                    guard problem == nil else { return NSSound.beep() }
                    let made = d
                    board.panelSheet = false
                    dismiss()
                    board.panelize(made, second: second)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 680)
        .task {
            // the board as it stands (with what KiCad's open editor has not saved yet), else its file
            if source == nil { source = await board.boardForEditing()?.0 }
            if source == nil, let file = board.boardFile { source = try? KiCadBoard.read(file) }
            update()
        }
        .onChange(of: d) { _, _ in update() }
    }

    /// The panel as the description has it now: its outline drawn, what it has, or why it cannot be made
    private func update() {
        guard let source else {
            problem = "The board has no file yet."
            return
        }
        var description = d
        if second == nil { description.mixed = .none }
        do {
            let result = try Panel.make(source, second: secondSource, description)
            let (polygons, vCuts) = result.outlinePolygons()
            preview = (polygons, vCuts, result.box)
            let f = KiCadNumber.format
            var parts = ["\(result.copies.count) boards, \(f(Double(result.box.width) / 1e6)) × \(f(Double(result.box.height) / 1e6)) mm"]
            if result.tabs > 0 { parts.append("\(result.tabs) tabs with \(result.bites) mouse bites") }
            if result.vCuts > 0 { parts.append("\(result.vCuts) V-cuts") }
            if !result.fiducials.isEmpty { parts.append("\(result.fiducials.count) fiducials") }
            if !result.toolingHoles.isEmpty { parts.append("\(result.toolingHoles.count) tooling holes") }
            summary = parts.joined(separator: ", ") + "." + result.notes.map { " " + $0 + "." }.joined()
            problem = nil
        } catch {
            preview = nil
            summary = ""
            problem = "\(error)"
        }
    }

    private func chooseSecond() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "kicad_pcb") ?? .data]
        panel.directoryURL = board.boardFile?.deletingLastPathComponent()
        panel.message = "Choose another board to mix into the panel."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        second = url
        secondSource = try? KiCadBoard.read(url)
        if d.mixed == .none { d.mixed = .columns }
        update()
    }

    /// The panel's outline (its holes and slots too) and its V-cuts, fitted into the view
    private var outline: some View {
        Canvas { context, size in
            guard let preview, preview.box.width > 0, preview.box.height > 0 else { return }
            let box = preview.box
            let scale = min((size.width - 8) / CGFloat(box.width), (size.height - 8) / CGFloat(box.height))
            let ox = (size.width - CGFloat(box.width) * scale) / 2, oy = (size.height - CGFloat(box.height) * scale) / 2
            func point(_ p: IPoint) -> CGPoint {
                CGPoint(x: ox + CGFloat(p.x - box.minX) * scale, y: oy + CGFloat(p.y - box.minY) * scale)
            }
            var path = Path()
            for polygon in preview.polygons {
                for chain in polygon where chain.count > 2 {
                    path.addLines(chain.map(point))
                    path.closeSubpath()
                }
            }
            context.fill(path, with: .color(.green.opacity(0.35)), style: FillStyle(eoFill: true))
            context.stroke(path, with: .color(.primary.opacity(0.8)), lineWidth: 0.75)
            for (a, b) in preview.vCuts {
                var line = Path()
                line.move(to: point(a))
                line.addLine(to: point(b))
                context.stroke(line, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4)))
    }

    private func numberRow(_ title: String, _ value: Binding<Double>, _ unit: String) -> some View {
        GridRow {
            Text(title).fixedSize().gridColumnAlignment(.trailing)
            HStack(spacing: 4) {
                TextField("", value: value, format: .number.precision(.fractionLength(0...4))).frame(width: 80)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }

    private func countRow(_ title: String, _ value: Binding<Int>) -> some View {
        GridRow {
            Text(title).fixedSize().gridColumnAlignment(.trailing)
            TextField("", value: value, format: .number).frame(width: 80)
        }
    }
}
