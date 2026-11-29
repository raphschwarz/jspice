import Foundation

/// A diode as SPICE models it (ngspice's level 1, from `diotemp.c` and `dioload.c`), with the parameters of a `.model`
/// card: the junction's current with its emission coefficient, reverse breakdown matched to IBV at BV with its own
/// emission coefficient, high-injection knees, a series resistance on an internal node, the depletion and diffusion
/// charges, and the temperature; and, where a card has them, the sidewall's current and capacitance (JSW, NS, CJP, PHP,
/// MJSW, FCS, for the perimeter PJ), the recombination current (ISR, NR), the tunnelling currents (JTUN, JTUNSW, NTUN,
/// XTITUN, KEG) and the temperature coefficients of BV, RS, TT and M (TCV, TRS1, TRS2, TTT1, TTT2, TM1, TM2). Diodes,
/// Zener diodes and LEDs are all this; a Zener's card has BV, an LED's its colour's saturation current. Not modelled:
/// self-heating, the other temperature equations (TLEV and TLEVC other than 0), and level 3's metal and polysilicon
/// capacitances.
final class SpiceDiode {
    // (a class: the model is read at every Newton-Raphson iteration, and copying its values each time cost more than
    // what they give; its parameters are never changed once made)

    /// The last evaluation, for the simulator to bypass the next where the junction has not moved (see
    /// `Simulator.bypassesDevices`): the junction voltage (nan: none yet), its current and slope, and its charge and
    /// capacitance
    var lastVoltage = Double.nan, lastCurrent = 0.0, lastConductance = 0.0, lastCharge = 0.0, lastCapacitance = 0.0

    var saturation = 1e-14, emission = 1.0
    var rs = 0.0
    /// Breakdown voltage at temperature, matched to IBV (0: no breakdown), and its emission coefficient
    var breakdown = 0.0, breakdownEmission = 1.0
    var kneeForward = 0.0, kneeReverse = 0.0
    var tt = 0.0
    var cj0 = 0.0, vj = 1.0, m = 0.5, fcv = 0.5, f1 = 0.0, f2 = 1.0, f3 = 1.0
    var kf = 0.0, af = 1.0
    var vt = Simulator.thermalVoltage
    /// Whether the card has any of the currents below (see `fullCurrent`): at their defaults they cost nothing
    var extras = false
    /// The sidewall's saturation current at temperature, for the diode's whole perimeter, and its emission coefficient
    /// times the thermal voltage (0: the sidewall's current is the junction's, their saturation currents added)
    var sidewallSaturation = 0.0, sidewallVte = 0.0
    /// The recombination current's saturation current and its emission coefficient times the thermal voltage
    var recombination = 0.0, recombinationVte = 1.0
    /// The tunnelling currents' saturation currents (the junction's and the sidewall's) and their emission
    /// coefficient times the thermal voltage
    var tunnel = 0.0, tunnelSidewall = 0.0, tunnelVte = 1.0
    /// The sidewall's depletion capacitance at zero bias, its potential and grading, and its straight continuation
    var cjsw = 0.0, vjsw = 1.0, mjsw = 0.33, fcvSidewall = 0.5, f2Sidewall = 1.0, f3Sidewall = 1.0
    /// The forward voltage above which SPICE limits Newton-Raphson's steps
    var critical = 0.0
    /// The same for the breakdown's own exponential, past the breakdown voltage. SPICE limits there with the forward
    /// one; with a breakdown emission far below the junction's (a shunt reference's sharp knee) that lets a step from
    /// a high-resistance feed overshoot by dozens of its e-folds, more than Newton-Raphson's iterations can come back
    /// from, so a breakdown sharper than the junction is limited by its own (the same as SPICE's otherwise)
    var breakdownCritical = 0.0

    var hasSeriesNode: Bool { rs > 0 }
    var hasCharges: Bool { cj0 > 0 || tt > 0 || cjsw > 0 }
    var vte: Double { emission * vt }

    /// The internal node a diode with these parameters has
    static func internalNodes(_ element: Element) -> Int { element[param: "rs"] > 0 ? 1 : 0 }

    init() {}

    /// The card of `element` (a diode, Zener diode or LED) at `kelvin`, where the thermal voltage is `vt`
    init(_ element: Element, kelvin: Double, vt: Double) {
        func p(_ key: String) -> Double {
            let value = element[param: key]
            return value.isFinite ? value : 0
        }
        self.vt = vt
        emission = max(p("emission"), 0.01)
        var nominalSaturation = max(p("saturationCurrent"), 1e-30)
        if element.kind == .led && p("saturationCurrent") <= 0 {
            // from the colour: the forward voltage at 10 mA (fitted at the nominal temperature)
            let color = LEDColor(rawValue: Int(Simulator.choice(p("color"), 0...4))) ?? .red
            nominalSaturation = 0.01 / exp(color.forwardVoltage / (emission * Simulator.thermalVoltage))
        }
        let tnom = Simulator.nominalKelvin
        let ratio = kelvin / tnom
        // (the temperature coefficients' polynomials are 1 at their defaults, whatever the temperature)
        let dt = kelvin - tnom
        saturation = nominalSaturation * exp((ratio - 1) * p("eg") / (emission * vt) + p("xti") / emission * log(ratio))
        rs = max(p("rs"), 0) * (1 + p("trs1") * dt + p("trs2") * dt * dt)
        kneeForward = max(p("ikf"), 0)
        kneeReverse = max(p("ikr"), 0)
        tt = max(p("tt"), 0) * (1 + p("ttt1") * dt + p("ttt2") * dt * dt)
        kf = max(p("kf"), 0)
        af = p("af")
        // the sidewall's, recombination and tunnelling saturation currents at temperature (diotemp.c): the sidewall's
        // with its own emission coefficient, 1 unless given
        let ns = p("ns") > 0 ? p("ns") : 1
        sidewallSaturation = max(p("isw"), 0) * exp((ratio - 1) * p("eg") / (ns * vt) + p("xti") / ns * log(ratio))
        sidewallVte = p("ns") > 0 ? p("ns") * vt : 0
        let nr = max(p("nr"), 0.01)
        recombination = max(p("isr"), 0) * exp((ratio - 1) * p("eg") / (nr * vt) + p("xti") / nr * log(ratio))
        recombinationVte = nr * vt
        let ntun = max(p("ntun"), 0.01)
        let tunnelFactor = exp((ratio - 1) * p("keg") * p("eg") / (ntun * vt) + p("xtitun") / ntun * log(ratio))
        tunnel = max(p("jtun"), 0) * tunnelFactor
        tunnelSidewall = max(p("jtunsw"), 0) * tunnelFactor
        tunnelVte = ntun * vt
        extras = sidewallSaturation > 0 || recombination > 0 || tunnel > 0 || tunnelSidewall > 0

        // depletion capacitance and potential at temperature, as for a transistor's junctions
        let boltzmann = 1.38064852e-23, charge = 1.6021766208e-19, reference = 300.15
        func pbfact(_ t: Double, _ thermal: Double) -> Double {
            let egfet = 1.16 - (7.02e-4 * t * t) / (t + 1108)
            let arg = -egfet / (2 * boltzmann * t) + 1.1150877 / (boltzmann * (reference + reference))
            return -2 * thermal * (1.5 * log(t / reference) + charge * arg)
        }
        // (the grading coefficient at temperature, limited to 0.9 as ngspice limits it)
        m = min(max(p("m"), 0) * (1 + p("tm1") * dt + p("tm2") * dt * dt), 0.9)
        let fc = min(max(p("fc"), 0), 0.9999)
        cj0 = max(p("cj0"), 0)
        vj = max(p("vj"), 0.01)
        mjsw = min(max(p("mjsw"), 0), 0.9999)
        let fcs = min(max(p("fcs"), 0), 0.9999)
        cjsw = max(p("cjsw"), 0)
        vjsw = max(p("vjsw"), 0.01)
        if kelvin != tnom {
            let fact1 = tnom / reference, fact2 = kelvin / reference
            let pbo = (vj - pbfact(tnom, Simulator.thermalVoltage)) / fact1
            let gmaold = (vj - pbo) / pbo
            cj0 /= 1 + m * (400e-6 * (tnom - reference) - gmaold)
            vj = pbfact(kelvin, vt) + fact2 * pbo
            let gmanew = (vj - pbo) / pbo
            cj0 *= 1 + m * (400e-6 * (kelvin - reference) - gmanew)
            // and the sidewall's
            let pboSW = (vjsw - pbfact(tnom, Simulator.thermalVoltage)) / fact1
            let gmaSWold = (vjsw - pboSW) / pboSW
            cjsw /= 1 + mjsw * (400e-6 * (tnom - reference) - gmaSWold)
            vjsw = pbfact(kelvin, vt) + fact2 * pboSW
            let gmaSWnew = (vjsw - pboSW) / pboSW
            cjsw *= 1 + mjsw * (400e-6 * (kelvin - reference) - gmaSWnew)
        }
        // (the potentials limited so that FC times them is at most 1 V)
        if fc * vj > 1 { vj = 1 / fc }
        if fcs * vjsw > 1 { vjsw = 1 / fcs }
        let xfc = log(1 - fc)
        fcv = fc * vj
        f1 = vj * (1 - exp((1 - m) * xfc)) / (1 - m)
        f2 = exp((1 + m) * xfc)
        f3 = 1 - fc * (1 + m)
        fcvSidewall = fcs * vjsw
        f2Sidewall = exp((1 + mjsw) * log(1 - fcs))
        f3Sidewall = 1 - fcs * (1 + mjsw)
        critical = vte * log(vte / (sqrt(2) * saturation))

        // breakdown: the voltage where the reverse current, ideal part included, is IBV
        breakdownEmission = p("nbv") > 0 ? p("nbv") : emission
        var bv = abs(p(element.kind == .zener ? "breakdown" : "bv"))
        // (at temperature: down TCV volts a kelvin; a breakdown stays one)
        if bv > 0 && p("tcv") != 0 { bv = max(bv - p("tcv") * dt, 1e-9) }
        if bv > 0 {
            let current = max(p("ibv"), 1e-30)
            let nbvt = breakdownEmission * vt
            var xbv = bv
            if current >= saturation * bv / vt {
                xbv = bv - nbvt * log(1 + current / saturation)
                for _ in 0..<25 {
                    xbv = bv - nbvt * log(current / saturation + 1 - xbv / vt)
                    let matched = saturation * (exp((bv - xbv) / nbvt) - 1 + xbv / vt)
                    if abs(matched - current) <= 1e-9 * current { break }
                }
            }
            breakdown = xbv
        }
        let nbvt = breakdownEmission * vt
        breakdownCritical = breakdownEmission < emission ? nbvt * log(nbvt / (sqrt(2) * saturation)) : critical
    }

    /// The junction's current at `vd` (anode to cathode, inside the series resistance) and its slope, with SPICE's gmin
    /// across it
    func current(_ vd: Double, gmin: Double) -> (current: Double, conductance: Double) {
        if extras { return fullCurrent(vd, gmin: gmin) }
        let vte = self.vte
        var cd: Double, gd: Double
        if vd >= -3 * vte {
            let e = exp(min(vd / vte, 700))
            cd = saturation * (e - 1)
            gd = saturation * e / vte
        } else if breakdown == 0 || vd >= -breakdown {
            var arg = 3 * vte / (vd * M_E)
            arg = arg * arg * arg
            cd = -saturation * (1 + arg)
            gd = saturation * 3 * arg / vd
        } else {
            let nbvt = breakdownEmission * vt
            let e = exp(min(-(breakdown + vd) / nbvt, 700))
            cd = -saturation * e
            gd = saturation * e / nbvt
        }
        // high injection, forward and reverse
        if vd >= -3 * vte {
            if kneeForward > 0 && cd > 1e-18 {
                let root = (cd / kneeForward).squareRoot()
                gd = ((1 + root) * gd - cd * gd / (2 * root * kneeForward)) / (1 + 2 * root + cd / kneeForward)
                cd /= 1 + root
            }
        } else if kneeReverse > 0 && cd < -1e-18 {
            let root = (cd / -kneeReverse).squareRoot()
            gd = ((1 + root) * gd + cd * gd / (2 * root * kneeReverse)) / (1 + 2 * root - cd / kneeReverse)
            cd /= 1 + root
        }
        return (cd + gmin * vd, gd + gmin)
    }

    /// `current` for a card with a sidewall, recombination or tunnelling current (dioload.c): the sidewall's current
    /// with its own emission coefficient (or the junction's, their saturation currents added), the junction's with the
    /// recombination current beside it in the forward region (shaped by the depletion region's width), the tunnelling
    /// currents, which rise with the reverse voltage, and the high-injection knees on their sum
    private func fullCurrent(_ vd: Double, gmin: Double) -> (current: Double, conductance: Double) {
        let vte = self.vte
        let nbvt = breakdownEmission * vt
        var csat = saturation
        var cdsw = 0.0, gdsw = 0.0
        if sidewallSaturation > 0 {
            if sidewallVte > 0 {
                let vtesw = sidewallVte
                if vd >= -3 * vtesw {
                    let e = exp(min(vd / vtesw, 700))
                    cdsw = sidewallSaturation * (e - 1)
                    gdsw = sidewallSaturation * e / vtesw
                } else if breakdown == 0 || vd >= -breakdown {
                    var arg = 3 * vtesw / (vd * M_E)
                    arg = arg * arg * arg
                    cdsw = -sidewallSaturation * (1 + arg)
                    gdsw = sidewallSaturation * 3 * arg / vd
                } else {
                    let e = exp(min(-(breakdown + vd) / nbvt, 700))
                    cdsw = -sidewallSaturation * e
                    gdsw = sidewallSaturation * e / nbvt
                }
            } else {
                csat += sidewallSaturation
            }
        }
        var cdb: Double, gdb: Double
        if vd >= -3 * vte {
            let e = exp(min(vd / vte, 700))
            cdb = csat * (e - 1)
            gdb = csat * e / vte
            if recombination > 0 {
                let er = exp(min(vd / recombinationVte, 700))
                var cdr = recombination * (er - 1)
                var gdr = recombination * er / recombinationVte
                let t1 = pow(1 - vd / vj, 2) + 0.005
                let generation = pow(t1, m / 2)
                let slope = -m * (1 - vd / vj) * pow(t1, m / 2 - 1)
                // (as ngspice has it: the current shaped first, and the shaped current in the slope's second term)
                cdr = cdr * generation
                gdr = gdr * generation + cdr * slope
                cdb += cdr
                gdb += gdr
            }
        } else if breakdown == 0 || vd >= -breakdown {
            var arg = 3 * vte / (vd * M_E)
            arg = arg * arg * arg
            cdb = -csat * (1 + arg)
            gdb = csat * 3 * arg / vd
        } else {
            let e = exp(min(-(breakdown + vd) / nbvt, 700))
            cdb = -csat * e
            gdb = csat * e / nbvt
        }
        if tunnelSidewall > 0 {
            let e = exp(min(-vd / tunnelVte, 700))
            cdsw -= tunnelSidewall * (e - 1)
            gdsw += tunnelSidewall * e / tunnelVte
        }
        if tunnel > 0 {
            let e = exp(min(-vd / tunnelVte, 700))
            cdb -= tunnel * (e - 1)
            gdb += tunnel * e / tunnelVte
        }
        var cd = cdb + cdsw, gd = gdb + gdsw
        if vd >= -3 * vte {
            if kneeForward > 0 && cd > 1e-18 {
                let root = (cd / kneeForward).squareRoot()
                gd = ((1 + root) * gd - cd * gd / (2 * root * kneeForward)) / (1 + 2 * root + cd / kneeForward)
                cd /= 1 + root
            }
        } else if kneeReverse > 0 && cd < -1e-18 {
            let root = (cd / -kneeReverse).squareRoot()
            gd = ((1 + root) * gd + cd * gd / (2 * root * kneeReverse)) / (1 + 2 * root - cd / kneeReverse)
            cd /= 1 + root
        }
        return (cd + gmin * vd, gd + gmin)
    }

    /// The charge at `vd` and its slope: the depletion charge, the sidewall's, and the diffusion charge TT times the
    /// current
    func charge(_ vd: Double, current: (current: Double, conductance: Double)) -> (charge: Double, capacitance: Double) {
        var q = tt * current.current, cap = tt * current.conductance
        if cj0 > 0 {
            if vd < fcv {
                let arg = 1 - vd / vj
                let sarg = exp(-m * log(arg))
                q += vj * cj0 * (1 - arg * sarg) / (1 - m)
                cap += cj0 * sarg
            } else {
                let cjf2 = cj0 / f2
                q += cj0 * f1 + cjf2 * (f3 * (vd - fcv) + m / (vj + vj) * (vd * vd - fcv * fcv))
                cap += cjf2 * (f3 + m * vd / vj)
            }
        }
        if cjsw > 0 {
            let sidewall = sidewallCharge(vd)
            q += sidewall.charge
            cap += sidewall.capacitance
        }
        return (q, cap)
    }

    /// The sidewall's depletion charge at `vd` and its capacitance (kept out of `charge`, which every diode runs)
    @inline(never) private func sidewallCharge(_ vd: Double) -> (charge: Double, capacitance: Double) {
        if vd < fcvSidewall {
            let arg = 1 - vd / vjsw
            let sarg = exp(-mjsw * log(arg))
            return (vjsw * cjsw * (1 - arg * sarg) / (1 - mjsw), cjsw * sarg)
        }
        // (with the junction's F1, as ngspice has it)
        let cjf2 = cjsw / f2Sidewall
        return (cjsw * f1 + cjf2 * (f3Sidewall * (vd - fcvSidewall) + mjsw / (vjsw + vjsw) * (vd * vd - fcvSidewall * fcvSidewall)),
                cjf2 * (f3Sidewall + mjsw * vd / vjsw))
    }

    /// Newton-Raphson's step at the junction limited as SPICE limits it: in breakdown about the breakdown voltage
    func limit(_ new: Double, old: Double, _ limitJunction: (Double, Double, Double, Double) -> Double) -> Double {
        let nbvt = breakdownEmission * vt
        if breakdown > 0 && new < min(0, -breakdown + 10 * nbvt) {
            let reverse = limitJunction(-(new + breakdown), -(old + breakdown), nbvt, breakdownCritical)
            return -(reverse + breakdown)
        }
        return limitJunction(new, old, vte, critical)
    }

    /// The SPICE names of the card's parameters and the keys JSpice keeps them under (a Zener's BV is its breakdown)
    static func card(_ kind: ElementKind) -> [(spice: String, key: String)] {
        [("IS", "saturationCurrent"), ("N", "emission"), ("RS", "rs"), ("CJO", "cj0"), ("VJ", "vj"), ("M", "m"),
         ("FC", "fc"), ("TT", "tt"), ("BV", kind == .zener ? "breakdown" : "bv"), ("IBV", "ibv"), ("NBV", "nbv"),
         ("IKF", "ikf"), ("IKR", "ikr"), ("EG", "eg"), ("XTI", "xti"), ("KF", "kf"), ("AF", "af"),
         ("JSW", "isw"), ("NS", "ns"), ("ISR", "isr"), ("NR", "nr"), ("JTUN", "jtun"), ("JTUNSW", "jtunsw"), ("NTUN", "ntun"),
         ("XTITUN", "xtitun"), ("KEG", "keg"), ("CJP", "cjsw"), ("PHP", "vjsw"), ("MJSW", "mjsw"), ("FCS", "fcs"),
         ("TCV", "tcv"), ("TRS1", "trs1"), ("TRS2", "trs2"), ("TTT1", "ttt1"), ("TTT2", "ttt2"), ("TM1", "tm1"), ("TM2", "tm2")]
    }
    /// Other spellings ngspice accepts
    static let aliases = ["CJ0": "CJO", "CJ": "CJO", "PB": "VJ", "MJ": "M", "JS": "IS", "CJSW": "CJP", "TRS": "TRS1", "IK": "IKF",
                          "IB": "IBV", "TREF": "TNOM", "ISW": "JSW"]
    /// The card's parameters that are per unit of the diode's perimeter (the instance's PJ, or the model's): a diode
    /// without one has no sidewall
    static let perimeter: Set<String> = ["JSW", "CJP", "JTUNSW"]
    /// Parameters a card can have that JSpice leaves out, with the value that makes no difference
    static let ignored: [String: Double] = ["TNOM": 27, "AREA": 1, "LEVEL": 1, "PJ": 0, "TLEV": 0, "TLEVC": 0, "CTA": 0, "CTC": 0,
                                            "CTP": 0, "TPB": 0, "TVJ": 0, "TPHP": 0, "RTH0": 0]

    /// A `.model` card's parameters as JSpice's for `kind`, and what it leaves out: SPICE's defaults where JSpice's
    /// differ (a drawn diode has a small capacitance)
    static func parameters(fromCard card: [String: Double], kind: ElementKind) -> (params: [String: Double], ignored: [String]) {
        var spice: [String: Double] = [:]
        for (name, value) in card { spice[aliases[name] ?? name] = value }
        var params: [String: Double] = ["saturationCurrent": 1e-14, "emission": 1, "cj0": 0, "ibv": 1e-3]
        for (name, key) in Self.card(kind) {
            guard let value = spice[name] else { continue }
            params[key] = name == "BV" ? abs(value) : value
        }
        let known = Set(Self.card(kind).map(\.spice))
        let left = spice.filter { !known.contains($0.key) && Self.ignored[$0.key] != $0.value }.map(\.key).sorted()
        return (params, left)
    }

    /// A diode's parameters (`value` reads them) as the body of a `.model` card
    static func cardText(_ value: (String) -> Double, kind: ElementKind) -> String {
        var words: [String] = []
        let specs = kind.params
        for (name, key) in Self.card(kind) {
            var v = value(key)
            if name == "IS" && kind == .led && v <= 0 {
                let color = LEDColor(rawValue: Int(Simulator.choice(value("color"), 0...4))) ?? .red
                v = 0.01 / exp(color.forwardVoltage / (max(value("emission"), 0.01) * Simulator.thermalVoltage))
            }
            let standard: Double = ["saturationCurrent": 1e-14, "emission": 1, "cj0": 0, "ibv": 1e-3][key]
                ?? specs.first { $0.key == key }?.defaultValue ?? 0
            // a breakdown voltage is written whenever there is one (SPICE's default is none; 0 is none here)
            if name == "BV" {
                if v > 0 { words.append("BV=\(String(format: "%.6g", v))") }
                continue
            }
            if name == "IS" || name == "N" || v != standard { words.append("\(name)=\(String(format: "%.6g", v))") }
        }
        // (the sidewall's parameters are for the whole perimeter: a perimeter of 1, without which ngspice has no sidewall)
        if ["isw", "cjsw", "jtunsw"].contains(where: { value($0) > 0 }) { words.append("PJ=1") }
        return words.joined(separator: " ")
    }
}
