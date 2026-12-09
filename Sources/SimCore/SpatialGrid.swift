/// Uniform grid for range queries, rebuilt every tick.
///
/// Deterministic: entries keep the units store's dense order within a cell, sorted queries return results by
/// (distance, entity id), and unordered ones visit in a fixed layout order, so no hashing order leaks into the sim.
///
/// Ships and structures sit in separate layers. A query scans each layer only as far beyond its radius as that
/// layer's largest entry: structures are far bigger than ships, and widening every ship query by the biggest
/// station's radius made each one scan several times the cells it needed.
struct SpatialGrid: Sendable, Codable {
    struct Entry: Sendable, Codable {
        var id: EntityID
        var position: SIMD2<Float>
        var radius: Float
        var owner: PlayerID
        var immobile: Bool = false
    }

    /// One layer: entries sorted by cell (row-major over the layer's cell box), in dense order within a cell, so a
    /// row of cells is one contiguous run. `cellStart[c]..<cellStart[c + 1]` is cell `c`.
    private struct Layer: Sendable {
        var entries: [Entry] = []
        var cellStart: [Int32] = [0]
        /// The cell box. Entries outside it are clamped onto its edge cells, which queries clamp to the same way,
        /// so every candidate is still scanned (results are distance-filtered, so the layout never changes them).
        var originX: Int32 = 0, originY: Int32 = 0, width: Int32 = 0, height: Int32 = 0
        /// Largest entry radius in this layer. Entries are bucketed by centre but matched on edge distance, so
        /// queries scan this much further: otherwise a big station whose centre sat in the next cell was
        /// invisible, and since cell edges lie on the map's axes, only to players on one side of them.
        var maxRadius: Float = 0
    }

    let cellSize: Float
    private var mobile = Layer()
    private var fixed = Layer()
    /// Largest entry radius this tick, over both layers.
    var maxRadius: Float { max(mobile.maxRadius, fixed.maxRadius) }
    /// Box size cap per axis (cells). Positions are bounded by the map, so this only guards against outliers.
    private static let maxSpan: Int32 = 512

    init(cellSize: Float) { self.cellSize = cellSize }

    private func cell(_ p: SIMD2<Float>) -> (Int32, Int32) {
        (Self.clampToInt32((p.x / cellSize).rounded(.down)), Self.clampToInt32((p.y / cellSize).rounded(.down)))
    }

    private static func clampToInt32(_ v: Float) -> Int32 {
        Int32(max(-1_000_000, min(1_000_000, v)))
    }

    private static func key(_ x: Int32, _ y: Int32) -> Int64 {
        Int64(x) << 32 | Int64(UInt32(bitPattern: y))
    }

    mutating func rebuild(_ newEntries: [Entry]) {
        mobile = layer(newEntries.filter { !$0.immobile })
        fixed = layer(newEntries.filter { $0.immobile })
    }

    private func layer(_ items: [Entry]) -> Layer {
        var l = Layer()
        guard !items.isEmpty else { return l }
        var minX = Int32.max, minY = Int32.max, maxX = Int32.min, maxY = Int32.min
        var cells: [(Int32, Int32)] = []
        cells.reserveCapacity(items.count)
        for e in items {
            l.maxRadius = max(l.maxRadius, e.radius)
            let c = cell(e.position)
            cells.append(c)
            minX = min(minX, c.0); maxX = max(maxX, c.0)
            minY = min(minY, c.1); maxY = max(maxY, c.1)
        }
        l.originX = minX
        l.originY = minY
        l.width = min(maxX - minX + 1, Self.maxSpan)
        l.height = min(maxY - minY + 1, Self.maxSpan)
        let count = Int(l.width * l.height)
        // Counting sort by cell: stable, so dense order is kept within each cell.
        var starts = [Int32](repeating: 0, count: count + 1)
        var slots = [Int32](repeating: 0, count: items.count)
        for (i, c) in cells.enumerated() {
            let cx = min(max(c.0 - l.originX, 0), l.width - 1), cy = min(max(c.1 - l.originY, 0), l.height - 1)
            let slot = cy * l.width + cx
            slots[i] = slot
            starts[Int(slot) + 1] += 1
        }
        for c in 0..<count { starts[c + 1] += starts[c] }
        var next = starts
        var sorted = items
        for (i, e) in items.enumerated() {
            let slot = Int(slots[i])
            sorted[Int(next[slot])] = e
            next[slot] += 1
        }
        l.entries = sorted
        l.cellStart = starts
        return l
    }

    /// Calls `body` with each contiguous run of a layer's entries in the cells within `radius` (plus the layer's
    /// largest entry radius) of `center`, in row order (y, then x).
    @inline(__always)
    private func forEachRun(_ l: Layer, around center: SIMD2<Float>, radius: Float, _ body: (Range<Int>) -> Void) {
        guard l.width > 0 else { return }
        let reach = radius + l.maxRadius
        let lo = cell(center - SIMD2(repeating: reach))
        let hi = cell(center + SIMD2(repeating: reach))
        let x0 = min(max(lo.0 - l.originX, 0), l.width - 1), x1 = min(max(hi.0 - l.originX, 0), l.width - 1)
        let y0 = min(max(lo.1 - l.originY, 0), l.height - 1), y1 = min(max(hi.1 - l.originY, 0), l.height - 1)
        guard x0 <= x1, y0 <= y1 else { return }
        var y = y0
        while y <= y1 {
            let row = y * l.width
            body(Int(l.cellStart[Int(row + x0)])..<Int(l.cellStart[Int(row + x1) + 1]))
            y += 1
        }
    }

    private struct Hit {
        var key: UInt64     // distance bits (distance >= 0, so they order as the float does), then entity index
        var entry: Int32    // index into mobile entries, or mobile count + index into fixed entries
    }

    /// Visits every entry whose circle intersects the query circle and passes `include`, ordered by (centre distance,
    /// entity id). Filtering here, before the sort, is the same as skipping entries in `visit`, only cheaper.
    @inline(__always)
    func query(center: SIMD2<Float>, radius: Float, where include: (Entry) -> Bool = { _ in true },
               _ visit: (Entry, _ distance: Float) -> Void) {
        var candidates = 0
        forEachRun(mobile, around: center, radius: radius) { candidates += $0.count }
        forEachRun(fixed, around: center, radius: radius) { candidates += $0.count }
        guard candidates > 0 else { return }
        let fixedBase = mobile.entries.count
        mobile.entries.withUnsafeBufferPointer { moving in
            fixed.entries.withUnsafeBufferPointer { still in
                withUnsafeTemporaryAllocation(of: Hit.self, capacity: candidates) { hits in
                    var n = 0
                    forEachRun(mobile, around: center, radius: radius) {
                        Self.gather(moving, $0, base: 0, center: center, radius: radius, include, into: hits, count: &n)
                    }
                    forEachRun(fixed, around: center, radius: radius) {
                        Self.gather(still, $0, base: fixedBase, center: center, radius: radius, include, into: hits, count: &n)
                    }
                    let found = UnsafeMutableBufferPointer(rebasing: hits[0..<n])
                    Self.sort(found)
                    for h in found {
                        let i = Int(h.entry)
                        let e = i < fixedBase ? moving[i] : still[i - fixedBase]
                        visit(e, Float(bitPattern: UInt32(truncatingIfNeeded: h.key >> 32)))
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func gather(_ all: UnsafeBufferPointer<Entry>, _ run: Range<Int>, base: Int, center: SIMD2<Float>,
                               radius: Float, _ include: (Entry) -> Bool, into hits: UnsafeMutableBufferPointer<Hit>,
                               count n: inout Int) {
        for i in run {
            let e = all[i]
            let d = SimMath.length(e.position - center)
            if d - e.radius <= radius, include(e) {
                // Live entities have distinct indices, so (distance, index) orders exactly as (distance, id).
                hits[n] = Hit(key: UInt64(d.bitPattern) << 32 | UInt64(e.id.index), entry: Int32(base + i))
                n += 1
            }
        }
    }

    /// Every entry whose circle intersects the query circle, in no meaningful order (but a deterministic one): ships
    /// first, then structures unless `mobileOnly`. For callers whose result doesn't depend on order, or that break
    /// ties themselves: no sort.
    @inline(__always)
    func queryUnordered(center: SIMD2<Float>, radius: Float, mobileOnly: Bool = false,
                        _ visit: (Entry, _ distance: Float) -> Void) {
        scan(mobile, center: center, radius: radius, visit)
        if !mobileOnly { scan(fixed, center: center, radius: radius, visit) }
    }

    @inline(__always)
    private func scan(_ l: Layer, center: SIMD2<Float>, radius: Float, _ visit: (Entry, _ distance: Float) -> Void) {
        l.entries.withUnsafeBufferPointer { all in
            forEachRun(l, around: center, radius: radius) { run in
                for i in run {
                    let e = all[i]
                    let d = SimMath.length(e.position - center)
                    if d - e.radius <= radius { visit(e, d) }
                }
            }
        }
    }

    /// In-place sort of distinct keys: insertion sort for short runs, quicksort above. Keys are unique, so any correct
    /// sort gives the same order (unlike the standard library's, this one doesn't allocate).
    private static func sort(_ a: UnsafeMutableBufferPointer<Hit>) {
        var lo = 0, hi = a.count - 1
        while hi - lo > 16 {
            // Median of three as the pivot.
            let mid = lo + (hi - lo) / 2
            if a[mid].key < a[lo].key { a.swapAt(mid, lo) }
            if a[hi].key < a[lo].key { a.swapAt(hi, lo) }
            if a[hi].key < a[mid].key { a.swapAt(hi, mid) }
            let pivot = a[mid].key
            var i = lo, j = hi
            while i <= j {
                while a[i].key < pivot { i += 1 }
                while a[j].key > pivot { j -= 1 }
                if i <= j { a.swapAt(i, j); i += 1; j -= 1 }
            }
            // Recurse into the smaller side, loop on the larger: bounded stack depth.
            if j - lo < hi - i {
                if lo < j { sort(UnsafeMutableBufferPointer(rebasing: a[lo...j])) }
                lo = i
            } else {
                if i < hi { sort(UnsafeMutableBufferPointer(rebasing: a[i...hi])) }
                hi = j
            }
        }
        guard hi > lo else { return }
        for i in (lo + 1)...hi {
            let x = a[i]
            var j = i - 1
            while j >= lo, a[j].key > x.key {
                a[j + 1] = a[j]
                j -= 1
            }
            a[j + 1] = x
        }
    }

    /// Nearest entry (edge distance) within `radius` that passes `filter`. Ties break on centre
    /// distance, then entity id, so the result never depends on scan order. Allocation-free:
    /// this is the hottest query in the sim (target acquisition, per weapon mount, per tick).
    ///
    /// Always inlined, like the other queries: callers' filters (weapon targeting) read the simulation through a
    /// captured `self`, and only once inlined does the optimizer stop copying the whole simulation per call.
    @inline(__always)
    func nearest(to center: SIMD2<Float>, within radius: Float,
                 where filter: (Entry) -> Bool) -> Entry? {
        var best: Entry?
        var bestEdge = Float.infinity, bestDistance = Float.infinity
        nearest(in: mobile, to: center, within: radius, filter, &best, &bestEdge, &bestDistance)
        nearest(in: fixed, to: center, within: radius, filter, &best, &bestEdge, &bestDistance)
        return best
    }

    @inline(__always)
    private func nearest(in l: Layer, to center: SIMD2<Float>, within radius: Float, _ filter: (Entry) -> Bool,
                         _ best: inout Entry?, _ bestEdge: inout Float, _ bestDistance: inout Float) {
        l.entries.withUnsafeBufferPointer { all in
            forEachRun(l, around: center, radius: radius) { run in
                for i in run {
                    let e = all[i]
                    let d = SimMath.length(e.position - center)
                    let edge = d - e.radius
                    guard edge <= radius else { continue }
                    let better = edge < bestEdge
                        || (edge == bestEdge && (d < bestDistance || (d == bestDistance && e.id < best!.id)))
                    guard better, filter(e) else { continue }
                    best = e
                    bestEdge = edge
                    bestDistance = d
                }
            }
        }
    }

    // MARK: Codable — the saved form is unchanged: cell size, entries bucketed by cell key, and the largest radius.

    private enum CodingKeys: String, CodingKey { case cellSize, cells, maxRadius }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cellSize = try c.decode(Float.self, forKey: .cellSize)
        let cells = try c.decode([Int64: [Entry]].self, forKey: .cells)
        // Rebuild keeps dense order within a cell; across cells, order doesn't affect any query.
        rebuild(cells.keys.sorted().flatMap { cells[$0]! })
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cellSize, forKey: .cellSize)
        var cells: [Int64: [Entry]] = [:]
        for e in mobile.entries + fixed.entries {
            let (x, y) = cell(e.position)
            cells[Self.key(x, y), default: []].append(e)
        }
        try c.encode(cells, forKey: .cells)
        try c.encode(maxRadius, forKey: .maxRadius)
    }
}
