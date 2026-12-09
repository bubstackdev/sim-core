import Testing
@testable import SimCore

@Suite struct EclipseTests {
    @Test func transitHasSymmetricPenumbraAndTotality() {
        let schedule = EclipseSchedule(startTick: 100, durationTicks: 40, starRadiusDegrees: 1, moonRadiusDegrees: 3)
        var sim = Simulation(archetypes: [], eclipse: schedule, seed: 3)
        for _ in 0..<105 { sim.step() }
        let ingress = schedule.phase(at: 105)
        let egress = schedule.phase(at: 135)
        #expect(sim.eclipsePhase == ingress)
        #expect(schedule.phase(at: 99).obscuration == 0)
        #expect(schedule.phase(at: 100).obscuration == 0)
        #expect(schedule.phase(at: 140).obscuration == 0)
        #expect(ingress.obscuration > 0 && ingress.obscuration < 1)
        #expect(ingress.obscuration == egress.obscuration)
        #expect(ingress.moonOffsetDegrees == -egress.moonOffsetDegrees)
        #expect(schedule.phase(at: 120).obscuration == 1)
    }

    @Test func equalProjectedDiscsAndAnnularTransit() {
        let equal = EclipseSchedule(startTick: 0, durationTicks: 40, starRadiusDegrees: 1, moonRadiusDegrees: 1)
        #expect(abs(equal.phase(at: 10).obscuration - 0.391) < 0.001)
        let annular = EclipseSchedule(startTick: 0, durationTicks: 40, starRadiusDegrees: 2, moonRadiusDegrees: 1)
        #expect(annular.phase(at: 20).obscuration == 0.25)
    }
}
