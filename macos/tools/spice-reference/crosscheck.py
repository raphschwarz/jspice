"""Reference waveforms for JSpice's analog engine from ngspice.

Each case is a circuit as JSpice netlist parts (an example from Examples.swift, read from the source, or one defined
here). It is translated into a SPICE deck whose device models are JSpice's own equations (Shockley diodes, Ebers-Moll
transistors, level-1 MOSFETs, JSpice's op-amp macromodel as behavioural sources, junction capacitances and stored
charge as SPICE's), run in ngspice with tight tolerances, and the probed node voltages are sampled. A case may run at
another temperature than the parts' nominal 27 °C. The result, Tests/CircuitKitTests/Fixtures/spice-reference.json,
is what SpiceCrossCheckTests compares JSpice with: so differences measure JSpice's numerics, not its models.

python3 crosscheck.py            # writes the fixture (needs ngspice)
python3 crosscheck.py --ac       # small-signal: ngspice's operating point and .ac sweep, spice-ac-reference.json
python3 crosscheck.py --devices  # devices at DC: ngspice's .dc sweeps of transistors' currents, spice-device-reference.json
python3 crosscheck.py --netlists # SPICE decks as written (controlled sources, subcircuits), which JSpice imports and runs,
                                 # spice-netlist-reference.json
python3 crosscheck.py --dc       # DC sweeps: ngspice's .dc of whole circuits (a source, a resistor or the temperature
                                 # stepped, one or two nested), spice-dc-reference.json

Bipolar transistors are written as their whole Gummel-Poon card, the model JSpice implements as ngspice does, so a
manufacturer's card can be checked here as it is.
"""
import json, math, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '../..'))
SOURCES = os.path.join(ROOT, 'Sources/CircuitKit')
FIXTURE = os.path.join(ROOT, 'Tests/CircuitKitTests/Fixtures/spice-reference.json')
AC_FIXTURE = os.path.join(ROOT, 'Tests/CircuitKitTests/Fixtures/spice-ac-reference.json')
DEVICE_FIXTURE = os.path.join(ROOT, 'Tests/CircuitKitTests/Fixtures/spice-device-reference.json')
NETLIST_FIXTURE = os.path.join(ROOT, 'Tests/CircuitKitTests/Fixtures/spice-netlist-reference.json')
DC_FIXTURE = os.path.join(ROOT, 'Tests/CircuitKitTests/Fixtures/spice-dc-reference.json')
KQ = 1.38064852e-23 / 1.6021766208e-19  # ngspice's k/q (const.h)
NOMINAL_KELVIN = 300.15  # Simulator.nominalKelvin
VT = KQ * NOMINAL_KELVIN  # Simulator.thermalVoltage: kT/q at 27 °C
LED_FORWARD = [1.9, 2.2, 3.0, 2.0, 3.0]  # LEDColor: red, green, blue, yellow, white

# MARK: - Reading JSpice's sources

def number(text):
    return float(text.replace('_', ''))

def swift_dictionary(text):
    """["a": 1, "b": 2e-3] -> dict"""
    return {k: number(v) for k, v in re.findall(r'"(\w+)":\s*(-?[\d._eE+-]+)', text)}

def cases_of(block):
    """The `case .x, .y:` blocks of a Swift switch body, as {kind: text}"""
    result = {}
    parts = re.split(r'\n\s*case ((?:\.\w+,?\s*)+):', '\n' + block)
    for i in range(1, len(parts), 2):
        for kind in re.findall(r'\.(\w+)', parts[i]):
            result[kind] = parts[i + 1]
    return result

element = open(os.path.join(SOURCES, 'Element.swift')).read()
params_body = element[element.index('public var params: [ParamSpec] {'):element.index('/// One component on the schematic')]
DEFAULTS = {kind: {k: number(v) for k, v in re.findall(r'ParamSpec\("(\w+)",\s*"[^"]*",[^\n]*?default: (-?[\d._eE+-]+)', text)}
            for kind, text in cases_of(params_body).items()}
# a bipolar transistor's Gummel-Poon parameters are kept in a list of their own
gp_body = element[element.index('static let gummelPoonParams'):]
gp_body = gp_body[:gp_body.index('\n    ]\n')]
GP_DEFAULTS = {k: number(v) for k, v in re.findall(r'ParamSpec\("(\w+)",\s*"[^"]*",[^\n]*?default: (-?[\d._eE+-]+)', gp_body)}
for kind in ('npn', 'pnp'): DEFAULTS[kind].update(GP_DEFAULTS)
# and a diode's, past the parameters of each kind
diode_body = element[element.index('static let diodeCardParams'):]
diode_body = diode_body[:diode_body.index('\n    ]\n')]
DIODE_DEFAULTS = {k: number(v) for k, v in re.findall(r'ParamSpec\("(\w+)",\s*"[^"]*",[^\n]*?default: (-?[\d._eE+-]+)', diode_body)}
for kind in ('diode', 'zener', 'led'): DEFAULTS[kind].update(DIODE_DEFAULTS)
# a MOSFET's
mos_body = element[element.index('static let mosfetCardParams'):]
mos_body = mos_body[:mos_body.index('\n    ]\n')]
for kind in ('nmos', 'pmos'):
    DEFAULTS[kind].update({k: number(v) for k, v in re.findall(r'ParamSpec\("(\w+)",\s*"[^"]*",[^\n]*?default: (-?[\d._eE+-]+)', mos_body)})
# and a JFET's
jfet_body = element[element.index('static let jfetCardParams'):]
jfet_body = jfet_body[:jfet_body.index('\n    ]\n')]
for kind in ('njfet', 'pjfet'):
    DEFAULTS[kind].update({k: number(v) for k, v in re.findall(r'ParamSpec\("(\w+)",\s*"[^"]*",[^\n]*?default: (-?[\d._eE+-]+)', jfet_body)})
# GummelPoon.card: SPICE's names for JSpice's keys
GP_CARD = [('IS', 'saturationCurrent'), ('BF', 'beta'), ('NF', 'nf'), ('VAF', 'vaf'), ('IKF', 'ikf'), ('ISE', 'ise'), ('NE', 'ne'),
           ('BR', 'br'), ('NR', 'nr'), ('VAR', 'var'), ('IKR', 'ikr'), ('ISC', 'isc'), ('NC', 'nc'), ('NKF', 'nkf'),
           ('RB', 'rb'), ('IRB', 'irb'), ('RBM', 'rbm'), ('RE', 're'), ('RC', 'rc'),
           ('CJE', 'cje'), ('VJE', 'vje'), ('MJE', 'mje'), ('TF', 'tf'), ('XTF', 'xtf'), ('VTF', 'vtf'), ('ITF', 'itf'),
           ('CJC', 'cjc'), ('VJC', 'vjc'), ('MJC', 'mjc'), ('XCJC', 'xcjc'), ('TR', 'tr'), ('FC', 'fc'),
           ('XTB', 'xtb'), ('EG', 'eg'), ('XTI', 'xti'), ('KF', 'kf'), ('AF', 'af'),
           ('PTF', 'ptf'), ('ISS', 'iss'), ('NS', 'ns'), ('CJS', 'cjs'), ('VJS', 'vjs'), ('MJS', 'mjs'), ('SUBS', 'subs'),
           ('TRB1', 'trb1'), ('TRB2', 'trb2'), ('TRM1', 'trm1'), ('TRM2', 'trm2'), ('TRE1', 'tre1'), ('TRE2', 'tre2'),
           ('TRC1', 'trc1'), ('TRC2', 'trc2')]
models_body = element[element.index('public var models: [PartModel] {'):]
models_body = models_body[:models_body.index('\n    }\n')]
MODELS = {}
for kind, text in cases_of(models_body).items():
    for name, values in re.findall(r'PartModel\(name: "([^"]+)".*?values: (\[[^\]]*\])', text, re.S):
        MODELS[(kind, name)] = swift_dictionary(values)

def example_parts(example_id):
    """A netlist example's parts, read from Examples.swift (its parts may come from a function of the examples, given
    one of them: the Fuzz Face's guitar)"""
    source = open(os.path.join(SOURCES, 'Examples.swift')).read()
    start = source.index('id: "%s"' % example_id)
    end = source.index('scopes:', start)
    text = source[start:end]
    shared = re.search(r'(\w+)\(guitar: (NetlistPart\(.*?\]\))\)', text, re.S)
    if shared:
        body = source[source.index('static func %s(' % shared.group(1)):]
        body = body[:body.index('\n    }\n')]
        text = body.replace('guitar,', shared.group(2) + ',', 1)
    parts = []
    for match in re.finditer(r'NetlistPart\(kind: \.(\w+), name: "(\w+)"(.*?)connections: (\[[^\]]*\])\)', text, re.S):
        kind, name, middle, connections = match.groups()
        params = {}
        model = re.search(r'model\(\.(\w+), "([^"]+)"\)', middle)
        if model: params.update(MODELS[(model.group(1), model.group(2))])
        literal = re.search(r'params: (\[[^\]]*\])', middle)
        if literal: params.update(swift_dictionary(literal.group(1)))
        parts.append(dict(kind=kind, name=name, params=params,
                          connections=dict(re.findall(r'"(\w+)":\s*"([^"]+)"', connections))))
    return parts

def param(part, key):
    if key in part['params']: return part['params'][key]
    return DEFAULTS.get(part['kind'], {}).get(key, 0.0)

# MARK: - SPICE

def net(name):
    return '0' if name in ('GND', '0') else 'n_' + re.sub(r'\W', '_', name)

def temperature_options(temperature):
    """ngspice at the circuit's temperature: JSpice's thermal voltage is kT/q with ngspice's constants, at 27 °C nominal"""
    return '.options temp=%.12g tnom=27' % temperature

def bipolar_card(p):
    """A transistor's whole Gummel-Poon card (RBM left out at 0, which is RB)"""
    words = []
    for name, key in GP_CARD:
        value = param(p, key)
        if name == 'RBM' and value <= 0: continue
        words.append('%s=%.12g' % (name, value))
    return ' '.join(words)

def diode_card(p, kind):
    """A diode's whole card (SpiceDiode.card): an LED's IS from its colour unless given, a Zener's BV its breakdown, BV,
    NBV and the knees left out at 0 (none, N, none)"""
    words = []
    for name, key in [('IS', 'saturationCurrent'), ('N', 'emission'), ('RS', 'rs'), ('CJO', 'cj0'), ('VJ', 'vj'), ('M', 'm'),
                      ('FC', 'fc'), ('TT', 'tt'), ('BV', 'breakdown' if kind == 'zener' else 'bv'), ('IBV', 'ibv'),
                      ('NBV', 'nbv'), ('IKF', 'ikf'), ('IKR', 'ikr'), ('EG', 'eg'), ('XTI', 'xti'), ('KF', 'kf'), ('AF', 'af')]:
        value = param(p, key)
        if name == 'IS' and kind == 'led' and value <= 0:
            value = 0.01 / math.exp(LED_FORWARD[int(param(p, 'color'))] / (param(p, 'emission') * VT))
        if name in ('BV', 'NBV', 'IKF', 'IKR', 'RS') and value <= 0: continue
        words.append('%s=%.12g' % (name, abs(value)))
    # the sidewall's, recombination and tunnelling currents and the temperature coefficients where they are off their
    # defaults (ngspice has these currents only when given; NS given is the sidewall's own characteristic), the sidewall's
    # for the whole perimeter (PJ 1)
    for name, key in [('JSW', 'isw'), ('NS', 'ns'), ('CJP', 'cjsw'), ('PHP', 'vjsw'), ('MJSW', 'mjsw'), ('FCS', 'fcs'),
                      ('ISR', 'isr'), ('NR', 'nr'), ('JTUN', 'jtun'), ('JTUNSW', 'jtunsw'), ('NTUN', 'ntun'),
                      ('XTITUN', 'xtitun'), ('KEG', 'keg'), ('TCV', 'tcv'), ('TRS1', 'trs1'), ('TRS2', 'trs2'),
                      ('TTT1', 'ttt1'), ('TTT2', 'ttt2'), ('TM1', 'tm1'), ('TM2', 'tm2')]:
        value = param(p, key)
        if value != DEFAULTS[kind][key]: words.append('%s=%.12g' % (name, value))
    if any(param(p, key) > 0 for key in ('isw', 'cjsw', 'jtunsw')): words.append('PJ=1')
    return ' '.join(words)

def jfet_card(p):
    """A JFET's whole card (SpiceJFET.card): BETA from IDSS, with the gate at the source in saturation, and B's doping
    tail; BETATCE in place of BEX when given"""
    vto = min(param(p, 'pinchOff'), -0.01)
    b = param(p, 'b') if param(p, 'b') > 0 else 1
    b_factor = (1 - b) / (max(param(p, 'pb'), 0.01) - vto)
    beta = max(param(p, 'idss'), 1e-12) / (vto * vto * (b - b_factor * vto))
    words = ['VTO=%.12g' % vto, 'BETA=%.12g' % beta]
    for name, key in [('LAMBDA', 'lambda'), ('B', 'b'), ('RD', 'rd'), ('RS', 'rs'), ('IS', 'saturationCurrent'), ('CGS', 'cgs'),
                      ('CGD', 'cgd'), ('PB', 'pb'), ('FC', 'fc'), ('TCV', 'tcv'), ('XTI', 'xti'), ('EG', 'eg'), ('KF', 'kf'),
                      ('AF', 'af')]:
        words.append('%s=%.12g' % (name, param(p, key)))
    if param(p, 'betatce') != 0:
        words.append('BETATCE=%.12g' % param(p, 'betatce'))
    else:
        words.append('BEX=%.12g' % param(p, 'bex'))
    # the channel's noise from its charge (NLEV 3, GDSNOI) where asked for
    if param(p, 'nlev') >= 3:
        words.append('NLEV=3 GDSNOI=%.12g' % param(p, 'gdsnoi'))
    return ' '.join(words)

MOS_LEVEL_CARD = {2: [('U0', 'u0'), ('XJ', 'xj'), ('VMAX', 'vmax'), ('NFS', 'nfs'), ('DELTA', 'delta'), ('UCRIT', 'ucrit'),
                      ('UEXP', 'uexp'), ('NEFF', 'neff')],
                  3: [('U0', 'u0'), ('XJ', 'xj'), ('VMAX', 'vmax'), ('NFS', 'nfs'), ('DELTA', 'delta'), ('LD', 'ld'), ('THETA', 'theta'),
                      ('ETA', 'eta'), ('KAPPA', 'kappa')]}

def mosfet_size(p):
    """The channel's width and length a MOSFET's card is written for (SpiceMOSFET.size): 1 m by 1 m for level 1, whose
    card is the transistor's own totals; the effective ones for levels 2 and 3"""
    if round(param(p, 'level') or 1) <= 1: return 1.0, 1.0
    return param(p, 'w') or 1e-4, param(p, 'l') or 1e-4

def mosfet_own_source(p):
    return param(p, 'saturationCurrentS') > 0 and param(p, 'saturationCurrentS') != param(p, 'saturationCurrent')

def mosfet_card(p, kind):
    """A MOSFET's whole card (SpiceMOSFET.cardText). Level 1's is for a transistor with W and L of 1 m: KP is its beta,
    the overlap capacitances per metre its own, TOX its gate oxide's capacitance. Levels 2 and 3 keep their channel's
    size. Sidewall capacitances are CJSW of 1 F/m for perimeters of their own values, and a bulk-source junction with
    its own saturation current JS of 1 A/m² for areas of the two currents."""
    t = -1 if kind == 'pmos' else 1
    level = int(round(param(p, 'level') or 1))
    w, l = mosfet_size(p)
    words = ['LEVEL=%d' % level, 'VTO=%.12g' % (t * param(p, 'threshold')), 'KP=%.12g' % (param(p, 'beta') * l / w)]
    for name, key in [('LAMBDA', 'lambda'), ('GAMMA', 'gamma'), ('PHI', 'phi'), ('RD', 'rd'), ('RS', 'rs'),
                      ('IS', 'saturationCurrent'), ('CBD', 'cbd'), ('CBS', 'cbs'), ('PB', 'pb'), ('MJ', 'mj'), ('FC', 'fc'),
                      ('CGSO', 'cgs'), ('CGDO', 'cgd'), ('CGBO', 'cgb'), ('KF', 'kf'), ('AF', 'af')]:
        if name == 'LAMBDA' and level == 3: continue
        if name == 'IS' and mosfet_own_source(p): continue
        over = {'CGSO': w, 'CGDO': w, 'CGBO': l, 'KF': w * l}.get(name, 1)
        words.append('%s=%.12g' % (name, param(p, key) / over))
    if mosfet_own_source(p): words.append('JS=1')
    if param(p, 'cox') > 0:
        words.append('TOX=%.12g' % (3.9 * 8.854214871e-12 * w * l / param(p, 'cox')))
    if param(p, 'cbdsw') > 0 or param(p, 'cbssw') > 0:
        words.append('CJSW=1 MJSW=%.12g' % param(p, 'mjsw'))
    for name, key in MOS_LEVEL_CARD.get(level, []):
        words.append('%s=%.12g' % (name, param(p, key)))
    if level > 1 and param(p, 'nsub') > 0:
        words.append('NSUB=%.12g' % param(p, 'nsub'))
    return ' '.join(words)

def mosfet_instance(p):
    """The instance line's parameters that go with the card (SpiceMOSFET.instanceText)"""
    level = int(round(param(p, 'level') or 1))
    w, l = mosfet_size(p)
    words = ['L=1 W=1'] if level == 1 else ['L=%.12g W=%.12g' % (l + (2 * param(p, 'ld') if level == 3 else 0), w)]
    if param(p, 'cbdsw') > 0 or param(p, 'cbssw') > 0:
        words.append('PD=%.12g PS=%.12g' % (param(p, 'cbdsw'), param(p, 'cbssw')))
    if mosfet_own_source(p):
        words.append('AD=%.12g AS=%.12g' % (param(p, 'saturationCurrent'), param(p, 'saturationCurrentS')))
    return ' '.join(words)

def saturating_inductor(n, a, b, l0, isat, fraction):
    """An inductor whose core saturates, as JSpice has it: the flux λ, the integral of its voltage (a 1 F capacitor
    charged by it), and its current i(λ) = λ / Lsat − (1/Lsat − 1/L0) λsat tanh(λ / λsat)"""
    lsat = l0 * min(max(fraction, 1e-6), 1)
    saturation = l0 * isat
    flux = 'n_%s_flux' % n
    return ['G%s_flux 0 %s %s %s 1' % (n, flux, a, b), 'C%s_flux %s 0 1 IC=0' % (n, flux),
            'B%s %s %s I=V(%s)/%.12g-%.12g*tanh(V(%s)/%.12g)' % (n, a, b, flux, lsat, (1 / lsat - 1 / l0) * saturation, flux,
                                                             saturation)]

def spice_deck(parts, duration, probes, step, temperature=27):
    lines, models = spice_elements(parts, temperature=temperature)
    data = tempfile.mktemp(suffix='.txt')
    lines += models
    lines += ['.tran %.6g %.12g 0 %.6g uic' % (step, duration, step), '.control', 'run',
              'wrdata %s %s' % (data, ' '.join('v(%s)' % net(x) for x in probes)), 'quit', '.endc', '.end']
    return '\n'.join(lines) + '\n', data

def spice_elements(parts, ac_source=None, temperature=27):
    """The deck's options and element lines, and its models; `ac_source` is the source driven in an AC analysis"""
    lines = ['* JSpice cross-check', '.options reltol=1e-6 abstol=1e-13 vntol=1e-8 gmin=1e-12 method=gear maxord=2 itl4=200',
             temperature_options(temperature)]
    models = []
    for p in parts:
        k, n, c = p['kind'], p['name'], p['connections']
        pin = lambda t: net(c.get(t, 'nc_%s_%s' % (n, t)))
        if k == 'resistor':
            lines.append('R%s %s %s %.12g' % (n, pin('a'), pin('b'), max(param(p, 'resistance'), 1e-9)))
        elif k == 'potentiometer':
            total = max(param(p, 'resistance'), 1e-3)
            position = min(1, max(0, param(p, 'position')))
            if param(p, 'taper') >= 0.5: position = (10 ** (2 * position) - 1) / 99
            floor = total * 1e-4 + 1e-3
            lines.append('R%s_u %s %s %.12g' % (n, pin('a'), pin('wiper'), max(total * position, floor)))
            lines.append('R%s_l %s %s %.12g' % (n, pin('wiper'), pin('b'), max(total * (1 - position), floor)))
        elif k == 'capacitor':
            lines.append('C%s %s %s %.12g IC=%.12g' % (n, pin('a'), pin('b'), param(p, 'capacitance'), param(p, 'initialVoltage')))
        elif k == 'inductor':
            if param(p, 'saturationCurrent') > 0:
                lines += saturating_inductor(n, pin('a'), pin('b'), max(param(p, 'inductance'), 1e-15),
                                             param(p, 'saturationCurrent'), param(p, 'saturatedFraction'))
            else:
                lines.append('L%s %s %s %.12g IC=0' % (n, pin('a'), pin('b'), max(param(p, 'inductance'), 1e-15)))
        elif k == 'dcVoltage':
            lines.append('V%s %s %s DC %.12g' % (n, pin('plus'), pin('minus'), param(p, 'voltage')))
        elif k == 'acVoltage':
            lines.append('V%s %s %s SIN(%.12g %.12g %.12g 0 0 %.12g)' % (n, pin('plus'), pin('minus'), param(p, 'offset'),
                         param(p, 'amplitude'), param(p, 'frequency'), param(p, 'phase')))
        elif k == 'squareVoltage':
            period = 1 / param(p, 'frequency')
            edge = period * 1e-6
            lines.append('V%s %s %s PULSE(%.12g %.12g 0 %.6g %.6g %.12g %.12g)' % (n, pin('plus'), pin('minus'),
                         param(p, 'low'), param(p, 'high'), edge, edge, param(p, 'duty') * period - edge, period))
        elif k == 'currentSource':
            # JSpice's current leaves its plus terminal: SPICE's n- (the current runs through the source from n+ to n-)
            lines.append('I%s %s %s DC %.12g' % (n, pin('minus'), pin('plus'), param(p, 'current')))
        elif k in ('diode', 'led', 'zener'):
            models.append('.model D_%s D(%s)' % (n, diode_card(p, k)))
            lines.append('D%s %s %s D_%s' % (n, pin('anode'), pin('cathode'), n))
        elif k in ('npn', 'pnp'):
            models.append('.model Q_%s %s(%s)' % (n, k.upper(), bipolar_card(p)))
            substrate = pin('substrate') + ' ' if param(p, 'substrate') >= 0.5 else ''
            lines.append('Q%s %s %s %s %sQ_%s' % (n, pin('collector'), pin('base'), pin('emitter'), substrate, n))
        elif k in ('nmos', 'pmos'):
            models.append('.model M_%s %s(%s)' % (n, k.upper(), mosfet_card(p, k)))
            bulk = pin('bulk') if param(p, 'bulk') >= 0.5 else pin('source')
            lines.append('M%s %s %s %s %s M_%s %s' % (n, pin('drain'), pin('gate'), pin('source'), bulk, n, mosfet_instance(p)))
        elif k in ('njfet', 'pjfet'):
            models.append('.model J_%s %s(%s)' % (n, 'NJF' if k == 'njfet' else 'PJF', jfet_card(p)))
            lines.append('J%s %s %s %s J_%s' % (n, pin('drain'), pin('gate'), pin('source'), n))
        elif k == 'opAmp':
            gain, limit, gbw = max(param(p, 'gain'), 1), max(param(p, 'limit'), 0.01), param(p, 'gbw')
            slew, offset = param(p, 'slewRate') * 1e6, param(p, 'offset')
            vd = '(v(%s)-v(%s)+%.12g)' % (pin('plus'), pin('minus'), offset)
            if gbw <= 0:
                lines.append('B%s %s 0 V=%.12g*tanh(%.12g*%s/%.12g)' % (n, pin('out'), limit, gain, vd, limit))
            else:
                w = 2 * math.pi * gbw
                tau = gain / w
                stage = 'n_%s_stage' % n
                drive = '%.12g*tanh(%s*%.12g/%.12g)' % (slew, vd, w, slew) if slew > 0 else '%.12g*%s' % (w, vd)
                bound = 3 * limit
                # the internal stage integrates the drive, a pole at gbw/gain; JSpice clamps it to three times the swing
                # after each step, here a steep smooth limit holds it there (a hard switch stalls ngspice)
                lines.append('B%s_drive 0 %s I=%s' % (n, stage, drive))
                lines.append('B%s_clamp %s 0 I=1e9*(0.01*ln(1+exp((v(%s)-%.12g)/0.01))-0.01*ln(1+exp((-v(%s)-%.12g)/0.01)))' % (
                    n, stage, stage, bound, stage, bound))
                lines.append('C%s_stage %s 0 1 IC=0' % (n, stage))
                lines.append('R%s_stage %s 0 %.12g' % (n, stage, tau))
                lines.append('B%s %s 0 V=%.12g*tanh(v(%s)/%.12g)' % (n, pin('out'), limit, stage, limit))
        elif k in ('triode', 'pentode'):
            # Koren's equations, as Tubes.swift: plate (and screen) current, grid current, the electrode capacitances
            g, pl, ca = pin('grid'), pin('plate'), pin('cathode')
            mu, ex, kg1, kp, kvb, rgi = (param(p, x) for x in ('mu', 'ex', 'kg1', 'kp', 'kvb', 'rgi'))
            vg, vp = 'V(%s,%s)' % (g, ca), 'V(%s,%s)' % (pl, ca)
            if k == 'triode':
                e1 = '%s/%.12g*ln(1+exp(%.12g*(1/%.12g+%s/sqrt(%.12g+%s*%s))))' % (vp, kp, kp, mu, vg, kvb, vp, vp)
                lines.append('B%s_p %s %s I=2*pwr(max(%s,0),%.12g)/%.12g' % (n, pl, ca, e1, ex, kg1))
            else:
                sc = pin('screen')
                vs = 'max(V(%s,%s),1e-3)' % (sc, ca)
                e1 = '%s/%.12g*ln(1+exp(%.12g*(1/%.12g+%s/%s)))' % (vs, kp, kp, mu, vg, vs)
                lines.append('B%s_p %s %s I=2*pwr(max(%s,0),%.12g)/%.12g*atan(max(%s,0)/%.12g)' % (n, pl, ca, e1, ex, kg1, vp, kvb))
                lines.append('B%s_s %s %s I=pwr(max(%s+V(%s,%s)/%.12g,0),%.12g)/%.12g' % (n, sc, ca, vg, sc, ca, mu, ex, param(p, 'kg2')))
            lines.append('B%s_g %s %s I=pwr(max(%s,0),1.5)/%.12g' % (n, g, ca, vg, rgi))
            for key, a, b in (('cgk', g, ca), ('cgp', g, pl), ('cpk', pl, ca)):
                if param(p, key) > 0:
                    lines.append('C%s_%s %s %s %.12g IC=0' % (n, key, a, b, param(p, key)))
        elif k == 'transformer' and param(p, 'saturation') > 0:
            # as JSpice draws it: the windings' resistances, the leakage inductance, the magnetising inductance (which
            # saturates) and an ideal core, its secondary a voltage source of n / k times the primary's voltage and its
            # primary drawing n / k times the secondary's current
            lp, ratio, k_ = max(param(p, 'inductance'), 1e-12), param(p, 'ratio'), min(max(param(p, 'coupling'), 0.01), 1)
            x, y, e = 'n_%s_x' % n, 'n_%s_y' % n, 'n_%s_e' % n
            lines.append('R%s_p %s %s %.12g' % (n, pin('p1'), x, max(param(p, 'rp'), 1e-6)))
            lines.append('L%s_leak %s %s %.12g IC=0' % (n, x, y, (1 - k_ * k_) * lp))
            lm = k_ * k_ * lp
            lines += saturating_inductor(n + '_m', y, pin('p2'), lm, param(p, 'saturation') / lm, param(p, 'saturatedFraction'))
            sx = 'n_%s_sx' % n
            lines.append('E%s_core %s %s %s %s %.12g' % (n, e, pin('s2'), y, pin('p2'), ratio / k_))
            lines.append('V%s_sense %s %s DC 0' % (n, e, sx))
            lines.append('F%s_core %s %s V%s_sense %.12g' % (n, y, pin('p2'), n, ratio / k_))
            lines.append('R%s_s %s %s %.12g' % (n, sx, pin('s1'), max(param(p, 'rs'), 1e-6)))
        elif k == 'transformer':
            # two coupled inductors with their windings' resistances
            lp, ratio, coupling = max(param(p, 'inductance'), 1e-12), param(p, 'ratio'), min(max(param(p, 'coupling'), 0.01), 1)
            px, sx = 'n_%s_px' % n, 'n_%s_sx' % n
            lines.append('R%s_p %s %s %.12g' % (n, pin('p1'), px, max(param(p, 'rp'), 1e-6)))
            lines.append('L%s_p %s %s %.12g IC=0' % (n, px, pin('p2'), lp))
            lines.append('R%s_s %s %s %.12g' % (n, sx, pin('s1'), max(param(p, 'rs'), 1e-6)))
            lines.append('L%s_s %s %s %.12g IC=0' % (n, sx, pin('s2'), lp * ratio ** 2))
            lines.append('K%s L%s_p L%s_s %.12g' % (n, n, n, coupling))
        elif k in ('speaker', 'probe'):
            pass
        else:
            raise ValueError('no SPICE equivalent for %s' % k)
        if n == ac_source:
            # held at its offset for the operating point (as JSpice settles with the source's amplitude at zero)
            if k == 'acVoltage':
                lines[-1] = 'V%s %s %s DC %.12g' % (n, pin('plus'), pin('minus'), param(p, 'offset'))
            lines[-1] += ' AC 1'
    return lines, models

def run_ngspice(parts, duration, probes, step, temperature=27):
    deck, data = spice_deck(parts, duration, probes, step, temperature)
    with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
        f.write(deck)
    result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
    if not os.path.exists(data) or 'aborted' in result.stdout + result.stderr:
        sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
    columns = [list(map(float, line.split())) for line in open(data) if line.strip()]
    os.unlink(data)
    time = [row[0] for row in columns]
    waves = {x: [row[2 * i + 1] for row in columns] for i, x in enumerate(probes)}
    return time, waves

def interpolate(time, values, t):
    lo, hi = 0, len(time) - 1
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if time[mid] <= t: lo = mid
        else: hi = mid
    if time[hi] == time[lo]: return values[lo]
    f = (t - time[lo]) / (time[hi] - time[lo])
    return values[lo] + f * (values[hi] - values[lo])

# MARK: - The cases

def P(kind, name, connections, **params):
    return dict(kind=kind, name=name, params=params, connections=connections)

TL072 = MODELS[('opAmp', 'TL072')]
# Koren's 12AX7 (Element.swift's triode defaults) and 6L6GC
TUBE_12AX7 = dict(mu=100, ex=1.4, kg1=1060, kp=600, kvb=300, rgi=2000, cgk=2.3e-12, cgp=2.4e-12, cpk=0.9e-12)
TUBE_6L6GC = MODELS[('pentode', '6L6GC')]
OUTPUT_TRANSFORMER = MODELS[('transformer', 'Output 8 kΩ : 8 Ω')]
# Test cards using every Gummel-Poon parameter JSpice implements (made up to be realistic, not any maker's part): the
# Early effect both ways, high-level injection, both leakage currents, a base resistance falling with the current,
# collector and emitter resistances, transit times rising with the current and VBC, a split CJC and the temperature
# exponents
GP_NPN = dict(saturationCurrent=1.8e-14, beta=250, nf=1.005, vaf=60, ikf=0.08, ise=5e-15, ne=1.6, br=6, nr=1.01, var=25, ikr=0.05,
              isc=4e-14, nc=1.3, rb=40, irb=1e-4, rbm=8, re=0.8, rc=1.5, cje=12e-12, vje=0.65, mje=0.35, tf=4e-10, xtf=20, vtf=3,
              itf=0.5, cjc=4e-12, vjc=0.45, mjc=0.3, xcjc=0.6, tr=5e-8, fc=0.8, xtb=1.5)
GP_PNP = dict(saturationCurrent=4e-14, beta=180, vaf=35, ikf=0.06, ise=2e-14, ne=1.7, br=4, var=15, isc=1e-13, nc=1.4, rb=60,
              irb=2e-4, rbm=15, re=1.2, rc=2.5, cje=15e-12, vje=0.7, mje=0.37, tf=6e-10, xtf=10, vtf=4, itf=0.3, cjc=6e-12, vjc=0.5,
              mjc=0.33, xcjc=0.5, tr=8e-8, fc=0.7, xtb=1.7)

# The test cards with a substrate junction (ISS, NS, CJS, VJS, MJS), excess phase (PTF) and the resistances' temperature
# coefficients; the PNP's substrate junction is to its base (ngspice takes a PNP as lateral) unless SUBS says otherwise
GP_NPN_SUB = dict(GP_NPN, iss=2e-13, ns=1.15, cjs=6e-12, vjs=0.6, mjs=0.4, ptf=35, trb1=2e-3, trb2=1e-5, trm1=1.5e-3, trm2=5e-6,
                  tre1=3e-3, tre2=2e-5, trc1=2.5e-3, trc2=1e-5)
GP_PNP_SUB = dict(GP_PNP, iss=1e-15, ns=1.05, cjs=8e-12, vjs=0.65, mjs=0.35, ptf=25, trb1=1e-3, trb2=2e-5, trm1=2e-3, trm2=1e-5,
                  tre1=2e-3, tre2=1e-5, trc1=3e-3, trc2=2e-5)

# Test diode cards using every parameter JSpice implements (made up, not any maker's): a switching diode with a series
# resistance, a high-injection knee, a 3 ns transit time and an 80 V breakdown; a 6.2 V Zener with its own breakdown
# emission coefficient; a red LED with a series resistance
TEST_DIODE = dict(saturationCurrent=4e-9, emission=1.9, rs=0.6, cj0=4e-12, vj=0.7, m=0.4, fc=0.6, tt=3e-9, bv=80, ibv=1e-6,
                  ikf=0.05, xti=3.2, eg=1.11)
TEST_ZENER = dict(breakdown=6.2, saturationCurrent=2e-15, emission=1.05, rs=2, cj0=90e-12, vj=0.75, m=0.33, ibv=5e-3, nbv=1.8)
TEST_LED = dict(color=0, rs=4, cj0=20e-12, vj=1.8, m=0.35, ikr=1e-3, bv=5, ibv=1e-5)
# A test junction diode card with the rest of ngspice's level 1 (made up): a sidewall with its own emission coefficient
# and capacitance, the recombination current, the tunnelling currents of the junction and its sidewall, a 12 V breakdown
# falling with the temperature, and the temperature coefficients of RS, TT and M
TEST_JUNCTION = dict(saturationCurrent=2e-14, emission=1.0, rs=1.5, cj0=3e-12, vj=0.7, m=0.4, tt=5e-9, bv=12, ibv=1e-5, ikf=0.02,
                     isw=3e-15, ns=1.15, cjsw=1e-12, vjsw=0.8, mjsw=0.25, fcs=0.6, isr=5e-11, nr=2.1, jtun=1e-13,
                     jtunsw=3e-14, ntun=28, xtitun=4, keg=0.9, tcv=0.012, trs1=4e-3, trs2=1e-5, ttt1=3e-3, ttt2=1e-5,
                     tm1=1e-3, tm2=5e-6)

# A test JFET card using every parameter JSpice implements (made up, not any maker's): B's doping tail, drain and source
# resistances, gate capacitances and the temperature coefficients
TEST_JFET = dict(pinchOff=-1.8, idss=6e-3, **{'lambda': 0.02}, b=0.85, rd=15, rs=8, saturationCurrent=2e-13, cgs=4e-12, cgd=1.5e-12,
                 pb=0.8, fc=0.6, tcv=2.5e-3, bex=-1.5, xti=3)

# Test MOSFET cards using every level-1 parameter JSpice implements (made up, not any maker's): the body effect (which
# shows in inverse mode, the bulk being the source), drain and source resistances, the bulk junctions' capacitances,
# the overlaps and Meyer's gate capacitances
TEST_NMOS = dict(threshold=2.1, beta=0.12, **{'lambda': 0.015}, rd=0.8, rs=0.5, saturationCurrent=2e-14, cbd=40e-12, cbs=20e-12,
                 pb=0.75, mj=0.45, fc=0.5, cgs=30e-12, cgd=8e-12, cgb=2e-12, cox=60e-12, gamma=0.4, phi=0.65)
TEST_PMOS = dict(threshold=1.8, beta=0.08, **{'lambda': 0.02}, rd=1.2, rs=0.8, saturationCurrent=5e-14, cbd=60e-12, cbs=30e-12,
                 pb=0.8, mj=0.5, cgs=40e-12, cgd=12e-12, cox=80e-12, gamma=0.3, phi=0.6)

# Test cards for levels 2 and 3 (made up for a 2 µm process, not any maker's): an NMOS of 50 µm by 1.7 µm (effective) on
# 40 nm of oxide, with every parameter of its level, the sidewall capacitances and drain and source resistances; variants
# without velocity saturation and subthreshold conduction (other branches of the equations); and a PMOS without a
# substrate doping (no short-channel effect, no channel-length modulation from it)
def oxide(tox, w, l):
    """A gate's whole oxide capacitance"""
    return 3.9 * 8.854214871e-12 / tox * w * l

MOS_BODY = dict(rd=12, rs=9, saturationCurrent=3e-15, cbd=60e-15, cbs=80e-15, pb=0.85, mj=0.45, mjsw=0.3, cbdsw=40e-15,
                cbssw=55e-15, fc=0.5, cgs=15e-15, cgd=15e-15, cgb=2e-15)
TEST_NMOS3 = dict(MOS_BODY, level=3, threshold=0.8, beta=600e-4 * 3.9 * 8.854214871e-12 / 40e-9 * 50 / 1.7, gamma=0.65, phi=0.7,
                  l=1.7e-6, w=50e-6, cox=oxide(40e-9, 50e-6, 1.7e-6), u0=600, nsub=1e16, xj=0.3e-6, ld=0.15e-6, vmax=1.5e5, nfs=5e10,
                  delta=1.2, theta=0.08, eta=0.6, kappa=0.4)
TEST_NMOS3B = dict(TEST_NMOS3, vmax=0, nfs=0)
TEST_PMOS3 = dict(MOS_BODY, level=3, threshold=0.9, beta=2.2e-4, gamma=0.5, phi=0.65, l=3e-6, w=80e-6, cox=oxide(50e-9, 80e-6, 3e-6),
                  u0=250, theta=0.12, eta=0.9, kappa=0.3, delta=0.8)
TEST_NMOS2 = dict(MOS_BODY, level=2, threshold=0.8, beta=600e-4 * 3.9 * 8.854214871e-12 / 40e-9 * 50 / 1.7, gamma=0.65, phi=0.7,
                  **{'lambda': 0}, l=1.7e-6, w=50e-6, cox=oxide(40e-9, 50e-6, 1.7e-6), u0=600, nsub=1e16, xj=0.3e-6, nfs=5e10,
                  delta=1.2, ucrit=5e4, uexp=0.15, neff=3)
TEST_NMOS2B = dict(TEST_NMOS2, vmax=8e4, nfs=0)
TEST_PMOS2 = dict(MOS_BODY, level=2, threshold=0.9, beta=2.2e-4, gamma=0.5, phi=0.65, **{'lambda': 0.03}, l=3e-6, w=80e-6,
                  cox=oxide(50e-9, 80e-6, 3e-6), u0=250, ucrit=8e4, uexp=0.1)

def mos_switch(card, kind='nmos', bulk=None):
    """A MOSFET switching 5 V into 10 kΩ, its gate driven at 5 MHz through 100 kΩ: the gate's and the bulk junctions'
    charges; with `bulk`, its bulk a terminal of its own held at that voltage"""
    sign = -1 if kind == 'pmos' else 1
    parts = [
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5 * sign),
        P('squareVoltage', 'VG', dict(plus='in', minus='GND'), high=4 * sign, low=0, frequency=5e6, duty=0.5),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=100_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=10_000)]
    if bulk is None:
        return parts + [P(kind, 'M1', dict(gate='gate', drain='drain', source='GND'), **card)]
    return parts + [P('dcVoltage', 'VB', dict(plus='b', minus='GND'), voltage=bulk),
                    P(kind, 'M1', dict(gate='gate', drain='drain', source='GND', bulk='b'), **dict(card, bulk=1))]

def with_transistor(parts, name, **params):
    """The parts, with transistor `name` given these parameters instead of its own"""
    return [dict(p, params=dict(params)) if p['name'] == name else p for p in parts]

def triode_stage(amplitude):
    """A 12AX7 common-cathode stage, as in a guitar amp's first stage: 250 V through 100 kΩ, 1.5 kΩ and 22 µF at the
    cathode, 1 MΩ grid leak"""
    return [
        P('dcVoltage', 'VB', dict(plus='bplus', minus='GND'), voltage=250),
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=amplitude, frequency=1000),
        P('capacitor', 'CIN', dict(a='in', b='grid'), capacitance=22e-9),
        P('resistor', 'RG', dict(a='grid', b='GND'), resistance=1e6),
        P('triode', 'V1', dict(grid='grid', plate='plate', cathode='cath'), **TUBE_12AX7),
        P('resistor', 'RP', dict(a='bplus', b='plate'), resistance=100_000),
        P('resistor', 'RK', dict(a='cath', b='GND'), resistance=1500),
        P('capacitor', 'CK', dict(a='cath', b='GND'), capacitance=22e-6),
        P('capacitor', 'COUT', dict(a='plate', b='out'), capacitance=22e-9),
        P('resistor', 'RL', dict(a='out', b='GND'), resistance=1e6)]

PENTODE_STAGE = [
    # a single-ended 6L6GC into an output transformer and an 8 Ω speaker, cathode biased
    P('dcVoltage', 'VB', dict(plus='bplus', minus='GND'), voltage=300),
    P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=8, frequency=1000),
    P('capacitor', 'CIN', dict(a='in', b='grid'), capacitance=100e-9),
    P('resistor', 'RG', dict(a='grid', b='GND'), resistance=470_000),
    P('pentode', 'V1', dict(grid='grid', plate='plate', cathode='cath', screen='screen'), **TUBE_6L6GC),
    P('resistor', 'RS', dict(a='bplus', b='screen'), resistance=470),
    P('resistor', 'RK', dict(a='cath', b='GND'), resistance=250),
    P('capacitor', 'CK', dict(a='cath', b='GND'), capacitance=100e-6),
    P('transformer', 'T1', dict(p1='bplus', p2='plate', s1='spk', s2='GND'), **OUTPUT_TRANSFORMER),
    P('resistor', 'RSPK', dict(a='spk', b='GND'), resistance=8)]

CASES = [
    dict(id='rc-step', note='RC low-pass, 1 ms time constant, on a 100 Hz square wave', duration=0.03, probes=['out'], parts=[
        P('squareVoltage', 'V1', dict(plus='in', minus='GND'), high=5, low=0, frequency=100, duty=0.5),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=1000),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=1e-6)]),
    dict(id='rlc-ring', note='series RLC ringing at 1.59 kHz, Q of 10', duration=0.012, probes=['cap'], parts=[
        P('squareVoltage', 'V1', dict(plus='in', minus='GND'), high=1, low=0, frequency=100, duty=0.5),
        P('resistor', 'R1', dict(a='in', b='l'), resistance=10),
        P('inductor', 'L1', dict(a='l', b='cap'), inductance=0.01),
        P('capacitor', 'C1', dict(a='cap', b='GND'), capacitance=1e-6)]),
    dict(id='rectifier', note='half-wave rectifier into 100 µF and 1 kΩ, 50 Hz', duration=0.08, probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=10, frequency=50),
        P('diode', 'D1', dict(anode='in', cathode='out')),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=100e-6),
        P('resistor', 'R1', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='zener', note='5.1 V Zener regulator fed with 12 V and 4 V of ripple', duration=0.04, probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=4, offset=12, frequency=100),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=470),
        P('zener', 'D1', dict(anode='GND', cathode='out'), breakdown=5.1),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='led', note='red LED through 220 Ω on a 100 Hz, 0-5 V square wave', duration=0.02, probes=['anode'], parts=[
        P('squareVoltage', 'V1', dict(plus='in', minus='GND'), high=5, low=0, frequency=100, duty=0.5),
        P('resistor', 'R1', dict(a='in', b='anode'), resistance=220),
        P('led', 'D1', dict(anode='anode', cathode='GND'), color=0)]),
    dict(id='common-emitter', note='NPN common-emitter amplifier, divider bias, 50 mV at 1 kHz in', duration=0.1,
         probes=['col', 'base'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=12),
        P('resistor', 'RB1', dict(a='vcc', b='base'), resistance=47_000),
        P('resistor', 'RB2', dict(a='base', b='GND'), resistance=10_000),
        P('resistor', 'RC', dict(a='vcc', b='col'), resistance=4700),
        P('resistor', 'RE', dict(a='emi', b='GND'), resistance=1000),
        P('capacitor', 'CE', dict(a='emi', b='GND'), capacitance=10e-6),
        P('npn', 'Q1', dict(base='base', collector='col', emitter='emi'), beta=150),
        P('acVoltage', 'VIN', dict(plus='sig', minus='GND'), amplitude=0.05, frequency=1000),
        P('capacitor', 'CIN', dict(a='sig', b='base'), capacitance=1e-6)]),
    dict(id='hot-common-emitter', note='the common-emitter amplifier at 70 °C: more saturation current, less base voltage',
         duration=0.1, probes=['col', 'base'], temperature=70, parts=None),
    dict(id='astable', note='the blinker: a two-transistor astable multivibrator with LEDs, about 0.7 s a cycle',
         duration=3, probes=['c1', 'b1'], periodic=['c1', 'b1'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=9),
        P('resistor', 'RC1', dict(a='vcc', b='l1'), resistance=470),
        P('led', 'D1', dict(anode='l1', cathode='c1'), color=0),
        P('resistor', 'RC2', dict(a='vcc', b='l2'), resistance=470),
        P('led', 'D2', dict(anode='l2', cathode='c2'), color=1),
        P('resistor', 'RB1', dict(a='vcc', b='b1'), resistance=47_000),
        P('resistor', 'RB2', dict(a='vcc', b='b2'), resistance=51_000),
        # C1 starts charged, holding Q2 off: the usual astable start, the same in both simulators (from rest both
        # transistors can saturate together and latch, or not, depending on numerical noise)
        P('capacitor', 'C1', dict(a='c1', b='b2'), capacitance=10e-6, initialVoltage=8),
        P('capacitor', 'C2', dict(a='c2', b='b1'), capacitance=10e-6),
        P('npn', 'Q1', dict(base='b1', collector='c1', emitter='GND')),
        P('npn', 'Q2', dict(base='b2', collector='c2', emitter='GND'))]),
    dict(id='cmos-inverter', note='CMOS inverter (level-1 MOSFETs) driven by a 1 kHz sine', duration=0.003, probes=['out'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=2.5, offset=2.5, frequency=1000),
        P('pmos', 'M1', dict(gate='in', drain='out', source='vdd')),
        P('nmos', 'M2', dict(gate='in', drain='out', source='GND')),
        P('capacitor', 'CL', dict(a='out', b='GND'), capacitance=10e-9)]),
    dict(id='jfet', note='N-JFET common-source stage, gate swung ±0.5 V about -0.75 V', duration=0.004, probes=['drain'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.5, offset=-0.75, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='GND'))]),
    dict(id='jfet-card', note='test JFET card: common-source stage driven at 20 kHz through 47 kΩ, from cut-off into gate '
         'conduction (B, RD, RS, IS, CGS, CGD)', duration=2e-4, probes=['drain', 'gate'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VG', dict(plus='in', minus='GND'), amplitude=1.4, offset=-0.7, frequency=20_000),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=47_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=3300),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='GND'), **TEST_JFET)]),
    dict(id='mosfet-card', note='test NMOS card: a switch driven at 50 kHz through 1 kΩ, its gate charging through the Miller '
         'plateau (Meyer, CGSO, CGDO, CBD, RD, RS)', duration=4e-5, probes=['drain', 'gate'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('squareVoltage', 'VG', dict(plus='in', minus='GND'), high=5, low=0, frequency=50_000, duty=0.5),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=1000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND'), **TEST_NMOS)]),
    dict(id='mos3-switch', note='test level-3 NMOS card switching 5 V at 5 MHz, its gate through 100 kΩ: Meyer\'s gate charges, '
         'the overlaps, the bulk junctions with their sidewalls', duration=4e-7, probes=['drain', 'gate'],
         parts=mos_switch(TEST_NMOS3)),
    dict(id='mos2-switch', note='test level-2 NMOS card the same way', duration=4e-7, probes=['drain', 'gate'],
         parts=mos_switch(TEST_NMOS2)),
    dict(id='pmos3-switch-hot', note='test level-3 PMOS card the same way at 70 °C', duration=4e-7, probes=['drain', 'gate'],
         temperature=70, parts=mos_switch(TEST_PMOS3, 'pmos')),
    dict(id='mos-bulk-switch', note='the level-1 test NMOS card with sidewall capacitances and its bulk a fourth terminal held '
         'at -2 V, switching 12 V at 50 kHz', duration=4e-5, probes=['drain', 'gate'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('dcVoltage', 'VB', dict(plus='b', minus='GND'), voltage=-2),
        P('squareVoltage', 'VG', dict(plus='in', minus='GND'), high=5, low=0, frequency=50_000, duty=0.5),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=10_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=220),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND', bulk='b'),
          **dict(TEST_NMOS, bulk=1, cbdsw=25e-12, cbssw=15e-12, mjsw=0.3))]),
    dict(id='saturating-inductor', note='a 1 H inductor saturating at 20 mA, driven through 10 Ω by a 50 Hz sine whose flux '
         'is half again its saturation: the current peaks sharply', duration=0.06, probes=['coil'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=10, frequency=50),
        P('resistor', 'R1', dict(a='in', b='coil'), resistance=10),
        P('inductor', 'L1', dict(a='coil', b='GND'), inductance=1, saturationCurrent=0.02, saturatedFraction=0.002)]),
    dict(id='saturating-transformer', note='a mains transformer into a rectifier load, its core saturating near the peak of a '
         '60 Hz primary voltage', duration=0.05, probes=['sec', 'pri'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=170, frequency=60),
        P('resistor', 'RS', dict(a='in', b='pri'), resistance=2),
        P('transformer', 'T1', dict(p1='pri', p2='GND', s1='sec', s2='GND'), inductance=5, ratio=0.0521739, coupling=0.995,
          rp=30, rs=0.5, saturation=0.5, saturatedFraction=0.01),
        P('resistor', 'RL', dict(a='sec', b='GND'), resistance=100)]),
    dict(id='opamp-inverting', note='TL072 inverting amplifier, gain 10, 1 kHz', duration=0.004, probes=['out'], parts=[
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=0.5, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='inv'), resistance=10_000),
        P('resistor', 'R2', dict(a='inv', b='out'), resistance=100_000),
        P('opAmp', 'U1', dict(minus='inv', plus='GND', out='out'), **TL072)]),
    dict(id='opamp-fast', note='TL072 at gain 10 and 100 kHz, where its 3 MHz bandwidth shows', duration=6e-5, probes=['out'], parts=[
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=0.5, frequency=100_000),
        P('resistor', 'R1', dict(a='in', b='inv'), resistance=10_000),
        P('resistor', 'R2', dict(a='inv', b='out'), resistance=100_000),
        P('opAmp', 'U1', dict(minus='inv', plus='GND', out='out'), **TL072)]),
    dict(id='triangle-lfo', note='integrator and Schmitt comparator (two TL072s): a 5 Hz triangle LFO', duration=2.5,
         probes=['tri', 'sq'], periodic=['tri', 'sq'], parts=[
        P('opAmp', 'U1', dict(minus='int', plus='GND', out='tri'), **TL072),
        P('resistor', 'R1', dict(a='sq', b='int'), resistance=100_000),
        P('capacitor', 'C1', dict(a='int', b='tri'), capacitance=1e-6),
        P('opAmp', 'U2', dict(minus='GND', plus='hys', out='sq'), **TL072),
        P('resistor', 'R2', dict(a='tri', b='hys'), resistance=50_000),
        P('resistor', 'R3', dict(a='hys', b='sq'), resistance=100_000)]),
    dict(id='triode', note='12AX7 common-cathode stage overdriven by 3 V at 1 kHz: grid current and clipping', duration=0.03,
         probes=['plate', 'cath'], parts=triode_stage(3)),
    dict(id='pentode', note='single-ended 6L6GC into an output transformer and 8 Ω, 8 V at 1 kHz on the grid', duration=0.03,
         probes=['plate', 'spk'], parts=PENTODE_STAGE),
    dict(id='transformer', note='mains transformer, 230 V : 12 V, into a half-wave rectifier, 470 µF and 100 Ω', duration=0.06,
         probes=['sec', 'out'], parts=[
        P('acVoltage', 'V1', dict(plus='mains', minus='GND'), amplitude=325, frequency=50),
        P('transformer', 'T1', dict(p1='mains', p2='GND', s1='sec', s2='GND'), **MODELS[('transformer', 'Mains 230 V : 12 V')]),
        P('diode', 'D1', dict(anode='sec', cathode='out')),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=470e-6),
        P('resistor', 'R1', dict(a='out', b='GND'), resistance=100)]),
    dict(id='fuzz', example='fuzz', note='the Fuzz Face example (two BC108s)', duration=0.03, probes=['c2', 'out']),
    dict(id='rectifier-1n4001', note='a 1N4001 rectifying 2 kHz: its 5.7 µs of stored charge lets current back for a moment',
         duration=0.002, probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=10, frequency=2000),
        P('diode', 'D1', dict(anode='in', cathode='out'), **MODELS[('diode', '1N4001')]),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=1e-6),
        P('resistor', 'R1', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='overdrive', example='overdrive', note='the diode-clipper overdrive example (TL072, 1N4148s)', duration=0.02,
         probes=['amp', 'clip']),
    dict(id='gp-common-emitter', note='the common-emitter amplifier with a whole Gummel-Poon card (test card)', duration=0.1,
         probes=['col', 'base'], parts=None),
    dict(id='gp-hot-common-emitter', note='that at 70 °C: XTB, the leakage and the junction potentials at temperature',
         duration=0.1, probes=['col', 'base'], temperature=70, parts=None),
    dict(id='card-rectifier', note='a test diode card (RS, IKF, TT, CJO with VJ, M and FC) rectifying 200 kHz: its stored '
         'charge lets current back for a moment', duration=1.5e-5, probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=5, frequency=200_000),
        P('resistor', 'RS', dict(a='in', b='a'), resistance=50),
        P('diode', 'D1', dict(anode='a', cathode='out'), **TEST_DIODE),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=10e-9),
        P('resistor', 'R1', dict(a='out', b='GND'), resistance=2000)]),
    dict(id='junction-rectifier-hot', note='the test junction card at 70 °C rectifying 10 MHz through 1 kΩ: its stored charge '
         '(TT at temperature) and its junction\'s and sidewall\'s capacitances', duration=7.5e-7, probes=['out', 'a'],
         temperature=70, parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=5, frequency=10e6),
        P('resistor', 'RS', dict(a='in', b='a'), resistance=1000),
        P('diode', 'D1', dict(anode='a', cathode='out'), **TEST_JUNCTION),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=100e-12),
        P('resistor', 'R1', dict(a='out', b='GND'), resistance=10_000)]),
    dict(id='card-zener', note='a test Zener card (RS, NBV, CJO) regulating 12 V with 6 V of ripple through 220 Ω', duration=0.04,
         probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=6, offset=12, frequency=100),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=220),
        P('zener', 'D1', dict(anode='GND', cathode='out'), **TEST_ZENER),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='gp-switch', note='a saturating NPN switch at 20 kHz: stored charge (TF, TR) holds it on after the drive goes',
         duration=1.5e-4, probes=['col', 'base'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=9),
        P('squareVoltage', 'VIN', dict(plus='in', minus='GND'), high=5, low=0, frequency=20_000, duty=0.5),
        P('resistor', 'RB', dict(a='in', b='base'), resistance=4700),
        P('resistor', 'RC', dict(a='vcc', b='col'), resistance=1000),
        P('npn', 'Q1', dict(base='base', collector='col', emitter='GND'), **GP_NPN)]),
    dict(id='gp-excess-phase', note='the test NPN card with excess phase (PTF 35°, a delay of 0.24 ns) amplifying 200 MHz: the '
         'collector current late by the delay', duration=2e-8, probes=['col', 'base'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=5),
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=0.06, offset=0.78, frequency=200e6),
        P('resistor', 'RS', dict(a='in', b='base'), resistance=50),
        P('resistor', 'RC', dict(a='vcc', b='col'), resistance=220),
        P('npn', 'Q1', dict(base='base', collector='col', emitter='GND'), **GP_NPN_SUB)]),
    dict(id='gp-substrate-switch', note='the saturating NPN switch with its substrate junction: CJS charged through the '
         'collector as it rings with 100 µH and 100 pF', duration=1.5e-4,
         probes=['col', 'base'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=9),
        P('squareVoltage', 'VIN', dict(plus='in', minus='GND'), high=5, low=0, frequency=20_000, duty=0.5),
        P('resistor', 'RB', dict(a='in', b='base'), resistance=4700),
        P('resistor', 'RC', dict(a='vcc', b='l'), resistance=1000),
        P('inductor', 'LC', dict(a='l', b='col'), inductance=100e-6),
        P('capacitor', 'CC', dict(a='col', b='GND'), capacitance=100e-12),
        P('npn', 'Q1', dict(base='base', collector='col', emitter='GND'), **GP_NPN_SUB)]),
    dict(id='gp-pnp', note='a PNP common-emitter stage with a whole Gummel-Poon card (test card), 30 mV at 1 kHz in',
         duration=0.1, probes=['col', 'base'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=12),
        P('resistor', 'RB1', dict(a='vcc', b='base'), resistance=10_000),
        P('resistor', 'RB2', dict(a='base', b='GND'), resistance=47_000),
        P('resistor', 'RE', dict(a='vcc', b='emi'), resistance=1000),
        P('capacitor', 'CE', dict(a='emi', b='vcc'), capacitance=10e-6),
        P('resistor', 'RC', dict(a='col', b='GND'), resistance=4700),
        P('pnp', 'Q1', dict(base='base', collector='col', emitter='emi'), **GP_PNP),
        P('acVoltage', 'VIN', dict(plus='sig', minus='GND'), amplitude=0.03, frequency=1000),
        P('capacitor', 'CIN', dict(a='sig', b='base'), capacitance=1e-6)]),
]

def case_parts(id):
    return next(c for c in CASES if c['id'] == id)['parts']

next(c for c in CASES if c['id'] == 'hot-common-emitter')['parts'] = case_parts('common-emitter')
for _id in ('gp-common-emitter', 'gp-hot-common-emitter'):
    next(c for c in CASES if c['id'] == _id)['parts'] = with_transistor(case_parts('common-emitter'), 'Q1', **GP_NPN)

# Small-signal (AC) analysis: ngspice's operating point and .ac sweep; JSpice settles the circuit with the driven
# source's amplitude at zero and linearises it there
AC_CASES = [
    dict(id='rc-lowpass', note='RC low-pass, 159 Hz corner', source='V1', settle=0.01, probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=1, frequency=100),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=1000),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=1e-6)]),
    dict(id='rlc-resonance', note='series RLC, 1.59 kHz resonance with a Q of 10', source='V1', settle=0.01, probes=['cap'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=1, frequency=100),
        P('resistor', 'R1', dict(a='in', b='l'), resistance=10),
        P('inductor', 'L1', dict(a='l', b='cap'), inductance=0.01),
        P('capacitor', 'C1', dict(a='cap', b='GND'), capacitance=1e-6)]),
    dict(id='zener-ripple', note='5.1 V Zener regulator: ripple through its dynamic resistance', source='V1', settle=0.01,
         probes=['out'], parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=4, offset=12, frequency=100),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=470),
        P('zener', 'D1', dict(anode='GND', cathode='out'), breakdown=5.1),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='common-emitter', note='NPN common-emitter amplifier with a bypassed emitter', source='VIN', settle=0.3,
         probes=['col', 'base'], parts=list(case_parts('common-emitter'))),
    dict(id='jfet', note='N-JFET common-source stage biased at -0.75 V', source='VG', settle=0.001, probes=['drain'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.5, offset=-0.75, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('resistor', 'RL', dict(a='drain', b='out'), resistance=1000),
        P('capacitor', 'CL', dict(a='out', b='GND'), capacitance=10e-9),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='GND'))]),
    dict(id='jfet-card', note='test JFET card: self-biased common-source stage fed from 100 kΩ, the Miller pole of CGD',
         source='VIN', settle=0.2, probes=['drain'], fstop=1e8, parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=0.1, frequency=1000),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=100_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('resistor', 'RS', dict(a='src', b='GND'), resistance=330),
        P('capacitor', 'CS', dict(a='src', b='GND'), capacitance=100e-6),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='src'), **TEST_JFET)]),
    dict(id='mosfet-card', note='test NMOS card: common-source stage biased at 2.4 V, fed from 10 kΩ, out to 100 MHz (Meyer '
         'and the overlaps, the Miller pole)', source='VIN', settle=1.5, probes=['drain'], fstop=1e8, parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VIN', dict(plus='sig', minus='GND'), amplitude=0.01, frequency=1000),
        P('resistor', 'RSIG', dict(a='sig', b='in'), resistance=10_000),
        P('capacitor', 'CIN', dict(a='in', b='gate'), capacitance=1e-6),
        P('resistor', 'R1', dict(a='vdd', b='gate'), resistance=100_000),
        P('resistor', 'R2', dict(a='gate', b='GND'), resistance=25_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=1000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND'), **TEST_NMOS)]),
    dict(id='opamp-inverting', note='TL072 inverting amplifier, gain 10, out to its 3 MHz bandwidth', source='VIN', settle=0.001,
         probes=['out'], fstop=1e7, parts=list(case_parts('opamp-inverting'))),
    dict(id='sallen-key', note='TL072 Sallen-Key low-pass, 1.59 kHz, Q 0.5', source='VIN', settle=0.01, probes=['out'], parts=[
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=1, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=10_000),
        P('resistor', 'R2', dict(a='a', b='b'), resistance=10_000),
        P('capacitor', 'C1', dict(a='a', b='out'), capacitance=10e-9),
        P('capacitor', 'C2', dict(a='b', b='GND'), capacitance=10e-9),
        P('opAmp', 'U1', dict(minus='out', plus='b', out='out'), **TL072)]),
    dict(id='mos3-stage', note='test level-3 NMOS card as a common-source stage, out to 1 GHz: its transconductance, output '
         'conductance and capacitances at the operating point', source='VG', settle=2e-6, probes=['drain'], fstart=1e3, fstop=1e9,
         parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('acVoltage', 'VG', dict(plus='in', minus='GND'), amplitude=0.05, offset=1.4, frequency=1e6),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=10_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=10_000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND'), **TEST_NMOS3)]),
    dict(id='mos2-stage', note='test level-2 NMOS card the same way, its bulk a fourth terminal at -1 V', source='VG',
         settle=2e-6, probes=['drain'], fstart=1e3, fstop=1e9, parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('dcVoltage', 'VB', dict(plus='b', minus='GND'), voltage=-1),
        P('acVoltage', 'VG', dict(plus='in', minus='GND'), amplitude=0.05, offset=1.6, frequency=1e6),
        P('resistor', 'RG', dict(a='in', b='gate'), resistance=10_000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=10_000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND', bulk='b'), **dict(TEST_NMOS2, bulk=1))]),
    dict(id='triode', note='12AX7 common-cathode stage: gain and the Miller roll-off', source='VIN', settle=1.0,
         probes=['plate', 'out'], fstop=1e6, parts=triode_stage(0.1)),
    dict(id='output-transformer', note='6L6GC into its output transformer: the low end from the primary inductance',
         source='VIN', settle=1.0, probes=['spk'], parts=PENTODE_STAGE),
    dict(id='fuzz', example='fuzz', note='the Fuzz Face example (two BC108s), small signals', source='GTR', settle=0.5,
         probes=['c2', 'out']),
    dict(id='overdrive', example='overdrive', note='the overdrive example below clipping', source='VIN', settle=0.5,
         probes=['amp', 'clip']),
    dict(id='gp-common-emitter', note='the common-emitter amplifier with a whole Gummel-Poon card, out to 100 MHz: its base '
         'resistance, split CJC and transit time', source='VIN', settle=0.3, probes=['col', 'base'], fstop=1e8,
         parts=case_parts('gp-common-emitter')),
    dict(id='gp-pnp', note='the PNP stage with a whole Gummel-Poon card, out to 100 MHz', source='VIN', settle=0.3,
         probes=['col'], fstop=1e8, parts=case_parts('gp-pnp')),
    dict(id='gp-excess-phase', note='the common-emitter amplifier with excess phase (PTF) and the substrate capacitance (CJS), '
         'out to 1 GHz: the transconductance turned by the delay', source='VIN', settle=0.3, probes=['col', 'base'], fstop=1e9,
         parts=with_transistor(case_parts('common-emitter'), 'Q1', **GP_NPN_SUB)),
    dict(id='gp-pnp-substrate', note='the PNP stage with excess phase and its substrate junction at its base (a lateral '
         'transistor), out to 1 GHz', source='VIN', settle=0.3, probes=['col'], fstop=1e9,
         parts=with_transistor(case_parts('gp-pnp'), 'Q1', **GP_PNP_SUB)),
    dict(id='junction-capacitances', note='the test junction card at 70 °C reverse biased by 3 V through 10 kΩ (the junction\'s '
         'and the sidewall\'s depletion capacitances, M at temperature) and forward biased through 100 kΩ (past FC and FCS, '
         'with TT at temperature), out to 1 GHz', source='VIN', settle=0.01, probes=['k', 'a2'], fstop=1e9, temperature=70, parts=[
        P('acVoltage', 'VIN', dict(plus='in', minus='GND'), amplitude=0.1, offset=3, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='k'), resistance=10_000),
        P('diode', 'D1', dict(anode='GND', cathode='k'), **TEST_JUNCTION),
        P('resistor', 'R2', dict(a='in', b='a2'), resistance=100_000),
        P('diode', 'D2', dict(anode='a2', cathode='GND'), **TEST_JUNCTION)]),
]

def run_ngspice_ac(parts, source, probes, fstart, fstop, per_decade, temperature=27):
    lines, models = spice_elements(parts, ac_source=source, temperature=temperature)
    data = tempfile.mktemp(suffix='.txt')
    deck = '\n'.join(lines + models + ['.ac dec %d %.6g %.6g' % (per_decade, fstart, fstop), '.control', 'run',
                                       'wrdata %s %s' % (data, ' '.join('v(%s)' % net(x) for x in probes)),
                                       'quit', '.endc', '.end']) + '\n'
    with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
        f.write(deck)
    result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
    if not os.path.exists(data) or 'aborted' in result.stdout + result.stderr:
        sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
    rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
    os.unlink(data)
    # each probe: frequency, real part, imaginary part
    frequencies = [row[0] for row in rows]
    values = {x: [(row[3 * i + 1], row[3 * i + 2]) for row in rows] for i, x in enumerate(probes)}
    return frequencies, values

# Noise: ngspice's .noise at an output, with each part's thermal and shot noise, and the flicker (1/f) noise of the
# parts whose cards give KF and AF, around the same operating point
def mos_stage(kind, **card):
    """A common-source stage for noise: the gate biased by the source VG, 1 kΩ in the drain"""
    sign = -1 if kind == 'pmos' else 1
    return [
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12 * sign),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.1, offset=3 * sign, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=1000),
        P(kind, 'M1', dict(gate='gate', drain='drain', source='GND'), **card)]

NOISE_CASES = [
    dict(id='divider-noise', note='two 1 kΩ resistors and 1 nF: 4kT · 500 Ω, rolling off at 318 kHz', source='V1', settle=0.001,
         output='out', parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=1, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=1000),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000),
        P('capacitor', 'C1', dict(a='out', b='GND'), capacitance=1e-9)]),
    dict(id='common-emitter-noise', note='the common-emitter amplifier: shot noise of its collector and base currents',
         source='VIN', settle=0.3, output='col', parts=None),
    dict(id='jfet-noise', note='the N-JFET stage: channel noise', source='VG', settle=0.001, output='drain', parts=None),
    dict(id='gp-common-emitter-noise', note='the common-emitter amplifier with a whole Gummel-Poon card: shot noise, and the '
         'thermal noise of its base, collector and emitter resistances', source='VIN', settle=0.3, output='col', parts=None),
    dict(id='diode-noise', note='a diode carrying 0.43 mA through 10 kΩ: its shot noise against the resistor\'s', source='V1',
         settle=0.001, output='a', parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=1, offset=5, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=10_000),
        P('diode', 'D1', dict(anode='a', cathode='GND'))]),
    dict(id='diode-flicker', note='the test diode card with flicker noise (KF, AF 1.3) carrying 0.4 mA: 1/f below its corner',
         source='V1', settle=0.001, output='a', parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=1, offset=5, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=10_000),
        P('diode', 'D1', dict(anode='a', cathode='GND'), **dict(TEST_DIODE, kf=3e-14, af=1.3))]),
    dict(id='junction-noise-hot', note='the test junction card at 70 °C carrying 0.4 µA through 1 MΩ, where its '
         'recombination current is much of its current: shot noise and the series resistance\'s at temperature', source='V1',
         settle=0.01, output='a', temperature=70, parts=[
        P('acVoltage', 'V1', dict(plus='in', minus='GND'), amplitude=0.1, offset=1, frequency=1000),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=1_000_000),
        P('diode', 'D1', dict(anode='a', cathode='GND'), **TEST_JUNCTION)]),
    dict(id='gp-common-emitter-flicker', note='the common-emitter amplifier with the Gummel-Poon card and flicker noise of '
         'its base current (KF, AF 1.2)', source='VIN', settle=0.3, output='col',
         parts=with_transistor(case_parts('common-emitter'), 'Q1', **dict(GP_NPN, kf=4e-14, af=1.2))),
    dict(id='gp-pnp-flicker-hot', note='a PNP stage (test card, KF, AF 1) at 70 °C', source='VIN', settle=0.3, output='col',
         temperature=70, parts=[
        P('dcVoltage', 'VCC', dict(plus='GND', minus='vee'), voltage=12),
        P('resistor', 'RB1', dict(a='vee', b='base'), resistance=47_000),
        P('resistor', 'RB2', dict(a='base', b='GND'), resistance=10_000),
        P('resistor', 'RC', dict(a='vee', b='col'), resistance=4700),
        P('resistor', 'RE', dict(a='emi', b='GND'), resistance=1000),
        P('pnp', 'Q1', dict(base='base', collector='col', emitter='emi'), **dict(GP_PNP, kf=1e-13, af=1)),
        P('acVoltage', 'VIN', dict(plus='sig', minus='GND'), amplitude=0.05, frequency=1000),
        P('capacitor', 'CIN', dict(a='sig', b='base'), capacitance=1e-6)]),
    dict(id='jfet-flicker', note='the test JFET card with flicker noise of its drain current (KF, AF 1.1)', source='VG',
         settle=0.001, output='drain', parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.1, offset=-0.6, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='GND'), **dict(TEST_JFET, kf=2e-16, af=1.1))]),
    dict(id='jfet-charge-noise', note='the test JFET stage with the channel noise from its charge (NLEV 3, GDSNOI 1.4) and '
         'flicker noise', source='VG', settle=0.001, output='drain', parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.1, offset=-0.6, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='GND'), **dict(TEST_JFET, kf=2e-16, af=1.1, nlev=3, gdsnoi=1.4))]),
    dict(id='jfet-charge-noise-linear', note='a P-channel JFET (test card) in its linear region at 70 °C with NLEV 3: the '
         'channel noise from its charge where the channel is not pinched off', source='VG', settle=0.001, output='drain',
         temperature=70, parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=-3),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.1, offset=0.3, frequency=1000),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=1000),
        P('pjfet', 'J1', dict(gate='gate', drain='drain', source='GND'), **dict(TEST_JFET, pinchOff=-1.8, nlev=3, gdsnoi=0.8))]),
    dict(id='nmos-flicker', note='the test NMOS card (with its gate oxide) and flicker noise of its drain current (KF, AF 1.1), '
         'over the square of its gate capacitance', source='VG', settle=0.001, output='drain',
         parts=mos_stage('nmos', **dict(TEST_NMOS, kf=3e-36, af=1.1))),
    dict(id='nmos-flicker-no-oxide', note='an NMOS at JSpice\'s defaults (no gate oxide given: ngspice takes 100 nm) with flicker '
         'noise (KF, AF 1)', source='VG', settle=0.001, output='drain', parts=mos_stage('nmos', kf=2e-24, af=1)),
    dict(id='nmos3-flicker', note='the level-3 test NMOS card with flicker noise (KF, AF 1): over its channel\'s area and the '
         'square of its oxide\'s capacitance per area', source='VG', settle=2e-6, output='drain', parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.05, offset=1.4, frequency=1e6),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=10_000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND'), **dict(TEST_NMOS3, kf=3e-44, af=1))]),
    dict(id='nmos2-flicker', note='the level-2 test NMOS card with flicker noise (KF, AF 1.2)', source='VG', settle=2e-6,
         output='drain', parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('acVoltage', 'VG', dict(plus='gate', minus='GND'), amplitude=0.05, offset=1.6, frequency=1e6),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=10_000),
        P('nmos', 'M1', dict(gate='gate', drain='drain', source='GND'), **dict(TEST_NMOS2, kf=2e-43, af=1.2))]),
    dict(id='pmos-flicker-hot', note='the test PMOS card with flicker noise (KF, AF 0.9) at 70 °C', source='VG', settle=0.001,
         output='drain', temperature=70, parts=mos_stage('pmos', **dict(TEST_PMOS, kf=1e-37, af=0.9))),
]

def run_ngspice_noise(parts, source, output, fstart, fstop, per_decade, temperature=27):
    lines, models = spice_elements(parts, ac_source=source, temperature=temperature)
    data = tempfile.mktemp(suffix='.txt')
    deck = '\n'.join(lines + models + ['.noise v(%s) V%s dec %d %.6g %.6g' % (net(output), source, per_decade, fstart, fstop),
                                       '.control', 'run', 'setplot noise1', 'wrdata %s onoise_spectrum' % data,
                                       'quit', '.endc', '.end']) + '\n'
    with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
        f.write(deck)
    result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
    if not os.path.exists(data) or 'aborted' in result.stdout + result.stderr:
        sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
    rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
    os.unlink(data)
    return [row[0] for row in rows], [row[1] for row in rows]

def ac_main():
    out = []
    for case in AC_CASES:
        parts = example_parts(case['example']) if 'example' in case else case['parts']
        frequencies, values = run_ngspice_ac(parts, case['source'], case['probes'], case.get('fstart', 1), case.get('fstop', 1e5), 5,
                                             case.get('temperature', 27))
        probes = []
        for name in case['probes']:
            part, terminal = next((p['name'], t) for p in parts for t, n in p['connections'].items() if n == name)
            gains = [math.hypot(re, im) for re, im in values[name]]
            phases = [math.degrees(math.atan2(im, re)) for re, im in values[name]]
            probes.append(dict(net=name, part=part, terminal=terminal, gain_db=[round(20 * math.log10(max(g, 1e-30)), 6) for g in gains],
                               phase_deg=[round(p, 5) for p in phases]))
        entry = dict(id=case['id'], note=case['note'], source=case['source'], settle=case['settle'],
                     frequencies=[round(f, 9) for f in frequencies], probes=probes)
        if 'example' in case:
            entry['example'] = case['example']
        else:
            entry['parts'] = parts
        if 'temperature' in case: entry['temperature'] = case['temperature']
        out.append(entry)
        summary = ', '.join('%s %.1f..%.1f dB' % (p['net'], min(p['gain_db']), max(p['gain_db'])) for p in probes)
        print('%-16s %s' % (case['id'], summary))
    noise = []
    for case in NOISE_CASES:
        parts = case['parts'] or (case_parts('common-emitter') if case['id'].startswith('common') else
                                  case_parts('gp-common-emitter') if case['id'].startswith('gp-') else
                                  next(c for c in AC_CASES if c['id'] == 'jfet')['parts'])
        frequencies, density = run_ngspice_noise(parts, case['source'], case['output'], 10, 1e6, 5, case.get('temperature', 27))
        part, terminal = next((p['name'], t) for p in parts for t, n in p['connections'].items() if n == case['output'])
        noise.append(dict(id=case['id'], note=case['note'], source=case['source'], settle=case['settle'], part=part, terminal=terminal,
                          frequencies=[round(f, 9) for f in frequencies], density=[float('%.9g' % d) for d in density], parts=parts))
        if 'temperature' in case: noise[-1]['temperature'] = case['temperature']
        print('%-20s %.3g..%.3g nV/√Hz' % (case['id'], min(density) * 1e9, max(density) * 1e9))
    json.dump(dict(generator='tools/spice-reference/crosscheck.py --ac', ngspice=subprocess.run(
        ['ngspice', '-v'], capture_output=True, text=True).stdout.split('\n')[1].strip(' *'), cases=out, noise=noise),
        open(AC_FIXTURE, 'w'), indent=1)

# Devices at DC: a transistor between two sources, base-emitter and collector-emitter, one swept and the other held,
# and the currents the sources deliver into its base and collector; ngspice's .dc with every node, the device's internal
# ones too, shunted by 1 TΩ to ground as JSpice's are (gmin), so the sources' currents include the same shunts
DEVICE_SWEEPS = [
    dict(id='npn-vbe', note='test NPN card: currents against VBE at VCE 2 V (leakage, high injection, RB, RE)', kind='npn',
         params=GP_NPN, swept='vbe', fixed=2, start=0.45, stop=0.95, step=0.025),
    dict(id='npn-vce', note='test NPN card: currents against VCE at VBE 0.7 V, from reverse through saturation (BR, ISC, RC, VAF)',
         kind='npn', params=GP_NPN, swept='vce', fixed=0.7, start=-2, stop=10, step=0.25),
    dict(id='hot-npn-vbe', note='test NPN card at 70 °C: XTB, XTI and the leakage at temperature', kind='npn', params=GP_NPN,
         swept='vbe', fixed=2, start=0.4, stop=0.9, step=0.025, temperature=70),
    dict(id='pnp-vbe', note='test PNP card: currents against VBE at VCE -2 V', kind='pnp', params=GP_PNP, swept='vbe', fixed=-2,
         start=-0.45, stop=-0.95, step=-0.025),
    dict(id='pnp-vce', note='test PNP card: currents against VCE at VBE -0.7 V', kind='pnp', params=GP_PNP, swept='vce',
         fixed=-0.7, start=2, stop=-10, step=-0.25),
    dict(id='npn-substrate-vce', note='test NPN card with a substrate junction (at ground): currents against VCE at VBE 0.7 V, '
         'the junction conducting where the collector is below ground (ISS, NS)', kind='npn', params=GP_NPN_SUB, swept='vce',
         fixed=0.7, start=-2, stop=6, step=0.25),
    dict(id='hot-npn-substrate-vce', note='that at 90 °C: ISS and the resistances at temperature (TRB1, TRM1, TRE1, TRC1 and '
         'their second coefficients)', kind='npn', params=GP_NPN_SUB, swept='vce', fixed=0.7, start=-2, stop=6, step=0.25,
         temperature=90),
    dict(id='cold-npn-substrate-vbe', note='test NPN card with the resistances\' temperature coefficients at -25 °C: currents '
         'against VBE at VCE 2 V', kind='npn', params=GP_NPN_SUB, swept='vbe', fixed=2, start=0.5, stop=1.05, step=0.025,
         temperature=-25),
    dict(id='pnp-vertical-substrate-vce', note='test PNP card as a vertical transistor (SUBS 1), its substrate junction to its '
         'collector: currents against VCE at VBE -0.7 V, the junction conducting above ground', kind='pnp',
         params=dict(GP_PNP_SUB, subs=1, iss=3e-13), swept='vce', fixed=-0.7, start=2, stop=-6, step=-0.25),
    dict(id='hot-pnp-lateral-vbe', note='test PNP card (lateral: its substrate junction to its base, conducting as the base '
         'goes below ground) at 70 °C: currents against VBE at VCE -2 V', kind='pnp', params=GP_PNP_SUB, swept='vbe', fixed=-2,
         start=-0.4, stop=-0.85, step=-0.025, temperature=70),
    dict(id='diode-forward', note='test diode card: current against forward voltage (N, RS, IKF)', kind='diode', params=TEST_DIODE,
         swept='vd', fixed=0, start=0.2, stop=1.6, step=0.05),
    dict(id='diode-reverse', note='test diode card: reverse current into its 80 V breakdown', kind='diode', params=TEST_DIODE,
         swept='vd', fixed=0, start=-82, stop=0, step=1),
    dict(id='hot-diode-forward', note='test diode card at 70 °C (EG, XTI)', kind='diode', params=TEST_DIODE, swept='vd', fixed=0,
         start=0.2, stop=1.4, step=0.05, temperature=70),
    dict(id='zener-reverse', note='test Zener card: into breakdown at 6.2 V and on (NBV, RS)', kind='zener', params=TEST_ZENER,
         swept='vd', fixed=0, start=-7.5, stop=0.9, step=0.1),
    dict(id='led-forward', note='a red LED with a series resistance: forward current (and its 5 V breakdown, reverse knee)',
         kind='led', params=TEST_LED, swept='vd', fixed=0, start=-6, stop=2.4, step=0.1),
    dict(id='junction-forward', note='test junction card: forward current, the recombination current (ISR, NR) below the '
         'junction\'s, the sidewall\'s with its own NS, the knee on their sum', kind='diode', params=TEST_JUNCTION, swept='vd',
         fixed=0, start=0, stop=1.2, step=0.025),
    dict(id='junction-reverse', note='test junction card: reverse current, the tunnelling currents (JTUN, JTUNSW, NTUN) rising '
         'into the 12 V breakdown', kind='diode', params=TEST_JUNCTION, swept='vd', fixed=0, start=-14, stop=0, step=0.2),
    dict(id='hot-junction-forward', note='test junction card at 100 °C: ISR, JSW with NS and RS (TRS1, TRS2) at temperature',
         kind='diode', params=TEST_JUNCTION, swept='vd', fixed=0, start=0, stop=1.1, step=0.025, temperature=100),
    dict(id='hot-junction-reverse', note='test junction card at 100 °C: the tunnelling (XTITUN, KEG) and the breakdown (TCV) '
         'at temperature', kind='diode', params=TEST_JUNCTION, swept='vd', fixed=0, start=-14, stop=0, step=0.2, temperature=100),
    dict(id='cold-junction-reverse', note='test junction card at -20 °C: the breakdown up by TCV', kind='diode',
         params=TEST_JUNCTION, swept='vd', fixed=0, start=-14, stop=0, step=0.2, temperature=-20),
    dict(id='diode-merged-sidewall', note='test diode card with a sidewall current but no NS: its saturation current added to '
         'IS, forward and into breakdown', kind='diode', params=dict(TEST_DIODE, isw=1e-9), swept='vd', fixed=0, start=-82,
         stop=1.5, step=0.5),
    dict(id='default-npn-vce', note='an NPN at JSpice\'s defaults (Ebers-Moll, BR 1): currents against VCE at VBE 0.65 V',
         kind='npn', params={}, swept='vce', fixed=0.65, start=0, stop=10, step=0.25),
    dict(id='jfet-vgs', note='test JFET card: currents against VGS at VDS 5 V, from cut-off to the gate conducting (B, RS, IS)',
         kind='njfet', params=TEST_JFET, swept='vgs', fixed=5, start=-2.2, stop=0.8, step=0.05),
    dict(id='jfet-vds', note='test JFET card: currents against VDS at VGS -0.6 V, from inverse mode through the linear region '
         'into saturation (LAMBDA, RD)', kind='njfet', params=TEST_JFET, swept='vds', fixed=-0.6, start=-3, stop=12, step=0.25),
    dict(id='hot-jfet-vgs', note='test JFET card at 70 °C (TCV, BEX, XTI)', kind='njfet', params=TEST_JFET, swept='vgs', fixed=5,
         start=-2.2, stop=0.7, step=0.05, temperature=70),
    dict(id='pjfet-vgs', note='the test JFET card as P-channel: currents against VGS at VDS -5 V, from cut-off to the gate '
         'conducting', kind='pjfet', params=TEST_JFET, swept='vgs', fixed=-5, start=2.2, stop=-0.8, step=-0.05),
    dict(id='pjfet-vds', note='the test JFET card as P-channel: currents against VDS at VGS 0.6 V, from inverse mode into '
         'saturation', kind='pjfet', params=TEST_JFET, swept='vds', fixed=0.6, start=3, stop=-12, step=-0.25),
    dict(id='nmos-vgs', note='test NMOS card: currents against VGS at VDS 5 V, through the threshold (RS)', kind='nmos',
         params=TEST_NMOS, swept='vgs', fixed=5, start=0, stop=6, step=0.1),
    dict(id='nmos-vds', note='test NMOS card: currents against VDS at VGS 3.5 V, from the body diode and inverse mode (GAMMA) '
         'through the linear region into saturation (LAMBDA, RD)', kind='nmos', params=TEST_NMOS, swept='vds', fixed=3.5,
         start=-1.5, stop=10, step=0.25),
    dict(id='hot-nmos-vgs', note='test NMOS card at 70 °C (KP, the threshold and IS at temperature)', kind='nmos',
         params=TEST_NMOS, swept='vgs', fixed=5, start=0, stop=6, step=0.1, temperature=70),
    dict(id='pmos-vds', note='test PMOS card: currents against VDS at VGS -3 V, from its body diode through saturation',
         kind='pmos', params=TEST_PMOS, swept='vds', fixed=-3, start=1.5, stop=-10, step=-0.25),
    dict(id='nmos3-vgs', note='level-3 test NMOS card: currents against VGS at VDS 3 V, from subthreshold (NFS) up (THETA, VMAX, '
         'ETA, the short- and narrow-channel effects)', kind='nmos', params=TEST_NMOS3, swept='vgs', fixed=3, start=0, stop=5, step=0.1),
    dict(id='nmos3-vds', note='level-3 test NMOS card: currents against VDS at VGS 2.5 V, from the body diode and inverse mode '
         'through the linear region into saturation (KAPPA\'s channel-length modulation)', kind='nmos', params=TEST_NMOS3,
         swept='vds', fixed=2.5, start=-1, stop=8, step=0.25),
    dict(id='nmos3-vds-weak', note='level-3 test NMOS card: currents against VDS in subthreshold, at VGS 0.7 V', kind='nmos',
         params=TEST_NMOS3, swept='vds', fixed=0.7, start=-0.5, stop=5, step=0.25),
    dict(id='hot-nmos3-vds', note='level-3 test NMOS card at 70 °C', kind='nmos', params=TEST_NMOS3, swept='vds', fixed=2.5,
         start=-1, stop=8, step=0.25, temperature=70),
    dict(id='nmos3b-vgs', note='level-3 test NMOS card without VMAX and NFS: cut off below the threshold', kind='nmos',
         params=TEST_NMOS3B, swept='vgs', fixed=3, start=0, stop=5, step=0.1),
    dict(id='nmos3b-vds', note='level-3 test NMOS card without VMAX and NFS: channel-length modulation by KAPPA alone',
         kind='nmos', params=TEST_NMOS3B, swept='vds', fixed=2.5, start=-1, stop=8, step=0.25),
    dict(id='pmos3-vgs', note='level-3 test PMOS card (no NSUB): currents against VGS at VDS -3 V', kind='pmos',
         params=TEST_PMOS3, swept='vgs', fixed=-3, start=0, stop=-5, step=-0.1),
    dict(id='pmos3-vds', note='level-3 test PMOS card: currents against VDS at VGS -2.5 V', kind='pmos', params=TEST_PMOS3,
         swept='vds', fixed=-2.5, start=1, stop=-8, step=-0.25),
    dict(id='nmos2-vgs', note='level-2 test NMOS card: currents against VGS at VDS 3 V, from subthreshold (NFS) up (UCRIT and '
         'UEXP, XJ, DELTA)', kind='nmos', params=TEST_NMOS2, swept='vgs', fixed=3, start=0, stop=5, step=0.1),
    dict(id='nmos2-vds', note='level-2 test NMOS card: currents against VDS at VGS 2.5 V, from the body diode and inverse mode '
         'into saturation (channel-length modulation from NSUB)', kind='nmos', params=TEST_NMOS2, swept='vds', fixed=2.5,
         start=-1, stop=8, step=0.25),
    dict(id='nmos2-vds-weak', note='level-2 test NMOS card: currents against VDS in subthreshold, at VGS 0.7 V', kind='nmos',
         params=TEST_NMOS2, swept='vds', fixed=0.7, start=-0.5, stop=5, step=0.25),
    dict(id='hot-nmos2-vgs', note='level-2 test NMOS card at 70 °C', kind='nmos', params=TEST_NMOS2, swept='vgs', fixed=3,
         start=0, stop=5, step=0.1, temperature=70),
    dict(id='nmos2b-vgs', note='level-2 test NMOS card with VMAX (Baum\'s saturation voltage, NEFF) and without NFS', kind='nmos',
         params=TEST_NMOS2B, swept='vgs', fixed=3, start=0, stop=5, step=0.1),
    dict(id='nmos2b-vds', note='level-2 test NMOS card with VMAX: currents against VDS at VGS 2.5 V', kind='nmos',
         params=TEST_NMOS2B, swept='vds', fixed=2.5, start=-1, stop=8, step=0.25),
    dict(id='pmos2-vgs', note='level-2 test PMOS card (LAMBDA given, no NSUB): currents against VGS at VDS -3 V', kind='pmos',
         params=TEST_PMOS2, swept='vgs', fixed=-3, start=0, stop=-5, step=-0.1),
    dict(id='pmos2-vds', note='level-2 test PMOS card: currents against VDS at VGS -2.5 V', kind='pmos', params=TEST_PMOS2,
         swept='vds', fixed=-2.5, start=1, stop=-8, step=-0.25),
    dict(id='default-nmos-vds', note='an NMOS at JSpice\'s defaults: currents against VDS at VGS 2.5 V, from its body diode '
         'conducting', kind='nmos', params={}, swept='vds', fixed=2.5, start=-0.6, stop=10, step=0.2),
    dict(id='default-jfet-vds', note='a JFET at JSpice\'s defaults: currents against VDS at VGS -0.5 V (inverse mode down to the '
         'gate-drain junction conducting)', kind='njfet', params={}, swept='vds', fixed=-0.5, start=-1.1, stop=10, step=0.1),
]

def run_ngspice_dc(sweep):
    part = dict(kind=sweep['kind'], name='Q1', params=sweep['params'], connections={})
    if sweep['kind'] in ('diode', 'zener', 'led'):
        # a diode across one source: the current into its anode
        data = tempfile.mktemp(suffix='.txt')
        deck = '\n'.join(['* JSpice device check',
                          '.options reltol=1e-9 abstol=1e-18 vntol=1e-12 gmin=1e-12 rshunt=1e12 itl1=500 itl2=500',
                          temperature_options(sweep.get('temperature', 27)),
                          'VD a 0 DC %.12g' % sweep['start'], 'D1 a 0 DT', '.model DT D(%s)' % diode_card(part, sweep['kind']),
                          '.control', 'dc VD %.12g %.12g %.12g' % (sweep['start'], sweep['stop'], sweep['step']),
                          'wrdata %s i(VD)' % data, 'quit', '.endc', '.end']) + '\n'
        with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
            f.write(deck)
        result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
        if not os.path.exists(data):
            sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
        rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
        os.unlink(data)
        return [row[0] for row in rows], [-row[1] for row in rows], None
    temperature = sweep.get('temperature', 27)
    data = tempfile.mktemp(suffix='.txt')
    if sweep['kind'] in ('njfet', 'pjfet', 'nmos', 'pmos'):
        # a JFET or MOSFET between two sources, gate-source and drain-source: the currents into its gate and drain
        held = 'VDS' if sweep['swept'] == 'vgs' else 'VGS'
        jfet = 'NJF' if sweep['kind'] == 'njfet' else 'PJF'
        device = ['J1 d g 0 JT', '.model JT %s(%s)' % (jfet, jfet_card(part))] if sweep['kind'] in ('njfet', 'pjfet') else \
            ['M1 d g 0 0 MT ' + mosfet_instance(part), '.model MT %s(%s)' % (sweep['kind'].upper(), mosfet_card(part, sweep['kind']))]
        deck = '\n'.join(['* JSpice device check',
                          '.options reltol=1e-9 abstol=1e-18 vntol=1e-12 gmin=1e-12 rshunt=1e12 itl1=500 itl2=500',
                          temperature_options(temperature),
                          'VGS g 0 DC %.12g' % (sweep['fixed'] if held == 'VGS' else sweep['start']),
                          'VDS d 0 DC %.12g' % (sweep['fixed'] if held == 'VDS' else sweep['start']),
                          ] + device + [
                          '.control', 'dc %s %.12g %.12g %.12g' % (sweep['swept'].upper(), sweep['start'], sweep['stop'], sweep['step']),
                          'wrdata %s i(VGS) i(VDS)' % data, 'quit', '.endc', '.end']) + '\n'
        with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
            f.write(deck)
        result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
        if not os.path.exists(data):
            sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
        rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
        os.unlink(data)
        return [row[0] for row in rows], [-row[1] for row in rows], [-row[3] for row in rows]
    held = 'VCE' if sweep['swept'] == 'vbe' else 'VBE'
    deck = '\n'.join(['* JSpice device check',
                      '.options reltol=1e-9 abstol=1e-18 vntol=1e-12 gmin=1e-12 rshunt=1e12 itl1=500 itl2=500',
                      temperature_options(temperature),
                      'VBE b 0 DC %.12g' % (sweep['fixed'] if held == 'VBE' else sweep['start']),
                      'VCE c 0 DC %.12g' % (sweep['fixed'] if held == 'VCE' else sweep['start']),
                      'Q1 c b 0 QT', '.model QT %s(%s)' % (sweep['kind'].upper(), bipolar_card(part)),
                      '.control', 'dc %s %.12g %.12g %.12g' % (sweep['swept'].upper(), sweep['start'], sweep['stop'], sweep['step']),
                      'wrdata %s i(VBE) i(VCE)' % data, 'quit', '.endc', '.end']) + '\n'
    with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
        f.write(deck)
    result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
    if not os.path.exists(data):
        sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
    rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
    os.unlink(data)
    # a source's current runs into its + terminal: the transistor's is the opposite
    return [row[0] for row in rows], [-row[1] for row in rows], [-row[3] for row in rows]

def devices_main():
    out = []
    for sweep in DEVICE_SWEEPS:
        voltages, base, collector = run_ngspice_dc(sweep)
        entry = dict(id=sweep['id'], note=sweep['note'], kind=sweep['kind'], params=sweep['params'], swept=sweep['swept'],
                     fixed=sweep['fixed'], voltages=[round(v, 9) for v in voltages])
        if collector is None:
            entry['anode'] = [float('%.12g' % i) for i in base]
        elif sweep['kind'] in ('njfet', 'pjfet', 'nmos', 'pmos'):
            entry.update(gate=[float('%.12g' % i) for i in base], drain=[float('%.12g' % i) for i in collector])
        else:
            entry.update(base=[float('%.12g' % i) for i in base], collector=[float('%.12g' % i) for i in collector])
        if 'temperature' in sweep:
            entry['temperature'] = sweep['temperature']
        out.append(entry)
        currents = collector if collector is not None else base
        print('%-18s %.4g..%.4g A' % (sweep['id'], min(currents), max(currents)))
    json.dump(dict(generator='tools/spice-reference/crosscheck.py --devices', ngspice=subprocess.run(
        ['ngspice', '-v'], capture_output=True, text=True).stdout.split('\n')[1].strip(' *'), sweeps=out),
        open(DEVICE_FIXTURE, 'w'), indent=1)

# MARK: - Netlists as written

# Decks ngspice runs as they are and JSpice imports (SpiceNetlist) and runs: E, F, G, H and B sources in every form (gain,
# POLY, VALUE, TABLE, V= and I=, .param constants), and a subcircuit of them (an op-amp macromodel after Boyle's, with
# test values, not any maker's) whose F and H read a source inside it
# PSpice's VSWITCH and ISWITCH: the resistance's logarithm a cubic of the control between its off and on values (as
# SpiceNetlist.switchResistance writes it), for ngspice, which has neither
def switch_resistance(control, on, off, ron, roff):
    lm, lr = math.log(math.sqrt(ron * roff)), math.log(ron / roff)
    x = '((max(min(%s,%.17g),%.17g)-(%.17g))/(%.17g))' % (control, max(on, off), min(on, off), (on + off) / 2, on - off)
    return 'exp(%.17g+(%.17g)*(1.5*%s-2*%s*%s*%s))' % (lm, lr, x, x, x, x)

NETLIST_CASES = [
    dict(id='controlled-sources', note='E, F, G, H (gain and POLY), B (V= and I=), TABLE and VALUE, driven by a 1 kHz sine',
         duration=2e-3, probes=['e1', 'g1', 'f1', 'h1', 'p2', 'b1', 'b2', 't3', 'v4'], netlist='''controlled sources
.param gain=3 rload=2k
VIN in 0 SIN(0 1 1k)
R1 in a 1k
VSENSE a b DC 0
R2 b 0 1k
E1 e1 0 in 0 {gain}
RE1 e1 0 10k
G1 0 g1 in 0 1m
RG1 g1 0 {rload}
F1 0 f1 VSENSE 2
RF1 f1 0 1k
H1 h1 0 VSENSE 500
RH1 h1 0 10k
E2 p2 0 POLY(2) (in,0) (e1,0) 0.1 0.5 0.2 0.05 0.01 0.02
RP2 p2 0 10k
B1 b1 0 V=2*tanh(V(in)*1.5) + 0.1*V(e1,in)
RB1 b1 0 10k
B2 0 b2 I=1m*V(in)^2 + 0.5m*I(VSENSE)*1k
RB2 b2 0 1k
E3 t3 0 TABLE {V(in)} = (-1,-0.5) (0,0) (0.5,1) (1,1.2)
RT3 t3 0 10k
EV v4 0 VALUE={V(in)*V(in) - 0.3*abs(V(in)) + max(min(V(e1), 2), -2)}
RV4 v4 0 10k
''', ngspice=None),
    dict(id='opamp-macromodel', note='an inverting amplifier (gain 4.7) with a Boyle-style op-amp macromodel: an NPN pair, G and '
         'POLY G stages with Miller compensation, H and F reading the output current, a B source limiting the swing',
         duration=2e-3, probes=['out', 'inv'], netlist='''op-amp macromodel
.subckt OPX inp inn vcc vee out
Q1 c1 inn e1 QIN
Q2 c2 inp e2 QIN
RC1 vcc c1 5.3k
RC2 vcc c2 5.3k
RE1 e1 e 2k
RE2 e2 e 2k
IEE e vee 20u
GA n6 0 c1 c2 1.9e-4
R2 n6 0 100k
CC n6 n7 30p
GB n7 0 POLY(2) (n6,0) (vcc,vee) 0 2.4 0 0.001
RO2 n7 0 50
VSENSE n7 n8 DC 0
HLIM n9 0 VSENSE 1
EOUT n10 0 VALUE={V(n8) - 0.05*tanh(V(n9)/0.02)}
BOUT out 0 V=max(min(V(n10), V(vcc)-1.5), V(vee)+1.5)
FCLAMP 0 n6 VSENSE 0.01
.model QIN NPN(IS=8e-16 BF=120 VAF=80)
.ends
VCC vcc 0 DC 12
VEE vee 0 DC -12
VIN in 0 SIN(0 0.5 2k)
R1 in inv 10k
R2 inv out 47k
RL out 0 2k
X1 0 inv vcc vee out OPX
'''),
    dict(id='jfet-opamp-library', note='two JFET-input op-amps from a library file (.lib with sections, a .include within it), '
         'one given PARAMS:, a .func limiting the output, P-JFETs, a diode and a transistor with area factors',
         duration=3e-3, probes=['out', 'out2', 'dk', 'e3'], files={
             'opamps.lib': """* a test library (not a vendor's): sections, a subcircuit with parameters
.lib other
.subckt JOPA a b
R1 a b 1
.ends
.endl
.lib jfet
.include parts.mod
.subckt JOPA inp inn vcc vee out PARAMS: GM=1.9e-4 RO=50
.param KB={120/RO}
.func clip(x, lo, hi) {max(min(x, hi), lo)}
ISS vcc 10 DC 200u
J1 11 inn 10 JX 2
J2 12 inp 10 JX 2
RD1 11 vee 3k
RD2 12 vee 3k
GA n6 0 11 12 {GM}
R2 n6 0 100k
CC n6 n7 30p
GB n7 0 n6 0 {KB}
RO2 n7 0 {RO}
BOUT out 0 V=clip(V(n7), V(vee)+1.5, V(vcc)-1.5)
.model JX PJF(IS=15e-12 BETA=135e-6 VTO=-1 LAMBDA=0.01 CGS=3p CGD=1p RD=10 RS=10)
.ends
.endl
""",
             'parts.mod': """* models for the test library
.model QB NPN(IS=2e-15 BF=150 VAF=90 RB=50 RE=0.5 CJE=5p CJC=3p)
.model DCLAMP D(IS=1e-14 RS=5 CJO=2p N=1.2)
"""}, netlist="""JFET-input op-amps from a library
.lib opamps.lib jfet
.param rf=22k
VCC vcc 0 DC 15
VEE vee 0 DC -15
VIN in 0 SIN(0 0.4 1k)
R1 in inv 10k
R2 inv out {rf}
RL out 0 2k
X1 0 inv vcc vee out JOPA PARAMS: GM=3e-4
R3 out f1 4.7k
C3 f1 0 4.7n
X2 f1 out2 vcc vee out2 JOPA
RL2 out2 0 10k
D1 out2 dk DCLAMP area=4
R4 dk 0 3.3k
Q1 vcc out2 e3 QB 3
RE3 e3 vee 4.7k
"""),
    dict(id='switches', note='PSpice\'s smooth VSWITCH (a shunt to ground, swept through its band by a sine) and ISWITCH (read '
         'from a source\'s current), and resistors with a model: R_NOISELESS and one scaling its value. ngspice has none of '
         'them: its deck spells the switches\' resistance (PSpice\'s formula) as B sources',
         duration=4e-3, probes=['a', 'c', 'd2'], netlist="""switches and model resistors
VIN in 0 SIN(0 2 1k)
VCTL ctl 0 SIN(0.6 0.8 500)
R1 in a R_NOISELESS 1k
S1 a 0 ctl 0 SMOD
RL a 0 10k
VSENSE in d DC 0
RS d 0 RHALF 2k
V2 b 0 DC 1
W1 b c VSENSE WMOD
RW c 0 2k
CW c 0 100n
R2 a d2 RHALF 4k
C2 d2 0 47n
.model R_NOISELESS RES(T_ABS=-273.15)
.model RHALF RES(R=0.5)
.model SMOD VSWITCH(RON=10 ROFF=1MEG VON=1 VOFF=0.2)
.model WMOD ISWITCH(RON=50 ROFF=100k ION=1m IOFF=0.2m)
""", ngspice="""switches and model resistors (ngspice: the switches as B sources)
VIN in 0 SIN(0 2 1k)
VCTL ctl 0 SIN(0.6 0.8 500)
R1 in a 1k
BS1 a 0 I=V(a,0)/%s
RL a 0 10k
VSENSE in d DC 0
RS d 0 1k
V2 b 0 DC 1
BW1 b c I=V(b,c)/%s
RW c 0 2k
CW c 0 100n
R2 a d2 2k
C2 d2 0 47n
""" % (switch_resistance('V(ctl,0)', 1, 0.2, 10, 1e6), switch_resistance('i(VSENSE)', 1e-3, 0.2e-3, 50, 100e3))),
    dict(id='mosfet-levels', note='MOSFET cards as makers write them, of levels 1, 2 and 3 (test values, not any maker\'s): '
         'thresholds, body effect and transconductance worked out from TOX, NSUB, U0, TPG and NSS, the bulk junctions from '
         'CJ, CJSW and JS with each transistor\'s areas and perimeters, the resistances from RSH; one with its bulk on a net '
         'of its own', duration=1e-6, probes=['d1', 'd2', 'd3', 'd4'], netlist="""MOSFET levels as written
VDD vdd 0 DC 5
VB bb 0 DC -1
VIN in 0 SIN(1.5 1.2 2MEG)
RG in g 10k
M1 d1 g 0 bb N3 W=40u L=2u AD=120p AS=160p PD=46u PS=48u
RD1 vdd d1 4.7k
M2 d2 g 0 0 N2 W=30u L=2.5u AD=90p AS=90p PD=36u PS=36u NRD=2 NRS=1.5
RD2 vdd d2 6.8k
RG3 in g3 10k
M3 d3 g3 vdd vdd P3 W=60u L=2u
RD3 d3 0 4.7k
M4 d4 g 0 0 N1 W=20u L=2u AD=50p AS=70p PD=24u PS=28u
RD4 vdd d4 10k
.model N3 NMOS(LEVEL=3 TOX=25n NSUB=2e16 U0=580 VMAX=1.8e5 XJ=0.25u LD=0.2u THETA=0.06 ETA=0.4 KAPPA=0.5 NFS=3e11
+ DELTA=0.9 CGSO=2.5e-10 CGDO=2.5e-10 CGBO=3e-10 CJ=3e-4 MJ=0.5 CJSW=4e-10 MJSW=0.3 PB=0.8 JS=1e-4 RSH=25 TPG=1 NSS=1e10)
.model N2 NMOS(LEVEL=2 TOX=30n NSUB=1.5e16 UO=600 UCRIT=6e4 UEXP=0.12 VMAX=9e4 NEFF=2.5 XJ=0.3u LD=0.18u DELTA=1.1
+ NFS=2e11 CGSO=2e-10 CGDO=2e-10 CJ=2.5e-4 CJSW=3.5e-10 JS=5e-5 RSH=30 TPG=-1)
.model P3 PMOS(LEVEL=3 VTO=-0.85 KP=2.2e-5 GAMMA=0.55 PHI=0.68 TOX=25n THETA=0.1 ETA=0.5 KAPPA=0.3 RD=40 RS=30
+ CGSO=3e-10 CGDO=3e-10 CBD=40f CBS=50f)
.model N1 NMOS(LEVEL=1 VTO=0.9 KP=6e-5 GAMMA=0.4 LAMBDA=0.03 TOX=30n LD=0.15u CJ=2e-4 CJSW=3e-10 MJSW=0.4 JS=2e-5
+ CGSO=2e-10 CGDO=2e-10)
"""),
]

# ngspice rounds a TABLE's corners (a quadratic over a tenth of the shorter segment on either side); PSpice's TABLE,
# which makers' models are written for, and JSpice's are sharp: ngspice gets the table as a B source with sharp corners
SHARP_TABLE = ('B3 t3 0 V=V(in) < -1 ? -0.5 : V(in) < 0 ? -0.5 + 0.5*(V(in)+1) : V(in) < 0.5 ? 2*V(in) : '
               'V(in) < 1 ? 1 + 0.4*(V(in)-0.5) : 1.2\n')
for _case in NETLIST_CASES:
    if _case['id'] == 'controlled-sources':
        _case['ngspice'] = _case['netlist'].replace('E3 t3 0 TABLE {V(in)} = (-1,-0.5) (0,0) (0.5,1) (1,1.2)\n', SHARP_TABLE)

def netlists_main():
    out = []
    for case in NETLIST_CASES:
        # the deck and the files it includes, side by side
        folder = tempfile.mkdtemp()
        for name, text in case.get('files', {}).items():
            with open(os.path.join(folder, name), 'w') as f:
                f.write(text)
        data = os.path.join(folder, 'data.txt')
        step = case['duration'] / 500
        # (the deck as ngspice can run it, when it differs)
        deck = (case.get('ngspice') or case['netlist']) + '\n'.join([
            '.options reltol=1e-6 abstol=1e-13 vntol=1e-8 gmin=1e-12 method=gear maxord=2 itl4=200',
            '.tran %.6g %.12g 0 %.6g uic' % (step, case['duration'], step), '.control', 'run',
            'wrdata %s %s' % (data, ' '.join('v(%s)' % p for p in case['probes'])), 'quit', '.endc', '.end']) + '\n'
        with open(os.path.join(folder, 'deck.cir'), 'w') as f:
            f.write(deck)
        result = subprocess.run(['ngspice', '-b', 'deck.cir'], capture_output=True, text=True, timeout=600, cwd=folder)
        if not os.path.exists(data):
            sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
        rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
        os.unlink(data)
        time = [row[0] for row in rows]
        entry = dict(id=case['id'], note=case['note'], netlist=case['netlist'], duration=case['duration'],
                     times=[float('%.9g' % t) for t in time], probes=[])
        if 'files' in case:
            entry['files'] = case['files']
        for k, probe in enumerate(case['probes']):
            values = [row[2 * k + 1] for row in rows]
            entry['probes'].append(dict(net=probe, values=[float('%.7g' % v) for v in values]))
            print('%-18s %-6s %.4g..%.4g V' % (case['id'], probe, min(values), max(values)))
        out.append(entry)
    json.dump(dict(generator='tools/spice-reference/crosscheck.py --netlists', ngspice=subprocess.run(
        ['ngspice', '-v'], capture_output=True, text=True).stdout.split('\n')[1].strip(' *'), cases=out),
        open(NETLIST_FIXTURE, 'w'), indent=1)

# MARK: - DC sweeps

# Whole circuits swept at DC: ngspice's .dc with one or two axes (a source's value, a resistor's resistance or the
# temperature), and JSpice's DC sweep of the same parts. Each axis is the JSpice part it steps (None: the temperature)
# from start to stop by step; probes are nets (their voltages) and `currents` voltage sources (the current each delivers
# from its plus terminal). Every node is shunted by 1 TΩ to ground in ngspice as in JSpice. Capacitors are open and
# inductors shorted in both; a sine source rests at its offset and a square wave at its low level.
DC_OPTIONS = '.options reltol=1e-9 abstol=1e-18 vntol=1e-12 gmin=1e-12 rshunt=1e12 itl1=500 itl2=500'

def axis(part, start, stop, step):
    return dict(part=part, start=start, stop=stop, step=step)

DC_CASES = [
    dict(id='divider-resistor', note='a divider whose lower resistor is stepped: a resistor as the swept quantity',
         axes=[axis('R2', 100, 10_000, 100)], probes=['out'], currents=['V1'], parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=5),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=4700),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='diode-clamp', note='the test diode card behind 1 kΩ, its source swept from reverse to forward, with a capacitor '
         'across it (open at DC) and an inductor in series (a short)', axes=[axis('V1', -5, 5, 0.1)], probes=['a', 'k'],
         currents=['V1'], parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'R1', dict(a='in', b='l'), resistance=1000),
        P('inductor', 'L1', dict(a='l', b='a'), inductance=1e-3),
        P('diode', 'D1', dict(anode='a', cathode='k'), **TEST_DIODE),
        P('resistor', 'R2', dict(a='k', b='GND'), resistance=47),
        P('capacitor', 'C1', dict(a='a', b='GND'), capacitance=1e-6)]),
    dict(id='zener-regulator', note='the test Zener card regulating a supply swept from 0 to 15 V',
         axes=[axis('V1', 0, 15, 0.25)], probes=['out'], currents=['V1'], parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=220),
        P('zener', 'D1', dict(anode='GND', cathode='out'), **TEST_ZENER),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='common-emitter-transfer', note='the common-emitter amplifier with the test Gummel-Poon card, its base source '
         'swept from cut-off through the active region into saturation; its coupling and bypass capacitors open',
         axes=[axis('VB', 0, 3, 0.05)], probes=['col', 'emi', 'base'], currents=['VCC', 'VB'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=12),
        P('dcVoltage', 'VB', dict(plus='vb', minus='GND'), voltage=0),
        P('resistor', 'RB', dict(a='vb', b='base'), resistance=10_000),
        P('resistor', 'RC', dict(a='vcc', b='col'), resistance=4700),
        P('resistor', 'RE', dict(a='emi', b='GND'), resistance=1000),
        P('capacitor', 'CE', dict(a='emi', b='GND'), capacitance=10e-6),
        P('npn', 'Q1', dict(base='base', collector='col', emitter='emi'), **GP_NPN),
        P('capacitor', 'COUT', dict(a='col', b='out'), capacitance=1e-6),
        P('resistor', 'RL', dict(a='out', b='GND'), resistance=10_000)]),
    dict(id='npn-output-family', note='the test NPN card\'s output characteristics: VCE swept at each of five base currents '
         '(a current source as the second axis)', axes=[axis('VCE', 0, 10, 0.25), axis('IB', 10e-6, 50e-6, 10e-6)],
         probes=['b'], currents=['VCE'], parts=[
        P('dcVoltage', 'VCE', dict(plus='c', minus='GND'), voltage=0),
        P('currentSource', 'IB', dict(plus='b', minus='GND'), current=10e-6),
        P('npn', 'Q1', dict(base='b', collector='c', emitter='GND'), **GP_NPN)]),
    dict(id='npn-substrate-terminal', note='the test NPN card with its substrate a fourth terminal, swept from reverse to '
         'forward against the collector at two collector voltages', axes=[axis('VS', -3, 1.5, 0.1), axis('VCE', 0.3, 2.3, 2)],
         probes=['b'], currents=['VS', 'VCE'], parts=[
        P('dcVoltage', 'VCE', dict(plus='c', minus='GND'), voltage=0.3),
        P('dcVoltage', 'VS', dict(plus='s', minus='GND'), voltage=0),
        P('currentSource', 'IB', dict(plus='b', minus='GND'), current=20e-6),
        P('npn', 'Q1', dict(base='b', collector='c', emitter='GND', substrate='s'), **dict(GP_NPN_SUB, substrate=1))]),
    dict(id='pnp-substrate-terminal', note='the test PNP card (lateral) with its substrate a fourth terminal, swept up past '
         'its base', axes=[axis('VS', 0, 5, 0.1)], probes=['b', 'c'], currents=['VS', 'VCC'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=5),
        P('dcVoltage', 'VS', dict(plus='s', minus='GND'), voltage=0),
        P('resistor', 'RB', dict(a='b', b='GND'), resistance=220_000),
        P('resistor', 'RC', dict(a='c', b='GND'), resistance=1000),
        P('pnp', 'Q1', dict(base='b', collector='c', emitter='vcc', substrate='s'), **dict(GP_PNP_SUB, substrate=1))]),
    dict(id='npn-resistances-temperature', note='the test NPN card driven hard (60 mA) from -40 to 125 °C: its base, emitter '
         'and collector resistances with their temperature coefficients', axes=[axis(None, -40, 125, 15)], probes=['b', 'c'],
         currents=['VCC', 'VB'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=5),
        P('dcVoltage', 'VB', dict(plus='vb', minus='GND'), voltage=2),
        P('resistor', 'RB', dict(a='vb', b='b'), resistance=470),
        P('resistor', 'RC', dict(a='vcc', b='c'), resistance=47),
        P('npn', 'Q1', dict(base='b', collector='c', emitter='GND'), **GP_NPN_SUB)]),
    dict(id='pnp-mirror-temperature', note='a PNP current mirror (test card) into 2.2 kΩ, the temperature stepped from -40 to '
         '125 °C', axes=[axis(None, -40, 125, 15)], probes=['ref', 'out'], currents=['VCC'], parts=[
        P('dcVoltage', 'VCC', dict(plus='vcc', minus='GND'), voltage=9),
        P('pnp', 'Q1', dict(base='ref', collector='ref', emitter='vcc'), **GP_PNP),
        P('pnp', 'Q2', dict(base='ref', collector='out', emitter='vcc'), **GP_PNP),
        P('resistor', 'R1', dict(a='ref', b='GND'), resistance=8200),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=2200)]),
    dict(id='zener-temperature-coefficients', note='the test Zener card with TCV, TRS1, TRS2 and a recombination current, '
         'regulating 15 V through 220 Ω from -40 to 125 °C', axes=[axis(None, -40, 125, 15)], probes=['out'], currents=['V1'],
         parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=15),
        P('resistor', 'R1', dict(a='in', b='out'), resistance=220),
        P('zener', 'D1', dict(anode='GND', cathode='out'), **dict(TEST_ZENER, tcv=2.5e-3, trs1=6e-3, trs2=2e-5, isr=1e-12)),
        P('resistor', 'R2', dict(a='out', b='GND'), resistance=1000)]),
    dict(id='junction-sweep', note='the test junction card through 1 kΩ, swept from -16 V (its breakdown, the tunnelling) to '
         '+5 V at 0 and 90 °C', axes=[axis('V1', -16, 5, 0.25), axis(None, 0, 90, 90)], probes=['a'], currents=['V1'], parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=1000),
        P('diode', 'D1', dict(anode='a', cathode='GND'), **TEST_JUNCTION)]),
    dict(id='diode-temperature-family', note='the test diode card\'s forward curve at -25, 25, 75 and 125 °C (the temperature '
         'as the second axis)', axes=[axis('V1', 0, 1.2, 0.05), axis(None, -25, 125, 50)], probes=['a'], currents=['V1'], parts=[
        P('dcVoltage', 'V1', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'R1', dict(a='in', b='a'), resistance=100),
        P('diode', 'D1', dict(anode='a', cathode='GND'), **TEST_DIODE)]),
    dict(id='nmos-output-family', note='the test NMOS card\'s output characteristics: VDS from the body diode to saturation at '
         'each of four gate voltages', axes=[axis('VDS', -1, 10, 0.25), axis('VGS', 2.5, 4, 0.5)], probes=[],
         currents=['VDS', 'VGS'], parts=[
        P('dcVoltage', 'VDS', dict(plus='d', minus='GND'), voltage=0),
        P('dcVoltage', 'VGS', dict(plus='g', minus='GND'), voltage=2.5),
        P('nmos', 'M1', dict(gate='g', drain='d', source='GND'), **TEST_NMOS)]),
    dict(id='nmos-bulk-junctions', note='the level-1 test NMOS card with its bulk a fourth terminal and a bulk-source junction '
         'of its own saturation current: the bulk swept from reverse to forward at VDS 0.2 V and -0.2 V', probes=[],
         axes=[axis('VBS', -1.5, 0.75, 0.05), axis('VDS', -0.2, 0.2, 0.4)], currents=['VBS', 'VDS', 'VGS'], parts=[
        P('dcVoltage', 'VDS', dict(plus='d', minus='GND'), voltage=0.2),
        P('dcVoltage', 'VGS', dict(plus='g', minus='GND'), voltage=3),
        P('dcVoltage', 'VBS', dict(plus='b', minus='GND'), voltage=0),
        P('nmos', 'M1', dict(gate='g', drain='d', source='GND', bulk='b'), **dict(TEST_NMOS, bulk=1, saturationCurrentS=5e-13))]),
    dict(id='nmos3-body-effect', note='the level-3 test NMOS card with its bulk a fourth terminal: the drain current against '
         'VGS at bulk voltages from 0 to -3 V', probes=[], axes=[axis('VGS', 0, 5, 0.1), axis('VBS', 0, -3, 1)],
         currents=['VDS', 'VBS'], parts=[
        P('dcVoltage', 'VDS', dict(plus='d', minus='GND'), voltage=3),
        P('dcVoltage', 'VGS', dict(plus='g', minus='GND'), voltage=0),
        P('dcVoltage', 'VBS', dict(plus='b', minus='GND'), voltage=0),
        P('nmos', 'M1', dict(gate='g', drain='d', source='GND', bulk='b'), **dict(TEST_NMOS3, bulk=1))]),
    dict(id='nmos2-body-effect', note='the level-2 test NMOS card the same way', probes=[],
         axes=[axis('VGS', 0, 5, 0.1), axis('VBS', 0, -3, 1)], currents=['VDS', 'VBS'], parts=[
        P('dcVoltage', 'VDS', dict(plus='d', minus='GND'), voltage=3),
        P('dcVoltage', 'VGS', dict(plus='g', minus='GND'), voltage=0),
        P('dcVoltage', 'VBS', dict(plus='b', minus='GND'), voltage=0),
        P('nmos', 'M1', dict(gate='g', drain='d', source='GND', bulk='b'), **dict(TEST_NMOS2, bulk=1))]),
    dict(id='nmos3-temperature', note='the level-3 test NMOS card as a diode-connected load on 5 V through 10 kΩ, from -40 to '
         '125 °C', probes=['d'], axes=[axis(None, -40, 125, 15)], currents=['VDD'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('resistor', 'RD', dict(a='vdd', b='d'), resistance=10_000),
        P('nmos', 'M1', dict(gate='d', drain='d', source='GND'), **TEST_NMOS3)]),
    dict(id='nmos2-temperature', note='the level-2 test NMOS card the same way', probes=['d'], axes=[axis(None, -40, 125, 15)],
         currents=['VDD'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('resistor', 'RD', dict(a='vdd', b='d'), resistance=10_000),
        P('nmos', 'M1', dict(gate='d', drain='d', source='GND'), **TEST_NMOS2)]),
    dict(id='cmos-inverter-transfer', note='a CMOS inverter of the test cards: its transfer curve and supply current',
         axes=[axis('VIN', 0, 5, 0.05)], probes=['out'], currents=['VDD'], parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=5),
        P('dcVoltage', 'VIN', dict(plus='in', minus='GND'), voltage=0),
        P('pmos', 'M1', dict(gate='in', drain='out', source='vdd'), **TEST_PMOS),
        P('nmos', 'M2', dict(gate='in', drain='out', source='GND'), **TEST_NMOS),
        P('resistor', 'RL', dict(a='out', b='GND'), resistance=1e6),
        P('capacitor', 'CL', dict(a='out', b='GND'), capacitance=10e-9)]),
    dict(id='jfet-transfer', note='the test JFET card as a common-source stage with a source resistor: its gate swept from '
         'cut-off to the gate junction conducting', axes=[axis('VG', -3, 1, 0.05)], probes=['drain', 'src'], currents=['VDD', 'VG'],
         parts=[
        P('dcVoltage', 'VDD', dict(plus='vdd', minus='GND'), voltage=12),
        P('dcVoltage', 'VG', dict(plus='gate', minus='GND'), voltage=0),
        P('resistor', 'RD', dict(a='vdd', b='drain'), resistance=2200),
        P('resistor', 'RS', dict(a='src', b='GND'), resistance=330),
        P('njfet', 'J1', dict(gate='gate', drain='drain', source='src'), **TEST_JFET)]),
    dict(id='opamp-transfer', note='a TL072 inverting amplifier of gain 10 swept from rail to rail: the op-amp at DC (its '
         'internal pole settled) and its swing. Against its rails the deck\'s stage sits up to 50 mV from where JSpice holds '
         'it (a steep smooth limit, which ngspice needs, for a hard one): 0.5 mV at the output there', tolerance=5e-5,
         absolute=5e-5, axes=[axis('VIN', -2.5, 2.5, 0.05)], probes=['out', 'inv'], currents=['VIN'], parts=[
        P('dcVoltage', 'VIN', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'R1', dict(a='in', b='inv'), resistance=10_000),
        P('resistor', 'R2', dict(a='inv', b='out'), resistance=100_000),
        P('capacitor', 'C2', dict(a='inv', b='out'), capacitance=100e-12),
        P('opAmp', 'U1', dict(minus='inv', plus='GND', out='out'), **TL072)]),
    dict(id='triode-transfer', note='the 12AX7 stage with its grid swept from cut-off into grid current',
         axes=[axis('VG', -5, 2, 0.1)], probes=['plate', 'cath'], currents=['VB'], parts=[
        P('dcVoltage', 'VB', dict(plus='bplus', minus='GND'), voltage=250),
        P('dcVoltage', 'VG', dict(plus='in', minus='GND'), voltage=0),
        P('resistor', 'RG', dict(a='in', b='grid'), resistance=68_000),
        P('triode', 'V1', dict(grid='grid', plate='plate', cathode='cath'), **TUBE_12AX7),
        P('resistor', 'RP', dict(a='bplus', b='plate'), resistance=100_000),
        P('resistor', 'RK', dict(a='cath', b='GND'), resistance=1500),
        P('capacitor', 'CK', dict(a='cath', b='GND'), capacitance=22e-6)]),
    dict(id='current-source-led', note='a red LED (with a series resistance) fed by a current source stepped from 0 to 30 mA, '
         'a sine source in series resting at its 0.5 V offset', axes=[axis('I1', 0, 30e-3, 1e-3)], probes=['a', 'k'], currents=[],
         parts=[
        P('currentSource', 'I1', dict(plus='a', minus='GND'), current=0),
        P('led', 'D1', dict(anode='a', cathode='k'), **TEST_LED),
        P('acVoltage', 'V2', dict(plus='k', minus='m'), amplitude=2, offset=0.5, frequency=1000),
        P('resistor', 'R1', dict(a='m', b='GND'), resistance=100)]),
]

def run_ngspice_dc_case(case):
    lines, models = spice_elements(case['parts'])
    lines[1] = DC_OPTIONS
    data = tempfile.mktemp(suffix='.txt')
    words = []
    for a in case['axes']:
        if a['part'] is None:
            name = 'TEMP'
        else:
            kind = next(p['kind'] for p in case['parts'] if p['name'] == a['part'])
            name = {'resistor': 'R', 'currentSource': 'I'}.get(kind, 'V') + a['part']
        # (the step with the sign that runs towards the stop, as JSpice takes it whatever its sign)
        step = abs(a['step']) * (1 if a['stop'] >= a['start'] else -1)
        words.append('%s %.12g %.12g %.12g' % (name, a['start'], a['stop'], step))
    outputs = ['v(%s)' % net(x) for x in case['probes']] + ['i(V%s)' % x for x in case['currents']]
    deck = '\n'.join(lines + models + ['.control', 'dc ' + ' '.join(words), 'wrdata %s %s' % (data, ' '.join(outputs)),
                                       'quit', '.endc', '.end']) + '\n'
    with tempfile.NamedTemporaryFile('w', suffix='.cir', delete=False) as f:
        f.write(deck)
    result = subprocess.run(['ngspice', '-b', f.name], capture_output=True, text=True, timeout=600)
    if not os.path.exists(data) or 'aborted' in result.stdout + result.stderr:
        sys.exit('ngspice failed:\n' + deck + result.stdout[-3000:] + result.stderr[-3000:])
    rows = [list(map(float, line.split())) for line in open(data) if line.strip()]
    os.unlink(data)
    return [row[0] for row in rows], [[row[2 * k + 1] for row in rows] for k in range(len(outputs))]

def axis_values(a):
    """An axis's values, counted as ngspice counts them"""
    direction = 1 if a['stop'] >= a['start'] else -1
    values, value = [], a['start']
    while direction * (value - a['stop']) <= 2.220446049250313e-13:
        values.append(value)
        value += abs(a['step']) * direction
    return values

def dc_main():
    out = []
    for case in DC_CASES:
        swept, columns = run_ngspice_dc_case(case)
        points = len(axis_values(case['axes'][0]))
        curves = len(axis_values(case['axes'][1])) if len(case['axes']) > 1 else 1
        if len(swept) != points * curves:
            sys.exit('%s: ngspice gave %d points for %d x %d' % (case['id'], len(swept), curves, points))
        probes = []
        for k, name in enumerate(case['probes']):
            part, terminal = next((p['name'], t) for p in case['parts'] for t, n in p['connections'].items() if n == name)
            probes.append(dict(net=name, part=part, terminal=terminal, values=[float('%.12g' % v) for v in columns[k]]))
        currents = []
        for k, name in enumerate(case['currents']):
            # a source's current runs into its + terminal in SPICE: what it delivers from it is the opposite
            currents.append(dict(source=name, values=[float('%.12g' % -v) for v in columns[len(case['probes']) + k]]))
        out.append(dict(id=case['id'], note=case['note'], axes=case['axes'], points=points, curves=curves, probes=probes,
                        currents=currents, parts=case['parts']))
        for key in ('tolerance', 'absolute'):
            if key in case: out[-1][key] = case[key]
        print('%-26s %d x %d points' % (case['id'], curves, points))
    json.dump(dict(generator='tools/spice-reference/crosscheck.py --dc', ngspice=subprocess.run(
        ['ngspice', '-v'], capture_output=True, text=True).stdout.split('\n')[1].strip(' *'), cases=out),
        open(DC_FIXTURE, 'w'), indent=1)

def rising_crossings(time, values):
    level = (max(values) + min(values)) / 2
    result = []
    for i in range(1, len(values)):
        if values[i - 1] < level <= values[i]:
            f = (level - values[i - 1]) / (values[i] - values[i - 1])
            result.append(time[i - 1] + f * (time[i] - time[i - 1]))
    return level, result

def main():
    out = []
    for case in CASES:
        parts = example_parts(case['example']) if 'example' in case else case['parts']
        samples = 400
        step = case['duration'] / 20_000
        time, waves = run_ngspice(parts, case['duration'], case['probes'], step, case.get('temperature', 27))
        times = [case['duration'] * (k + 1) / samples for k in range(samples)]
        probes = []
        for name in case['probes']:
            # a terminal on the net, for JSpice to read it from
            part, terminal = next((p['name'], t) for p in parts for t, n in p['connections'].items() if n == name)
            entry = dict(net=name, part=part, terminal=terminal,
                         values=[round(interpolate(time, waves[name], t), 9) for t in times])
            if name in case.get('periodic', []):
                level, crossings = rising_crossings(time, waves[name])
                entry.update(level=level, crossings=[round(t, 9) for t in crossings])
            probes.append(entry)
        entry = dict(id=case['id'], note=case['note'], duration=case['duration'], times=[round(t, 12) for t in times],
                     probes=probes)
        if 'temperature' in case:
            entry['temperature'] = case['temperature']
        if 'example' in case:
            entry['example'] = case['example']
        else:
            entry['parts'] = parts
        out.append(entry)
        summary = ', '.join('%s %.3g..%.3g V' % (p['net'], min(p['values']), max(p['values'])) for p in probes)
        print('%-16s %s' % (case['id'], summary))
    json.dump(dict(generator='tools/spice-reference/crosscheck.py', ngspice=subprocess.run(
        ['ngspice', '-v'], capture_output=True, text=True).stdout.split('\n')[1].strip(' *'), cases=out),
        open(FIXTURE, 'w'), indent=1)

if __name__ == '__main__':
    if '--ac' in sys.argv:
        ac_main()
    elif '--devices' in sys.argv:
        devices_main()
    elif '--netlists' in sys.argv:
        netlists_main()
    elif '--dc' in sys.argv:
        dc_main()
    else:
        main()
