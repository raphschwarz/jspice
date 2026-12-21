import SwiftUI
import UniformTypeIdentifiers
import CircuitKit

extension UTType {
    static let jspiceCircuit = UTType(exportedAs: "org.knowm.jspice.circuit", conformingTo: .json)
    /// A circuit saved by iCircuit (the Falstad simulator's text format): opened by converting it
    static let iCircuit = UTType(importedAs: "org.knowm.jspice.icircuit", conformingTo: .plainText)
}

/// A circuit file. Saved as JSON with the .jspice extension. iCircuit files (and the Falstad simulator's text files)
/// open too, converted: saving one writes a new .jspice file beside it.
final class CircuitDocument: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.jspiceCircuit, .json, .iCircuit, .plainText] }
    static var writableContentTypes: [UTType] { [.jspiceCircuit] }

    @Published var circuit: Circuit
    /// What converting an iCircuit file left out or changed, shown once its window opens
    var importWarnings: [String] = []
    /// Whether the circuit was converted from an iCircuit file
    private(set) var isImported = false

    init(circuit: Circuit = Circuit()) {
        self.circuit = circuit
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if configuration.contentType.conforms(to: .json) {
            circuit = try JSONDecoder().decode(Circuit.self, from: data)
            return
        }
        // iCircuit's text (or a .jspice file that came in as plain text)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if ICircuitImport.isICircuit(text) {
            let (imported, warnings) = try ICircuitImport.circuit(from: text)
            circuit = imported
            importWarnings = warnings
            isImported = true
        } else if let decoded = try? JSONDecoder().decode(Circuit.self, from: data) {
            circuit = decoded
        } else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This file is neither a JSpice circuit nor an iCircuit file."])
        }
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
