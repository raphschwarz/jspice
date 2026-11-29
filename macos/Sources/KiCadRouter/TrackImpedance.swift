// A track's width for an impedance, as KiCad 10.0.8 works it out from a board's stackup, and its PCB Calculator's
// transmission lines as its dialog runs them. Ported from pcbnew/dialogs/panel_setup_tuning_profile_info.cpp and .h
// (PANEL_SETUP_TUNING_PROFILE_INFO, Board Setup's Tuning Profiles page: getStackupLayerId, getDielectricLayers,
// calculateAverageDielectricConstants, getMicrostripBoardParameters, getStriplineBoardParameters,
// calculateSingleMicrostrip, calculateSingleStripline, calculateDifferentialMicrostrip, calculateDifferentialStripline,
// calculateSkinDepth, the layers OnAddTrackRow gives a new row), common/eda_units.cpp (FromUserUnit), and
// pcb_calculator/transline/transline.cpp (TRANSLINE::getProperties, checkProperties, analyze, synthesize) with
// microstrip.cpp (MICROSTRIP_UI), c_microstrip.cpp (C_MICROSTRIP), stripline.cpp (STRIPLINE_UI), c_stripline.cpp
// (C_STRIPLINE) and coplanar.cpp (COPLANAR's showAnalyze, showSynthesize and show_results).
// Copyright (C) 2001 Gopal Narayanan, (C) 2002 Claudio Girardi, (C) 2005, 2006 Stefan Jahn, (C) 2008 Michael Margraf;
// Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// A track's width (and a differential pair's gap) for a target impedance on a layer of a board, from the board's
/// own stackup, as KiCad's Board Setup works them out for a tuning profile: a microstrip on an outer layer, a
/// stripline on an inner one, coupled lines for a differential pair
public enum TrackImpedance {
    /// What is worked out (CalculationType): the width, a differential pair's gap, or the delay alone
    public enum Calculation: Sendable {
        case width, gap, delay
    }

    /// What of the board the calculation takes (CALCULATION_BOARD_PARAMETERS), in metres
    public struct BoardParameters: Sendable, Equatable {
        public var dielectricConstant = 0.0
        public var topDielectricLayerThickness = 0.0
        public var bottomDielectricLayerThickness = 0.0
        public var signalLayerThickness = 0.0
        public var lossTangent = 0.0

        public init() {}
    }

    /// A calculation's result (CALCULATION_RESULT): the width and gap in nm, the delay in KiCad's units of it
    /// (attoseconds per mm)
    public struct Result: Sendable, Equatable {
        public var width = 0
        public var gap = 0
        public var delay = 0
        /// The board's parameters it was worked out from
        public var board = BoardParameters()

        public init() {}

        /// The delay, ps/cm
        public var delayPsPerCm: Double { Double(delay) / 1e6 * 10 }
    }

    /// Why a calculation could not be made, in KiCad's words
    public struct Failure: Error, Sendable, Equatable, CustomStringConvertible {
        public var message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    /// Copper's resistivity, as the page takes it
    public static let rho = 1.72e-8

    /// calculateSkinDepth
    static func skinDepth(_ freq: Double, _ murc: Double, _ sigma: Double) -> Double {
        1.0 / (Double.pi * freq * murc * TranslineConstants.mu0 * sigma).squareRoot()
    }

    /// Whether tracks on a copper layer are microstrips (an outer layer) rather than striplines
    public static func isMicrostrip(_ layer: String) -> Bool { layer == "F.Cu" || layer == "B.Cu" }

    /// The reference layers a layer has to start with, as the page gives a new row: the copper layers next to it
    /// (above, nil for the front layer; below, nil for the back one)
    public static func defaultReferences(for layer: String, copperLayers: [String]) -> (top: String?, bottom: String?) {
        guard let i = copperLayers.firstIndex(of: layer) else { return (nil, nil) }
        return (i > 0 ? copperLayers[i - 1] : nil, i + 1 < copperLayers.count ? copperLayers[i + 1] : nil)
    }

    /// getStackupLayerId: where a board layer is in the stackup's list
    static func stackupIndex(_ stackup: BoardStackup, _ layer: String) -> Int? {
        stackup.items.firstIndex { $0.layer == layer }
    }

    /// getDielectricLayers: the dielectrics between two layers of the stackup
    static func dielectricLayers(_ stackup: BoardStackup, _ a: Int, _ b: Int) -> [Int] {
        guard min(a, b) + 1 < max(a, b) else { return [] }
        return ((min(a, b) + 1)..<max(a, b)).filter { stackup.items[$0].kind == .dielectric }
    }

    /// calculateAverageDielectricConstants: the dielectrics' height in metres, and their permittivity and loss
    /// tangent averaged by thickness
    static func averageDielectric(_ stackup: BoardStackup, _ ids: [Int]) -> (height: Double, er: Double, lossTangent: Double) {
        var totalHeight = 0.0
        var er = 0.0
        var lossTangent = 0.0
        for i in ids {
            for sub in stackup.items[i].sublayers {
                let mm = Double(sub.thickness) / 1e6
                totalHeight += mm
                er += sub.epsilonR * mm
                lossTangent += sub.lossTangent * mm
            }
        }
        er = er / totalHeight
        lossTangent = lossTangent / totalHeight
        totalHeight /= 1000.0
        return (totalHeight, er, lossTangent)
    }

    /// The order of the copper layers front to back, for telling which is above which (IsCopperLayerLowerThan)
    static func copperOrder(_ layer: String) -> Int {
        if layer == "F.Cu" { return 0 }
        if layer == "B.Cu" { return Int.max }
        return Int(layer.dropFirst(2).dropLast(3)) ?? Int.max - 1
    }

    /// getMicrostripBoardParameters: of a microstrip on the outer layer `signal` over the plane `reference`
    public static func microstripParameters(_ stackup: BoardStackup, signal: String, reference: String?) throws -> BoardParameters {
        guard signal == "F.Cu" || signal == "B.Cu" else {
            throw Failure("Internal error: Microstrip can only be on an outer copper layer")
        }
        guard let signalID = stackupIndex(stackup, signal) else { throw Failure("Signal layer not found in stackup") }
        let signalThickness = Double(stackup.items[signalID].sublayers.first?.thickness ?? 0) / 1e6 / 1000.0
        if signalThickness <= 0 { throw Failure("Signal layer thickness must be greater than 0") }
        guard let reference, reference.hasSuffix(".Cu"), let referenceID = stackupIndex(stackup, reference) else {
            throw Failure("Reference layer not found in stackup")
        }
        if signalID == referenceID { throw Failure("Reference layer must be different to signal layer") }
        let info = averageDielectric(stackup, dielectricLayers(stackup, signalID, referenceID))
        // (a height of nothing, or of no number: KiCad's test lets the second through, and its widths then fail)
        if info.height <= 0.0 { throw Failure("Dielectric height must be greater than 0") }
        var p = BoardParameters()
        p.dielectricConstant = info.er
        p.topDielectricLayerThickness = info.height
        p.bottomDielectricLayerThickness = 0.0
        p.signalLayerThickness = signalThickness
        p.lossTangent = info.lossTangent
        return p
    }

    /// getStriplineBoardParameters: of a stripline on `signal` between the planes `top` and `bottom`
    public static func striplineParameters(_ stackup: BoardStackup, signal: String, top: String?, bottom: String?) throws -> BoardParameters {
        guard let signalID = stackupIndex(stackup, signal) else { throw Failure("Signal layer not found in stackup") }
        let signalThickness = Double(stackup.items[signalID].sublayers.first?.thickness ?? 0) / 1e6 / 1000.0
        if signalThickness <= 0 { throw Failure("Signal layer thickness must be greater than 0") }
        guard let top, top.hasSuffix(".Cu"), let topID = stackupIndex(stackup, top) else {
            throw Failure("Top reference layer not found in stackup")
        }
        if !(copperOrder(signal) > copperOrder(top)) {
            throw Failure("Top reference layer must be above signal layer in board stackup")
        }
        guard let bottom, bottom.hasSuffix(".Cu"), let bottomID = stackupIndex(stackup, bottom) else {
            throw Failure("Bottom reference layer not found in stackup")
        }
        if !(copperOrder(bottom) > copperOrder(signal)) {
            throw Failure("Bottom reference layer must be below signal layer in board stackup")
        }
        let topIDs = dielectricLayers(stackup, signalID, topID)
        let bottomIDs = dielectricLayers(stackup, signalID, bottomID)
        let topInfo = averageDielectric(stackup, topIDs)
        let bottomInfo = averageDielectric(stackup, bottomIDs)
        let allInfo = averageDielectric(stackup, topIDs + bottomIDs)
        if topInfo.height <= 0.0 && bottomInfo.height <= 0.0 { throw Failure("Dielectric heights must be greater than 0") }
        var p = BoardParameters()
        p.dielectricConstant = allInfo.er
        p.topDielectricLayerThickness = topInfo.height
        p.bottomDielectricLayerThickness = bottomInfo.height
        p.signalLayerThickness = signalThickness
        p.lossTangent = allInfo.lossTangent
        return p
    }

    /// A length in metres as the page takes it from a calculation (FromUserUnit of its millimetres, cut to a whole
    /// nanometre); 0 for what is no number
    static func iu(_ metres: Double) -> Int {
        let v = metres * 1000.0 * 1e6
        guard v.isFinite, abs(v) < 2e9 else { return 0 }
        return Int(v)
    }

    /// A delay in ps/cm as the page takes it (FromUserUnit: attoseconds per mm, cut to a whole one)
    static func delayIU(_ psPerCm: Double) -> Int {
        let v = psPerCm / 10 * 1e6
        guard v.isFinite, abs(v) < 2e9 else { return 0 }
        return Int(v)
    }

    /// The single track's line as the page sets it up and runs it (calculateSingleMicrostrip or
    /// calculateSingleStripline): its results, a synthesis' for the width, an analysis' for the delay
    static func singleResults(microstrip: Bool, board: BoardParameters, targetZ: Double, calculation: Calculation,
                              width: Int) -> [TranslineParameter: TranslineResult] {
        if microstrip {
            let calc = Microstrip()
            if calculation == .width {
                calc[.physWidth] = 0.001
            } else if calculation == .delay {
                calc[.physWidth] = Double(width) / 1e6 / 1000.0
            }
            calc[.sigma] = 1.0 / rho
            calc[.epsilonEff] = 1.0
            calc[.skinDepth] = skinDepth(1.0, 1.0, 1.0 / rho)
            calc[.epsilonR] = board.dielectricConstant
            calc[.hT] = 1e+20
            calc[.h] = board.topDielectricLayerThickness
            calc[.t] = board.signalLayerThickness
            calc[.z0] = targetZ
            calc[.frequency] = 1000000000.0
            calc[.rough] = 0
            calc[.tanD] = board.lossTangent
            calc[.physLen] = 10
            calc[.muR] = 1
            calc[.muRC] = 1
            calc[.angL] = 1
            if calculation == .width {
                calc.synthesize(.standard)
                return calc.synthesisResults()
            }
            calc.analyse()
            return calc.analysisResults()
        }
        let calc = Stripline()
        if calculation == .width {
            calc[.physWidth] = 0.001
        } else if calculation == .delay {
            calc[.physWidth] = Double(width) / 1e6 / 1000.0
        }
        calc[.skinDepth] = skinDepth(1.0, 1.0, 1.0 / rho)
        calc[.epsilonR] = board.dielectricConstant
        calc[.t] = board.signalLayerThickness
        calc[.striplineA] = board.topDielectricLayerThickness
        calc[.h] = board.topDielectricLayerThickness + board.signalLayerThickness + board.bottomDielectricLayerThickness
        calc[.z0] = targetZ
        calc[.physLen] = 1.0
        calc[.frequency] = 1000000000.0
        calc[.tanD] = board.lossTangent
        calc[.angL] = 1.0
        calc[.sigma] = 1.0 / rho
        calc[.muRC] = 1
        if calculation == .width {
            calc.synthesize(.standard)
            return calc.synthesisResults()
        }
        calc.analyse()
        return calc.analysisResults()
    }

    /// The single track's calculation on the board's parameters `board` (calculateSingleMicrostrip or
    /// calculateSingleStripline): the width for the impedance `targetZ`, or the delay at the width `width` (nm)
    public static func single(microstrip: Bool, board: BoardParameters, targetZ: Double, calculation: Calculation = .width,
                              width: Int = 0) throws -> Result {
        if targetZ <= 0 { throw Failure("Target impedance must be greater than 0") }
        let results = singleResults(microstrip: microstrip, board: board, targetZ: targetZ, calculation: calculation, width: width)
        if results[.physWidth]?.status != .ok { throw Failure("Width calculation failed") }
        if results[.unitPropDelay]?.status != .ok { throw Failure("Delay calculation failed") }
        var out = Result()
        out.board = board
        out.width = iu(results[.physWidth]?.value ?? 0)
        out.delay = delayIU(results[.unitPropDelay]?.value ?? 0)
        // (calculateTrackParametersForCell's checks of what came out)
        if !(out.width > 0) { throw Failure("Could not compute track width") }
        if !(out.delay > 0) { throw Failure("Could not compute track propagation delay") }
        return out
    }

    /// The differential pair's lines as the page sets them up and runs them (calculateDifferentialMicrostrip or
    /// calculateDifferentialStripline) at a width and a gap in metres (0 for the one asked for): their results
    static func differentialResults(microstrip: Bool, board: BoardParameters, targetZ: Double, calculation: Calculation,
                                    width w: Double, gap g: Double) -> [TranslineParameter: TranslineResult] {
        let calc: TranslineCalculation
        if microstrip {
            calc = CoupledMicrostrip()
            calc[.z0E] = targetZ / 2.0
            calc[.z0O] = targetZ / 2.0
            calc[.zDiff] = targetZ
            calc[.physWidth] = w
            calc[.physS] = g
            calc[.epsilonR] = board.dielectricConstant
            calc[.physLen] = 10
            calc[.h] = board.topDielectricLayerThickness
            calc[.t] = board.signalLayerThickness
            calc[.hT] = 1e+20
            calc[.frequency] = 1000000000.0
            calc[.muRC] = 1
            calc[.skinDepth] = skinDepth(1.0, 1.0, 1.0 / rho)
            calc[.sigma] = 1.0 / rho
            calc[.rough] = 0
            calc[.tanD] = board.lossTangent
            calc[.angL] = 1
        } else {
            calc = CoupledStripline()
            calc[.z0E] = targetZ / 2.0
            calc[.z0O] = targetZ / 2.0
            calc[.zDiff] = targetZ
            calc[.physWidth] = w
            calc[.physS] = g
            calc[.t] = board.signalLayerThickness
            calc[.h] = board.topDielectricLayerThickness + board.signalLayerThickness + board.bottomDielectricLayerThickness
            calc[.epsilonR] = board.dielectricConstant
            calc[.skinDepth] = skinDepth(1.0, 1.0, 1.0 / rho)
            calc[.physLen] = 1.0
            calc[.frequency] = 1000000000.0
            calc[.angL] = 1.0
            calc[.sigma] = 1.0 / rho
            calc[.muRC] = 1
        }
        switch calculation {
        case .width:
            calc.synthesize(.fixSpacing)
            return calc.synthesisResults()
        case .gap:
            calc.synthesize(.fixWidth)
            return calc.synthesisResults()
        case .delay:
            calc.analyse()
            return calc.analysisResults()
        }
    }

    /// The differential pair's calculation on the board's parameters `board` (calculateDifferentialMicrostrip or
    /// calculateDifferentialStripline): the width at the gap `gap` for the differential impedance `targetZ`, the gap
    /// at the width `width`, or the delay at both (nm)
    public static func differential(microstrip: Bool, board: BoardParameters, targetZ: Double, calculation: Calculation,
                                    width: Int?, gap: Int?) throws -> Result {
        if targetZ <= 0 { throw Failure("Target impedance must be greater than 0") }
        var w = 0.0, g = 0.0
        switch calculation {
        case .width:
            guard let gap, gap > 0 else { throw Failure("Diff pair gap must be greater than 0 to calculate width") }
            g = Double(gap) / 1e6 / 1000.0
        case .gap:
            guard let width, width > 0 else { throw Failure("Width must be greater than 0 to calculate diff pair gap") }
            w = Double(width) / 1e6 / 1000.0
        case .delay:
            guard let width, let gap, width > 0, gap > 0 else {
                throw Failure("Width and diff pair gap must be greater than 0 to calculate delay")
            }
            w = Double(width) / 1e6 / 1000.0
            g = Double(gap) / 1e6 / 1000.0
        }
        let results = differentialResults(microstrip: microstrip, board: board, targetZ: targetZ, calculation: calculation,
                                          width: w, gap: g)
        if results[.physWidth]?.status != .ok { throw Failure("Width calculation failed") }
        if results[.physS]?.status != .ok { throw Failure("Diff pair gap calculation failed") }
        if results[.unitPropDelayOdd]?.status != .ok { throw Failure("Delay calculation failed") }
        var out = Result()
        out.board = board
        out.width = iu(results[.physWidth]?.value ?? 0)
        out.gap = iu(results[.physS]?.value ?? 0)
        out.delay = delayIU(results[.unitPropDelayOdd]?.value ?? 0)
        if !(out.width > 0) { throw Failure("Could not compute track width") }
        if !(out.gap > 0) { throw Failure("Could not compute differential pair gap") }
        if !(out.delay > 0) { throw Failure("Could not compute track propagation delay") }
        return out
    }

    /// The board's parameters for tracks on `layer` of a stackup, by its reference layers (nil for the copper layers
    /// next to it, as the page starts a row with): a microstrip's on an outer layer (over `bottom` for the front
    /// layer, under `top` for the back one), a stripline's on an inner one
    public static func boardParameters(_ stackup: BoardStackup, layer: String, top: String? = nil, bottom: String? = nil) throws -> BoardParameters {
        let copper = stackup.items.filter { $0.kind == .copper }.compactMap(\.layer)
        let standard = defaultReferences(for: layer, copperLayers: copper)
        if isMicrostrip(layer) {
            let reference = layer == "F.Cu" ? (bottom ?? standard.bottom) : (top ?? standard.top)
            return try microstripParameters(stackup, signal: layer, reference: reference)
        }
        return try striplineParameters(stackup, signal: layer, top: top ?? standard.top, bottom: bottom ?? standard.bottom)
    }

    /// The width of a single track on `layer` of `stackup` for the impedance `targetZ` (calculateSingleMicrostrip or
    /// calculateSingleStripline)
    public static func width(stackup: BoardStackup, layer: String, top: String? = nil, bottom: String? = nil,
                             targetZ: Double) throws -> Result {
        if targetZ <= 0 { throw Failure("Target impedance must be greater than 0") }
        let board = try boardParameters(stackup, layer: layer, top: top, bottom: bottom)
        return try single(microstrip: isMicrostrip(layer), board: board, targetZ: targetZ)
    }

    /// A differential pair's width at the gap `gap`, or its gap at the width `width` (nm), on `layer` of `stackup`
    /// for the differential impedance `targetZ` (calculateDifferentialMicrostrip or calculateDifferentialStripline)
    public static func differentialPair(stackup: BoardStackup, layer: String, top: String? = nil, bottom: String? = nil,
                                        targetZ: Double, calculation: Calculation, width: Int? = nil, gap: Int? = nil) throws -> Result {
        if targetZ <= 0 { throw Failure("Target impedance must be greater than 0") }
        let board = try boardParameters(stackup, layer: layer, top: top, bottom: bottom)
        return try differential(microstrip: isMicrostrip(layer), board: board, targetZ: targetZ, calculation: calculation,
                                width: width, gap: gap)
    }
}

// MARK: - The PCB Calculator's transmission lines

/// A transmission line of KiCad's PCB Calculator, as its Transmission Lines page runs it: the values of its fields
/// (`properties`, in SI units) analysed or synthesised, what it writes back to its fields, its result lines and the
/// fields it marks
public struct PCBCalculatorLine: Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case microstrip, coupledMicrostrip, stripline, coupledStripline, coplanar, groundedCoplanar

        public var title: String {
            switch self {
            case .microstrip: return "Microstrip Line"
            case .coupledMicrostrip: return "Coupled Microstrip Line"
            case .stripline: return "Stripline"
            case .coupledStripline: return "Coupled Stripline"
            case .coplanar: return "Coplanar Wave Guide"
            case .groundedCoplanar: return "Coplanar Wave Guide w/ Ground Plane"
            }
        }

        /// The fields the page has for it (transline_ident.cpp's parameters of the line)
        public var parameters: [TranslineParameter] {
            switch self {
            case .microstrip:
                return [.epsilonR, .tanD, .rho, .h, .hT, .t, .rough, .muR, .muRC, .frequency, .physWidth, .physLen, .z0, .angL]
            case .coupledMicrostrip:
                return [.epsilonR, .tanD, .rho, .h, .hT, .t, .rough, .muRC, .frequency, .physWidth, .physS, .physLen,
                        .z0E, .z0O, .angL]
            case .stripline:
                return [.epsilonR, .tanD, .rho, .h, .striplineA, .t, .muRC, .frequency, .physWidth, .physLen, .z0, .angL]
            case .coupledStripline:
                return [.epsilonR, .tanD, .rho, .h, .t, .muRC, .frequency, .physWidth, .physS, .physLen, .z0E, .z0O, .angL]
            case .coplanar, .groundedCoplanar:
                return [.epsilonR, .tanD, .rho, .h, .t, .muRC, .frequency, .physWidth, .physS, .physLen, .z0, .angL]
            }
        }
    }

    public var kind: Kind
    /// The fields' values
    public var properties: [TranslineParameter: Double] = [:]
    /// The result lines after a calculation (the skin depth in µm, as the page shows it)
    public private(set) var results: [Double] = []
    /// The fields marked after a calculation, with a warning or an error (those of every line's fields, as KiCad
    /// checks them all: a line's own are those of its `kind.parameters`)
    public private(set) var status: [TranslineParameter: TranslineStatus] = [:]

    public init(_ kind: Kind) { self.kind = kind }

    /// The dialog's fields (PRMS_ID up to DUMMY_PRM)
    static let dialog: [TranslineParameter] = [.epsilonR, .tanD, .rho, .h, .twistedPairTwist, .hT, .striplineA, .t, .rough, .muR,
                                               .twistedPairEpsilonREnv, .muRC, .frequency, .z0, .z0E, .z0O, .angL, .physWidth,
                                               .physDiamIn, .physS, .physDiamOut, .physLen]

    /// TRANSLINE::getProperties and checkProperties: the fields' values with the conductivity, an effective
    /// permittivity of 1 and the skin depth; the fields marked as they are checked
    private mutating func take() -> [TranslineParameter: Double] {
        var m: [TranslineParameter: Double] = [:]
        for p in Self.dialog { m[p] = properties[p] ?? 0 }
        status = [:]
        m[.sigma] = 1.0 / (m[.rho] ?? 0)
        m[.epsilonEff] = 1.0
        m[.skinDepth] = 1.0 / (Double.pi * (m[.frequency] ?? 0) * (m[.muRC] ?? 0) * TranslineConstants.mu0 * (m[.sigma] ?? 0)).squareRoot()

        func check(_ p: TranslineParameter, positive: Bool) {
            let v = m[p] ?? 0
            if !v.isFinite || (positive ? v <= 0 : v < 0) { mark(p, .warning) }
        }
        check(.epsilonR, positive: true)
        check(.tanD, positive: false)
        check(.rho, positive: false)
        check(.h, positive: false)
        check(.twistedPairTwist, positive: false)
        check(.striplineA, positive: true)
        check(.hT, positive: true)
        check(.muR, positive: false)
        check(.twistedPairEpsilonREnv, positive: true)
        check(.muRC, positive: false)
        check(.frequency, positive: true)
        return m
    }

    /// A field marked (setErrorLevel)
    private mutating func mark(_ p: TranslineParameter, _ s: TranslineStatus) {
        status[p] = s == .ok ? nil : s
    }

    private func calculation(_ m: [TranslineParameter: Double]) -> TranslineCalculation {
        let calc: TranslineCalculation
        let given: [TranslineParameter]
        switch kind {
        case .microstrip:
            calc = Microstrip()
            given = [.sigma, .epsilonEff, .skinDepth, .epsilonR, .hT, .h, .physWidth, .t, .z0, .frequency, .rough, .tanD,
                     .physLen, .muR, .muRC, .angL]
        case .coupledMicrostrip:
            calc = CoupledMicrostrip()
            given = [.z0E, .z0O, .epsilonR, .physWidth, .physLen, .physS, .h, .t, .hT, .frequency, .muRC, .skinDepth, .sigma,
                     .rough, .tanD, .angL]
        case .stripline:
            calc = Stripline()
            given = [.skinDepth, .epsilonR, .t, .striplineA, .h, .z0, .physLen, .frequency, .tanD, .physWidth, .angL, .sigma,
                     .muRC]
        case .coupledStripline:
            calc = CoupledStripline()
            given = [.z0E, .z0O, .epsilonR, .physWidth, .physLen, .physS, .h, .t, .frequency, .muRC, .skinDepth, .sigma, .angL]
        case .coplanar, .groundedCoplanar:
            calc = Coplanar(backMetal: kind == .groundedCoplanar)
            given = Self.dialog + [.sigma, .epsilonEff, .skinDepth]
        }
        for p in given { calc[p] = m[p] ?? 0 }
        return calc
    }

    /// The fields' values analysed (TRANSLINE::analyze): the impedance and the electrical length written to their
    /// fields, the result lines set
    public mutating func analyze() {
        let m = take()
        let calc = calculation(m)
        calc.analyse()
        show(calc, synthesis: false, gap: false)
    }

    /// The fields' values synthesised (TRANSLINE::synthesize): the width (and a coupled pair's gap) for the
    /// impedances written to their fields, with the length for the electrical length; a coplanar line's width, or
    /// with `gap` its gap, whichever the page has selected
    public mutating func synthesize(gap: Bool = false) {
        let m = take()
        let calc = calculation(m)
        if let coplanar = calc as? Coplanar {
            coplanar.synthesize(gap ? .fixWidth : .fixSpacing)
        } else {
            calc.synthesize(.standard)
        }
        show(calc, synthesis: true, gap: gap)
    }

    /// showAnalyze or showSynthesize, and show_results
    private mutating func show(_ calc: TranslineCalculation, synthesis: Bool, gap: Bool) {
        let micron = TranslineConstants.unitMicron
        func value(_ r: [TranslineParameter: TranslineResult], _ p: TranslineParameter) -> Double { r[p]?.value ?? 0 }
        func level(_ r: [TranslineParameter: TranslineResult], _ p: TranslineParameter, as shown: TranslineParameter? = nil) {
            mark(shown ?? p, r[p]?.status ?? .ok)
        }
        switch kind {
        case .microstrip:
            let r = synthesis ? calc.synthesisResults() : calc.analysisResults()
            if synthesis {
                properties[.physWidth] = value(r, .physWidth)
                properties[.physLen] = value(r, .physLen)
            }
            properties[.z0] = value(r, .z0)
            properties[.angL] = value(r, .angL)
            results = [value(r, .epsilonEff), value(r, .unitPropDelay), value(r, .attenCond), value(r, .attenDielectric),
                       value(r, .skinDepth) / micron]
            for p in [TranslineParameter.z0, .angL, .physLen, .physWidth] { level(r, p) }
        case .coupledMicrostrip:
            // (C_MICROSTRIP shows a synthesis by the analysis' results too)
            let r = calc.analysisResults()
            if synthesis {
                properties[.physWidth] = value(r, .physWidth)
                properties[.physS] = value(r, .physS)
                properties[.physLen] = value(r, .physLen)
            } else {
                properties[.z0E] = value(r, .z0E)
                properties[.z0O] = value(r, .z0O)
                properties[.angL] = value(r, .angL)
            }
            results = [value(r, .epsilonEffEven), value(r, .epsilonEffOdd), value(r, .unitPropDelayEven),
                       value(r, .unitPropDelayOdd), value(r, .attenCondEven), value(r, .attenCondOdd),
                       value(r, .attenDielectricEven), value(r, .attenDielectricOdd), value(r, .skinDepth) / micron,
                       value(r, .zDiff)]
            for p in [TranslineParameter.z0E, .z0O, .angL, .physWidth, .physLen, .physS] { level(r, p) }
        case .stripline:
            let r = synthesis ? calc.synthesisResults() : calc.analysisResults()
            results = [value(r, .epsilonEff), value(r, .unitPropDelay), value(r, .lossConductor), value(r, .lossDielectric),
                       value(r, .skinDepth) / micron]
            if synthesis {
                properties[.physLen] = value(r, .physLen)
                properties[.physWidth] = value(r, .physWidth)
            } else {
                properties[.z0] = value(r, .z0)
                properties[.angL] = value(r, .angL)
            }
            for p in [TranslineParameter.z0, .angL, .physLen, .physWidth, .striplineA, .t] { level(r, p) }
            // (the substrate's height by the thickness' status)
            level(r, .t, as: .h)
        case .coupledStripline:
            let r = calc.analysisResults()
            if synthesis {
                properties[.physWidth] = value(r, .physWidth)
                properties[.physS] = value(r, .physS)
                properties[.physLen] = value(r, .physLen)
            } else {
                properties[.z0E] = value(r, .z0E)
                properties[.z0O] = value(r, .z0O)
                properties[.angL] = value(r, .angL)
            }
            results = [value(r, .epsilonEffEven), value(r, .epsilonEffOdd), value(r, .unitPropDelayEven),
                       value(r, .unitPropDelayOdd), value(r, .skinDepth) / micron, value(r, .zDiff)]
            for p in [TranslineParameter.z0E, .z0O, .angL, .physWidth, .physLen, .physS] { level(r, p) }
        case .coplanar, .groundedCoplanar:
            guard let c = calc as? Coplanar else { return }
            let s = c[.physS], w = c[.physWidth], l = c[.physLen], z0 = c[.z0], angL = c[.angL]
            if synthesis {
                if gap { properties[.physS] = s } else { properties[.physWidth] = w }
                properties[.physLen] = l
                if !s.isFinite || s <= 0 { mark(.physS, gap ? .error : .warning) }
                if !w.isFinite || w <= 0 { mark(.physWidth, gap ? .warning : .error) }
                if !l.isFinite || l < 0 { mark(.physLen, .error) }
                if !z0.isFinite || z0 < 0 { mark(.z0, .warning) }
                if !angL.isFinite || angL < 0 { mark(.angL, .warning) }
            } else {
                properties[.z0] = z0
                properties[.angL] = angL
                if !s.isFinite || s <= 0 { mark(.physS, .warning) }
                if !w.isFinite || w <= 0 { mark(.physWidth, .warning) }
                if !l.isFinite || l < 0 { mark(.physLen, .warning) }
                if !z0.isFinite || z0 < 0 { mark(.z0, .error) }
                if !angL.isFinite || angL < 0 { mark(.angL, .error) }
            }
            results = [c[.epsilonEff], c.unitPropDelay, c[.lossConductor], c[.lossDielectric], c[.skinDepth] / micron]
        }
    }
}

// MARK: - The board's stackup, and the net class the sizes go to

extension BoardEditing {
    /// The board's stackup as the Tuning Profiles page takes it (BOARD::GetStackupOrDefault: the board's own, or
    /// KiCad's default for its layers)
    public var impedanceStackup: BoardStackup { BoardStackup.read(router.board).stackup }
}

extension KiCadProject {
    /// A net class's differential pair width and gap (mm) in a project's settings (its class's diff_pair_width and
    /// diff_pair_gap); KiCad's own (NETCLASS's defaults) for a class or a project without them
    public static func diffPair(ofNetClass name: String, in project: [String: Any]?) -> (width: Double, gap: Double) {
        let classes = (project?["net_settings"] as? [String: Any])?["classes"] as? [[String: Any]] ?? []
        let c = classes.first { $0["name"] as? String == name }
        return ((c?["diff_pair_width"] as? NSNumber)?.doubleValue ?? 0.2, (c?["diff_pair_gap"] as? NSNumber)?.doubleValue ?? 0.25)
    }

    /// A net class's differential pair width and gap (mm, kept to the nanometre) set in a project's settings; a class
    /// the project does not have yet added first, as setNetClass adds one
    public static func setDiffPair(width: Double, gap: Double, ofNetClass name: String, in project: inout [String: Any]) {
        func nm(_ mm: Double) -> Double { (mm * 1e6).rounded() / 1e6 }
        var classes = (project["net_settings"] as? [String: Any])?["classes"] as? [[String: Any]] ?? []
        if !classes.contains(where: { $0["name"] as? String == name }) {
            let standard = NetClass.standard
            setNetClass(NetClass(name: name, trackWidth: standard.trackWidth, clearance: standard.clearance), in: &project)
            classes = (project["net_settings"] as? [String: Any])?["classes"] as? [[String: Any]] ?? []
        }
        guard let i = classes.firstIndex(where: { $0["name"] as? String == name }) else { return }
        classes[i]["diff_pair_width"] = nm(width)
        classes[i]["diff_pair_gap"] = nm(gap)
        var settings = project["net_settings"] as? [String: Any] ?? [:]
        settings["classes"] = classes
        project["net_settings"] = settings
    }
}
