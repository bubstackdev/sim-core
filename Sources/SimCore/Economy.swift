extension Simulation {
    /// Fraction of max hull a fresh construction site starts with.
    static let siteStartingHull: Float = 0.1
    /// Gap between hulls when a unit docks at a deposit, refinery or site.
    static let dockGap: Float = 4
    /// Extra tolerance for "arrived" checks, since separation can nudge docked units.
    static let arrivalSlack: Float = 4
    /// Seconds a miner spends transferring cargo at a refinery.
    public static let unloadTime: Float = 1
    /// Minimum clearance between a new structure and other structures or deposits: wide enough for a constructor or
    /// miner to pass between two stations (tighter packing walled ships into pockets of their own base).
    static let structureClearance: Float = 24

    // MARK: Queries

    func isComplete(_ id: EntityID) -> Bool { units.has(id) && !constructions.has(id) }

    /// Owner has a completed structure of this archetype.
    public func hasCompleted(player: PlayerID, archetype: ArchetypeID) -> Bool {
        for d in 0..<units.count {
            let u = units.values[d]
            if u.owner == player, u.archetype == archetype, !constructions.has(units.entities[d]) { return true }
        }
        return false
    }

    public func stock(player: PlayerID, resource: ResourceID) -> Float {
        players[Int(player)].stock[Int(resource)]
    }

    /// Capacity of a supply resource provided by the player's completed structures.
    public func supplyCap(player: PlayerID, resource: ResourceID) -> Float {
        var total: Float = 0
        for d in 0..<units.count {
            let u = units.values[d]
            guard u.owner == player, !constructions.has(units.entities[d]) else { continue }
            for s in archetypes[Int(u.archetype)].supplies where s.resource == resource {
                total += s.amount + mod(player, .supply, u.archetype)
            }
        }
        return total
    }

    /// Supply held by the player's live units (and sites) plus everything queued.
    public func supplyUsed(player: PlayerID, resource: ResourceID) -> Float {
        func cost(_ a: ArchetypeID) -> Float {
            archetypes[Int(a)].cost.reduce(0) { $0 + ($1.resource == resource ? ($1.amount * mod(player, .supplyCost, a)).rounded() : 0) }
        }
        var total: Float = 0
        for d in 0..<units.count where units.values[d].owner == player && !hulks.has(units.entities[d]) {
            total += cost(units.values[d].archetype)
            for case let .unit(item) in productionQueues[units.entities[d]]?.items ?? [] { total += cost(item) }
        }
        return total
    }

    /// Why `player` can't start building `archetype` right now, or nil if they can.
    public func buildBlocker(player: PlayerID, archetype: ArchetypeID) -> RejectReason? {
        let a = archetypes[Int(archetype)]
        if let missing = firstMissingTech(player: player, a.requiresTechs) { return .missingTech(missing) }
        if let e = epochBlocker(player, a.minEpoch) { return e }
        if let limit = limitBlocker(player: player, archetype: archetype) { return limit }
        return costBlocker(player: player, cost: effectiveCost(player: player, archetype: archetype), requires: a.requires)
    }

    /// Why this yard can't take an order for this unit, including its own queue and upgrades.
    public func productionBlocker(player: PlayerID, structure: EntityID, unit: ArchetypeID) -> RejectReason? {
        guard archetypes.indices.contains(Int(unit)), let yard = units[structure], yard.owner == player,
              !constructions.has(structure), let queue = productionQueues[structure],
              archetypes[Int(yard.archetype)].builds.contains(unit), !archetypes[Int(unit)].isStructure else {
            return .notBuildable
        }
        guard queue.items.count < ProductionQueue.maxItems else { return .queueFull }
        if let upgrade = archetypes[Int(unit)].requiresStationUpgrade, !stationAllows(structure, unit) {
            return .missingUpgrade(upgrade)
        }
        return buildBlocker(player: player, archetype: unit)
    }

    /// Additional stockpile or supply capacity needed to pay one line of the cost.
    public func costShortfall(player: PlayerID, cost: ResourceAmount) -> Float {
        let resource = cost.resource
        guard resourceKinds.indices.contains(Int(resource)) else { return 0 }
        switch resourceKinds[Int(resource)] {
        case .stockpile:
            return max(0, cost.amount - stock(player: player, resource: resource))
        case .supply:
            guard cost.amount > 0 else { return 0 }
            return max(0, supplyUsed(player: player, resource: resource) + cost.amount
                       - supplyCap(player: player, resource: resource))
        }
    }

    /// Why `player` can't pay `cost` (or lacks a required structure) right now, or nil.
    public func costBlocker(player: PlayerID, cost: [ResourceAmount], requires: [ArchetypeID]) -> RejectReason? {
        for requirement in requires where !hasCompleted(player: player, archetype: requirement) {
            return .missingRequirement(requirement)
        }
        for c in cost where costShortfall(player: player, cost: c) > 0 {
            return resourceKinds[Int(c.resource)] == .supply ? .supplyCapped(c.resource) : .insufficient(c.resource)
        }
        return nil
    }

    /// Why `player` can't queue `upgrade` at `station` right now, or nil.
    public func upgradeBlocker(player: PlayerID, station: EntityID, upgrade id: UpgradeID) -> RejectReason? {
        guard let u = units[station], Int(id) < upgrades.count, upgrades[Int(id)].appliesTo.contains(u.archetype) else {
            return .notBuildable
        }
        let upgrade = upgrades[Int(id)]
        let queued = productionQueues[station]?.items.filter { $0 == .upgrade(id) }.count ?? 0
        if upgradeLevel(station, id) + queued >= upgrade.maxLevel { return .maxLevel }
        if let missing = firstMissingTech(player: player, upgrade.requiresTechs) { return .missingTech(missing) }
        if let e = epochBlocker(player, upgrade.minEpoch) { return e }
        return costBlocker(player: player, cost: upgrade.cost, requires: upgrade.requires)
    }

    // MARK: Effective stats (archetype × installed upgrades × research)

    public func upgradeLevel(_ station: EntityID, _ upgrade: UpgradeID) -> Int {
        stationUpgrades[station]?.levels[upgrade] ?? 0
    }

    func maxHull(_ id: EntityID, _ u: Unit) -> Float {
        archetypes[Int(u.archetype)].hull * (stationUpgrades[id]?.hullMultiplier ?? 1) * mod(u.owner, .hull, u.archetype)
    }

    func maxShields(_ id: EntityID, _ u: Unit) -> Float {
        archetypes[Int(u.archetype)].shields * (stationUpgrades[id]?.shieldMultiplier ?? 1) * mod(u.owner, .shields, u.archetype)
    }

    func shieldRegenRate(_ id: EntityID, _ u: Unit) -> Float {
        archetypes[Int(u.archetype)].shieldRegen * (stationUpgrades[id]?.shieldRegenMultiplier ?? 1)
            * mod(u.owner, .shieldRegen, u.archetype)
    }

    /// Queue items a station works on at once.
    public func buildSlots(_ id: EntityID) -> Int {
        guard let u = units[id] else { return 1 }
        return max(1, archetypes[Int(u.archetype)].buildSlots + (stationUpgrades[id]?.extraBuildSlots ?? 0))
    }

    /// Whether a structure of this archetype fits at `position`: inside the map and clear of
    /// other structures and deposits. Ships in the way just get pushed aside.
    public func canPlace(_ archetype: ArchetypeID, at position: SIMD2<Float>) -> Bool {
        let radius = archetypes[Int(archetype)].radius
        if let size = mapSize {
            let half = size / 2 - SIMD2(repeating: radius)
            if abs(position.x) > half.x || abs(position.y) > half.y { return false }
        }
        for d in 0..<units.count {
            let a = archetypes[Int(units.values[d].archetype)]
            guard a.isStructure, let t = transforms[units.entities[d]] else { continue }
            if SimMath.length(t.position - position) < radius + a.radius + Simulation.structureClearance { return false }
        }
        for d in 0..<deposits.count {
            let dep = deposits.values[d]
            if SimMath.length(dep.position - position) < radius + dep.radius + Simulation.structureClearance { return false }
        }
        for obstacle in terrain ?? [] {
            if SimMath.length(obstacle.position - position) < radius + obstacle.radius + Simulation.structureClearance {
                return false
            }
        }
        // No building in asteroid belts (anywhere the footprint overlaps one).
        for z in nebulae where z.noBuild && z.distance(to: position) < z.radius + radius { return false }
        return true
    }

    mutating func pay(_ player: PlayerID, cost: [ResourceAmount]) {
        for c in cost where Int(c.resource) < resourceKinds.count && resourceKinds[Int(c.resource)] == .stockpile {
            players[Int(player)].stock[Int(c.resource)] -= c.amount
        }
    }

    mutating func refund(_ player: PlayerID, cost: [ResourceAmount]) {
        for c in cost where Int(c.resource) < resourceKinds.count && resourceKinds[Int(c.resource)] == .stockpile {
            players[Int(player)].stock[Int(c.resource)] += c.amount
        }
    }

    private func nearestDeposit(to p: SIMD2<Float>, resource: ResourceID) -> EntityID? {
        var best: (EntityID, Float)?
        for d in 0..<deposits.count {
            let dep = deposits.values[d]
            guard dep.resource == resource, dep.remaining > 0 else { continue }
            let id = deposits.entities[d]
            let dist = SimMath.length(dep.position - p) - dep.radius
            if best == nil || dist < best!.1 || (dist == best!.1 && id < best!.0) { best = (id, dist) }
        }
        return best?.0
    }

    private func isRefinery(_ id: EntityID, for owner: PlayerID) -> Bool {
        guard let u = units[id], u.owner == owner, !constructions.has(id) else { return false }
        let definition = archetypes[Int(u.archetype)]
        return definition.refinery && (definition.isStructure || !isTravelling(id, u))
    }

    private func nearestRefinery(to p: SIMD2<Float>, owner: PlayerID) -> EntityID? {
        var best: (EntityID, Float)?
        for d in 0..<units.count {
            let id = units.entities[d]
            guard isRefinery(id, for: owner), let t = transforms[id] else { continue }
            let dist = SimMath.length(t.position - p) - archetypes[Int(units.values[d].archetype)].radius
            if best == nil || dist < best!.1 || (dist == best!.1 && id < best!.0) { best = (id, dist) }
        }
        return best?.0
    }

    /// Where a unit doing an economy job wants to be: a point plus the radius it should stop
    /// outside of. nil = no economy destination (hold position).
    func jobDestination(for id: EntityID, radius: Float) -> (point: SIMD2<Float>, stopAt: Float, travel: Bool)? {
        if let order = buildOrders[id] {
            guard let st = transforms[order.site], let site = units[order.site] else { return nil }
            let siteRadius = archetypes[Int(site.archetype)].radius
            return (st.position, siteRadius + radius + Simulation.dockGap, true)
        }
        if let order = scanOrders[id] {
            guard let s = salvage[order.target] else { return nil }
            return (s.position, s.radius + radius + Simulation.scanReach, true)
        }
        if let order = devourOrders[id] {
            guard let food = devourFood(order.target), let u = units[id], let spec = archetypes[Int(u.archetype)].devours else { return nil }
            return (food.position, food.radius + radius + spec.range * 0.5, true)
        }
        guard let m = miners[id] else { return nil }
        switch m.phase {
        case .toDeposit, .mining:
            guard let dep = m.deposit.flatMap({ deposits[$0] }) else { return nil }
            return (dep.position, dep.radius + radius + Simulation.dockGap, m.phase == .toDeposit)
        case .toRefinery, .unloading:
            guard let r = m.refinery, let rt = transforms[r], let ru = units[r] else { return nil }
            return (rt.position, archetypes[Int(ru.archetype)].radius + radius + Simulation.dockGap, m.phase == .toRefinery)
        case .idle, .seeking:
            return nil
        }
    }

    private func arrived(_ position: SIMD2<Float>, at point: SIMD2<Float>, stopAt: Float) -> Bool {
        SimMath.length(point - position) <= stopAt + Simulation.arrivalSlack
    }

    func miningCapacity(_ spec: MiningSpec, for unit: Unit) -> Float {
        spec.capacity * mod(unit.owner, .cargo, unit.archetype)
    }

    // MARK: Systems

    mutating func minerSystem() {
        let dt = Simulation.dt
        for d in 0..<miners.count {
            let id = miners.entities[d]
            guard let u = units[id], let t = transforms[id],
                  let spec = archetypes[Int(u.archetype)].mining else { continue }
            let radius = archetypes[Int(u.archetype)].radius
            var m = miners.values[d]
            let capacity = miningCapacity(spec, for: u)
            let full = m.cargo >= capacity - 0.001

            switch m.phase {
            case .idle:
                break

            case .seeking:
                if full {
                    m.phase = .toRefinery
                } else if let dep = nearestDeposit(to: t.position, resource: m.wants ?? spec.resource) {
                    m.deposit = dep
                    m.phase = .toDeposit
                } else {
                    m.phase = m.cargo > 0 ? .toRefinery : .idle
                }

            case .toDeposit:
                guard let depID = m.deposit, let dep = deposits[depID], dep.remaining > 0 else {
                    m.phase = .seeking
                    break
                }
                if full {
                    m.phase = .toRefinery
                } else if arrived(t.position, at: dep.position, stopAt: dep.radius + radius + Simulation.dockGap) {
                    m.phase = .mining
                }

            case .mining:
                guard let depID = m.deposit, var dep = deposits[depID], dep.remaining > 0 else {
                    m.phase = m.cargo > 0 ? .toRefinery : .seeking
                    break
                }
                // Holding a different ore: take it home first.
                if m.cargo > 0, (m.cargoResource ?? spec.resource) != dep.resource {
                    m.phase = .toRefinery
                    break
                }
                let rate = (spec.rate(for: dep.resource) ?? 0) * dep.richness * mod(u.owner, .miningRate, u.archetype)
                    * (players[Int(u.owner)].modifiers.mining.indices.contains(Int(dep.resource))
                       ? players[Int(u.owner)].modifiers.mining[Int(dep.resource)] : 1)
                let amount = min(rate * dt, capacity - m.cargo, dep.remaining)
                m.cargo += amount
                m.cargoResource = dep.resource
                dep.remaining -= amount
                if dep.remaining <= 0.001 {
                    dep.remaining = 0
                    events.append(.depositDepleted(id: depID))
                }
                deposits[depID] = dep
                if m.cargo >= capacity - 0.001 || dep.remaining == 0 { m.phase = .toRefinery }

            case .toRefinery:
                if m.refinery.map({ !isRefinery($0, for: u.owner) }) ?? true {
                    m.refinery = nearestRefinery(to: t.position, owner: u.owner)
                }
                // No refinery: keep the cargo and wait here until one exists.
                guard let r = m.refinery, let rt = transforms[r], let ru = units[r] else { break }
                let stopAt = archetypes[Int(ru.archetype)].radius + radius + Simulation.dockGap
                if arrived(t.position, at: rt.position, stopAt: stopAt) {
                    m.phase = .unloading
                    m.timer = Simulation.unloadTime
                }

            case .unloading:
                guard let r = m.refinery, isRefinery(r, for: u.owner) else {
                    m.phase = .toRefinery
                    break
                }
                m.timer -= dt
                if m.timer <= 0 {
                    let resource = m.cargoResource ?? spec.resource
                    players[Int(u.owner)].stock[Int(resource)] += m.cargo
                    events.append(.delivered(miner: id, refinery: r, resource: resource, amount: m.cargo))
                    m.cargo = 0
                    m.timer = 0
                    // A mobile refinery (Wayfarer) moves, so re-pick the nearest next trip. Station-bound miners stay
                    // bound: re-picking for stations too made refinery raids decisive (comebacks fell from ~28% to ~13%).
                    if !archetypes[Int(units[r]?.archetype ?? 0)].isStructure { m.refinery = nil }
                    let depositLeft = m.deposit.flatMap { deposits[$0] }.map { $0.remaining > 0 } ?? false
                    m.phase = depositLeft ? .toDeposit : .seeking
                }
            }
            miners.withValue(at: d) { $0 = m }
        }
    }

    mutating func constructionSystem() {
        let dt = Simulation.dt
        var finished: [EntityID] = []
        for d in 0..<buildOrders.count {
            let id = buildOrders.entities[d]
            var order = buildOrders.values[d]
            order.working = false
            defer { buildOrders.withValue(at: d) { $0 = order } }
            guard let builder = units[id], let t = transforms[id],
                  let site = units[order.site], site.owner == builder.owner,
                  var c = constructions[order.site], let st = transforms[order.site] else {
                finished.append(id)
                continue
            }
            let siteArchetype = archetypes[Int(site.archetype)]
            let stopAt = siteArchetype.radius + archetypes[Int(builder.archetype)].radius + Simulation.dockGap
            guard arrived(t.position, at: st.position, stopAt: stopAt) else { continue }
            order.working = true
            let step = dt * mod(site.owner, .buildSpeed, site.archetype) / max(siteArchetype.buildTime, dt)
            c.progress = min(1, c.progress + step)
            constructions[order.site] = c
            units.withValue(order.site) { u in
                u.hull = min(siteArchetype.hull, u.hull + siteArchetype.hull * (1 - Simulation.siteStartingHull) * step)
            }
        }
        for id in finished { buildOrders.remove(id) }

        // Complete sites in a fixed order.
        var completed: [EntityID] = []
        for d in 0..<constructions.count where constructions.values[d].progress >= 1 {
            completed.append(constructions.entities[d])
        }
        for id in completed.sorted() {
            constructions.remove(id)
            guard let u = units[id] else { continue }
            let full = maxShields(id, u)
            let garrison = archetypes[Int(u.archetype)].crew
            units.withValue(id) { $0.shields = full; $0.crew = garrison }
            events.append(.constructionCompleted(id: id, owner: u.owner))
            if archetypes[Int(u.archetype)].breeds != nil, !broods.has(id) { broods.set(id, Brood()) }
            if !archetypes[Int(u.archetype)].doctrine.isEmpty { refreshModifiers(u.owner) }
        }
        // Builders whose site just finished stand down.
        var idle: [EntityID] = []
        for d in 0..<buildOrders.count where !constructions.has(buildOrders.values[d].site) {
            idle.append(buildOrders.entities[d])
        }
        for id in idle { buildOrders.remove(id) }
    }

    private func isTravelling(_ id: EntityID, _ unit: Unit) -> Bool {
        transits.has(id) || moveOrders.has(id) || (motions[id]?.speed ?? 0) > 0.1 || unit.status.tractoredBy != nil
    }

    /// A mobile yard keeps its queue and progress while relocating.
    public func productionPausedForTravel(_ id: EntityID) -> Bool {
        guard let unit = units[id], !archetypes[Int(unit.archetype)].isStructure, productionQueues.has(id) else { return false }
        return isTravelling(id, unit)
    }

    mutating func productionSystem() {
        let dt = Simulation.dt
        var spawns: [(structure: EntityID, unit: ArchetypeID, owner: PlayerID, rally: SIMD2<Float>?)] = []
        var installs: [(station: EntityID, upgrade: UpgradeID)] = []
        var researched: [(tech: TechID, owner: PlayerID)] = []
        var advanced: [(station: EntityID, player: PlayerID, epoch: Int)] = []
        for d in 0..<productionQueues.count {
            let id = productionQueues.entities[d]
            var q = productionQueues.values[d]
            guard !q.items.isEmpty, !constructions.has(id), !sacrifices.has(id), let u = units[id],
                  !productionPausedForTravel(id) else { continue }
            // The first `buildSlots` items progress side by side.
            // An advance holds the whole station.
            let working = q.items.first?.advance != nil ? 1 : min(buildSlots(id), q.items.count)
            var done: [Int] = []
            let speed = mod(u.owner, .productionSpeed, u.archetype)
            for i in 0..<working {
                let time: Float
                switch q.items[i] {
                case let .unit(a): time = archetypes[Int(a)].buildTime / mod(u.owner, .buildSpeed, a)
                case let .upgrade(up): time = upgrades[Int(up)].buildTime
                case let .research(t): time = techs[Int(t)].researchTime
                case let .advance(e):
                    let i = e - 2
                    time = epochRules[Int(u.owner)].indices.contains(i) ? epochRules[Int(u.owner)][i].time : 60
                }
                q.progress[i] += dt * speed / max(time, dt)
                if q.progress[i] >= 1 { done.append(i) }
            }
            for i in done.reversed() {
                switch q.remove(at: i) {
                case let .unit(a): spawns.append((id, a, u.owner, q.rally))
                case let .upgrade(up): installs.append((id, up))
                case let .research(t): researched.append((t, u.owner))
                case let .advance(e): advanced.append((id, u.owner, e))
                }
            }
            productionQueues.withValue(at: d) { $0 = q }
        }
        // Spawns were collected in reverse queue order per station; restore queue order.
        for s in spawns.reversed() {
            guard let t = transforms[s.structure], let structure = units[s.structure] else { continue }
            let a = archetypes[Int(s.unit)]
            let producer = archetypes[Int(structure.archetype)]
            // Stations face the rally point. A mobile yard launches through its forward slip.
            let aim = (s.rally ?? .zero) - t.position
            let len = SimMath.length(aim)
            let dir = producer.isStructure && len > 1e-3 ? aim / len : SIMD2(SimMath.cos(t.heading), SimMath.sin(t.heading))
            let offset = producer.radius + a.radius + Simulation.dockGap
            let id = spawnUnit(archetype: s.unit, owner: s.owner, position: t.position + dir * offset,
                               heading: SimMath.atan2(dir.y, dir.x))
            if a.unique { players[Int(s.owner)].uniqueBuilt[Int(s.unit)] = true }
            if let rally = s.rally, a.mining == nil {
                moveOrders.set(id, MoveOrder(target: rally))
            }
            events.append(.unitProduced(id: id, by: s.structure, owner: s.owner))
        }
        for i in installs.reversed() { install(i.upgrade, on: i.station) }
        for r in researched.reversed() { completeResearch(r.tech, player: r.owner) }
        for a in advanced { completeAdvance(a.player, to: a.epoch, at: a.station) }
    }

    /// Adds one level of an upgrade: stats scale up (damage taken is kept), hardpoints become mounts.
    mutating func install(_ upgradeID: UpgradeID, on station: EntityID) {
        guard var u = units[station] else { return }
        let effects = upgrades[Int(upgradeID)].effects
        let oldHull = maxHull(station, u), oldShields = maxShields(station, u)
        var record = stationUpgrades[station] ?? StationUpgrades()
        record.levels[upgradeID, default: 0] += 1
        record.hullMultiplier *= effects.hullMultiplier
        record.shieldMultiplier *= effects.shieldMultiplier
        record.shieldRegenMultiplier *= effects.shieldRegenMultiplier
        record.sensorMultiplier *= effects.sensorMultiplier
        record.extraBuildSlots += effects.buildSlots
        stationUpgrades[station] = record
        u.hull += max(0, maxHull(station, u) - oldHull)
        u.shields += max(0, maxShields(station, u) - oldShields)
        units[station] = u
        if !effects.addWeapons.isEmpty {
            var armament = armaments[station] ?? Armament(mounts: [])
            armament.mounts += effects.addWeapons.map { WeaponMount(weapon: $0, cooldown: 0) }
            armaments[station] = armament
        }
        events.append(.upgradeInstalled(station: station, upgrade: upgradeID, level: record.levels[upgradeID]!))
    }

    mutating func generationSystem() {
        let dt = Simulation.dt
        for d in 0..<units.count {
            let u = units.values[d]
            let a = archetypes[Int(u.archetype)]
            guard !a.generates.isEmpty, !constructions.has(units.entities[d]), !hulks.has(units.entities[d]) else { continue }
            for g in a.generates where Int(g.resource) < resourceKinds.count && resourceKinds[Int(g.resource)] == .stockpile {
                players[Int(u.owner)].stock[Int(g.resource)] += g.amount * dt * mod(u.owner, .generation, u.archetype)
            }
        }
    }
}
