import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 50, range: 150, cooldown: 1)
private let archetypes: [UnitArchetype] = [
    UnitArchetype(maxSpeed: 40, acceleration: 40, turnRate: 3, radius: 6, hull: 300, shields: 0, sensorRange: 200,
                  weapons: [0], visualID: 0),
    UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 20, hull: 1000, shields: 0, visualID: 1, isStructure: true),
]

@Suite struct TeamTests {
    @Test func alliesHoldFireShareSightAndWinTogether() {
        var sim = Simulation(archetypes: archetypes, weapons: [gun], playerCount: 4, mapSize: SIMD2(3000, 3000),
                             fogOfWar: true, seed: 2)
        sim.setTeams([0, 1, 0, 1])
        let a = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let ally = sim.spawnUnit(archetype: 0, owner: 2, position: SIMD2(60, 0))
        let foe = sim.spawnUnit(archetype: 0, owner: 1, position: SIMD2(-1000, 0))
        let far = sim.spawnUnit(archetype: 0, owner: 3, position: SIMD2(1200, 0))
        for p: PlayerID in 0...3 { sim.spawnUnit(archetype: 1, owner: p, position: SIMD2(Float(p) * 300 - 450, 1200)) }
        for _ in 0..<40 { sim.step() }
        #expect(sim.units[a]!.hull == 300 && sim.units[ally]!.hull == 300) // no friendly fire
        // An enemy only the ally sees is visible to player 0 too (a resting ship's signature is 0.85: identified
        // within 200 × 0.85 × 0.75 + 6 of the ally, out of player 0's own reach).
        sim.transforms.withValue(far) { $0.position = SIMD2(180, 0) }
        for _ in 0..<10 { sim.step() }
        #expect(sim.canSee(2, far))
        #expect(sim.canSee(0, far))
        // Commands can't target allies.
        sim.schedule(Command(player: 0, kind: .attack(units: [a], target: ally)), at: sim.tick)
        sim.step()
        #expect(sim.attackOrders[a] == nil)
        #expect(sim.winningTeam == nil)
        // Team 1 loses everything: team 0 wins.
        for d in 0..<sim.units.count where sim.teams[Int(sim.units.values[d].owner)] == 1 { sim.pendingDeaths.append(sim.units.entities[d]) }
        _ = foe
        sim.step()
        #expect(sim.winningTeam == 0)
    }
}
