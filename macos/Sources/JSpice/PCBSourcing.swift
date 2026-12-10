import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers
import KiCadKit

/// A supplier's credentials, kept in the login keychain: one item for each of its credentials
enum SourcingKeychain {
    static func service(_ supplier: PartSupplier) -> String { "org.knowm.jspice.sourcing." + supplier.rawValue }

    static func values(_ supplier: PartSupplier) -> [String] {
        supplier.credentialNames.map { name in
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service(supplier),
                                        kSecAttrAccount as String: name, kSecReturnData as String: true,
                                        kSecMatchLimit as String: kSecMatchLimitOne]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    static func save(_ supplier: PartSupplier, _ values: [String]) {
        remove(supplier)
        for (name, value) in zip(supplier.credentialNames, values) where !value.isEmpty {
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service(supplier),
                                       kSecAttrAccount as String: name, kSecValueData as String: Data(value.utf8)]
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func remove(_ supplier: PartSupplier) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service(supplier)] as CFDictionary)
    }

    static func hasAll(_ supplier: PartSupplier) -> Bool { !values(supplier).contains { $0.isEmpty } }
}

/// Parts, Stock and Prices: the board's bill of materials (as saved) looked up at the supplier the user picks, with
/// the user's own credentials for it; each line's best offer for so many boards, what the order comes to, and the
/// lines as CSV
struct PCBSourcingSheet: View {
    @ObservedObject var board: BoardController
    @AppStorage("sourcingSupplier") private var supplierName = PartSupplier.nexar.rawValue
    @AppStorage("sourcingCountry") private var country = Locale.current.region?.identifier ?? "US"
    @AppStorage("sourcingCurrency") private var currency = Locale.current.currency?.identifier ?? "USD"
    @AppStorage("sourcingBoards") private var boards = 1
    @AppStorage("sourcingAuthorizedOnly") private var authorizedOnly = false
    @State private var credentials: [String] = []
    @State private var editingCredentials = false
    @State private var lines: [Sourcing.Line] = []
    @State private var bom: [KiCadFabrication.BOMLine] = []
    @State private var matches: [SourcingMatch] = []
    @State private var looking = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var supplier: PartSupplier { PartSupplier(rawValue: supplierName) ?? .nexar }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Parts, Stock and Prices").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow {
                        Text("Supplier").fixedSize().gridColumnAlignment(.trailing)
                        Picker("", selection: $supplierName) {
                            ForEach(PartSupplier.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .frame(width: 180, alignment: .leading)
                    }
                    GridRow {
                        Text("Boards").fixedSize().gridColumnAlignment(.trailing)
                        Stepper(value: $boards, in: 1...100_000) {
                            TextField("", value: $boards, format: .number).frame(width: 70)
                        }
                    }
                    GridRow {
                        Text("Deliver to").fixedSize().gridColumnAlignment(.trailing)
                        HStack {
                            TextField("Country", text: $country).frame(width: 44)
                            Text("in")
                            TextField("Currency", text: $currency).frame(width: 52)
                        }
                    }
                    .help("The country (ISO code, US, FR) and currency (USD, EUR) prices are given for. Mouser gives them in its account's currency.")
                    GridRow {
                        Text("").fixedSize().gridColumnAlignment(.trailing)
                        Toggle("Authorized sellers only", isOn: $authorizedOnly)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(supplier.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if editingCredentials || credentials.contains(where: \.isEmpty) {
                        ForEach(Array(supplier.credentialNames.enumerated()), id: \.offset) { i, name in
                            SecureField(name, text: Binding(get: { i < credentials.count ? credentials[i] : "" },
                                                            set: { v in if i < credentials.count { credentials[i] = v } }))
                                .frame(width: 280)
                        }
                        HStack {
                            Button("Save in Keychain") {
                                SourcingKeychain.save(supplier, credentials.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                                editingCredentials = false
                            }
                            .disabled(credentials.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                            Link("Get \(supplier.credentialNames.count > 1 ? "them" : "one")…", destination: supplier.signUpURL)
                        }
                        .controlSize(.small)
                    } else {
                        HStack {
                            Label("Credentials in your keychain", systemImage: "key").font(.caption)
                            Button("Change…") { editingCredentials = true }
                            Button("Forget") {
                                SourcingKeychain.remove(supplier)
                                credentials = SourcingKeychain.values(supplier)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .frame(width: 320, alignment: .leading)
            }
            table
            HStack(alignment: .firstTextBaseline) {
                Text(summary).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if looking { ProgressView().controlSize(.small) }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Export CSV…") { exportCSV() }
                    .disabled(lines.isEmpty)
                Spacer()
                Button("Close") { board.sourcingSheet = false; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Look Up") { lookUp() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(looking || credentials.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            }
        }
        .padding(20)
        .frame(width: 960, height: 600)
        .task { await load() }
        .onChange(of: supplierName) { _, _ in
            credentials = SourcingKeychain.values(supplier)
            editingCredentials = false
            matches = []
            recost()
        }
        .onChange(of: boards) { _, _ in recost() }
        .onChange(of: authorizedOnly) { _, _ in recost() }
    }

    private var table: some View {
        Table(lines.enumerated().map { Row(id: $0.offset, element: $0.element) }) {
            TableColumn("References") { row in Text(row.element.bom.references.joined(separator: ", ")).lineLimit(2) }
                .width(min: 70, ideal: 100)
            TableColumn("Qty") { row in Text("\(row.element.needed)") }
                .width(40)
            TableColumn("Value") { row in Text(row.element.bom.value) }
                .width(min: 50, ideal: 70)
            TableColumn("Part") { row in
                let c = row.element.choice
                let mpn = c?.part.mpn ?? (row.element.bom.mpn.isEmpty ? row.element.bom.partNumber : row.element.bom.mpn)
                VStack(alignment: .leading) {
                    Text(mpn.isEmpty ? "—" : mpn)
                    if let maker = c?.part.manufacturer, !maker.isEmpty { Text(maker).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .width(min: 110, ideal: 150)
            TableColumn("Seller") { row in
                if let c = row.element.choice {
                    if let url = URL(string: c.offer.url), !c.offer.url.isEmpty {
                        Link(c.offer.seller, destination: url).help(c.offer.sku)
                    } else {
                        Text(c.offer.seller).help(c.offer.sku)
                    }
                } else {
                    Text(row.element.note ?? "").foregroundStyle(.secondary)
                }
            }
            .width(min: 80, ideal: 110)
            TableColumn("Stock") { row in
                if let c = row.element.choice {
                    Text(c.offer.stock.map { "\($0)" } ?? "?")
                        .foregroundStyle(c.shortfall > 0 ? Color.red : Color.primary)
                        .help(c.shortfall > 0 ? "\(c.shortfall) fewer in stock than the order needs" : "")
                }
            }
            .width(60)
            TableColumn("Order") { row in Text(row.element.choice.map { "\($0.orderQuantity)" } ?? "") }
                .width(50)
            TableColumn("Each") { row in Text(row.element.choice.map { money($0.unitPrice, $0.currency, digits: 4) } ?? "") }
                .width(64)
            TableColumn("Total") { row in Text(row.element.choice.map { money($0.extended, $0.currency, digits: 2) } ?? "") }
                .width(64)
        }
    }

    /// A line of the table
    struct Row: Identifiable {
        let id: Int
        let element: Sourcing.Line
    }

    private var summary: String {
        guard !lines.isEmpty else { return bom.isEmpty ? "" : "\(bom.count) lines on the board; Look Up asks \(supplier.title)." }
        let costed = lines.filter { $0.choice != nil }.count
        let short = lines.filter { ($0.choice?.shortfall ?? 0) > 0 }.count
        let totals = Sourcing.totals(lines).sorted { $0.key < $1.key }.map { money($0.value, $0.key, digits: 2) }
        var parts = ["\(costed) of \(lines.count) lines priced for \(boards) board\(boards == 1 ? "" : "s")"]
        if !totals.isEmpty { parts.append("total " + totals.joined(separator: " + ")) }
        if short > 0 { parts.append("\(short) short of stock") }
        let unnumbered = lines.filter { $0.note == "no part number" }.count
        if unnumbered > 0 { parts.append("\(unnumbered) without a part number (give one in the inspector: MPN, or LCSC part)") }
        return parts.joined(separator: "; ")
    }

    private func money(_ value: Double, _ currency: String, digits: Int) -> String {
        value.formatted(.currency(code: currency.isEmpty ? "USD" : currency).precision(.fractionLength(0...digits)))
    }

    private func load() async {
        credentials = SourcingKeychain.values(supplier)
        // the board as it stands (with what KiCad's open editor has not saved yet), else its file
        var read = await board.boardForEditing()?.0
        if read == nil, let file = board.boardFile { read = try? KiCadBoard.read(file) }
        guard let read else {
            problem = "The board has no file yet."
            return
        }
        bom = KiCadFabrication.bom(read)
        recost()
    }

    private func recost() {
        lines = matches.isEmpty ? [] : Sourcing.cost(bom, matches: matches, boards: boards, authorizedOnly: authorizedOnly)
    }

    private func lookUp() {
        let requests = Sourcing.requests(bom).compactMap { $0 }
        guard !requests.isEmpty else {
            problem = "No part on the board has a manufacturer's part number or an LCSC number to look up: give them in the inspector."
            return
        }
        let supplier = supplier, credentials = credentials, country = country.uppercased(), currency = currency.uppercased()
        looking = true
        problem = nil
        Task {
            defer { looking = false }
            do {
                let service = try supplier.service(credentials)
                matches = try await service.match(requests, country: country, currency: currency)
                recost()
            } catch {
                problem = "\(error)"
            }
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = (board.boardFile?.deletingPathExtension().lastPathComponent ?? "board") + " parts.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Sourcing.csv(lines).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            problem = "\(error)"
        }
    }
}
