import AppKit
import BuildCore
import QuartzCore

/// What the strands show. The stage tells it where cards are, on every step.
@MainActor
public final class StrandField {
    private(set) var space = StrandSpace()
    private(set) var states: [String: RowState] = [:]
    private(set) var queue = PulseQueue()
    private(set) var held: Set<String> = []
    private(set) var lit: [String: Double] = [:]
    private(set) var born: [String: Double] = [:]
    /// Where the cards are drawn now. Strands end there and nowhere else.
    private(set) var ends: [String: CGRect] = [:]
    /// Agents that are gone, whose strands draw back.
    private(set) var leaving: [String: (card: CGRect, at: Double, tone: SIMD4<Double>)] = [:]
    /// The color of each strand now, on its way to that of its state.
    private(set) var tones: [String: SIMD4<Double>] = [:]
    /// The lights that circle: where each head is as a share of its way, and
    /// how strong it is.
    private(set) var orbits: [String: Orbit] = [:]
    /// Whether only lights circle, which needs fewer pictures a second.
    private(set) var isCalm = true
    var dark = true
    var masterWorks = false { didSet { if masterWorks != oldValue { wake() } } }

    struct Orbit: Equatable { var head: Double; var strength: Double; var card: CGRect; var radius: CGFloat }

    static let orchestrator = "@orchestrator"

    var wake: () -> Void = {}
    /// Called with each pulse that starts, for the menu bar and VoiceOver.
    var onPulse: (Pulse) -> Void = { _ in }
    /// Moves the stage by a step before anything is drawn. True while it moves.
    var moveStage: (Double) -> Bool = { _ in false }

    private var last = 0.0
    private var wasFollowed = false

    static var now: Double { CACurrentMediaTime() }

    func place(_ space: StrandSpace, cards: [String: CGRect]) {
        self.space = space
        ends = cards
    }

    func follow(_ rows: [AgentRow]) {
        let next = Dictionary(rows.map { ($0.id, $0.state) }) { first, _ in first }
        let now = Self.now
        for id in states.keys where next[id] == nil {
            if let card = ends[id] { leaving[id] = (card, now, tones[id] ?? .zero) }
            tones[id] = nil
        }
        // One that came while the app looked grows its strand.
        if wasFollowed {
            for id in next.keys where states[id] == nil { born[id] = now }
        }
        wasFollowed = true
        states = next
        queue.keep(Set(states.keys))
        wake()
    }

    /// The color of a state at rest, with its strength.
    func rest(_ state: RowState) -> SIMD4<Double> {
        let waits = state == .needsYou
        let color = waits ? Theme.signal(.question, dark: dark) : Theme.strand(dark: dark)
        let alpha = waits ? Theme.Strand.waiting : state == .done ? Theme.Strand.done : Theme.Strand.rest
        return SIMD4<Double>(
            Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent), alpha)
    }

    func hold(_ ids: Set<String>) {
        guard ids != held else { return }
        held = ids
        wake()
    }

    func send(_ pulse: Pulse) {
        let now = Self.now
        if pulse.kind == .spawn, case let .agent(id) = pulse.to, states[id] != nil, born[id] == nil { born[id] = now }
        queue.add(pulse, at: now)
        onPulse(pulse)
        wake()
    }

    /// What the person said runs up both edges of the orchestrator.
    func sayFromPerson(length: Double) {
        for end in [Pulse.End.personLeft, .personRight] {
            spoken += 1
            queue.add(Pulse(id: spoken, from: end, to: .master, kind: .prompt, length: length), at: Self.now)
        }
        wake()
    }

    private var spoken: UInt64 = 1 << 62

    /// Moves on to `now`. False when nothing moves any more.
    func advance(_ now: Double) -> Bool {
        let passed = min(max(now - last, 0), 1.0 / 20)
        let step = passed == 0 ? 1.0 / 120 : passed
        last = now
        let stageMoves = moveStage(step)
        let colorsMove = blend(step)
        let circles = circle(step)
        leaving = leaving.filter { now - $0.value.at < Theme.Motion.leave }
        queue.drop(at: now)
        for moving in queue.alive where now - moving.start >= moving.pulse.duration * 0.8 {
            for case let .agent(id) in [moving.pulse.from, moving.pulse.to] where !moving.pulse.isFaint {
                lit[id] = now
            }
        }
        lit = lit.filter { now - $0.value < Theme.Motion.linger + Theme.Motion.settle }
        born = born.filter { now - $0.value < Theme.Motion.travel }
        isCalm = !stageMoves && !colorsMove && leaving.isEmpty && queue.isEmpty && lit.isEmpty && born.isEmpty
        return !isCalm || circles
    }

    /// Moves the colors by one step. True while any is on its way.
    private func blend(_ step: Double) -> Bool {
        var moves = false
        for (id, state) in states {
            let want = rest(state)
            let have = tones[id] ?? want
            let next = have + (want - have) * (1 - exp(-Theme.Motion.cross * step))
            let far = (want - next).max() > 0.004 || (next - want).max() > 0.004
            tones[id] = far ? next : want
            moves = moves || far
        }
        return moves
    }

    /// Moves every light by one step. A change of size moves none of them.
    private func circle(_ step: Double) -> Bool {
        var wanted: [String: (card: CGRect, radius: CGFloat, speed: Double)] = [:]
        if Preferences.glow {
            for (id, state) in states where state == .working {
                if let card = ends[id] { wanted[id] = (card, Theme.Radius.card, Theme.Orbit.card) }
            }
            if masterWorks, space.orchestrator != .zero {
                wanted[Self.orchestrator] = (space.orchestrator, Theme.Radius.panel, Theme.Orbit.master)
            }
        }
        for (id, want) in wanted where orbits[id] == nil {
            orbits[id] = Orbit(head: .random(in: 0..<1), strength: 0, card: want.card, radius: want.radius)
        }
        for id in orbits.keys {
            var orbit = orbits[id]!
            if let card = wanted[id]?.card ?? (id == Self.orchestrator ? space.orchestrator : ends[id]) {
                orbit.card = card
            }
            let way = OrbitRing.length(orbit.card, orbit.radius)
            let speed = wanted[id]?.speed ?? Theme.Orbit.card
            orbit.head = (orbit.head + speed * step / max(way, 1)).truncatingRemainder(dividingBy: 1)
            let change = step / Theme.Orbit.ease
            orbit.strength = min(1, max(0, orbit.strength + (wanted[id] == nil ? -change : change)))
            orbits[id] = wanted[id] == nil && orbit.strength <= 0 ? nil : orbit
        }
        return !orbits.isEmpty
    }

    /// 1 just after light passed, then 0.
    func glow(_ id: String, _ now: Double) -> Double {
        guard let at = lit[id] else { return 0 }
        return 1 - min(1, max(0, (now - at - Theme.Motion.linger) / Theme.Motion.settle))
    }

    func line(_ pulse: Pulse) -> [CGPoint]? {
        switch (pulse.from, pulse.to) {
        case (.personLeft, _): OrbitRing.rise(space.orchestrator, Theme.Radius.panel, left: true)
        case (.personRight, _): OrbitRing.rise(space.orchestrator, Theme.Radius.panel, left: false)
        case (.master, .master), (_, .personLeft), (_, .personRight): nil
        case let (.master, .agent(id)): ends[id].map { space.path(to: $0) }
        case let (.agent(id), .master): ends[id].map { space.path(to: $0).reversed() }
        case let (.agent(a), .agent(b)):
            if let from = ends[a], let to = ends[b] { space.path(from: from, to: to) } else { nil }
        }
    }
}
