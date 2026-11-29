import SwiftUI
import CircuitKit

/// The circuit's DC sweep under the canvas (SPICE's .dc): what is stepped (a source, a resistor, a potentiometer or the
/// temperature, and optionally a second one around it) on the left, and each scoped part's voltage or current plotted
/// against the swept value on the right, a curve for each value of the second axis.
struct DCSweepPanel: View {
    @ObservedObject var editor: EditorState
    let circuit: Circuit
    let sweep: DCSweep
    @State private var cache = DCSweepCache()
    @State private var pointer: CGPoint?

    /// The parts a sweep can step by themselves
    private var sweepable: [Element] {
        circuit.elements.filter { DCSweep.Axis.defaultParameter($0.kind) != nil }
    }

    /// What is plotted: each scope's part and quantity (a scope showing a curve or a response counts as its voltage)
    private var traces: [DCSweepCache.Trace] {
        var result: [DCSweepCache.Trace] = []
        for scope in circuit.scopes {
            guard let index = circuit.index(of: scope.elementID) else { continue }
            let quantity: Quantity = scope.plot == .time ? scope.quantity : .voltage
            let trace = DCSweepCache.Trace(element: index, quantity: quantity)
            if !result.contains(trace) { result.append(trace) }
        }
        return result
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("DC Sweep").font(.headline)
                    Spacer()
                    Button {
                        editor.setDCSweep(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove the DC sweep")
                }
                DCSweepAxisFields(title: "Sweep", axis: sweep.primary, parts: sweepable, optional: false) { axis in
                    guard let axis else { return }
                    editor.setDCSweep(DCSweep(primary: axis, secondary: sweep.secondary))
                }
                DCSweepAxisFields(title: "And", axis: sweep.secondary, parts: sweepable, optional: true) { axis in
                    editor.setDCSweep(DCSweep(primary: sweep.primary, secondary: axis))
                }
                Spacer(minLength: 0)
            }
            .frame(width: 230, alignment: .leading)
            .padding(10)
            Divider()
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let state = cache.update(circuit: circuit, sweep: sweep)
                Canvas { context, size in draw(context, size, state) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer = location
                case .ended: pointer = nil
                }
            }
        }
        .frame(height: 220)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    /// A trace's colour: one hue for each trace, the curves of a second axis from light to full
    private static func color(_ trace: Int, of traces: Int, curve: Int, of curves: Int) -> Color {
        let hue = traces <= 1 ? 0.58 : 0.58 + 0.8 * Double(trace) / Double(traces)
        let depth = curves <= 1 ? 1.0 : 0.35 + 0.65 * Double(curve) / Double(curves - 1)
        return Color(hue: hue - hue.rounded(.down), saturation: 0.25 + 0.55 * depth, brightness: 0.95 - 0.15 * depth)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ state: DCSweepCache.State) {
        let labelFont = Font.caption2.monospacedDigit()
        let plot = CGRect(x: 64, y: 12, width: max(10, size.width - 84), height: max(10, size.height - 34))
        let grid = Color.secondary.opacity(0.25)
        context.stroke(Path(plot), with: .color(grid), lineWidth: 1)
        func note(_ text: String) {
            context.draw(Text(text).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: plot.midX, y: plot.midY), anchor: .center)
        }
        let traces = self.traces
        guard !traces.isEmpty else {
            note("Add a scope to a part to plot its voltage or current against the sweep")
            return
        }
        guard let result = state.result else {
            note(state.note ?? "Working it out…")
            return
        }
        if let problem = result.problems.first {
            note(problem)
            return
        }
        let values = result.values
        guard values.count > 1, let first = values.first, let last = values.last, first != last, !result.curves.isEmpty else {
            note("The sweep needs at least two values")
            return
        }
        let axisLabel = sweep.primary.label(in: circuit)
        let x: (Double) -> CGFloat = { plot.minX + CGFloat(($0 - first) / (last - first)) * plot.width }
        // the swept value: its ends and middle
        for value in [first, (first + last) / 2, last] {
            var line = Path()
            line.move(to: CGPoint(x: x(value), y: plot.minY))
            line.addLine(to: CGPoint(x: x(value), y: plot.maxY))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            context.draw(Text(SI.format(value, unit: axisLabel.unit)).font(labelFont).foregroundStyle(.secondary),
                         at: CGPoint(x: x(value), y: plot.maxY + 3), anchor: .top)
        }
        context.draw(Text(axisLabel.name).font(labelFont).foregroundStyle(.secondary),
                     at: CGPoint(x: plot.maxX, y: plot.maxY + 14), anchor: .topTrailing)

        // every trace's curves, each trace on its own scale (voltages and currents share a plot)
        var legendY = plot.minY + 4
        for (t, trace) in traces.enumerated() {
            var series: [[Double]] = []
            for curve in result.curves.indices { series.append(result.values(trace.quantity, of: trace.element, curve: curve)) }
            let finite = series.flatMap { $0 }.filter { $0.isFinite }
            guard var low = finite.min(), var high = finite.max() else { continue }
            if high - low < 1e-12 * max(abs(high), abs(low), 1e-9) {
                let pad = max(abs(high) * 0.1, 1e-9)
                (low, high) = (low - pad, high + pad)
            }
            let y: (Double) -> CGFloat = { plot.maxY - CGFloat(($0 - low) / (high - low)) * plot.height }
            for (c, points) in series.enumerated() {
                var path = Path()
                var drawing = false
                for k in points.indices where k < values.count {
                    guard points[k].isFinite else {
                        drawing = false
                        continue
                    }
                    let point = CGPoint(x: x(values[k]), y: y(points[k]))
                    if drawing {
                        path.addLine(to: point)
                    } else {
                        path.move(to: point)
                        drawing = true
                    }
                }
                context.stroke(path, with: .color(Self.color(t, of: traces.count, curve: c, of: series.count)), lineWidth: 1.5)
            }
            let element = circuit.elements[trace.element]
            let name = element.name.isEmpty ? element.kind.displayName : element.name
            let color = Self.color(t, of: traces.count, curve: max(series.count - 1, 0), of: series.count)
            let unit = trace.quantity.unit
            context.draw(Text("\(name) \(trace.quantity.name.lowercased()): \(SI.format(low, unit: unit)) to \(SI.format(high, unit: unit))")
                            .font(labelFont).foregroundStyle(color),
                         at: CGPoint(x: plot.minX + 6, y: legendY), anchor: .topLeading)
            legendY += 12
            if t == 0 {
                // the first trace's scale on the left
                context.draw(Text(SI.format(high, unit: unit)).font(labelFont).foregroundStyle(color),
                             at: CGPoint(x: plot.minX - 6, y: plot.minY), anchor: .trailing)
                context.draw(Text(SI.format(low, unit: unit)).font(labelFont).foregroundStyle(color),
                             at: CGPoint(x: plot.minX - 6, y: plot.maxY), anchor: .trailing)
            }
            // the values under the pointer, on the last curve
            if let pointer, plot.contains(pointer), let points = series.last {
                let fraction = Double((pointer.x - plot.minX) / plot.width)
                let k = min(max(Int((fraction * Double(values.count - 1)).rounded()), 0), min(values.count, points.count) - 1)
                if k >= 0, points[k].isFinite {
                    let at = CGPoint(x: x(values[k]), y: y(points[k]))
                    context.fill(Path(ellipseIn: CGRect(x: at.x - 3, y: at.y - 3, width: 6, height: 6)), with: .color(color))
                    context.draw(Text(SI.format(points[k], unit: unit)).font(labelFont).foregroundStyle(color),
                                 at: CGPoint(x: at.x + 6, y: at.y - 2), anchor: .bottomLeading)
                    if t == 0 {
                        context.draw(Text(SI.format(values[k], unit: axisLabel.unit)).font(labelFont).foregroundStyle(.secondary),
                                     at: CGPoint(x: at.x, y: plot.minY - 1), anchor: .bottom)
                    }
                }
            }
        }
        if let second = sweep.secondary, result.curveValues.count > 1, let low = result.curveValues.first, let high = result.curveValues.last {
            let label = second.label(in: circuit)
            context.draw(Text("\(label.name) \(SI.format(low, unit: label.unit)) (light) to \(SI.format(high, unit: label.unit))")
                            .font(labelFont).foregroundStyle(.secondary),
                         at: CGPoint(x: plot.maxX - 6, y: plot.minY + 4), anchor: .topTrailing)
        }
        if result.unconverged > 0 {
            context.draw(Text("\(result.unconverged) point\(result.unconverged == 1 ? "" : "s") not solved").font(labelFont).foregroundStyle(.red),
                         at: CGPoint(x: plot.maxX - 6, y: plot.maxY - 4), anchor: .bottomTrailing)
        }
    }
}

/// One axis of the sweep: the part stepped (or the temperature, or for the second axis nothing), and its start, stop
/// and step
private struct DCSweepAxisFields: View {
    let title: String
    let axis: DCSweep.Axis?
    let parts: [Element]
    /// Whether the axis can be left out (the second one)
    let optional: Bool
    let change: (DCSweep.Axis?) -> Void
    @State private var start = ""
    @State private var stop = ""
    @State private var step = ""

    private enum Choice: Hashable {
        case none
        case temperature
        case part(UUID)
    }

    private var choice: Choice {
        guard let axis else { return .none }
        return axis.elementID.map { Choice.part($0) } ?? .temperature
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: Binding(get: { choice }, set: choose)) {
                if optional { Text("Nothing").tag(Choice.none) }
                ForEach(parts) { part in
                    Text(part.name.isEmpty ? part.kind.displayName : part.name).tag(Choice.part(part.id))
                }
                Text("Temperature").tag(Choice.temperature)
            }
            .controlSize(.small)
            if axis != nil {
                HStack(spacing: 4) {
                    field("from", $start)
                    field("to", $stop)
                    field("step", $step)
                }
            }
        }
        .onAppear(perform: show)
        .onChange(of: axis) { _, _ in show() }
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt))
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 68)
            .onSubmit(commit)
            .help("The sweep's \(prompt) value; Return sets it")
    }

    private func show() {
        guard let axis else { return }
        start = SI.trimmed(axis.start, digits: 6)
        stop = SI.trimmed(axis.stop, digits: 6)
        step = SI.trimmed(axis.step, digits: 6)
    }

    private func commit() {
        guard var next = axis, let from = SI.parse(start), let to = SI.parse(stop), let by = SI.parse(step), by != 0 else {
            show()
            return
        }
        (next.start, next.stop, next.step) = (from, to, abs(by))
        change(next)
    }

    /// A newly chosen part starts with a sweep that suits it: a source from 0 to its value (or 5), a resistor a decade
    /// either side of its value, a potentiometer over its travel, the temperature from -40 to 125 °C
    private func choose(_ choice: Choice) {
        switch choice {
        case .none:
            change(nil)
        case .temperature:
            change(DCSweep.Axis(elementID: nil, start: -40, stop: 125, step: 5))
        case .part(let id):
            guard let part = parts.first(where: { $0.id == id }), let key = DCSweep.Axis.defaultParameter(part.kind) else { return }
            change(DCSweepPanel.suggestedAxis(part, key))
        }
    }
}

extension DCSweepPanel {
    /// A sweep of `part`'s `key` to start from: 50 steps over a range that suits the part
    static func suggestedAxis(_ part: Element, _ key: String) -> DCSweep.Axis {
        let value = part[param: key]
        var (start, stop) = (0.0, value != 0 ? value : 5)
        if part.kind == .resistor { (start, stop) = (max(value, 1e-3) / 10, max(value, 1e-3) * 10) }
        if part.kind == .potentiometer { (start, stop) = (0, 1) }
        if part.kind == .currentSource && value == 0 { stop = 1e-3 }
        return DCSweep.Axis(elementID: part.id, start: start, stop: stop, step: abs(stop - start) / 50)
    }

    /// The sweep a circuit starts with: its first DC source (or resistor, or the temperature)
    static func suggestedSweep(_ circuit: Circuit) -> DCSweep {
        let preference: [ElementKind] = [.dcVoltage, .currentSource, .acVoltage, .potentiometer, .resistor]
        for kind in preference {
            if let part = circuit.elements.first(where: { $0.kind == kind }), let key = DCSweep.Axis.defaultParameter(kind) {
                return DCSweep(primary: suggestedAxis(part, key))
            }
        }
        return DCSweep(primary: DCSweep.Axis(elementID: nil, start: -40, stop: 125, step: 5))
    }
}

/// A circuit's DC sweep, worked out in the background whenever the circuit or the sweep changes (its scopes aside: they
/// only choose what is drawn)
final class DCSweepCache {
    struct Trace: Hashable {
        var element: Int
        var quantity: Quantity
    }

    struct State {
        var result: DCSweepResult?
        var note: String?
    }

    private var circuit: Circuit?
    private var sweep: DCSweep?
    private var state = State(note: "Working it out…")
    private var task: Task<Void, Never>?
    /// Counts the sweeps started, so that one overtaken by a newer does not show
    private var generation = 0

    deinit { task?.cancel() }

    func update(circuit shown: Circuit, sweep: DCSweep) -> State {
        // what the sweep does not depend on is left out of what it is worked out for
        var key = shown
        key.scopes = []
        key.pcb = nil
        key.midiMappings = []
        key.dcSweep = nil
        if key == circuit && sweep == self.sweep { return state }
        circuit = key
        self.sweep = sweep
        task?.cancel()
        generation += 1
        let started = generation
        if let problem = sweep.problem(in: key) {
            state = State(note: problem)
            return state
        }
        // (the last result stays up while the next is worked out)
        task = Task.detached(priority: .utility) { [weak self] in
            let result = Simulator.dcSweep(key, sweep, shouldStop: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.generation == started else { return }
                self.state = State(result: result, note: result.problems.first)
            }
        }
        return state
    }
}
