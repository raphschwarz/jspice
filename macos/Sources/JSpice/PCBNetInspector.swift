import SwiftUI
import KiCadKit
import KiCadRouter

/// KiCad's Net Inspector under the board (PCB_NET_INSPECTOR_PANEL): the board's nets, each with its net class, total
/// length, via count and length, track length, length to the dies, pad count and its length of tracks on each copper
/// layer, as KiCad works them out (NetInspector); filtered by name or net class, grouped by net class and by the
/// user's rules (a regular expression between ^ and $ or slashes, a wildcard pattern, or a part of a name), sorted by
/// a click on a column's title as KiCad's panel sorts them. A net clicked is highlighted, and the board zoomed to it.
/// Its settings are kept in the board's local settings, as KiCad keeps them.
struct PCBNetInspector: View {
    @ObservedObject var appearance: PCBAppearance
    let picture: KiCadBoardPicture?
    @State private var expanded: Set<String> = []
    @State private var rulesText = ""
    /// The seldom-set options shown: nets without pads, and the user's own groups
    @State private var showsOptions = false

    private var settings: Binding<NetInspector.Settings> { $appearance.inspectorSettings }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let inspector = appearance.inspector {
                table(inspector)
            } else {
                ProgressView("Measuring the nets…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .onAppear { rulesText = appearance.inspectorSettings.customGroupRules.joined(separator: ", ") }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text("Nets").font(.headline)
            TextField("Filter", text: settings.filterText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
                .help("Nets whose name or net class holds this, case aside")
            Toggle("Group by net class", isOn: settings.groupByNetclass)
            // (what is seldom set, one click away)
            Button { showsOptions.toggle() } label: { Image(systemName: "ellipsis.circle") }
                .buttonStyle(.borderless)
                .help("Nets without pads, and groups of your own")
                .popover(isPresented: $showsOptions, arrowEdge: .bottom) { options }
            Spacer()
            if !appearance.highlighted.isEmpty {
                Button("Clear Highlight") { appearance.clearHighlight() }
                    .help("Take the nets' highlight off (~)")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Show nets without pads", isOn: settings.showZeroPadNets)
            VStack(alignment: .leading, spacing: 4) {
                Text("Groups of your own")
                TextField("GND*, /^D[0-9]+/, CLK", text: $rulesText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(setRules)
                Text("Separated by commas: a part of the nets' names, a pattern with * and ?, or a regular expression between slashes.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onDisappear(perform: setRules)
    }

    private func setRules() {
        let rules = rulesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if rules != appearance.inspectorSettings.customGroupRules { appearance.inspectorSettings.customGroupRules = rules }
    }

    private static func width(_ column: Int) -> CGFloat { column == 0 ? 170 : column == 1 ? 100 : 96 }

    /// A column's title in plain words: the measures', and a copper layer's name as the rest of the app has it
    private static func title(_ title: String) -> String {
        switch title {
        case "Netclass": return "Net Class"
        case "Total Length": return "Length"
        case "Via Count": return "Vias"
        case "Pad Count": return "Pads"
        case "Name", "Via Length", "Track Length", "Die Length": return title
        default: return PCBNames.layer(title)
        }
    }

    private func table(_ inspector: NetInspector) -> some View {
        let rows = inspector.rows(appearance.inspectorSettings)
        let columns = inspector.titles.count
        let width = (0..<columns).reduce(CGFloat(6)) { $0 + Self.width($1) }
        // (the table from the panel's leading edge and its top, not in the middle of a panel wider or taller than it)
        return GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rows) { row in
                            rowView(row, inspector, columns: columns)
                            if row.isGroup && expanded.contains(row.id) {
                                ForEach(row.children) { child in rowView(child, inspector, columns: columns, indent: true) }
                            }
                        }
                    } header: {
                        header(inspector)
                    }
                }
                // (as wide as the panel at least, so the titles' band and a highlighted row cross all of it)
                .frame(width: max(geometry.size.width, width), alignment: .leading)
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
    }

    private func header(_ inspector: NetInspector) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(inspector.titles.enumerated()), id: \.offset) { column, title in
                Button {
                    var s = appearance.inspectorSettings
                    if s.sortingColumn == column { s.sortAscending.toggle() } else {
                        s.sortingColumn = column
                        s.sortAscending = true
                    }
                    appearance.inspectorSettings = s
                } label: {
                    HStack(spacing: 2) {
                        Text(Self.title(title)).lineLimit(1)
                        if appearance.inspectorSettings.sortingColumn == column {
                            Image(systemName: appearance.inspectorSettings.sortAscending ? "chevron.up" : "chevron.down").font(.system(size: 8))
                        }
                    }
                    .frame(width: Self.width(column) - 8, alignment: column < 2 ? .leading : .trailing)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .help("Sort by \(Self.title(title).lowercased())")
            }
        }
        .padding(.leading, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func rowView(_ row: NetInspector.Row, _ inspector: NetInspector, columns: Int, indent: Bool = false) -> some View {
        let highlighted = row.net.map { appearance.highlighted.contains($0.name) } ?? false
        return HStack(spacing: 0) {
            ForEach(0..<columns, id: \.self) { column in
                HStack(spacing: 2) {
                    if column == 0 && row.isGroup {
                        Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right").font(.system(size: 8))
                    }
                    Text(inspector.value(row, column: column))
                        .lineLimit(1)
                        .font(column < 2 ? .callout : .callout.monospacedDigit())
                }
                .padding(.leading, column == 0 && indent ? 16 : 0)
                .frame(width: Self.width(column) - 8, alignment: column < 2 ? .leading : .trailing)
                .padding(.horizontal, 4)
            }
        }
        .padding(.leading, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Color.accentColor.opacity(0.25) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if row.isGroup {
                if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) }
            } else if let net = row.net, let picture {
                appearance.show(net, in: picture)
            }
        }
        .fontWeight(row.isGroup ? .semibold : .regular)
        .contextMenu {
            // (KiCad's Net Inspection Tools: Show Net in Ratsnest and Hide Net in Ratsnest, of this net)
            if let net = row.net {
                Button("Show Its Unrouted Connections") { appearance.hideNetInRatsnest(net.name, hide: false) }
                Button("Hide Its Unrouted Connections") { appearance.hideNetInRatsnest(net.name, hide: true) }
            }
        }
    }
}
