import Foundation

/// A line of a board's hand assembly: the footprints of one value and one footprint, placed together
public struct HandAssemblyLine: Sendable, Hashable, Identifiable {
    public var value: String
    public var libID: String
    /// The footprints' ids and references, in the references' order
    public var footprints: [String]
    public var references: [String]
    /// How many are underneath (on the board's back)
    public var underneath: Int

    public var id: String { value + "|" + libID }
    /// The footprint's name without its library
    public var package: String { libID.split(separator: ":").last.map(String.init) ?? libID }
}

/// Building a board by hand: its footprints gathered into lines of one value and footprint, in the order they are
/// usually soldered (the low parts first: resistors, capacitors, diodes; then transistors and chips; connectors,
/// switches and what stands tallest last), each kind's values from the least to the greatest
public enum HandAssembly {
    /// The kinds of part by their references' letters, in the order of placing them
    public static let order = ["R", "RN", "C", "L", "FB", "D", "LED", "Q", "Y", "X", "U", "IC", "F", "SW", "S", "K", "RV", "VR",
                               "J", "P", "CN", "BT"]
    /// References that are not parts to place: mounting holes, fiducials, the board's logo
    static let notParts: Set<String> = ["H", "MH", "FID", "LOGO", "G"]

    /// A reference's letters ("LED" of "LED3", "R" of "R12")
    public static func prefix(_ reference: String) -> String {
        String(reference.prefix { $0.isLetter }).uppercased()
    }

    /// A value read as a number, with its multiplier: "100k", "4.7uF", "2k2", "10n", "1M", "470R", "0.1µ"; nil if it
    /// is not one ("NE555", "BC547")
    public static func number(_ value: String) -> Double? {
        let multipliers: [Character: Double] = ["p": 1e-12, "n": 1e-9, "u": 1e-6, "µ": 1e-6, "μ": 1e-6, "m": 1e-3,
                                                "k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "R": 1, "r": 1, "Ω": 1]
        let text = value.trimmingCharacters(in: .whitespaces)
        var digits = "", multiplier = 1.0, seenMultiplier = false, rest = Substring("")
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c.isNumber || (c == "." && !digits.contains(".")) {
                digits.append(c)
            } else if c == "," && !digits.contains(".") {
                digits.append(".")
            } else if let m = multipliers[c], !seenMultiplier, !digits.isEmpty {
                multiplier = m
                seenMultiplier = true
                // ("2k2": the multiplier in the decimal point's place)
                if !digits.contains("."), text.index(after: i) < text.endIndex, text[text.index(after: i)].isNumber { digits.append(".") }
            } else {
                rest = text[i...]
                break
            }
            i = text.index(after: i)
        }
        guard let n = Double(digits), !digits.isEmpty else { return nil }
        // (what follows a number may only be a unit: "F", "H", "Ω", "ohm", "V", "W", "%")
        let unit = rest.trimmingCharacters(in: .whitespaces).lowercased()
        let units = ["", "f", "h", "ω", "ohm", "ohms", "v", "w", "a", "hz", "%"]
        guard units.contains(where: { unit == $0 || unit.hasPrefix($0 + " ") || unit.hasPrefix($0 + "/") }) else { return nil }
        return n * multiplier
    }

    /// The board's footprints to place (those fitted, not mounting holes or fiducials), in lines
    public static func lines(_ footprints: [KiCadBoardPicture.Footprint]) -> [HandAssemblyLine] {
        var byKey: [String: HandAssemblyLine] = [:]
        for f in footprints where !f.isDNP && !f.reference.isEmpty && !f.reference.hasPrefix("#") && !notParts.contains(prefix(f.reference)) {
            let key = f.value + "|" + f.libID
            byKey[key, default: HandAssemblyLine(value: f.value, libID: f.libID, footprints: [], references: [], underneath: 0)].footprints.append(f.uuid)
            byKey[key]!.references.append(f.reference)
            if f.isOnBack { byKey[key]!.underneath += 1 }
        }
        let lines = byKey.values.map { line -> HandAssemblyLine in
            var l = line
            let order = zip(l.references, l.footprints).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
            l.references = order.map(\.0)
            l.footprints = order.map(\.1)
            return l
        }
        func rank(_ line: HandAssemblyLine) -> Int {
            let p = prefix(line.references.first ?? "")
            return order.firstIndex(of: p) ?? order.count
        }
        return lines.sorted { a, b in
            let (ra, rb) = (rank(a), rank(b))
            if ra != rb { return ra < rb }
            let (pa, pb) = (prefix(a.references[0]), prefix(b.references[0]))
            if pa != pb { return pa < pb }
            switch (number(a.value), number(b.value)) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if a.value != b.value { return a.value.localizedStandardCompare(b.value) == .orderedAscending }
            return a.libID < b.libID
        }
    }
}
