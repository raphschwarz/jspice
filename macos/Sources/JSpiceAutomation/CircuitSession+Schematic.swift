import Foundation
import CircuitKit
import KiCadKit

/// The circuit as a KiCad schematic, for AI agents: written as KiCad writes it (its blocks as sheets of their own),
/// checked by the port of KiCad's electrical rules check, plotted to PDF by KiCad
extension CircuitSession {
    static let schematicTools: [Tool] = [
        Tool(name: "export_kicad_schematic",
             description: "Writes the circuit as a KiCad 10 schematic (a .kicad_sch file, a sub-sheet file for each block part, and a .kicad_pro where the folder has none): the parts of the circuit's board netlist on KiCad's stock symbols where KiCad's libraries are installed and fit (else on box symbols made from their pads), each pin joined to its net by a labelled wire, so that the netlist KiCad exports from it is the board netlist. Returns the files, the parts on stock symbols and what to know.",
             inputSchema: schema(["path": string("Where to write the root sheet (a .kicad_sch file; its folder takes the other files)")]),
             run: { session, arguments in try session.exportKiCadSchematic(arguments) }),
        Tool(name: "check_schematic",
             description: "KiCad's electrical rules check (ERC) of the circuit as a KiCad schematic, run by JSpice's port of it, KiCad not needed: pins not connected or not driven, power inputs no output drives, outputs wired together (KiCad's pin conflict matrix), no-connect flags on wired pins, labels on nothing, units of a package left out, different footprints in one package, and the rest of KiCad's checks; each violation with its severity, KiCad's message and the parts it names. The checks not ported (of KiCad's library tables, buses, text variables) are listed as not checked.",
             inputSchema: schema([:]),
             run: { session, _ in try session.checkSchematic() }),
        Tool(name: "export_schematic_pdf",
             description: "Plots the circuit's KiCad schematic, every sheet of it, to a PDF with KiCad (kicad-cli sch export pdf). Needs KiCad 10 or later installed.",
             inputSchema: schema(["path": string("Where to write the PDF")]),
             run: { session, arguments in try session.exportSchematicPDF(arguments) }),
    ]

    func schematicOptions() -> KiCadSchematicExport.Options {
        var options = KiCadSchematicExport.Options()
        if let installation = KiCadInstallation.find(), installation.problem == nil, installation.symbols() != nil {
            options.library = KiCadSymbolLibrary(installation: installation)
        }
        return options
    }

    func exportKiCadSchematic(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: path.hasSuffix(".kicad_sch") ? path : path + ".kicad_sch")
        let name = url.deletingPathExtension().lastPathComponent
        let export = KiCadSchematicExport.project(circuit, name: name, options: schematicOptions())
        do { try export.project.write(to: url.deletingLastPathComponent()) } catch { throw ToolError("Can't write \(url.path)") }
        return ["saved": url.path, "files": export.project.files().keys.sorted(), "sheets": export.project.sheets.count + 1,
                "stock_symbols": export.stockSymbols, "notes": export.notes]
    }

    func checkSchematic() throws -> Any {
        let check = SchematicCheck.run(circuit, options: schematicOptions())
        let names = Dictionary(circuit.elements.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return ["errors": check.errors, "warnings": check.warnings,
                "violations": check.issues.map { issue -> [String: Any] in
                    ["check": issue.check.rawValue, "severity": issue.severity.rawValue, "message": issue.message, "items": issue.items,
                     "sheet": issue.sheet, "parts": issue.parts.compactMap { names[$0] }]
                },
                "not_checked": check.notChecked.map(\.rawValue)]
    }

    func exportSchematicPDF(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        guard let installation = KiCadInstallation.find(), installation.problem == nil else {
            throw ToolError("export_schematic_pdf needs KiCad 10 or later installed")
        }
        let export = KiCadSchematicExport.project(circuit, name: "circuit", options: schematicOptions())
        do { try export.project.exportPDF(installation: installation, to: URL(fileURLWithPath: path)) } catch {
            throw ToolError("KiCad couldn't plot the schematic: \(error)")
        }
        return ["saved": path, "sheets": export.project.sheets.count + 1]
    }
}
