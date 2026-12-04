import Foundation
import KiCadKit

/// What the board's layers and objects are called in the interface: plain names ("Top Copper", "Board Outline",
/// "Unrouted Connections"), not the file format's ("F.Cu", "Edge.Cuts", "Ratsnest"). The board's files keep KiCad's
/// names; a layer the user has given a name of their own in KiCad keeps it here too.
enum PCBNames {
    /// A layer's name: the user's own for it, where it is not KiCad's default; else what the layer is
    static func layer(id: Int, name: String) -> String {
        guard let canonical = KiCadLayers.names[id] else { return name }
        if !name.isEmpty && name != canonical && name != kicadDefault(canonical) { return name }
        return layer(canonical)
    }

    /// A layer's plain name, by its name in the board's file
    static func layer(_ canonical: String) -> String {
        let side = canonical.hasPrefix("F.") ? "Top " : canonical.hasPrefix("B.") ? "Bottom " : ""
        switch canonical {
        case "F.Cu", "B.Cu": return side + "Copper"
        case "F.Adhes", "B.Adhes": return side + "Adhesive"
        case "F.Paste", "B.Paste": return side + "Solder Paste"
        case "F.SilkS", "B.SilkS": return side + "Silkscreen"
        case "F.Mask", "B.Mask": return side + "Solder Mask"
        case "F.CrtYd", "B.CrtYd": return side + "Courtyard"
        case "F.Fab", "B.Fab": return side + "Fabrication"
        case "Dwgs.User": return "Drawings"
        case "Cmts.User": return "Comments"
        case "Eco1.User": return "Engineering Changes 1"
        case "Eco2.User": return "Engineering Changes 2"
        case "Edge.Cuts": return "Board Outline"
        case "Margin": return "Margin"
        default:
            if canonical.hasPrefix("In"), canonical.hasSuffix(".Cu") { return "Inner \(canonical.dropFirst(2).dropLast(3)) Copper" }
            if canonical.hasPrefix("User.") { return "User \(canonical.dropFirst(5))" }
            return canonical
        }
    }

    /// The name KiCad gives a layer in a new board's layers table, beside its canonical one ("F.SilkS" is
    /// "F.Silkscreen" there)
    static func kicadDefault(_ canonical: String) -> String {
        switch canonical {
        case "F.Adhes": return "F.Adhesive"
        case "B.Adhes": return "B.Adhesive"
        case "F.SilkS": return "F.Silkscreen"
        case "B.SilkS": return "B.Silkscreen"
        case "F.CrtYd": return "F.Courtyard"
        case "B.CrtYd": return "B.Courtyard"
        case "Dwgs.User": return "User.Drawings"
        case "Cmts.User": return "User.Comments"
        case "Eco1.User": return "User.Eco1"
        case "Eco2.User": return "User.Eco2"
        default: return canonical
        }
    }

    /// The Objects tab's rows, by KiCad's titles for them: what each is called here, and what its eye shows
    static let objects: [String: (title: String, help: String)] = [
        "Tracks": ("Tracks", "Show tracks, and how opaque"),
        "Vias": ("Vias", "Show vias, and how opaque"),
        "Pads": ("Pads", "Show pads, and how opaque"),
        "Zones": ("Zones", "Show copper zones, and how opaque"),
        "Filled Shapes": ("Filled Shapes", "How opaque filled shapes are"),
        "Images": ("Images", "Show images placed on the board, and how opaque"),
        "Footprints Front": ("Top Footprints", "Show the footprints on top of the board"),
        "Footprints Back": ("Bottom Footprints", "Show the footprints underneath the board"),
        "Values": ("Values", "Show the footprints' values"),
        "References": ("References", "Show the footprints' references"),
        "Footprint Text": ("Footprint Text", "Show all of the footprints' text"),
        "Ratsnest": ("Unrouted Connections", "Show the connections still to route, as thin lines between pads"),
        "DRC Warnings": ("Rule Warnings", "Show the design rules check's warnings"),
        "DRC Errors": ("Rule Errors", "Show the design rules check's errors"),
        "DRC Exclusions": ("Excluded Violations", "Show the violations that have been excluded one by one"),
        "Anchors": ("Origins", "Show footprints' and texts' origins as crosses"),
        "Points": ("Snap Points", "Show snap points as crosses"),
        "Locked Item Shadow": ("Locked Items", "Show a shadow on locked items"),
        "Colliding Courtyards": ("Colliding Courtyards", "Show where footprints' courtyards collide"),
        "Board Area Shadow": ("Board Area", "Show the board's area as a shadow"),
        "Drawing Sheet": ("Drawing Sheet", "Show the drawing sheet's border and title block"),
        "Grid": ("Grid", "Show the grid's dots"),
    ]

    /// The built-in layer presets, by KiCad's names for them
    static func preset(_ name: String) -> String {
        name.replacingOccurrences(of: "Front", with: "Top").replacingOccurrences(of: "Back", with: "Bottom")
    }
}
