import AppKit
import SwiftUI
import KiCadKit
import KiCadRouter

/// A board house's limits held against the board's rules: each limit of the service chosen, what the house's own
/// page says of it (and where, and when it was read), the board's own rule beside it and how the two stand; the
/// limits applied to the board's rules (its project's constraints and its rules file's section of the house's custom
/// rules), tightening only unless asked to loosen too; and the board checked against the house's limits alone
struct PCBFabricationLimitsSheet: View {
    @ObservedObject var board: BoardController
    let maker: KiCadFabrication.Maker
    @State private var service = ""
    @State private var project: [String: Any]?
    @State private var designRules: String?
    @State private var loaded = false
    @State private var loosen = false
    @State private var broken: [KiCadFabrication.Violation]?
    @State private var checking = false
    @State private var applying = false
    @State private var applied: String?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(board: BoardController, maker: KiCadFabrication.Maker) {
        self.board = board
        self.maker = maker
        _service = State(initialValue: maker.services.first?.service ?? "")
    }

    private var limits: FabricationLimits? { maker.services.first { $0.service == service } ?? maker.services.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(maker.title)'s Limits").font(.headline)
            if let limits {
                Picker("Service", selection: $service) {
                    ForEach(maker.services) { Text($0.title).tag($0.service) }
                }
                .frame(maxWidth: 520)
                sources(limits)
                table(limits)
                if !limits.notes.isEmpty {
                    DisclosureGroup("Not held as rules") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(limits.notes, id: \.self) { Text($0).font(.caption).fixedSize(horizontal: false, vertical: true) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.callout)
                }
                check(limits)
                Toggle("Loosen the board's rules too, where they ask more than \(maker.title) does", isOn: $loosen)
                    .help("Without this, applying only tightens: a rule of the board's that already asks as much as \(maker.title)'s limit, or more, is left as it is")
                if let failure { Text(failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if let applied { Text(applied).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Spacer()
                    Button("Close") { board.limitsSheet = nil; dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Apply \(maker.title)'s Limits") { apply(limits) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!loaded || applying)
                        .help("The limits made the board's rules: its Board Setup constraints, in its KiCad project, and \(maker.title)'s custom rules as a section of its rules file (.kicad_dru), in place of any board house's it had. Routing, checks and fills go by them from then on")
                }
            } else {
                Text("No limits are known for \(maker.title).").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Close") { board.limitsSheet = nil; dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 760, height: 680)
        .task { await load() }
        .onChange(of: service) { _, chosen in
            guard loaded else { return }
            UserDefaults.standard.set(chosen, forKey: "PCBFabricationService." + maker.rawValue)
            broken = nil
            applied = nil
        }
    }

    /// Where the limits were read, and when
    private func sources(_ limits: FabricationLimits) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(limits.sources, id: \.self) { source in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let url = URL(string: source.url) {
                        Link(source.title, destination: url).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text(source.title).lineLimit(1)
                    }
                    Text("read \(source.fetched)").foregroundStyle(.secondary)
                }
                .font(.caption)
                .help(source.url)
            }
        }
    }

    private func table(_ limits: FabricationLimits) -> some View {
        let rows = limits.comparison(project: project, designRules: designRules)
        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("Limit")
                    Text(maker.title)
                    Text("The board's rule")
                    Text("")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.limit.title)
                            .help(row.limit.statement + "\n\n" + row.limit.source.url + ", read " + row.limit.source.fetched)
                        Text((row.limit.isMaximum ? "at most " : "") + Self.mm(row.limit.millimetres)).monospacedDigit()
                        if let current = row.current {
                            Text(Self.mm(current)).monospacedDigit()
                                .help(row.limit.constraint.map { FabricationLimits.constraintTitle($0) + ", in the Board Setup's constraints" } ?? "")
                        } else {
                            Text("custom rule").foregroundStyle(.secondary)
                                .help(row.limit.rule.map { FabricationLimits.ruleText([row.limit], maker: maker) + "\n\n" + ($0.condition ?? "") } ?? "")
                        }
                        standing(row.standing)
                    }
                    .font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 220)
    }

    @ViewBuilder
    private func standing(_ standing: FabricationLimits.Standing) -> some View {
        switch standing {
        case .looser:
            Label("asks less", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .help("The board's rule lets through what \(maker.title) does not make: applying the limits tightens it")
        case .missing:
            Label("not in the rules file", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .help("The board's rules file does not have \(maker.title)'s custom rules for this service: applying the limits adds them")
        case .same:
            Label("the same", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .tighter:
            Label("asks more", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                .help("The board's rule already asks more than \(maker.title) does: applying the limits leaves it, unless asked to loosen it")
        }
    }

    /// The board checked against the limits alone, and what it breaks
    @ViewBuilder
    private func check(_ limits: FabricationLimits) -> some View {
        HStack {
            Button("Check the Board Against These Limits") {
                checking = true
                Task {
                    broken = await board.fabricationViolations(limits)
                    if broken == nil { failure = "The board could not be checked." }
                    checking = false
                }
            }
            .disabled(checking)
            .help("JSpice's own design rules check of the board against \(maker.title)'s limits alone, whatever the board's own rules are")
            if checking { ProgressView().controlSize(.small) }
            if let broken, !checking {
                if broken.isEmpty {
                    Label("The board keeps within them", systemImage: "checkmark.circle").foregroundStyle(.green)
                } else {
                    Label("The board breaks them in \(broken.count) place\(broken.count == 1 ? "" : "s")", systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        if let broken, !broken.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(broken.prefix(100).enumerated()), id: \.offset) { _, v in
                        Text(v.description + (v.items.first.map { ": " + $0.description } ?? ""))
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 90)
        }
    }

    private static func mm(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + " mm"
    }

    private func load() async {
        let rules = await board.rulesForLimits()
        project = rules.project
        designRules = rules.designRules
        // (the service the board is to be made by, the first time)
        if !loaded, let chosen = board.fabricationService(maker, designRules: rules.designRules) { service = chosen.service }
        loaded = true
    }

    private func apply(_ limits: FabricationLimits) {
        applying = true
        let loosening = loosen
        Task {
            failure = await board.applyFabricationLimits(limits, loosening: loosening)
            applying = false
            if failure == nil {
                applied = "\(maker.title)'s limits for \(limits.title) are the board's rules."
                broken = nil
                await load()
            }
        }
    }
}

/// The board houses whose limits are known, for the limits sheet: a menu of them
struct PCBFabricationLimitsMenu: View {
    @ObservedObject var board: BoardController

    var body: some View {
        Menu {
            ForEach(KiCadFabrication.Maker.allCases.filter { !$0.services.isEmpty }) { maker in
                Button(maker.title + "…") { board.limitsSheet = maker }
            }
        } label: {
            Label("Board House Limits", systemImage: "ruler")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(board.busy != nil)
        .help("A board house's manufacturing limits against the board's rules, and applied to them")
        .sheet(item: $board.limitsSheet) { maker in
            PCBFabricationLimitsSheet(board: board, maker: maker)
        }
    }
}
