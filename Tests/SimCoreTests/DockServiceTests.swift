import Testing
@testable import SimCore

@Suite struct DockServiceTests {
    private func world() -> (Simulation, EntityID, EntityID) {
        var yard = UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 26, hull: 5000, shields: 0,
                                 visualID: 0, isStructure: true)
        yard.repairDock = true
        let ship = UnitArchetype(maxSpeed: 40, acceleration: 20, turnRate: 3, radius: 12, hull: 1000, shields: 0,
                                 visualID: 1, repairRate: 0)
        var sim = Simulation(archetypes: [yard, ship], weapons: [], seed: 4)
        let dock = sim.spawnUnit(archetype: 0, owner: 0, position: .zero)
        let distance = Simulation.serviceDistance(yardRadius: 26, shipRadius: 12)
        let unit = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(distance, 0))
        sim.units.withValue(unit) { u in
            u.hull = 525
            u.subsystems[Subsystem.engines.rawValue] = 0.44
        }
        return (sim, dock, unit)
    }

    @Test func parkedShipsRepairAfterQuietPeriodAndRestartTheDamagedBank() {
        var (sim, dock, unit) = world()
        for _ in 0..<77 { sim.step() }
        #expect(sim.units[unit]?.hull == 525)
        var pulses = 0
        var restarts = 0
        for _ in 0..<160 {
            sim.step()
            for event in sim.events {
                if case let .dockServiced(id, source, _) = event, id == unit, source == dock { pulses += 1 }
                if case .enginesRestored(unit) = event { restarts += 1 }
            }
        }
        #expect(pulses > 0)
        #expect(restarts == 1)
        #expect((sim.units[unit]?.hull ?? 0) > 750)
        #expect(sim.units[unit]?.subsystems[Subsystem.engines.rawValue] == 1)
    }

    @Test func movingAndOutOfRangeShipsDoNotReceiveService() {
        var (sim, _, unit) = world()
        sim.schedule(Command(player: 0, kind: .move(units: [unit], target: SIMD2(115, 0))), at: sim.tick)
        for _ in 0..<190 { sim.step() }
        #expect(sim.units[unit]?.hull == 525)
        #expect(sim.units[unit]?.subsystems[Subsystem.engines.rawValue] == 0.44)
    }
}
