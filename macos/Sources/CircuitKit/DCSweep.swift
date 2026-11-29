import Foundation

/// A DC sweep, as SPICE's .dc: one quantity stepped from a start to a stop value (a source's voltage or current, a
/// resistor's resistance, any other part's parameter, or the temperature), and optionally a second one stepped around
/// it, the circuit solved at DC at every point: its capacitors open, its inductors shorted, its signal sources at rest.
/// The first axis gives each curve's points, the second one a curve for each of its values (a transistor's output
/// characteristics: VCE swept at each of several base currents).
public struct DCSweep: Codable, Hashable, Sendable {
    /// One swept quantity
    public struct Axis: Codable, Hashable, Sendable {
        /// The part swept, one of the circuit's own (not a part inside a block); nil: the circuit's temperature, in °C
        public var elementID: UUID?
        /// The part's parameter that is swept; nil: its kind's (see `defaultParameter`)
        public var parameter: String?
        public var start: Double
        public var stop: Double
        /// The step from each value to the next (its sign does not matter: the values run from start towards stop)
        public var step: Double

        public init(elementID: UUID?, parameter: String? = nil, start: Double, stop: Double, step: Double) {
            self.elementID = elementID
            self.parameter = parameter
            self.start = start
            self.stop = stop
            self.step = step
        }

        /// The parameter a sweep of a part of `kind` steps when none is named: a DC source's voltage or current (an AC
        /// source's offset), a resistor's resistance, a potentiometer's position; nil for a part with nothing to sweep
        public static func defaultParameter(_ kind: ElementKind) -> String? {
            switch kind {
            case .dcVoltage: return "voltage"
            case .acVoltage: return "offset"
            case .currentSource: return "current"
            case .resistor: return "resistance"
            case .potentiometer: return "position"
            default: return nil
            }
        }

        /// Whether SPICE's .dc can sweep this axis of `circuit`: the temperature, a DC voltage or current source's
        /// value, or a resistor's resistance
        public func isSpice(in circuit: Circuit) -> Bool {
            guard let elementID else { return true }
            guard let element = circuit[elementID], let key = Self.defaultParameter(element.kind) else { return false }
            return [.dcVoltage, .currentSource, .resistor].contains(element.kind) && (parameter ?? key) == key
        }

        /// The most values an axis has
        public static let maxCount = 100_001

        /// The values, counted as ngspice counts them (dctrcurv.c): from `start`, adding `step` each time, while not
        /// past `stop` by more than rounding; empty when the step is zero or not finite
        public var values: [Double] {
            guard start.isFinite, stop.isFinite, step.isFinite, step != 0 else { return [] }
            let direction: Double = stop >= start ? 1 : -1
            let increment = abs(step) * direction
            var result: [Double] = []
            var value = start
            while direction * (value - stop) <= Double.ulpOfOne * 1e3 && result.count < Self.maxCount {
                result.append(value)
                value += increment
            }
            return result
        }

        /// `circuit` with this axis at `value`; nil when the circuit has no such part or parameter
        public func applied(_ value: Double, to circuit: Circuit) -> Circuit? {
            var changed = circuit
            guard let elementID else {
                changed.settings.temperature = value
                return changed
            }
            guard let index = circuit.index(of: elementID),
                  let key = parameter ?? Self.defaultParameter(circuit.elements[index].kind),
                  circuit.elements[index].kind.params.contains(where: { $0.key == key }) else { return nil }
            changed.elements[index][param: key] = value
            return changed
        }

        /// What the axis sweeps, for a plot's axis: the part's name (and the parameter, when not its kind's own) and
        /// the unit
        public func label(in circuit: Circuit) -> (name: String, unit: String) {
            guard let elementID else { return ("Temperature", "°C") }
            guard let element = circuit[elementID] else { return ("?", "") }
            let own = Self.defaultParameter(element.kind)
            let key = parameter ?? own ?? ""
            let spec = element.kind.params.first { $0.key == key }
            let name = element.name.isEmpty ? element.kind.displayName : element.name
            return (key == own ? name : "\(name) \(spec?.name ?? key)", spec?.unit ?? "")
        }
    }

    /// The axis each curve runs along
    public var primary: Axis
    /// The axis that gives a curve for each of its values, if any
    public var secondary: Axis?

    public init(primary: Axis, secondary: Axis? = nil) {
        self.primary = primary
        self.secondary = secondary
    }

    /// The sweep as `circuit` can still run it: nil once the part its first axis steps is gone, and without its second
    /// axis once that one's is
    public func kept(in circuit: Circuit) -> DCSweep? {
        func present(_ axis: Axis) -> Bool { axis.elementID.map { circuit[$0] != nil } ?? true }
        guard present(primary) else { return nil }
        return DCSweep(primary: primary, secondary: secondary.flatMap { present($0) ? $0 : nil })
    }

    /// The most points a sweep solves: the two axes' counts multiplied
    public static let maxPoints = 200_000

    /// Why the sweep cannot run on `circuit`, or nil when it can
    public func problem(in circuit: Circuit) -> String? {
        for (axis, name) in [(primary, "sweep"), (secondary, "second sweep")] {
            guard let axis else { continue }
            guard axis.start.isFinite, axis.stop.isFinite, axis.step.isFinite else { return "The \(name)'s start, stop and step should be numbers." }
            guard axis.step != 0 else { return "The \(name)'s step should not be zero." }
            guard axis.applied(axis.start, to: circuit) != nil else {
                return axis.elementID.flatMap { circuit[$0] } == nil ? "The \(name)'s part is not in the circuit."
                    : "The \(name)'s part has no such value to sweep."
            }
        }
        // (counted from the ranges: an axis's values stop at `Axis.maxCount`)
        func count(_ axis: Axis) -> Double { (abs(axis.stop - axis.start) / abs(axis.step)).rounded(.down) + 1 }
        let points = count(primary) * (secondary.map(count) ?? 1)
        if points > Double(Self.maxPoints) { return "The sweep has \(String(format: "%.0f", points)) points: at most \(Self.maxPoints)." }
        if let secondary, secondary.elementID == primary.elementID, secondary.parameter == primary.parameter {
            return "The two sweeps should step different things."
        }
        return nil
    }
}

/// What a DC sweep found: for each curve (one for each value of the second axis, or one in all) and each of its points
/// (the first axis's values), every node's voltage and every part's voltage and current
public struct DCSweepResult: Sendable {
    /// The first axis's values: each curve's points
    public var values: [Double] = []
    /// The second axis's values, one for each curve; empty without a second axis (one curve)
    public var curveValues: [Double] = []

    public struct Curve: Sendable {
        /// At each point: every node's voltage (node 0 is ground)
        public var nodeVoltages: [[Double]] = []
        /// At each point: the voltage across every part of the circuit (as `Simulator.voltageAcross`) and its current
        public var voltages: [[Double]] = []
        public var currents: [[Double]] = []
        /// At each point: whether the circuit was solved there (Newton-Raphson converged and the solution stays)
        public var converged: [Bool] = []
    }

    public var curves: [Curve] = []
    /// The nodes of each part's terminals
    public var elementNodes: [[Int]] = []
    /// What kept the sweep from running, or went wrong during it
    public var problems: [String] = []
    /// True when the sweep was stopped before its end (`shouldStop`)
    public var stopped = false

    /// How many points were not solved
    public var unconverged: Int { curves.reduce(0) { $0 + $1.converged.filter { !$0 }.count } }

    /// A part's voltage, current or power along a curve (its resistance as voltage over current)
    public func values(_ quantity: Quantity, of element: Int, curve: Int) -> [Double] {
        guard curve < curves.count else { return [] }
        let c = curves[curve]
        return c.voltages.indices.map { k in
            guard element < c.voltages[k].count else { return 0 }
            let (v, i) = (c.voltages[k][element], c.currents[k][element])
            switch quantity {
            case .voltage: return v
            case .current: return i
            case .power: return v * i
            case .resistance: return abs(i) > 1e-15 ? v / i : .infinity
            }
        }
    }

    /// The voltage of a part's terminal along a curve
    public func terminalVoltages(_ element: Int, _ terminal: Int, curve: Int) -> [Double] {
        guard curve < curves.count, element < elementNodes.count, terminal < elementNodes[element].count else { return [] }
        let node = elementNodes[element][terminal]
        return curves[curve].nodeVoltages.map { node < $0.count ? $0[node] : 0 }
    }
}

extension Circuit {
    /// The circuit as a DC analysis sees it, part for part (the same parts in the same order, so indices stay): each
    /// inductor a 0 V source (a short whose current is still read), each signal source at rest (an AC source at its
    /// offset, a square wave at its low level, noise and audio silent). Capacitors stay: at DC nothing flows in them.
    func atDC() -> Circuit {
        var result = self
        for i in result.elements.indices {
            switch result.elements[i].kind {
            case .inductor:
                // (minus at the inductor's first terminal: the source's current is the inductor's, from its first
                // terminal to its second)
                result.elements[i].kind = .dcVoltage
                result.elements[i].params = ["voltage": 0]
            case .acVoltage, .noiseVoltage:
                result.elements[i][param: "amplitude"] = 0
            case .audioInput, .microphone, .electretMic, .pickup:
                result.elements[i][param: "level"] = 0
            case .balancedCable:
                result.elements[i][param: "hum"] = 0
            case .squareVoltage:
                result.elements[i][param: "high"] = result.elements[i][param: "low"]
            default:
                break
            }
        }
        return result
    }
}

extension Simulator {
    /// How many times a static simulator solves a point before it gives up on its solution staying
    static let dcSolves = 40

    /// Solves a static simulator's circuit (see `init(dc:)`) until the solution stays from one solve to the next: the
    /// second solve refines the first (Newton-Raphson stops within a millionth of the answer, and converges
    /// quadratically from there) and lets parts with a state of their own (a Schmitt trigger, a comparator's
    /// hysteresis) take the state the solution puts them in. False when Newton-Raphson did not converge, or the
    /// solution keeps moving (an oscillator has no DC solution).
    @discardableResult
    public func solveDC() -> Bool {
        guard isStatic, !isFailed else { return false }
        var previous = x
        for solve in 0..<Self.dcSolves {
            let failures = convergenceFailures
            step()
            if isFailed { return false }
            let converged = convergenceFailures == failures
            var stays = solve > 0 && previous.count == x.count
            if stays {
                for k in x.indices where abs(x[k] - previous[k]) > 1e-12 + 1e-10 * abs(x[k]) {
                    stays = false
                    break
                }
            }
            if converged && stays { return true }
            previous = x
        }
        return false
    }

    /// Runs a DC sweep of `circuit`: at each point of each curve, in order, `visit` is given the static simulator
    /// solved there (to read voltages and currents from, as from any simulator) and whether it was solved. Each curve
    /// starts from rest, and each of its points from the solution of the one before, as SPICE's .dc does, so a circuit
    /// with hysteresis is traced in the direction of the sweep. Returns what kept the sweep from running (nothing was
    /// visited) or stopped it.
    @discardableResult
    public static func sweepDC(_ circuit: Circuit, _ sweep: DCSweep, shouldStop: () -> Bool = { false },
                               visit: (_ curve: Int, _ point: Int, _ simulator: Simulator, _ converged: Bool) -> Void) -> [String] {
        if let problem = sweep.problem(in: circuit) { return [problem] }
        var base = circuit
        base.scopes = []
        base.sequence = nil
        let values = sweep.primary.values
        let outer = sweep.secondary?.values ?? [0]
        var simulator: Simulator?
        for (c, outerValue) in outer.enumerated() {
            var curveCircuit = base
            if let secondary = sweep.secondary {
                guard let applied = secondary.applied(outerValue, to: base) else { return ["The second sweep's part is not in the circuit."] }
                curveCircuit = applied
            }
            for (k, value) in values.enumerated() {
                if shouldStop() { return ["Stopped."] }
                guard let pointCircuit = sweep.primary.applied(value, to: curveCircuit) else { return ["The sweep's part is not in the circuit."] }
                if let existing = simulator {
                    // (a parameter that changes the equations' shape, as a resistance given to a transistor, loads anew)
                    if !existing.updateParameters(pointCircuit) { existing.load(pointCircuit) }
                    if k == 0 { existing.reset() }
                } else {
                    simulator = Simulator(dc: pointCircuit)
                }
                guard let simulator else { continue }
                if simulator.isFailed { return simulator.problems }
                var converged = simulator.solveDC()
                if simulator.isFailed { return simulator.problems }
                if !converged {
                    // once more from rest, as SPICE falls back to a fresh operating point
                    simulator.reset()
                    converged = simulator.solveDC()
                    if simulator.isFailed { return simulator.problems }
                }
                visit(c, k, simulator, converged)
            }
        }
        return []
    }

    /// A DC sweep of `circuit`, every node's voltage and every part's voltage and current kept at every point
    public static func dcSweep(_ circuit: Circuit, _ sweep: DCSweep, shouldStop: () -> Bool = { false }) -> DCSweepResult {
        var result = DCSweepResult()
        result.values = sweep.primary.values
        result.curveValues = sweep.secondary?.values ?? []
        let count = circuit.elements.count
        let problems = sweepDC(circuit, sweep, shouldStop: shouldStop) { curve, _, simulator, converged in
            if curve >= result.curves.count {
                result.curves.append(DCSweepResult.Curve())
                if result.elementNodes.isEmpty { result.elementNodes = (0..<count).map { simulator.nodes(of: $0) } }
            }
            result.curves[curve].nodeVoltages.append((0..<simulator.nodeCount).map { simulator.nodeVoltage($0) })
            result.curves[curve].voltages.append((0..<count).map { simulator.voltageAcross($0) })
            result.curves[curve].currents.append((0..<count).map { simulator.current($0) })
            result.curves[curve].converged.append(converged)
        }
        result.stopped = problems == ["Stopped."]
        result.problems = result.stopped ? [] : problems
        return result
    }

    /// The circuit's operating point at DC (SPICE's .op): a static simulator solved from rest, to read voltages and
    /// currents from; nil when it cannot be solved
    public static func operatingPoint(_ circuit: Circuit) -> Simulator? {
        var base = circuit
        base.scopes = []
        base.sequence = nil
        let simulator = Simulator(dc: base)
        guard !simulator.isFailed, simulator.solveDC() else { return nil }
        return simulator
    }
}
