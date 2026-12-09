# SimCore

SimCore is a deterministic, fixed-step Swift simulation library for space strategy games. It includes entity state, fleet movement and formations, combat and projectiles, sensors and fog of war, and economy and construction.

The host defines unit and weapon archetypes, schedules commands, advances the simulation, and reads unit state and events. SimCore has no external package dependencies.

## Integration

Add this repository as a Swift package dependency and link the `SimCore` library product. The package targets macOS 27 and requires Swift 6.2 or later.

```swift
import SimCore

let frigate = UnitArchetype(
    maxSpeed: 50, acceleration: 25, turnRate: 1.5, radius: 8,
    hull: 400, shields: 300, visualID: 0
)
var simulation = Simulation(archetypes: [frigate], seed: 42)
let ship = simulation.spawnUnit(archetype: 0, owner: 0, position: .zero)
simulation.schedule(
    Command(player: 0, kind: .move(units: [ship], target: SIMD2(100, 50))),
    at: simulation.tick
)
for _ in 0..<Simulation.ticksPerSecond {
    simulation.step()
}
```

Advance at `Simulation.ticksPerSecond` independently of presentation frame rate. Use the same seed, starting state, and command order when checking deterministic runs with `stateHash()`.

## Development

Run `swift test` to exercise the simulation. Use a release build for performance measurements.

[MIT License](LICENSE)
