// A board's fabrication files made without KiCad, as `kicad-cli` makes them (KiCad 10.0.8): pcbnew/
// pcbnew_jobs_handler.cpp (JobExportGerbers: the zones filled first where asked, each layer plotted to a file of its
// own in LSET::UIOrder, the job file; JobExportDrill; JobExportPos) and pcbnew/tools/zone_filler_tool.cpp
// (ZONE_FILLER_TOOL::FillAllZones: the teardrops made again, then every zone filled).
// Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// A board's fabrication files written by the port of KiCad's own writers: Gerbers (BoardPlot, GerberPlotter), the
/// Gerber job file (GerberJobFile), Excellon drill files (ExcellonWriter) and the position file (PlaceFile), as
/// `kicad-cli pcb export gerbers`, `drill` and `pos` write them, to the byte but for the lines that say when a file
/// was made.
public struct BoardFabrication {
    /// What KiCad calls its build in the files it writes (GetBuildVersion): the version the writers are ported from,
    /// unless another is to be named
    public var version = "10.0.8"
    /// When the files are said to be made
    public var date = Date()
    public var timeZone = TimeZone.current

    public init() {}

    /// The board of `file` as it is plotted: its teardrops made again and its zones filled, as kicad-cli's
    /// --check-zones has them (FillAllZones), unless `refill` is false (the fills of its file then); what it has
    /// that the port does not make as KiCad does in its `unsupported`
    public func read(_ file: URL, refill: Bool = true) throws -> PlotBoard {
        let board = try KiCadBoard.read(file)
        let pro = file.deletingPathExtension().appendingPathExtension("kicad_pro")
        let project = (try? Data(contentsOf: pro)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let rules = BoardDRC.designRules(pro)
        guard refill else { return PlotBoard(board: board, fileName: file.lastPathComponent, project: project, designRules: rules) }
        let (filled, unsupported) = Self.refilled(board, project: project, designRules: rules)
        let plot = PlotBoard(board: filled, fileName: file.lastPathComponent, project: project, designRules: rules)
        plot.unsupported.formUnion(unsupported)
        plot.refilled = true
        return plot
    }

    /// FillAllZones: the board with its teardrops made again (after its other zones, in the order they are made, as
    /// KiCad holds them then) and all its zones filled; and what the port's teardrops and filler do not make of it
    public static func refilled(_ board: KiCadBoard, project: [String: Any]?, designRules: String?) -> (KiCadBoard, Set<String>) {
        var unsupported = Set<String>()
        var current = board
        let made = Teardrops(board: board, project: project, designRules: designRules)
        unsupported.formUnion(made.unsupported)
        if !made.legacy && made.unsupported.isEmpty {
            let without = Teardrops.withoutTeardrops(board)
            for t in made.teardrops { without.root.items.append(made.zoneNode(t)) }
            current = without
        }
        let filler = ZoneFiller(board: current, project: project, designRules: designRules)
        unsupported.formUnion(filler.unsupported)
        return (filler.refilledBoard(current), unsupported)
    }

    /// The layers a board house needs of `board`: its copper layers, mask, silkscreen, paste and the edge
    public static func fabricationLayers(_ board: PlotBoard) -> [String] {
        board.copperStack.compactMap { board.canonicalNames[$0] } + ["F.Mask", "B.Mask", "F.SilkS", "B.SilkS", "F.Paste", "B.Paste", "Edge.Cuts"]
    }

    /// The Gerbers of `layers` (their names in the board's file) as `kicad-cli pcb export gerbers -l` writes them:
    /// each file's name and text, in the order KiCad writes them, and the job file's last
    public func gerbers(_ board: PlotBoard, layers: [String], options: BoardPlotOptions = BoardPlotOptions(),
                        jobFile: Bool = true) -> [(name: String, text: String)] {
        let wanted = Set(layers.compactMap { BoardDRC.layerID($0) }).intersection(board.enabledLayers)
        var out: [(name: String, text: String)] = []
        var plotted: [(layer: Int, name: String)] = []
        for layer in BoardPlot.uiOrder(wanted, board) {
            let ext = options.useProtelExtensions ? BoardPlot.protelExtension(layer) : "gbr"
            let name = BoardPlot.plotFileName(board, suffix: board.shownNames[layer] ?? "", ext: ext)
            out.append((name, BoardPlot.gerber(board, layer: layer, options: options, version: version, date: date, timeZone: timeZone)))
            plotted.append((layer, name))
        }
        if jobFile {
            let name = BoardPlot.plotFileName(board, suffix: "job", ext: "gbrjob")
            out.append((name, GerberJobFile.text(board, files: plotted, version: version, date: date, timeZone: timeZone)))
        }
        return out
    }

    /// The whole set for a board house, in `folder`, as KiCadFabrication.package makes it with kicad-cli, made here:
    /// the Gerbers and drill files (in a folder of their own, zipped together for upload; with the extensions and the
    /// drill files `maker` asks for), the position file and the bill of materials for assembly (as `maker` names
    /// their columns), and the port's design rules check of the board, its zones filled. A STEP model, a picture of
    /// the board and the drill map need KiCad: they are not made. `unsupported` names what the board has that the
    /// writers do not make as KiCad does (the files may differ from KiCad's there).
    public func package(_ boardFile: URL, into folder: URL, maker: KiCadFabrication.Maker = .generic,
                        bom: [KiCadFabrication.BOMLine] = []) throws -> (package: KiCadFabrication.Package, unsupported: [String]) {
        let board = try read(boardFile)
        let name = board.baseName
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let gerberFolder = folder.appendingPathComponent("gerbers")
        try? fm.removeItem(at: gerberFolder)
        try fm.createDirectory(at: gerberFolder, withIntermediateDirectories: true)
        var options = BoardPlotOptions()
        options.subtractMaskFromSilk = true
        options.useProtelExtensions = maker != .generic
        func write(_ files: [(name: String, text: String)]) throws -> [URL] {
            try files.map { file in
                let url = gerberFolder.appendingPathComponent(file.name)
                try file.text.write(to: url, atomically: true, encoding: .utf8)
                return url
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let gerbers = try write(self.gerbers(board, layers: Self.fabricationLayers(board), options: options))
        let drill = try write(self.drill(board, separate: maker != .jlcpcb))
        var package = KiCadFabrication.Package(folder: folder, gerbers: gerbers, drill: drill)
        package.drc = BoardDRC(board: board.board, project: board.project, designRules: board.designRules).report()
        let zip = folder.appendingPathComponent("\(name)-gerbers.zip")
        try? fm.removeItem(at: zip)
        if (try? KiCadFabrication.zip(gerberFolder, to: zip)) != nil { package.zip = zip }
        let pos = folder.appendingPathComponent("\(name)-positions.csv")
        let positions = self.positions(board)
        try (maker == .jlcpcb ? KiCadFabrication.jlcpcbPositions(positions) : positions).write(to: pos, atomically: true, encoding: .utf8)
        package.positions = pos
        if !bom.isEmpty {
            let file = folder.appendingPathComponent("\(name)-bom.csv")
            try KiCadFabrication.bomCSV(bom, maker: maker).write(to: file, atomically: true, encoding: .utf8)
            package.bom = file
        }
        return (package, board.unsupported.sorted())
    }
}
