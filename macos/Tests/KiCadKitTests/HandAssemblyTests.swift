import XCTest
@testable import KiCadKit

/// A board's footprints in the lines of a hand assembly: one value and footprint a line, in the order parts are
/// soldered, the values of a kind from the least
final class HandAssemblyTests: XCTestCase {
    func testValuesReadAsNumbers() {
        func near(_ text: String, _ value: Double, line: UInt = #line) {
            guard let n = HandAssembly.number(text) else { return XCTFail("\(text) not read", line: line) }
            XCTAssertEqual(n, value, accuracy: abs(value) * 1e-12, text, line: line)
        }
        near("100k", 100e3)
        near("4.7uF", 4.7e-6)
        near("2k2", 2.2e3)
        near("4K7", 4.7e3)
        near("1R5", 1.5)
        near("470R", 470)
        near("10n", 10e-9)
        near("0.1µF", 0.1e-6)
        near("10uF/25V", 10e-6)
        near("1M", 1e6)
        near("1m", 1e-3)
        near("220", 220)
        XCTAssertEqual(HandAssembly.number("10 kohm"), nil)
        near("10kohm", 10e3)
        XCTAssertNil(HandAssembly.number("NE555"))
        XCTAssertNil(HandAssembly.number("1N4148"))
        XCTAssertNil(HandAssembly.number("BC547"))
        XCTAssertNil(HandAssembly.number(""))
    }

    static func footprint(_ reference: String, _ value: String, _ libID: String, back: Bool = false, dnp: Bool = false) -> KiCadBoardPicture.Footprint {
        KiCadBoardPicture.Footprint(uuid: "id-" + reference, reference: reference, value: value, libID: libID, position: .zero,
                                    box: KiCadBox(minX: 0, minY: 0, maxX: 1, maxY: 1), isOnBack: back, isDNP: dnp, label: nil)
    }

    func testLinesInTheOrderOfPlacing() {
        let r = "Resistor_SMD:R_0603_1608Metric", c = "Capacitor_SMD:C_0603_1608Metric"
        let footprints = [
            Self.footprint("J1", "Conn_01x02", "Connector:Header"),
            Self.footprint("U1", "NE555", "Package_DIP:DIP-8_W7.62mm"),
            Self.footprint("R10", "100k", r),
            Self.footprint("R2", "4k7", r),
            Self.footprint("R3", "100k", r, back: true),
            Self.footprint("C1", "100n", c),
            Self.footprint("C2", "10u", c),
            Self.footprint("D1", "1N4148", "Diode_SMD:D_SOD-123"),
            Self.footprint("R1", "100k", r),
            Self.footprint("R4", "100k", "Resistor_THT:R_Axial"),
            Self.footprint("R5", "1M", r, dnp: true),
            Self.footprint("H1", "MountingHole", "MountingHole:M3"),
            Self.footprint("Q1", "BC547", "Package_TO_SOT_THT:TO-92"),
        ]
        let lines = HandAssembly.lines(footprints)
        XCTAssertEqual(lines.map(\.value), ["4k7", "100k", "100k", "100n", "10u", "1N4148", "BC547", "NE555", "Conn_01x02"])
        let hundred = lines[1]
        XCTAssertEqual(hundred.libID, r)
        XCTAssertEqual(hundred.references, ["R1", "R3", "R10"])
        XCTAssertEqual(hundred.footprints, ["id-R1", "id-R3", "id-R10"])
        XCTAssertEqual(hundred.underneath, 1)
        XCTAssertEqual(hundred.package, "R_0603_1608Metric")
        XCTAssertEqual(lines[2].references, ["R4"])
        // (a part not fitted, and the mounting hole, are not placed)
        XCTAssertFalse(lines.contains { $0.references.contains("R5") || $0.references.contains("H1") })
    }
}
