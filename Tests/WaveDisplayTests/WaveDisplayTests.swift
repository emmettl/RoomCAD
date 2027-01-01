import AcousticCore
import Foundation
import Testing
import simd

@testable import WaveDisplay

@Suite("The wave shown in the 3D view")
struct WaveDisplayTests {
    static func settings(_ id: String) throws -> RoomResponseSettings {
        let preset = try #require(RoomPresets.all.first { $0.id == id })
        let blank = RoomResponseSettings(
            room: ShoeboxRoom(size: [5, 4, 3], material: .rigid),
            source: RoomPoint(name: "Source", position: [1, 1, 1]),
            receivers: [RoomPoint(name: "Listener", position: [3, 3, 1.2])])
        return preset.applied(to: blank)
    }

    @Test("Every preset gets a grid of about the same size, and enough frames to cross the room")
    func plans() throws {
        for preset in RoomPresets.all {
            let settings = try Self.settings(preset.id)
            let plan = try WavePlan(settings)
            let count = plan.cells.x * plan.cells.y * plan.cells.z
            #expect((480_000...620_000).contains(count), "\(preset.id): \(count) cells")
            #expect(plan.frameCount <= 200, "\(preset.id): \(plan.frameCount) frames")
            #expect(plan.duration >= 1.2 * simd_length(settings.room.size) / plan.soundSpeed)
            // The longest stable step, and a frame spacing well inside the pulse.
            let inverse = (1 / (plan.spacing * plan.spacing)).sum().squareRoot()
            let courant = plan.soundSpeed * plan.timeStep * inverse
            #expect(courant <= 0.9501 && courant > 0.94, "\(preset.id): \(courant)")
            #expect(plan.frameInterval <= plan.pulseWidth / 2.4)
        }
    }

    @Test("A long corridor is still crossed, and a vast room keeps its walls' absorption")
    func extremes() throws {
        var settings = try Self.settings("living-room")
        settings.room.size = [40, 1.5, 2.2]
        settings.source.position = [1, 0.7, 1.2]
        settings.receivers = [RoomPoint(name: "Far end", position: [39, 0.8, 1.2])]
        let corridor = try WavePlan(settings)
        #expect(corridor.duration >= 40 / corridor.soundSpeed)
        #expect(corridor.frameCount <= WavePlan.mostFrames)
        settings.room.size = [95, 95, 60]
        let vast = try WavePlan(settings)
        #expect(vast.solver.impedanceBands == [0])
    }

    /// A box, a floor plan and a hall made of pieces.
    @Test(
        "The pulse reaches the listener when distance over the speed of sound says",
        arguments: ["living-room", "l-shaped-living-room", "shoebox-concert-hall", "raked-auditorium"])
    func firstArrival(_ id: String) throws {
        var settings = try Self.settings(id)
        // In the L-shaped room the listener is round a corner; this one is in sight of the source.
        if id == "l-shaped-living-room" {
            settings.receivers = [
                RoomPoint(name: "In sight", position: settings.source.position + [-1.6, 0.4, 0.2])
            ]
        }
        let recording = try #require(try WaveRecorder.record(settings, cellBudget: 120_000, engine: .cpu))
        let plan = recording.plan
        let trace = recording.traces[0]
        let due = recording.firstArrival(0)
        let near = trace.pressure.indices.filter {
            abs(recording.traceTime($0) - due) < 1.2 * plan.pulseWidth
        }
        let peak = try #require(near.max { trace.pressure[$0] < trace.pressure[$1] })
        #expect(
            abs(recording.traceTime(peak) - due) < 0.3 * plan.pulseWidth,
            "due \(due * 1000) ms, seen \(recording.traceTime(peak) * 1000) ms")
        // Nothing arrives early.
        let early = trace.pressure.indices.filter { recording.traceTime($0) < due - 3 * plan.pulseWidth }
        let earliest = early.map { abs(trace.pressure[$0]) }.max() ?? 0
        #expect(earliest < 0.02 * trace.pressure[peak])
    }

    @Test("In the open the pulse falls off as one over distance")
    func freeField() throws {
        var settings = try Self.settings("living-room")
        settings.room.size = [6, 6, 6]
        settings.source.position = [3, 3, 3]
        settings.receivers = [RoomPoint(name: "Near", position: [4, 3, 3])]
        let recording = try #require(try WaveRecorder.record(settings, cellBudget: 200_000, engine: .cpu))
        let peak = try #require(
            zip(recording.traces[0].pressure.indices, recording.traces[0].pressure)
                .filter {
                    abs(recording.traceTime($0.0) - recording.firstArrival(0)) < recording.plan.pulseWidth
                }
                .map(\.1).max())
        #expect(abs(peak - 1) < 0.1, "\(peak)")
    }

    @Test("Every moment after the pulse starts can be seen, and the wave travels outwards")
    func frames() throws {
        let settings = try Self.settings("shoebox-concert-hall")
        let recording = try #require(try WaveRecorder.record(settings, cellBudget: 60_000, engine: .cpu))
        let plan = recording.plan
        #expect(recording.frames.count == plan.frameCount)
        let first = recording.position(at: 0).upper
        for frame in recording.frames[first...] {
            let brightest = frame.map { abs(Int($0)) }.max() ?? 0
            #expect(brightest > 40)
            let saturated = frame.count { abs(Int($0)) == 127 }
            #expect(saturated < frame.count / 25)
        }
        // 20 ms after the pulse, its crest is 6.9 m from the source.
        let (lower, _, _) = recording.position(at: 0.02)
        let time = recording.start + Double(lower) * plan.frameInterval
        let radii = recording.frames[lower].indices.filter { recording.frames[lower][$0] > 90 }.map { cell in
            let index = SIMD3(
                cell % plan.cells.x, cell / plan.cells.x % plan.cells.y, cell / (plan.cells.x * plan.cells.y))
            return simd_distance((SIMD3<Double>(index) + 0.5) * plan.spacing, settings.source.position)
        }
        try #require(!radii.isEmpty)
        #expect((radii.max() ?? 0) < plan.soundSpeed * (time + 1.5 * plan.pulseWidth))
    }

    @Test("Cells just outside the room continue the air beside them")
    func edges() {
        // A row of four cells, the last two outside.
        var encoder = WaveFrameEncoder(inside: [1, 1, 0, 0], cells: [4, 1, 1], floor: 1e-6)
        let frame = encoder.encode([0.5, 1, 0, 0])
        // Half the loudest shows at 0.5^¾, and the cell outside takes the one beside it.
        #expect(frame == [76, 127, 127, 0])
    }

    @Test("Quiet moments are brightened gradually, and silence stays dark")
    func levels() {
        var encoder = WaveFrameEncoder(inside: [1, 1], cells: [2, 1, 1], floor: 0.001)
        #expect(encoder.encode([0, 0]) == [0, 0])
        #expect(encoder.encode([1, -1]) == [127, -127])
        #expect(encoder.encode([0.1, 0]) == [27, 0])
        #expect(encoder.encode([0.1, 0]) == [32, 0])
    }

    @Test("A time between frames blends its neighbours")
    func positions() throws {
        let settings = try Self.settings("vocal-booth")
        let recording = try #require(try WaveRecorder.record(settings, cellBudget: 4_000, engine: .cpu))
        let between = recording.position(at: recording.start + 2.25 * recording.plan.frameInterval)
        #expect(between.lower == 2 && between.upper == 3 && abs(between.fraction - 0.25) < 1e-3)
        #expect(recording.position(at: -1).lower == 0)
        #expect(recording.position(at: 9).upper == recording.frames.count - 1)
    }

    @Test("Stopping leaves nothing behind")
    func stops() throws {
        #expect(
            try WaveRecorder.record(
                try Self.settings("living-room"), cellBudget: 4_000, engine: .cpu, stop: { true }) == nil)
    }
}
