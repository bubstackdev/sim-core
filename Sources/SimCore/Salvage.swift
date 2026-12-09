/// Something a ship can scan once for a reward: an anomaly placed by the map, or a wreck left by a
/// destroyed ship. Not a unit: it can't be selected by enemies, targeted or damaged.
public struct Salvage: Sendable, Codable, Equatable {
    public enum Kind: UInt8, Sendable, Codable, Equatable { case anomaly, wreck }
    public var kind: Kind
    public var position: SIMD2<Float>
    public var radius: Float
    public var reward: [ResourceAmount]
    /// Seconds of scanning needed at scan speed 1.
    public var scanTime: Float
    /// Wrecks fade after this many seconds; anomalies stay until scanned (infinity).
    public var remaining: Float
    /// Archetype of the ship a wreck came from (-1 for anomalies).
    public var source: ArchetypeID
    /// The final flight pose. Older saves can supply a resting pose on the render side.
    public var wreckPose: WreckPose? = nil
    /// Share of a wreck a devourer has eaten (0...1).
    public var eaten: Float = 0
}

public struct WreckPose: Sendable, Codable, Equatable {
    public let unit: EntityID
    public let owner: PlayerID
    public let heading: Float
    public let altitude: Float
    public let bank: Float
    public let createdTick: UInt64
    public var forwardSpeed: Float? = nil
}

public struct ShipDeath: Sendable, Codable, Equatable {
    public let pose: WreckPose
    public let velocity: SIMD2<Float>
    public let salvage: EntityID?
}

/// On a scanner: fly to the salvage and scan it.
public struct ScanOrder: Sendable, Codable, Equatable {
    public var target: EntityID
    public var progress: Float = 0  // 0...1
    /// True while in range and scanning (for presentation).
    public var working = false
}

/// How destroyed ships turn into wrecks.
public struct WreckRule: Sendable, Codable, Equatable {
    /// The wreck's reward: `share` × the dead ship's cost in `basis`, paid in `reward`.
    public var basis: ResourceID
    public var reward: ResourceID
    public var share: Float
    /// Seconds before an unsalvaged wreck fades.
    public var lifetime: Float
    /// Seconds to salvage at scan speed 1.
    public var scanTime: Float

    public init(basis: ResourceID, reward: ResourceID, share: Float, lifetime: Float = 90, scanTime: Float = 8) {
        self.basis = basis
        self.reward = reward
        self.share = share
        self.lifetime = lifetime
        self.scanTime = scanTime
    }
}

public struct SalvageView: Sendable {
    public var id: EntityID
    public var kind: Salvage.Kind
    public var position: SIMD2<Float>
    public var radius: Float
    public var reward: [ResourceAmount]
    public var remaining: Float
    public var source: ArchetypeID
    public var wreckPose: WreckPose?
}

extension Simulation {
    /// Gap a scanner keeps from the salvage it scans.
    static let scanReach: Float = 40

    @discardableResult
    public mutating func spawnAnomaly(position: SIMD2<Float>, reward: [ResourceAmount], scanTime: Float = 20,
                                      radius: Float = 18) -> EntityID {
        let id = entities.create()
        salvage.set(id, Salvage(kind: .anomaly, position: position, radius: radius, reward: reward,
                                scanTime: scanTime, remaining: .infinity, source: -1))
        return id
    }

    public func salvageViews() -> [SalvageView] {
        (0..<salvage.count).map { d in
            let s = salvage.values[d]
            return SalvageView(id: salvage.entities[d], kind: s.kind, position: s.position, radius: s.radius,
                               reward: s.reward, remaining: s.remaining, source: s.source, wreckPose: s.wreckPose)
        }
    }

    public func scanTarget(of unit: EntityID) -> EntityID? { scanOrders[unit]?.target }

    /// Can this unit scan that salvage at all?
    public func canScan(_ unit: EntityID, _ target: EntityID) -> Bool {
        guard let u = units[unit], let s = salvage[target] else { return false }
        let a = archetypes[Int(u.archetype)]
        return a.scanSpeed > 0 && (s.kind == .wreck || a.scansAnomalies)
    }

    /// A ship died: leave a wreck worth a share of its cost.
    mutating func spawnWreck(of u: Unit, transform: Transform, pose: WreckPose) -> EntityID? {
        guard let rule = wreckRule else { return nil }
        let a = archetypes[Int(u.archetype)]
        let worth = a.cost.reduce(Float(0)) { $0 + ($1.resource == rule.basis ? $1.amount : 0) } * rule.share
        guard worth > 0 else { return nil }
        let wreck = entities.create()
        salvage.set(wreck, Salvage(kind: .wreck, position: transform.position, radius: a.radius,
                                reward: [ResourceAmount(rule.reward, worth.rounded())], scanTime: rule.scanTime,
                                remaining: rule.lifetime * mod(u.owner, .wreckLifetime, u.archetype),
                                source: u.archetype, wreckPose: pose))
        return wreck
    }

    /// Scanning progress, rewards and wreck decay.
    mutating func salvageSystem() {
        let dt = Simulation.dt
        var done: [EntityID] = []
        var claimed: [EntityID] = []
        for d in 0..<scanOrders.count {
            let id = scanOrders.entities[d]
            var order = scanOrders.values[d]
            order.working = false
            guard let u = units[id], let t = transforms[id], let s = salvage[order.target], !claimed.contains(order.target) else {
                done.append(id)
                continue
            }
            let reach = s.radius + archetypes[Int(u.archetype)].radius + Simulation.scanReach
            if SimMath.length(s.position - t.position) <= reach + Simulation.arrivalSlack {
                order.working = true
                let speed = archetypes[Int(u.archetype)].scanSpeed * mod(u.owner, .scanSpeed, u.archetype)
                order.progress += dt * speed / max(s.scanTime, dt)
                if order.progress >= 1 {
                    let yield = mod(u.owner, .salvageYield, u.archetype)
                    for r in s.reward where Int(r.resource) < resourceKinds.count {
                        players[Int(u.owner)].stock[Int(r.resource)] += (r.amount * yield).rounded()
                    }
                    events.append(.scanned(scanner: id, salvage: order.target, kind: s.kind, owner: u.owner))
                    claimed.append(order.target)
                    done.append(id)
                }
            }
            scanOrders.withValue(at: d) { $0 = order }
        }
        for id in done { scanOrders.remove(id) }
        for id in claimed { salvage.remove(id); entities.destroy(id) }
        // Others scanning something just claimed stand down next tick (their target is gone).

        var faded: [EntityID] = []
        for d in 0..<salvage.count where salvage.values[d].kind == .wreck {
            salvage.withValue(at: d) { $0.remaining -= dt }
            if salvage.values[d].remaining <= 0 { faded.append(salvage.entities[d]) }
        }
        for id in faded { salvage.remove(id); entities.destroy(id) }
    }

    /// First sight of each enemy unit type pays a one-time reward.
    mutating func discoverySystem() {
        guard let reward = discoveryReward, !fog.isEmpty, tick % Simulation.visibilityInterval == 0 else { return }
        for d in 0..<units.count {
            let u = units.values[d]
            let id = units.entities[d]
            for p in players.indices where hostile(PlayerID(p), u.owner) && !players[p].discovered[Int(u.archetype)] {
                guard !eliminated[p], canSee(PlayerID(p), id) else { continue }
                players[p].discovered[Int(u.archetype)] = true
                players[p].stock[Int(reward.resource)] += reward.amount
                events.append(.discovered(player: PlayerID(p), archetype: u.archetype))
            }
        }
    }
}
