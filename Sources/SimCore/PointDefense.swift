/// Roster wave 3 weapons: artillery dead zones and point defence.
///
/// - **Minimum range** (`WeaponArchetype.minRange`): a weapon can't fire at anything whose edge is closer than this.
///   Target picking skips such targets; ships whose every weapon has a dead zone back away from a target inside it.
///   Artillery reaches about twice a cruiser's guns but fires, like everything, only at what its side has identified
///   (any friendly sensor's contact will do, not just its own sensors).
/// - **Point defence** (`WeaponArchetype.pointDefense`): each shot, in order of preference, destroys the nearest
///   hostile interceptable projectile in range (ties by projectile id), exposes the nearest hostile decoy its side
///   holds as a blip, or hits small craft (fighters, drones). With none of those it fires at ships for
///   `pointDefenseShipFactor` of its damage.
extension Simulation {
    /// Point-defence damage against anything that isn't small craft.
    public static let pointDefenseShipFactor: Float = 0.4

    enum PointDefenseTarget {
        case projectile(Int)
        case decoy(Int)
        case unit(EntityID, small: Bool)
    }

    /// The dead zone of a unit type: the smallest weapon minimum range (0 if any weapon can fire point blank).
    func deadZone(_ a: UnitArchetype) -> Float {
        a.weapons.map { weapons[Int($0)].minRange }.min() ?? 0
    }

    /// What a point-defence mount shoots at this tick, if anything.
    func pointDefenseTarget(from t: Transform, owner: PlayerID, weapon w: WeaponArchetype, range: Float, facing: Float,
                            primary: EntityID?) -> PointDefenseTarget? {
        // Projectiles: the nearest hostile interceptable one in range and arc; ties by id.
        var best: (index: Int, distance: Float, id: UInt32)?
        for (i, p) in projectiles.enumerated() where hostile(p.owner, owner) && weapons[Int(p.weapon)].interceptable {
            let d = SimMath.length(p.position - t.position)
            guard d <= range, inArc(t, p.position, w.arc, facing: facing) else { continue }
            if best == nil || d < best!.distance || (d == best!.distance && p.id < best!.id) { best = (i, d, p.id) }
        }
        if let best { return .projectile(best.index) }

        // Decoys this side holds as blips: one shot shows them for what they are.
        if Int(owner) < decoyContacts.count {
            var decoy: (index: Int, distance: Float, id: UInt32)?
            for (i, d) in decoys.enumerated() where hostile(d.owner, owner) {
                let dist = SimMath.length(d.position - t.position)
                guard dist <= range, inArc(t, d.position, w.arc, facing: facing),
                      decoyContacts.indices.contains(where: { sharesVision(PlayerID($0), owner) && decoyContacts[$0].contains(d.id) })
                else { continue }
                if decoy == nil || dist < decoy!.distance || (dist == decoy!.distance && d.id < decoy!.id) { decoy = (i, dist, d.id) }
            }
            if let decoy { return .decoy(decoy.index) }
        }

        // Small craft.
        if let craft = grid.nearest(to: t.position, within: range, where: { e in
            isValidTarget(e.id, for: owner) && archetypes[Int(units[e.id]!.archetype)].smallCraft
                && inArc(t, e.position, w.arc, facing: facing)
        }) {
            return .unit(craft.id, small: true)
        }

        // Ships and stations, at reduced effect: the primary if it's in reach, else the nearest.
        if let p = primary, isValidTarget(p, for: owner), let pt = transforms[p],
           edgeDistance(from: t.position, to: p) <= range, inArc(t, pt.position, w.arc, facing: facing) {
            return .unit(p, small: false)
        }
        if let e = grid.nearest(to: t.position, within: range, where: { e in
            isValidTarget(e.id, for: owner) && inArc(t, e.position, w.arc, facing: facing)
        }) {
            return .unit(e.id, small: false)
        }
        return nil
    }

    /// Shoots projectile `index` down.
    mutating func intercept(_ index: Int, by shooter: EntityID) {
        let p = projectiles.remove(at: index)
        events.append(.projectileIntercepted(id: p.id, by: shooter, at: p.position))
    }

    /// A point-defence shot through a decoy shows it up: it vanishes as if identified.
    mutating func shootDecoy(_ index: Int, by shooter: EntityID) {
        let decoy = decoys.remove(at: index)
        for p in decoyContacts.indices { decoyContacts[p].removeAll { $0 == decoy.id } }
        events.append(.decoyExposed(owner: decoy.owner, at: decoy.position))
    }
}
