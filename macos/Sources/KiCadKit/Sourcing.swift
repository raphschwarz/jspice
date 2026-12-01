import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Parts' stock and prices from a distributor's or an aggregator's API, for a board's bill of materials: the
// suppliers a user picks from (Octopart through Nexar, Mouser), each with the user's own credentials, one way of
// asking all of them, and the board's lines costed from what they answer.

/// A service that knows parts' stock and prices
public enum PartSupplier: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Octopart's data through Nexar's API: offers of many distributors (Digi-Key, Mouser, LCSC, Farnell, …)
    case nexar
    /// Mouser's own Search API: Mouser's stock and prices
    case mouser

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nexar: return "Octopart (Nexar)"
        case .mouser: return "Mouser"
        }
    }

    /// The credentials it asks for, by name, in order
    public var credentialNames: [String] {
        switch self {
        case .nexar: return ["Client ID", "Client secret"]
        case .mouser: return ["Search API key"]
        }
    }

    /// Where a user gets them
    public var signUpURL: URL {
        switch self {
        case .nexar: return URL(string: "https://portal.nexar.com")!
        case .mouser: return URL(string: "https://www.mouser.com/api-search/")!
        }
    }

    /// What it covers, for the user choosing
    public var summary: String {
        switch self {
        case .nexar: return "Offers from many distributors (Digi-Key, Mouser, LCSC, Farnell and others), by manufacturer part number or a distributor's own number. A Nexar app's client ID and secret; Nexar's free plan has a monthly limit of parts."
        case .mouser: return "Mouser's stock and prices, by manufacturer part number or Mouser's own number. A Mouser account's Search API key."
        }
    }

    /// The service with these credentials (in the order of `credentialNames`)
    public func service(_ credentials: [String], transport: @escaping HTTPTransport = defaultHTTPTransport) throws -> any PartSearchService {
        let values = credentials.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard values.count == credentialNames.count, !values.contains(where: \.isEmpty) else { throw SourcingError.noCredentials(self) }
        switch self {
        case .nexar: return NexarService(clientID: values[0], clientSecret: values[1], transport: transport)
        case .mouser: return MouserService(apiKey: values[0], transport: transport)
        }
    }
}

/// An HTTP request sent, and its answer's body and status
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, Int)

/// URLSession's
public let defaultHTTPTransport: HTTPTransport = { request in
    try await withCheckedThrowingContinuation { continuation in
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { return continuation.resume(throwing: error) }
            continuation.resume(returning: (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
        }.resume()
    }
}

public enum SourcingError: Error, CustomStringConvertible, Equatable {
    case noCredentials(PartSupplier)
    /// The service refused or failed: its status and what it said
    case http(Int, String)
    /// The service answered with errors of its own
    case service(String)
    /// An answer not in the form expected
    case unreadable(String)

    public var description: String {
        switch self {
        case .noCredentials(let s): return "\(s.title) needs its \(s.credentialNames.joined(separator: " and ").lowercased())."
        case .http(let status, let text): return "The service answered \(status)" + (text.isEmpty ? "." : ": \(text)")
        case .service(let text): return text
        case .unreadable(let text): return "The service's answer could not be read: \(text)"
        }
    }
}

/// A part asked for: by its manufacturer's part number (and, if known, its manufacturer), or by a distributor's own
/// number (an LCSC number, "C25804", with `seller` "LCSC")
public struct SourcingRequest: Sendable, Hashable, Codable {
    /// What the answer is matched back by (the line's first reference, say)
    public var reference: String
    public var mpn: String
    public var manufacturer: String
    public var sku: String
    public var seller: String

    public init(reference: String, mpn: String = "", manufacturer: String = "", sku: String = "", seller: String = "") {
        (self.reference, self.mpn, self.manufacturer, self.sku, self.seller) = (reference, mpn, manufacturer, sku, seller)
    }
}

/// A price for so many and more
public struct PriceBreak: Sendable, Hashable, Codable {
    public var quantity: Int
    public var price: Double
    public var currency: String

    public init(quantity: Int, price: Double, currency: String) {
        (self.quantity, self.price, self.currency) = (quantity, price, currency)
    }
}

/// A seller's offer of a part
public struct SupplierOffer: Sendable, Hashable, Codable {
    public var seller: String
    /// The seller's own number for it
    public var sku: String
    /// In stock (nil: not said)
    public var stock: Int?
    /// The fewest it sells, and the step it sells in
    public var minimum: Int
    public var multiple: Int
    public var packaging: String
    public var prices: [PriceBreak]
    public var url: String
    /// An authorized distributor of the maker's (nil: not said)
    public var authorized: Bool?

    public init(seller: String, sku: String, stock: Int?, minimum: Int = 1, multiple: Int = 1, packaging: String = "",
                prices: [PriceBreak], url: String = "", authorized: Bool? = nil) {
        (self.seller, self.sku, self.stock, self.minimum, self.multiple) = (seller, sku, stock, max(1, minimum), max(1, multiple))
        (self.packaging, self.prices, self.url, self.authorized) = (packaging, prices.sorted { $0.quantity < $1.quantity }, url, authorized)
    }

    /// The quantity to order for `needed`: at least the minimum and the first price break, in the seller's steps
    public func orderQuantity(_ needed: Int) -> Int {
        var q = max(needed, minimum, prices.first?.quantity ?? 1)
        if q % multiple != 0 { q += multiple - q % multiple }
        return q
    }

    /// The unit price at `quantity`: the greatest break at or below it (nil without prices)
    public func unitPrice(_ quantity: Int) -> PriceBreak? {
        prices.last { $0.quantity <= quantity } ?? prices.first
    }
}

/// A part found, with its offers
public struct SourcedPart: Sendable, Hashable, Codable {
    public var mpn: String
    public var manufacturer: String
    public var description: String
    public var url: String
    public var offers: [SupplierOffer]

    public init(mpn: String, manufacturer: String, description: String = "", url: String = "", offers: [SupplierOffer]) {
        (self.mpn, self.manufacturer, self.description, self.url, self.offers) = (mpn, manufacturer, description, url, offers)
    }
}

/// What a request found: its parts (the best first), or why none
public struct SourcingMatch: Sendable, Hashable, Codable {
    public var request: SourcingRequest
    public var parts: [SourcedPart]
    public var error: String?

    public init(request: SourcingRequest, parts: [SourcedPart], error: String? = nil) {
        (self.request, self.parts, self.error) = (request, parts, error)
    }
}

/// A supplier's API, asked for many parts at once
public protocol PartSearchService: Sendable {
    var supplier: PartSupplier { get }
    /// Each request's parts and offers, in the order of `requests`; prices in `currency` where the service converts
    /// them, for delivery to `country` (ISO 3166 codes: "US", "FR")
    func match(_ requests: [SourcingRequest], country: String, currency: String) async throws -> [SourcingMatch]
}

// MARK: - Nexar (Octopart)

/// Nexar's supply API: an access token from its identity server for the app's client ID and secret (OAuth's client
/// credentials, scope supply.domain), kept until it expires; then supMultiMatch, twenty parts a query
public actor NexarService: PartSearchService {
    public nonisolated let supplier = PartSupplier.nexar
    public static let tokenURL = URL(string: "https://identity.nexar.com/connect/token")!
    public static let apiURL = URL(string: "https://api.nexar.com/graphql")!
    static let batch = 20

    let clientID: String
    let clientSecret: String
    let transport: HTTPTransport
    private var token: (value: String, expires: Date)?

    public init(clientID: String, clientSecret: String, transport: @escaping HTTPTransport = defaultHTTPTransport) {
        (self.clientID, self.clientSecret, self.transport) = (clientID, clientSecret, transport)
    }

    /// The query: each match's parts, their sellers' offers and prices (converted to the currency asked for)
    public static let query = """
        query Match($queries: [SupPartMatchQuery!]!, $country: String!, $currency: String!) {
          supMultiMatch(queries: $queries, country: $country, currency: $currency) {
            reference
            hits
            error
            parts {
              mpn
              manufacturer { name }
              shortDescription
              octopartUrl
              sellers {
                company { name }
                isAuthorized
                offers {
                  sku
                  inventoryLevel
                  moq
                  orderMultiple
                  packaging
                  clickUrl
                  prices { quantity price currency convertedPrice convertedCurrency }
                }
              }
            }
          }
        }
        """

    /// The form fields of the token request
    static func formEncoded(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { k, v in
            k + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)
        }.joined(separator: "&").utf8)
    }

    func accessToken() async throws -> String {
        if let token, token.expires > Date() { return token.value }
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncoded([("grant_type", "client_credentials"), ("client_id", clientID),
                                             ("client_secret", clientSecret), ("scope", "supply.domain")])
        let (data, status) = try await transport(request)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard status == 200, let value = json?["access_token"] as? String else {
            let why = (json?["error_description"] as? String) ?? (json?["error"] as? String) ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw SourcingError.http(status, "Nexar did not give an access token (\(why)); check the client ID and secret")
        }
        let lifetime = (json?["expires_in"] as? Double) ?? 3600
        // (a minute early, so as not to send one about to expire)
        token = (value, Date().addingTimeInterval(max(0, lifetime - 60)))
        return value
    }

    /// The request of one batch
    func graphQLRequest(_ requests: [SourcingRequest], country: String, currency: String, token: String) throws -> URLRequest {
        let queries: [[String: Any]] = requests.map { r in
            var q: [String: Any] = ["reference": r.reference, "start": 0, "limit": 1]
            if !r.mpn.isEmpty {
                q["mpn"] = r.mpn
                if !r.manufacturer.isEmpty { q["manufacturer"] = r.manufacturer }
            } else {
                q["sku"] = r.sku
                if !r.seller.isEmpty { q["seller"] = r.seller }
            }
            return q
        }
        var request = URLRequest(url: Self.apiURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": Self.query, "variables": ["queries": queries, "country": country, "currency": currency]
        ])
        return request
    }

    public func match(_ requests: [SourcingRequest], country: String, currency: String) async throws -> [SourcingMatch] {
        var out: [SourcingMatch] = []
        var start = 0
        while start < requests.count {
            let batch = Array(requests[start..<min(start + Self.batch, requests.count)])
            start += Self.batch
            let request = try graphQLRequest(batch, country: country, currency: currency, token: try await accessToken())
            var (data, status) = try await transport(request)
            if status == 401 {
                // (a token the service no longer takes: a new one, once)
                token = nil
                (data, status) = try await transport(try graphQLRequest(batch, country: country, currency: currency, token: try await accessToken()))
            }
            out += try Self.parse(data, status: status, requests: batch)
        }
        return out
    }

    /// The matches of one batch's answer, in the order of its requests
    static func parse(_ data: Data, status: Int, requests: [SourcingRequest]) throws -> [SourcingMatch] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw status == 200 ? SourcingError.unreadable(String(decoding: data.prefix(300), as: UTF8.self))
                : SourcingError.http(status, String(decoding: data.prefix(300), as: UTF8.self))
        }
        let errors = (json["errors"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
        guard let matches = (json["data"] as? [String: Any])?["supMultiMatch"] as? [[String: Any]] else {
            if !errors.isEmpty { throw SourcingError.service("Nexar: " + errors.joined(separator: "; ")) }
            throw status == 200 ? SourcingError.unreadable("no supMultiMatch") : SourcingError.http(status, "")
        }
        var byReference: [String: [String: Any]] = [:]
        for (i, m) in matches.enumerated() {
            byReference[(m["reference"] as? String) ?? (i < requests.count ? requests[i].reference : "")] = m
        }
        return requests.map { r in
            guard let m = byReference[r.reference] else { return SourcingMatch(request: r, parts: [], error: "not answered") }
            let parts = (m["parts"] as? [[String: Any]] ?? []).map(part)
            return SourcingMatch(request: r, parts: parts, error: m["error"] as? String)
        }
    }

    static func part(_ p: [String: Any]) -> SourcedPart {
        var offers: [SupplierOffer] = []
        for seller in p["sellers"] as? [[String: Any]] ?? [] {
            let name = ((seller["company"] as? [String: Any])?["name"] as? String) ?? ""
            for o in seller["offers"] as? [[String: Any]] ?? [] {
                let prices: [PriceBreak] = (o["prices"] as? [[String: Any]] ?? []).compactMap { b in
                    guard let q = int(b["quantity"]) else { return nil }
                    // (converted to the currency asked for, where Nexar converts it)
                    if let c = double(b["convertedPrice"]), let cur = b["convertedCurrency"] as? String, !cur.isEmpty {
                        return PriceBreak(quantity: q, price: c, currency: cur)
                    }
                    guard let v = double(b["price"]) else { return nil }
                    return PriceBreak(quantity: q, price: v, currency: b["currency"] as? String ?? "")
                }
                offers.append(SupplierOffer(seller: name, sku: o["sku"] as? String ?? "", stock: int(o["inventoryLevel"]),
                                            minimum: int(o["moq"]) ?? 1, multiple: int(o["orderMultiple"]) ?? 1,
                                            packaging: o["packaging"] as? String ?? "", prices: prices,
                                            url: o["clickUrl"] as? String ?? "", authorized: seller["isAuthorized"] as? Bool))
            }
        }
        return SourcedPart(mpn: p["mpn"] as? String ?? "", manufacturer: ((p["manufacturer"] as? [String: Any])?["name"] as? String) ?? "",
                           description: p["shortDescription"] as? String ?? "", url: p["octopartUrl"] as? String ?? "", offers: offers)
    }
}

// MARK: - Mouser

/// Mouser's Search API (v1): search/partnumber with the account's key, ten part numbers a request (its limit),
/// joined by "|", matched exactly; each answer's parts matched back to the requests by their manufacturer's or
/// Mouser's number. Prices are in the currency of the key's account.
public struct MouserService: PartSearchService {
    public let supplier = PartSupplier.mouser
    public static let searchURL = URL(string: "https://api.mouser.com/api/v1/search/partnumber")!
    static let batch = 10

    let apiKey: String
    let transport: HTTPTransport

    public init(apiKey: String, transport: @escaping HTTPTransport = defaultHTTPTransport) {
        (self.apiKey, self.transport) = (apiKey, transport)
    }

    /// The number a request is searched by: its manufacturer's, else a Mouser number of its own
    static func searchNumber(_ r: SourcingRequest) -> String? {
        if !r.mpn.isEmpty { return r.mpn }
        if !r.sku.isEmpty, r.seller.isEmpty || r.seller.lowercased() == "mouser" { return r.sku }
        return nil
    }

    static func key(_ s: String) -> String { s.uppercased().filter { !$0.isWhitespace } }

    func searchRequest(_ numbers: [String]) throws -> URLRequest {
        var components = URLComponents(url: Self.searchURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "apiKey", value: apiKey)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "SearchByPartRequest": ["mouserPartNumber": numbers.joined(separator: "|"), "partSearchOptions": "Exact"]
        ])
        return request
    }

    public func match(_ requests: [SourcingRequest], country: String, currency: String) async throws -> [SourcingMatch] {
        // (Mouser's numbers are 3 to 40 characters long; one it cannot search for is left unanswered)
        let searchable = requests.compactMap { r -> (SourcingRequest, String)? in
            guard let n = Self.searchNumber(r), (3...40).contains(n.count), !n.contains("|") else { return nil }
            return (r, n)
        }
        var found: [String: [SourcedPart]] = [:]
        var start = 0
        while start < searchable.count {
            let batch = searchable[start..<min(start + Self.batch, searchable.count)]
            start += Self.batch
            let (data, status) = try await transport(try searchRequest(batch.map(\.1)))
            for part in try Self.parse(data, status: status) {
                for k in Set([Self.key(part.mpn)] + part.offers.map { Self.key($0.sku) }) { found[k, default: []].append(part) }
            }
        }
        return requests.map { r in
            guard let n = Self.searchNumber(r) else {
                return SourcingMatch(request: r, parts: [], error: r.sku.isEmpty ? "no part number" : "Mouser does not search \(r.seller)'s numbers")
            }
            guard (3...40).contains(n.count), !n.contains("|") else { return SourcingMatch(request: r, parts: [], error: "not a number Mouser takes") }
            var parts = found[Self.key(n)] ?? []
            // (a manufacturer asked for: its parts first)
            if !r.manufacturer.isEmpty {
                let m = r.manufacturer.lowercased()
                parts.sort { ($0.manufacturer.lowercased().contains(m) ? 0 : 1) < ($1.manufacturer.lowercased().contains(m) ? 0 : 1) }
            }
            return SourcingMatch(request: r, parts: parts)
        }
    }

    /// The parts of an answer
    static func parse(_ data: Data, status: Int) throws -> [SourcedPart] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw status == 200 ? SourcingError.unreadable(String(decoding: data.prefix(300), as: UTF8.self))
                : SourcingError.http(status, String(decoding: data.prefix(300), as: UTF8.self))
        }
        let errors = (json["Errors"] as? [[String: Any]] ?? []).compactMap { e -> String? in
            let message = e["Message"] as? String ?? e["Code"] as? String
            return message.map { m in (e["PropertyName"] as? String).map { "\($0): \(m)" } ?? m }
        }
        if !errors.isEmpty { throw SourcingError.service("Mouser: " + errors.joined(separator: "; ")) }
        guard status == 200 else { throw SourcingError.http(status, String(decoding: data.prefix(300), as: UTF8.self)) }
        let parts = (json["SearchResults"] as? [String: Any])?["Parts"] as? [[String: Any]] ?? []
        return parts.map { p in
            let prices: [PriceBreak] = (p["PriceBreaks"] as? [[String: Any]] ?? []).compactMap { b in
                guard let q = int(b["Quantity"]) else { return nil }
                // (RawPrice a number; Price the same written for the account's locale, "$0.10" or "0,10 €")
                guard let v = double(b["RawPrice"]) ?? localePrice(b["Price"] as? String) else { return nil }
                return PriceBreak(quantity: q, price: v, currency: b["Currency"] as? String ?? "")
            }
            let stock = int(p["AvailabilityInStock"]) ?? leadingNumber(p["Availability"] as? String)
            let offer = SupplierOffer(seller: "Mouser", sku: p["MouserPartNumber"] as? String ?? "", stock: stock,
                                      minimum: int(p["Min"]) ?? 1, multiple: int(p["Mult"]) ?? 1,
                                      packaging: (p["Reeling"] as? Bool) == true ? "Reel" : "", prices: prices,
                                      url: p["ProductDetailUrl"] as? String ?? "", authorized: true)
            return SourcedPart(mpn: p["ManufacturerPartNumber"] as? String ?? "", manufacturer: p["Manufacturer"] as? String ?? "",
                               description: p["Description"] as? String ?? "", url: p["ProductDetailUrl"] as? String ?? "", offers: [offer])
        }
    }

    /// A price as Mouser writes it for the account's locale ("$1,234.56", "1.234,56 €", "$0.012"): with both "." and
    /// ",", the last of them is the decimal point; with one of them once, it is, unless the number is 1 to 3 digits,
    /// that sign, and three digits more (a thousands sign, "1,000"); with one of them more than once, they are
    /// thousands signs
    static func localePrice(_ text: String?) -> Double? {
        guard let text else { return nil }
        let kept = String(text.filter { $0.isNumber || $0 == "." || $0 == "," })
        let signs = kept.filter { $0 == "." || $0 == "," }
        guard !kept.isEmpty else { return nil }
        guard let last = kept.lastIndex(where: { $0 == "." || $0 == "," }) else { return Double(kept) }
        let before = kept[..<last].filter(\.isNumber), after = kept[kept.index(after: last)...]
        let decimal: Bool
        if Set(signs).count == 2 { decimal = true }
        else if signs.count > 1 { decimal = false }
        else { decimal = !(after.count == 3 && before != "0" && (1...3).contains(before.count)) }
        return Double(decimal ? before + "." + after : before + after)
    }

    static func leadingNumber(_ text: String?) -> Int? {
        guard let text else { return nil }
        let digits = text.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "," || $0 == "." }.filter(\.isNumber)
        return Int(digits)
    }
}

private func int(_ v: Any?) -> Int? {
    if let i = v as? Int { return i }
    if let d = v as? Double { return Int(d) }
    if let s = v as? String { return Int(s.filter(\.isNumber)) }
    if let n = v as? NSNumber { return n.intValue }
    return nil
}

private func double(_ v: Any?) -> Double? {
    if let d = v as? Double { return d }
    if let i = v as? Int { return Double(i) }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

// MARK: - A board's bill of materials, costed

public enum Sourcing {
    /// The request of each line of the bill of materials: by its manufacturer's part number, else by its board house's
    /// number at LCSC; nil for a line with neither
    public static func requests(_ lines: [KiCadFabrication.BOMLine]) -> [SourcingRequest?] {
        lines.map { line in
            let reference = line.references.first ?? line.value
            if !line.mpn.isEmpty { return SourcingRequest(reference: reference, mpn: line.mpn, manufacturer: line.manufacturer) }
            if !line.partNumber.isEmpty { return SourcingRequest(reference: reference, sku: line.partNumber, seller: "LCSC") }
            return nil
        }
    }

    /// A line costed: the offer chosen and what ordering from it comes to
    public struct Choice: Sendable, Hashable {
        public var part: SourcedPart
        public var offer: SupplierOffer
        public var orderQuantity: Int
        public var unitPrice: Double
        public var currency: String
        /// Fewer in stock than the order needs (0: enough, or stock not said)
        public var shortfall: Int
        public var extended: Double { unitPrice * Double(orderQuantity) }
    }

    public struct Line: Sendable, Hashable {
        public var bom: KiCadFabrication.BOMLine
        /// For the boards asked for
        public var needed: Int
        public var match: SourcingMatch?
        public var choice: Choice?
        /// Why it is not costed: no part number, nothing found, nothing with a price
        public var note: String?
    }

    /// The best offer for `needed`: one with enough in stock before one without (and of those without, the one short
    /// the fewest), then the least the order costs, then the most in stock; offers of other currencies compared as
    /// they are (each costed in its own); authorized sellers only, where `authorizedOnly`
    public static func choose(_ parts: [SourcedPart], needed: Int, authorizedOnly: Bool = false) -> Choice? {
        var best: Choice?
        func better(_ a: Choice, _ b: Choice) -> Bool {
            if a.shortfall != b.shortfall { return a.shortfall < b.shortfall }
            if a.extended != b.extended { return a.extended < b.extended }
            return (a.offer.stock ?? 0) > (b.offer.stock ?? 0)
        }
        for part in parts {
            for offer in part.offers where !authorizedOnly || offer.authorized != false {
                let q = offer.orderQuantity(needed)
                guard let price = offer.unitPrice(q), price.price > 0 else { continue }
                let shortfall = offer.stock.map { max(0, q - $0) } ?? 0
                let c = Choice(part: part, offer: offer, orderQuantity: q, unitPrice: price.price, currency: price.currency, shortfall: shortfall)
                if best.map({ better(c, $0) }) ?? true { best = c }
            }
        }
        return best
    }

    /// The lines of the bill of materials for `boards` boards, each with what its request found and the offer chosen
    public static func cost(_ lines: [KiCadFabrication.BOMLine], matches: [SourcingMatch], boards: Int,
                            authorizedOnly: Bool = false) -> [Line] {
        let requests = self.requests(lines)
        var byReference: [String: SourcingMatch] = [:]
        for m in matches { byReference[m.request.reference] = m }
        return zip(lines, requests).map { line, request in
            let needed = line.references.count * max(1, boards)
            guard let request else { return Line(bom: line, needed: needed, match: nil, choice: nil, note: "no part number") }
            let match = byReference[request.reference]
            guard let match, !match.parts.isEmpty else {
                return Line(bom: line, needed: needed, match: match, choice: nil, note: match?.error ?? "not found")
            }
            let choice = choose(match.parts, needed: needed, authorizedOnly: authorizedOnly)
            return Line(bom: line, needed: needed, match: match, choice: choice, note: choice == nil ? "no offer with a price" : nil)
        }
    }

    /// The order's total in each currency of the offers chosen
    public static func totals(_ lines: [Line]) -> [String: Double] {
        var t: [String: Double] = [:]
        for l in lines { if let c = l.choice { t[c.currency, default: 0] += c.extended } }
        return t
    }

    /// The costed lines as CSV: references, quantity, value, part, seller, their number, stock, order, unit price,
    /// extended, currency, link
    public static func csv(_ lines: [Line]) -> String {
        var rows = [["References", "Quantity", "Value", "Footprint", "Manufacturer", "MPN", "Seller", "Seller's number",
                     "Stock", "Order", "Unit price", "Extended", "Currency", "Link", "Note"]]
        for l in lines {
            let c = l.choice
            rows.append([l.bom.references.joined(separator: ","), String(l.needed), l.bom.value, l.bom.footprint,
                         c?.part.manufacturer ?? l.bom.manufacturer, c?.part.mpn ?? l.bom.mpn, c?.offer.seller ?? "",
                         c?.offer.sku ?? "", c?.offer.stock.map(String.init) ?? "", c.map { String($0.orderQuantity) } ?? "",
                         c.map { String($0.unitPrice) } ?? "", c.map { String(format: "%.4f", $0.extended) } ?? "",
                         c?.currency ?? "", c?.offer.url ?? "", l.note ?? (c.map { $0.shortfall > 0 ? "\($0.shortfall) short" : "" } ?? "")])
        }
        return rows.map { $0.map(KiCadFabrication.csvField).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }
}
