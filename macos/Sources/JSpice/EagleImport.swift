import AppKit
import UniformTypeIdentifiers
import CircuitKit

extension UTType {
    /// Eagle's schematics (.sch, XML since Eagle 6): opened as a new circuit, never written
    static let eagleSchematic = UTType(importedAs: "com.cadsoft.eagle.schematic", conformingTo: .xml)
}

extension EditorState {
    /// Replaces the circuit with an Eagle schematic's, laid out as Eagle draws it (File ▸ Import ▸ Eagle Schematic)
    func importEagle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.eagleSchematic, .xml]
        panel.message = "Choose an Eagle schematic (.sch, from Eagle 6 or later or Fusion): its parts become ones that simulate where JSpice has a model, its nets the connections"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try EagleSchematic.circuit(from: try Data(contentsOf: url))
            edit("Import Eagle Schematic") { $0 = imported.circuit }
            selection = []
            requestFit()
            let parts = imported.circuit.elements.filter { ![.wire, .ground, .netLabel].contains($0.kind) }.count
            let alert = NSAlert()
            alert.messageText = "Read \(parts) parts from \(url.lastPathComponent)"
            alert.informativeText = imported.notes.isEmpty
                ? "Every part has a simulation model."
                : imported.notes.prefix(10).map { "• " + $0 }.joined(separator: "\n")
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "That schematic can't be imported"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }
}
