/// Generational entity handle. `index` is recycled; `generation` invalidates stale handles.
public struct EntityID: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let index: UInt32
    public let generation: UInt32

    public init(index: UInt32, generation: UInt32) {
        self.index = index
        self.generation = generation
    }

    public static func < (a: EntityID, b: EntityID) -> Bool {
        a.index != b.index ? a.index < b.index : a.generation < b.generation
    }

    public var description: String { "e\(index).\(generation)" }
}

/// Allocates and recycles entity ids deterministically (LIFO free list).
public struct EntityAllocator: Sendable, Codable {
    private var generations: [UInt32] = []
    private var alive: [Bool] = []
    private var freeList: [UInt32] = []

    public init() {}

    public mutating func create() -> EntityID {
        if let index = freeList.popLast() {
            alive[Int(index)] = true
            return EntityID(index: index, generation: generations[Int(index)])
        }
        let index = UInt32(generations.count)
        generations.append(0)
        alive.append(true)
        return EntityID(index: index, generation: 0)
    }

    public mutating func destroy(_ id: EntityID) {
        guard isAlive(id) else { return }
        let i = Int(id.index)
        alive[i] = false
        generations[i] &+= 1
        freeList.append(id.index)
    }

    public func isAlive(_ id: EntityID) -> Bool {
        let i = Int(id.index)
        return i < generations.count && alive[i] && generations[i] == id.generation
    }

    public var capacity: Int { generations.count }
}

/// Sparse-set component storage: O(1) insert/remove/lookup, dense arrays for iteration.
/// Iteration order depends only on the sequence of operations, which keeps the sim deterministic.
public struct ComponentStore<T>: Sendable, Codable where T: Sendable & Codable {
    private var sparse: [Int32] = []
    public private(set) var entities: [EntityID] = []
    public private(set) var values: [T] = []

    public init() {}

    public var count: Int { values.count }

    public func has(_ id: EntityID) -> Bool { denseIndex(id) != nil }

    public func denseIndex(_ id: EntityID) -> Int? {
        let i = Int(id.index)
        guard i < sparse.count else { return nil }
        let d = Int(sparse[i])
        guard d >= 0, entities[d] == id else { return nil }
        return d
    }

    public subscript(id: EntityID) -> T? {
        get { denseIndex(id).map { values[$0] } }
        set {
            if let newValue { set(id, newValue) } else { remove(id) }
        }
    }

    public mutating func set(_ id: EntityID, _ value: T) {
        if let d = denseIndex(id) {
            values[d] = value
            return
        }
        let i = Int(id.index)
        if i >= sparse.count {
            sparse.append(contentsOf: repeatElement(-1, count: i - sparse.count + 1))
        }
        sparse[i] = Int32(values.count)
        entities.append(id)
        values.append(value)
    }

    public mutating func remove(_ id: EntityID) {
        guard let d = denseIndex(id) else { return }
        let last = values.count - 1
        if d != last {
            entities[d] = entities[last]
            values[d] = values[last]
            sparse[Int(entities[d].index)] = Int32(d)
        }
        entities.removeLast()
        values.removeLast()
        sparse[Int(id.index)] = -1
    }

    /// Mutate a value in place by dense index (for system loops).
    public mutating func withValue<R>(at dense: Int, _ body: (inout T) -> R) -> R {
        body(&values[dense])
    }

    /// Mutate the value for `id` in place if present; does nothing otherwise.
    public mutating func withValue(_ id: EntityID, _ body: (inout T) -> Void) {
        guard let d = denseIndex(id) else { return }
        body(&values[d])
    }
}
