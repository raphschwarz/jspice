import SwiftUI
import UniformTypeIdentifiers
import CircuitKit

extension UTType {
    static let jspiceCircuit = UTType(exportedAs: "org.knowm.jspice.circuit", conformingTo: .json)
}

/// A circuit file. Saved as JSON with the .jspice extension. Other programs' files (an Eagle schematic, or its board)
/// open too: as a new, unsaved circuit of their own (`CircuitDocument.copy`), the file itself never written.
final class CircuitDocument: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.jspiceCircuit, .json, .eagleSchematic, .eagleBoard] }
    static var writableContentTypes: [UTType] { [.jspiceCircuit] }

    @Published var circuit: Circuit
    /// What converting another program's file left out or changed, shown once its window opens
    var importWarnings: [String] = []
    /// Whether the circuit was converted from another program's file: its window gives way to an unsaved copy
    private(set) var isImported = false
    /// The file an unsaved copy was opened from (its window says so, and names it after it)
    var openedFrom: URL?
    /// Eagle's board for the circuit, brought in as soon as the circuit is saved (its board goes beside its file)
    var pendingEagleBoard: URL?

    init(circuit: Circuit = Circuit()) {
        self.circuit = circuit
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if configuration.contentType.conforms(to: .eagleBoard) || EagleBoard.isEagleBoard(data) {
            // an Eagle board opens with its schematic, read from beside it once the window knows where it is
            circuit = Circuit()
            isImported = true
            return
        }
        if configuration.contentType.conforms(to: .eagleSchematic) || EagleSchematic.isEagle(data) {
            // an Eagle schematic opens as a new circuit, saved as a .jspice file
            let imported = try EagleSchematic.circuit(from: data)
            circuit = imported.circuit
            importWarnings = imported.notes
            isImported = true
            return
        }
        circuit = try JSONDecoder().decode(Circuit.self, from: data)
    }

    func snapshot(contentType: UTType) throws -> Circuit {
        circuit
    }

    func fileWrapper(snapshot: Circuit, configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(snapshot))
    }
}
