/// Standing orders that keep running after their first move: fight on the way somewhere, patrol, guard.
/// The stance drives ordinary move and attack orders underneath, so movement and combat stay unchanged.
public enum Stance: Sendable, Codable, Equatable {
    /// Head for `destination`; engage enemies met on the way, then carry on. Ends on arrival.
    case attackMove(destination: SIMD2<Float>)
    /// Shuttle between `a` and `b`, engaging enemies met on the way. `toB` is the leg being flown.
    case patrol(a: SIMD2<Float>, b: SIMD2<Float>, toB: Bool)
    /// Stay near `target` and fight enemies that come close to it; don't chase beyond a leash.
    case guarding(target: EntityID)
}

extension Simulation {
    /// Guards keep within this distance of what they guard...
    static let guardFollow: Float = 90
    /// ...engage enemies that come within this of it...
    static let guardRadius: Float = 300
    /// ...and give up a chase that strays this far from it.
    static let guardLeash: Float = 450

    public func stance(of unit: EntityID) -> Stance? { stances[unit] }

    /// How far an armed unit on a stance looks for a fight: its longest weapon range plus a margin.
    func engageRadius(_ u: Unit) -> Float {
        let a = archetypes[Int(u.archetype)]
        return (a.weapons.map { weapons[Int($0)].range * techRange(u.owner, u.archetype, $0) }.max() ?? 0) * 1.4
    }

    /// The nearest enemy the owner can see within `radius` of `center`, ties by id.
    func nearestVisibleEnemy(of owner: PlayerID, around center: SIMD2<Float>, within radius: Float) -> EntityID? {
        var best: (EntityID, Float)?
        grid.query(center: center, radius: radius) { e, distance in
            guard hostile(e.owner, owner), let v = units[e.id], v.hull > 0, !v.status.isCloaked, canSee(owner, e.id) else { return }
            if best == nil || distance < best!.1 || (distance == best!.1 && e.id < best!.0) { best = (e.id, distance) }
        }
        return best?.0
    }

    /// Runs before movement: turns each stance into this tick's move or attack order.
    mutating func stanceSystem() {
        guard stances.count > 0 else { return }
        var ended: [EntityID] = []
        for d in 0..<stances.count {
            let id = stances.entities[d]
            guard let u = units[id], let t = transforms[id] else { ended.append(id); continue }
            let armed = armaments.has(id)
            let holding = engagement(of: id) == .hold
            /// Beyond this ship's longest reach (Hold ships only fire at what they can reach).
            func outOfReach(_ target: EntityID) -> Bool {
                guard let p = transforms[target]?.position, let v = units[target] else { return true }
                return SimMath.length(p - t.position) > longestRange(u) * 1.05 + archetypes[Int(v.archetype)].radius
            }
            var stance = stances.values[d]
            switch stance {
            case let .attackMove(destination), let .patrol(_, destination, true), let .patrol(destination, _, false):
                // Already fighting: let it finish (the attack order clears itself when the target dies or hides).
                // On Hold, a target that has moved out of reach is let go and the ship carries on.
                if let order = attackOrders[id] {
                    if holding, order.auto, outOfReach(order.target) { attackOrders.remove(id) } else { break }
                }
                if armed, let enemy = nearestVisibleEnemy(of: u.owner, around: t.position, within: holding ? longestRange(u) : engageRadius(u)) {
                    moveOrders.remove(id)
                    attackOrders.set(id, AttackOrder(target: enemy, auto: true))
                    break
                }
                if SimMath.length(destination - t.position) <= max(4, archetypes[Int(u.archetype)].radius) {
                    moveOrders.remove(id)
                    if case let .patrol(a, b, toB) = stance { stance = .patrol(a: a, b: b, toB: !toB) } else { ended.append(id) }
                } else if moveOrders[id]?.target != destination {
                    moveOrders.set(id, routedMove(id, to: destination))
                }

            case let .guarding(target):
                guard let guarded = transforms[target], let gu = units[target], allied(gu.owner, u.owner), target != id else {
                    ended.append(id)
                    moveOrders.remove(id)
                    break
                }
                if let order = attackOrders[id] {
                    // Leashed: drop a chase that strays too far from what we guard (on Hold: out of reach).
                    let victim = transforms[order.target]?.position ?? guarded.position
                    if SimMath.length(victim - guarded.position) > Simulation.guardLeash || (holding && order.auto && outOfReach(order.target)) {
                        attackOrders.remove(id)
                    } else { break }
                }
                if armed, let enemy = nearestVisibleEnemy(of: u.owner, around: holding ? t.position : guarded.position,
                                                          within: holding ? longestRange(u) : Simulation.guardRadius) {
                    moveOrders.remove(id)
                    attackOrders.set(id, AttackOrder(target: enemy, auto: true))
                    break
                }
                let reach = Simulation.guardFollow + archetypes[Int(gu.archetype)].radius
                let offset = t.position - guarded.position
                let distance = SimMath.length(offset)
                if distance > reach {
                    // Close in to a spot on our side of it, inside the follow distance.
                    let spot = guarded.position + offset / distance * (reach * 0.6)
                    if moveOrders[id].map({ SimMath.length($0.target - spot) > 20 }) ?? true {
                        moveOrders.set(id, MoveOrder(target: spot))
                    }
                }
            }
            stances.withValue(at: d) { $0 = stance }
        }
        for id in ended { stances.remove(id) }
    }
}
