import Testing
@testable import SimCore

private let gun = WeaponArchetype(delivery: .beam, damage: 20, range: 100, cooldown: 1)
private let longGun = WeaponArchetype(delivery: .beam, damage: 20, range: 300, cooldown: 1)
private let pointDefence = WeaponArchetype(delivery: .beam, damage: 2, range: 40, cooldown: 1)

private let archetypes: [UnitArchetype] = {
    var list = [
        // 0: fast frigate
        UnitArchetype(maxSpeed: 80, acceleration: 80, turnRate: 4, radius: 6, hull: 400, shields: 0, sensorRange: 400,
                      weapons: [0], visualID: 0),
        // 1: slow cruiser
        UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 2, radius: 12, hull: 800, shields: 0, sensorRange: 400,
                      weapons: [0], visualID: 1),
        // 2: capital: a long gun and point defence; stands off by class
        UnitArchetype(maxSpeed: 30, acceleration: 30, turnRate: 2, radius: 14, hull: 5000, shields: 0, sensorRange: 600,
                      weapons: [1, 2], visualID: 2),
        // 3: unarmed target (mobile)
        UnitArchetype(maxSpeed: 0, acceleration: 0, turnRate: 0, radius: 6, hull: 100_000, shields: 0, visualID: 3),
    ]
    list[2].defaultEngagement = .standoff
    return list
}()

private func world(_ zones: [NebulaZone] = []) -> Simulation {
    Simulation(archetypes: archetypes, weapons: [gun, longGun, pointDefence], mapSize: SIMD2(3000, 3000), nebulae: zones, seed: 9)
}

private func run(_ sim: inout Simulation, seconds: Float, each: (Simulation) -> Void = { _ in }) {
    for _ in 0..<Int(seconds * Float(Simulation.ticksPerSecond)) { sim.step(); each(sim) }
}

private func order(_ sim: inout Simulation, _ kind: CommandKind) {
    sim.schedule(Command(player: 0, kind: kind), at: sim.tick)
    sim.step()
}

@Suite struct FormationTests {
    @Test func lineAbreastFormsSideBySideFacingTheWayOfTravel() {
        var sim = world()
        let ships = (0..<5).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 20 - 40, Float($0 % 2) * 30)) }
        order(&sim, .setFormation(units: ships, formation: .line))
        order(&sim, .move(units: ships, target: SIMD2(0, 600)))
        run(&sim, seconds: 20)
        let positions = ships.map { sim.transforms[$0]!.position }
        // All on one row across the direction of travel (+y), spaced apart, facing +y.
        for p in positions { #expect(abs(p.y - 600) < 3) }
        let xs = positions.map(\.x).sorted()
        for (a, b) in zip(xs, xs.dropFirst()) { #expect(b - a > 12) }
        for id in ships { #expect(abs(SimMath.wrapAngle(sim.transforms[id]!.heading - .pi / 2)) < 0.1) }
        for id in ships { #expect(sim.moveOrders[id] == nil) }
    }

    @Test func formationMovesArriveTogether() {
        var sim = world()
        let fast = (0..<3).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 20, 0)) }
        let slow = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(-30, 0))
        let group = fast + [slow]
        order(&sim, .setFormation(units: group, formation: .wedge))
        order(&sim, .move(units: group, target: SIMD2(900, 0)))
        var arrived: [EntityID: UInt64] = [:]
        run(&sim, seconds: 50) { s in
            for id in group where arrived[id] == nil && s.moveOrders[id].map({ $0.arrived }) ?? true { arrived[id] = s.tick }
        }
        #expect(arrived.count == 4)
        let spread = arrived.values.max()! - arrived.values.min()!
        #expect(spread < 3 * UInt64(Simulation.ticksPerSecond)) // within 3 s of each other, not 20 s apart
    }

    @Test func keepShapeLetsEachShipFlyAtItsOwnSpeed() {
        var sim = world()
        let fast = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 0))
        let slow = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(0, 40))
        order(&sim, .move(units: [fast, slow], target: SIMD2(900, 20)))
        #expect(sim.moveOrders[fast]?.speedCap == nil)
        run(&sim, seconds: 15)
        #expect(sim.transforms[fast]!.position.x > sim.transforms[slow]!.position.x + 300)
    }

    @Test func anOrderToPartOfTheGroupBreaksItOff() {
        var sim = world()
        let ships = (0..<3).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 20, 0)) }
        let slow = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(-30, 0))
        order(&sim, .setFormation(units: ships + [slow], formation: .line))
        order(&sim, .move(units: ships + [slow], target: SIMD2(900, 0)))
        #expect(sim.moveOrders[ships[0]]?.speedCap ?? 99 < 40)
        order(&sim, .move(units: [ships[0]], target: SIMD2(0, 900)))
        #expect(sim.moveOrders[ships[0]]?.speedCap == nil)
        #expect(sim.moveOrders[ships[1]]?.speedCap != nil)
    }

    @Test func formationSettingSticksAndMixedGroupsUseTheMostCommon() {
        var sim = world()
        let ships = (0..<4).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 20, 0)) }
        order(&sim, .setFormation(units: Array(ships.prefix(3)), formation: .column))
        #expect(sim.formation(of: ships[0]) == .column)
        #expect(sim.formation(of: ships[3]) == .keepShape)
        #expect(sim.groupFormation(ships) == .column)
    }

    @Test func boxPutsTheBiggestShipInTheMiddle() {
        var sim = world()
        var group = (0..<8).map { sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(Float($0) * 25, 0)) }
        let big = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(300, 0))
        group.append(big)
        order(&sim, .setFormation(units: group, formation: .box))
        order(&sim, .move(units: group, target: SIMD2(0, 500)))
        #expect(SimMath.length(sim.moveOrders[big]!.target - SIMD2(0, 500)) < 1)
    }
}

@Suite struct RoutingTests {
    @Test func chartedTerrainBlocksPlacementAndRoutesMoveOrdersFromBothSides() throws {
        for direction: Float in [1, -1] {
            let obstacle = TerrainObstacle(position: .zero, radius: 145)
            var sim = Simulation(archetypes: archetypes, weapons: [gun, longGun, pointDefence],
                                 mapSize: SIMD2(1400, 900), terrain: [obstacle], seed: 9)
            let heading: Float = direction > 0 ? 0 : .pi
            let ship = sim.spawnUnit(archetype: 1, owner: 0, position: SIMD2(-360 * direction, 95), heading: heading)
            let target = SIMD2<Float>(360 * direction, 95)
            #expect(!sim.canPlace(1, at: .zero))
            #expect(sim.canPlace(1, at: SIMD2(0, 215)))
            order(&sim, .move(units: [ship], target: target))
            var clearance: Float = .infinity
            run(&sim, seconds: 36) { world in
                clearance = min(clearance, SimMath.length(world.transforms[ship]!.position) - 157)
            }
            #expect(clearance >= 0)
            #expect(SimMath.length(sim.transforms[ship]!.position - target) < 2)

            order(&sim, .move(units: [ship], target: .zero))
            let destination = try #require(sim.moveOrders[ship]?.target)
            #expect(SimMath.length(destination) > 157)
            run(&sim, seconds: 15)
            #expect(SimMath.length(sim.transforms[ship]!.position - destination) < 2)
        }
    }

    @Test func movesGoRoundRadiationRatherThanThrough() {
        let radiation = NebulaZone(center: SIMD2(0, 0), radius: 150, hullDamage: 6)
        var sim = world([radiation])
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(-500, 0))
        order(&sim, .move(units: [ship], target: SIMD2(500, 0)))
        #expect(!(sim.moveOrders[ship]?.via.isEmpty ?? true))
        var entered = false
        run(&sim, seconds: 25) { s in if radiation.contains(s.transforms[ship]!.position) { entered = true } }
        #expect(!entered)
        #expect(SimMath.length(sim.transforms[ship]!.position - SIMD2(500, 0)) < 5)
    }

    @Test func anOrderIntoAZoneGoesStraightIn() {
        let belt = NebulaZone(center: SIMD2(-200, 0), radius: 60, end: SIMD2(200, 0), speedMultiplier: 0.5)
        var sim = world([belt])
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, -400))
        order(&sim, .move(units: [ship], target: SIMD2(0, 0)))
        #expect(sim.moveOrders[ship]?.via.isEmpty == true)
    }

    @Test func aThinSlowBeltIsCrossedWhenGoingRoundCostsMore() {
        // A long, thin belt at 85% speed: crossing loses little; going round its ends is far longer.
        let belt = NebulaZone(center: SIMD2(-1200, 0), radius: 20, end: SIMD2(1200, 0), speedMultiplier: 0.85)
        var sim = world([belt])
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, -300))
        order(&sim, .move(units: [ship], target: SIMD2(0, 300)))
        #expect(sim.moveOrders[ship]?.via.isEmpty == true)
    }

    @Test func capsuleOverlapMatchesSampling() {
        let zone = NebulaZone(center: SIMD2(-100, 20), radius: 40, end: SIMD2(150, -30))
        let segments: [(SIMD2<Float>, SIMD2<Float>)] = [
            (SIMD2(-300, 0), SIMD2(300, 0)), (SIMD2(0, -200), SIMD2(10, 200)), (SIMD2(-200, 200), SIMD2(250, -150)),
            (SIMD2(-300, 300), SIMD2(300, 300)), (SIMD2(-110, 25), SIMD2(-90, 15)),
        ]
        for (p, q) in segments {
            let samples = 4000
            let inside = (0...samples).filter { zone.distance(to: p + (q - p) * (Float($0) / Float(samples))) <= zone.radius }.count
            let sampled = Float(inside) / Float(samples)
            let exact = zone.overlap(p, q, grow: 0).map { $0.1 - $0.0 } ?? 0
            #expect(abs(sampled - exact) < 0.005, "\(p)→\(q): sampled \(sampled), exact \(exact)")
        }
    }
}

@Suite struct EngagementTests {
    @Test func capitalsStandOffAtTheirLongestRange() {
        var sim = world()
        let capital = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(-800, 0))
        let target = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(0, 0))
        #expect(sim.engagement(of: capital) == .standoff)
        order(&sim, .attack(units: [capital], target: target))
        run(&sim, seconds: 40)
        let distance = SimMath.length(sim.transforms[capital]!.position)
        #expect(distance > 200 && distance < 300) // ~0.85 × 300, not point-defence range (40)
    }

    @Test func closeStanceClosesInsideEveryWeapon() {
        var sim = world()
        let capital = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(-800, 0))
        let target = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(0, 0))
        order(&sim, .setEngagement(units: [capital], engagement: .close))
        order(&sim, .attack(units: [capital], target: target))
        run(&sim, seconds: 40)
        #expect(SimMath.length(sim.transforms[capital]!.position) < 60)
    }

    @Test func standoffBacksOffWhenTheTargetIsClose() {
        var sim = world()
        let capital = sim.spawnUnit(archetype: 2, owner: 0, position: SIMD2(-60, 0))
        let target = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(0, 0))
        order(&sim, .attack(units: [capital], target: target))
        run(&sim, seconds: 30)
        #expect(SimMath.length(sim.transforms[capital]!.position) > 180)
    }

    @Test func holdDoesNotChaseOnAttackMoveButADirectOrderStillCloses() {
        var sim = world()
        let ship = sim.spawnUnit(archetype: 0, owner: 0, position: SIMD2(0, 0))
        // Off to the side: inside attack-move's look-out (100 × 1.4) but out of weapon range.
        let target = sim.spawnUnit(archetype: 3, owner: 1, position: SIMD2(0, 130))
        order(&sim, .setEngagement(units: [ship], engagement: .hold))
        order(&sim, .attackMove(units: [ship], target: SIMD2(0, -10)))
        run(&sim, seconds: 10)
        #expect(SimMath.length(sim.transforms[ship]!.position - SIMD2(0, -10)) < 8) // went where told, no chase
        order(&sim, .attack(units: [ship], target: target))
        run(&sim, seconds: 10)
        #expect(SimMath.length(sim.transforms[ship]!.position - SIMD2(0, 130)) < 100)
    }
}
