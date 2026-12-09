/// Station sacrifice: any finished station can take itself apart into one constructor (plus a share of its cost
/// back). A lifeline for a doomed base: the builder can slip away and rebuild.

/// On a station being taken apart.
public struct Sacrifice: Sendable, Codable, Equatable {
    public var remaining: Float
    public var total: Float
}

extension Simulation {
    /// A quarter of the station's build time, at least five seconds.
    static let sacrificeTimeShare: Float = 0.25
    static let sacrificeMinSeconds: Float = 5
    /// Share of the station's stockpile cost refunded.
    static let sacrificeRefund: Float = 0.25

    public func sacrifice(of station: EntityID) -> Sacrifice? { sacrifices[station] }

    /// Seconds a sacrifice of this archetype takes.
    public func sacrificeTime(_ archetype: ArchetypeID) -> Float {
        max(Simulation.sacrificeMinSeconds, archetypes[Int(archetype)].buildTime * Simulation.sacrificeTimeShare)
    }

    /// Why `player` can't sacrifice `station` now, or nil.
    public func sacrificeBlocker(player: PlayerID, station: EntityID) -> RejectReason? {
        guard let u = units[station], u.owner == player, !constructions.has(station),
              archetypes[Int(u.archetype)].isStructure, archetypes[Int(u.archetype)].sacrificeInto != nil else { return .notBuildable }
        if sacrifices.has(station) { return .maxLevel }
        return nil
    }

    mutating func startSacrifice(player: PlayerID, station: EntityID) {
        if let reason = sacrificeBlocker(player: player, station: station) { return reject(player, reason) }
        let time = sacrificeTime(units[station]!.archetype)
        sacrifices.set(station, Sacrifice(remaining: time, total: time))
    }

    mutating func cancelSacrifice(player: PlayerID, station: EntityID) {
        guard units[station]?.owner == player else { return }
        sacrifices.remove(station)
    }

    /// Counts sacrifices down; a finished one cancels the station's queue (refunded as usual), refunds part of the
    /// station's cost, puts a constructor where it stood, and removes it (no wreck, not a kill).
    mutating func sacrificeSystem() {
        guard sacrifices.count > 0 else { return }
        var done: [EntityID] = []
        for d in 0..<sacrifices.count {
            sacrifices.withValue(at: d) { $0.remaining -= Simulation.dt }
            if sacrifices.values[d].remaining <= 0 { done.append(sacrifices.entities[d]) }
        }
        for station in done.sorted() {
            sacrifices.remove(station)
            guard let u = units[station], let t = transforms[station],
                  let into = archetypes[Int(u.archetype)].sacrificeInto else { continue }
            while let count = productionQueues[station]?.items.count, count > 0 {
                cancelQueueItem(player: u.owner, structure: station, index: count - 1)
            }
            let cost = archetypes[Int(u.archetype)].cost.filter {
                Int($0.resource) < resourceKinds.count && resourceKinds[Int($0.resource)] == .stockpile
            }
            refund(u.owner, cost: cost.map { ResourceAmount($0.resource, ($0.amount * Simulation.sacrificeRefund).rounded()) })
            let offset = archetypes[Int(u.archetype)].radius * 0.5
            let builder = spawnUnit(archetype: into, owner: u.owner, position: t.position + SIMD2(offset, 0), heading: t.heading)
            events.append(.sacrificed(station: station, archetype: u.archetype, constructor: builder, owner: u.owner, at: t.position))
            quietRemovals.insert(station)
            pendingDeaths.append(station)
        }
    }
}
