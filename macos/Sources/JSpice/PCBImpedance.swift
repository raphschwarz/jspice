import AppKit
import SwiftUI
import KiCadKit
import KiCadRouter

/// A net class's track width for a target impedance, as KiCad's Board Setup works it out for a tuning profile: the
/// layer chosen is a microstrip (an outer layer) or a stripline (an inner one), a differential pair coupled lines of
/// either; the dielectric's height, permittivity and loss tangent and the copper's thickness are read from the
/// board's own stackup, between the layer and its reference planes; and the width (or, for a pair, the width at a gap
/// or the gap at a width) is synthesised by KiCad's transmission line calculations. Applied, it is the net class's
/// track width, or its differential pair width and gap.
struct PCBImpedanceSheet: View {
    @ObservedObject var board: BoardController
    let netClass: KiCadProject.NetClass
    @State private var stackup: BoardStackup?
    @State private var loaded = false
    @State private var layer = "F.Cu"
    /// The reference planes, "" for the copper layers next to the track's
    @State private var top = ""
    @State private var bottom = ""
    @State private var differential = false
    @State private var target = 50.0
    /// For a pair: whether the gap is worked out at the width given, not the width at the gap given
    @State private var solveGap = false
    @State private var pairWidth = 0.2
    @State private var pairGap = 0.25
    @Environment(\.dismiss) private var dismiss

    private var copperLayers: [String] {
        (stackup?.items ?? []).filter { $0.kind == .copper && $0.enabled }.compactMap(\.layer)
    }

    private var microstrip: Bool { TrackImpedance.isMicrostrip(layer) }

    /// The board's parameters for the layer and its reference planes, or why there are none
    private var parameters: Result<TrackImpedance.BoardParameters, TrackImpedance.Failure> {
        guard let stackup else { return .failure(TrackImpedance.Failure("The board's stackup could not be read.")) }
        do {
            return .success(try TrackImpedance.boardParameters(stackup, layer: layer, top: top.isEmpty ? nil : top,
                                                               bottom: bottom.isEmpty ? nil : bottom))
        } catch let failure as TrackImpedance.Failure {
            return .failure(failure)
        } catch {
            return .failure(TrackImpedance.Failure("\(error)"))
        }
    }

    /// The width (and a pair's gap) worked out, or why it could not be
    private var outcome: Result<TrackImpedance.Result, TrackImpedance.Failure> {
        switch parameters {
        case .failure(let failure):
            return .failure(failure)
        case .success(let p):
            do {
                if differential {
                    return .success(try TrackImpedance.differential(microstrip: microstrip, board: p, targetZ: target,
                                                                    calculation: solveGap ? .gap : .width,
                                                                    width: solveGap ? Self.nm(pairWidth) : nil,
                                                                    gap: solveGap ? nil : Self.nm(pairGap)))
                }
                return .success(try TrackImpedance.single(microstrip: microstrip, board: p, targetZ: target))
            } catch let failure as TrackImpedance.Failure {
                return .failure(failure)
            } catch {
                return .failure(TrackImpedance.Failure("\(error)"))
            }
        }
    }

    private static func nm(_ mm: Double) -> Int { Int((mm * 1e6).rounded()) }
    private static func mm(_ nm: Int) -> Double { Double(nm) / 1e6 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Width for Impedance: \(netClass.name)").font(.headline)
            if !loaded {
                ProgressView("Reading the board's stackup…").frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Tracks").fixedSize().gridColumnAlignment(.trailing)
                        Picker("", selection: $differential) {
                            Text("Single track").tag(false)
                            Text("Differential pair").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }
                    GridRow {
                        Text("Layer").fixedSize().gridColumnAlignment(.trailing)
                        Picker("", selection: $layer) {
                            ForEach(copperLayers, id: \.self) { Text(PCBNames.layer($0)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 160, alignment: .leading)
                    }
                    GridRow {
                        Text("Structure").fixedSize().gridColumnAlignment(.trailing)
                        Text(structure).foregroundStyle(.secondary)
                    }
                    if !(microstrip && layer == "F.Cu") {
                        GridRow {
                            Text(microstrip ? "Reference plane" : "Plane above")
                            reference($top, above: true)
                        }
                    }
                    if !(microstrip && layer != "F.Cu") {
                        GridRow {
                            Text(microstrip ? "Reference plane" : "Plane below")
                            reference($bottom, above: false)
                        }
                    }
                    GridRow {
                        Text(differential ? "Differential impedance" : "Impedance")
                        HStack(spacing: 4) {
                            TextField("", value: $target, format: .number.precision(.fractionLength(0...2)))
                                .frame(width: 70)
                            Text("Ω").foregroundStyle(.secondary)
                        }
                    }
                    if differential {
                        GridRow {
                            Text("Work out").fixedSize().gridColumnAlignment(.trailing)
                            Picker("", selection: $solveGap) {
                                Text("The width, at this gap").tag(false)
                                Text("The gap, at this width").tag(true)
                            }
                            .labelsHidden()
                            .frame(width: 220, alignment: .leading)
                        }
                        GridRow {
                            Text(solveGap ? "Width" : "Gap")
                            HStack(spacing: 4) {
                                TextField("", value: solveGap ? $pairWidth : $pairGap, format: .number.precision(.fractionLength(0...4)))
                                    .frame(width: 70)
                                Text("mm").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Divider()
                read
                Divider()
                result
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(differential ? "Apply to \(netClass.name)'s Differential Pairs" : "Apply to \(netClass.name)'s Track Width") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled({ if case .success = outcome { return false } else { return true } }())
                    .help(differential ? "The net class's differential pair width and gap, in the board's KiCad project: the pairs routed from then on take them"
                                       : "The net class's track width, in the board's KiCad project: the tracks routed from then on take it")
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await load() }
        .onChange(of: layer) { _, _ in
            top = ""
            bottom = ""
        }
    }

    private var structure: String {
        if differential {
            return microstrip ? "Coupled microstrips (an outer layer)" : "Coupled striplines (an inner layer)"
        }
        return microstrip ? "Microstrip (an outer layer)" : "Stripline (an inner layer)"
    }

    /// A reference plane chosen among the copper layers on its side of the track's: the one next to it, or another
    private func reference(_ selection: Binding<String>, above: Bool) -> some View {
        let layers = copperLayers
        let at = layers.firstIndex(of: layer) ?? 0
        let side = above ? Array(layers[..<at].reversed()) : Array(layers[min(at + 1, layers.count)...])
        return Picker("", selection: selection) {
            Text(side.first.map { "\(PCBNames.layer($0)) (next to it)" } ?? "None").tag("")
            ForEach(side.dropFirst(), id: \.self) { Text(PCBNames.layer($0)).tag($0) }
        }
        .labelsHidden()
        .frame(width: 180, alignment: .leading)
    }

    /// What was read from the board's stackup for the layer
    @ViewBuilder
    private var read: some View {
        switch parameters {
        case .failure(let failure):
            Text(failure.message).font(.callout).foregroundStyle(.red)
        case .success(let p):
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("From the board's stackup").foregroundStyle(.secondary)
                    Text("")
                }
                GridRow {
                    Text(microstrip ? "Dielectric height" : "Dielectric above")
                    Text(String(format: "%.4f mm", p.topDielectricLayerThickness * 1000)).monospacedDigit()
                }
                if !microstrip {
                    GridRow {
                        Text("Dielectric below")
                        Text(String(format: "%.4f mm", p.bottomDielectricLayerThickness * 1000)).monospacedDigit()
                    }
                }
                GridRow {
                    Text("εr")
                    Text(String(format: "%.3f", p.dielectricConstant)).monospacedDigit()
                }
                GridRow {
                    Text("Loss tangent")
                    Text(String(format: "%.4f", p.lossTangent)).monospacedDigit()
                }
                GridRow {
                    Text("Copper thickness")
                    Text(String(format: "%.1f µm", p.signalLayerThickness * 1e6)).monospacedDigit()
                }
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private var result: some View {
        switch outcome {
        case .failure(let failure):
            // (what the stackup lacks is said above)
            if case .success = parameters { Text(failure.message).font(.callout).foregroundStyle(.red) }
        case .success(let r):
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Track width").fontWeight(.medium)
                    Text(String(format: "%.4f mm", Self.mm(r.width))).monospacedDigit().fontWeight(.medium)
                }
                if differential {
                    GridRow {
                        Text("Gap").fontWeight(.medium)
                        Text(String(format: "%.4f mm", Self.mm(r.gap))).monospacedDigit().fontWeight(.medium)
                    }
                }
                GridRow {
                    Text("Delay")
                    Text(String(format: "%.2f ps/cm", r.delayPsPerCm)).monospacedDigit()
                }
            }
            Text("As KiCad's Board Setup works it out for a tuning profile: at 1 GHz, copper of 1.72e-8 Ω·m, no cover over a microstrip.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() async {
        await board.editing.settled()
        if !board.editing.isReady { await board.editing.prepareNow() }
        stackup = await board.editing.engine.run { $0.impedanceStackup }
        let layers = copperLayers
        if !layers.contains(layer) { layer = layers.first ?? "F.Cu" }
        let project = await board.rulesForLimits().project
        let pair = KiCadProject.diffPair(ofNetClass: netClass.name, in: project)
        pairWidth = pair.width
        pairGap = pair.gap
        loaded = true
    }

    private func apply() {
        guard case .success(let r) = outcome else { return NSSound.beep() }
        if differential {
            board.setDiffPair(netClass: netClass.name, width: Self.mm(r.width), gap: Self.mm(r.gap))
        } else {
            var next = netClass
            next.trackWidth = Self.mm(r.width)
            board.setNetClass(next)
        }
        dismiss()
    }
}
