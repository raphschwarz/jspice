import Foundation

/// A MOSFET as SPICE models it: ngspice's level 1 (Shichman-Hodges), level 2 (Grove-Frohman) and level 3
/// (semi-empirical), with the parameters of a `.model` card. Its equations are ngspice's (`mos1temp.c` and `mos1load.c`,
/// and their level 2 and 3 counterparts; the channel currents of levels 2 and 3 are in SpiceMOSFETLevels.swift): the
/// channel current in both directions, drain and source resistances on internal nodes, the bulk junctions with their
/// bottom and sidewall depletion charges, Meyer's gate capacitances with the overlap capacitances, and the temperature.
/// `crosscheck.py` checks it.
///
/// A drawn MOSFET has three terminals: its bulk is tied to its source, as a discrete MOSFET's is, which gives it the
/// body diode from source to drain; with `bulk` set, the bulk is a fourth terminal. A drawn MOSFET is set by its
/// threshold and its beta (KP W / L); a card's process parameters (TOX, NSUB, U0, LD, CJ, CJSW, JS…) are worked out into
/// JSpice's with the transistor's W, L, areas and perimeters when it is read (see `parameters(fromCard:)`), as ngspice
/// works them out at the nominal temperature.
final class SpiceMOSFET {
    // (a class: the model is read at every Newton-Raphson iteration, and copying its values each time cost more than
    // what they give; it is never changed once made)

    /// 1 for N-channel, −1 for P-channel: the voltages in the transistor's own polarity are this times the circuit's
    var type = 1.0
    /// Parameters as worked out at the circuit's temperature: beta (KP W / Leff), the surface potential, the built-in
    /// voltage and the threshold (ngspice's tPhi, tVbi and tVto, the threshold as a card gives it, negative for a PMOS)
    var beta = 0.02, lambda = 0.0, gamma = 0.0
    var phi = 0.6, vbi = 0.0, vto = 1.5
    var rd = 0.0, rs = 0.0
    var saturation = 1e-14
    /// The bulk junctions' zero-bias capacitances and potential, and their straight continuation above FC times it
    var cbd = 0.0, cbs = 0.0, mj = 0.5, pb = 0.8, depCap = 0.4
    var f2d = 0.0, f3d = 0.0, f4d = 0.0, f2s = 0.0, f3s = 0.0, f4s = 0.0
    /// The overlap capacitances and the gate oxide's capacitance (Meyer's model), each the transistor's whole
    var cgso = 0.0, cgdo = 0.0, cgbo = 0.0, cox = 0.0
    var kf = 0.0, af = 1.0
    var vt = Simulator.thermalVoltage
    /// The bulk junction voltage above which SPICE limits Newton-Raphson's steps
    var critical = 0.0
    /// The model's level: 1 (Shichman-Hodges), 2 (Grove-Frohman) or 3 (semi-empirical)
    var level = 1
    /// Whether the bulk is a terminal of its own (the fourth) rather than the source
    var hasBulkTerminal = false
    /// The bulk-source junction's saturation current (`saturation` is the bulk-drain junction's): the same unless a
    /// card's JS and the two areas give each its own
    var saturationSource = 1e-14
    /// The bulk junctions' sidewall capacitances at zero bias and their grading
    var cbdsw = 0.0, cbssw = 0.0, mjsw = 0.5
    /// For levels 2 and 3: the effective channel length and width (m), the oxide's capacitance per area, the surface
    /// mobility (cm²/Vs) as the card gives it and at temperature, the substrate's doping (1/cm³) and the depletion
    /// width's coefficient it gives, the junction depth, the lateral diffusion, the carriers' greatest drift velocity,
    /// the fast surface states' density (1/cm²) and the narrow-channel factor
    var length = 1e-4, width = 1e-4, coxFactor = 0.0, u0 = 600.0, surfaceMobility = 600.0
    var nsub = 0.0, xd = 0.0, xj = 0.0, ld = 0.0, vmax = 0.0, nfs = 0.0, narrowFactor = 0.0
    /// Level 2's mobility degradation (critical field, V/cm, and its exponent) and channel charge coefficient
    var ucrit = 1e4, uexp = 0.0, neff = 1.0
    /// Level 3's mobility modulation, static feedback, saturation field factor and ALPHA (from the doping)
    var theta = 0.0, eta = 0.0, kappa = 0.2, alpha = 0.0
    /// Where the channel turned on at the last evaluation (levels 2 and 3), for limiting Newton-Raphson's steps as
    /// ngspice does from the iteration before
    var lastVon = 0.0

    /// What flicker noise KF |Id|^AF / f is over (mos1noi.c): the gate's width times its effective length times the
    /// square of the oxide's capacitance per area. JSpice keeps the gate's whole capacitance (`cox`, a card's for a
    /// transistor of 1 m by 1 m), whose square that is; a card without TOX is taken to have 100 nm of oxide.
    var flickerScale: Double {
        let perArea = cox > 0 ? cox : 3.9 * 8.854214871e-12 / 1e-7
        return perArea * perArea
    }

    var hasDrainNode: Bool { rd > 0 }
    var hasSourceNode: Bool { rs > 0 }
    var hasBulkCharges: Bool { cbd > 0 || cbs > 0 || cbdsw > 0 || cbssw > 0 }
    var hasGateCharges: Bool { cgso > 0 || cgdo > 0 || cgbo > 0 || cox > 0 }
    @inline(__always) var hasCharges: Bool { hasBulkCharges || hasGateCharges }

    /// The internal nodes a MOSFET with these parameters has
    static func internalNodes(_ element: Element) -> Int {
        (element[param: "rd"] > 0 ? 1 : 0) + (element[param: "rs"] > 0 ? 1 : 0)
    }

    /// The transistor at an operating point, in its own polarity: the bulk junctions' currents and the channel's
    struct Currents {
        /// Bulk to source and bulk to drain, with their slopes
        var cbs = 0.0, gbs = 0.0, cbd = 0.0, gbd = 0.0
        /// 1 with the drain above the source, −1 with the source above (the two swapped)
        var mode = 1.0
        /// The channel's current (from the terminal acting as drain to the one acting as source) and its slopes in the
        /// gate, drain and bulk voltages, and where it turns on and saturates
        var cdrain = 0.0, gm = 0.0, gds = 0.0, gmbs = 0.0
        var von = 0.0, vdsat = 0.0
    }

    /// Half of Meyer's gate capacitances at an operating point (SPICE averages each step's two ends)
    struct Meyer {
        var gs = 0.0, gd = 0.0, gb = 0.0
    }

    init() {}

    /// The card of `element` (an NMOS or PMOS) at `kelvin`, where the thermal voltage is `vt`
    init(_ element: Element, kelvin: Double, vt: Double) {
        func p(_ key: String) -> Double {
            let value = element[param: key]
            return value.isFinite ? value : 0
        }
        type = element.kind == .pmos ? -1 : 1
        self.vt = vt
        let tnom = Simulator.nominalKelvin, vtnom = Simulator.thermalVoltage
        let boltzmann = 1.38064852e-23, charge = 1.6021766208e-19, reference = 300.15
        func egfet(_ t: Double) -> Double { 1.16 - (7.02e-4 * t * t) / (t + 1108) }
        func pbfact(_ t: Double, _ thermal: Double) -> Double {
            let arg = -egfet(t) / (2 * boltzmann * t) + 1.1150877 / (boltzmann * (reference + reference))
            return -2 * thermal * (1.5 * log(t / reference) + charge * arg)
        }
        let nominalVto = type * p("threshold")
        let nominalPhi = max(p("phi"), 0.01)
        gamma = max(p("gamma"), 0)
        lambda = max(p("lambda"), 0)
        rd = max(p("rd"), 0)
        rs = max(p("rs"), 0)
        kf = max(p("kf"), 0)
        af = p("af")

        // at temperature (mos1temp.c)
        let ratio = kelvin / tnom
        let fact1 = tnom / reference, fact2 = kelvin / reference
        let pbfact1 = pbfact(tnom, vtnom), pbfactT = pbfact(kelvin, vt)
        let eg1 = egfet(tnom), eg = egfet(kelvin)
        beta = max(p("beta"), 1e-12) / (ratio * ratio.squareRoot())
        let phio = (nominalPhi - pbfact1) / fact1
        phi = fact2 * phio + pbfactT
        vbi = nominalVto - type * gamma * nominalPhi.squareRoot() + 0.5 * (eg1 - eg) + type * 0.5 * (phi - nominalPhi)
        vto = vbi + type * gamma * phi.squareRoot()
        saturation = max(p("saturationCurrent"), 1e-30) * exp(-eg / vt + eg1 / vtnom)
        saturationSource = p("saturationCurrentS") > 0 ? p("saturationCurrentS") * exp(-eg / vt + eg1 / vtnom) : saturation
        level = min(max(Int(p("level").rounded()), 1), 3)
        hasBulkTerminal = p("bulk") >= 0.5

        let nominalPb = max(p("pb"), 0.01)
        mj = min(max(p("mj"), 0), 0.99)
        let pbo = (nominalPb - pbfact1) / fact1
        let gmaold = (nominalPb - pbo) / pbo
        pb = fact2 * pbo + pbfactT
        let gmanew = (pb - pbo) / pbo
        let capfact = (1 + mj * (4e-4 * (kelvin - reference) - gmanew)) / (1 + mj * (4e-4 * (tnom - reference) - gmaold))
        cbd = max(p("cbd"), 0) * capfact
        cbs = max(p("cbs"), 0) * capfact
        // the sidewalls, with their own grading (at the bottom's potential, as ngspice has them)
        mjsw = min(max(p("mjsw"), 0), 0.99)
        let capfactSW = (1 + mjsw * (4e-4 * (kelvin - reference) - gmanew)) / (1 + mjsw * (4e-4 * (tnom - reference) - gmaold))
        cbdsw = max(p("cbdsw"), 0) * capfactSW
        cbssw = max(p("cbssw"), 0) * capfactSW
        let fc = min(max(p("fc"), 0), 0.95)
        depCap = fc * pb
        let arg = 1 - fc
        let sarg = exp(-mj * log(arg))
        let sargsw = exp(-mjsw * log(arg))
        // (a sidewall's terms are nothing at all where there is none: the sums are the bottom's own)
        f2d = cbd * (1 - fc * (1 + mj)) * sarg / arg + cbdsw * (1 - fc * (1 + mjsw)) * sargsw / arg
        f3d = cbd * mj * sarg / arg / pb + cbdsw * mjsw * sargsw / arg / pb
        f4d = cbd * pb * (1 - arg * sarg) / (1 - mj) + cbdsw * pb * (1 - arg * sargsw) / (1 - mjsw) - f3d / 2 * depCap * depCap - depCap * f2d
        f2s = cbs * (1 - fc * (1 + mj)) * sarg / arg + cbssw * (1 - fc * (1 + mjsw)) * sargsw / arg
        f3s = cbs * mj * sarg / arg / pb + cbssw * mjsw * sargsw / arg / pb
        f4s = cbs * pb * (1 - arg * sarg) / (1 - mj) + cbssw * pb * (1 - arg * sargsw) / (1 - mjsw) - f3s / 2 * depCap * depCap - depCap * f2s
        cgso = max(p("cgs"), 0)
        cgdo = max(p("cgd"), 0)
        cgbo = max(p("cgb"), 0)
        cox = max(p("cox"), 0)
        critical = vt * log(vt / (sqrt(2) * saturation))
        guard level > 1 else { return }
        // levels 2 and 3 (mos2temp.c, mos3temp.c): the channel's size, a 100 nm oxide where the card gives none, and
        // what the substrate's doping gives
        length = p("l") > 0 ? p("l") : 1e-4
        width = p("w") > 0 ? p("w") : 1e-4
        if cox <= 0 { cox = 3.9 * 8.854214871e-12 / 1e-7 * length * width }
        coxFactor = cox / (length * width)
        u0 = p("u0") > 0 ? p("u0") : 600
        surfaceMobility = u0 / (ratio * ratio.squareRoot())
        nsub = max(p("nsub"), 0)
        alpha = nsub > 0 ? (Self.silicon + Self.silicon) / (Self.electron * nsub * 1e6) : 0
        xd = alpha.squareRoot()
        xj = max(p("xj"), 0)
        ld = max(p("ld"), 0)
        vmax = max(p("vmax"), 0)
        nfs = max(p("nfs"), 0)
        narrowFactor = level == 2 ? p("delta") : p("delta") * 0.5 * Double.pi * Self.silicon / coxFactor
        ucrit = p("ucrit")
        uexp = p("uexp")
        neff = p("neff") > 0 ? p("neff") : 1
        theta = p("theta")
        eta = p("eta")
        kappa = p("kappa")
    }

    /// Where the channel turns on with `vbs` (or `vbd`, in inverse mode) across the bulk junction it is measured from
    func von(bulk vb: Double) -> Double {
        if level != 1 { return lastVon }
        let sarg = vb <= 0 ? (phi - vb).squareRoot() : max(0, phi.squareRoot() - vb / (2 * phi.squareRoot()))
        return type * vbi + gamma * sarg
    }

    /// The bulk junctions' and the channel's currents at `vgs`, `vds` and `vbs` (in the transistor's polarity, from the
    /// gate, internal drain and bulk to the internal source), with SPICE's gmin across each junction
    func currents(vgs: Double, vds: Double, vbs: Double, gmin: Double) -> Currents {
        var r = Currents()
        let vbd = vbs - vds, vgd = vgs - vds
        @inline(__always) func junction(_ v: Double, _ saturation: Double) -> (Double, Double) {
            if v <= -3 * vt {
                // (level 3 continues a reverse-biased junction's current with SPICE's cubic; levels 1 and 2 hold it)
                guard level == 3 else { return (gmin * v - saturation, gmin) }
                var arg = 3 * vt / (v * M_E)
                arg = arg * arg * arg
                return (-saturation * (1 + arg) + gmin * v, saturation * 3 * arg / v + gmin)
            }
            let e = exp(min(709, v / vt))
            return (saturation * (e - 1) + gmin * v, saturation * e / vt + gmin)
        }
        (r.cbs, r.gbs) = junction(vbs, saturationSource)
        (r.cbd, r.gbd) = junction(vbd, saturation)
        r.mode = vds >= 0 ? 1 : -1
        if level != 1 {
            if level == 2 {
                channel2(vgs: vgs, vds: vds, vbs: vbs, &r)
            } else {
                channel3(vgs: vgs, vds: vds, vbs: vbs, &r)
            }
            lastVon = r.von
            return r
        }
        let vb = r.mode > 0 ? vbs : vbd
        let sarg = vb <= 0 ? (phi - vb).squareRoot() : max(0, phi.squareRoot() - vb / (2 * phi.squareRoot()))
        r.von = type * vbi + gamma * sarg
        let vgst = (r.mode > 0 ? vgs : vgd) - r.von
        r.vdsat = max(vgst, 0)
        let arg = sarg <= 0 ? 0 : gamma / (sarg + sarg)
        guard vgst > 0 else { return r }
        let v = vds * r.mode
        let betap = beta * (1 + lambda * v)
        if vgst <= v {
            // saturation
            r.cdrain = betap * vgst * vgst * 0.5
            r.gm = betap * vgst
            r.gds = lambda * beta * vgst * vgst * 0.5
        } else {
            // linear region
            r.cdrain = betap * v * (vgst - 0.5 * v)
            r.gm = betap * v
            r.gds = betap * (vgst - v) + lambda * beta * v * (vgst - 0.5 * v)
        }
        r.gmbs = r.gm * arg
        return r
    }

    /// The bulk-drain and bulk-source depletion charges at `vbd` and `vbs`, and their capacitances
    func bulkCharges(vbd: Double, vbs: Double) -> (qbd: Double, capbd: Double, qbs: Double, capbs: Double) {
        func depletion(_ v: Double, _ cz: Double, _ czsw: Double, _ f2: Double, _ f3: Double, _ f4: Double) -> (Double, Double) {
            guard cz > 0 || czsw > 0 else { return (0, 0) }
            if v < depCap {
                let arg = 1 - v / pb
                let sarg = mj == 0.5 ? 1 / arg.squareRoot() : exp(-mj * log(arg))
                if czsw == 0 { return (pb * cz * (1 - arg * sarg) / (1 - mj), cz * sarg) }
                let sargsw = mjsw == mj ? sarg : mjsw == 0.5 ? 1 / arg.squareRoot() : exp(-mjsw * log(arg))
                return (pb * (cz * (1 - arg * sarg) / (1 - mj) + czsw * (1 - arg * sargsw) / (1 - mjsw)), cz * sarg + czsw * sargsw)
            }
            return (f4 + v * (f2 + v * f3 / 2), f2 + v * f3)
        }
        let (qbd, capbd) = depletion(vbd, cbd, cbdsw, f2d, f3d, f4d)
        let (qbs, capbs) = depletion(vbs, cbs, cbssw, f2s, f3s, f4s)
        return (qbd, capbd, qbs, capbs)
    }

    /// Half of Meyer's gate-source, gate-drain and gate-bulk capacitances (ngspice's DEVqmeyer) at an operating point;
    /// with the drain and source swapped in inverse mode
    func meyer(vgs: Double, vgd: Double, _ r: Currents) -> Meyer {
        guard cox > 0 else { return Meyer() }
        let (vg1, vg2) = r.mode > 0 ? (vgs, vgd) : (vgd, vgs)
        let vgst = vg1 - r.von
        let vdsat = max(r.vdsat, 0.025)
        var m = Meyer()
        var near = 0.0, far = 0.0
        if vgst <= -phi {
            m.gb = cox / 2
        } else if vgst <= -phi / 2 {
            m.gb = -vgst * cox / (2 * phi)
        } else if vgst <= 0 {
            m.gb = -vgst * cox / (2 * phi)
            near = vgst * cox / (1.5 * phi) + cox / 3
            let vds = vg1 - vg2
            if vds < vdsat {
                let vddif = 2 * vdsat - vds, vddif1 = vdsat - vds
                let vddif2 = vddif * vddif
                far = near * (1 - vdsat * vdsat / vddif2)
                near *= 1 - vddif1 * vddif1 / vddif2
            }
        } else {
            let vds = vg1 - vg2
            if vdsat <= vds {
                near = cox / 3
            } else {
                let vddif = 2 * vdsat - vds, vddif1 = vdsat - vds
                let vddif2 = vddif * vddif
                far = cox * (1 - vdsat * vdsat / vddif2) / 3
                near = cox * (1 - vddif1 * vddif1 / vddif2) / 3
            }
        }
        // (DEVqmeyer's values are halves already: cox / 2 accumulated, cox / 3 at the source saturated)
        (m.gs, m.gd) = r.mode > 0 ? (near, far) : (far, near)
        return m
    }

    /// The SPICE names of the card's parameters JSpice keeps as they are, and their keys
    static let card: [(spice: String, key: String)] = [
        ("LAMBDA", "lambda"), ("GAMMA", "gamma"), ("PHI", "phi"), ("RD", "rd"), ("RS", "rs"), ("IS", "saturationCurrent"),
        ("CBD", "cbd"), ("CBS", "cbs"), ("PB", "pb"), ("MJ", "mj"), ("FC", "fc"), ("KF", "kf"), ("AF", "af"),
    ]
    /// Those of levels 2 and 3 kept as they are (JSpice works out the rest of a card: see `parameters(fromCard:)`)
    static let levelCard: [Int: [(spice: String, key: String)]] = [
        2: [("U0", "u0"), ("XJ", "xj"), ("VMAX", "vmax"), ("NFS", "nfs"), ("DELTA", "delta"), ("UCRIT", "ucrit"), ("UEXP", "uexp"),
            ("NEFF", "neff")],
        3: [("U0", "u0"), ("XJ", "xj"), ("VMAX", "vmax"), ("NFS", "nfs"), ("DELTA", "delta"), ("LD", "ld"), ("THETA", "theta"),
            ("ETA", "eta"), ("KAPPA", "kappa")],
    ]
    /// Parameters a card can have that JSpice leaves out, with the value that makes no difference
    static let ignored: [String: Double] = ["TNOM": 27, "TPG": 1, "NSS": 0]
    /// SPICE's values for the parameters whose defaults in JSpice are not SPICE's
    static let spiceDefaults: [String: Double] = ["lambda": 0]

    /// A `.model` card's parameters (by their SPICE names, upper case) as JSpice's for a transistor of width `w` and
    /// length `l` with drain and source areas, perimeters and squares (the instance line's W, L, AD, AS, PD, PS, NRD,
    /// NRS), and what it leaves out. The card's level is kept when it is 1, 2 or 3 (any other is read as level 1); its
    /// process parameters are worked out as ngspice's mos1temp.c, mos2temp.c and mos3temp.c work them out at the nominal
    /// temperature.
    static func parameters(fromCard card: [String: Double], pmos: Bool, w: Double = 1e-4, l: Double = 1e-4,
                           ad: Double = 0, as sourceArea: Double = 0, nrd: Double = 1, nrs: Double = 1,
                           pd: Double = 0, ps: Double = 0)
        -> (params: [String: Double], ignored: [String]) {
        var spice = card
        for (alias, name) in [("VT0", "VTO"), ("UO", "U0"), ("DELVT0", "DELVTO")] {
            if let value = spice[alias], spice[name] == nil { spice[name] = value }
            spice[alias] = nil
        }
        let level = spice["LEVEL"] == 2 ? 2 : spice["LEVEL"] == 3 ? 3 : 1
        let type: Double = pmos ? -1 : 1
        var params = spiceDefaults
        for (name, key) in Self.card + (levelCard[level] ?? []) {
            guard let value = spice[name] else { continue }
            params[key] = value
        }
        // the process parameters at the nominal temperature
        let tnom = Simulator.nominalKelvin, vtnom = Simulator.thermalVoltage
        let eg1 = 1.16 - (7.02e-4 * tnom * tnom) / (tnom + 1108)
        // (level 3 narrows the width and adjusts both by the mask's; levels 1 and 2 only shorten the length)
        let effectiveLength = max(l - 2 * (spice["LD"] ?? 0) + (level == 3 ? spice["XL"] ?? 0 : 0), 1e-12)
        let effectiveWidth = level == 3 ? max(w - 2 * (spice["WD"] ?? 0) + (spice["XW"] ?? 0), 1e-12) : w
        // the intrinsic carrier density the doping is measured against: at 300 K, or for level 3 at the nominal temperature
        var intrinsic = 1.45e16
        if level == 3 {
            intrinsic *= (tnom / 300) * (tnom / 300).squareRoot() * exp(0.5 * eg1 * (1.0 / 300 - 1 / tnom) / (vtnom / tnom))
        }
        var kp = spice["KP"] ?? 2e-5
        var phi = spice["PHI"] ?? 0.6, gamma = spice["GAMMA"] ?? 0, vto = spice["VTO"] ?? 0
        // (levels 2 and 3 take a 100 nm oxide where the card gives none)
        let thickness = spice["TOX"] ?? (level == 1 ? 0 : 1e-7)
        let oxide = thickness > 0 ? 3.9 * 8.854214871e-12 / thickness : 0
        var doping = 0.0
        if oxide > 0 {
            if spice["KP"] == nil { kp = (spice["U0"] ?? 600) * oxide * 1e-4 }
            if let nsub = spice["NSUB"], nsub * 1e6 > intrinsic {
                doping = nsub
                if spice["PHI"] == nil { phi = max(0.1, 2 * vtnom * log(nsub * 1e6 / intrinsic)) }
                let fermis = type * 0.5 * phi
                let tpg = spice["TPG"] ?? 1
                var wkfng = 3.2
                if tpg != 0 { wkfng = 3.25 + 0.5 * eg1 - type * tpg * 0.5 * eg1 }
                let wkfngs = wkfng - (3.25 + 0.5 * eg1 + fermis)
                if spice["GAMMA"] == nil { gamma = (2 * 11.70 * 8.854214871e-12 * 1.6021766208e-19 * nsub * 1e6).squareRoot() / oxide }
                if spice["VTO"] == nil {
                    let vfb = wkfngs - (spice["NSS"] ?? 0) * 1e4 * 1.6021766208e-19 / oxide
                    vto = vfb + type * (gamma * phi.squareRoot() + phi)
                }
            }
        }
        params["phi"] = phi
        params["gamma"] = gamma
        params["threshold"] = type * (vto + (level == 3 ? spice["DELVTO"] ?? 0 : 0))
        params["beta"] = kp * effectiveWidth / effectiveLength
        // (level 1's gate oxide is the card's own; the others' is kept only when the card gives it)
        params["cox"] = spice["TOX"] != nil ? oxide * effectiveWidth * effectiveLength : 0
        params["cgs"] = (spice["CGSO"] ?? 0) * effectiveWidth
        params["cgd"] = (spice["CGDO"] ?? 0) * effectiveWidth
        params["cgb"] = (spice["CGBO"] ?? 0) * effectiveLength
        // flicker noise is over W Leff Cox² (Cox per area): for the gate's whole capacitance, KF times W Leff over its
        // square; without an oxide (level 1: a 100 nm oxide per area, whatever the size), KF over W Leff
        if let kf = spice["KF"] { params["kf"] = oxide > 0 ? kf * effectiveWidth * effectiveLength : kf / (w * effectiveLength) }
        // the bulk junctions from their areas and perimeters, when the card gives them per area and per metre
        if spice["CBD"] == nil, let cj = spice["CJ"] { params["cbd"] = cj * ad }
        if spice["CBS"] == nil, let cj = spice["CJ"] { params["cbs"] = cj * sourceArea }
        if let cjsw = spice["CJSW"] {
            params["cbdsw"] = cjsw * pd
            params["cbssw"] = cjsw * ps
        }
        params["mjsw"] = spice["MJSW"] ?? (level == 1 ? 0.5 : 0.33)
        // (each junction its own saturation current, from the density and its area)
        if let js = spice["JS"], js > 0, ad > 0, sourceArea > 0 {
            params["saturationCurrent"] = js * ad
            if sourceArea != ad { params["saturationCurrentS"] = js * sourceArea }
        }
        // the drain and source resistances, or the sheet's
        if spice["RD"] == nil, let rsh = spice["RSH"], rsh > 0 { params["rd"] = rsh * nrd }
        if spice["RS"] == nil, let rsh = spice["RSH"], rsh > 0 { params["rs"] = rsh * nrs }
        if level > 1 {
            params["level"] = Double(level)
            params["l"] = effectiveLength
            params["w"] = effectiveWidth
            params["nsub"] = doping
            if params["u0"] == nil { params["u0"] = 600 }
            // (level 3 has no LAMBDA)
            if level == 3 { params["lambda"] = 0 }
        }
        var worked: Set<String> = ["VTO", "KP", "TOX", "U0", "NSUB", "TPG", "NSS", "LD", "CGSO", "CGDO", "CGBO", "CJ", "CJSW", "MJSW",
                                   "JS", "RSH", "LEVEL"]
        if level == 3 { worked.formUnion(["XL", "WD", "XW", "DELVTO"]) }
        let known = Set((Self.card + (levelCard[level] ?? [])).map(\.spice)).union(worked)
        var left = spice.filter { !known.contains($0.key) && Self.ignored[$0.key] != $0.value }.map(\.key).sorted()
        if let other = spice["LEVEL"], ![1, 2, 3].contains(other) { left.insert("LEVEL", at: 0) }
        if level == 3 && spice["LAMBDA"] != nil { left.append("LAMBDA") }
        return (params, left)
    }

    /// A MOSFET's parameters (`value` reads them) as the body of a `.model` card. Level 1's is for a transistor with W and
    /// L of 1 m, so that KP is its beta and the overlap and oxide capacitances its own; levels 2 and 3 keep their channel's
    /// size (see `instanceText`). Sidewall capacitances are written as CJSW of 1 F/m for perimeters of their own values,
    /// and a bulk-source junction with its own saturation current as JS of 1 A/m² for areas of the two currents.
    static func cardText(_ value: (String) -> Double, kind: ElementKind) -> String {
        let type: Double = kind == .pmos ? -1 : 1
        let level = min(max(Int(value("level").rounded()), 1), 3)
        let (w, l) = size(value)
        let f = { (v: Double) in String(format: "%.6g", v) }
        var words = ["LEVEL=\(level)", "VTO=\(f(type * value("threshold")))", "KP=\(f(value("beta") * l / w))"]
        let ownSource = value("saturationCurrentS") > 0 && value("saturationCurrentS") != value("saturationCurrent")
        for (name, key) in Self.card {
            let v = value(key)
            let standard = spiceDefaults[key] ?? kind.params.first { $0.key == key }?.defaultValue ?? 0
            if name == "LAMBDA" && level == 3 { continue }
            if name == "IS" && ownSource { continue }
            // (KF is over the gate's area: see `parameters(fromCard:)`)
            if name == "KF" {
                if v != 0 { words.append("KF=\(f(v / (w * l)))") }
                continue
            }
            // (levels 2 and 3 work PHI and GAMMA out from NSUB unless the card gives them)
            if v != standard || name == "LAMBDA" || (level > 1 && (name == "PHI" || name == "GAMMA")) { words.append("\(name)=\(f(v))") }
        }
        if ownSource { words.append("JS=1") }
        for (name, key, over) in [("CGSO", "cgs", w), ("CGDO", "cgd", w), ("CGBO", "cgb", l)] where value(key) > 0 {
            words.append("\(name)=\(f(value(key) / over))")
        }
        if value("cox") > 0 { words.append("TOX=\(f(3.9 * 8.854214871e-12 * w * l / value("cox")))") }
        if value("cbdsw") > 0 || value("cbssw") > 0 { words.append("CJSW=1 MJSW=\(f(value("mjsw")))") }
        if level > 1 {
            for (name, key) in levelCard[level] ?? [] {
                let standard = kind.params.first { $0.key == key }?.defaultValue ?? 0
                if value(key) != standard || name == "U0" { words.append("\(name)=\(f(value(key)))") }
            }
            if value("nsub") > 0 { words.append("NSUB=\(f(value("nsub")))") }
        }
        return words.joined(separator: " ")
    }

    /// The channel's width and length a card is written for: 1 m by 1 m for level 1 (whose card is the transistor's
    /// own totals), the effective ones for levels 2 and 3 (100 µm where none is set, as ngspice's default)
    static func size(_ value: (String) -> Double) -> (w: Double, l: Double) {
        guard value("level").rounded() > 1 else { return (1, 1) }
        return (value("w") > 0 ? value("w") : 1e-4, value("l") > 0 ? value("l") : 1e-4)
    }

    /// The instance line's parameters that go with `cardText`: W and L (L with the lateral diffusion level 3's card
    /// takes off again), the perimeters that carry the sidewall capacitances, and the areas that carry each junction's
    /// saturation current
    static func instanceText(_ value: (String) -> Double) -> String {
        let (w, l) = size(value)
        let f = { (v: Double) in String(format: "%.6g", v) }
        let level = min(max(Int(value("level").rounded()), 1), 3)
        var words = level == 1 ? ["L=1", "W=1"] : ["L=\(f(l + (level == 3 ? 2 * value("ld") : 0)))", "W=\(f(w))"]
        if value("cbdsw") > 0 || value("cbssw") > 0 { words += ["PD=\(f(value("cbdsw")))", "PS=\(f(value("cbssw")))"] }
        if value("saturationCurrentS") > 0 && value("saturationCurrentS") != value("saturationCurrent") {
            words += ["AD=\(f(value("saturationCurrent")))", "AS=\(f(value("saturationCurrentS")))"]
        }
        return words.joined(separator: " ")
    }
}
