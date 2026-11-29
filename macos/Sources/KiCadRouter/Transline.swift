// Ported from KiCad 10.0.8: common/transline_calculations/transline_calculation_base.h and .cpp
// (TRANSLINE_CALCULATION_BASE: the parameters, MinimiseZ0Error1D, SkinDepth, UnitPropagationDelay, EllipticIntegral,
// coth and sech), units.h and units_scales.h (the constants; acosh and atanh are the math library's, as in KiCad's
// own builds, whose precompiled headers bring in config.h's HAVE_CMATH_ACOSH and HAVE_CMATH_ATANH),
// microstrip.h and .cpp (MICROSTRIP), coupled_microstrip.h and .cpp (COUPLED_MICROSTRIP), stripline.h and .cpp
// (STRIPLINE), coupled_stripline.h and .cpp (COUPLED_STRIPLINE), and pcb_calculator/transline/transline.h and .cpp
// (TRANSLINE: getProperties, checkProperties, analyze, synthesize, skin_depth, ellipke, minimizeZ0Error1D) with
// coplanar.h and .cpp (COPLANAR and GROUNDEDCOPLANAR). Each expression is written in KiCad's order, so that the same
// numbers come out to the last bit where the machine's arithmetic and its math library are the same.
// Copyright (C) 2001 Gopal Narayanan, (C) 2002 Claudio Girardi, (C) 2005, 2006 Stefan Jahn, (C) 2008, 2011 Michael
// Margraf, (C) 1999-2006 Dan McMahill (the coupled stripline synthesis, from wcalc), modified for KiCad 2018 by
// Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

/// The parameters KiCad's transmission line calculations take and give (TRANSLINE_PARAMETERS), in SI units: metres,
/// hertz, ohms, radians, siemens per metre
public enum TranslineParameter: Int, CaseIterable, Sendable, Hashable {
    /// The dielectric's relative permittivity
    case epsilonR
    /// The dielectric's loss tangent
    case tanD
    /// The conductor's resistivity, Ω·m
    case rho
    /// The substrate's height
    case h
    /// The height of the box's top above the substrate (a microstrip's cover)
    case hT
    /// The conductor's thickness
    case t
    /// The track's width
    case physWidth
    case physDiamIn
    /// The gap: between the two tracks of a coupled pair, or between a coplanar line and its ground
    case physS
    case physDiamOut
    /// The line's length
    case physLen
    /// The conductor's surface roughness
    case rough
    /// The substrate's relative magnetic permeability
    case muR
    /// The conductor's relative magnetic permeability
    case muRC
    case frequency
    /// A stripline's distance from the track to the top plane
    case striplineA
    case twistedPairTwist
    case twistedPairEpsilonREnv
    /// The characteristic impedance
    case z0
    /// The even mode's impedance
    case z0E
    /// The odd mode's impedance
    case z0O
    /// The electrical length, radians
    case angL
    case dummy
    /// The conductor's conductivity
    case sigma
    case skinDepth
    /// The dielectric's loss, dB
    case lossDielectric
    /// The conductor's loss, dB
    case lossConductor
    case cutoffFrequency
    /// The effective relative permittivity
    case epsilonEff
    case epsilonEffEven
    case epsilonEffOdd
    /// The propagation delay, ps/cm
    case unitPropDelay
    case unitPropDelayOdd
    case unitPropDelayEven
    /// The conductor's attenuation, dB
    case attenCond
    case attenCondEven
    case attenCondOdd
    /// The dielectric's attenuation, dB
    case attenDielectric
    case attenDielectricEven
    case attenDielectricOdd
    /// The differential impedance
    case zDiff
}

/// What a synthesis works out (SYNTHESIZE_OPTS): a line's width, or both the width and gap of a coupled pair from its
/// even and odd mode impedances (`standard`); or, for a coupled pair of a given odd mode impedance, the gap at the
/// width given (`fixWidth`) or the width at the gap given (`fixSpacing`)
public enum TranslineSynthesis: Sendable {
    case standard, fixWidth, fixSpacing
}

/// A parameter's status after a calculation (TRANSLINE_STATUS)
public enum TranslineStatus: Int, Sendable {
    case ok, warning, error
}

/// A result of a calculation and its status
public struct TranslineResult: Sendable, Equatable {
    public var value: Double
    public var status: TranslineStatus

    public init(_ value: Double, _ status: TranslineStatus = .ok) {
        self.value = value
        self.status = status
    }
}

/// KiCad's constants (transline_calculations/units.h and units_scales.h)
public enum TranslineConstants {
    /// The magnetic constant
    public static let mu0 = 12.566370614e-7
    /// The permittivity of free space
    public static let e0 = 8.854e-12
    /// The speed of light in vacuum
    public static let c0 = 299792458.0
    /// The wave resistance in vacuum
    public static let zf0 = 376.730313668
    /// From nepers to decibels
    public static let log2dB = 20.0 / log(10.0)
    public static let unitMil = 1e-5 * 2.54
    public static let unitMicron = 1e-6
    static let e = 2.7182818284590452354
}

private typealias TC = TranslineConstants

/// A square: what KiCad's compiler makes of pow(x, 2.0), a product rounded once (the math library's pow is now and
/// then a bit off it)
@inline(__always) private func sq(_ x: Double) -> Double { x * x }

/// A transmission line calculation (TRANSLINE_CALCULATION_BASE): its parameters set, then analysed (its dimensions
/// to its impedance, effective permittivity, losses and electrical length) or synthesised (its impedance to its
/// dimensions)
public class TranslineCalculation {
    var values = [Double](repeating: 0.0, count: TranslineParameter.allCases.count)

    public init() {}

    /// A parameter (SetParameter, GetParameter)
    public subscript(_ p: TranslineParameter) -> Double {
        get { values[p.rawValue] }
        set { values[p.rawValue] = newValue }
    }

    /// Analyses the line with its parameters as they are
    public func analyse() {}

    /// Synthesises the line's dimensions for the impedance its parameters ask; false if it did not converge
    @discardableResult
    public func synthesize(_ options: TranslineSynthesis = .standard) -> Bool { false }

    /// The results after an analysis (GetAnalysisResults)
    public func analysisResults() -> [TranslineParameter: TranslineResult] { [:] }

    /// The results after a synthesis (GetSynthesisResults)
    public func synthesisResults() -> [TranslineParameter: TranslineResult] { [:] }

    /// The most a synthesised impedance may be off
    static let maxError = 0.000001

    /// MinimiseZ0Error1D: `optimise` varied by Newton's method until `measure` is what it was set to, within
    /// maxError; false if it did not get there
    func minimiseZ0Error1D(_ optimise: TranslineParameter, _ measure: TranslineParameter, recalculateLength: Bool = false) -> Bool {
        if !self[measure].isFinite {
            self[optimise] = .nan
            return false
        }
        if !self[optimise].isFinite || self[optimise] == 0 { self[optimise] = 0.001 }

        // the impedance and the electrical length asked for
        let z0Dest = self[measure]
        let anglDest = self[.angL]

        var iteration = 0
        analyse()
        var z0Current = self[measure]
        var error = abs(z0Dest - z0Current)

        while error > Self.maxError {
            iteration += 1
            let increment = self[optimise] / 100.0
            self[optimise] += increment
            analyse()
            let z0Result = self[measure]
            // f(w(n)) = Z0 - Z0(w(n)); w(n+1) = w(n) - f(w(n))/f'(w(n))
            var slope = (z0Result - z0Current) / increment
            slope = (z0Dest - z0Current) / slope - increment
            self[optimise] += slope
            if self[optimise] <= 0.0 { self[optimise] = increment }
            analyse()
            z0Current = self[measure]
            error = abs(z0Dest - z0Current)
            if iteration > 250 { break }
        }

        // once more, with the length the electrical length asks
        if recalculateLength {
            self[measure] = z0Dest
            self[.angL] = anglDest
            self[.physLen] = TC.c0 / self[.frequency] / self[.epsilonEff].squareRoot() * self[.angL] / 2.0 / Double.pi
            analyse()
            self[measure] = z0Dest
            self[.angL] = anglDest
            self[.physLen] = TC.c0 / self[.frequency] / self[.epsilonEff].squareRoot() * self[.angL] / 2.0 / Double.pi
        }
        return error <= Self.maxError
    }

    /// SkinDepth: 1 / sqrt(π f μ σ)
    func skinDepth() -> Double {
        1.0 / (Double.pi * self[.frequency] * self[.muRC] * TC.mu0 * self[.sigma]).squareRoot()
    }

    /// UnitPropagationDelay: ps/cm for an effective permittivity
    static func unitPropagationDelay(_ epsilonEff: Double) -> Double {
        epsilonEff.squareRoot() * (1.0e10 / 2.99e8)
    }

    /// EllipticIntegral: the complete elliptic integrals of the first kind K and the second kind E, by the
    /// arithmetic-geometric mean
    static func ellipticIntegral(_ arg: Double) -> (k: Double, e: Double) {
        let nrEpsi = 2.2204460492503131e-16
        let iMax = 16
        var k = 0.0, e = 0.0
        if arg == 1.0 {
            k = .infinity
            e = 0
        } else if arg.isInfinite && arg < 0 {
            k = 0
            e = .infinity
        } else {
            var a, b, c, fr, s, t: Double
            var fk = 1.0, fe = 1.0, da = arg
            if arg < 0 {
                fk = 1 / (1 - arg).squareRoot()
                fe = (1 - arg).squareRoot()
                da = -arg / (1 - arg)
            }
            a = 1
            b = (1 - da).squareRoot()
            c = da.squareRoot()
            fr = 0.5
            s = fr * c * c
            var i = 0
            while i < iMax {
                t = (a + b) / 2
                c = (a - b) / 2
                b = (a * b).squareRoot()
                a = t
                fr *= 2
                s += fr * c * c
                if c / a < nrEpsi { break }
                i += 1
            }
            if i >= iMax {
                k = 0
                e = 0
            } else {
                k = (Double.pi / 2) / a
                e = (Double.pi / 2) * (1 - s) / a
                if arg < 0 {
                    k *= fk
                    e *= fe
                }
            }
        }
        return (k, e)
    }

    static func coth(_ x: Double) -> Double { (exp(2.0 * x) + 1.0) / (exp(2.0 * x) - 1.0) }
    static func sech(_ x: Double) -> Double { 2.0 / (exp(x) + exp(-x)) }
}

// MARK: - Microstrip

/// A microstrip line (MICROSTRIP): a track of physWidth by t on a substrate of epsilonR, h high, over a ground
/// plane, a cover hT above
public final class Microstrip: TranslineCalculation {
    /// The static characteristic impedance
    var z0Static = 0.0
    /// The static effective permittivity
    var erEff0 = 0.0
    /// The effective magnetic permeability
    var murEff = 0.0
    /// The line's effective width
    var wEff = 0.0
    /// The homogeneous stripline's impedance
    var z0h1 = 0.0

    public override func analyse() {
        murEffMs()
        microstripZ0()
        dispersion()
        lineAngle()
        attenuation()
    }

    @discardableResult
    public override func synthesize(_ options: TranslineSynthesis = .standard) -> Bool {
        let z0Dest = self[.z0]
        let anglDest = self[.angL]
        // a width to start Newton's method from
        self[.physWidth] = synthesizeWidth()
        if !minimiseZ0Error1D(.physWidth, .z0) { return false }

        self[.z0] = z0Dest
        self[.angL] = anglDest
        let erEff = self[.epsilonEff]
        self[.physLen] = TC.c0 / self[.frequency] / (erEff * murEff).squareRoot() * self[.angL] / 2.0 / Double.pi
        analyse()

        self[.z0] = z0Dest
        self[.angL] = anglDest
        self[.physLen] = TC.c0 / self[.frequency] / (erEff * murEff).squareRoot() * self[.angL] / 2.0 / Double.pi
        return true
    }

    private func results(warnInputs: Bool) -> [TranslineParameter: TranslineResult] {
        var out: [TranslineParameter: TranslineResult] = [:]
        for p in [TranslineParameter.epsilonEff, .unitPropDelay, .attenCond, .attenDielectric, .skinDepth] {
            out[p] = TranslineResult(self[p])
        }
        let z0 = self[.z0], angL = self[.angL], l = self[.physLen], w = self[.physWidth]
        let z0Invalid = !z0.isFinite || z0 < 0
        let angLInvalid = !angL.isFinite || angL < 0
        let lInvalid = !l.isFinite || l < 0
        let wInvalid = !w.isFinite || w <= 0
        // (an analysis' results are its impedance and angle, a synthesis' its length and width: what is wrong with
        // a result is an error, with what it was given a warning)
        let given: TranslineStatus = warnInputs ? .warning : .error
        let found: TranslineStatus = warnInputs ? .error : .warning
        out[.z0] = TranslineResult(z0, z0Invalid ? found : .ok)
        out[.angL] = TranslineResult(angL, angLInvalid ? found : .ok)
        out[.physLen] = TranslineResult(l, lInvalid ? given : .ok)
        out[.physWidth] = TranslineResult(w, wInvalid ? given : .ok)
        return out
    }

    public override func analysisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: true) }
    public override func synthesisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: false) }

    /// SynthesizeWidth: the width by Wheeler's and Hammerstad's formulas
    func synthesizeWidth() -> Double {
        let er = self[.epsilonR]
        let a = ((self[.z0] / TC.zf0 / 2 / Double.pi) * ((er + 1) / 2.0).squareRoot())
            + ((er - 1) / (er + 1) * (0.23 + (0.11 / er)))
        let b = TC.zf0 / 2 * Double.pi / (self[.z0] * er.squareRoot())
        var wh: Double
        if a > 1.52 {
            wh = 8 * exp(a) / (exp(2.0 * a) - 2)
        } else {
            wh = (2.0 / Double.pi)
                * (b - 1.0 - log((2 * b) - 1.0)
                    + ((er - 1) / (2 * er)) * (log(b - 1.0) + 0.39 - 0.61 / er))
        }
        return self[.h] > 0.0 ? wh * self[.h] : 0
    }

    /// Z0_dispersion: the dispersion correction of the impedance
    static func z0Dispersion(_ u: Double, _ er: Double, _ erEff0: Double, _ erEffF: Double, _ fn: Double) -> Double {
        let r1 = 0.03891 * pow(er, 1.4)
        let r2 = 0.267 * pow(u, 7.0)
        let r3 = 4.766 * exp(-3.228 * pow(u, 0.641))
        let r4 = 0.016 + pow(0.0514 * er, 4.524)
        let r5 = pow(fn / 28.843, 12.0)
        let r6 = 22.2 * pow(u, 1.92)
        let r7 = 1.206 - 0.3144 * exp(-r1) * (1.0 - exp(-r2))
        let r8 = 1.0 + 1.275 * (1.0 - exp(-0.004625 * r3 * pow(er, 1.674) * pow(fn / 18.365, 2.745)))
        var tmpf = pow(er - 1.0, 6.0)
        let r9 = 5.086 * r4 * (r5 / (0.3838 + 0.386 * r4)) * (exp(-r6) / (1.0 + 1.2992 * r5))
            * (tmpf / (1.0 + 10.0 * tmpf))
        let r10 = 0.00044 * pow(er, 2.136) + 0.0184
        tmpf = pow(fn / 19.47, 6.0)
        let r11 = tmpf / (1.0 + 0.0962 * tmpf)
        let r12 = 1.0 / (1.0 + 0.00245 * u * u)
        let r13 = 0.9408 * pow(erEffF, r8) - 0.9603
        let r14 = (0.9408 - r9) * pow(erEff0, r8) - 0.9603
        let r15 = 0.707 * r10 * pow(fn / 12.3, 1.097)
        let r16 = 1.0 + 0.0503 * er * er * r11 * (1.0 - exp(-pow(u / 15.0, 6.0)))
        let r17 = r7 * (1.0 - 1.1241 * (r12 / r16) * exp(-0.026 * pow(fn, 1.15656) - r15))
        return pow(r13 / r14, r17)
    }

    /// Z0_homogeneous: the impedance of a stripline in a homogeneous medium, without a cover
    static func z0Homogeneous(_ u: Double) -> Double {
        let freq = 6.0 + (2.0 * Double.pi - 6.0) * exp(-pow(30.666 / u, 0.7528))
        return (TC.zf0 / (2.0 * Double.pi)) * log(freq / u + (1.0 + 4.0 / (u * u)).squareRoot())
    }

    /// delta_Z0_cover: the cover's effect on the impedance
    static func deltaZ0Cover(_ u: Double, _ h2h: Double) -> Double {
        let h2hp1 = 1.0 + h2h
        let p = 270.0 * (1.0 - tanh(1.192 + 0.706 * h2hp1.squareRoot() - 1.389 / h2hp1))
        let q = 1.0109 - atanh((0.012 * u + 0.177 * u * u - 0.027 * u * u * u) / (h2hp1 * h2hp1))
        return p * q
    }

    /// filling_factor: for a microstrip without a cover, of no thickness
    static func fillingFactor(_ u: Double, _ er: Double) -> Double {
        let u2 = u * u
        let u3 = u2 * u
        let u4 = u3 * u
        let a = 1.0 + log((u4 + u2 / 2704) / (u4 + 0.432)) / 49.0 + log(1.0 + u3 / 5929.741) / 18.7
        let b = 0.564 * pow((er - 0.9) / (er + 3.0), 0.053)
        return pow(1.0 + 10.0 / u, -a * b)
    }

    /// delta_q_cover: the cover's effect on the filling factor
    static func deltaQCover(_ h2h: Double) -> Double {
        tanh(1.043 + 0.121 * h2h - 1.164 / h2h)
    }

    /// delta_q_thickness: the thickness' effect on the filling factor
    static func deltaQThickness(_ u: Double, _ th: Double) -> Double {
        (2.0 * log(2.0) / Double.pi) * (th / u.squareRoot())
    }

    /// e_r_effective: the effective permittivity of a material's and a filling factor
    static func erEffective(_ er: Double, _ q: Double) -> Double {
        0.5 * (er + 1.0) + 0.5 * q * (er - 1.0)
    }

    /// delta_u_thickness: the thickness' effect on the normalized width
    static func deltaUThickness(_ u: Double, _ th: Double, _ er: Double) -> Double {
        var deltaU: Double
        if th > 0.0 {
            // for a homogeneous microstrip
            deltaU = (th / Double.pi) * log(1.0 + (4.0 * TC.e) * sq(tanh((6.517 * u).squareRoot())) / th)
            // for a strip on a substrate of er
            deltaU = 0.5 * deltaU * (1.0 + 1.0 / cosh((er - 1.0).squareRoot()))
        } else {
            deltaU = 0.0
        }
        return deltaU
    }

    /// e_r_dispersion: the dispersion correction of the effective permittivity
    static func erDispersion(_ u: Double, _ er: Double, _ fn: Double) -> Double {
        let p1 = 0.27488 + u * (0.6315 + 0.525 / pow(1.0 + 0.0157 * fn, 20.0)) - 0.065683 * exp(-8.7513 * u)
        let p2 = 0.33622 * (1.0 - exp(-0.03442 * er))
        let p3 = 0.0363 * exp(-4.6 * u) * (1.0 - exp(-pow(fn / 38.7, 4.97)))
        let p4 = 1.0 + 2.751 * (1.0 - exp(-pow(er / 15.916, 8.0)))
        return p1 * p2 * pow((p3 * p4 + 0.1844) * fn, 1.5763)
    }

    /// conductor_losses: per unit length
    func conductorLosses() -> Double {
        var alphaC: Double
        let erEff0 = self.erEff0
        let delta = self[.skinDepth]
        if self[.frequency] > 0.0 {
            // the current distribution factor
            let k = exp(-1.2 * pow(z0h1 / TC.zf0, 0.7))
            // the skin resistance
            var rs = 1.0 / (self[.sigma] * delta)
            // corrected for the surface's roughness
            rs *= 1.0 + ((2.0 / Double.pi) * atan(1.40 * sq(self[.rough] / delta)))
            // the strip's inductive quality factor
            let qc = (Double.pi * z0h1 * self[.physWidth] * self[.frequency]) / (rs * TC.c0 * k)
            alphaC = (20.0 * Double.pi / log(10.0)) * self[.frequency] * erEff0.squareRoot() / (TC.c0 * qc)
        } else {
            alphaC = 0.0
        }
        return alphaC
    }

    /// dielectric_losses: per unit length
    func dielectricLosses() -> Double {
        let er = self[.epsilonR]
        let erEff0 = self.erEff0
        return (20.0 * Double.pi / log(10.0)) * (self[.frequency] / TC.c0) * (er / erEff0.squareRoot())
            * ((erEff0 - 1.0) / (er - 1.0)) * self[.tanD]
    }

    /// microstrip_Z0: the static impedance
    func microstripZ0() {
        let er = self[.epsilonR]
        let h2 = self[.hT]
        let h2h = h2 / self[.h]
        var u = self[.physWidth] / self[.h]
        let th = self[.t] / self[.h]

        // the normalized width's correction for er = 1, and the homogeneous stripline's impedance
        let deltaU1 = Self.deltaUThickness(u, th, 1.0)
        z0h1 = Self.z0Homogeneous(u + deltaU1)
        // the normalized width's correction
        let deltaUr = Self.deltaUThickness(u, th, er)
        u += deltaUr
        let z0hr = Self.z0Homogeneous(u)

        // the filling factor, the width corrected for thickness; the cover's and the thickness' effects
        let qInf = Self.fillingFactor(u, er)
        let qc = Self.deltaQCover(h2h)
        let qt = Self.deltaQThickness(u, th)
        let q = (qInf - qt) * qc

        // er corrected for thickness and the material not being homogeneous
        let erEffT = Self.erEffective(er, q)
        let erEff = erEffT * sq(z0h1 / z0hr)

        self[.z0] = z0hr / erEffT.squareRoot()
        wEff = u * self[.h]
        erEff0 = erEff
        z0Static = self[.z0]
    }

    /// dispersion: what depends on the frequency
    func dispersion() {
        let er = self[.epsilonR]
        let erEff0 = self.erEff0
        let u = self[.physWidth] / self[.h]
        // the normalized frequency, GHz mm
        let fn = self[.frequency] * self[.h] / 1e06
        let p = Self.erDispersion(u, er, fn)
        let erEffF = er - (er - erEff0) / (1.0 + p)
        let d = Self.z0Dispersion(u, er, erEff0, erEffF, fn)
        let z0f = z0Static * d
        self[.unitPropDelay] = Self.unitPropagationDelay(erEffF)
        self[.epsilonEff] = erEffF
        self[.z0] = z0f
    }

    func attenuation() {
        self[.skinDepth] = skinDepth()
        self[.attenCond] = conductorLosses() * self[.physLen]
        self[.attenDielectric] = dielectricLosses() * self[.physLen]
    }

    /// mur_eff_ms: the effective magnetic permeability
    func murEffMs() {
        let mur = self[.muR]
        let h = self[.h]
        let w = self[.physWidth]
        murEff = (2.0 * mur) / ((1.0 + mur) + ((1.0 - mur) * pow((1.0 + (10.0 * h / w)), -0.5)))
    }

    /// line_angle: the electrical length
    func lineAngle() {
        let erEff = self[.epsilonEff]
        let v = TC.c0 / (erEff * murEff).squareRoot()
        let lambdaG = v / self[.frequency]
        self[.angL] = 2.0 * Double.pi * self[.physLen] / lambdaG
    }
}

// MARK: - Coupled microstrips

/// Two coupled microstrip lines (COUPLED_MICROSTRIP): tracks of physWidth by t, physS apart
public final class CoupledMicrostrip: TranslineCalculation {
    let aux = Microstrip()
    var wte = 0.0, wto = 0.0
    var erEffE0 = 0.0, erEffO0 = 0.0
    var z0e0 = 0.0, z0o0 = 0.0
    var erEffE = 0.0, erEffO = 0.0
    var propDelayE = 0.0, propDelayO = 0.0
    var attenCondE = 0.0, attenCondO = 0.0
    var attenDielectricE = 0.0, attenDielectricO = 0.0
    var angLE = 0.0, angLO = 0.0
    var zdiff = 0.0

    /// How often the first guess' Newton's method may go round (KiCad's goes on until it gets there, without end
    /// where it never does; so many rounds are far more than it takes where it does)
    static let synthWidthRounds = 100_000

    public override func analyse() {
        deltaUThickness()
        erEffStatic()
        z0EvenOdd()
        erEffFreq()
        z0Dispersion()
        attenuation()
        lineAngle()
        diffImpedance()
    }

    @discardableResult
    public override func synthesize(_ options: TranslineSynthesis = .standard) -> Bool {
        if options == .fixWidth { return minimiseZ0Error1D(.physS, .z0O, recalculateLength: false) }
        if options == .fixSpacing { return minimiseZ0Error1D(.physWidth, .z0O, recalculateLength: false) }

        var f1 = 0.0, f2 = 0.0, ft1 = 0.0, ft2 = 0.0
        var j11, j12, j21, j22, dsh, dwh, err: Double
        let eps = 1e-04

        // the impedances asked for
        let z0e = self[.z0E]
        let z0o = self[.z0O]
        angLE = self[.angL]
        angLO = self[.angL]
        let angLDest = self[.angL]

        // a width to start Newton's method from
        guard synthWidth() else { return false }
        var wh = self[.physWidth] / self[.h]
        var sh = self[.physS] / self[.h]
        f1 = 0
        f2 = 0

        var iters = 0
        // a rather crude Newton-Raphson
        repeat {
            iters += 1
            // the Jacobian
            synFun(&ft1, &ft2, sh + eps, wh, z0e, z0o)
            j11 = (ft1 - f1) / eps
            j21 = (ft2 - f2) / eps
            synFun(&ft1, &ft2, sh, wh + eps, z0e, z0o)
            j12 = (ft1 - f1) / eps
            j22 = (ft2 - f2) / eps

            // the next step
            dsh = (-f1 * j22 + f2 * j12) / (j11 * j22 - j21 * j12)
            dwh = (-f2 * j11 + f1 * j21) / (j11 * j22 - j21 * j12)
            sh += dsh
            wh += dwh

            // the error with the new values
            synFun(&f1, &f2, sh, wh, z0e, z0o)
            err = (f1 * f1 + f2 * f2).squareRoot()
        } while err > 1e-04 && iters < 250

        if err > 1e-04 { return false }

        self[.physS] = sh * self[.h]
        self[.physWidth] = wh * self[.h]

        // the physical length
        let le = TC.c0 / self[.frequency] / erEffE.squareRoot() * angLDest / 2.0 / Double.pi
        let lo = TC.c0 / self[.frequency] / erEffO.squareRoot() * angLDest / 2.0 / Double.pi
        self[.physLen] = (le * lo).squareRoot()

        analyse()

        self[.angL] = angLDest
        self[.z0E] = z0e
        self[.z0O] = z0o
        return true
    }

    private func results(warnInputs: Bool) -> [TranslineParameter: TranslineResult] {
        var out: [TranslineParameter: TranslineResult] = [:]
        out[.epsilonEffEven] = TranslineResult(erEffE)
        out[.epsilonEffOdd] = TranslineResult(erEffO)
        out[.unitPropDelayEven] = TranslineResult(propDelayE)
        out[.unitPropDelayOdd] = TranslineResult(propDelayO)
        out[.attenCondEven] = TranslineResult(attenCondE)
        out[.attenCondOdd] = TranslineResult(attenCondO)
        out[.attenDielectricEven] = TranslineResult(attenDielectricE)
        out[.attenDielectricOdd] = TranslineResult(attenDielectricO)
        out[.skinDepth] = TranslineResult(self[.skinDepth])
        out[.zDiff] = TranslineResult(zdiff)

        let z0E = self[.z0E], z0O = self[.z0O]
        let angL = (angLE * angLO).squareRoot()
        let w = self[.physWidth], l = self[.physLen], s = self[.physS]
        let given: TranslineStatus = warnInputs ? .warning : .error
        let found: TranslineStatus = warnInputs ? .error : .warning
        out[.z0E] = TranslineResult(z0E, !z0E.isFinite || z0E <= 0 ? found : .ok)
        out[.z0O] = TranslineResult(z0O, !z0O.isFinite || z0O <= 0 ? found : .ok)
        out[.angL] = TranslineResult(angL, !angL.isFinite || angL < 0 ? found : .ok)
        out[.physWidth] = TranslineResult(w, !w.isFinite || w <= 0 ? given : .ok)
        out[.physLen] = TranslineResult(l, !l.isFinite || l < 0 ? given : .ok)
        out[.physS] = TranslineResult(s, !s.isFinite || s <= 0 ? given : .ok)
        return out
    }

    public override func analysisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: true) }
    public override func synthesisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: false) }

    /// delta_u_thickness_single: the thickness' effect on a single line's normalized width
    func deltaUThicknessSingle(_ u: Double, _ th: Double) -> Double {
        var deltaU: Double
        if th > 0.0 {
            deltaU = (1.25 * th / Double.pi)
                * (1.0
                    + log((2.0 + (4.0 * Double.pi * u - 2.0) / (1.0 + exp(-100.0 * (u - 1.0 / (2.0 * Double.pi)))))
                        / th))
        } else {
            deltaU = 0.0
        }
        return deltaU
    }

    /// delta_u_thickness: the thickness' effect on the coupled lines' normalized widths
    func deltaUThickness() {
        let er = self[.epsilonR]
        let u = self[.physWidth] / self[.h]
        let g = self[.physS] / self[.h]
        let th = self[.t] / self[.h]
        var deltaUE: Double, deltaUO: Double
        if th > 0.0 {
            let deltaU = deltaUThicknessSingle(u, th)
            let deltaT = th / (g * er)
            deltaUE = deltaU * (1.0 - 0.5 * exp(-0.69 * deltaU / deltaT))
            deltaUO = deltaUE + deltaT
        } else {
            deltaUE = 0.0
            deltaUO = 0.0
        }
        wte = self[.physWidth] + deltaUE * self[.h]
        wto = self[.physWidth] + deltaUO * self[.h]
    }

    /// compute_single_line: a single microstrip of no thickness, of the same width
    func computeSingleLine() {
        aux[.epsilonR] = self[.epsilonR]
        aux[.physWidth] = self[.physWidth]
        aux[.h] = self[.h]
        aux[.t] = 0.0
        aux[.hT] = 1e12
        aux[.frequency] = self[.frequency]
        aux[.muRC] = self[.muRC]
        aux.microstripZ0()
        aux.dispersion()
    }

    func fillingFactorEven(_ u: Double, _ g: Double, _ er: Double) -> Double {
        let v = u * (20.0 + g * g) / (10.0 + g * g) + g * exp(-g)
        let v3 = v * v * v
        let v4 = v3 * v
        let ae = 1.0 + log((v4 + v * v / 2704.0) / (v4 + 0.432)) / 49.0 + log(1.0 + v3 / 5929.741) / 18.7
        let be = 0.564 * pow(((er - 0.9) / (er + 3.0)), 0.053)
        return pow((1.0 + 10.0 / v), -ae * be)
    }

    func fillingFactorOdd(_ u: Double, _ g: Double, _ er: Double) -> Double {
        let bOdd = 0.747 * er / (0.15 + er)
        let cOdd = bOdd - (bOdd - 0.207) * exp(-0.414 * u)
        let dOdd = 0.593 + 0.694 * exp(-0.562 * u)
        return exp(-cOdd * pow(g, dOdd))
    }

    func deltaQCoverEven(_ h2h: Double) -> Double {
        h2h <= 39 ? tanh(1.626 + 0.107 * h2h - 1.733 / h2h.squareRoot()) : 1.0
    }

    func deltaQCoverOdd(_ h2h: Double) -> Double {
        h2h <= 7 ? tanh(9.575 / (7.0 - h2h) - 2.965 + 1.68 * h2h - 0.311 * h2h * h2h) : 1.0
    }

    /// er_eff_static: the static effective permittivities
    func erEffStatic() {
        let er = self[.epsilonR]
        computeSingleLine()
        let erEffSingle = aux.erEff0

        let h2 = self[.hT]
        let ute = wte / self[.h]
        let uto = wto / self[.h]
        let g = self[.physS] / self[.h]
        let h2h = h2 / self[.h]
        let th = self[.t] / self[.h]

        var qInf = fillingFactorEven(ute, g, er)
        var qc = deltaQCoverEven(h2h)
        var qt = Microstrip.deltaQThickness(ute, th)
        var q = (qInf - qt) * qc
        erEffE0 = 0.5 * (er + 1.0) + 0.5 * (er - 1.0) * q

        qInf = fillingFactorOdd(uto, g, er)
        qc = deltaQCoverOdd(h2h)
        qt = Microstrip.deltaQThickness(uto, th)
        q = (qInf - qt) * qc

        let ao = 0.7287 * (erEffSingle - 0.5 * (er + 1.0)) * (1.0 - exp(-0.179 * uto))
        erEffO0 = (0.5 * (er + 1.0) + ao - erEffSingle) * q + erEffSingle
    }

    /// delta_Z0_even_cover: the cover's correction of the even mode's impedance
    func deltaZ0EvenCover(_ g: Double, _ u: Double, _ h2h: Double) -> Double {
        let a = -4.351 / pow(1.0 + h2h, 1.842)
        let b = 6.639 / pow(1.0 + h2h, 1.861)
        let c = -2.291 / pow(1.0 + h2h, 1.90)
        let fe = 1.0 - atanh(a + (b + c * u) * u)

        let x = pow(10.0, 0.103 * g - 0.159)
        let y = pow(10.0, 0.0492 * g - 0.073)
        let d = 0.747 / sin(0.5 * Double.pi * x)
        let e = 0.725 * sin(0.5 * Double.pi * y)
        let f = pow(10.0, 0.11 - 0.0947 * g)
        let ge = 270.0 * (1.0 - tanh(d + e * (1.0 + h2h).squareRoot() - f / (1.0 + h2h)))
        return fe * ge
    }

    /// delta_Z0_odd_cover: the cover's correction of the odd mode's impedance
    func deltaZ0OddCover(_ g: Double, _ u: Double, _ h2h: Double) -> Double {
        let j = tanh(pow(1.0 + h2h, 1.585) / 6.0)
        let fo = pow(u, j)
        let gg = 2.178 - 0.796 * g
        let k = g > 0.858 ? log10(20.492 * pow(g, 0.174)) : 1.30
        let l = g > 0.873 ? 2.51 * pow(g, -0.462) : 2.674
        let go = 270.0 * (1.0 - tanh(gg + k * (1.0 + h2h).squareRoot() - l / (1.0 + h2h)))
        return fo * go
    }

    /// Z0_even_odd: the static impedances of the even and the odd mode
    func z0EvenOdd() {
        let h2 = self[.hT]
        let ute = wte / self[.h]
        let uto = wto / self[.h]
        let g = self[.physS] / self[.h]
        let h2h = h2 / self[.h]

        let z0Single = aux.z0Static
        let erEffSingle = aux.erEff0

        // the even mode
        var erEff = erEffE0
        let q1 = 0.8695 * pow(ute, 0.194)
        let q2 = 1.0 + 0.7519 * g + 0.189 * pow(g, 2.31)
        let q3 = 0.1975 + pow((16.6 + pow((8.4 / g), 6.0)), -0.387)
            + log(pow(g, 10.0) / (1.0 + pow(g / 3.4, 10.0))) / 241.0
        let q4 = 2.0 * q1 / (q2 * (exp(-g) * pow(ute, q3) + (2.0 - exp(-g)) * pow(ute, -q3)))
        z0e0 = z0Single * (erEffSingle / erEff).squareRoot() / (1.0 - erEffSingle.squareRoot() * q4 * z0Single / TC.zf0)
        let deltaZ0e0 = deltaZ0EvenCover(g, ute, h2h) / erEff.squareRoot()
        z0e0 = z0e0 - deltaZ0e0

        // the odd mode
        erEff = erEffO0
        let q5 = 1.794 + 1.14 * log(1.0 + 0.638 / (g + 0.517 * pow(g, 2.43)))
        let q6 = 0.2305 + log(pow(g, 10.0) / (1.0 + pow(g / 5.8, 10.0))) / 281.3
            + log(1.0 + 0.598 * pow(g, 1.154)) / 5.1
        let q7 = (10.0 + 190.0 * g * g) / (1.0 + 82.3 * g * g * g)
        let q8 = exp(-6.5 - 0.95 * log(g) - pow(g / 0.15, 5.0))
        let q9 = log(q7) * (q8 + 1.0 / 16.5)
        let q10 = (q2 * q4 - q5 * exp(log(uto) * q6 * pow(uto, -q9))) / q2

        z0o0 = z0Single * (erEffSingle / erEff).squareRoot() / (1.0 - erEffSingle.squareRoot() * q10 * z0Single / TC.zf0)
        let deltaZ0o0 = deltaZ0OddCover(g, uto, h2h) / erEff.squareRoot()
        z0o0 = z0o0 - deltaZ0o0
    }

    /// er_eff_freq: the effective permittivities at the frequency
    func erEffFreq() {
        let u = self[.physWidth] / self[.h]
        let g = self[.physS] / self[.h]
        // the normalized frequency, GHz mm
        let fn = self[.frequency] * self[.h] / 1e06
        let epsR = self[.epsilonR]

        var erEff = erEffE0
        let p1 = 0.27488 + (0.6315 + 0.525 / pow(1.0 + 0.0157 * fn, 20.0)) * u - 0.065683 * exp(-8.7513 * u)
        let p2 = 0.33622 * (1.0 - exp(-0.03442 * epsR))
        let p3 = 0.0363 * exp(-4.6 * u) * (1.0 - exp(-pow(fn / 38.7, 4.97)))
        let p4 = 1.0 + 2.751 * (1.0 - exp(-pow(epsR / 15.916, 8.0)))
        let p5 = 0.334 * exp(-3.3 * pow(epsR / 15.0, 3.0)) + 0.746
        let p6 = p5 * exp(-pow(fn / 18.0, 0.368))
        let p7 = 1.0 + 4.069 * p6 * pow(g, 0.479) * exp(-1.347 * pow(g, 0.595) - 0.17 * pow(g, 2.5))

        let fe = p1 * p2 * pow((p3 * p4 + 0.1844 * p7) * fn, 1.5763)
        erEffE = epsR - (epsR - erEff) / (1.0 + fe)
        propDelayE = Self.unitPropagationDelay(erEffE)

        erEff = erEffO0
        let p8 = 0.7168 * (1.0 + 1.076 / (1.0 + 0.0576 * (epsR - 1.0)))
        let p9 = p8
            - 0.7913 * (1.0 - exp(-pow(fn / 20.0, 1.424)))
            * atan(2.481 * pow(epsR / 8.0, 0.946))
        let p10 = 0.242 * pow(epsR - 1.0, 0.55)
        let p11 = 0.6366 * (exp(-0.3401 * fn) - 1.0) * atan(1.263 * pow(u / 3.0, 1.629))
        let p12 = p9 + (1.0 - p9) / (1.0 + 1.183 * pow(u, 1.376))
        let p13 = 1.695 * p10 / (0.414 + 1.605 * p10)
        let p14 = 0.8928 + 0.1072 * (1.0 - exp(-0.42 * pow(fn / 20.0, 3.215)))
        let p15 = abs(1.0 - 0.8928 * (1.0 + p11) * p12 * exp(-p13 * pow(g, 1.092)) / p14)

        let fo = p1 * p2 * pow((p3 * p4 + 0.1844) * fn * p15, 1.5763)
        erEffO = epsR - (epsR - erEff) / (1.0 + fo)
        propDelayO = Self.unitPropagationDelay(erEffO)
    }

    /// conductor_losses
    func conductorLosses() {
        let erEffE0 = self.erEffE0
        let erEffO0 = self.erEffO0
        let z0he = z0e0 * erEffE0.squareRoot()
        let z0ho = z0o0 * erEffO0.squareRoot()
        let delta = self[.skinDepth]
        var alphaCE: Double, alphaCO: Double
        if self[.frequency] > 0.0 {
            // the current distribution factor, the same for the two modes
            let k = exp(-1.2 * pow((z0he + z0ho) / (2.0 * TC.zf0), 0.7))
            var rs = 1.0 / (self[.sigma] * delta)
            rs *= 1.0 + ((2.0 / Double.pi) * atan(1.40 * sq(self[.rough] / delta)))

            let qce = (Double.pi * z0he * self[.physWidth] * self[.frequency]) / (rs * TC.c0 * k)
            alphaCE = (20.0 * Double.pi / log(10.0)) * self[.frequency] * erEffE0.squareRoot() / (TC.c0 * qce)

            let qco = (Double.pi * z0ho * self[.physWidth] * self[.frequency]) / (rs * TC.c0 * k)
            alphaCO = (20.0 * Double.pi / log(10.0)) * self[.frequency] * erEffO0.squareRoot() / (TC.c0 * qco)
        } else {
            alphaCE = 0.0
            alphaCO = 0.0
        }
        attenCondE = alphaCE * self[.physLen]
        attenCondO = alphaCO * self[.physLen]
    }

    /// dielectric_losses
    func dielectricLosses() {
        let er = self[.epsilonR]
        let erEffE0 = self.erEffE0
        let erEffO0 = self.erEffO0
        let alphaDE = (20.0 * Double.pi / log(10.0)) * (self[.frequency] / TC.c0)
            * (er / erEffE0.squareRoot()) * ((erEffE0 - 1.0) / (er - 1.0)) * self[.tanD]
        let alphaDO = (20.0 * Double.pi / log(10.0)) * (self[.frequency] / TC.c0)
            * (er / erEffO0.squareRoot()) * ((erEffO0 - 1.0) / (er - 1.0)) * self[.tanD]
        attenDielectricE = alphaDE * self[.physLen]
        attenDielectricO = alphaDO * self[.physLen]
    }

    func attenuation() {
        self[.skinDepth] = skinDepth()
        conductorLosses()
        dielectricLosses()
    }

    /// line_angle: the electrical lengths
    func lineAngle() {
        let ve = TC.c0 / erEffE.squareRoot()
        let vo = TC.c0 / erEffO.squareRoot()
        let lambdaGE = ve / self[.frequency]
        let lambdaGO = vo / self[.frequency]
        angLE = 2.0 * Double.pi * self[.physLen] / lambdaGE
        angLO = 2.0 * Double.pi * self[.physLen] / lambdaGO
    }

    /// diff_impedance: twice the odd mode's static impedance
    func diffImpedance() {
        zdiff = 2 * z0o0
    }

    /// Z0_dispersion: the impedances at the frequency
    func z0Dispersion() {
        let er = self[.epsilonR]
        let u = self[.physWidth] / self[.h]
        let g = self[.physS] / self[.h]
        // the normalized frequency, GHz mm
        let fn = self[.frequency] * self[.h] / 1e06

        let erEffSingleF = aux[.epsilonEff]
        let erEffSingle0 = aux.erEff0
        let z0SingleF = aux[.z0]

        let erEffOF = erEffO
        let erEffO0 = self.erEffO0

        let q11 = 0.893 * (1.0 - 0.3 / (1.0 + 0.7 * (er - 1.0)))
        let q12 = 2.121 * (pow(fn / 20.0, 4.91) / (1.0 + q11 * pow(fn / 20.0, 4.91))) * exp(-2.87 * g)
            * pow(g, 0.902)
        let q13 = 1.0 + 0.038 * pow(er / 8.0, 5.1)
        let q14 = 1.0 + 1.203 * pow(er / 15.0, 4.0) / (1.0 + pow(er / 15.0, 4.0))
        let q15 = 1.887 * exp(-1.5 * pow(g, 0.84)) * pow(g, q14)
            / (1.0 + 0.41 * pow(fn / 15.0, 3.0) * pow(u, 2.0 / q13) / (0.125 + pow(u, 1.626 / q13)))
        let q16 = (1.0 + 9.0 / (1.0 + 0.403 * sq(er - 1.0))) * q15
        let q17 = 0.394 * (1.0 - exp(-1.47 * pow(u / 7.0, 0.672))) * (1.0 - exp(-4.25 * pow(fn / 20.0, 1.87)))
        let q18 = 0.61 * (1.0 - exp(-2.13 * pow(u / 8.0, 1.593))) / (1.0 + 6.544 * pow(g, 4.17))
        let q19 = 0.21 * g * g * g * g
            / ((1.0 + 0.18 * pow(g, 4.9)) * (1.0 + 0.1 * u * u) * (1.0 + pow(fn / 24.0, 3.0)))
        let q20 = (0.09 + 1.0 / (1.0 + 0.1 * pow(er - 1, 2.7))) * q19
        let q21 = abs(1.0 - 42.54 * pow(g, 0.133) * exp(-0.812 * g) * pow(u, 2.5) / (1.0 + 0.033 * pow(u, 2.5)))

        let re = pow(fn / 28.843, 12)
        let qe = 0.016 + pow(0.0514 * er * q21, 4.524)
        let pe = 4.766 * exp(-3.228 * pow(u, 0.641))
        let de = 5.086 * qe * (re / (0.3838 + 0.386 * qe)) * (exp(-22.2 * pow(u, 1.92)) / (1.0 + 1.2992 * re))
            * (pow(er - 1.0, 6.0) / (1.0 + 10 * pow(er - 1.0, 6.0)))
        let ce = 1.0 + 1.275 * (1.0 - exp(-0.004625 * pe * pow(er, 1.674) * pow(fn / 18.365, 2.745))) - q12 + q16
            - q17 + q18 + q20

        let r1 = 0.03891 * pow(er, 1.4)
        let r2 = 0.267 * pow(u, 7.0)
        let r7 = 1.206 - 0.3144 * exp(-r1) * (1.0 - exp(-r2))
        let r10 = 0.00044 * pow(er, 2.136) + 0.0184
        var tmpf = pow(fn / 19.47, 6.0)
        let r11 = tmpf / (1.0 + 0.0962 * tmpf)
        let r12 = 1.0 / (1.0 + 0.00245 * u * u)
        let r15 = 0.707 * r10 * pow(fn / 12.3, 1.097)
        let r16 = 1.0 + 0.0503 * er * er * r11 * (1.0 - exp(-pow(u / 15.0, 6.0)))
        let q0 = r7 * (1.0 - 1.1241 * (r12 / r16) * exp(-0.026 * pow(fn, 1.15656) - r15))

        // the even mode's impedance at the frequency
        self[.z0E] = z0e0 * pow(0.9408 * pow(erEffSingleF, ce) - 0.9603, q0)
            / pow((0.9408 - de) * pow(erEffSingle0, ce) - 0.9603, q0)

        let q29 = 15.16 / (1.0 + 0.196 * sq(er - 1.0))
        tmpf = pow(er - 1.0, 3.0)
        let q28 = 0.149 * tmpf / (94.5 + 0.038 * tmpf)
        tmpf = pow(er - 1.0, 1.5)
        let q27 = 0.4 * pow(g, 0.84) * (1.0 + 2.5 * tmpf / (5.0 + tmpf))
        tmpf = pow((er - 1.0) / 13.0, 12.0)
        let q26 = 30.0 - 22.2 * (tmpf / (1.0 + 3.0 * tmpf)) - q29
        tmpf = (er - 1.0) * (er - 1.0)
        let q25 = (0.3 * fn * fn / (10.0 + fn * fn)) * (1.0 + 2.333 * tmpf / (5.0 + tmpf))
        let q24 = 2.506 * q28 * pow(u, 0.894) * pow((1.0 + 1.3 * u) * fn / 99.25, 4.29) / (3.575 + pow(u, 0.894))
        let q23 = 1.0 + 0.005 * fn * q27 / ((1.0 + 0.812 * pow(fn / 15.0, 1.9)) * (1.0 + 0.025 * u * u))
        let q22 = 0.925 * pow(fn / q26, 1.536) / (1.0 + 0.3 * pow(fn / 30.0, 1.536))

        // the odd mode's impedance at the frequency
        self[.z0O] = z0SingleF
            + (z0o0 * pow(erEffOF / erEffO0, q22) - z0SingleF * q23)
            / (1.0 + q24 + pow(0.46 * g, 2.2) * q25)
    }

    /// syn_err_fun: what the first guess' Newton's method brings to nothing
    func synErrFun(_ f1: inout Double, _ f2: inout Double, _ sh: Double, _ wh: Double, _ er: Double, _ whse: Double,
                   _ whso: Double) {
        let g = cosh(0.5 * Double.pi * sh)
        let he = cosh(Double.pi * wh + 0.5 * Double.pi * sh)

        f1 = (2.0 / Double.pi) * acosh((2.0 * he - g + 1.0) / (g + 1.0))
        f2 = (2.0 / Double.pi) * acosh((2.0 * he - g - 1.0) / (g - 1.0))
        if er <= 6.0 {
            f2 += (4.0 / (Double.pi * (1.0 + er / 2.0))) * acosh(1.0 + 2.0 * wh / sh)
        } else {
            f2 += (1.0 / Double.pi) * acosh(1.0 + 2.0 * wh / sh)
        }
        f1 -= whse
        f2 -= whso
    }

    /// synth_width: the width and the gap for the impedances and er, by Akhtarzad's and Hinton's design equations;
    /// false where its Newton's method does not get there (where KiCad's goes on without end)
    func synthWidth() -> Bool {
        var f1 = 0.0, f2 = 0.0, ft1 = 0.0, ft2 = 0.0
        var j11, j12, j21, j22, dsh, dwh, err: Double
        let eps = 1e-04
        let er = self[.epsilonR]

        var z0 = self[.z0E] / 2.0
        // Wheeler's formula for a single microstrip
        var a = exp(z0 * (er + 1.0).squareRoot() / 42.4) - 1.0
        let whse = 8.0 * (a * ((7.0 + 4.0 / er) / 11.0) + ((1.0 + 1.0 / er) / 0.81)).squareRoot() / a

        z0 = self[.z0O] / 2.0
        a = exp(z0 * (er + 1.0).squareRoot() / 42.4) - 1.0
        let whso = 8.0 * (a * ((7.0 + 4.0 / er) / 11.0) + ((1.0 + 1.0 / er) / 0.81)).squareRoot() / a

        let ce = cosh(0.5 * Double.pi * whse)
        let co = cosh(0.5 * Double.pi * whso)
        // first guesses at s/h and w/h
        var sh = (2.0 / Double.pi) * acosh((ce + co - 2.0) / (co - ce))
        var wh = acosh((ce * co - 1.0) / (co - ce)) / Double.pi - sh / 2.0

        self[.physS] = sh * self[.h]
        self[.physWidth] = wh * self[.h]

        synErrFun(&f1, &f2, sh, wh, er, whse, whso)

        // a rather crude Newton-Raphson: the estimate of w/h is often quite far from the true value
        var rounds = 0
        repeat {
            synErrFun(&ft1, &ft2, sh + eps, wh, er, whse, whso)
            j11 = (ft1 - f1) / eps
            j21 = (ft2 - f2) / eps
            synErrFun(&ft1, &ft2, sh, wh + eps, er, whse, whso)
            j12 = (ft1 - f1) / eps
            j22 = (ft2 - f2) / eps

            dsh = (-f1 * j22 + f2 * j12) / (j11 * j22 - j21 * j12)
            dwh = (-f2 * j11 + f1 * j21) / (j11 * j22 - j21 * j12)
            sh += dsh
            wh += dwh

            synErrFun(&f1, &f2, sh, wh, er, whse, whso)
            err = (f1 * f1 + f2 * f2).squareRoot()
            rounds += 1
            if rounds >= Self.synthWidthRounds { return false }
        } while err > 1e-04

        self[.physS] = sh * self[.h]
        self[.physWidth] = wh * self[.h]
        return true
    }

    /// syn_fun: the impedances' errors at a gap and a width
    func synFun(_ f1: inout Double, _ f2: inout Double, _ sh: Double, _ wh: Double, _ z0e: Double, _ z0o: Double) {
        self[.physS] = sh * self[.h]
        self[.physWidth] = wh * self[.h]
        analyse()
        f1 = self[.z0E] - z0e
        f2 = self[.z0O] - z0o
    }
}

// MARK: - Stripline

/// A stripline (STRIPLINE): a track of physWidth by t in a dielectric of epsilonR between two planes h apart,
/// striplineA below the top one
public final class Stripline: TranslineCalculation {
    var unitPropDelay = 0.0

    public override func analyse() {
        self[.skinDepth] = skinDepth()
        self[.epsilonEff] = self[.epsilonR]     // no dispersion

        var ac1 = 0.0, ac2 = 0.0
        let t = self[.t]
        let a = self[.striplineA]
        let h = self[.h]
        // (the first line's impedance first, as KiCad's compiler evaluates the sum)
        let z1 = lineImpedance(2.0 * a + t, &ac1)
        let z2 = lineImpedance(2.0 * (h - a) - t, &ac2)
        self[.z0] = 2.0 / (1.0 / z1 + 1.0 / z2)
        self[.lossConductor] = self[.physLen] * (ac1 + ac2)
        self[.lossDielectric] = TC.log2dB * self[.physLen] * (Double.pi / TC.c0)
            * self[.frequency] * self[.epsilonR].squareRoot()
            * self[.tanD]
        self[.angL] = 2.0 * Double.pi * self[.physLen] * self[.epsilonR].squareRoot()
            * self[.frequency] / TC.c0
        unitPropDelay = Self.unitPropagationDelay(self[.epsilonEff])
    }

    @discardableResult
    public override func synthesize(_ options: TranslineSynthesis = .standard) -> Bool {
        minimiseZ0Error1D(.physWidth, .z0)
    }

    private func results(analysis: Bool) -> [TranslineParameter: TranslineResult] {
        var out: [TranslineParameter: TranslineResult] = [:]
        out[.epsilonEff] = TranslineResult(self[.epsilonEff])
        out[.unitPropDelay] = TranslineResult(unitPropDelay)
        out[.lossConductor] = TranslineResult(self[.lossConductor])
        out[.lossDielectric] = TranslineResult(self[.lossDielectric])
        out[.skinDepth] = TranslineResult(self[.skinDepth])

        let z0 = self[.z0], angL = self[.angL], l = self[.physLen], w = self[.physWidth]
        let z0Invalid = !z0.isFinite || z0 < 0
        let angLInvalid = !angL.isFinite || angL < 0
        let lInvalid = !l.isFinite || l < 0
        let wInvalid = !w.isFinite || w <= 0
        let invalid = self[.striplineA] + self[.t] >= self[.h]
        let geometry: TranslineStatus = invalid ? .warning : .ok
        if analysis {
            out[.angL] = TranslineResult(angL, angLInvalid ? .error : .ok)
            out[.physLen] = TranslineResult(l, lInvalid ? .warning : .ok)
            out[.physWidth] = TranslineResult(w, wInvalid ? .warning : .ok)
            // (KiCad sets the impedance's result twice, the second time by the geometry alone)
            out[.z0] = TranslineResult(z0, geometry)
        } else {
            out[.z0] = TranslineResult(z0, z0Invalid ? .warning : .ok)
            out[.angL] = TranslineResult(angL, angLInvalid ? .warning : .ok)
            out[.physLen] = TranslineResult(l, lInvalid ? .error : .ok)
            out[.physWidth] = TranslineResult(w, wInvalid || invalid ? .error : .ok)
        }
        out[.striplineA] = TranslineResult(self[.striplineA], geometry)
        out[.t] = TranslineResult(self[.t], geometry)
        out[.h] = TranslineResult(self[.h], geometry)
        return out
    }

    public override func analysisResults() -> [TranslineParameter: TranslineResult] { results(analysis: true) }
    public override func synthesisResults() -> [TranslineParameter: TranslineResult] { results(analysis: false) }

    /// lineImpedance: the impedance of a symmetric stripline `height` high, and its conductor loss, dB/m
    func lineImpedance(_ height: Double, _ ac: inout Double) -> Double {
        var zl: Double
        let hmt = height - self[.t]
        ac = (self[.frequency] / self[.sigma] / 17.2).squareRoot()

        if self[.physWidth] / hmt >= 0.35 {
            zl = self[.physWidth]
                + (2.0 * height * log((2.0 * height - self[.t]) / hmt)
                    - self[.t] * log(height * height / hmt / hmt - 1.0))
                / Double.pi
            zl = TC.zf0 * hmt / self[.epsilonR].squareRoot() / 4.0 / zl

            ac *= 2.02e-6 * self[.epsilonR] * zl / hmt
            ac *= 1.0 + 2.0 * self[.physWidth] / hmt
                + (height + self[.t]) / hmt / Double.pi
                * log(2.0 * height / self[.t] - 1.0)
        } else {
            var tdw = self[.t] / self[.physWidth]
            if self[.t] / self[.physWidth] > 1.0 { tdw = self[.physWidth] / self[.t] }
            var de = 1.0 + tdw / Double.pi * (1.0 + log(4.0 * Double.pi / tdw)) + 0.236 * pow(tdw, 1.65)
            if self[.t] / self[.physWidth] > 1.0 {
                de *= self[.t] / 2.0
            } else {
                de *= self[.physWidth] / 2.0
            }
            zl = TC.zf0 / 2.0 / Double.pi / self[.epsilonR].squareRoot() * log(4.0 * height / Double.pi / de)

            ac *= 0.01141 / zl / de
            ac *= de / height + 0.5 + tdw / 2.0 / Double.pi + 0.5 / Double.pi * log(4.0 * Double.pi / tdw) + 0.1947 * pow(tdw, 0.65)
                - 0.0767 * pow(tdw, 1.65)
        }
        return zl
    }
}

// MARK: - Coupled striplines

/// Two edge-coupled striplines (COUPLED_STRIPLINE), by Cohn's equations: tracks of physWidth by t, physS apart,
/// midway between two planes h apart
public final class CoupledStripline: TranslineCalculation {
    /// The fringing capacitance from one edge to ground of a strip of no thickness, and of a single strip of its
    /// thickness
    var cf0 = 0.0, cfth = 0.0
    /// The impedance of a single strip of no thickness, and of its thickness
    var z0wh0 = 0.0, z0whth = 0.0
    /// The even and odd mode impedances of coupled strips of no thickness
    var z0ewh0sh = 0.0, z0owh0sh = 0.0
    var eEffE = 0.0, eEffO = 0.0
    var angL = 0.0
    var unitPropDelayE = 0.0, unitPropDelayO = 0.0
    let single = Stripline()

    public override func analyse() {
        self[.skinDepth] = skinDepth()
        let w = self[.physWidth]
        let t = self[.t]
        let s = self[.physS]
        let h = self[.h]
        let er = self[.epsilonR]

        calcZeroThicknessCoupledImpedances(h, w, s, er)
        if t == 0.0 {
            self[.z0E] = z0ewh0sh
            self[.z0O] = z0owh0sh
        } else {
            calcSingleStripImpedances()
            calcFringeCapacitances(h, t, er)
            calcZ0EvenMode()
            calcZ0OddMode(t, s)
        }
        calcDielectrics()
    }

    @discardableResult
    public override func synthesize(_ options: TranslineSynthesis = .standard) -> Bool {
        if options == .fixWidth { return minimiseZ0Error1D(.physS, .z0O, recalculateLength: false) }
        if options == .fixSpacing { return minimiseZ0Error1D(.physWidth, .z0O, recalculateLength: false) }

        // (this synthesis is modified from wcalc's)
        var ze0 = 0.0, zo0 = 0.0
        let h = self[.h]
        let er = self[.epsilonR]
        let z0eTarget = self[.z0E]
        let z0oTarget = self[.z0O]
        // the impedance and the coupling
        let z0 = (z0eTarget * z0oTarget).squareRoot()
        let k = (z0eTarget - z0oTarget) / (z0eTarget + z0oTarget)
        let maxiters = 50

        // a first guess (one for coupled microstrips, not coupled striplines)
        let ai = [1, -0.301, 3.209, -27.282, 56.609, -37.746]
        let bi = [0.020, -0.623, 17.192, -68.946, 104.740, -16.148]
        let ci = [0.002, -0.347, 7.171, -36.910, 76.132, -51.616]

        let aw = exp(z0 * (er + 1.0).squareRoot() / 42.4) - 1.0
        let f1 = 8.0 * (aw * (7.0 + 4.0 / er) / 11.0 + (1.0 + 1.0 / er) / 0.81).squareRoot() / aw
        var f2 = 0.0, f3 = 0.0
        for i in 0...5 { f2 = f2 + ai[i] * pow(k, Double(i)) }
        for i in 0...5 { f3 = f3 + (bi[i] - ci[i] * (9.6 - er)) * pow((0.6 - k), Double(i)) }

        var w = h * abs(f1 * f2)
        var s = h * abs(f1 * f3)
        var iters = 0
        var done = false
        let delta = TC.unitMil * 1e-5
        let cval = 1e-12 * z0eTarget * z0oTarget

        while !done && iters < maxiters {
            iters += 1
            self[.physWidth] = w
            self[.physS] = s
            analyse()

            ze0 = self[.z0E]
            zo0 = self[.z0O]
            let err = sq(ze0 - z0eTarget) + sq(zo0 - z0oTarget)
            if err < cval {
                done = true
            } else {
                // the Jacobian, approximately
                self[.physWidth] = w + delta
                self[.physS] = s
                analyse()
                let ze1 = self[.z0E]
                let zo1 = self[.z0O]

                self[.physWidth] = w
                self[.physS] = s + delta
                analyse()
                let ze2 = self[.z0E]
                let zo2 = self[.z0O]

                let dedw = (ze1 - ze0) / delta
                let dodw = (zo1 - zo0) / delta
                let deds = (ze2 - ze0) / delta
                let dods = (zo2 - zo0) / delta
                let d = dedw * dods - deds * dodw

                // the new solution, changed by no more than a tenth at a time
                var dw = -1.0 * ((ze0 - z0eTarget) * dods - (zo0 - z0oTarget) * deds) / d
                if abs(dw) > 0.1 * w { dw = dw > 0.0 ? 0.1 * w : -0.1 * w }
                w = abs(w + dw)

                var ds = ((ze0 - z0eTarget) * dodw - (zo0 - z0oTarget) * dedw) / d
                if abs(ds) > 0.1 * s { ds = ds > 0.0 ? 0.1 * s : -0.1 * s }
                s = abs(s + ds)
            }
        }
        if !done { return false }

        self[.physWidth] = w
        self[.physS] = s
        analyse()
        self[.z0E] = z0eTarget
        self[.z0O] = z0oTarget
        return true
    }

    private func results(warnInputs: Bool) -> [TranslineParameter: TranslineResult] {
        var out: [TranslineParameter: TranslineResult] = [:]
        out[.epsilonEffEven] = TranslineResult(eEffE)
        out[.epsilonEffOdd] = TranslineResult(eEffO)
        out[.unitPropDelayEven] = TranslineResult(unitPropDelayE)
        out[.unitPropDelayOdd] = TranslineResult(unitPropDelayO)
        out[.skinDepth] = TranslineResult(self[.skinDepth])

        let z0E = self[.z0E], z0O = self[.z0O], zDiff = self[.zDiff]
        let w = self[.physWidth], l = self[.physLen], s = self[.physS]
        let given: TranslineStatus = warnInputs ? .warning : .error
        let found: TranslineStatus = warnInputs ? .error : .warning
        out[.z0E] = TranslineResult(z0E, !z0E.isFinite || z0E <= 0 ? found : .ok)
        out[.z0O] = TranslineResult(z0O, !z0O.isFinite || z0O <= 0 ? found : .ok)
        out[.zDiff] = TranslineResult(zDiff, !zDiff.isFinite || zDiff <= 0 ? found : .ok)
        out[.angL] = TranslineResult(angL, !angL.isFinite || angL < 0 ? found : .ok)
        out[.physWidth] = TranslineResult(w, !w.isFinite || w <= 0 ? given : .ok)
        out[.physLen] = TranslineResult(l, !l.isFinite || l < 0 ? given : .ok)
        out[.physS] = TranslineResult(s, !s.isFinite || s <= 0 ? given : .ok)
        return out
    }

    public override func analysisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: true) }
    public override func synthesisResults() -> [TranslineParameter: TranslineResult] { results(warnInputs: false) }

    func calcFringeCapacitances(_ h: Double, _ t: Double, _ er: Double) {
        cfth = (TC.e0 * er / Double.pi)
            * ((2.0 / (1.0 - t / h)) * log((1.0 / (1.0 - t / h)) + 1.0)
                - (1.0 / (1.0 - t / h) - 1.0) * log((1.0 / sq(1.0 - t / h)) - 1.0))
        cf0 = (TC.e0 * er / Double.pi) * 2.0 * log(2.0)
    }

    func calcZeroThicknessCoupledImpedances(_ h: Double, _ w: Double, _ s: Double, _ er: Double) {
        let ke = tanh(Double.pi * w / (2.0 * h)) * tanh(Double.pi * (w + s) / (2.0 * h))
        let ko = tanh(Double.pi * w / (2.0 * h)) * Self.coth(Double.pi * (w + s) / (2.0 * h))
        let kep = (1 - sq(ke)).squareRoot()
        let kop = (1 - sq(ko)).squareRoot()
        z0ewh0sh = (TC.zf0 / (4.0 * er.squareRoot()))
            * (Self.ellipticIntegral(kep).k / Self.ellipticIntegral(ke).k)
        z0owh0sh = (TC.zf0 / (4.0 * er.squareRoot()))
            * (Self.ellipticIntegral(kop).k / Self.ellipticIntegral(ko).k)
    }

    func calcSingleStripImpedances() {
        let er = self[.epsilonR]
        let h = self[.h]
        let w = self[.physWidth]
        // a single strip of the thickness
        z0whth = calcZ0SymmetricStripline()
        // a single strip of no thickness
        let k = Self.sech(Double.pi * w / (2.0 * h))
        let kp = tanh(Double.pi * w / (2.0 * h))
        z0wh0 = (TC.zf0 / (4.0 * er.squareRoot())) * (Self.ellipticIntegral(k).k / Self.ellipticIntegral(kp).k)
    }

    func calcZ0EvenMode() {
        let ze = 1.0 / ((1.0 / z0whth) - (cfth / cf0) * ((1.0 / z0wh0) - (1.0 / z0ewh0sh)))
        self[.z0E] = ze
    }

    func calcZ0OddMode(_ t: Double, _ s: Double) {
        let zo1 = 1.0 / ((1.0 / z0whth) + (cfth / cf0) * ((1.0 / z0owh0sh) - (1.0 / z0wh0)))
        let zo2 = 1.0
            / ((1.0 / z0owh0sh) + ((1.0 / z0whth) - (1.0 / z0wh0))
                - (2.0 / TC.zf0) * (cfth / TC.e0 - cf0 / TC.e0) + (2.0 * t) / (TC.zf0 * s))
        let zo = s / t >= 5.0 ? zo1 : zo2
        self[.z0O] = zo
        self[.zDiff] = 2.0 * zo
    }

    /// calcDielectrics: the dielectric taken as homogeneous round the strips, both modes of its permittivity
    func calcDielectrics() {
        let er = self[.epsilonR]
        eEffE = er
        eEffO = er
        let delay = Self.unitPropagationDelay(er)
        unitPropDelayE = delay
        unitPropDelayO = delay
        let v = TC.c0 / er.squareRoot()
        let lambdaG = v / self[.frequency]
        angL = 2.0 * Double.pi * self[.physLen] / lambdaG
    }

    func calcZ0SymmetricStripline() -> Double {
        single[.epsilonR] = self[.epsilonR]
        single[.t] = self[.t]
        single[.striplineA] = self[.h] / 2.0
        single[.h] = self[.h]
        single[.physLen] = self[.physLen]
        single[.frequency] = self[.frequency]
        single[.tanD] = 0.0
        single[.physWidth] = self[.physWidth]
        single[.angL] = 0
        single[.sigma] = self[.sigma]
        single[.muRC] = self[.muRC]
        single.analyse()
        return single[.z0]
    }
}

// MARK: - Coplanar waveguides

/// A coplanar waveguide (COPLANAR), or one over a ground plane (GROUNDEDCOPLANAR): a track of physWidth by t, a gap
/// of physS to the ground either side, on a substrate of epsilonR, h high. KiCad's PCB Calculator's own class, on
/// its older base (TRANSLINE): `prepare` is its getProperties.
public final class Coplanar: TranslineCalculation {
    /// Whether the substrate's back is metal (a grounded coplanar waveguide)
    public let backMetal: Bool
    var unitPropDelay = 0.0

    public init(backMetal: Bool) {
        self.backMetal = backMetal
        super.init()
        self[.muRC] = 1.0
    }

    /// TRANSLINE::getProperties: the conductivity of the resistivity, the effective permittivity 1, the skin depth
    public func prepare() {
        self[.sigma] = 1.0 / self[.rho]
        self[.epsilonEff] = 1.0
        self[.skinDepth] = skinDepth()
    }

    /// calcAnalyze
    public override func analyse() {
        self[.skinDepth] = skinDepth()

        // the quasi-static constants
        var q3 = 0.0, qz: Double, er0 = 0.0
        var zlFactor: Double
        let w = self[.physWidth], s = self[.physS], h = self[.h]

        let k1 = w / (w + s + s)
        let kk1 = Self.ellipticIntegral(k1).k
        let kpk1 = Self.ellipticIntegral((1 - k1 * k1).squareRoot()).k
        let q1 = kk1 / kpk1

        if backMetal {
            let k3 = tanh((Double.pi / 4) * (w / h))
                / tanh((Double.pi / 4) * (w + s + s) / h)
            q3 = Self.ellipticIntegral(k3).k / Self.ellipticIntegral((1 - k3 * k3).squareRoot()).k
            qz = 1 / (q1 + q3)
            er0 = 1 + q3 * qz * (self[.epsilonR] - 1)
            zlFactor = TC.zf0 / 2 * qz
        } else {
            let k2 = sinh((Double.pi / 4) * (w / h))
                / sinh((Double.pi / 4) * (w + s + s) / h)
            let q2 = Self.ellipticIntegral(k2).k / Self.ellipticIntegral((1 - k2 * k2).squareRoot()).k
            er0 = 1 + (self[.epsilonR] - 1) / 2 * q2 / q1
            zlFactor = TC.zf0 / 4 / q1
        }

        // the strip's thickness
        if self[.t] > 0 {
            let d = (self[.t] * 1.25 / Double.pi)
                * (1 + log(4 * Double.pi * w / self[.t]))
            let se = s - d
            let we = w + d
            // k1 changed accordingly
            let ke = we / (we + se + se)
            let qe = Self.ellipticIntegral(ke).k / Self.ellipticIntegral((1 - ke * ke).squareRoot()).k
            if backMetal {
                qz = 1 / (qe + q3)
                er0 = 1 + q3 * qz * (self[.epsilonR] - 1)
                zlFactor = TC.zf0 / 2 * qz
            } else {
                zlFactor = TC.zf0 / 4 / qe
            }
            // and er0
            er0 = er0
                - (0.7 * (er0 - 1) * self[.t] / s)
                / (q1 + (0.7 * self[.t] / s))
        }

        let srEr = self[.epsilonR].squareRoot()
        let srEr0 = er0.squareRoot()

        // the TE0 mode's cut-off frequency
        let fte = (TC.c0 / 4) / (h * (self[.epsilonR] - 1).squareRoot())

        // the dispersion factor G
        let p = log(w / h)
        let u = 0.54 - (0.64 - 0.015 * p) * p
        let v = 0.43 - (0.86 - 0.54 * p) * p
        let g = exp(u * log(w / s) + v)

        // the losses' constant factors
        var ac = 0.0
        if self[.t] > 0 {
            // Ghione's equations
            let n = (1 - k1) * 8 * Double.pi / (self[.t] * (1 + k1))
            let a = w / 2
            let b = a + s
            ac = (Double.pi + log(n * a)) / a + (Double.pi + log(n * b)) / b
        }
        let acFactor = ac / (4 * TC.zf0 * kk1 * kpk1 * (1 - k1 * k1))
        let adFactor = (self[.epsilonR] / (self[.epsilonR] - 1))
            * self[.tanD] * Double.pi / TC.c0

        var srErF = srEr0
        // the dispersion added to er0
        srErF += (srEr - srEr0) / (1 + g * pow(self[.frequency] / fte, -1.8))

        // the strip's losses only (none by radiation)
        self[.lossConductor] =
            20.0 / log(10.0) * self[.physLen] * acFactor * srEr0
            * (Double.pi * TC.mu0 * self[.frequency] / self[.sigma]).squareRoot()
        self[.lossDielectric] = 20.0 / log(10.0) * self[.physLen] * adFactor
            * self[.frequency] * (srErF * srErF - 1)
            / srErF
        self[.angL] = 2.0 * Double.pi * self[.physLen] * srErF
            * self[.frequency] / TC.c0
        self[.epsilonEff] = srErF * srErF
        self[.z0] = zlFactor / srErF
        unitPropDelay = Self.unitPropagationDelay(self[.epsilonEff])
    }

    /// calcSynthesize: the width (`fixSpacing`, or `standard`) or the gap (`fixWidth`) for the impedance, by
    /// TRANSLINE::minimizeZ0Error1D
    @discardableResult
    public override func synthesize(_ options: TranslineSynthesis = .standard) -> Bool {
        minimizeZ0Error1D(options == .fixWidth ? .physS : .physWidth)
    }

    /// TRANSLINE::minimizeZ0Error1D: as the newer base's, but of a hundred rounds, and always with the length the
    /// electrical length asks
    func minimizeZ0Error1D(_ optimise: TranslineParameter) -> Bool {
        if !self[.z0].isFinite {
            self[optimise] = .nan
            return false
        }
        if !self[optimise].isFinite || self[optimise] == 0 { self[optimise] = 0.001 }

        let z0Dest = self[.z0]
        let anglDest = self[.angL]
        var iteration = 0
        analyse()
        var z0Current = self[.z0]
        var error = abs(z0Dest - z0Current)

        while error > 0.000001 {
            iteration += 1
            let increment = self[optimise] / 100.0
            self[optimise] += increment
            analyse()
            let z0Result = self[.z0]
            var slope = (z0Result - z0Current) / increment
            slope = (z0Dest - z0Current) / slope - increment
            self[optimise] += slope
            if self[optimise] <= 0.0 { self[optimise] = increment }
            analyse()
            z0Current = self[.z0]
            error = abs(z0Dest - z0Current)
            if iteration > 100 { break }
        }

        self[.z0] = z0Dest
        self[.angL] = anglDest
        self[.physLen] = TC.c0 / self[.frequency]
            / self[.epsilonEff].squareRoot() * self[.angL]
            / 2.0 / Double.pi
        analyse()

        self[.z0] = z0Dest
        self[.angL] = anglDest
        self[.physLen] = TC.c0 / self[.frequency]
            / self[.epsilonEff].squareRoot() * self[.angL]
            / 2.0 / Double.pi
        return error <= 0.000001
    }
}
