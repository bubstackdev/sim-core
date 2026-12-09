import Foundation
import Testing
@testable import SimCore

@Suite struct SpatialGridTests {
    /// Regression: entries are bucketed by centre, but matched on edge distance. A big station whose centre
    /// sat in a cell the query didn't scan was missed, and because cell edges lie on the axes (y = 0 here),
    /// a ship at y = +40 saw it while its mirror twin at y = -40 didn't: a side-of-map bias.
    @Test func bigEntriesAcrossACellEdgeAreFoundFromBothSides() {
        var grid = SpatialGrid(cellSize: 128)
        let station = SpatialGrid.Entry(id: EntityID(index: 0, generation: 0), position: SIMD2(-1120, 0), radius: 60,
                                         owner: 0, immobile: true)
        grid.rebuild([station])
        for y: Float in [40, -40] {
            let ship = SIMD2<Float>(-1100, y)
            var seen = false
            grid.query(center: ship, radius: 10) { e, _ in seen = seen || e.id == station.id }
            #expect(seen, "query from y = \(y)")
            #expect(grid.nearest(to: ship, within: 10) { _ in true }?.id == station.id, "nearest from y = \(y)")
        }
    }

    /// Deterministic scatter: a dense cluster, a sparse field, exact ties in distance, and far outliers that land
    /// outside the grid's cell box (clamped onto its edge cells).
    private func scatter() -> [SpatialGrid.Entry] {
        var rng = SimRandom(seed: 7)
        var out: [SpatialGrid.Entry] = []
        for i in 0..<600 {
            let spread: Float = i < 400 ? 300 : 3000
            let p = SIMD2(rng.unit() * 2 - 1, rng.unit() * 2 - 1) * spread
            out.append(.init(id: EntityID(index: UInt32(i), generation: UInt32(i % 3)), position: p,
                             radius: 4 + rng.unit() * 30, owner: PlayerID(i % 2), immobile: i % 7 == 0))
        }
        // Ties: four entries at the same distance from the origin.
        for (k, p) in [SIMD2<Float>(50, 0), SIMD2(-50, 0), SIMD2(0, 50), SIMD2(0, -50)].enumerated() {
            out.append(.init(id: EntityID(index: UInt32(600 + k), generation: 0), position: p, radius: 5, owner: 0))
        }
        // Outliers far beyond the box cap.
        out.append(.init(id: EntityID(index: 700, generation: 0), position: SIMD2(200_000, 5), radius: 10, owner: 1))
        out.append(.init(id: EntityID(index: 701, generation: 0), position: SIMD2(-3, -180_000), radius: 10, owner: 1))
        return out
    }

    /// What `query` must return: every entry within reach, ordered by (centre distance, id).
    private func bruteForce(_ entries: [SpatialGrid.Entry], center: SIMD2<Float>, radius: Float,
                            where include: (SpatialGrid.Entry) -> Bool = { _ in true }) -> [EntityID] {
        entries.compactMap { e -> (EntityID, Float)? in
            let d = SimMath.length(e.position - center)
            return d - e.radius <= radius && include(e) ? (e.id, d) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        .map(\.0)
    }

    private let probes: [(SIMD2<Float>, Float)] = [
        (.zero, 50), (.zero, 400), (SIMD2(120, -80), 25), (SIMD2(-2900, 2900), 600), (SIMD2(199_990, 0), 30),
        (SIMD2(0, -179_995), 20), (SIMD2(5000, 5000), 10), (SIMD2(-128, 128), 128),
    ]

    @Test func queryMatchesBruteForceOrder() {
        let entries = scatter()
        var grid = SpatialGrid(cellSize: 128)
        grid.rebuild(entries)
        for (center, radius) in probes {
            var got: [EntityID] = []
            grid.query(center: center, radius: radius) { e, _ in got.append(e.id) }
            #expect(got == bruteForce(entries, center: center, radius: radius), "query at \(center) r \(radius)")

            var immobile: [EntityID] = []
            grid.query(center: center, radius: radius, where: { $0.immobile }) { e, _ in immobile.append(e.id) }
            #expect(immobile == bruteForce(entries, center: center, radius: radius, where: { $0.immobile }))

            var unordered: [EntityID] = []
            grid.queryUnordered(center: center, radius: radius) { e, _ in unordered.append(e.id) }
            #expect(unordered.sorted() == got.sorted(), "unordered at \(center) r \(radius)")

            var ships: [EntityID] = []
            grid.queryUnordered(center: center, radius: radius, mobileOnly: true) { e, _ in ships.append(e.id) }
            #expect(ships.sorted() == bruteForce(entries, center: center, radius: radius, where: { !$0.immobile }).sorted())

            let nearest = entries.filter { SimMath.length($0.position - center) - $0.radius <= radius }
                .min { a, b in
                    let ea = SimMath.length(a.position - center) - a.radius, eb = SimMath.length(b.position - center) - b.radius
                    if ea != eb { return ea < eb }
                    let da = SimMath.length(a.position - center), db = SimMath.length(b.position - center)
                    return da != db ? da < db : a.id < b.id
                }
            #expect(grid.nearest(to: center, within: radius) { _ in true }?.id == nearest?.id, "nearest at \(center)")
        }
    }

    /// The saved form is the old one (cell-keyed buckets), and a decoded grid answers exactly like the original.
    @Test func codableRoundTripKeepsQueries() throws {
        var grid = SpatialGrid(cellSize: 128)
        grid.rebuild(scatter())
        let data = try PropertyListEncoder().encode(grid)
        let decoded = try PropertyListDecoder().decode(SpatialGrid.self, from: data)
        for (center, radius) in probes {
            var a: [EntityID] = [], b: [EntityID] = []
            grid.query(center: center, radius: radius) { e, _ in a.append(e.id) }
            decoded.query(center: center, radius: radius) { e, _ in b.append(e.id) }
            #expect(a == b)
        }
    }
}
