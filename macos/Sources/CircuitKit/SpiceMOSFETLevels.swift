import Foundation

/// The channel currents of SPICE's level 2 and level 3 MOSFETs, as ngspice computes them: transliterations of the
/// drain current routines of `mos2load.c` (MOSEQ2: the Grove-Frohman model, with the short- and narrow-channel effects on
/// the threshold, mobility degradation, velocity saturation by Baum's theory, and channel-length modulation) and
/// `mos3load.c` (MOSEQ3: the semi-empirical model, with ETA's static feedback, THETA's mobility modulation, VMAX and
/// KAPPA), both with subthreshold conduction where NFS is given. ngspice is BSD-licensed (Copyright 1985-1990 Regents of
/// the University of California, Thomas L. Quarles; mos3load.c modified 2000 AlansFixes); the names of the variables are
/// kept where they help to follow the original. The bulk junctions, the charges and the temperature are
/// `SpiceMOSFET`'s, shared with level 1. `crosscheck.py` checks both against ngspice.
extension SpiceMOSFET {
    /// The permittivity of silicon (ngspice's EPSSIL) and the elementary charge (CHARGE)
    static let silicon = 11.7 * 8.854214871e-12
    static let electron = 1.6021766208e-19

    /// Level 2's channel current and its slopes at `vgs`, `vds` and `vbs` (in the transistor's polarity), into `r`,
    /// whose mode is set
    func channel2(vgs: Double, vds: Double, vbs: Double, _ r: inout Currents) {
        let vbd = vbs - vds, vgd = vgs - vds
        // (drain and source swapped in inverse mode)
        let lvbs = r.mode > 0 ? vbs : vbd
        let lvds = r.mode * vds
        let lvgs = r.mode > 0 ? vgs : vgd
        let phiMinVbs = phi - lvbs
        var xlamda = lambda
        let oxideCap = cox
        var sphi = 0.0, sphi3 = 0.0
        var sarg1: Double, dsrgdb: Double, d2sdb2: Double
        if lvbs <= 0 {
            sarg1 = phiMinVbs.squareRoot()
            dsrgdb = -0.5 / sarg1
            d2sdb2 = 0.5 * dsrgdb / phiMinVbs
        } else {
            sphi = phi.squareRoot()
            sphi3 = phi * sphi
            sarg1 = sphi / (1 + 0.5 * lvbs / phi)
            let tmp = sarg1 / sphi3
            dsrgdb = -0.5 * sarg1 * tmp
            d2sdb2 = -dsrgdb * tmp
        }
        var barg: Double, dbrgdb: Double, d2bdb2: Double
        if lvbs - lvds <= 0 {
            barg = (phiMinVbs + lvds).squareRoot()
            dbrgdb = -0.5 / barg
            d2bdb2 = 0.5 * dbrgdb / (phiMinVbs + lvds)
        } else {
            sphi = phi.squareRoot()
            sphi3 = phi * sphi
            barg = sphi / (1 + 0.5 * (lvbs - lvds) / phi)
            let tmp = barg / sphi3
            dbrgdb = -0.5 * barg * tmp
            d2bdb2 = -dbrgdb * tmp
        }
        // the threshold voltage: the narrow-channel effect
        let factor = 0.125 * narrowFactor * 2 * Double.pi * Self.silicon / oxideCap * length
        let eta = 1 + factor
        let vbin = vbi * type + factor * phiMinVbs
        var gamasd: Double, gammad: Double, dgddvb: Double
        var dgdvds = 0.0, dgddb2 = 0.0
        if gamma > 0 || nsub > 0 {
            let xwd = xd * barg, xws = xd * sarg1
            // the short-channel effect
            var argss = 0.0, argsd = 0.0, dbargs = 0.0, dbargd = 0.0
            var args = 0.0, argd = 0.0, argxs = 0.0, argxd = 0.0
            if xj > 0 {
                var tmp = 2 / xj
                argxs = 1 + xws * tmp
                argxd = 1 + xwd * tmp
                args = argxs.squareRoot()
                argd = argxd.squareRoot()
                tmp = 0.5 * xj / length
                argss = tmp * (args - 1)
                argsd = tmp * (argd - 1)
            }
            gamasd = gamma * (1 - argss - argsd)
            let dbxwd = xd * dbrgdb, dbxws = xd * dsrgdb
            if xj > 0 {
                let tmp = 0.5 / length
                dbargs = tmp * dbxws / args
                dbargd = tmp * dbxwd / argd
                let dasdb2 = -xd * (d2sdb2 + dsrgdb * dsrgdb * xd / (xj * argxs)) / (length * args)
                let daddb2 = -xd * (d2bdb2 + dbrgdb * dbrgdb * xd / (xj * argxd)) / (length * argd)
                dgddb2 = -0.5 * gamma * (dasdb2 + daddb2)
            }
            dgddvb = -gamma * (dbargs + dbargd)
            if xj > 0 {
                let ddxwd = -dbxwd
                dgdvds = -gamma * 0.5 * ddxwd / (length * argd)
            }
        } else {
            gamasd = gamma
            dgddvb = 0
        }
        gammad = gamasd
        var von = vbin + gamasd * sarg1
        let vth = von
        var vdsat = 0.0
        var xn = 0.0, argg = 0.0
        var cdrain = 0.0, gm = 0.0, gds = 0.0, gmbs = 0.0
        // (where the routine ends: the last operating point's von and vdsat for the gate's capacitances and limiting)
        func done() {
            (r.cdrain, r.gm, r.gds, r.gmbs) = (cdrain, gm, gds, gmbs)
            (r.von, r.vdsat) = (von, vdsat)
        }
        let weak = nfs != 0 && oxideCap != 0
        let vgst: Double
        if weak {
            let cfs = Self.electron * nfs * 1e4
            let cdonco = -(gamasd * dsrgdb + dgddvb * sarg1) + factor
            xn = 1 + cfs / oxideCap * width * length + cdonco
            let tmp = vt * xn
            von = von + tmp
            argg = 1 / tmp
            vgst = lvgs - von
        } else {
            vgst = lvgs - von
            if lvgs <= vbin {
                // cut off
                done()
                return
            }
        }
        let sarg3 = sarg1 * sarg1 * sarg1
        let sbiarg = pb.squareRoot()
        var dgdvbs = dgddvb
        var body = barg * barg * barg - sarg3
        var gdbdv = 2 * gammad * (barg * barg * dbrgdb - sarg1 * sarg1 * dsrgdb)
        var dodvbs = -factor + dgdvbs * sarg1 + gammad * dsrgdb
        var dxndvb = 0.0, dxndvd = 0.0, dodvds = 0.0
        if weak {
            dxndvb = 2 * dgdvbs * dsrgdb + gammad * d2sdb2 + dgddb2 * sarg1
            dodvbs = dodvbs + vt * dxndvb
            dxndvd = dgdvds * dsrgdb
            dodvds = dgdvds * sarg1 + vt * dxndvd
        }
        // the effective mobility and its slopes
        var ufact = 1.0, ueff = u0 * 1e-4
        var dudvgs = 0.0, dudvbs = 0.0
        let dudvds = 0.0
        if oxideCap > 0 {
            let udenom = vgst
            let tmp = ucrit * 100 * Self.silicon / coxFactor
            if udenom > tmp {
                ufact = exp(uexp * log(tmp / udenom))
                ueff = u0 * 1e-4 * ufact
                dudvgs = -ufact * uexp / udenom
                dudvbs = uexp * ufact * dodvbs / vgst
            }
        }
        // the saturation voltage and its slopes, by the Grove-Frohman equation
        var vgsx = lvgs
        gammad = gamasd / eta
        dgdvbs = dgddvb
        if weak { vgsx = max(lvgs, von) }
        var dsdvgs: Double, dsdvbs: Double
        if gammad > 0 {
            let gammd2 = gammad * gammad
            let argv = (vgsx - vbin) / eta + phiMinVbs
            if argv <= 0 {
                vdsat = 0
                dsdvgs = 0
                dsdvbs = 0
            } else {
                let arg1 = (1 + 4 * argv / gammd2).squareRoot()
                vdsat = max((vgsx - vbin) / eta + gammd2 * (1 - arg1) / 2, 0)
                dsdvgs = (1 - 1 / arg1) / eta
                dsdvbs = (gammad * (1 - arg1) + 2 * argv / (gammad * arg1)) / eta * dgdvbs + 1 / arg1 + factor * dsdvgs
            }
        } else {
            vdsat = max((vgsx - vbin) / eta, 0)
            dsdvgs = 1
            dsdvbs = 0
        }
        if vmax > 0 {
            // the saturation voltage by Baum's theory of scattering velocity saturation: the smallest positive root
            // of a quartic
            let v1 = (vgsx - vbin) / eta + phiMinVbs
            let v2 = phiMinVbs
            let xv = vmax * length / ueff
            let a1 = gammad / 0.75
            let b1 = -2 * (v1 + xv)
            let c1 = -2 * gammad * xv
            let d1 = 2 * v1 * (v2 + xv) - v2 * v2 - 4.0 / 3 * gammad * sarg3
            let a = -b1
            let b = a1 * c1 - 4 * d1
            let c = -d1 * (a1 * a1 - 4 * b1) - c1 * c1
            let rr = -a * a / 3 + b
            let s = 2 * a * a * a / 27 - a * b / 3 + c
            let r3 = rr * rr * rr
            let s2 = s * s
            let p = s2 / 4 + r3 / 27
            let p0 = abs(p)
            let p2 = p0.squareRoot()
            let y3: Double
            if p < 0 {
                var ro = (s2 / 4 + p0).squareRoot()
                ro = exp(log(ro) / 3)
                let fi = atan(-2 * p2 / s)
                y3 = 2 * ro * cos(fi / 3) - a / 3
            } else {
                let p3 = exp(log(abs(-s / 2 + p2)) / 3)
                let p4 = exp(log(abs(-s / 2 - p2)) / 3)
                y3 = p3 + p4 - a / 3
            }
            let a3 = (a1 * a1 / 4 - b1 + y3).squareRoot()
            let b3 = (y3 * y3 / 4 - d1).squareRoot()
            // (x4 and its test's index run together, as in the original, whose roots that fail the test leave gaps)
            var x4 = [Double](repeating: 0, count: 8)
            var iknt = 0
            let sig1 = [1.0, -1.0, 1.0, -1.0], sig2 = [1.0, 1.0, -1.0, -1.0]
            for i in 0..<4 {
                let a4 = a1 / 2 + sig1[i] * a3
                let b4 = y3 / 2 + sig2[i] * b3
                let delta4 = a4 * a4 / 4 - b4
                // (a comparison that fails for a number that is not one keeps it out, as the original's does not)
                guard delta4 >= 0 else { continue }
                let tmp = delta4.squareRoot()
                x4[iknt] = -a4 / 2 + tmp
                x4[iknt + 1] = -a4 / 2 - tmp
                iknt += 2
            }
            var jknt = 0
            var xvalid = 0.0
            for j in 0..<iknt {
                let x = x4[j]
                if x <= 0 { continue }
                let poly4 = x * x * x * x + a1 * x * x * x + b1 * x * x + c1 * x + d1
                if abs(poly4) > 1e-6 { continue }
                jknt += 1
                if jknt <= 1 { xvalid = x }
                if x > xvalid { continue }
                xvalid = x
            }
            if jknt > 0 { vdsat = xvalid * xvalid - phiMinVbs }
        }
        // the effective channel length and its slopes
        var bsarg = 0.0, dbsrdb = 0.0, bodys = 0.0, gdbdvs = 0.0
        var dldvgs = 0.0, dldvds = 0.0, dldvbs = 0.0
        if lvds != 0 {
            gammad = gamasd
            if lvbs - vdsat <= 0 {
                bsarg = (vdsat + phiMinVbs).squareRoot()
                dbsrdb = -0.5 / bsarg
            } else {
                sphi = phi.squareRoot()
                sphi3 = phi * sphi
                bsarg = sphi / (1 + 0.5 * (lvbs - vdsat) / phi)
                dbsrdb = -0.5 * bsarg * bsarg / sphi3
            }
            bodys = bsarg * bsarg * bsarg - sarg3
            gdbdvs = 2 * gammad * (bsarg * bsarg * dbsrdb - sarg1 * sarg1 * dsrgdb)
            var dldsat = 0.0
            var modulated = false
            if vmax <= 0 {
                if nsub != 0 && xlamda <= 0 {
                    let argv = (lvds - vdsat) / 4
                    let sargv = (1 + argv * argv).squareRoot()
                    let arg1 = (argv + sargv).squareRoot()
                    let xlfact = xd / (length * lvds)
                    xlamda = xlfact * arg1
                    dldsat = lvds * xlamda / (8 * sargv)
                    modulated = true
                }
            } else {
                var argv = (vgsx - vbin) / eta - vdsat
                let xdv = xd / neff.squareRoot()
                let xlv = vmax * xdv / (2 * ueff)
                let vqchan = argv - gammad * bsarg
                let dqdsat = -1 + gammad * dbsrdb
                let vl = vmax * length
                let dfunds = vl * dqdsat - ueff * vqchan
                let dfundg = (vl - ueff * vdsat) / eta
                let dfundb = -vl * (1 + dqdsat - factor / eta) + ueff * (gdbdvs - dgdvbs * bodys / 1.5) / eta
                dsdvgs = -dfundg / dfunds
                dsdvbs = -dfundb / dfunds
                if nsub != 0 && xlamda <= 0 {
                    argv = max(lvds - vdsat, 0)
                    let xls = (xlv * xlv + argv).squareRoot()
                    dldsat = xdv / (2 * xls)
                    let xlfact = xdv / (length * lvds)
                    xlamda = xlfact * (xls - xlv)
                    dldsat = dldsat / length
                    modulated = true
                }
            }
            if modulated {
                dldvgs = dldsat * dsdvgs
                dldvds = -xlamda + dldsat
                dldvbs = dldsat * dsdvbs
            }
        }
        // channel shortening limited at punch-through
        var xwb = xd * sbiarg
        let xld = length - xwb
        var clfact = 1 - xlamda * lvds
        dldvds = -xlamda - dldvds
        var xleff = length * clfact
        let deltal = xlamda * lvds * length
        if nsub == 0 { xwb = 0.25e-6 }
        if xleff < xwb {
            xleff = xwb / (1 + (deltal - xld) / xwb)
            clfact = xleff / length
            let dfact = xleff * xleff / (xwb * xwb)
            dldvgs = dfact * dldvgs
            dldvds = dfact * dldvds
            dldvbs = dfact * dldvbs
        }
        // the effective beta
        let beta1 = beta * ufact / clfact
        gammad = gamasd
        dgdvbs = dgddvb
        if lvds <= 1e-10 {
            // no voltage along the channel: its conductance alone
            if lvgs <= von {
                gds = weak ? beta1 * (von - vbin - gammad * sarg1) * exp(argg * (lvgs - von)) : 0
            } else {
                gds = beta1 * (lvgs - vbin - gammad * sarg1)
            }
            done()
            return
        }
        if lvgs <= von && weak {
            // the subthreshold region
            if vdsat <= 0 {
                // (the original leaves the current as it was here when the gate is above the threshold: none)
                done()
                return
            }
            let vdson = min(vdsat, lvds)
            if lvds > vdsat {
                barg = bsarg
                dbrgdb = dbsrdb
                body = bodys
                gdbdv = gdbdvs
            }
            let cdson = beta1 * ((von - vbin - eta * vdson * 0.5) * vdson - gammad * body / 1.5)
            let didvds = beta1 * (von - vbin - eta * vdson - gammad * barg)
            var gdson = -cdson * dldvds / clfact - beta1 * dgdvds * body / 1.5
            if lvds < vdsat { gdson = gdson + didvds }
            var gbson = -cdson * dldvbs / clfact + beta1 * (dodvbs * vdson + factor * vdson - dgdvbs * body / 1.5 - gdbdv)
            if lvds > vdsat { gbson = gbson + didvds * dsdvbs }
            let expg = exp(argg * (lvgs - von))
            cdrain = cdson * expg
            let gmw = cdrain * argg
            gm = gmw
            if lvds > vdsat { gm = gmw + didvds * dsdvgs * expg }
            let tmp = gmw * (lvgs - von) / xn
            gds = gdson * expg - gm * dodvds - tmp * dxndvd
            gmbs = gbson * expg - gm * dodvbs - tmp * dxndvb
            done()
            return
        }
        if lvds <= vdsat {
            // the linear region
            cdrain = beta1 * ((lvgs - vbin - eta * lvds / 2) * lvds - gammad * body / 1.5)
            var arg1 = cdrain * (dudvgs / ufact - dldvgs / clfact)
            gm = arg1 + beta1 * lvds
            arg1 = cdrain * (dudvds / ufact - dldvds / clfact)
            gds = arg1 + beta1 * (lvgs - vbin - eta * lvds - gammad * barg - dgdvds * body / 1.5)
            arg1 = cdrain * (dudvbs / ufact - dldvbs / clfact)
            gmbs = arg1 - beta1 * (gdbdv + dgdvbs * body / 1.5 - factor * lvds)
        } else {
            // saturation
            cdrain = beta1 * ((lvgs - vbin - eta * vdsat / 2) * vdsat - gammad * bodys / 1.5)
            var arg1 = cdrain * (dudvgs / ufact - dldvgs / clfact)
            gm = arg1 + beta1 * vdsat + beta1 * (lvgs - vbin - eta * vdsat - gammad * bsarg) * dsdvgs
            gds = -cdrain * dldvds / clfact - beta1 * dgdvds * bodys / 1.5
            arg1 = cdrain * (dudvbs / ufact - dldvbs / clfact)
            gmbs = arg1 - beta1 * (gdbdvs + dgdvbs * bodys / 1.5 - factor * vdsat)
                + beta1 * (lvgs - vbin - eta * vdsat - gammad * bsarg) * dsdvbs
        }
        _ = vth
        done()
    }

    /// Level 3's channel current and its slopes at `vgs`, `vds` and `vbs` (in the transistor's polarity), into `r`,
    /// whose mode is set
    func channel3(vgs: Double, vds: Double, vbs: Double, _ r: inout Currents) {
        let vbd = vbs - vds, vgd = vgs - vds
        let lvbs = r.mode > 0 ? vbs : vbd
        let lvds = r.mode * vds
        let lvgs = r.mode > 0 ? vgs : vgd
        let coeff0 = 0.0631353, coeff1 = 0.8013292, coeff2 = -0.01110777
        var vdsat = 0.0
        let oneoverxl = 1 / length
        let eta = self.eta * 8.15e-22 / (coxFactor * length * length * length)
        // the square root term
        let phibs: Double, sqphbs: Double, dsqdvb: Double
        if lvbs <= 0 {
            phibs = phi - lvbs
            sqphbs = phibs.squareRoot()
            dsqdvb = -0.5 / sqphbs
        } else {
            let sqphis = phi.squareRoot()
            let sqphs3 = phi * sqphis
            sqphbs = sqphis / (1 + lvbs / (phi + phi))
            phibs = sqphbs * sqphbs
            dsqdvb = -phibs / (sqphs3 + sqphs3)
        }
        // the short-channel effect
        var fshort = 1.0, dfsdvb = 0.0
        if xj != 0 && xd != 0 {
            let wps = xd * sqphbs
            let oneoverxj = 1 / xj
            let xjonxl = xj * oneoverxl
            let djonxj = ld * oneoverxj
            let wponxj = wps * oneoverxj
            let wconxj = coeff0 + coeff1 * wponxj + coeff2 * wponxj * wponxj
            let arga = wconxj + djonxj
            let argc = wponxj / (1 + wponxj)
            let argb = (1 - argc * argc).squareRoot()
            fshort = 1 - xjonxl * (arga * argb - djonxj)
            let dwpdvb = xd * dsqdvb
            let dadvb = (coeff1 + coeff2 * (wponxj + wponxj)) * dwpdvb * oneoverxj
            let dbdvb = -argc * argc * (1 - argc) * dwpdvb / (argb * wps)
            dfsdvb = -xjonxl * (dadvb * argb + arga * dbdvb)
        }
        // the body effect
        let gammas = gamma * fshort
        let fbodys = 0.5 * gammas / (sqphbs + sqphbs)
        let fbody = fbodys + narrowFactor / width
        let onfbdy = 1 / (1 + fbody)
        let dfbdvb = -fbodys * dsqdvb / sqphbs + fbodys * dfsdvb / fshort
        let qbonco = gammas * sqphbs + narrowFactor * phibs / width
        let dqbdvb = gammas * dsqdvb + gamma * dfsdvb * sqphbs - narrowFactor / width
        // static feedback, and the threshold
        let vbix = vbi * type - eta * lvds
        let vth = vbix + qbonco
        let dvtdvd = -eta
        let dvtdvb = dqbdvb
        // weak and strong inversion joined
        var von = vth
        var xn = 0.0, dxndvb = 0.0, dvodvd = 0.0, dvodvb = 0.0
        var cdrain = 0.0, gm = 0.0, gds = 0.0, gmbs = 0.0
        func done() {
            (r.cdrain, r.gm, r.gds, r.gmbs) = (cdrain, gm, gds, gmbs)
            (r.von, r.vdsat) = (von, vdsat)
        }
        if nfs != 0 {
            let csonco = Self.electron * nfs * 1e4 * length * width / cox
            let cdonco = qbonco / (phibs + phibs)
            xn = 1 + csonco + cdonco
            von = vth + vt * xn
            dxndvb = dqbdvb / (phibs + phibs) - qbonco * dsqdvb / (phibs * sqphbs)
            dvodvd = dvtdvd
            dvodvb = dvtdvb + vt * dxndvb
        } else if lvgs <= von {
            // cut off
            done()
            return
        }
        // the device is on
        let vgsx = max(lvgs, von)
        // mobility modulation by the gate voltage
        let onfg = 1 + theta * (vgsx - vth)
        let fgate = 1 / onfg
        let us = surfaceMobility * 1e-4 * fgate
        let dfgdvg = -theta * fgate * fgate
        let dfgdvd = -dfgdvg * dvtdvd
        let dfgdvb = -dfgdvg * dvtdvb
        // the saturation voltage
        vdsat = (vgsx - vth) * onfbdy
        var dvsdvg: Double, dvsdvd: Double, dvsdvb: Double
        var onvdsc = 0.0
        if vmax <= 0 {
            dvsdvg = onfbdy
            dvsdvd = -dvsdvg * dvtdvd
            dvsdvb = -dvsdvg * dvtdvb - vdsat * dfbdvb * onfbdy
        } else {
            let vdsc = length * vmax / us
            onvdsc = 1 / vdsc
            let arga = (vgsx - vth) * onfbdy
            let argb = (arga * arga + vdsc * vdsc).squareRoot()
            vdsat = arga + vdsc - argb
            let dvsdga = (1 - arga / argb) * onfbdy
            dvsdvg = dvsdga - (1 - vdsc / argb) * vdsc * dfgdvg * onfg
            dvsdvd = -dvsdvg * dvtdvd
            dvsdvb = -dvsdvg * dvtdvb - arga * dvsdga * dfbdvb
        }
        // the current factors in the linear region
        var beta = self.beta
        let vdsx = min(lvds, vdsat)
        if vdsx == 0 {
            // no voltage along the channel: its conductance alone
            beta = beta * fgate
            gds = beta * (vgsx - vth)
            if nfs != 0 && lvgs < von { gds *= exp((lvgs - von) / (vt * xn)) }
            done()
            return
        }
        let cdo = vgsx - vth - 0.5 * (1 + fbody) * vdsx
        let dcodvb = -dvtdvb - 0.5 * dfbdvb * vdsx
        // the normalised drain current
        let cdnorm = cdo * vdsx
        gm = vdsx
        gds = lvds > vdsat ? -dvtdvd * vdsx : vgsx - vth - (1 + fbody + dvtdvd) * vdsx
        gmbs = dcodvb * vdsx
        // the drain current without velocity saturation
        let cd1 = beta * cdnorm
        beta = beta * fgate
        cdrain = beta * cdnorm
        gm = beta * gm + dfgdvg * cd1
        gds = beta * gds + dfgdvd * cd1
        gmbs = beta * gmbs + dfgdvb * cd1
        // the velocity saturation factor
        var fdrain = 0.0, dfddvg = 0.0, dfddvd = 0.0, dfddvb = 0.0
        if vmax > 0 {
            fdrain = 1 / (1 + vdsx * onvdsc)
            let fd2 = fdrain * fdrain
            let arga = fd2 * vdsx * onvdsc * onfg
            dfddvg = -dfgdvg * arga
            dfddvd = lvds > vdsat ? -dfgdvd * arga : -dfgdvd * arga - fd2 * onvdsc
            dfddvb = -dfgdvb * arga
            gm = fdrain * gm + dfddvg * cdrain
            gds = fdrain * gds + dfddvd * cdrain
            gmbs = fdrain * gmbs + dfddvb * cdrain
            cdrain = fdrain * cdrain
            beta = beta * fdrain
        }
        // channel-length modulation
        var gds0 = 0.0
        modulation: do {
            var delxl: Double, dldvd: Double, ddldvg: Double, ddldvd: Double, ddldvb: Double
            if lvds <= vdsat {
                if vmax > 0 || alpha == 0 { break modulation }
                var arga = lvds / vdsat
                delxl = (kappa * alpha * vdsat / 8).squareRoot()
                dldvd = 4 * delxl * arga * arga * arga / vdsat
                arga *= arga
                arga *= arga
                delxl *= arga
                ddldvg = 0
                ddldvd = -dldvd
                ddldvb = 0
            } else if vmax <= 0 {
                delxl = (kappa * alpha * (lvds - vdsat + vdsat / 8)).squareRoot()
                dldvd = 0.5 * delxl / (lvds - vdsat + vdsat / 8)
                ddldvg = 0
                ddldvd = -dldvd
                ddldvb = 0
            } else {
                if alpha == 0 { break modulation }
                let cdsat = cdrain
                let gdsat = max(1e-12, cdsat * (1 - fdrain) * onvdsc)
                let gdoncd = gdsat / cdsat
                let gdonfd = gdsat / (1 - fdrain)
                let gdonfg = gdsat * onfg
                let dgdvg = gdoncd * gm - gdonfd * dfddvg + gdonfg * dfgdvg
                let dgdvd = gdoncd * gds - gdonfd * dfddvd + gdonfg * dfgdvd
                let dgdvb = gdoncd * gmbs - gdonfd * dfddvb + gdonfg * dfgdvb
                let emax = kappa * cdsat * oneoverxl / gdsat
                let emoncd = emax / cdsat
                let emongd = emax / gdsat
                let demdvg = emoncd * gm - emongd * dgdvg
                let demdvd = emoncd * gds - emongd * dgdvd
                let demdvb = emoncd * gmbs - emongd * dgdvb
                let arga = 0.5 * emax * alpha
                let argc = kappa * alpha
                let argb = (arga * arga + argc * (lvds - vdsat)).squareRoot()
                delxl = argb - arga
                var dldem = 0.0
                dldvd = 0
                if argb != 0 {
                    dldvd = argc / (argb + argb)
                    dldem = 0.5 * (arga / argb - 1) * alpha
                }
                ddldvg = dldem * demdvg
                ddldvd = dldem * demdvd - dldvd
                ddldvb = dldem * demdvb
            }
            // the punch-through approximation
            if delxl > 0.5 * length {
                delxl = length - (length * length / (4 * delxl))
                let arga = 4 * (length - delxl) * (length - delxl) / (length * length)
                ddldvg = ddldvg * arga
                ddldvd = ddldvd * arga
                ddldvb = ddldvb * arga
                dldvd = dldvd * arga
            }
            // the saturation region
            let dlonxl = delxl * oneoverxl
            let xlfact = 1 / (1 - dlonxl)
            cdrain = cdrain * xlfact
            let diddl = cdrain / (length - delxl)
            gm = gm * xlfact + diddl * ddldvg
            gmbs = gmbs * xlfact + diddl * ddldvb
            gds0 = diddl * ddldvd
            gm = gm + gds0 * dvsdvg
            gmbs = gmbs + gds0 * dvsdvb
            gds = gds * xlfact + diddl * dldvd + gds0 * dvsdvd
        }
        // strong inversion done: weak inversion below it
        if lvgs < von {
            let onxn = 1 / xn
            let ondvt = onxn / vt
            let wfact = exp((lvgs - von) * ondvt)
            cdrain = cdrain * wfact
            let gms = gm * wfact
            let gmw = cdrain * ondvt
            gm = gmw
            if lvds > vdsat { gm = gm + gds0 * dvsdvg * wfact }
            gds = gds * wfact + (gms - gmw) * dvodvd
            gmbs = gmbs * wfact + (gms - gmw) * dvodvb - gmw * (lvgs - von) * onxn * dxndvb
        }
        done()
    }
}
