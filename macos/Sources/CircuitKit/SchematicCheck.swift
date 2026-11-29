import Foundation
import KiCadKit

/// KiCad's electrical rules check of the circuit, KiCad not needed: the circuit as the KiCad schematic it exports to
/// (KiCadSchematicExport), checked by the port of KiCad's ERC (KiCadERC), each violation brought back to the parts of
/// the circuit it names (a part of a block to its block part) so the app can select them
public struct SchematicCheck: Sendable {
    public struct Issue: Identifiable, Hashable, Sendable {
        public var id: Int
        public var check: KiCadERC.Check
        public var severity: KiCadERC.Severity
        public var message: String
        /// What KiCad names: "Symbol U1 Pin 7 [GND, Power input]"…
        public var items: [String]
        /// The circuit's parts it names
        public var parts: [UUID]
        /// The sheet it is on: "/" or "/Tone stage/"
        public var sheet: String
    }

    public var issues: [Issue]
    /// The checks the settings ask for that the port does not make
    public var notChecked: [KiCadERC.Check]
    public var errors: Int { issues.filter { $0.severity == .error }.count }
    public var warnings: Int { issues.filter { $0.severity == .warning }.count }

    public static func run(_ circuit: Circuit, options: KiCadSchematicExport.Options = .init(), settings: KiCadERC.Settings = .kicad) -> SchematicCheck {
        let export = KiCadSchematicExport.project(circuit, name: "circuit", options: options)
        let graph = KiCadSchematicGraph(export.project)
        let result = KiCadERC.check(graph, settings: settings)
        var issues: [Issue] = []
        for violation in result.violations.sorted(by: { ($0.severity, $0.check.rawValue) < ($1.severity, $1.check.rawValue) }) {
            var parts: [UUID] = []
            for item in violation.items {
                for id in (export.parts[item.uuid] ?? []) + (export.parts[item.symbol] ?? []) where !parts.contains(id) { parts.append(id) }
            }
            issues.append(Issue(id: issues.count, check: violation.check, severity: violation.severity, message: violation.message,
                                items: violation.items.map(\.description), parts: parts, sheet: graph.sheets[violation.sheet].title))
        }
        return SchematicCheck(issues: issues, notChecked: result.notChecked)
    }
}
