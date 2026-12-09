extension Simulation {
    func firingDistance(_ unit: Unit, stance: Engagement, targetRadius: Float) -> Float {
        if stance == .standoff { return longestRange(unit) * 0.85 + targetRadius }
        return engagementRange(archetypes[Int(unit.archetype)]) * Self.standoffFraction + targetRadius
    }

    /// Keep a ship on its side of a moving target. Approach slots guide ships into range;
    /// once there, the engagement stance handles braking and brings the guns to bear.
    func approachDirection(_ order: AttackOrder, toward target: SIMD2<Float>, distance: Float, hold: Float) -> SIMD2<Float> {
        guard let outward = order.approach, (outward * -target).sum() > distance * 0.3 else { return target }
        return target + outward * hold
    }

    private struct ApproachCandidate {
        let id: EntityID
        let owner: PlayerID
        let outward: SIMD2<Float>
        let distance: Float
        let reach: Float
        let radius: Float
        var position: SIMD2<Float> { outward * distance } // relative to the target
    }

    private struct FiringPosition {
        let owner: PlayerID
        let point: SIMD2<Float>
        let radius: Float
    }

    /// Nearby allies aiming at the same target claim firing positions in order of arrival.
    /// Ships already in range claim their actual positions. The others keep their lane as
    /// the target moves, so a shared target or an ally falling back doesn't reshuffle the fleet.
    mutating func updateEngagementApproaches() {
        guard attackOrders.count > 1 else { return }
        var byTarget: [EntityID: [ApproachCandidate]] = [:]
        for (index, id) in attackOrders.entities.enumerated() {
            let order = attackOrders.values[index]
            guard let ship = units[id], let position = transforms[id]?.position,
                  let victim = units[order.target], let goal = transforms[order.target]?.position,
                  !crafts.has(id), !moveOrders.has(id), !charges.has(id), !abilityOrders.has(id),
                  ship.status.tractoredBy == nil else { continue }
            let archetype = archetypes[Int(ship.archetype)]
            let stance = engagement(of: id)
            let radius = archetype.radius
            let targetRadius = archetypes[Int(victim.archetype)].radius
            let reach = firingDistance(ship, stance: stance, targetRadius: targetRadius)
            let offset = position - goal
            let distance = SimMath.length(offset)
            if let reserved = order.approach, (reserved * offset).sum() <= distance * 0.3 {
                attackOrders.withValue(id) { $0.approach = nil }
            }
            guard !archetype.isStructure, !(stance == .hold && order.auto), reach > targetRadius,
                  distance > 0.001, distance <= reach + max(100, radius * 4) else { continue }
            byTarget[order.target, default: []].append(ApproachCandidate(
                id: id, owner: ship.owner, outward: offset / distance, distance: distance, reach: reach, radius: radius))
        }
        // Target groups are independent. Sort the ships within each group so equal arrivals
        // always choose in the same order, including after save/load.
        for candidates in byTarget.values where candidates.count > 1 {
            var occupied: [FiringPosition] = []
            occupied.reserveCapacity(candidates.count)
            var arriving: [ApproachCandidate] = []
            for ship in candidates {
                if ship.distance <= ship.reach {
                    occupied.append(FiringPosition(owner: ship.owner, point: ship.position, radius: ship.radius))
                } else if let approach = attackOrders[ship.id]?.approach {
                    occupied.append(FiringPosition(owner: ship.owner, point: approach * ship.reach, radius: ship.radius))
                } else {
                    arriving.append(ship)
                }
            }
            arriving.sort {
                ($0.distance - $0.reach, $0.id) < ($1.distance - $1.reach, $1.id)
            }
            for ship in arriving {
                let direction = openFiringLane(for: ship, occupied: occupied)
                occupied.append(FiringPosition(owner: ship.owner, point: direction * ship.reach, radius: ship.radius))
                // A ship with a clear direct approach can pick a wider lane later if an ally gets there first.
                if direction != ship.outward {
                    attackOrders.withValue(ship.id) { $0.approach = direction }
                }
            }
        }
    }

    private func openFiringLane(for ship: ApproachCandidate, occupied: [FiringPosition]) -> SIMD2<Float> {
        func isOpen(_ direction: SIMD2<Float>) -> Bool {
            let point = direction * ship.reach
            return !occupied.contains { other in
                let gap = point - other.point
                let clearance = (ship.radius + other.radius) * Self.personalSpace
                return (gap * gap).sum() < clearance * clearance && allied(ship.owner, other.owner)
            }
        }
        if isOpen(ship.outward) { return ship.outward }
        let across = SIMD2<Float>(-ship.outward.y, ship.outward.x)
        let step = SimMath.clamp(2 * ship.radius / ship.reach, 0.16, 0.36)
        for i in 1...6 {
            let turn = Float(i) * step
            if turn > 1.15 { break }
            let along = ship.outward * SimMath.cos(turn)
            let side = across * SimMath.sin(turn)
            if isOpen(along - side) { return along - side }
            if isOpen(along + side) { return along + side }
        }
        return ship.outward
    }
}
