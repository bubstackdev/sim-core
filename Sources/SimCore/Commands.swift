/// Every change a player (human or AI) makes to the game goes through a Command.
/// Same initial state + same command stream ⇒ same game (replays, lockstep multiplayer).
public enum CommandKind: Sendable, Codable, Equatable {
    /// Move units in the group's formation, routed round hazards. Cancels attack orders.
    case move(units: [EntityID], target: SIMD2<Float>)
    /// Head for a point, fighting any enemy met on the way, then carry on.
    case attackMove(units: [EntityID], target: SIMD2<Float>)
    /// Shuttle between where the units are now and `target`, fighting anything met on the way.
    case patrol(units: [EntityID], target: SIMD2<Float>)
    /// Stay with a friendly unit or station and fight enemies that come near it.
    case `guard`(units: [EntityID], target: EntityID)
    /// Pursue and fire on a specific enemy. Cancels move orders.
    case attack(units: [EntityID], target: EntityID)
    /// Attack aiming at one subsystem.
    case attackSubsystem(units: [EntityID], target: EntityID, subsystem: Subsystem)
    /// Use an ability. Enemy/friend/point abilities go to the nearest ready unit that has it;
    /// caster-targeted abilities fire on every selected unit that has it.
    case useAbility(units: [EntityID], ability: AbilityID, target: AbilityTarget)
    /// Drop all orders. Units still return fire at anything in range.
    case stop(units: [EntityID])
    /// Miners harvest a specific deposit (and keep cycling to the nearest refinery).
    case mine(units: [EntityID], deposit: EntityID)
    /// Pay for and place a construction site; the constructors then go build it.
    case build(units: [EntityID], structure: ArchetypeID, position: SIMD2<Float>, heading: Float)
    /// Send constructors to help finish an existing site.
    case assist(units: [EntityID], site: EntityID)
    /// Pay for and queue a unit at a structure.
    case produce(structure: EntityID, unit: ArchetypeID)
    /// Pay for and queue an upgrade at a station.
    case upgrade(structure: EntityID, upgrade: UpgradeID)
    /// Fly into a wormhole (by index in the map's list) and come out of its exit.
    case transit(units: [EntityID], wormhole: Int)
    /// Scan an anomaly or salvage a wreck (scanners only).
    case scan(units: [EntityID], target: EntityID)
    /// Pay for and start advancing to the next epoch at a starbase or headquarters.
    case advance(structure: EntityID)
    /// Pay for and queue research at a research station.
    case research(structure: EntityID, tech: TechID)
    /// Remove a queue entry and refund it.
    case cancelProduction(structure: EntityID, index: Int)
    /// Take a finished station apart into one constructor (and part of its cost back); `cancel` stops it.
    case sacrifice(structure: EntityID)
    case cancelSacrifice(structure: EntityID)
    /// Where newly produced units head. nil clears it.
    case setRally(structures: [EntityID], point: SIMD2<Float>?)
    /// Diplomacy: offer `to` a deal (answered within 30 s or it lapses).
    case proposeDeal(to: PlayerID, terms: [DealTerm])
    /// Accept or decline an offer made to this player; `reason` is shown to the other side.
    case answerDeal(offer: Int, accept: Bool, reason: String?)
    /// Send resources, no strings attached.
    case gift(to: PlayerID, amounts: [ResourceAmount])
    /// Give notice: the alliance with `with` ends in 60 s.
    case leaveAlliance(with: PlayerID)
    /// Send boarding parties to an enemy ship or station (a fight aboard), or claim a hulk.
    case board(units: [EntityID], target: EntityID)
    /// The formation these ships use on group moves (it sticks until changed).
    case setFormation(units: [EntityID], formation: Formation)
    /// How these ships fight their targets.
    case setEngagement(units: [EntityID], engagement: Engagement)
    /// Ferries (Couriers) carry crew to this friendly ship first, then go back to their rounds.
    case ferry(units: [EntityID], target: EntityID)
    /// Devourers: eat a hulk (a unit) or a wreck (a salvage entity).
    case devour(units: [EntityID], target: EntityID)
}

public struct Command: Sendable, Codable, Equatable {
    public var player: PlayerID
    public var kind: CommandKind

    public init(player: PlayerID, kind: CommandKind) {
        self.player = player
        self.kind = kind
    }
}
