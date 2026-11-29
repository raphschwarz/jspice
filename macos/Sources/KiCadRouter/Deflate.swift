import Foundation
#if canImport(zlib)
import zlib
#endif

/// A zlib stream (RFC 1950) of bytes, as a PDF file's /FlateDecode streams are: by the system's zlib at its best
/// compression where Swift can reach it, else by a deflate of the port's own (RFC 1951: LZ77 matches in a 32 KB window,
/// fixed Huffman codes), which any inflater reads but whose bytes are not zlib's.
public enum Deflate {
    public static func zlib(_ input: [UInt8]) -> [UInt8] {
        #if canImport(zlib)
        var length = compressBound(uLong(input.count))
        var out = [UInt8](repeating: 0, count: Int(length))
        let status = out.withUnsafeMutableBufferPointer { o in
            input.withUnsafeBufferPointer { i in compress2(o.baseAddress, &length, i.baseAddress, uLong(input.count), 9) }
        }
        if status == Z_OK { return Array(out.prefix(Int(length))) }
        #endif
        return ownZlib(input)
    }

    /// The port's own zlib stream: its header, one block of fixed Huffman codes, and the Adler-32 of the input
    public static func ownZlib(_ input: [UInt8]) -> [UInt8] {
        var bits = BitWriter()
        bits.out = [0x78, 0x01]
        bits.write(1, 1)    // (the last block)
        bits.write(1, 2)    // (fixed Huffman codes)
        let window = 32768, minMatch = 3, maxMatch = 258, maxChain = 64
        var head = [Int](repeating: -1, count: 1 << 15)
        var prev = [Int](repeating: -1, count: window)
        func hash(_ i: Int) -> Int {
            ((Int(input[i]) << 10) ^ (Int(input[i + 1]) << 5) ^ Int(input[i + 2])) & 0x7FFF
        }
        func insert(_ i: Int) {
            guard i + 2 < input.count else { return }
            let h = hash(i)
            prev[i & (window - 1)] = head[h]
            head[h] = i
        }
        var i = 0
        while i < input.count {
            var bestLength = 0, bestDistance = 0
            if i + minMatch <= input.count {
                var candidate = head[hash(i)]
                var chain = 0
                let limit = min(maxMatch, input.count - i)
                while candidate >= 0 && i - candidate <= window && chain < maxChain {
                    var n = 0
                    while n < limit && input[candidate + n] == input[i + n] { n += 1 }
                    if n > bestLength {
                        bestLength = n
                        bestDistance = i - candidate
                        if n == limit { break }
                    }
                    let next = prev[candidate & (window - 1)]
                    if next >= candidate { break }
                    candidate = next
                    chain += 1
                }
            }
            if bestLength >= minMatch {
                bits.length(bestLength)
                bits.distance(bestDistance)
                for k in 0..<bestLength { insert(i + k) }
                i += bestLength
            } else {
                bits.literal(Int(input[i]))
                insert(i)
                i += 1
            }
        }
        bits.literal(256)
        bits.flush()
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in input {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        bits.out += [UInt8(adler >> 24), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)]
        return bits.out
    }

    struct BitWriter {
        var out: [UInt8] = []
        var buffer: UInt32 = 0
        var count = 0

        /// Bits least significant first, as deflate packs its numbers
        mutating func write(_ value: Int, _ n: Int) {
            buffer |= UInt32(value) << UInt32(count)
            count += n
            while count >= 8 {
                out.append(UInt8(buffer & 0xFF))
                buffer >>= 8
                count -= 8
            }
        }

        /// A Huffman code, its most significant bit first
        mutating func code(_ value: Int, _ n: Int) {
            var reversed = 0
            for k in 0..<n where value & (1 << k) != 0 { reversed |= 1 << (n - 1 - k) }
            write(reversed, n)
        }

        mutating func flush() {
            if count > 0 { out.append(UInt8(buffer & 0xFF)) }
            buffer = 0
            count = 0
        }

        /// A literal or length symbol's fixed code
        mutating func literal(_ symbol: Int) {
            switch symbol {
            case 0...143: code(0x30 + symbol, 8)
            case 144...255: code(0x190 + symbol - 144, 9)
            case 256...279: code(symbol - 256, 7)
            default: code(0xC0 + symbol - 280, 8)
            }
        }

        static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163,
                                 195, 227, 258]
        static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
                                   2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
        static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

        mutating func length(_ n: Int) {
            var k = Self.lengthBase.count - 1
            while Self.lengthBase[k] > n { k -= 1 }
            literal(257 + k)
            if Self.lengthExtra[k] > 0 { write(n - Self.lengthBase[k], Self.lengthExtra[k]) }
        }

        mutating func distance(_ d: Int) {
            var k = Self.distanceBase.count - 1
            while Self.distanceBase[k] > d { k -= 1 }
            code(k, 5)
            if Self.distanceExtra[k] > 0 { write(d - Self.distanceBase[k], Self.distanceExtra[k]) }
        }
    }
}
