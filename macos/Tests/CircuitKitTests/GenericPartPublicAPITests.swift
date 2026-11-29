import XCTest
import CircuitKit
import KiCadKit

/// What the app uses of parts without simulation models, used as the app uses it: from outside the modules, without
/// `@testable`. A member the app needs that is not public does not compile here (the app itself is only compiled on a
/// Mac).
final class GenericPartPublicAPITests: XCTestCase {
    func testWhatTheAppUsesIsPublic() throws {
        // the catalog: KiCad's libraries found, indexed and searched, a symbol read for placing
        let library = KiCadSymbolLibrary(libraries: [], cacheFolder: nil)
        let entries: [KiCadSymbolLibrary.Entry] = library.allEntries()
        XCTAssertEqual(KiCadSymbolLibrary.search(entries, "usb", limit: 40), [])
        if let installation = KiCadInstallation.find() { _ = KiCadSymbolLibrary(installation: installation, cacheFolder: nil).libraryNames }
        let entry = KiCadSymbolLibrary.Entry(library: "Library", name: "Name")
        XCTAssertEqual(entry.id, "Library:Name")
        _ = (entry.name, entry.library, entry.summary)
        XCTAssertNil(try? library.symbol(entry.id))

        // New Part…: a box of the user's own, saved in the user's library
        let type = KiCadSymbol.PinType(token: "power_in") ?? .passive
        let symbol = PartDefinition.boxSymbol(name: "Mine", reference: "U", footprint: "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", datasheet: "", description: "A part",
                                              left: [PartDefinition.BoxPin(name: "VDD", number: "1", type: type), PartDefinition.BoxPin(name: "~{CS}", number: "2")],
                                              right: [PartDefinition.BoxPin(name: "OUT", number: "3", type: .output)], top: [], bottom: [])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jspice-public-" + UUID().uuidString).appendingPathComponent("JSpice.kicad_sym")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(PartLibrary.file.pathExtension, "kicad_sym")
        try PartLibrary.save(symbol, in: file)
        XCTAssertEqual(PartLibrary.all(in: file).map(\.name), ["Mine"])
        try PartLibrary.delete(named: "Mine", in: file)
        XCTAssertEqual(PartLibrary.all(in: file).map(\.name), [])
        _ = (symbol.name, symbol.referencePrefix, symbol.footprint, symbol.datasheet, symbol.summary, symbol.keywords, symbol.footprintFilters)
        for pin in symbol.pins(unit: 1) {
            _ = (pin.orientation == .right, pin.position.x, pin.position.y, pin.number, pin.shownName, pin.shownNumber, pin.visible,
                 pin.type == .passive, pin.type.token, pin.type.title)
        }

        // the editor and the canvas: the next unit placed, the package's fields changed
        var circuit = Circuit()
        let part = PartDefinition(library: "", symbol: symbol)
        let next = circuit.nextUnit(of: part)
        var element = Element(kind: .part, a: .zero, b: GridPoint(1, 0))
        element.part = part.unit(next.unit)
        element.name = next.name
        let id = circuit.add(element)
        XCTAssertEqual(element.posts.count, 3)
        _ = (part.libraryID, part.library, part.unitCount, part.unitSuffix, part.unit, part.bodyStyle, part.value, part.footprint, part.datasheet)
        circuit.updatePackage(of: id) { $0.value = "Changed"; $0.footprint = "Lib:Footprint"; $0.datasheet = "https://example.com" }
        XCTAssertEqual(circuit[id]?.part?.value, "Changed")
        XCTAssertEqual(circuit.unsimulatedParts, ["U1"])
        XCTAssertEqual(circuit[id]?.packageReference, "U1")
        XCTAssertEqual(circuit[id]?.isSimulated, false)
        XCTAssertEqual(part.with(symbol: symbol).symbol.name, "Mine")
        XCTAssertFalse(ElementKind.part.isPlaceable)

        // the renderer: KiCad's drawing of the unit, and where it goes on the canvas
        let graphics: KiCadSymbolGraphics = part.symbol.graphics(unit: part.unit, bodyStyle: part.bodyStyle)
        let axes = element.partAxes
        _ = (axes.x.x, axes.x.y, axes.y.x, axes.y.y, part.unitsPerGrid, part.origin.x, part.origin.y, part.place(of: KiCadSymbolPoint(0, 0)))
        _ = (part.bounds.minX, part.bounds.minY, part.bounds.maxX, part.bounds.maxY, part.terminals.map(\.place), part.terminals.map(\.name))
        XCTAssertFalse(graphics.lines.isEmpty)
        for line in graphics.lines {
            _ = (line.points, line.closed, line.width, line.style, line.fill, line.strokeColor?.red, line.fillColor?.alpha, line.role == .pin, line.cornerRadius)
        }
        for circle in graphics.circles { _ = (circle.center, circle.radius, circle.width, circle.fill, circle.strokeColor, circle.fillColor) }
        for arc in graphics.arcs { _ = (arc.center, arc.radius, arc.startAngle, arc.endAngle, arc.width, arc.fill, arc.strokeColor, arc.fillColor) }
        for bezier in graphics.beziers {
            _ = (bezier.start, bezier.control1, bezier.control2, bezier.end, bezier.width, bezier.fill, bezier.strokeColor, bezier.fillColor)
        }
        var overbars = 0
        for label in graphics.labels {
            _ = (label.position, label.vertical, label.horizontal == .left, label.verticalJustify == .bottom, label.size, label.bold, label.color?.green,
                 label.role == .pinNumber)
            overbars += KiCadSymbol.plainText(label.text).overbars.count
        }
        XCTAssertEqual(overbars, 1, "~{CS}")
        for fill in [KiCadSymbol.FillType.none, .outline, .background, .color, .hatch, .reverseHatch, .crossHatch] { _ = fill.token }
        for style in [KiCadSymbol.LineStyle.default, .solid, .dash, .dot, .dashDot, .dashDotDot] { _ = style.token }

        // the footprint chooser's filter
        XCTAssertTrue(KiCadFootprintFilter.matches("Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", filters: ["SOIC*3.9x4.9mm*"]))
    }
}
