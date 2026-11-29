// SPDX-License-Identifier: GPL-3.0-or-later
//
// A symbol's footprint filters (ki_fp_filters) applied to the footprint libraries, as KiCad's footprint assignment
// applies them. Follows KiCad 10.0.8:
//   common/footprint_filter.cpp (FOOTPRINT_FILTER::FilterByFootprintFilters, FOOTPRINT_FILTER_IT::FootprintFilterMatch),
//   common/eda_pattern_match.cpp (EDA_PATTERN_MATCH_WILDCARD and its anchored form)
// Copyright (C) KiCad Developers, see KiCad's AUTHORS.txt. Ported to Swift for JSpice.

import Foundation

public enum KiCadFootprintFilter {
    /// Whether the footprint "Library:Name" passes a symbol's filters: any one of them, each a pattern with * (any
    /// run of characters) and ? (any one) that the whole of the footprint's name must match, whatever its case; a
    /// filter with a colon in it is matched against Library:Name. No filters pass every footprint.
    public static func matches(_ libID: String, filters: [String]) -> Bool {
        if filters.isEmpty { return true }
        let lower = libID.lowercased()
        let name = lower.split(separator: ":", maxSplits: 1).last.map(String.init) ?? lower
        for filter in filters {
            let pattern = filter.lowercased()
            if wildcard(Array(pattern.unicodeScalars), Array((pattern.contains(":") ? lower : name).unicodeScalars)) { return true }
        }
        return false
    }

    /// A wildcard pattern against a whole text
    static func wildcard(_ pattern: [Unicode.Scalar], _ text: [Unicode.Scalar]) -> Bool {
        var (p, t) = (0, 0)
        var (star, mark) = (-1, 0)
        while t < text.count {
            if p < pattern.count, pattern[p] == "?" || pattern[p] == text[t] {
                p += 1
                t += 1
            } else if p < pattern.count, pattern[p] == "*" {
                star = p
                mark = t
                p += 1
            } else if star >= 0 {
                p = star + 1
                mark += 1
                t = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" { p += 1 }
        return p == pattern.count
    }
}

extension KiCadFootprintLibrary {
    /// How many pads of different numbers a footprint has (KiCad's FOOTPRINT_INFO::GetUniquePadCount: pads without a
    /// number, as mounting holes are, do not count)
    public func uniquePadCount(_ libID: String) -> Int? {
        guard let footprint = try? footprint(libID) else { return nil }
        return Set(footprint.all("pad").compactMap { $0.text(at: 0) }.filter { !$0.isEmpty }).count
    }

    /// The footprints a symbol's filters pass (every footprint where it has none) whose ids hold each of `query`'s
    /// words, as Library:Name by library and name; at most `limit` of them. With `pads`, only footprints of that
    /// many pads of different numbers, as KiCad's footprint assignment filters by pin count.
    public func footprints(passing filters: [String], query: String = "", pads: Int? = nil, limit: Int = 200) -> [String] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        var out: [String] = []
        for library in libraries.keys.sorted() {
            for name in footprints(in: library) {
                let id = library + ":" + name
                guard KiCadFootprintFilter.matches(id, filters: filters) else { continue }
                let lower = id.lowercased()
                guard words.allSatisfy({ lower.contains($0) }) else { continue }
                if let pads, uniquePadCount(id) != pads { continue }
                out.append(id)
                if out.count == limit { return out }
            }
        }
        return out
    }
}
