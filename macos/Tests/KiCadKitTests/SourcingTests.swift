import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import KiCadKit

/// The suppliers' APIs asked through a stand-in for the network: the requests JSpice sends (Nexar's token and its
/// supMultiMatch query, Mouser's part number search) and the answers read back (in the forms Nexar's schema and
/// Mouser's API documentation give them); a bill of materials costed. With JSPICE_SOURCING_LIVE, the query is sent to
/// Nexar itself without a token, which checks it against its schema before refusing it for want of one.
final class SourcingTests: XCTestCase {
    /// Records the requests and answers each from `answer`
    final class Stub: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [URLRequest] = []
        let answer: (URLRequest) -> (Data, Int)
        init(_ answer: @escaping (URLRequest) -> (Data, Int)) { self.answer = answer }
        var transport: HTTPTransport {
            { request in
                self.lock.withLock { self.requests.append(request) }
                return self.answer(request)
            }
        }
    }

    static func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    static func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    static func form(_ request: URLRequest) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: request.httpBody ?? Data(), as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            out[kv[0]] = kv.count > 1 ? kv[1].removingPercentEncoding : ""
        }
        return out
    }

    /// A part of Nexar's answer: two sellers, one of them with two offers
    static let nexarPart: [String: Any] = [
        "mpn": "NE555P", "manufacturer": ["name": "Texas Instruments"], "shortDescription": "Timer", "octopartUrl": "https://octopart.com/ne555p",
        "sellers": [
            ["company": ["name": "Digi-Key"], "isAuthorized": true, "offers": [
                ["sku": "296-1411-5-ND", "inventoryLevel": 5000, "moq": 1, "orderMultiple": 1, "packaging": "Tube", "clickUrl": "https://dk",
                 "prices": [["quantity": 1, "price": 0.6, "currency": "USD", "convertedPrice": 0.55, "convertedCurrency": "EUR"],
                            ["quantity": 10, "price": 0.5, "currency": "USD", "convertedPrice": 0.46, "convertedCurrency": "EUR"]]]
            ]],
            ["company": ["name": "Broker"], "isAuthorized": false, "offers": [
                ["sku": "X", "inventoryLevel": 3, "moq": 1, "orderMultiple": 1, "clickUrl": "https://b",
                 "prices": [["quantity": 1, "price": 0.1, "currency": "USD", "convertedPrice": 0.09, "convertedCurrency": "EUR"]]],
                ["sku": "Y", "inventoryLevel": 100000, "moq": 100, "orderMultiple": 50, "clickUrl": "https://b2",
                 "prices": [["quantity": 100, "price": 0.3, "currency": "USD", "convertedPrice": 0.28, "convertedCurrency": "EUR"]]]
            ]]
        ]
    ]

    func testNexarTokenAndMultiMatch() async throws {
        let stub = Stub { request in
            if request.url == NexarService.tokenURL {
                return (Self.json(["access_token": "tok", "expires_in": 86400, "token_type": "Bearer"]), 200)
            }
            let queries = ((Self.body(request)["variables"] as? [String: Any])?["queries"] as? [[String: Any]]) ?? []
            let matches: [[String: Any]] = queries.map { q in
                let ref = q["reference"] as? String ?? ""
                if q["mpn"] as? String == "NE555P" { return ["reference": ref, "hits": 1, "parts": [Self.nexarPart]] }
                return ["reference": ref, "hits": 0, "parts": [], "error": "no match"]
            }
            return (Self.json(["data": ["supMultiMatch": matches]]), 200)
        }
        let service = try PartSupplier.nexar.service(["id&1", "s=cret"], transport: stub.transport)
        // (25 parts: two batches of twenty and five; one token for both)
        var requests = [SourcingRequest(reference: "U1", mpn: "NE555P", manufacturer: "Texas Instruments"),
                        SourcingRequest(reference: "R1", sku: "C25804", seller: "LCSC")]
        requests += (2...24).map { SourcingRequest(reference: "C\($0)", mpn: "CAP\($0)") }
        let matches = try await service.match(requests, country: "FR", currency: "EUR")
        XCTAssertEqual(matches.map(\.request), requests)
        XCTAssertEqual(stub.requests.count, 3)

        let token = stub.requests[0]
        XCTAssertEqual(token.httpMethod, "POST")
        XCTAssertEqual(token.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(Self.form(token), ["grant_type": "client_credentials", "client_id": "id&1", "client_secret": "s=cret", "scope": "supply.domain"])

        let first = stub.requests[1]
        XCTAssertEqual(first.url, NexarService.apiURL)
        XCTAssertEqual(first.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let body = Self.body(first)
        XCTAssertEqual(body["query"] as? String, NexarService.query)
        let variables = body["variables"] as! [String: Any]
        XCTAssertEqual(variables["country"] as? String, "FR")
        XCTAssertEqual(variables["currency"] as? String, "EUR")
        let queries = variables["queries"] as! [[String: Any]]
        XCTAssertEqual(queries.count, 20)
        XCTAssertEqual(queries[0]["mpn"] as? String, "NE555P")
        XCTAssertEqual(queries[0]["manufacturer"] as? String, "Texas Instruments")
        XCTAssertEqual(queries[0]["reference"] as? String, "U1")
        XCTAssertEqual(queries[1]["sku"] as? String, "C25804")
        XCTAssertEqual(queries[1]["seller"] as? String, "LCSC")
        XCTAssertNil(queries[1]["mpn"])
        XCTAssertEqual(((Self.body(stub.requests[2])["variables"] as! [String: Any])["queries"] as! [Any]).count, 5)

        let u1 = matches[0]
        XCTAssertNil(u1.error)
        XCTAssertEqual(u1.parts.count, 1)
        let part = u1.parts[0]
        XCTAssertEqual(part.mpn, "NE555P")
        XCTAssertEqual(part.manufacturer, "Texas Instruments")
        XCTAssertEqual(part.url, "https://octopart.com/ne555p")
        XCTAssertEqual(part.offers.map(\.seller), ["Digi-Key", "Broker", "Broker"])
        let dk = part.offers[0]
        XCTAssertEqual(dk.sku, "296-1411-5-ND")
        XCTAssertEqual(dk.stock, 5000)
        XCTAssertEqual(dk.packaging, "Tube")
        XCTAssertEqual(dk.authorized, true)
        // (the prices converted to the currency asked for)
        XCTAssertEqual(dk.prices, [PriceBreak(quantity: 1, price: 0.55, currency: "EUR"), PriceBreak(quantity: 10, price: 0.46, currency: "EUR")])
        XCTAssertEqual(matches[1].error, "no match")
        XCTAssertTrue(matches[1].parts.isEmpty)
    }

    func testNexarRefusals() async throws {
        let refused = Stub { _ in (Self.json(["error": "invalid_client"]), 400) }
        let service = try PartSupplier.nexar.service(["a", "b"], transport: refused.transport)
        do {
            _ = try await service.match([SourcingRequest(reference: "U1", mpn: "NE555P")], country: "US", currency: "USD")
            XCTFail("a refused token")
        } catch let SourcingError.http(status, text) {
            XCTAssertEqual(status, 400)
            XCTAssertTrue(text.contains("invalid_client"), text)
        }
        // (an answer of GraphQL errors only)
        let errors = Stub { request in
            request.url == NexarService.tokenURL ? (Self.json(["access_token": "t", "expires_in": 60]), 200)
                : (Self.json(["errors": [["message": "Token validation failed."]], "data": NSNull()]), 200)
        }
        do {
            _ = try await PartSupplier.nexar.service(["a", "b"], transport: errors.transport)
                .match([SourcingRequest(reference: "U1", mpn: "NE555P")], country: "US", currency: "USD")
            XCTFail("an answer of errors")
        } catch let SourcingError.service(text) {
            XCTAssertEqual(text, "Nexar: Token validation failed.")
        }
        XCTAssertThrowsError(try PartSupplier.nexar.service(["a", " "])) { XCTAssertEqual($0 as? SourcingError, .noCredentials(.nexar)) }
    }

    /// A part of Mouser's answer
    static func mouserPart(_ mpn: String, mouser: String, stock: String, prices: [(Int, Double, String)]) -> [String: Any] {
        ["ManufacturerPartNumber": mpn, "Manufacturer": "Yageo", "Description": "Thick film resistor", "MouserPartNumber": mouser,
         "Availability": "\(stock) In Stock", "AvailabilityInStock": stock, "Min": "1", "Mult": "1", "Reeling": true,
         "ProductDetailUrl": "https://www.mouser.com/\(mouser)",
         "PriceBreaks": prices.map { ["Quantity": $0.0, "Price": $0.2, "RawPrice": $0.1, "Currency": "EUR"] }]
    }

    func testMouserPartNumberSearch() async throws {
        let stub = Stub { request in
            let numbers = ((Self.body(request)["SearchByPartRequest"] as? [String: Any])?["mouserPartNumber"] as? String ?? "").split(separator: "|")
            let parts = numbers.compactMap { n -> [String: Any]? in
                n.uppercased() == "RC0603FR-0710KL" ? Self.mouserPart("RC0603FR-0710KL", mouser: "603-RC0603FR-0710KL", stock: "1234567",
                                                          prices: [(1, 0.1, "0,10 €"), (100, 0.012, "0,012 €")]) : nil
            }
            return (Self.json(["Errors": [], "SearchResults": ["NumberOfResult": parts.count, "Parts": parts]]), 200)
        }
        let service = try PartSupplier.mouser.service(["KEY-1"], transport: stub.transport)
        var requests = [SourcingRequest(reference: "R1", mpn: "rc0603fr-0710kl"),
                        SourcingRequest(reference: "R2", sku: "C25804", seller: "LCSC"),
                        SourcingRequest(reference: "R3")]
        requests += (4...13).map { SourcingRequest(reference: "R\($0)", mpn: "PART\($0)") }
        let matches = try await service.match(requests, country: "FR", currency: "EUR")
        XCTAssertEqual(matches.map(\.request), requests)
        // (eleven numbers Mouser can search for: ten, then one)
        XCTAssertEqual(stub.requests.count, 2)
        let first = stub.requests[0]
        XCTAssertEqual(first.httpMethod, "POST")
        let components = URLComponents(url: first.url!, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.path, "/api/v1/search/partnumber")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "apiKey", value: "KEY-1")])
        let search = Self.body(first)["SearchByPartRequest"] as! [String: Any]
        XCTAssertEqual(search["partSearchOptions"] as? String, "Exact")
        XCTAssertEqual((search["mouserPartNumber"] as? String)?.split(separator: "|").count, 10)
        XCTAssertEqual((search["mouserPartNumber"] as? String)?.split(separator: "|").first, "rc0603fr-0710kl")

        let r1 = matches[0]
        XCTAssertEqual(r1.parts.count, 1)
        let offer = r1.parts[0].offers[0]
        XCTAssertEqual(offer.seller, "Mouser")
        XCTAssertEqual(offer.sku, "603-RC0603FR-0710KL")
        XCTAssertEqual(offer.stock, 1234567)
        XCTAssertEqual(offer.packaging, "Reel")
        XCTAssertEqual(offer.prices, [PriceBreak(quantity: 1, price: 0.1, currency: "EUR"), PriceBreak(quantity: 100, price: 0.012, currency: "EUR")])
        XCTAssertEqual(matches[1].error, "Mouser does not search LCSC's numbers")
        XCTAssertEqual(matches[2].error, "no part number")
        XCTAssertTrue(matches[3].parts.isEmpty)
        XCTAssertNil(matches[3].error)
    }

    func testMouserErrors() async throws {
        // (Mouser's answer to a key it does not know, as it gives it)
        let stub = Stub { _ in
            (Self.json(["Errors": [["Id": 0, "Code": "Invalid", "Message": "Invalid unique identifier.", "ResourceKey": "InvalidIdentifier",
                                    "ResourceFormatString": NSNull(), "ResourceFormatString2": NSNull(), "PropertyName": "API Key"]],
                        "SearchResults": NSNull()]), 200)
        }
        do {
            _ = try await PartSupplier.mouser.service(["bad"], transport: stub.transport)
                .match([SourcingRequest(reference: "R1", mpn: "RC0603FR-0710KL")], country: "US", currency: "USD")
            XCTFail("an unknown key")
        } catch let SourcingError.service(text) {
            XCTAssertEqual(text, "Mouser: API Key: Invalid unique identifier.")
        }
    }

    func testLocalePrices() {
        XCTAssertEqual(MouserService.localePrice("$0.10"), 0.10)
        XCTAssertEqual(MouserService.localePrice("0,10 €"), 0.10)
        XCTAssertEqual(MouserService.localePrice("$0.012"), 0.012)
        XCTAssertEqual(MouserService.localePrice("$1,234.56"), 1234.56)
        XCTAssertEqual(MouserService.localePrice("1.234,56 €"), 1234.56)
        XCTAssertEqual(MouserService.localePrice("$1,000"), 1000)
        XCTAssertEqual(MouserService.localePrice("£12.5"), 12.5)
        XCTAssertNil(MouserService.localePrice("Quote"))
        XCTAssertEqual(MouserService.leadingNumber("1,234 In Stock"), 1234)
    }

    func testOrderQuantitiesAndChoice() {
        let offer = SupplierOffer(seller: "A", sku: "a", stock: 1000, minimum: 10, multiple: 5,
                                  prices: [PriceBreak(quantity: 100, price: 0.05, currency: "USD"), PriceBreak(quantity: 10, price: 0.1, currency: "USD")])
        XCTAssertEqual(offer.prices.map(\.quantity), [10, 100])
        XCTAssertEqual(offer.orderQuantity(3), 10)
        XCTAssertEqual(offer.orderQuantity(12), 15)
        XCTAssertEqual(offer.unitPrice(15)?.price, 0.1)
        XCTAssertEqual(offer.unitPrice(100)?.price, 0.05)

        // (the broker's cheap offer has too few in stock for 4; the 100-minimum one costs 28 for 100 against 2.2 for 4)
        let part = NexarService.part(Self.nexarPart)
        let choice = Sourcing.choose([part], needed: 4)!
        XCTAssertEqual(choice.offer.sku, "296-1411-5-ND")
        XCTAssertEqual(choice.orderQuantity, 4)
        XCTAssertEqual(choice.unitPrice, 0.55)
        XCTAssertEqual(choice.shortfall, 0)
        // (for 2, the broker's has enough and costs least; not if only authorized sellers are taken)
        XCTAssertEqual(Sourcing.choose([part], needed: 2)?.offer.sku, "X")
        XCTAssertEqual(Sourcing.choose([part], needed: 2, authorizedOnly: true)?.offer.sku, "296-1411-5-ND")
        // (more than any has: the one short the least is still taken, its shortfall said)
        let short = Sourcing.choose([part], needed: 200_000)!
        XCTAssertEqual(short.offer.sku, "Y")
        XCTAssertEqual(short.shortfall, 100_000)
    }

    func testBillOfMaterialsCosted() {
        let lines = [
            KiCadFabrication.BOMLine(references: ["U1", "U2"], value: "NE555", footprint: "Package_DIP:DIP-8_W7.62mm", mpn: "NE555P", manufacturer: "Texas Instruments"),
            KiCadFabrication.BOMLine(references: ["R1"], value: "10k", footprint: "Resistor_SMD:R_0603_1608Metric", partNumber: "C25804"),
            KiCadFabrication.BOMLine(references: ["J1"], value: "Conn", footprint: "Connector:Header")
        ]
        let requests = Sourcing.requests(lines)
        XCTAssertEqual(requests[0], SourcingRequest(reference: "U1", mpn: "NE555P", manufacturer: "Texas Instruments"))
        XCTAssertEqual(requests[1], SourcingRequest(reference: "R1", sku: "C25804", seller: "LCSC"))
        XCTAssertNil(requests[2])
        let matches = [SourcingMatch(request: requests[0]!, parts: [NexarService.part(Self.nexarPart)]),
                       SourcingMatch(request: requests[1]!, parts: [], error: "no match")]
        let costed = Sourcing.cost(lines, matches: matches, boards: 5)
        XCTAssertEqual(costed.map(\.needed), [10, 5, 5])
        XCTAssertEqual(costed[0].choice?.offer.sku, "296-1411-5-ND")
        XCTAssertEqual(costed[0].choice?.unitPrice, 0.46)
        XCTAssertEqual(costed[1].note, "no match")
        XCTAssertEqual(costed[2].note, "no part number")
        XCTAssertEqual(Sourcing.totals(costed)["EUR"]!, 4.6, accuracy: 1e-9)
        let csv = Sourcing.csv(costed).split(separator: "\n")
        XCTAssertEqual(csv.count, 4)
        XCTAssertTrue(csv[1].hasPrefix("\"U1,U2\",10,NE555,"), String(csv[1]))
    }

    /// Nexar's schema, by its own server: the query sent without a token is refused for want of one, not for a field
    /// or an argument it does not know (which it checks first)
    func testNexarQueryAgainstItsSchema() async throws {
        guard ProcessInfo.processInfo.environment["JSPICE_SOURCING_LIVE"] != nil else { throw XCTSkip("JSPICE_SOURCING_LIVE not set") }
        let service = NexarService(clientID: "", clientSecret: "")
        let request = try await service.graphQLRequest([SourcingRequest(reference: "U1", mpn: "NE555P"), SourcingRequest(reference: "R1", sku: "C25804", seller: "LCSC")],
                                                       country: "US", currency: "USD", token: "none")
        let (data, _) = try await defaultHTTPTransport(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let errors = json["errors"] as? [[String: Any]] ?? []
        let codes = errors.compactMap { ($0["extensions"] as? [String: Any])?["code"] as? String }
        XCTAssertFalse(errors.isEmpty)
        XCTAssertEqual(Set(codes), ["AuthInvalidToken"], String(decoding: data, as: UTF8.self))
    }
}
