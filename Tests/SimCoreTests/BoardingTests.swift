import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 50, range: 150, cooldown: 1)
private let crewRes: ResourceID = 0

private let archetypes: [UnitArchetype] = {
    var list = [
        // 0: boarding frigate, crew 40 (party 12); unarmed, so only boarding kills crew here
        UnitArchetype(maxSpeed: 60, acceleration: 60, turnRate: 4, radius: 6, hull: 1000, shields: 0, sensorRange: 300,
                      visualID: 0),
        // 1: crewed victim, crew 20
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 8, hull: 1000, shields: 0, visualID: 1),
        // 2: crewless (a living ship)
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 8, hull: 1000, shields: 0, visualID: 2),
        // 3: station with a garrison of 30, a shipyard (refills crews)
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 5000, shields: 0, visualID: 3,
                      isStructure: true, builds: [0]),
    ]
    list[0].crew = 40
    list[0].boarding = BoardingSpec(party: 12)
    list[1].crew = 20
    list[3].crew = 30
    return list
}()

private func world() -> Simulation {
    var sim = Simulation(archetypes: archetypes, weapons: [gun], resources: [.stockpile], playerCount: 2, seed: 8)
    sim.setCrewResource(crewRes)
    return sim
}

private func run(_ sim: inout Simulation, seconds: Float) -> [SimEvent] {
    var all: [SimEvent] = []
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); all += sim.events }
    return all
}

private func order(_ sim: inout Simulation, _ player: PlayerID, _ kind: CommandKind) {
    sim.schedule(Command(player: player, kind: kind), at: sim.tick)
    sim.step()
}

@Suite struct BoardingTests {
    @Test func unitsStartWithTheirCrew() {
        var sim = world()
        let f = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        #expect(sim.units[f]!.crew == 40)
    }

    @Test func hullDamageKillsSomeCrew() {
        var sim = world()
        let v = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        sim.dealDamage(to: v, amount: 500, shieldMultiplier: 1, hullMultiplier: 1, subsystemMultiplier: 0, aimed: nil, from: .zero, weapon: nil)
        // Half the hull: a quarter of the crew (0.5 per full hull).
        #expect(abs(sim.units[v]!.crew - 15) < 0.01)
        // Gunfire alone never takes it below a quarter of the complement.
        sim.units.withValue(v) { $0.crew = 6 }
        sim.dealDamage(to: v, amount: 450, shieldMultiplier: 1, hullMultiplier: 1, subsystemMultiplier: 0, aimed: nil, from: .zero, weapon: nil)
        #expect(abs(sim.units[v]!.crew - 5) < 0.01)
    }

    @Test func enoughBoardersCaptureAShip() {
        var sim = world()
        let boarders = (0..<3).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 15, -60)) }
        let v = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        order(&sim, 0, .board(units: boarders, target: v))
        let events = run(&sim, seconds: 30)
        #expect(sim.units[v]?.owner == 0)
        #expect(events.contains { if case .captured(v, 0, 1) = $0 { return true } else { return false } })
        // Survivors crew it; the boarders are down by their parties.
        #expect((sim.units[v]?.crew ?? 0) > 1)
        #expect(sim.units[boarders[0]]!.crew <= 28.01)
    }

    @Test func aLoneSmallPartyIsRepelled() {
        var sim = world()
        let b = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, -60))
        let v = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        order(&sim, 0, .board(units: [b], target: v))
        let events = run(&sim, seconds: 30)
        #expect(sim.units[v]?.owner == 1)
        #expect(events.contains { if case .boardingRepelled = $0 { return true } else { return false } })
        #expect((sim.units[v]?.crew ?? 20) < 20) // the fight cost them
    }

    @Test func crewlessUnitsCantBeBoarded() {
        var sim = world()
        let b = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, -60))
        let living = sim.spawnUnit(archetype: 2, owner: 1, position: .zero)
        #expect(!sim.canBoard(b, living))
    }

    @Test func aWipedCrewLeavesAHulkAnyoneCanClaim() {
        var sim = world()
        let v = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        // Both sides wiped out aboard: a hulk.
        sim.units.withValue(v) { $0.crew = 0.4 }
        sim.boardings.set(v, Boarding(owner: 0, crew: 0.4, strength: 1))
        let events = run(&sim, seconds: 2)
        #expect(sim.isHulk(v))
        #expect(events.contains { if case .becameHulk = $0 { return true } else { return false } })
        // Its old owner can't order it; it doesn't keep them in the game or count for supply.
        #expect(sim.unitView(v)?.hulk == true)
        let b = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, -60))
        order(&sim, 0, .board(units: [b], target: v))
        _ = run(&sim, seconds: 10)
        #expect(sim.units[v]?.owner == 0)
        #expect(!sim.isHulk(v))
        #expect(abs(sim.units[b]!.crew - 36) < 0.01) // a claim takes four hands
    }

    @Test func hulksBreakUp() {
        var sim = world()
        let v = sim.spawnUnit(archetype: 1, owner: 1, position: .zero)
        sim.makeHulk(v)
        let events = run(&sim, seconds: Simulation.hulkLifetime + 1)
        #expect(sim.units[v] == nil)
        #expect(events.contains { if case .destroyed(v, _, _, _, _) = $0 { return true } else { return false } })
    }

    @Test func stationsCanBeCapturedWithABigEnoughParty() {
        var sim = world()
        let station = sim.spawnUnit(archetype: 3, owner: 1, position: .zero)
        let boarders = (0..<6).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 15 - 40, -80)) }
        order(&sim, 0, .board(units: boarders, target: station))
        _ = run(&sim, seconds: 40)
        #expect(sim.units[station]?.owner == 0)
    }

    @Test func crewsRefillNearAShipyardFromTheStockpile() {
        var sim = world()
        sim.spawnUnit(archetype: 3, owner: 0, position: .zero)
        let f = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(60, 0))
        sim.units.withValue(f) { $0.crew = 10 }
        sim.setStock(player: 0, resource: crewRes, amount: 100)
        _ = run(&sim, seconds: 10)
        #expect(sim.units[f]!.crew > 25)
        #expect(sim.stock(player: 0, resource: crewRes) < 85)
    }
}

@Suite struct CaptureEliminationTests {
    @Test func capturingAPlayersLastStationKnocksThemOut() {
        var sim = Simulation(archetypes: archetypes, weapons: [gun], resources: [.stockpile], playerCount: 2, seed: 8)
        sim.spawnUnit(archetype: 3, owner: 0, position: SIMD2(-800, 0))
        let station = sim.spawnUnit(archetype: 3, owner: 1, position: .zero)
        let boarders = (0..<6).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 15 - 40, -80)) }
        sim.schedule(Command(player: 0, kind: .board(units: boarders, target: station)), at: sim.tick)
        for _ in 0..<(40 * Simulation.ticksPerSecond) { sim.step() }
        #expect(sim.units[station]?.owner == 0)
        #expect(sim.eliminated[1])
        #expect(sim.winners == [0])
    }
}
