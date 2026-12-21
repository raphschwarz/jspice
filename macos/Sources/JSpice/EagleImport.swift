import AppKit
import UniformTypeIdentifiers
import CircuitKit
import KiCadKit

extension UTType {
    /// Eagle's schematics (.sch, XML since Eagle 6): opened as a new circuit, never written
    static let eagleSchematic = UTType(importedAs: "com.cadsoft.eagle.schematic", conformingTo: .xml)
    /// Eagle's boards (.brd): brought in as the board of the circuit imported from their schematic
    static let eagleBoard = UTType(importedAs: "com.cadsoft.eagle.board", conformingTo: .xml)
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
            alert.informativeText = (imported.notes.isEmpty
                ? "Every part has a simulation model."
                : imported.notes.prefix(10).map { "• " + $0 }.joined(separator: "\n"))
                + "\n\nIts board: save the circuit, then File ▸ Import ▸ Eagle Board… brings in the .brd, linked to these parts."
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "That schematic can't be imported"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }

    /// Makes Eagle's board (.brd) the circuit's board (File ▸ Import ▸ Eagle Board), for a circuit imported from its
    /// schematic: a KiCad board beside the circuit's file, each footprint Eagle's package where Eagle has it, linked
    /// to the part it stands for, its tracks, vias, pours and outline Eagle's
    func importEagleBoard() {
        func tell(_ title: String, _ text: String) {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = text
            alert.runModal()
        }
        guard let boardFile = pcb.boardFile else {
            tell("Save the circuit first", "Its board is kept beside its file: save it, then import Eagle's board.")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.eagleBoard, .xml]
        panel.message = "Choose the Eagle board (.brd) of this schematic: its parts are linked to the schematic's, its tracks, vias and pours kept"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if FileManager.default.fileExists(atPath: boardFile.path) {
            let alert = NSAlert()
            alert.messageText = "Replace \(boardFile.lastPathComponent) with Eagle's board?"
            alert.informativeText = "The circuit already has a board. Eagle's takes its place; the board there now is lost."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            let imported = try EagleBoard.board(from: try Data(contentsOf: url), for: circuit,
                                                title: boardFile.deletingPathExtension().lastPathComponent)
            try imported.write(board: boardFile)
            edit("Import Eagle Board") { $0 = imported.circuit }
            pcb.lookAgain()
            board = .pcb
            let footprints = imported.board.footprints
            let linked = footprints.filter { $0.path != nil }.count
            var lines = ["\(linked) of \(footprints.count) footprints linked to the schematic's parts; \(imported.board.tracks.count) tracks, \(imported.board.vias.count) vias, \(imported.board.zones.count) pours."]
            lines += imported.notes.prefix(8).map { "• " + $0 }
            tell("Brought in \(url.lastPathComponent) as \(boardFile.lastPathComponent)", lines.joined(separator: "\n"))
        } catch {
            tell("That board can't be imported", "\(error)")
        }
    }
}
