/// Devouring (the Chorus Devourer): a ship that eats hulks and wrecks. It flies alongside, then drains the food at
/// `rate` hull per second: each point of hull eaten pays `yield` of its owner's resource and heals it `heal` hull.
/// A wreck counts as `wreckFlesh` (30%) of its ship's hull; what's left of its salvage reward shrinks as it's eaten.
/// Food that's eaten up is gone: a hulk leaves no wreck. A devourer with nothing else to do looks for food within `seek`.

/// Who can eat hulks and wrecks, and how well.
public struct DevourSpec: Sendable, Codable, Equatable {
    /// Edge-to-edge reach while feeding.
    public var range: Float
    /// Idle devourers look for food this far away (0 = only when ordered).
    public var seek: Float
    /// Hull eaten per second.
    public var rate: Float
    /// Resource paid per hull eaten.
    public var yield: Float
    /// Own hull restored per hull eaten.
    public var heal: Float
    public var resource: ResourceID

    public init(range: Float = 30, seek: Float = 600, rate: Float, yield: Float, heal: Float = 0, resource: ResourceID) {
        self.range = range
        self.seek = seek
        self.rate = rate
        self.yield = yield
        self.heal = heal
        self.resource = resource
    }
}

/// On a devourer: fly to the hulk or wreck and eat it.
public struct DevourOrder: Sendable, Codable, Equatable {
    public var target: EntityID
    /// In reach and eating (presentation).
    public var working = false
}

extension Simulation {
    /// Ticks between idle devourers' looks for food.
    static let devourSeekInterval: UInt64 = 10
    /// A wreck is this share of its ship's hull, as food.
    public static let wreckFlesh: Float = 0.3

    public func devourTarget(of unit: EntityID) -> EntityID? { devourOrders[unit]?.target }

    /// Can this unit eat that (a hulk, or a wreck)?
    public func canDevour(_ unit: EntityID, _ target: EntityID) -> Bool {
        guard unit != target, let u = units[unit], archetypes[Int(u.archetype)].devours != nil, !hulks.has(unit) else { return false }
        return devourFood(target) != nil
    }

    /// Where the food is and how big: hulks (anyone's) and wrecks; anomalies aren't food.
    func devourFood(_ target: EntityID) -> (position: SIMD2<Float>, radius: Float, hulk: Bool)? {
        if hulks.has(target), let u = units[target], u.hull > 0, let p = transforms[target]?.position {
            return (p, archetypes[Int(u.archetype)].radius, true)
        }
        if let s = salvage[target], s.kind == .wreck { return (s.position, s.radius, false) }
        return nil
    }

    /// Nothing to do: no orders, no job, not shooting at anything.
    private func idleForDevour(_ id: EntityID, _ u: Unit) -> Bool {
        !moveOrders.has(id) && !attackOrders.has(id) && !abilityOrders.has(id) && !stances.has(id) && !devourOrders.has(id)
            && !boardOrders.has(id) && !charges.has(id) && !transitOrders.has(id) && !scanOrders.has(id) && u.autoTarget == nil
            && !hulks.has(id) && transforms.has(id)
    }

    mutating func devourSystem() {
        let dt = Simulation.dt
        // Idle devourers go looking for food.
        if tick % Simulation.devourSeekInterval == 0 {
            for d in 0..<units.count {
                let id = units.entities[d]
                let u = units.values[d]
                guard let spec = archetypes[Int(u.archetype)].devours, spec.seek > 0, idleForDevour(id, u),
                      let p = transforms[id]?.position else { continue }
                var best: (EntityID, Float)?
                func consider(_ food: EntityID, _ q: SIMD2<Float>) {
                    let dist = SimMath.length(q - p)
                    guard dist <= spec.seek else { return }
                    if best.map({ (dist, food) < ($0.1, $0.0) }) ?? true { best = (food, dist) }
                }
                for h in 0..<hulks.count {
                    let food = hulks.entities[h]
                    if let q = devourFood(food)?.position, fogGrid(for: u.owner).map({ $0.isVisible(q) }) ?? true { consider(food, q) }
                }
                for s in 0..<salvage.count where salvage.values[s].kind == .wreck {
                    let q = salvage.values[s].position
                    if fogGrid(for: u.owner).map({ $0.isVisible(q) }) ?? true { consider(salvage.entities[s], q) }
                }
                if let best { devourOrders.set(id, DevourOrder(target: best.0)) }
            }
        }

        guard devourOrders.count > 0 else { return }
        var done: [EntityID] = []
        var eatenHulks: [EntityID] = []
        var eatenWrecks: [EntityID] = []
        for d in 0..<devourOrders.count {
            let id = devourOrders.entities[d]
            var order = devourOrders.values[d]
            order.working = false
            guard let u = units[id], let spec = archetypes[Int(u.archetype)].devours, let p = transforms[id]?.position,
                  !hulks.has(id), !eatenHulks.contains(order.target), !eatenWrecks.contains(order.target),
                  let food = devourFood(order.target) else {
                done.append(id)
                continue
            }
            let reach = food.radius + archetypes[Int(u.archetype)].radius + spec.range
            guard SimMath.length(food.position - p) <= reach + Simulation.arrivalSlack else {
                devourOrders.withValue(at: d) { $0 = order }
                continue
            }
            order.working = true
            var eaten: Float = 0 // hull-equivalent
            if food.hulk {
                var h = units[order.target]!
                eaten = min(spec.rate * dt, h.hull)
                h.hull -= eaten
                units[order.target] = h
                players[Int(u.owner)].stock[Int(spec.resource)] += eaten * spec.yield
                if h.hull <= 0.001 { eatenHulks.append(order.target) }
            } else {
                // A wreck is worth `wreckFlesh` of its ship's hull; what's left of its salvage shrinks as it's eaten.
                var s = salvage[order.target]!
                let flesh = max(1, archetypes.indices.contains(Int(s.source)) ? archetypes[Int(s.source)].hull * Simulation.wreckFlesh : 100)
                let left = flesh * max(0, 1 - s.eaten)
                eaten = min(spec.rate * dt, left)
                players[Int(u.owner)].stock[Int(spec.resource)] += eaten * spec.yield
                let keep = left > 0 ? 1 - eaten / left : 0
                for i in s.reward.indices { s.reward[i].amount *= keep }
                s.eaten = min(1, s.eaten + eaten / flesh)
                salvage[order.target] = s
                if s.eaten >= 0.999 { eatenWrecks.append(order.target) }
            }
            if spec.heal > 0 {
                let cap = maxHull(id, u), healed = eaten * spec.heal
                units.withValue(id) { $0.hull = min(cap, $0.hull + healed) }
            }
            if eatenHulks.contains(order.target) || eatenWrecks.contains(order.target) {
                events.append(.devoured(unit: id, owner: u.owner, at: food.position, hulk: food.hulk))
                done.append(id)
            } else {
                devourOrders.withValue(at: d) { $0 = order }
            }
        }
        for id in done { devourOrders.remove(id) }
        for id in eatenHulks {
            // Eaten, not destroyed: no wreck, no kill.
            quietRemovals.insert(id)
            scriptDestroy(id)
        }
        for id in eatenWrecks { salvage.remove(id); entities.destroy(id) }
    }
}
