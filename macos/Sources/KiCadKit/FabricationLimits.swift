import Foundation

/// A board house's manufacturing limits for one of its services, as design rules: each limit with the page of the
/// house's own it was read from and the day it was read, held the way KiCad holds such limits: as the Board Setup's
/// constraints in the project file (board.design_settings.rules of the .kicad_pro: min_clearance, min_track_width…)
/// and, for what the constraints cannot say (a plated pad's ring, a slot's width, a hole's distance to a track), as
/// custom rules in a section of the rules file (the .kicad_dru) marked off so that it can be replaced, as the rule
/// sets board houses publish for KiCad do it.
///
/// Every number here was read from the house's own pages on the day its source gives (`Source.fetched`); none is
/// from memory. A limit a house's pages do not state is not here.
public struct FabricationLimits: Sendable, Identifiable {
    /// Where a limit was read: a page of the board house's own, and the day it was fetched
    public struct Source: Sendable, Hashable {
        public let title: String
        public let url: String
        /// The day the page was fetched (ISO 8601)
        public let fetched: String

        public init(title: String, url: String, fetched: String) {
            (self.title, self.url, self.fetched) = (title, url, fetched)
        }
    }

    /// A custom rule of the rules file: its constraint (a .kicad_dru constraint's keyword), the layers it is for
    /// ("outer", "inner", or a layer's name with wildcards) and its condition. Limits whose rules have one name, layer
    /// and condition are written as one rule of several constraints (KiCad's own check of a rules file asks that
    /// rules of one condition be one rule).
    public struct Rule: Sendable, Hashable {
        public let name: String
        public let constraint: String
        public let layer: String?
        public let condition: String?

        public init(name: String, constraint: String, layer: String? = nil, condition: String? = nil) {
            (self.name, self.constraint, self.layer, self.condition) = (name, constraint, layer, condition)
        }
    }

    /// One limit: a least (or greatest) size or distance in millimetres, held as a Board Setup constraint or as a
    /// custom rule
    public struct Limit: Sendable, Identifiable, Hashable {
        /// Its name among its service's limits
        public let id: String
        public let title: String
        public let millimetres: Double
        /// A greatest size, not a least one
        public let isMaximum: Bool
        /// The Board Setup constraint it is (a key of the project's board.design_settings.rules), or nil for a custom
        /// rule
        public let constraint: String?
        public let rule: Rule?
        public let source: Source
        /// What the source says, in its words
        public let statement: String

        /// A limit held as a Board Setup constraint
        public init(_ id: String, _ title: String, _ millimetres: Double, constraint: String, _ source: Source, _ statement: String) {
            (self.id, self.title, self.millimetres, self.isMaximum) = (id, title, millimetres, false)
            (self.constraint, self.rule, self.source, self.statement) = (constraint, nil, source, statement)
        }

        /// A limit held as a custom rule
        public init(_ id: String, _ title: String, _ millimetres: Double, rule: Rule, maximum: Bool = false, _ source: Source,
                    _ statement: String) {
            (self.id, self.title, self.millimetres, self.isMaximum) = (id, title, millimetres, maximum)
            (self.constraint, self.rule, self.source, self.statement) = (nil, rule, source, statement)
        }
    }

    public let maker: KiCadFabrication.Maker
    /// The service's name among its house's
    public let service: String
    public let title: String
    /// The copper layer counts the service makes
    public let copperLayers: ClosedRange<Int>
    public let limits: [Limit]
    /// What the house's pages say that is not held as a rule here, and why
    public let notes: [String]

    public var id: String { maker.rawValue + "." + service }

    public init(maker: KiCadFabrication.Maker, service: String, title: String, copperLayers: ClosedRange<Int>, limits: [Limit],
                notes: [String] = []) {
        (self.maker, self.service, self.title, self.copperLayers, self.limits, self.notes) =
            (maker, service, title, copperLayers, limits, notes)
    }

    /// The sources its limits were read from, in the order they are first used
    public var sources: [Source] {
        var seen: Set<Source> = []
        return limits.map(\.source).filter { seen.insert($0).inserted }
    }

    // MARK: - The Board Setup's constraints

    /// KiCad's own values for the constraints a project does not have (BOARD_DESIGN_SETTINGS' parameters as KiCad
    /// 10.0.8 declares them: include/board_design_settings.h and pcbnew/board_design_settings.cpp; the minimum
    /// annular width its constructor's, 0.1 mm, which the design settings keep where a project leaves it out), mm
    public static let kicadDefaults: [String: Double] = [
        "min_clearance": 0.0, "min_connection": 0.0, "min_track_width": 0.2, "min_via_annular_width": 0.1,
        "min_via_diameter": 0.5, "min_through_hole_diameter": 0.3, "min_microvia_diameter": 0.2, "min_microvia_drill": 0.1,
        "min_hole_to_hole": 0.25, "min_hole_clearance": 0.25, "min_silk_clearance": 0.0, "min_text_height": 0.8,
        "min_text_thickness": 0.08, "min_copper_edge_clearance": 0.5,
    ]

    /// A constraint's title as KiCad's Board Setup has it
    public static func constraintTitle(_ key: String) -> String {
        switch key {
        case "min_clearance": return "Minimum clearance"
        case "min_connection": return "Minimum connection width"
        case "min_track_width": return "Minimum track width"
        case "min_via_annular_width": return "Minimum annular width"
        case "min_via_diameter": return "Minimum via diameter"
        case "min_through_hole_diameter": return "Minimum through hole"
        case "min_microvia_diameter": return "Minimum uVia diameter"
        case "min_microvia_drill": return "Minimum uVia hole"
        case "min_hole_to_hole": return "Hole to hole clearance"
        case "min_hole_clearance": return "Copper to hole clearance"
        case "min_silk_clearance": return "Minimum silkscreen item clearance"
        case "min_text_height": return "Minimum silkscreen text height"
        case "min_text_thickness": return "Minimum silkscreen text thickness"
        case "min_copper_edge_clearance": return "Copper to edge clearance"
        default: return key
        }
    }

    /// The project's constraints (board.design_settings.rules), as they are
    static func rules(of project: [String: Any]?) -> [String: Any] {
        ((project?["board"] as? [String: Any])?["design_settings"] as? [String: Any])?["rules"] as? [String: Any] ?? [:]
    }

    /// A constraint's value in a project, mm: the project's own, or KiCad's for a project without it
    public static func constraint(_ key: String, in project: [String: Any]?) -> Double {
        (rules(of: project)[key] as? NSNumber)?.doubleValue ?? kicadDefaults[key] ?? 0
    }

    /// A length in mm to the whole nanometre, as KiCad keeps it
    static func nm(_ mm: Double) -> Double { (mm * 1e6).rounded() / 1e6 }

    /// How a limit stands against a board's rules as they are
    public enum Standing: Sendable, Equatable {
        /// The board's rule asks less than the house does: applying the limit tightens it
        case looser
        /// The board's rule asks just what the house does
        case same
        /// The board's rule asks more than the house does: applying the limit leaves it (unless asked to loosen it)
        case tighter
        /// A custom rule of the house's the rules file does not have
        case missing
    }

    /// A limit against a board's rules: the board's own value of it (a constraint's, mm; nil for a custom rule), and
    /// how it stands
    public struct Comparison: Sendable, Identifiable {
        public let limit: Limit
        public let current: Double?
        public let standing: Standing
        public var id: String { limit.id }
    }

    /// Each limit against the board's rules as they are: its project's constraints, and its rules file's text
    public func comparison(project: [String: Any]?, designRules: String?) -> [Comparison] {
        let applied = Self.section(in: designRules ?? "")
        return limits.map { limit in
            if let key = limit.constraint {
                let current = Self.nm(Self.constraint(key, in: project))
                let house = Self.nm(limit.millimetres)
                return Comparison(limit: limit, current: current, standing: current < house ? .looser : current == house ? .same : .tighter)
            }
            return Comparison(limit: limit, current: nil, standing: applied == rulesSection ? .same : .missing)
        }
    }

    /// Whether the board's rules are at least the house's: no constraint looser than its limit, and each of its
    /// custom rules in the rules file
    public func isMet(project: [String: Any]?, designRules: String?) -> Bool {
        comparison(project: project, designRules: designRules).allSatisfy { $0.standing == .same || $0.standing == .tighter }
    }

    /// The house's limits applied to a project's constraints: each constraint looser than its limit made the limit
    /// (the board's own kept where it is already as tight or tighter); with `loosening`, each made the limit whatever
    /// it was. The constraints that changed, by key.
    @discardableResult
    public func apply(to project: inout [String: Any], loosening: Bool = false) -> [String] {
        var board = project["board"] as? [String: Any] ?? [:]
        var design = board["design_settings"] as? [String: Any] ?? [:]
        var rules = design["rules"] as? [String: Any] ?? [:]
        var changed: [String] = []
        for limit in limits {
            guard let key = limit.constraint else { continue }
            let current = Self.nm((rules[key] as? NSNumber)?.doubleValue ?? Self.kicadDefaults[key] ?? 0)
            let house = Self.nm(limit.millimetres)
            let next = loosening ? house : max(current, house)
            if next != current { changed.append(key) }
            // (written whether or not it changed: a project without the key has KiCad's value of it, which this is)
            rules[key] = next
        }
        design["rules"] = rules
        board["design_settings"] = design
        project["board"] = board
        return changed
    }

    // MARK: - The rules file's section

    /// The line a section of board house limits starts with in a rules file, and the one it ends with: what is
    /// between them is the house's, and is replaced whole
    public static let sectionStart = "# >>> Board house limits (JSpice):"
    public static let sectionEnd = "# <<< Board house limits (JSpice)"

    static func format(_ mm: Double) -> String {
        var s = String(format: "%.6f", mm)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// A custom rule's text, as the rules file has it: the rule of `limits`, which are of one rule (one name, layer
    /// and condition), each constraint with its least and greatest values
    public static func ruleText(_ limits: [Limit], maker: KiCadFabrication.Maker) -> String {
        guard let rule = limits.first?.rule else { return "" }
        var text = "(rule \"\(maker.title): \(rule.name)\""
        var keywords: [String] = []
        for limit in limits { if let k = limit.rule?.constraint, !keywords.contains(k) { keywords.append(k) } }
        for keyword in keywords {
            let values = limits.filter { $0.rule?.constraint == keyword }
                .map { "(\($0.isMaximum ? "max" : "min") \(format($0.millimetres))mm)" }
            text += "\n\t(constraint \(keyword) \(values.joined(separator: " ")))"
        }
        if let layer = rule.layer { text += "\n\t(layer \(layer == "outer" || layer == "inner" ? layer : "\"\(layer)\""))" }
        if let condition = rule.condition { text += "\n\t(condition \"\(condition)\")" }
        return text + ")"
    }

    /// The custom rules' limits, those of one rule together, in the order their rules are first met
    var ruleGroups: [[Limit]] {
        var groups: [[Limit]] = []
        for limit in limits {
            guard let rule = limit.rule else { continue }
            if let i = groups.firstIndex(where: { g in
                g[0].rule.map { $0.name == rule.name && $0.layer == rule.layer && $0.condition == rule.condition } ?? false
            }) {
                groups[i].append(limit)
            } else {
                groups.append([limit])
            }
        }
        return groups
    }

    /// The custom rules of the limits the constraints cannot hold, as a section of a rules file: marked off, each
    /// rule after a comment with what its source says and where; nil for a service with none
    public var rulesSection: String? {
        let custom = limits.filter { $0.rule != nil }
        guard !custom.isEmpty else { return nil }
        var lines = ["\(Self.sectionStart) \(maker.title), \(title)"]
        lines.append("# What the Board Setup's constraints cannot hold of \(maker.title)'s limits. This section is replaced whole when")
        lines.append("# the limits are applied again: keep rules of your own outside it (after it, to have them go before these).")
        for source in sources where custom.contains(where: { $0.source == source }) {
            lines.append("# Read \(source.fetched) from \(source.url)")
        }
        for group in ruleGroups {
            var said: [String] = []
            for limit in group where !said.contains(limit.statement) { said.append(limit.statement) }
            for statement in said { lines.append("# \(statement.replacingOccurrences(of: "\n", with: " "))") }
            lines.append(Self.ruleText(group, maker: maker))
        }
        lines.append(Self.sectionEnd)
        return lines.joined(separator: "\n")
    }

    /// The section of board house limits a rules file has, or nothing
    public static func section(in text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix(sectionStart) }),
              let end = lines[start...].firstIndex(where: { $0.hasPrefix(sectionEnd) }) else { return "" }
        return lines[start...end].joined(separator: "\n")
    }

    /// The house and service a rules file's section says it is of ("JLCPCB, 2 layers, 1 oz"), or nil
    public static func sectionTitle(in text: String) -> String? {
        guard let line = text.components(separatedBy: "\n").first(where: { $0.hasPrefix(sectionStart) }) else { return nil }
        return String(line.dropFirst(sectionStart.count)).trimmingCharacters(in: .whitespaces)
    }

    /// A rules file's text without its section of board house limits
    public static func removingSection(from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while let start = lines.firstIndex(where: { $0.hasPrefix(sectionStart) }) {
            let end = lines[start...].firstIndex(where: { $0.hasPrefix(sectionEnd) }) ?? lines.count - 1
            lines.removeSubrange(start...end)
        }
        return lines.joined(separator: "\n")
    }

    /// A board's rules file with this service's custom rules as its section of board house limits, in place of any
    /// it had: right after the file's version, before the board's own rules, which then go before the house's where
    /// both are for the same items (KiCad takes the last rule that applies). `text` nil or empty for a board with no
    /// rules file. For a service with no custom rules, the file without the section.
    public func designRules(applyingTo text: String?) -> String {
        var rest = Self.removingSection(from: text ?? "")
        if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { rest = "(version 1)\n" }
        guard let section = rulesSection else { return rest }
        var lines = rest.components(separatedBy: "\n")
        // after the version (the first line that is not a comment or empty must be it)
        let version = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("(version") }
        let at = version.map { $0 + 1 } ?? 0
        lines.insert(contentsOf: section.components(separatedBy: "\n"), at: at)
        if version == nil { lines.insert("(version 1)", at: 0) }
        var out = lines.joined(separator: "\n")
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    // MARK: - Checking a board against a house's limits alone

    /// KiCad's keys of the violations a limit's constraint gives rise to
    public static func violationTypes(of constraint: String) -> [String] {
        switch constraint {
        case "min_clearance", "clearance": return ["clearance"]
        case "min_track_width", "track_width": return ["track_width"]
        case "min_via_annular_width", "annular_width": return ["annular_width"]
        case "min_via_diameter", "via_diameter": return ["via_diameter"]
        case "min_through_hole_diameter", "hole_size": return ["drill_out_of_range"]
        case "min_microvia_diameter": return ["via_diameter"]
        case "min_microvia_drill": return ["microvia_drill_out_of_range"]
        case "min_hole_to_hole", "hole_to_hole": return ["hole_to_hole"]
        case "min_hole_clearance", "hole_clearance": return ["hole_clearance"]
        case "min_copper_edge_clearance", "edge_clearance": return ["copper_edge_clearance"]
        case "min_silk_clearance", "silk_clearance": return ["silk_overlap"]
        case "min_text_height", "text_height": return ["text_height"]
        case "min_text_thickness", "text_thickness": return ["text_thickness"]
        case "min_connection": return ["connection_width"]
        default: return []
        }
    }

    /// The kinds of violation that are of this service's limits
    public var violationTypes: Set<String> {
        Set(limits.flatMap { Self.violationTypes(of: $0.constraint ?? $0.rule?.constraint ?? "") })
    }

    /// A board's project and rules file as they would be were the house's limits its only rules, for checking the
    /// board against them alone: the project's constraints the house's (each made its limit, tighter or looser), its
    /// net classes' clearances nothing (the house's least clearance is then the one that counts), the checks of the
    /// house's limits errors whatever the project made of them, and the rules file the house's section alone
    public func alone(project: [String: Any]?) -> (project: [String: Any], designRules: String) {
        var p = project ?? [:]
        apply(to: &p, loosening: true)
        if var settings = p["net_settings"] as? [String: Any], let classes = settings["classes"] as? [[String: Any]] {
            settings["classes"] = classes.map { c -> [String: Any] in
                var c = c
                c["clearance"] = 0.0
                return c
            }
            p["net_settings"] = settings
        }
        var board = p["board"] as? [String: Any] ?? [:]
        var design = board["design_settings"] as? [String: Any] ?? [:]
        var severities = design["rule_severities"] as? [String: Any] ?? [:]
        for type in violationTypes { severities[type] = "error" }
        design["rule_severities"] = severities
        board["design_settings"] = design
        p["board"] = board
        return (p, designRules(applyingTo: nil))
    }

    /// Of a design rules check made on `alone`'s project and rules, the violations that are of the house's limits
    public func violations(in report: KiCadFabrication.DRCReport) -> [KiCadFabrication.Violation] {
        let types = violationTypes
        return report.violations.filter { types.contains($0.type) }
    }
}

// MARK: - The houses' services

extension KiCadFabrication.Maker {
    /// The services of the board house whose limits are known, each with its limits; none for no house in particular
    public var services: [FabricationLimits] {
        switch self {
        case .generic: return []
        case .jlcpcb: return FabricationLimits.jlcpcb
        case .pcbway: return FabricationLimits.pcbway
        case .oshpark: return FabricationLimits.oshpark
        }
    }

    /// The service to start with for a board of `copperLayers` copper layers: the house's first that makes them, or
    /// (for a count none of its services here makes) the first of those that come nearest
    public func service(copperLayers: Int) -> FabricationLimits? {
        func distance(_ s: FabricationLimits) -> Int {
            max(0, s.copperLayers.lowerBound - copperLayers, copperLayers - s.copperLayers.upperBound)
        }
        var best: FabricationLimits?
        for s in services where best.map({ distance(s) < distance($0) }) ?? true { best = s }
        return best
    }
}

extension FabricationLimits {
    private typealias L = Limit

    // MARK: JLCPCB

    /// JLCPCB's capabilities page for rigid boards, fetched 2026-11-29
    static let jlcpcbPage = Source(title: "JLCPCB: PCB Manufacturing & Assembly Capabilities (Rigid PCB Capabilities)",
                                   url: "https://jlcpcb.com/capabilities/pcb-capabilities", fetched: "2026-11-29")

    /// JLCPCB's limits for a service: `multilayer` for four layers and more, `twoOunce` for 2 oz copper
    private static func jlcpcbLimits(multilayer: Bool, twoOunce: Bool) -> [Limit] {
        let s = jlcpcbPage
        let track: Double, trackSays: String
        switch (multilayer, twoOunce) {
        case (false, false): (track, trackSays) = (0.10, "Min. track width and spacing (1 oz): 1- and 2-layer: 0.10 / 0.10 mm (4 / 4 mil)")
        case (true, false): (track, trackSays) = (0.09, "Min. track width and spacing (1 oz): Multilayer: 0.09 / 0.09 mm (3.5 / 3.5 mil). 3 mil is acceptable in BGA fan-outs.")
        case (false, true): (track, trackSays) = (0.16, "Min. track width and spacing (2 oz): 2-layer: 0.16 / 0.16 mm (6.5 / 6.5 mil)")
        case (true, true): (track, trackSays) = (0.15, "Min. track width and spacing (2 oz): Multilayer: 0.15 / 0.15 mm (6 / 6 mil)")
        }
        let ring: Double, ringSays: String
        switch (multilayer, twoOunce) {
        case (false, false): (ring, ringSays) = (0.18, "PTH annular ring: 2-layer: 1 oz: Recommended 0.25 mm or above; absolute minimum 0.18 mm")
        case (true, false): (ring, ringSays) = (0.15, "PTH annular ring: Multilayer: 1 oz: Recommended 0.20 mm or above; absolute minimum 0.15 mm")
        case (false, true): (ring, ringSays) = (0.254, "PTH annular ring: 2-layer: 2 oz: 0.254 mm or above")
        case (true, true): (ring, ringSays) = (0.254, "PTH annular ring: Multilayer: 2 oz: 0.254 mm or above")
        }
        let layers = multilayer ? "Multilayer" : "2-layer"
        var limits = [
            L("track_width", "Track width", track, constraint: "min_track_width", s, trackSays),
            L("clearance", "Spacing", track, constraint: "min_clearance", s, trackSays),
            L("hole", "Drill diameter", 0.15, constraint: "min_through_hole_diameter", s,
              "Drill Diameter: \(layers): 0.15 – 6.3 mm (0.1mm microvias only available for board thickness ≤1mm; ENIG/OSP surface finish required)"),
            L("via_diameter", "Via diameter", 0.25, constraint: "min_via_diameter", s,
              "Min. Via hole size/diameter: \(layers): 0.15\(multilayer ? " mm" : "mm") hole size / 0.25\(multilayer ? " mm" : "mm") via diameter"),
            L("via_annular", "Via annular ring", 0.05, constraint: "min_via_annular_width", s,
              "Min. Via hole size/diameter: ① Via diameter should be 0.1mm(0.15mm preferred) larger than Via hole size."),
            L("hole_to_hole", "Via hole to hole", 0.2, constraint: "min_hole_to_hole", s, "Via Hole-to-Hole Spacing: 0.2mm"),
            L("hole_clearance", "Via hole to track", 0.2, constraint: "min_hole_clearance", s, "Via hole to Track: 0.2mm; NPTH to Track: 0.2mm"),
            L("edge_clearance", "Copper to board edge", 0.2, constraint: "min_copper_edge_clearance", s,
              "Outline: Routed: ① Copper clearance from routed board edges: ≧0.2 mm"),
            L("text_thickness", "Legend line width", 0.15, constraint: "min_text_thickness", s,
              "Legend: Minimum Line Width: ≥0.15mm. Characters width less than 0.15mm will be unidentifiable."),
            L("text_height", "Legend text height", 1.0, constraint: "min_text_height", s,
              "Legend: Minimum text height: 40 mil (1.0mm). Characters height less than 40 mil(1.0mm) will be unidentifiable."),
            L("pth_annular", "Plated hole's annular ring", ring,
              rule: Rule(name: "PTH annular ring", constraint: "annular_width", condition: "A.Type == 'Pad' && A.isPlated()"), s, ringSays),
            L("npth_hole", "Non-plated hole", 0.5,
              rule: Rule(name: "Non-plated hole", constraint: "hole_size", condition: "A.Pad_Type == 'NPTH, mechanical'"), s,
              "Min. Non-plated holes: 0.50mm"),
            L("plated_slot", "Plated slot's width", multilayer ? 0.35 : 0.5,
              rule: Rule(name: "Plated slot width", constraint: "hole_size", condition: "A.Hole_Size_X != A.Hole_Size_Y && A.isPlated()"), s,
              "Min. Plated Slots Width: 2-layer: 0.5mm; Multi-layer: 0.35mm"),
            L("npth_slot", "Non-plated slot's width", 1.0,
              rule: Rule(name: "Non-plated slot width", constraint: "hole_size",
                         condition: "A.Hole_Size_X != A.Hole_Size_Y && A.Pad_Type == 'NPTH, mechanical'"), s,
              "Min. Non-Plated Slots: 1.0mm. The minimum Non-Plated Slot Width is 1.0mm"),
            L("castellated_hole", "Castellated hole", 0.5,
              rule: Rule(name: "Castellated hole", constraint: "hole_size", condition: "A.Fabrication_Property == 'Castellated pad'"), s,
              "Min. Castellated Holes: 0.5mm. ① Hole diameter (Φ): ≥ 0.5 mm"),
            L("pad_hole_to_hole", "Pad hole to hole", 0.45,
              rule: Rule(name: "Pad hole to hole", constraint: "hole_to_hole", condition: "A.Type == 'Pad' && B.Type == 'Pad'"), s,
              "Pad Hole-to-Hole Spacing: 0.45mm"),
            L("pth_to_track", "Plated hole to track", 0.28,
              rule: Rule(name: "PTH to track", constraint: "hole_clearance",
                         condition: "A.Type == 'Pad' && A.isPlated() && B.Type == 'Track'"), s,
              "PTH to Track: 0.28mm. 0.35mm is recommended, minimum 0.28mm"),
        ]
        // (a rule goes before the Board Setup's constraint: where the service's spacing is no less than the 0.15 mm
        // between surface-mount pads, as with 2 oz copper, the spacing is what counts, and the pads have no rule)
        if track < 0.15 {
            limits.append(L("smd_pad_to_pad", "SMD pad to pad", 0.15,
                            rule: Rule(name: "SMD pad to pad", constraint: "clearance",
                                       condition: "A.Pad_Type == 'SMD' && B.Pad_Type == 'SMD' && A.Net != B.Net"), s,
                            "SMD pad to pad clearance (different nets): 0.15mm"))
        }
        if multilayer {
            limits.append(L("inner_pth_to_copper", "Inner layer plated hole to copper", 0.3,
                            rule: Rule(name: "Inner layer PTH to copper", constraint: "hole_clearance", layer: "inner",
                                       condition: "A.Type == 'Pad' && A.isPlated()"), s,
                            "Inner layer PTH pad hole to copper clearance: 0.3mm"))
        }
        return limits
    }

    private static let jlcpcbNotes = [
        "SMD pad to pad clearance (0.15 mm) is a rule of its own only where the service's spacing is less (1 oz copper); with 2 oz copper the spacing (0.16 mm on 2 layers, 0.15 mm on more) is what counts between pads too.",
        "Soldermask bridge (0.10 mm for 1 oz green, red, yellow, blue and purple; 0.13 mm for black and white; 0.20 mm for 2 oz) is not applied: KiCad holds it as the solder mask's minimum web width, which changes what is plotted.",
        "Copper clearance from V-cut board edges (≧0.4 mm) is not applied: the limit here is the routed edge's (≧0.2 mm).",
        "Pad to silkscreen (0.15 mm), same-net track spacing (0.25 mm), hatched grid width and spacing (0.25 mm), BGA pads and trace coils are not applied.",
        "A 0.1 mm via hole in a 0.2 mm via is only for boards up to 1 mm thick with an ENIG or OSP finish: the limits here are the 0.15 mm hole's and the 0.25 mm via's.",
        "1-layer boards (holes from 0.3 mm, vias from 0.5 mm) have no service here.",
    ]

    static let jlcpcb: [FabricationLimits] = [
        FabricationLimits(maker: .jlcpcb, service: "2-layer-1oz", title: "2 layers, 1 oz", copperLayers: 2...2,
                          limits: jlcpcbLimits(multilayer: false, twoOunce: false), notes: jlcpcbNotes),
        FabricationLimits(maker: .jlcpcb, service: "multilayer-1oz", title: "4 layers and more, 1 oz", copperLayers: 4...32,
                          limits: jlcpcbLimits(multilayer: true, twoOunce: false), notes: jlcpcbNotes),
        FabricationLimits(maker: .jlcpcb, service: "2-layer-2oz", title: "2 layers, 2 oz", copperLayers: 2...2,
                          limits: jlcpcbLimits(multilayer: false, twoOunce: true), notes: jlcpcbNotes),
        FabricationLimits(maker: .jlcpcb, service: "multilayer-2oz", title: "4 layers and more, 2 oz", copperLayers: 4...32,
                          limits: jlcpcbLimits(multilayer: true, twoOunce: true), notes: jlcpcbNotes),
    ]

    // MARK: PCBWay

    /// PCBWay's capabilities page, fetched 2026-11-29
    static let pcbwayPage = Source(title: "PCBWay: PCB Capabilities (PCB Capabilities - Standard PCB)",
                                   url: "https://www.pcbway.com/capabilities.html", fetched: "2026-11-29")
    /// PCBWay's own rules file for KiCad (KiCAD_Custom_DRC_Rules_for_PCBWay.kicad_dru, "PCBWay Custom DRC for Kicad
    /// 7"), linked from its Design Rule Check page (https://www.pcbway.com/pcb_prototype/PCB_Design_Rule_Check.html),
    /// fetched 2026-11-29
    static let pcbwayRules = Source(title: "PCBWay Custom Design Rules for KiCad (KiCAD_Custom_DRC_Rules_for_PCBWay.kicad_dru, linked from PCBWay's Design Rule Check page)",
                                    url: "https://pcbwayfile.s3.us-west-2.amazonaws.com/web/230915/KiCAD_Custom_DRC_Rules_for_PCBWay.zip",
                                    fetched: "2026-11-29")

    /// PCBWay's limits for one of its rules file's choices of copper ("2-layer, 1oz copper", "2oz copper", "4-layer,
    /// 1oz and 0.5oz copper") and of vias ("2-layer standard", "4-layer standard"). A trace width or spacing of its
    /// file's that is no more than its capabilities page's 0.1 mm has no rule: a rule goes before the Board Setup's
    /// constraint, so one of less would let through what the page does not; the page's constraint is then what
    /// counts (`pcbwayLesser` says which those are).
    private static func pcbwayLimits(outer: (Double, Double), inner: (Double, Double), copper: String, viaDiameter: Double,
                                     vias: String) -> [Limit] {
        let page = pcbwayPage, file = pcbwayRules
        func f(_ v: Double) -> String { format(v) }
        func traces(_ which: String, _ v: (Double, Double)) -> [Limit] {
            let name = "Minimum Trace Width and Spacing (\(which) layer)"
            let says = "# \(copper): (rule \"\(name)\" (constraint track_width (min \(f(v.0))mm)) (constraint clearance (min \(f(v.1))mm)) (layer \(which)) (condition \"A.Type == 'track'\"))"
            var out: [Limit] = []
            if v.0 > 0.1 {
                out.append(L("\(which)_track_width", "Trace, \(which) layers", v.0,
                             rule: Rule(name: name, constraint: "track_width", layer: which, condition: "A.Type == 'Track'"), file, says))
            }
            if v.1 > 0.1 {
                out.append(L("\(which)_clearance", "Spacing, \(which) layers", v.1,
                             rule: Rule(name: name, constraint: "clearance", layer: which, condition: "A.Type == 'Track'"), file, says))
            }
            return out
        }
        let viaSays = "# \(vias): (rule \"Minimum Via Diameter and Hole Size\" (constraint hole_size (min 0.3mm)) (constraint via_diameter (min \(f(viaDiameter))mm)) (condition \"A.Type == 'via'\"))"
        let pthSays = "(rule \"PTH Hole Size\" (constraint hole_size (min 0.2mm) (max 6.35mm)) (condition \"A.Type != 'Via' && A.isPlated()\"))"
        let padSays = "(rule \"Pad Size\" (constraint hole_size (min 0.5mm)) (constraint annular_width (min 0.25mm)) (condition \"A.Type == 'Pad' && A.isPlated()\"))"
        let drillSays = "(rule \"drill hole size (mechanical)\" (constraint hole_size (min 0.15mm) (max 6.3mm)))"
        // (its file's two rules of one condition, "PTH to Track clearance" and "Pad to Track clearance", as one rule)
        let toTrack = "PTH to Track clearance and Pad to Track clearance"
        let toTrackCondition = "A.isPlated() && A.Type != 'Via' && B.Type == 'Track'"
        return [
            // the capabilities page's limits, as the Board Setup's constraints
            L("track_width", "Trace", 0.1, constraint: "min_track_width", page,
              "Min Trace: 0.1mm/4mil. Min manufacturable trace is 4mil(0.1mm)"),
            L("clearance", "Spacing", 0.1, constraint: "min_clearance", page, "Min Spacing: Min manufacturable spacing is 4mil(0.1mm)"),
            L("hole", "Drill size", 0.15, constraint: "min_through_hole_diameter", page,
              "Drill Sizes (CNC): 0.15-6.0mm. Min drill size is 0.15mm, max drill is 6.0mm. Any holes greater than 6mm or smaller than 0.2mm will be subject to extra charges."),
            L("via_annular", "Annular ring", 0.15, constraint: "min_via_annular_width", page,
              "Min Width of Annular Ring: 0.15mm(6mil). For pads with vias in the middle, Min width for Annular Ring is 0.15mm(6mil)."),
            L("text_thickness", "Legend character width", 0.15, constraint: "min_text_thickness", page,
              "Minimum Character Width(Legend): 0.15mm. Characters of less than 0.15mm wide will be too narrow to be identifiable."),
            L("text_height", "Legend character height", 0.8, constraint: "min_text_height", page,
              "Minimum Character Height (Legend): 0.8mm. Characters of less than 0.8mm high will be too small to be recognizable."),
        ] + traces("outer", outer) + traces("inner", inner) + [
            // PCBWay's rules file's rules, in its order (a later rule goes before an earlier one)
            L("drill_min", "Drill, least", 0.15, rule: Rule(name: "drill hole size (mechanical)", constraint: "hole_size"), file, drillSays),
            L("drill_max", "Drill, greatest", 6.3, rule: Rule(name: "drill hole size (mechanical)", constraint: "hole_size"),
              maximum: true, file, drillSays),
            L("via_hole", "Via hole", 0.3,
              rule: Rule(name: "Minimum Via Diameter and Hole Size", constraint: "hole_size", condition: "A.Type == 'Via'"), file, viaSays),
            L("via_diameter", "Via diameter", viaDiameter,
              rule: Rule(name: "Minimum Via Diameter and Hole Size", constraint: "via_diameter", condition: "A.Type == 'Via'"), file, viaSays),
            L("pth_hole_min", "Plated hole, least", 0.2,
              rule: Rule(name: "PTH Hole Size", constraint: "hole_size", condition: "A.Type != 'Via' && A.isPlated()"), file, pthSays),
            L("pth_hole_max", "Plated hole, greatest", 6.35,
              rule: Rule(name: "PTH Hole Size", constraint: "hole_size", condition: "A.Type != 'Via' && A.isPlated()"),
              maximum: true, file, pthSays),
            L("npth_hole", "Non-plated hole", 0.5,
              rule: Rule(name: "Minimum Non-plated Hole Size", constraint: "hole_size", condition: "A.Type == 'Pad' && !A.isPlated()"), file,
              "(rule \"Minimum Non-plated Hole Size\" (constraint hole_size (min 0.5mm)) (condition \"A.Type == 'pad' && !A.isPlated()\"))"),
            L("pad_hole", "Plated pad's hole", 0.5,
              rule: Rule(name: "Pad Size", constraint: "hole_size", condition: "A.Type == 'Pad' && A.isPlated()"), file, padSays),
            L("pad_annular", "Plated pad's annular ring", 0.25,
              rule: Rule(name: "Pad Size", constraint: "annular_width", condition: "A.Type == 'Pad' && A.isPlated()"), file, padSays),
            L("castellated_hole", "Castellated hole", 0.6,
              rule: Rule(name: "Minimum Castellated Hole Size", constraint: "hole_size",
                         condition: "A.Type == 'Pad' && A.Fabrication_Property == 'Castellated pad'"), file,
              "(rule \"Minimum Castellated Hole Size\" (constraint hole_size (min 0.6mm)) (condition \"A.Type == 'pad' && A.Fabrication_Property == 'Castellated pad'\"))"),
            L("plated_slot", "Plated slot's width", 0.5,
              rule: Rule(name: "Min. Plated Slot Width", constraint: "hole_size", condition: "(A.Hole_Size_X != A.Hole_Size_Y) && A.isPlated()"),
              file, "(rule \"Min. Plated Slot Width\" (constraint hole_size (min 0.5mm)) (condition \"(A.Hole_Size_X != A.Hole_Size_Y) && A.isPlated()\"))"),
            L("npth_slot", "Non-plated slot's width", 0.8,
              rule: Rule(name: "Min. Non-Plated Slot Width", constraint: "hole_size",
                         condition: "(A.Hole_Size_X != A.Hole_Size_Y) && !A.isPlated()"), file,
              "(rule \"Min. Non-Plated Slot Width\" (constraint hole_size (min 0.8mm)) (condition \"(A.Hole_Size_X != A.Hole_Size_Y) && !A.isPlated()\"))"),
            L("hole_to_hole", "Hole to hole, different nets", 0.5,
              rule: Rule(name: "hole to hole clearance (different nets)", constraint: "hole_to_hole", condition: "A.Net != B.Net"), file,
              "(rule \"hole to hole clearance (different nets)\" (constraint hole_to_hole (min 0.5mm)) (condition \"A.Net != B.Net\"))"),
            L("via_to_track", "Via hole to track", 0.254,
              rule: Rule(name: "via to track clearance", constraint: "hole_clearance", condition: "A.Type == 'Via' && B.Type == 'Track'"),
              file, "(rule \"via to track clearance\" (constraint hole_clearance (min 0.254mm)) (condition \"A.Type == 'via' && B.Type == 'track'\"))"),
            L("via_to_via", "Via hole to via hole, same net", 0.254,
              rule: Rule(name: "via to via clearance (same nets)", constraint: "hole_to_hole",
                         condition: "A.Type == 'Via' && B.Type == A.Type && A.Net == B.Net"), file,
              "(rule \"via to via clearance (same nets)\" (constraint hole_to_hole (min 0.254mm)) (condition \"A.Type == 'via' && B.Type == A.Type && A.Net == B.Net\"))"),
            L("pad_hole_to_hole", "Pad hole to pad hole, different nets", 0.5,
              rule: Rule(name: "pad to pad clearance (with hole, different nets)", constraint: "hole_to_hole",
                         condition: "A.Type == 'Pad' && B.Type == A.Type && A.Net != B.Net"), file,
              "(rule \"pad to pad clearance (with hole, different nets)\" (constraint hole_to_hole (min 0.5mm)) (condition \"A.Type == 'pad' && B.Type == A.Type && A.Net != B.Net\"))"),
            L("pad_to_pad", "Pad to pad", 0.127,
              rule: Rule(name: "pad to pad clearance (without hole, different nets)", constraint: "clearance",
                         condition: "A.Type == 'Pad' && B.Type == 'Pad'"), file,
              "(rule \"pad to pad clearance (without hole, different nets)\" (constraint clearance (min 0.127mm)) (condition \"A.Type == 'Pad' && B.Type == 'Pad'\"))"),
            L("npth_to_track", "Non-plated hole to track", 0.254,
              rule: Rule(name: "NPTH to Track clearance", constraint: "hole_clearance",
                         condition: "A.Pad_Type == 'NPTH, mechanical' && B.Type == 'Track'"), file,
              "(rule \"NPTH to Track clearance\" (constraint hole_clearance (min 0.254mm)) (condition \"A.Pad_Type == 'NPTH, mechanical' && B.Type == 'track'\"))"),
            L("npth_to_copper", "Non-plated hole to other copper", 0.2,
              rule: Rule(name: "NPTH with copper around", constraint: "hole_clearance",
                         condition: "A.Pad_Type == 'NPTH, mechanical' && B.Type != 'Track'"), file,
              "(rule \"NPTH with copper around\" (constraint hole_clearance (min 0.20mm)) (condition \"A.Pad_Type == 'NPTH, mechanical' && B.Type != 'track'\"))"),
            L("pth_to_track", "Plated hole to track", 0.33,
              rule: Rule(name: toTrack, constraint: "hole_clearance", condition: toTrackCondition), file,
              "(rule \"PTH to Track clearance\" (constraint hole_clearance (min 0.33mm)) (condition \"A.isPlated() && A.Type != 'Via' && B.Type == 'track'\"))"),
            L("pad_to_track", "Plated pad to track", 0.2,
              rule: Rule(name: toTrack, constraint: "clearance", condition: toTrackCondition), file,
              "(rule \"Pad to Track clearance\" (constraint clearance (min 0.2mm)) (condition \"A.isPlated() && A.Type != 'Via' && B.Type == 'track'\"))"),
            L("track_to_edge", "Track to board edge", 0.3,
              rule: Rule(name: "Trace to Outline", constraint: "edge_clearance", condition: "A.Type == 'Track'"), file,
              "#Default Routed Edge Clearance: (rule \"Trace to Outline\" (constraint edge_clearance (min 0.3mm)) (condition \"A.Type == 'track'\"))"),
        ]
    }

    /// What of a choice of copper's trace widths and spacings in PCBWay's rules file is no more than its capabilities
    /// page's 0.1 mm, said for the service's notes
    private static func pcbwayLesser(outer: (Double, Double), inner: (Double, Double), copper: String) -> [String] {
        var lesser: [String] = []
        if outer.0 <= 0.1 { lesser.append("outer layers' trace \(format(outer.0)) mm") }
        if outer.1 <= 0.1 { lesser.append("outer layers' spacing \(format(outer.1)) mm") }
        if inner.0 <= 0.1 { lesser.append("inner layers' trace \(format(inner.0)) mm") }
        if inner.1 <= 0.1 { lesser.append("inner layers' spacing \(format(inner.1)) mm") }
        guard !lesser.isEmpty else { return [] }
        return ["PCBWay's rules file's \"\(copper)\" has \(lesser.joined(separator: ", ")): no more than its capabilities page's 0.1 mm trace and spacing, which are what is applied there (a rule of less would let through what the page does not)."]
    }

    private static func pcbway(_ service: String, _ title: String, _ layers: ClosedRange<Int>, outer: (Double, Double),
                               inner: (Double, Double), copper: String, viaDiameter: Double, vias: String) -> FabricationLimits {
        FabricationLimits(maker: .pcbway, service: service, title: title, copperLayers: layers,
                          limits: pcbwayLimits(outer: outer, inner: inner, copper: copper, viaDiameter: viaDiameter, vias: vias),
                          notes: pcbwayLesser(outer: outer, inner: inner, copper: copper) + pcbwayNotes)
    }

    private static let pcbwayNotes = [
        "PCBWay's capabilities page and its own rules file for KiCad do not say the same of everything (a 0.1 mm trace on the page, 0.127 mm on a 2 layer board's outer layers in the file; a 0.15 mm annular ring on the page, a 0.3 mm hole in a 0.5 mm via in the file): both are applied, so that the stricter of the two counts.",
        "Its rules file's \"Minimum Text\" rule (0.15 mm thick, 0.8 mm high) is the capabilities page's legend limits, held as the Board Setup's constraints; its \"Pad to Silkscreen\" rule (0.15 mm) is not applied.",
        "Its rules file's \"4-layer advanced\" via choices (0.25 mm holes in 0.4 mm vias, 0.2 in 0.35, 0.15 in 0.3) and its V-cut edge clearance (0.4 mm) are not applied: the vias here are its \"standard\" ones, the edge its routed one.",
        "The capabilities page's Advanced PCB table (its process parameters by difficulty) is not applied.",
    ]

    static let pcbway: [FabricationLimits] = [
        pcbway("2-layer-1oz", "2 layers, 1 oz", 2...2, outer: (0.127, 0.127), inner: (0.1, 0.1), copper: "2-layer, 1oz copper",
               viaDiameter: 0.5, vias: "2-layer standard"),
        pcbway("4-layer", "4 layers, 1 oz outside and 0.5 oz inside", 4...4, outer: (0.09, 0.09), inner: (0.1, 0.09),
               copper: "4-layer , 1oz and 0.5oz copper", viaDiameter: 0.45, vias: "4-layer standard"),
        pcbway("2oz", "2 oz copper", 2...4, outer: (0.1524, 0.1778), inner: (0.1524, 0.1778), copper: "2oz copper",
               viaDiameter: 0.5, vias: "2-layer standard"),
    ]

    // MARK: OSH Park

    /// OSH Park's own table of KiCad's Board Setup constraints for its services, fetched 2026-11-29
    static let oshparkKiCad = Source(title: "OSH Park Docs: KiCad, Design Rule Setup (Design Rules > Constraints)",
                                     url: "https://docs.oshpark.com/design-tools/kicad/kicad-design-rules/", fetched: "2026-11-29")

    private static func oshparkService(_ path: String, _ name: String) -> Source {
        Source(title: "OSH Park Docs: \(name)", url: "https://docs.oshpark.com/services/\(path)/", fetched: "2026-11-29")
    }

    /// OSH Park's limits for a column of its KiCad constraints table (mils), with the board edge keepout and the
    /// least slot of the service's own page
    private static func oshparkLimits(column: String, clearance: Double, ring: Double, viaDiameter: Double, hole: Double,
                                      page: Source) -> [Limit] {
        let k = oshparkKiCad
        func mm(_ mils: Double) -> Double { nm(mils * 0.0254) }
        func says(_ setting: String, _ mils: Double) -> String {
            "\(setting): \(column): \(format(mils))mil (\(format(mm(mils)))mm)"
        }
        return [
            L("clearance", "Clearance", mm(clearance), constraint: "min_clearance", k, says("Minimum Clearance", clearance)),
            L("track_width", "Track width", mm(clearance), constraint: "min_track_width", k, says("Minimum track Width", clearance)),
            L("connection", "Connection width", mm(clearance), constraint: "min_connection", k, says("Minimum Connection Width", clearance)),
            L("via_annular", "Annular ring", mm(ring), constraint: "min_via_annular_width", k, says("Minimum Annular Ring", ring)),
            L("via_diameter", "Via diameter", mm(viaDiameter), constraint: "min_via_diameter", k, says("Minimum Via Diameter", viaDiameter)),
            L("hole_clearance", "Copper to hole", mm(5), constraint: "min_hole_clearance", k, says("Copper to hole clearance", 5)),
            L("hole", "Through hole", mm(hole), constraint: "min_through_hole_diameter", k, says("Minimum Through Hole", hole)),
            L("hole_to_hole", "Hole to hole", mm(5), constraint: "min_hole_to_hole", k, says("Hole to hole clearance", 5)),
            L("microvia_diameter", "uVia diameter", mm(viaDiameter), constraint: "min_microvia_diameter", k,
              says("Minimum uVia diameter", viaDiameter)),
            L("microvia_hole", "uVia hole", mm(hole), constraint: "min_microvia_drill", k, says("minimum uVia Hole", hole)),
            L("text_thickness", "Silkscreen text thickness", mm(5), constraint: "min_text_thickness", k,
              says("Silkscreen Min Text Thickness", 5)),
            L("edge_clearance", "Board edge keepout", mm(15), constraint: "min_copper_edge_clearance", page,
              "Copper Specifications: Board Edge Keepout: 15mil (0.381) from nominal board edge"),
            L("slot", "Slot", mm(20), rule: Rule(name: "Slot size", constraint: "hole_size", condition: "A.Hole_Size_X != A.Hole_Size_Y"),
              page, "Drill Specifications: Minimum Slot Size: 20mil (0.508mm) (drill slot only)"),
        ]
    }

    /// OSH Park's flex service's limits, of its own page alone (it is in no column of the KiCad constraints table)
    private static var oshparkFlexLimits: [Limit] {
        let page = oshparkService("flex", "Flex Prototype Service")
        func mm(_ mils: Double) -> Double { nm(mils * 0.0254) }
        return [
            L("clearance", "Trace spacing", mm(6), constraint: "min_clearance", page, "Copper Specifications: Trace Spacing: 6mil (0.1524mm)"),
            L("track_width", "Trace width", mm(6), constraint: "min_track_width", page, "Copper Specifications: Trace Width: 6mil (0.1524mm)"),
            L("via_annular", "Annular ring", mm(5), constraint: "min_via_annular_width", page,
              "Drill Specifications: Minimum Annular Ring: 5mil (0.127mm)"),
            L("hole", "Drill size", mm(10), constraint: "min_through_hole_diameter", page,
              "Drill Specifications: Minimum Drill Size: 10mil (0.254mm)"),
            L("text_thickness", "Silkscreen line width", mm(5), constraint: "min_text_thickness", page,
              "Material Specs: Silkscreen minimum line width: 5 mil (0.127mm) (recommended minimum); 3 mil (0.0762mm) (short lines, text, graphics)"),
            L("edge_clearance", "Board edge keepout", mm(6), constraint: "min_copper_edge_clearance", page,
              "Copper Specifications: Board Edge Keepout: 15mil (0.381mm) recommended; (6mil 0.1524mm) required. Copper within 15mil (0.381mm) of a board edge will be fabbed, but may be damaged during shipping"),
            L("slot", "Slot", mm(20), rule: Rule(name: "Slot size", constraint: "hole_size", condition: "A.Hole_Size_X != A.Hole_Size_Y"),
              page, "Drill Specifications: Minimum Slot Size: 20mil (0.508mm) (drill slot only)"),
        ]
    }

    private static let oshparkNotes = [
        "Minimum soldermask web (4 mil, 0.1016 mm) and the 2 mil (0.0508 mm) solder mask expansion OSH Park recommends are not applied: KiCad holds them as the solder mask's own settings, which change what is plotted.",
        "The silkscreen's 5 mil (0.127 mm) line width is OSH Park's recommended minimum; its pages allow 3 mil (0.0762 mm) for short lines, text and graphics.",
    ]

    static let oshpark: [FabricationLimits] = [
        FabricationLimits(maker: .oshpark, service: "2-layer", title: "2 layer services (Prototype, Super Swift, 2 oz 0.8 mm, After Dark, Medium Run)",
                          copperLayers: 2...2,
                          limits: oshparkLimits(column: "2 Layer Services", clearance: 6, ring: 5, viaDiameter: 20, hole: 10,
                                                page: oshparkService("two-layer", "2 Layer Prototype Service")),
                          notes: oshparkNotes + ["The board edge keepout and the slot are the 2 Layer Prototype Service's page's; the Super Swift, 2 oz 0.8 mm, After Dark and Medium Run services' pages, fetched the same day, give the same."]),
        FabricationLimits(maker: .oshpark, service: "4-layer", title: "4 layer services (Prototype, Super Swift, Medium Run)", copperLayers: 4...4,
                          limits: oshparkLimits(column: "4 Layer", clearance: 5, ring: 4, viaDiameter: 18, hole: 10,
                                                page: oshparkService("four-layer", "4 Layer Prototype Service")),
                          notes: oshparkNotes + ["OSH Park does not make blind or buried vias.",
                                                 "The board edge keepout and the slot are the 4 Layer Prototype Service's page's; the Super Swift and Medium Run services' pages, fetched the same day, give the same."]),
        FabricationLimits(maker: .oshpark, service: "6-layer", title: "6 layer Prototype", copperLayers: 6...6,
                          limits: oshparkLimits(column: "6 Layer", clearance: 5, ring: 4, viaDiameter: 16, hole: 8,
                                                page: oshparkService("six-layer", "6 Layer Prototype Service")),
                          notes: oshparkNotes + ["OSH Park does not make blind or buried vias."]),
        FabricationLimits(maker: .oshpark, service: "flex", title: "2 layer Flex", copperLayers: 2...2, limits: oshparkFlexLimits,
                          notes: oshparkNotes + ["OSH Park's services page, as fetched, gives the Flex service's time to ship as \"Temporarily suspended\"."]),
    ]
}
