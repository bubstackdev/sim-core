/// Charges (Kesh Ramclaw and Reaver): the caster sprints at an enemy and rams it. Collision damage scales with the
/// caster's mass, which the sim takes as (radius / 10)²: a radius-10 destroyer has mass 1, a radius-15 cruiser 2.25.
/// The rammed ship's engines are knocked out (it can't move or turn) for a few seconds; the rammer takes a share of
/// the blow, more when it hits something heavier than itself. A boarding charge (`boards` > 0) also puts that share of
/// the rammer's crew aboard at once, shields or no shields; against crewless targets (the Chorus, drones) it's an
/// ordinary ram with no boarding.

/// On a unit in the middle of a charge.
public struct Charge: Sendable, Codable, Equatable {
    public var target: EntityID
    /// Seconds of sprint left before it gives up.
    public var remaining: Float
    public var speed: Float
    public var impact: Float
    public var selfDamage: Float
    public var stun: Float
    public var boards: Float
}

extension Simulation {
    /// Extra edge-to-edge gap that still counts as contact (separation keeps hulls from quite touching).
    static let ramContact: Float = 8

    /// Collision mass proxy: (radius / 10)².
    public func ramMass(_ a: UnitArchetype) -> Float { (a.radius / 10) * (a.radius / 10) }

    public func chargeTarget(of unit: EntityID) -> EntityID? { charges[unit]?.target }

    /// Sprint timers, contact and impacts. Runs right after movement, before separation pushes hulls apart.
    mutating func chargeSystem() {
        guard charges.count > 0 else { return }
        let dt = Simulation.dt
        var ended: [EntityID] = []
        var impacts: [(EntityID, Charge)] = []
        for d in 0..<charges.count {
            let id = charges.entities[d]
            let c = charges.values[d]
            guard let u = units[id], let p = transforms[id]?.position, !hulks.has(id),
                  let tu = units[c.target], let tp = transforms[c.target]?.position, !hulks.has(c.target),
                  hostile(u.owner, tu.owner), !tu.status.isCloaked, canSee(u.owner, c.target) else {
                ended.append(id)
                continue
            }
            let gap = SimMath.length(tp - p) - archetypes[Int(u.archetype)].radius - archetypes[Int(tu.archetype)].radius
            if gap <= Simulation.ramContact {
                impacts.append((id, c))
                ended.append(id)
            } else if c.remaining - dt <= 0 {
                ended.append(id)
            } else {
                charges.withValue(at: d) { $0.remaining -= dt }
            }
        }
        for id in ended { charges.remove(id) }
        for (id, c) in impacts { ram(id, c) }
    }

    private mutating func ram(_ id: EntityID, _ c: Charge) {
        guard let u = units[id], let tu = units[c.target], let p = transforms[id]?.position else { return }
        let ca = archetypes[Int(u.archetype)], ta = archetypes[Int(tu.archetype)]
        let mass = ramMass(ca)
        let damage = c.impact * mass * statMultiplier(u, .damage)
        // Boarders go across at the moment of impact, before the blow thins either crew.
        let boarded = c.boards > 0 && ramBoard(id, c.target, share: c.boards)
        dealDamage(to: c.target, amount: damage, shieldMultiplier: 1, hullMultiplier: 1, subsystemMultiplier: 1,
                   aimed: nil, from: p, weapon: nil)
        if c.selfDamage > 0 {
            let heavier = min(2, max(0.5, ramMass(ta) / max(mass, 0.01)))
            dealDamage(to: id, amount: damage * c.selfDamage * heavier, shieldMultiplier: 1, hullMultiplier: 1,
                       subsystemMultiplier: 1, aimed: nil, from: transforms[c.target]?.position ?? p, weapon: nil)
        }
        if c.stun > 0 && !ta.isStructure && (units[c.target]?.hull ?? 0) > 0 {
            apply(.disableSubsystem(.engines, duration: c.stun), caster: id, target: .unit(c.target))
            motions.withValue(c.target) { $0.speed = 0 }
        }
        // The rammer comes to a stop against the hull.
        motions.withValue(id) { $0.speed = 0 }
        events.append(.rammed(unit: id, target: c.target, damage: damage, boarded: boarded))
    }

    /// A boarding charge's party: `share` of the crew (keeping a skeleton crew) goes straight across.
    private mutating func ramBoard(_ id: EntityID, _ target: EntityID, share: Float) -> Bool {
        guard let u = units[id], let t = units[target], u.hull > 0, t.hull > 0, maxCrew(t) > 0, !hulks.has(target),
              !constructions.has(target), hostile(u.owner, t.owner), t.securedUntil <= tick, u.crew >= 2 else { return false }
        if let b = boardings[target], b.owner != u.owner { return false } // someone else is already aboard
        let party = min((u.crew * share).rounded(.down), u.crew - 1)
        guard party >= 1 else { return false }
        let strength = archetypes[Int(u.archetype)].boarding?.strength ?? 1
        units.withValue(id) { $0.crew -= party }
        if var b = boardings[target] {
            b.strength = (b.strength * b.crew + strength * party) / (b.crew + party)
            b.crew += party
            boardings.set(target, b)
        } else {
            boardings.set(target, Boarding(owner: u.owner, crew: party, strength: strength))
            events.append(.boardingStarted(unit: target, by: u.owner))
        }
        return true
    }
}
