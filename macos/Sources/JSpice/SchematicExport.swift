import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CircuitKit
import KiCadKit

/// The sheets of the schematic's commands: its rules check and its title block
enum SchematicSheet: String, Identifiable {
    case check, titleBlock
    var id: String { rawValue }
}

extension EditorState {
    /// How the circuit goes into KiCad: its title block (or the window's title), KiCad's stock symbols where KiCad is
    /// installed with its libraries
    func schematicOptions() -> KiCadSchematicExport.Options {
        var options = KiCadSchematicExport.Options()
        options.titleBlock = circuit.titleBlock ?? SchematicTitleBlock(title: canvas?.window?.title ?? "Circuit")
        if let installation = KiCadInstallation.find(), installation.problem == nil, installation.symbols() != nil {
            options.library = KiCadSymbolLibrary(installation: installation)
        }
        return options
    }

    private func schematicAlert(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    /// Writes the circuit as a KiCad schematic, its blocks as sheets of their own, with a project file where the
    /// folder has none (File ▸ Export KiCad Schematic)
    func exportKiCadSchematic() {
        let save = NSSavePanel()
        save.allowedContentTypes = [UTType(filenameExtension: "kicad_sch") ?? .plainText]
        save.nameFieldStringValue = (canvas?.window?.title ?? "Circuit") + ".kicad_sch"
        guard save.runModal() == .OK, let url = save.url else { return }
        let name = url.deletingPathExtension().lastPathComponent
        let export = KiCadSchematicExport.project(circuit, name: name, options: schematicOptions())
        do {
            try export.project.write(to: url.deletingLastPathComponent())
        } catch {
            schematicAlert("The schematic couldn't be written", error.localizedDescription)
            return
        }
        if !export.notes.isEmpty { schematicAlert("Before opening it in KiCad", export.notes.joined(separator: "\n\n")) }
    }

    /// The schematic as a PDF (File ▸ Export Schematic PDF): KiCad's own plot of every sheet where KiCad is
    /// installed, else the canvas's drawing with a title block
    func exportSchematicPDF() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let title = canvas?.window?.title ?? "Circuit"
        save.nameFieldStringValue = title + ".pdf"
        guard save.runModal() == .OK, let url = save.url else { return }
        do {
            if let installation = KiCadInstallation.find(), installation.problem == nil {
                let export = KiCadSchematicExport.project(circuit, name: title.isEmpty ? "Circuit" : title, options: schematicOptions())
                try export.project.exportPDF(installation: installation, to: url)
            } else if let canvas {
                try SchematicPrint.pdf(of: canvas, titleBlock: circuit.titleBlock ?? SchematicTitleBlock(title: title)).write(to: url)
            }
        } catch {
            schematicAlert("The PDF couldn't be written", error.localizedDescription)
        }
    }

    /// KiCad's electrical rules check of the circuit (Schematic ▸ Check Schematic): the violations listed, the
    /// parts of the one chosen selected on the canvas
    func checkSchematic() {
        schematicCheck = SchematicCheck.run(circuit, options: schematicOptions())
        schematicSheet = .check
    }
}

/// The canvas's drawing on a page with a title block in its corner, for printing without KiCad
enum SchematicPrint {
    @MainActor
    static func pdf(of view: NSView, titleBlock: SchematicTitleBlock) -> Data {
        let page = CGRect(x: 0, y: 0, width: 842, height: 595) // A4 landscape, in points
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil),
              let provider = CGDataProvider(data: view.dataWithPDF(inside: view.bounds) as CFData),
              let drawing = CGPDFDocument(provider),
              let drawn = drawing.page(at: 1) else { return Data() }
        context.beginPDFPage(nil)
        // the drawing fitted above the title block, inside a 10 mm margin
        let margin: CGFloat = 28, blockHeight: CGFloat = 70
        let area = CGRect(x: margin, y: margin + blockHeight, width: page.width - 2 * margin, height: page.height - 2 * margin - blockHeight)
        let source = drawn.getBoxRect(.mediaBox)
        let scale = min(area.width / max(source.width, 1), area.height / max(source.height, 1))
        context.saveGState()
        context.translateBy(x: area.midX - source.width * scale / 2, y: area.midY - source.height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(drawn)
        context.restoreGState()
        // the frame and the title block, as KiCad's default drawing sheet has its fields
        context.setLineWidth(0.8)
        context.stroke(page.insetBy(dx: margin / 2, dy: margin / 2))
        let block = CGRect(x: page.width - margin / 2 - 300, y: margin / 2, width: 300, height: blockHeight)
        context.stroke(block)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let lines = [("Title: ", titleBlock.title), ("Company: ", titleBlock.company), ("Rev: ", titleBlock.revision), ("Date: ", titleBlock.date)]
            + titleBlock.comments.prefix(2).map { ("", $0) }
        for (k, line) in lines.enumerated() where !line.1.isEmpty || k == 0 {
            let font = NSFont.systemFont(ofSize: k == 0 ? 12 : 9, weight: k == 0 ? .semibold : .regular)
            (line.0 + line.1 as NSString).draw(at: CGPoint(x: block.minX + 6, y: block.maxY - 16 - CGFloat(k) * 11), withAttributes: [.font: font])
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// The rules check's violations, by severity, each selecting its parts on the canvas when chosen
struct SchematicCheckSheet: View {
    @ObservedObject var editor: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Int?

    var body: some View {
        let check = editor.schematicCheck
        VStack(alignment: .leading, spacing: 8) {
            Text("Check Schematic").font(.headline)
            if let check {
                Text("\(check.errors) error\(check.errors == 1 ? "" : "s"), \(check.warnings) warning\(check.warnings == 1 ? "" : "s")")
                    .font(.callout).foregroundStyle(.secondary)
                List(check.issues, selection: $chosen) { issue in
                    HStack(alignment: .top) {
                        Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                        VStack(alignment: .leading) {
                            Text(issue.message)
                            Text(issue.items.joined(separator: "; ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(issue.id)
                }
                .frame(minWidth: 520, minHeight: 300)
                .onChange(of: chosen) { _, id in
                    if let id, let issue = check.issues.first(where: { $0.id == id }) { editor.selection = Set(issue.parts) }
                }
                if !check.notChecked.isEmpty {
                    Text("Not checked: " + check.notChecked.map(\.title).joined(separator: "; "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Close") { editor.schematicSheet = nil; dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
    }
}

/// The schematic's title block, kept with the circuit
struct TitleBlockSheet: View {
    @ObservedObject var editor: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var block = SchematicTitleBlock()

    var body: some View {
        Text("Title Block").font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top])
        Form {
            TextField("Title", text: $block.title)
            TextField("Revision", text: $block.revision)
            TextField("Date", text: $block.date)
            TextField("Company", text: $block.company)
        }
        .padding()
        .frame(minWidth: 380)
        .onAppear { block = editor.circuit.titleBlock ?? SchematicTitleBlock() }
        HStack {
            Spacer()
            Button("Cancel") { editor.schematicSheet = nil; dismiss() }.keyboardShortcut(.cancelAction)
            Button("Set") {
                let value = block
                editor.edit("Title Block") { $0.titleBlock = value.isEmpty ? nil : value }
                editor.schematicSheet = nil
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding([.horizontal, .bottom])
    }
}
