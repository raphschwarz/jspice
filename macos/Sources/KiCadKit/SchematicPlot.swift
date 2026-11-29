import Foundation

extension KiCadSchematicProject {
    /// Every sheet of the schematic plotted by KiCad into one PDF (kicad-cli sch export pdf), its files written to a
    /// folder of their own first
    public func exportPDF(installation: KiCadInstallation, to url: URL) throws {
        try plot(installation: installation, ["sch", "export", "pdf", "-o", url.path])
        guard FileManager.default.fileExists(atPath: url.path) else { throw KiCadCLI.Failure(description: "kicad-cli wrote no PDF") }
    }

    /// Every sheet of the schematic plotted by KiCad as SVG files into `folder` (kicad-cli sch export svg), one a sheet
    public func exportSVG(installation: KiCadInstallation, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try plot(installation: installation, ["sch", "export", "svg", "-o", folder.path])
    }

    private func plot(installation: KiCadInstallation, _ arguments: [String]) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-schematic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try write(to: folder)
        let result = try KiCadCLI.run(installation.cli, arguments + [root.path])
        guard result.status == 0 else { throw KiCadCLI.Failure(description: "kicad-cli could not plot the schematic: " + result.error) }
    }
}
