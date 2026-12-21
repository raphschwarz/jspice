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
            // its board, where it sits beside it: brought in now, or as soon as the circuit is saved
            let board = url.deletingPathExtension().appendingPathExtension("brd")
            let hasBoard = FileManager.default.fileExists(atPath: board.path)
            var text = Self.summary(imported.notes)
            if !hasBoard {
                text += "\n\nIts board: save the circuit, then File ▸ Import ▸ Eagle Board… brings in the .brd, linked to these parts."
            } else if fileURL == nil {
                document.pendingEagleBoard = board
                text += "\n\nIts board, \(board.lastPathComponent), comes in as soon as you save the circuit."
            } else if let brought = importEagleBoard(from: board, report: false) {
                // the circuit saved already: its board in too, told in the one summary
                text += "\n\n" + brought
            }
            let alert = NSAlert()
            alert.messageText = "Read \(Self.partCount(imported.circuit)) parts from \(url.lastPathComponent)"
            alert.informativeText = text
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
        guard pcb.boardFile != nil else {
            tell("Save the circuit first", "Its board is kept beside its file: save it, then import Eagle's board.")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.eagleBoard, .xml]
        panel.message = "Choose the Eagle board (.brd) of this schematic: its parts are linked to the schematic's, its tracks, vias and pours kept"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importEagleBoard(from: url)
    }

    /// Makes the Eagle board at `url` the circuit's board, beside the circuit's file (which it needs). With `report`
    /// false, what was brought in is returned for a summary of the caller's rather than shown (a failure still is)
    @discardableResult
    func importEagleBoard(from url: URL, report: Bool = true) -> String? {
        guard let boardFile = pcb.boardFile else { return nil }
        if FileManager.default.fileExists(atPath: boardFile.path) {
            let alert = NSAlert()
            alert.messageText = "Replace \(boardFile.lastPathComponent) with Eagle's board?"
            alert.informativeText = "The circuit already has a board. Eagle's takes its place; the board there now is lost."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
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
            let title = "Brought in \(url.lastPathComponent) as \(boardFile.lastPathComponent)"
            if report { tell(title, lines.joined(separator: "\n")) }
            return ([title + ":"] + lines).joined(separator: "\n")
        } catch {
            tell("That board can't be imported", "\(error)")
            return nil
        }
    }

    /// Eagle's board waiting for the circuit to be saved (opened with its schematic): brought in once it is
    func bringInPendingBoard() {
        guard fileURL != nil, let url = document.pendingEagleBoard else { return }
        document.pendingEagleBoard = nil
        // (after the save that gave the circuit its file has finished)
        DispatchQueue.main.async { self.importEagleBoard(from: url) }
    }

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    /// The parts of an imported circuit, as its summary counts them
    static func partCount(_ circuit: Circuit) -> Int {
        circuit.elements.filter { ![.wire, .ground, .netLabel, .dcVoltage].contains($0.kind) }.count
    }

    /// What an import left out or assumed, as a list for an alert
    static func summary(_ notes: [String]) -> String {
        notes.isEmpty ? "Every part has a simulation model." : notes.prefix(10).map { "• " + $0 }.joined(separator: "\n")
    }
}
