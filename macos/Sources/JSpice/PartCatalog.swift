import SwiftUI
import CircuitKit
import KiCadKit

/// KiCad's symbols and the parts the user has made, for the library and the palette: parts without a simulation
/// model, which go to the board with their footprints. KiCad's stock libraries hold some twenty thousand symbols, so
/// nothing is read until the first search, and then off the main thread: one pass over each library's file (kept
/// from one run to the next), after which a search is a pass over what that found.
@MainActor
final class PartCatalog: ObservableObject {
    static let shared = PartCatalog()

    /// The symbols the last search found, best first
    @Published private(set) var results: [KiCadSymbolLibrary.Entry] = []
    /// The parts of the user's own
    @Published private(set) var ownParts: [KiCadSymbol] = PartLibrary.all()
    /// Reading the libraries for the first search
    @Published private(set) var indexing = false
    /// Whether KiCad's symbol libraries were found (unknown until the first search)
    @Published private(set) var librariesFound: Bool?

    private var library: KiCadSymbolLibrary?
    private var entries: [KiCadSymbolLibrary.Entry]?
    private var query = ""
    private var searching: Task<Void, Never>?

    /// Looks for symbols by name, keywords and description; `results` follows
    func search(_ text: String) {
        query = text.trimmingCharacters(in: .whitespaces)
        searching?.cancel()
        guard query.count >= 2 else {
            results = []
            return
        }
        let wanted = query
        searching = Task { [weak self] in
            guard let self else { return }
            let found = await self.find(wanted)
            if !Task.isCancelled && wanted == self.query { self.results = found }
        }
    }

    private func find(_ query: String) async -> [KiCadSymbolLibrary.Entry] {
        if entries == nil {
            indexing = true
            let loaded = await Task.detached(priority: .userInitiated) { () -> (KiCadSymbolLibrary?, [KiCadSymbolLibrary.Entry]) in
                guard let installation = KiCadInstallation.find() else { return (nil, []) }
                let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("JSpice/KiCadSymbols")
                let library = KiCadSymbolLibrary(installation: installation, cacheFolder: cache)
                return (library, library.allEntries())
            }.value
            library = loaded.0
            entries = loaded.1
            librariesFound = !loaded.1.isEmpty
            indexing = false
        }
        let all = entries ?? []
        return await Task.detached(priority: .userInitiated) { KiCadSymbolLibrary.search(all, query, limit: 40) }.value
    }

    /// The part for a symbol found: the symbol read from its library, with what it inherits
    func definition(for entry: KiCadSymbolLibrary.Entry) -> PartDefinition? {
        guard let library, let symbol = try? library.symbol(entry.id) else { return nil }
        return PartDefinition(library: entry.library, symbol: symbol)
    }

    func reloadOwnParts() {
        ownParts = PartLibrary.all()
    }
}

// MARK: - The library's section

/// The library's parts without simulation models: the user's own, and KiCad's symbols the search finds
struct PartsLibrarySection: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var catalog: PartCatalog
    let search: String
    @State private var editing: EditedPart?

    /// One of the user's parts open in the editor
    struct EditedPart: Identifiable {
        let symbol: KiCadSymbol
        var id: String { symbol.name }
    }

    private var own: [KiCadSymbol] {
        let text = search.trimmingCharacters(in: .whitespaces).lowercased()
        return catalog.ownParts.filter { text.isEmpty || $0.name.lowercased().contains(text) || $0.keywords.lowercased().contains(text) }
    }

    var body: some View {
        Section {
            ForEach(own, id: \.name) { symbol in
                row(title: symbol.name, subtitle: symbol.summary.isEmpty ? "Your part" : symbol.summary, icon: "square.dashed.inset.filled",
                    active: editor.tool == .part && editor.partToPlace?.libraryID == symbol.name) {
                    editor.choose(part: PartDefinition(library: "", symbol: symbol))
                }
                .contextMenu {
                    Button("Edit…") { editing = EditedPart(symbol: symbol) }
                    Button("Delete from Library", role: .destructive) {
                        try? PartLibrary.delete(named: symbol.name)
                        catalog.reloadOwnParts()
                    }
                }
            }
            ForEach(catalog.results) { entry in
                row(title: entry.name, subtitle: entry.library + (entry.summary.isEmpty ? "" : " · " + entry.summary), icon: "memorychip",
                    active: editor.tool == .part && editor.partToPlace?.libraryID == entry.id) {
                    if let part = catalog.definition(for: entry) { editor.choose(part: part) }
                }
            }
            if catalog.indexing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading KiCad's symbol libraries…").font(.caption).foregroundStyle(.secondary)
                }
            } else if catalog.librariesFound == false && search.count >= 2 {
                Text("KiCad's symbol libraries were not found. Install KiCad to place its symbols.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if search.count < 2 {
                Text("Search for any of KiCad's symbols: “USB C”, “LM358”, “BME280”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                editor.showNewPart = true
            } label: {
                Label("New Part…", systemImage: "plus.square.dashed")
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)
        } header: {
            Text("Parts Without Models")
        }
        .sheet(item: $editing) { edited in
            NewPartSheet(editor: editor, catalog: catalog, editing: edited.symbol)
        }
    }

    private func row(title: String, subtitle: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 34, height: 22)
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(active ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(subtitle)
    }
}

// MARK: - A part of the user's own

/// New Part…: a box with the pins named and numbered down each side, a reference and a footprint. The part goes into
/// the user's library (a KiCad symbol library file) and is ready to place.
struct NewPartSheet: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var catalog: PartCatalog
    /// The part being changed, or nil for a new one
    var editing: KiCadSymbol?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var reference = "U"
    @State private var footprint = ""
    @State private var datasheet = ""
    @State private var summary = ""
    @State private var left = ""
    @State private var right = ""
    @State private var top = ""
    @State private var bottom = ""
    @State private var choosingFootprint = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing == nil ? "New Part" : "Edit Part").font(.headline)
            Text("A part without a simulation model: a box with pins, for the schematic and the board. One pin a line: its number, its name and, if you like, its type (input, output, bidirectional, passive, power_in, power_out, no_connect).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Name", text: $name, prompt: Text("BME280"))
                    .disabled(editing != nil)
                TextField("Reference", text: $reference, prompt: Text("U"))
                HStack {
                    TextField("Footprint", text: $footprint, prompt: Text("Library:Footprint"))
                    Button("Choose…") { choosingFootprint = true }
                }
                TextField("Datasheet", text: $datasheet, prompt: Text("https://…"))
                TextField("Description", text: $summary)
            }
            HStack(alignment: .top, spacing: 10) {
                pins("Left", $left, example: "1 VDD power_in\n2 SDA\n3 SCL")
                pins("Right", $right, example: "4 INT output")
                pins("Top", $top, example: "")
                pins("Bottom", $bottom, example: "5 GND power_in")
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Text("Kept in \(PartLibrary.file.lastPathComponent), a KiCad symbol library.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 720)
        .sheet(isPresented: $choosingFootprint) {
            FootprintPicker(board: editor.pcb, current: footprint) { footprint = $0 }
        }
        .onAppear { load() }
    }

    private func pins(_ title: String, _ text: Binding<String>, example: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: text)
                .font(.callout.monospaced())
                .frame(height: 150)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5) }
            if !example.isEmpty && text.wrappedValue.isEmpty {
                Text(example).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
        }
    }

    /// The pins of a side from its text: a number, a name, and perhaps a type, a line
    static func parse(_ text: String) -> [PartDefinition.BoxPin] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> PartDefinition.BoxPin? in
            var words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
            guard let number = words.first else { return nil }
            words.removeFirst()
            var type = KiCadSymbol.PinType.passive
            if let last = words.last, let named = KiCadSymbol.PinType(token: last.lowercased()) {
                type = named
                words.removeLast()
            }
            return PartDefinition.BoxPin(name: words.joined(separator: " "), number: number, type: type)
        }
    }

    /// A side's pins as its text
    private static func text(_ pins: [KiCadSymbol.Pin]) -> String {
        pins.map { pin in
            ([pin.number, pin.shownName] + (pin.type == .passive ? [] : [pin.type.token])).filter { !$0.isEmpty }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    private func load() {
        guard let symbol = editing else { return }
        name = symbol.name
        reference = symbol.referencePrefix
        footprint = symbol.footprint
        datasheet = symbol.datasheet
        summary = symbol.summary
        let all = symbol.pins(unit: 1)
        left = Self.text(all.filter { $0.orientation == .right }.sorted { $0.position.y < $1.position.y })
        right = Self.text(all.filter { $0.orientation == .left }.sorted { $0.position.y < $1.position.y })
        top = Self.text(all.filter { $0.orientation == .down }.sorted { $0.position.x < $1.position.x })
        bottom = Self.text(all.filter { $0.orientation == .up }.sorted { $0.position.x < $1.position.x })
    }

    private func save() {
        let title = name.trimmingCharacters(in: .whitespaces)
        let sides = [left, right, top, bottom].map(Self.parse)
        guard sides.contains(where: { !$0.isEmpty }) else {
            problem = "Give the part at least one pin."
            return
        }
        if editing == nil && catalog.ownParts.contains(where: { $0.name == title }) {
            problem = "There is already a part named \(title)."
            return
        }
        let symbol = PartDefinition.boxSymbol(name: title, reference: reference.trimmingCharacters(in: .whitespaces),
                                              footprint: footprint.trimmingCharacters(in: .whitespaces),
                                              datasheet: datasheet.trimmingCharacters(in: .whitespaces), description: summary,
                                              left: sides[0], right: sides[1], top: sides[2], bottom: sides[3])
        do {
            try PartLibrary.save(symbol)
        } catch {
            problem = "The part was not saved: \(error.localizedDescription)"
            return
        }
        catalog.reloadOwnParts()
        if editing != nil {
            // the copies already in the circuit take the part as it now is
            editor.edit("Update Part") { circuit in
                for i in circuit.elements.indices where circuit.elements[i].kind == .part {
                    guard let part = circuit.elements[i].part, part.library.isEmpty, part.symbol.name == title else { continue }
                    circuit.elements[i].part = part.with(symbol: symbol)
                }
            }
        } else {
            editor.choose(part: PartDefinition(library: "", symbol: symbol))
        }
        dismiss()
    }
}

// MARK: - The inspector's section

/// A part without a simulation model in the inspector: its symbol, its value, footprint and datasheet, and its pins
struct PartSection: View {
    @ObservedObject var editor: EditorState
    let element: Element
    @State private var value = ""
    @State private var footprint = ""
    @State private var datasheet = ""
    @State private var choosing = false

    var body: some View {
        if let part = element.part {
            Section {
                LabeledContent("Symbol", value: part.libraryID)
                if !part.symbol.summary.isEmpty {
                    Text(part.symbol.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if part.unitCount > 1 {
                    LabeledContent("Unit", value: "\(part.unitSuffix) of \(part.unitCount) (\(element.packageReference))")
                }
                LabeledContent("Value") {
                    TextField("Value", text: $value)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { change("Change Value") { $0.value = value.trimmingCharacters(in: .whitespaces) } }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Footprint")
                    TextField("Footprint", text: $footprint, prompt: Text("Library:Footprint"))
                        .labelsHidden()
                        .font(.callout.monospaced())
                        .onSubmit { change("Change Footprint") { $0.footprint = footprint.trimmingCharacters(in: .whitespaces) } }
                    Button("Choose…") { choosing = true }
                        .controlSize(.small)
                        .help(part.symbol.footprintFilters.isEmpty ? "Choose a footprint from KiCad's libraries"
                              : "Choose from the footprints the symbol's filters allow: " + part.symbol.footprintFilters.joined(separator: ", "))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Datasheet")
                    TextField("Datasheet", text: $datasheet, prompt: Text("https://…"))
                        .labelsHidden()
                        .font(.callout)
                        .onSubmit { change("Change Datasheet") { $0.datasheet = datasheet.trimmingCharacters(in: .whitespaces) } }
                    if let url = URL(string: part.datasheet), url.scheme == "http" || url.scheme == "https" {
                        Link("Open Datasheet", destination: url).font(.callout)
                    }
                }
            } header: {
                Text("Part")
            } footer: {
                Text("Not simulated: its pins are open circuits. On the board it is its footprint, each pad on the net of the pin of its number.")
            }
            .sheet(isPresented: $choosing) {
                FootprintPicker(board: editor.pcb, current: part.footprint, filters: part.symbol.footprintFilters) { chosen in
                    footprint = chosen
                    change("Change Footprint") { $0.footprint = chosen }
                }
            }
            .onAppear { load(part) }
            .onChange(of: element.id) { _, _ in
                if let part = editor.circuit[element.id]?.part { load(part) }
            }
            .onChange(of: part.footprint) { _, new in footprint = new }
            .onChange(of: part.value) { _, new in value = new }

            let pins = part.symbol.pins(unit: part.unit, bodyStyle: part.bodyStyle)
            Section("Pins (\(pins.count))") {
                ForEach(Array(pins.enumerated()), id: \.offset) { _, pin in
                    LabeledContent {
                        Text(pin.type.title + (pin.visible ? "" : ", hidden")).font(.caption).foregroundStyle(.secondary)
                    } label: {
                        HStack(spacing: 8) {
                            Text(pin.shownNumber).font(.callout.monospaced()).frame(minWidth: 28, alignment: .trailing)
                            Text(KiCadSymbol.plainText(pin.shownName).text).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func load(_ part: PartDefinition) {
        value = part.value
        footprint = part.footprint
        datasheet = part.datasheet
    }

    /// Changes what every unit of the part's package shares
    private func change(_ actionName: String, _ change: @escaping (inout PartDefinition) -> Void) {
        let id = element.id
        editor.edit(actionName) { $0.updatePackage(of: id, change) }
    }
}
