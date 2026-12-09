/// Logistics (roster wave 3): crew ferries, crew depots, trophy halls, and per-player logistics tallies.
///
/// - A **ferry** (Concord Courier) carries crew from the owner's crew stockpile, loaded at a crew dock (a starbase,
///   shipyard or any station that refills crews, or a crew depot such as the Crew Habitat), to the owner's ships that
///   are short of their complement (boarding fights and hull damage thin them out), and tops them up in the field.
///   It works on its own; a ferry order sends it to one ship; a plain order borrows it until that order is done.
/// - A **crew depot** (Crew Habitat) is a crew dock that isn't a yard: ships near it refill, ferries load there.
/// - A **trophy hall** (Kesh) pays a bounty for each ship or station its owner captures by boarding, and stacks a
///   fleet-wide weapon damage bonus (lost when the owner has no hall standing).

/// Carries crew to ships short of their complement.
public struct FerrySpec: Sendable, Codable, Equatable {
    /// Crew carried at most.
    public var capacity: Float
    /// Crew moved per second, loading or unloading.
    public var rate: Float
    /// Edge-to-edge distance to hand crew across.
    public var range: Float
    /// Ships this short of their complement (share) are worth a trip.
    public var threshold: Float

    public init(capacity: Float, rate: Float, range: Float = 120, threshold: Float = 0.15) {
        self.capacity = capacity
        self.rate = rate
        self.range = range
        self.threshold = threshold
    }
}

/// On a ferry.
public struct Ferry: Sendable, Codable, Equatable {
    public enum Phase: UInt8, Sendable, Codable, Equatable {
        /// Picking its next job.
        case seeking
        /// Flying to a crew dock and loading there.
        case loading
        /// Flying to a ship and handing crew across.
        case delivering
        /// Borrowed by a plain order: back to work once it's done.
        case manual
    }
    public var phase: Phase = .seeking
    public var cargo: Float = 0
    /// The ship it's delivering to, or the dock it's loading at.
    public var target: EntityID?
    /// A ship the player sent it to (served first, then it's back to work).
    public var ordered: EntityID?
}

/// A station whose owner earns from captures (Kesh Trophy Hall).
public struct TrophySpec: Sendable, Codable, Equatable {
    /// Bounty paid in this resource: `share` × the captured archetype's cost in it.
    public var resource: ResourceID
    public var share: Float
    /// Weapon damage per stack (0.03 = +3%), and the most stacks held.
    public var damagePerStack: Float
    public var maxStacks: Int

    public init(resource: ResourceID, share: Float, damagePerStack: Float, maxStacks: Int) {
        self.resource = resource
        self.share = share
        self.damagePerStack = damagePerStack
        self.maxStacks = maxStacks
    }
}

/// Per player: trophy stacks and logistics tallies (the tallies are for benches and the UI).
public struct LogisticsState: Sendable, Codable, Equatable {
    public var trophyStacks: Int = 0
    /// Weapon damage bonus the stacks give (0.06 = +6%).
    public var trophyDamage: Float = 0
    public var trophyBounty: Float = 0
    public var trophiesTaken: Int = 0
    public var crewFerried: Float = 0
    public var craftsGrown: Int = 0

    public init() {}
}

extension Simulation {
    /// Ferries re-plan this often (ticks); crew moves every tick.
    static let ferryThinkTicks: UInt64 = 10
    /// Ferries keep clear of ships with an enemy this close (they're unarmed).
    static let ferryDangerRadius: Float = 350

    public func ferry(of id: EntityID) -> Ferry? { ferries[id] }
    public func logistics(of player: PlayerID) -> LogisticsState {
        Int(player) < logistics.count ? logistics[Int(player)] : LogisticsState()
    }

    /// Starbases and yards (they refill crews nearby) and crew depots.
    func isCrewDock(_ a: UnitArchetype) -> Bool {
        a.isStructure && (a.crewDepot || a.advancesEpoch || a.builds.contains { !archetypes[Int($0)].isStructure })
    }

    /// Weapon damage factor from the owner's trophy stacks.
    func trophyFactor(_ owner: PlayerID) -> Float {
        Int(owner) < logistics.count ? 1 + logistics[Int(owner)].trophyDamage : 1
    }

    /// Can `ferry` be sent to `target` (a crewed friendly ship of the same owner)?
    public func canFerry(_ ferry: EntityID, to target: EntityID) -> Bool {
        guard ferry != target, ferries.has(ferry), let f = units[ferry], let t = units[target], t.owner == f.owner,
              !archetypes[Int(t.archetype)].isStructure, maxCrew(t) > 0, !hulks.has(target), !ferries.has(target) else { return false }
        return true
    }

    /// Setup and tests: start a player's logistics state if it's missing.
    mutating func ensureLogistics() {
        if logistics.count < players.count {
            logistics += Array(repeating: LogisticsState(), count: players.count - logistics.count)
        }
    }

    // MARK: Ferries

    mutating func ferrySystem() {
        guard ferries.count > 0, let crewID = crewResource else { return }
        ensureLogistics()
        let dt = Simulation.dt
        let think = tick % Simulation.ferryThinkTicks == 0
        // Docks per owner, and who is already being served.
        var docks: [(id: EntityID, owner: PlayerID, position: SIMD2<Float>, radius: Float)] = []
        if think {
            for d in 0..<units.count {
                let id = units.entities[d]
                let a = archetypes[Int(units.values[d].archetype)]
                guard isCrewDock(a), !constructions.has(id), !hulks.has(id), let p = transforms[id]?.position else { continue }
                docks.append((id, units.values[d].owner, p, a.radius))
            }
        }
        var served: Set<EntityID> = []
        for d in 0..<ferries.count where ferries.values[d].phase == .delivering {
            if let t = ferries.values[d].target { served.insert(t) }
        }

        for d in 0..<ferries.count {
            let id = ferries.entities[d]
            var f = ferries.values[d]
            defer { ferries.withValue(at: d) { $0 = f } }
            guard let u = units[id], let spec = archetypes[Int(u.archetype)].ferry, let p = transforms[id]?.position,
                  !hulks.has(id), !constructions.has(id) else { continue }
            let radius = archetypes[Int(u.archetype)].radius
            let owner = u.owner

            if f.phase == .manual {
                // Back to work once the plain order is done.
                guard moveOrders[id] == nil, stances[id] == nil, transitOrders[id] == nil else { continue }
                f.phase = .seeking
                f.target = nil
            }

            switch f.phase {
            case .manual:
                break

            case .seeking:
                guard think else { break }
                if let ordered = f.ordered, !(canFerry(id, to: ordered) && deficit(ordered) > 0) { f.ordered = nil }
                let job = f.ordered ?? neediestShip(for: owner, near: p, spec: spec, served: served, ferry: id)
                if let job, f.cargo >= min(spec.capacity, deficit(job)) - 0.01
                    || players[Int(owner)].stock[Int(crewID)] < 1 && f.cargo >= 1 {
                    f.phase = .delivering
                    f.target = job
                    served.insert(job)
                } else if f.cargo < spec.capacity - 0.01, players[Int(owner)].stock[Int(crewID)] >= 1,
                          let dock = docks.filter({ $0.owner == owner })
                              .min(by: { (SimMath.length($0.position - p), $0.id) < (SimMath.length($1.position - p), $1.id) }) {
                    f.phase = .loading
                    f.target = dock.id
                }

            case .loading:
                guard let dock = f.target, let du = units[dock], du.owner == owner, let dp = transforms[dock]?.position,
                      isCrewDock(archetypes[Int(du.archetype)]), !constructions.has(dock) else {
                    f.phase = .seeking; f.target = nil; break
                }
                let reach = archetypes[Int(du.archetype)].radius + radius + 60
                if SimMath.length(dp - p) > reach {
                    if moveOrders[id].map({ SimMath.length($0.target - dp) > 30 }) ?? true { moveOrders.set(id, MoveOrder(target: dp)) }
                    break
                }
                moveOrders.remove(id)
                let take = min(spec.rate * dt, spec.capacity - f.cargo, players[Int(owner)].stock[Int(crewID)])
                if take > 0 {
                    players[Int(owner)].stock[Int(crewID)] -= take
                    f.cargo += take
                }
                if f.cargo >= spec.capacity - 0.01 || players[Int(owner)].stock[Int(crewID)] <= 0.01 {
                    f.phase = .seeking; f.target = nil
                } else if think, let job = f.ordered ?? neediestShip(for: owner, near: p, spec: spec, served: served, ferry: id),
                          f.cargo >= min(spec.capacity, deficit(job)) - 0.01 {
                    f.phase = .seeking; f.target = nil // enough aboard for the ship that's waiting: go
                }

            case .delivering:
                guard let ship = f.target, canFerry(id, to: ship), let sp = transforms[ship]?.position, let su = units[ship],
                      deficit(ship) > 0.01, f.cargo > 0.01 else {
                    if f.target == f.ordered { f.ordered = nil }
                    f.phase = .seeking; f.target = nil; break
                }
                let reach = spec.range + radius + archetypes[Int(su.archetype)].radius
                if SimMath.length(sp - p) > reach {
                    if moveOrders[id].map({ SimMath.length($0.target - sp) > 30 }) ?? true { moveOrders.set(id, MoveOrder(target: sp)) }
                    break
                }
                moveOrders.remove(id)
                let give = min(spec.rate * dt, f.cargo, deficit(ship))
                f.cargo -= give
                units.withValue(ship) { $0.crew += give }
                logistics[Int(owner)].crewFerried += give
            }
        }
    }

    /// Crew a ship is short of its complement.
    func deficit(_ ship: EntityID) -> Float {
        guard let u = units[ship] else { return 0 }
        return max(0, maxCrew(u) - u.crew)
    }

    /// The nearest own ship worth a trip: short by `threshold` of its complement, not in a yard's refill range,
    /// not being boarded, no enemy near it, and nobody else delivering to it.
    func neediestShip(for owner: PlayerID, near p: SIMD2<Float>, spec: FerrySpec, served: Set<EntityID>,
                      ferry: EntityID) -> EntityID? {
        var best: (EntityID, Float)?
        for d in 0..<units.count {
            let id = units.entities[d]
            let u = units.values[d]
            guard u.owner == owner, !served.contains(id), id != ferry, !ferries.has(id) else { continue }
            let a = archetypes[Int(u.archetype)]
            let complement = a.crew
            guard !a.isStructure, complement > 0, complement - u.crew >= max(2, complement * spec.threshold),
                  !hulks.has(id), boardings[id] == nil, let sp = transforms[id]?.position else { continue }
            if nearCrewDock(owner, sp) { continue }
            if nearestVisibleEnemy(of: owner, around: sp, within: Simulation.ferryDangerRadius) != nil { continue }
            let dist = SimMath.length(sp - p)
            if best == nil || dist < best!.1 || (dist == best!.1 && id < best!.0) { best = (id, dist) }
        }
        return best?.0
    }

    /// Within a friendly crew dock's refill range (those ships refill on their own).
    func nearCrewDock(_ owner: PlayerID, _ p: SIMD2<Float>) -> Bool {
        var found = false
        grid.query(center: p, radius: Simulation.crewRefillRange) { e, _ in
            guard !found, e.immobile, e.owner == owner, let u = units[e.id], !constructions.has(e.id), !hulks.has(e.id),
                  isCrewDock(archetypes[Int(u.archetype)]) else { return }
            found = true
        }
        return found
    }

    // MARK: Trophy halls

    /// The owner's completed trophy hall, if any (the first by id).
    func trophyHall(of owner: PlayerID) -> TrophySpec? {
        for d in 0..<units.count where units.values[d].owner == owner {
            let id = units.entities[d]
            if let spec = archetypes[Int(units.values[d].archetype)].trophy, !constructions.has(id), !hulks.has(id) { return spec }
        }
        return nil
    }

    /// A boarding capture: the captor's trophy hall pays its bounty and adds a stack.
    mutating func trophyCapture(by owner: PlayerID, archetype: ArchetypeID) {
        guard let spec = trophyHall(of: owner) else { return }
        ensureLogistics()
        let basis = archetypes[Int(archetype)].cost.first { $0.resource == spec.resource }?.amount ?? 0
        let bounty = basis * spec.share
        if bounty > 0, Int(spec.resource) < players[Int(owner)].stock.count {
            players[Int(owner)].stock[Int(spec.resource)] += bounty
        }
        var s = logistics[Int(owner)]
        s.trophyBounty += bounty
        s.trophiesTaken += 1
        s.trophyStacks = min(spec.maxStacks, s.trophyStacks + 1)
        s.trophyDamage = Float(s.trophyStacks) * spec.damagePerStack
        logistics[Int(owner)] = s
    }

    /// Stacks are lost once the owner has no trophy hall standing (destroyed, captured, sacrificed).
    mutating func trophySystem() {
        guard tick % 20 == 0, logistics.contains(where: { $0.trophyStacks > 0 }) else { return }
        for p in logistics.indices where logistics[p].trophyStacks > 0 && trophyHall(of: PlayerID(p)) == nil {
            logistics[p].trophyStacks = 0
            logistics[p].trophyDamage = 0
        }
    }

    /// Tests and scripting: count a capture by `owner` (as a boarding capture would).
    public mutating func scriptTrophyCapture(by owner: PlayerID, archetype: ArchetypeID) {
        trophyCapture(by: owner, archetype: archetype)
    }
}
