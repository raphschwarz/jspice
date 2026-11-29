import Foundation

/// KiCad's symbol libraries, found as KiCad finds them: through the symbol library tables (the user's global
/// sym-lib-table, or KiCad's default one before KiCad has made the user's, then the project's), each library a
/// .kicad_sym file, its path written with KiCad's variables (${KICAD10_SYMBOL_DIR}, ${KIPRJMOD}…). The stock
/// libraries hold some twenty thousand symbols in a couple of hundred megabytes, so a library is not read into
/// symbols until one of its symbols is asked for: what a search needs of each symbol (its name, what it is derived
/// from, its reference, value, footprint, datasheet, description, keywords and footprint filters, and where it is in
/// its file) is found by one pass over the file's bytes, and kept from one run to the next beside KiCad's settings.
public final class KiCadSymbolLibrary: @unchecked Sendable {
    public struct Library: Sendable, Hashable {
        public var name: String
        public var file: URL
        public var description: String

        public init(name: String, file: URL, description: String = "") {
            (self.name, self.file, self.description) = (name, file, description)
        }
    }

    /// What is known of a symbol without reading it
    public struct Entry: Sendable, Hashable, Identifiable, Codable {
        public var library: String
        public var name: String
        public var extends: String?
        public var reference = ""
        public var value = ""
        public var footprint = ""
        public var datasheet = ""
        public var summary = ""
        public var keywords = ""
        public var footprintFilters = ""
        public var power = false
        /// Where the symbol's (symbol …) list is in its file, in bytes
        public var offset = 0
        public var length = 0

        public init(library: String, name: String) { (self.library, self.name) = (library, name) }

        /// "Library:Name"
        public var id: String { library + ":" + name }
    }

    public enum LoadError: Error, CustomStringConvertible {
        case badID(String)
        case noLibrary(String)
        case noSymbol(String)
        case unreadable(String)

        public var description: String {
            switch self {
            case .badID(let id): return "\"\(id)\" is not a symbol's Library:Name"
            case .noLibrary(let lib): return "No symbol library \"\(lib)\" is in KiCad's library tables"
            case .noSymbol(let id): return "The symbol \(id) is not in its library"
            case .unreadable(let what): return what
            }
        }
    }

    /// The libraries by name, the project's over the global ones
    public private(set) var libraries: [String: Library] = [:]
    /// Where the libraries' indexes are kept between runs (nil: nowhere)
    public var cacheFolder: URL?
    private var indexes: [String: [Entry]] = [:]
    private var symbols: [String: KiCadSymbol] = [:]
    private let lock = NSLock()

    public init(libraries: [Library], cacheFolder: URL? = nil) {
        for library in libraries { self.libraries[library.name] = library }
        self.cacheFolder = cacheFolder
    }

    /// The libraries `installation`'s KiCad would use: the user's table (or KiCad's default one), and the project's
    public convenience init(installation: KiCadInstallation, projectFolder: URL? = nil, cacheFolder: URL? = nil,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        var vars = installation.variables(environment: environment)
        if let projectFolder { vars["KIPRJMOD"] = projectFolder.path }
        var tables: [URL] = []
        let user = installation.settings(environment: environment).appendingPathComponent("sym-lib-table")
        if FileManager.default.fileExists(atPath: user.path) {
            tables.append(user)
        } else if let template = installation.templates?.appendingPathComponent("sym-lib-table") {
            tables.append(template)
        }
        if let projectFolder { tables.append(projectFolder.appendingPathComponent("sym-lib-table")) }
        var libraries: [Library] = []
        for table in tables {
            guard let text = try? String(contentsOf: table, encoding: .utf8) else { continue }
            libraries += KiCadFootprintLibrary.parseTable(text, variables: vars).map {
                Library(name: $0.name, file: $0.folder, description: $0.description)
            }
        }
        // without any table, the stock folder itself
        if libraries.isEmpty, let stock = installation.symbols(environment: environment),
           let names = try? FileManager.default.contentsOfDirectory(atPath: stock.path) {
            libraries = names.filter { $0.hasSuffix(".kicad_sym") }.sorted().map {
                Library(name: String($0.dropLast(10)), file: stock.appendingPathComponent($0))
            }
        }
        self.init(libraries: libraries.filter { FileManager.default.fileExists(atPath: $0.file.path) }, cacheFolder: cacheFolder)
    }

    /// Another library (the user's own parts), or one read again after it was written
    public func add(_ library: Library) {
        lock.lock()
        defer { lock.unlock() }
        libraries[library.name] = library
        indexes[library.name] = nil
        symbols = symbols.filter { KiCadFootprintLibrary.split($0.key)?.library != library.name }
    }

    public var libraryNames: [String] { libraries.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    // MARK: - The index

    /// What a library holds, in its file's order (read once, then kept; from the cache where the file has not changed)
    public func entries(in library: String) -> [Entry] {
        lock.lock()
        if let known = indexes[library] { lock.unlock(); return known }
        let lib = libraries[library]
        let cache = cacheFolder
        lock.unlock()
        guard let lib else { return [] }
        let attributes = try? FileManager.default.attributesOfItem(atPath: lib.file.path)
        let stamp = "\(lib.file.path)|\((attributes?[.size] as? NSNumber)?.intValue ?? 0)|\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let cacheFile = cache?.appendingPathComponent(library + ".json")
        var entries: [Entry]?
        if let cacheFile, let data = try? Data(contentsOf: cacheFile), let cached = try? JSONDecoder().decode(CachedIndex.self, from: data),
           cached.stamp == stamp, cached.format == CachedIndex.currentFormat {
            entries = cached.entries
        }
        if entries == nil, let data = try? Data(contentsOf: lib.file, options: .mappedIfSafe) {
            let scanned = KiCadSymbolLibrary.scan(data, library: library)
            entries = scanned
            if let cacheFile, let cache {
                try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                try? JSONEncoder().encode(CachedIndex(format: CachedIndex.currentFormat, stamp: stamp, entries: scanned)).write(to: cacheFile, options: .atomic)
            }
        }
        lock.lock()
        indexes[library] = entries ?? []
        lock.unlock()
        return entries ?? []
    }

    struct CachedIndex: Codable {
        static let currentFormat = 1
        var format: Int
        var stamp: String
        var entries: [Entry]
    }

    /// Every library's symbols (each library's file is passed over the first time: call this off the main thread)
    public func allEntries() -> [Entry] { libraryNames.flatMap { entries(in: $0) } }

    public func entry(_ id: String) -> Entry? {
        guard let (lib, name) = KiCadFootprintLibrary.split(id) else { return nil }
        return entries(in: lib).first { $0.name == name }
    }

    /// The symbols whose name, library, value, keywords or description hold each of `query`'s words (any case), best
    /// first: a name that is the query, then one that starts with it, then one that holds it, then the rest, each by
    /// library and name; at most `limit` of them. Power symbols are left out unless asked for.
    public func search(_ query: String, limit: Int = 60, includingPower: Bool = false) -> [Entry] {
        KiCadSymbolLibrary.search(allEntries(), query, limit: limit, includingPower: includingPower)
    }

    public static func search(_ entries: [Entry], _ query: String, limit: Int = 60, includingPower: Bool = false) -> [Entry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let whole = words.joined(separator: " ")
        var ranked: [(rank: Int, order: Int, entry: Entry)] = []
        for (order, entry) in entries.enumerated() where includingPower || !entry.power {
            let name = entry.name.lowercased()
            let haystack = name + " " + entry.library.lowercased() + " " + entry.value.lowercased() + " " + entry.keywords.lowercased()
                + " " + entry.summary.lowercased()
            guard words.allSatisfy({ haystack.contains($0) }) else { continue }
            let rank = name == whole ? 0 : name.hasPrefix(whole) ? 1 : words.allSatisfy({ name.contains($0) }) ? 2
                : words.allSatisfy({ (name + " " + entry.keywords.lowercased()).contains($0) }) ? 3 : 4
            ranked.append((rank, order, entry))
        }
        ranked.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.order < $1.order }
        return ranked.prefix(limit).map(\.entry)
    }

    // MARK: - Symbols

    /// The symbol as its library has it (derived symbols with their `extends`)
    public func rawSymbol(_ id: String) throws -> KiCadSymbol {
        guard let (lib, name) = KiCadFootprintLibrary.split(id) else { throw LoadError.badID(id) }
        guard let library = libraries[lib] else { throw LoadError.noLibrary(lib) }
        guard let entry = entries(in: lib).first(where: { $0.name == name }) else { throw LoadError.noSymbol(id) }
        guard let handle = try? FileHandle(forReadingFrom: library.file) else { throw LoadError.unreadable("\(library.file.path) cannot be read") }
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(entry.offset))
        guard let data = try handle.read(upToCount: entry.length), let text = String(data: data, encoding: .utf8) else {
            throw LoadError.unreadable("\(id) cannot be read from \(library.file.lastPathComponent)")
        }
        return try KiCadSymbol(try SExpr.parse(text), version: fileVersion(of: library))
    }

    /// The symbol whole, with what it inherits (LIB_SYMBOL::Flatten), as a schematic uses it
    public func symbol(_ id: String) throws -> KiCadSymbol {
        lock.lock()
        if let known = symbols[id] { lock.unlock(); return known }
        lock.unlock()
        guard let (lib, _) = KiCadFootprintLibrary.split(id) else { throw LoadError.badID(id) }
        let symbol = try rawSymbol(id)
        var parents: [KiCadSymbol] = []
        var seen: Set<String> = [symbol.name]
        var next = symbol.extends
        while let parentName = next, seen.insert(parentName).inserted {
            let parent = try rawSymbol(lib + ":" + parentName)
            parents.append(parent)
            next = parent.extends
        }
        let flat = symbol.flattened(parents: parents)
        lock.lock()
        symbols[id] = flat
        lock.unlock()
        return flat
    }

    private var versions: [String: Int] = [:]

    /// The library file's format version, from its head
    func fileVersion(of library: Library) -> Int {
        lock.lock()
        if let known = versions[library.name] { lock.unlock(); return known }
        lock.unlock()
        var version = KiCadSymbol.fileVersion
        if let handle = try? FileHandle(forReadingFrom: library.file), let head = try? handle.read(upToCount: 200),
           let text = String(data: head, encoding: .utf8), let range = text.range(of: "(version ") {
            version = Int(text[range.upperBound...].prefix { $0.isNumber }) ?? version
            try? handle.close()
        }
        lock.lock()
        versions[library.name] = version
        lock.unlock()
        return version
    }

    // MARK: - Scanning

    /// One pass over a library file's bytes: each symbol's place and the properties a search shows, without building
    /// the file's tree
    public static func scan(_ data: Data, library: String) -> [Entry] {
        var entries: [Entry] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var i = 0
            var depth = 0
            var current: Entry?

            // the string starting at the quote at `i`, with where it ends
            func string(at start: Int) -> (String, Int) {
                var out: [UInt8] = []
                var k = start + 1
                while k < count {
                    let c = bytes[k]
                    if c == UInt8(ascii: "\"") { return (String(decoding: out, as: UTF8.self), k + 1) }
                    if c == UInt8(ascii: "\\"), k + 1 < count {
                        let e = bytes[k + 1]
                        out.append(e == UInt8(ascii: "n") ? 0x0a : e == UInt8(ascii: "r") ? 0x0d : e == UInt8(ascii: "t") ? 0x09 : e)
                        k += 2
                    } else {
                        out.append(c)
                        k += 1
                    }
                }
                return (String(decoding: out, as: UTF8.self), count)
            }
            func skipSpace(_ k: Int) -> Int {
                var k = k
                while k < count, bytes[k] == 0x20 || bytes[k] == 0x09 || bytes[k] == 0x0a || bytes[k] == 0x0d { k += 1 }
                return k
            }
            func word(at start: Int) -> (Substring, Int) {
                var k = start
                while k < count, bytes[k] != 0x20, bytes[k] != 0x09, bytes[k] != 0x0a, bytes[k] != 0x0d, bytes[k] != UInt8(ascii: "("),
                      bytes[k] != UInt8(ascii: ")") { k += 1 }
                return (Substring(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<k]), as: UTF8.self)), k)
            }

            while i < count {
                let c = bytes[i]
                if c == UInt8(ascii: "\"") {
                    i = string(at: i).1
                } else if c == UInt8(ascii: "(") {
                    depth += 1
                    let listStart = i
                    let (head, afterHead) = word(at: i + 1)
                    i = afterHead
                    if depth == 2 && head == "symbol" {
                        let k = skipSpace(i)
                        if k < count, bytes[k] == UInt8(ascii: "\"") {
                            let (name, end) = string(at: k)
                            var entry = Entry(library: library, name: name.replacingOccurrences(of: "{slash}", with: "/"))
                            entry.offset = listStart
                            current = entry
                            i = end
                        }
                    } else if depth == 3, current != nil {
                        if head == "extends" {
                            let k = skipSpace(i)
                            if k < count, bytes[k] == UInt8(ascii: "\"") {
                                let (name, end) = string(at: k)
                                current?.extends = name.replacingOccurrences(of: "{slash}", with: "/")
                                i = end
                            }
                        } else if head == "power" {
                            current?.power = true
                        } else if head == "property" {
                            var k = skipSpace(i)
                            if k < count, bytes[k] != UInt8(ascii: "\"") { k = skipSpace(word(at: k).1) }  // private
                            if k < count, bytes[k] == UInt8(ascii: "\"") {
                                let (name, afterName) = string(at: k)
                                let v = skipSpace(afterName)
                                if v < count, bytes[v] == UInt8(ascii: "\"") {
                                    let (value, end) = string(at: v)
                                    switch name {
                                    case "Reference": current?.reference = value
                                    case "Value": current?.value = value
                                    case "Footprint": current?.footprint = value
                                    case "Datasheet": current?.datasheet = value
                                    case "Description", "ki_description": current?.summary = value
                                    case "ki_keywords": current?.keywords = value
                                    case "ki_fp_filters": current?.footprintFilters = value
                                    default: break
                                    }
                                    i = end
                                }
                            }
                        }
                    }
                } else if c == UInt8(ascii: ")") {
                    depth -= 1
                    i += 1
                    if depth == 1, var entry = current {
                        entry.length = i - entry.offset
                        entries.append(entry)
                        current = nil
                    }
                } else {
                    i += 1
                }
            }
        }
        // a derived symbol shows what it inherits where it gives nothing of its own
        var byName: [String: Int] = [:]
        for (k, entry) in entries.enumerated() { byName[entry.name] = k }
        for k in entries.indices where entries[k].extends != nil {
            var seen: Set<String> = [entries[k].name]
            var parent = entries[k].extends.flatMap { byName[$0] }
            while let p = parent, seen.insert(entries[p].name).inserted {
                let from = entries[p]
                if entries[k].reference.isEmpty { entries[k].reference = from.reference }
                if entries[k].footprint.isEmpty { entries[k].footprint = from.footprint }
                if entries[k].datasheet.isEmpty { entries[k].datasheet = from.datasheet }
                if entries[k].summary.isEmpty { entries[k].summary = from.summary }
                if entries[k].keywords.isEmpty { entries[k].keywords = from.keywords }
                if entries[k].footprintFilters.isEmpty { entries[k].footprintFilters = from.footprintFilters }
                if from.power { entries[k].power = true }
                parent = from.extends.flatMap { byName[$0] }
            }
        }
        return entries
    }

    // MARK: - Writing

    /// `symbol` put into the library file at `file` (made if it is not there; a symbol of its name replaced), the
    /// file written as KiCad writes a library
    public static func save(_ symbol: KiCadSymbol, to file: URL) throws {
        var symbols: [KiCadSymbol] = []
        if let text = try? String(contentsOf: file, encoding: .utf8) { symbols = try KiCadSymbol.readLibrary(text).symbols }
        if let k = symbols.firstIndex(where: { $0.name == symbol.name }) { symbols[k] = symbol } else { symbols.append(symbol) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try KiCadSymbol.libraryText(symbols).write(to: file, atomically: true, encoding: .utf8)
    }
}
