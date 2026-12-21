import AppKit
import SwiftUI
import CircuitKit

/// Another program's file opened (File ▸ Open, or a double-click in the Finder): an Eagle schematic or board. It opens
/// as a new, unsaved circuit in a window of its own, so that saving asks where to put a .jspice file and the file it
/// came from is never written; an Eagle schematic's board, where it sits beside it, comes in as soon as the circuit is
/// saved, linked to its parts.
extension CircuitDocument {
    enum OpenError: Error, CustomStringConvertible {
        case noSchematic(URL)

        var description: String {
            switch self {
            case .noSchematic(let board):
                let schematic = board.deletingPathExtension().appendingPathExtension("sch").lastPathComponent
                return "An Eagle board opens with its schematic: put \(schematic) beside \(board.lastPathComponent), or open the schematic."
            }
        }
    }

    /// The unsaved circuit that `opened` (read from `url`) becomes: an Eagle board's schematic read from beside it, an
    /// Eagle schematic's board found beside it to bring in once the circuit is saved
    static func copy(of opened: CircuitDocument, from url: URL) throws -> CircuitDocument {
        var circuit = opened.circuit
        var notes = opened.importWarnings
        var board: URL?
        let sibling = { (ext: String) in url.deletingPathExtension().appendingPathExtension(ext) }
        let exists = { (file: URL) in FileManager.default.fileExists(atPath: file.path) }
        switch url.pathExtension.lowercased() {
        case "brd":
            let schematic = sibling("sch")
            guard exists(schematic) else { throw OpenError.noSchematic(url) }
            let imported = try EagleSchematic.circuit(from: try Data(contentsOf: schematic))
            circuit = imported.circuit
            notes = imported.notes
            board = url
        case "sch":
            if exists(sibling("brd")) { board = sibling("brd") }
        default:
            break
        }
        let copy = CircuitDocument(circuit: circuit)
        copy.importWarnings = notes
        copy.openedFrom = url
        copy.pendingEagleBoard = board
        return copy
    }
}

extension EditorView {
    /// This window's file is another program's: an unsaved copy opens in its place, and this window closes
    func openCopy(of url: URL) {
        do {
            let copy = try CircuitDocument.copy(of: document, from: url)
            newDocument { copy }
        } catch {
            let alert = NSAlert()
            alert.messageText = "\(url.lastPathComponent) can't be opened"
            alert.informativeText = "\(error)"
            DispatchQueue.main.async { alert.runModal() }
        }
        dismiss()
    }

    /// An unsaved copy just opened: named after its file (as saving will suggest), the whole drawing in view, and what
    /// converting it left out or assumed
    func showCopyOpened() {
        guard let source = document.openedFrom else { return }
        document.openedFrom = nil
        editor.requestFit()
        let notes = document.importWarnings
        document.importWarnings = []
        let board = document.pendingEagleBoard
        DispatchQueue.main.async {
            // (the window's document, untitled: its name is the one Save offers)
            if let window = NSApp.keyWindow, let opened = NSDocumentController.shared.document(for: window), opened.fileURL == nil {
                opened.displayName = source.deletingPathExtension().lastPathComponent
            }
            // a file that came over whole, with no board to wait for, just opens
            guard !notes.isEmpty || board != nil else { return }
            let alert = NSAlert()
            alert.messageText = "Opened a copy of \(source.lastPathComponent)"
            var text = notes.isEmpty ? "" : EditorState.summary(notes) + "\n\n"
            text += "Saving writes a JSpice circuit; \(source.lastPathComponent) is left as it is."
            if let board { text += " Eagle's board, \(board.lastPathComponent), comes in as soon as you save, linked to these parts." }
            alert.informativeText = text
            alert.runModal()
        }
    }
}
