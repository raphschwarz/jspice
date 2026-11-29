// Ported from KiCad 10.0.8: pcbnew/drc/drc_test_provider_text_dims.cpp (DRC_TEST_PROVIDER_TEXT_DIMS: a text's height
// and its pen's thickness against the rules' text_height and text_thickness constraints, the Board Setup's minimum
// silkscreen text height and thickness among them), with pcbnew/drc/drc_test_provider.cpp's forEachGeometryItem (the
// texts in its order) and pcbnew/drc/drc_item.cpp's titles. Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

extension BoardDRC {
    /// DRC_TEST_PROVIDER_TEXT_DIMS::Run: each shown text's pen (EDA_TEXT::GetEffectiveTextPenWidth) against its
    /// text_thickness constraint, and its height (GetTextSize().y) against its text_height constraint. Of the texts
    /// the port makes: the board's texts and footprints' fields and texts in KiCad's font. A text in another font (whose
    /// thickness KiCad judges by its glyphs' outlines), a dimension's, a text box's or a table's, and a text the
    /// port cannot read, KiCad may find wanting where the port finds nothing: said as unsure.
    func checkTextDimensions(_ out: inout Report, _ c: Copper, _ items: [BoardItem]) {
        let engine = ruleState.engine
        if out.exceeded("text_height") && out.exceeded("text_thickness") { return }
        guard engine.hasRules(.textHeight) || engine.hasRules(.textThickness) else { return }

        // (the texts the port does not judge: KiCad's finding on one of them is not held against the port)
        let judged = Set(items.filter { ($0.kind == .text || $0.kind == .field) && $0.textSize != nil }.map(\.uuid))
        func unsure(_ node: SExpr) {
            var ids: [String] = []
            func collect(_ n: SExpr) {
                if let id = n.value("uuid") { ids.append(id) }
                for child in n.items where child.isList && child.head != "uuid" { collect(child) }
            }
            if node.head == "table" || node.head == "gr_table" { collect(node) } else if let id = node.value("uuid") { ids = [id] }
            for id in ids where !judged.contains(id) {
                out.addUnsure("text_height", [id])
                out.addUnsure("text_thickness", [id])
            }
        }
        for node in board.root.items {
            switch node.head ?? "" {
            case "gr_text", "gr_text_box", "dimension", "table", "gr_table": unsure(node)
            case "footprint":
                for item in node.items {
                    switch item.head ?? "" {
                    case "fp_text", "fp_text_box", "dimension", "table": unsure(item)
                    case "property":
                        if let name = item.text(at: 0), name != "ki_fp_filters", name != "Footprint", item.value("uuid") != nil { unsure(item) }
                    default: break
                    }
                }
            default: break
            }
        }

        // forEachGeometryItem's order: the board's texts, then each footprint's fields and its texts
        for b in items where b.kind == .text || b.kind == .field {
            guard let size = b.textSize, let strokes = b.strokes else { continue }
            if out.exceeded("text_height") && out.exceeded("text_thickness") { break }
            // (EDA_TEXT::IsVisible: a hidden field is left out)
            guard b.visible else { continue }
            let item = ruleItem(b, c)

            // checkTextThickness
            if !out.exceeded("text_thickness") {
                let constraint = engine.evalRules(.textThickness, item, nil, layer: item.layer)
                if constraint.severity != .ignore {
                    let actual = strokes.width
                    if constraint.value.hasMin && actual < constraint.value.min {
                        out.add("text_thickness",
                                Self.formatMsg({ "(\($0) min thickness \($1); actual \($2))" }, constraint.ruleName, constraint.value.min, actual),
                                [b.uuid], rule: constraint.parentRule)
                    }
                    if constraint.value.hasMax && actual > constraint.value.max {
                        out.add("text_thickness",
                                Self.formatMsg({ "(\($0) max thickness \($1); actual \($2))" }, constraint.ruleName, constraint.value.max, actual),
                                [b.uuid], rule: constraint.parentRule)
                    }
                }
            }

            // checkTextHeight
            if !out.exceeded("text_height") {
                let constraint = engine.evalRules(.textHeight, item, nil, layer: item.layer)
                if constraint.severity != .ignore {
                    let actual = size.y
                    if constraint.value.hasMin && actual < constraint.value.min {
                        out.add("text_height",
                                Self.formatMsg({ "(\($0) min height \($1); actual \($2))" }, constraint.ruleName, constraint.value.min, actual),
                                [b.uuid], rule: constraint.parentRule)
                    }
                    if constraint.value.hasMax && actual > constraint.value.max {
                        out.add("text_height",
                                Self.formatMsg({ "(\($0) max height \($1); actual \($2))" }, constraint.ruleName, constraint.value.max, actual),
                                [b.uuid], rule: constraint.parentRule)
                    }
                }
            }
        }
    }
}
