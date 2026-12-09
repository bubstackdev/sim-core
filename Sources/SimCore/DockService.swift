extension Simulation {
    public static let damagedDriveBankThreshold: Float = 0.55
    private static let serviceInterval: UInt64 = 4
    private static let serviceHullRate: Float = 0.035
    private static let serviceSubsystemRate: Float = 0.12

    /// A destination outside collision clearance, with room for repair equipment alongside the hull.
    public static func serviceDistance(yardRadius: Float, shipRadius: Float) -> Float {
        (yardRadius + shipRadius) * personalSpace + dockGap
    }

    /// Old saves contain their own archetypes. Restore the repair role from the current content.
    public mutating func restoreRepairDocks(from definitions: [UnitArchetype]) {
        for i in archetypes.indices where definitions.indices.contains(i) && archetypes[i].repairDock == nil {
            archetypes[i].repairDock = definitions[i].repairDock
        }
    }

    mutating func dockServiceSystem() {
        guard tick % Self.serviceInterval == 0 else { return }
        let seconds = Float(Self.serviceInterval) * Self.dt
        let quietTicks = UInt64(Self.repairDelay * Float(Self.ticksPerSecond))
        var docks: [(id: EntityID, owner: PlayerID, radius: Float, position: SIMD2<Float>)] = []
        for (id, yard) in zip(units.entities, units.values) {
            let spec = archetypes[Int(yard.archetype)]
            guard spec.repairDock == true, yard.hull > 0, !constructions.has(id), !hulks.has(id),
                  !sacrifices.has(id), let transform = transforms[id] else { continue }
            docks.append((id, yard.owner, spec.radius, transform.position))
        }
        guard !docks.isEmpty else { return }
        for (id, ship) in zip(units.entities, units.values) {
            let spec = archetypes[Int(ship.archetype)]
            guard !spec.isStructure, ship.hull > 0, !hulks.has(id), !crafts.has(id), !boardings.has(id),
                  ship.status.cloakRemaining <= 0, ship.status.tractoredBy == nil,
                  tick >= ship.lastDamagedTick + quietTicks, !moveOrders.has(id), !attackOrders.has(id),
                  let motion = motions[id], motion.speed <= 0.5, let transform = transforms[id] else { continue }
            let cap = maxHull(id, ship)
            guard ship.hull < cap || ship.subsystems.min() < 1 else { continue }
            var dock: (id: EntityID, gap: Float)?
            for yard in docks where yard.owner == ship.owner {
                let distance = SimMath.length(transform.position - yard.position)
                let gap = distance - Self.serviceDistance(yardRadius: yard.radius, shipRadius: spec.radius)
                guard abs(gap) <= 15 else { continue }
                if dock == nil || abs(gap) < dock!.gap || (abs(gap) == dock!.gap && yard.id < dock!.id) {
                    dock = (yard.id, abs(gap))
                }
            }
            guard let dock else { continue }
            var repaired = ship
            repaired.hull = min(cap, repaired.hull + cap * Self.serviceHullRate * seconds)
            repaired.subsystems = pointwiseMin(repaired.subsystems + Self.serviceSubsystemRate * seconds, SIMD4(repeating: 1))
            units[id] = repaired
            events.append(.dockServiced(ship: id, yard: dock.id, hullRestored: (repaired.hull - ship.hull) / cap))
            if driveBankRestored(before: ship, after: repaired) {
                events.append(.enginesRestored(unit: id))
            }
        }
    }

    func driveBankRestored(before: Unit, after: Unit) -> Bool {
        let engine = Subsystem.engines.rawValue
        return !isOffline(after, .engines) && after.subsystems[engine] >= Self.damagedDriveBankThreshold
            && (before.subsystems[engine] < Self.damagedDriveBankThreshold || isOffline(before, .engines))
    }
}
