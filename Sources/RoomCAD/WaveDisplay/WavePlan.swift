import AcousticCore
import Foundation
import simd

/// How finely and for how long a room's wave is solved so it can be watched.
///
/// This run is only for display. It shares the wave solver's grid and walls with the response, but never
/// contributes to what is heard or exported. Its grid is as fine as `cellBudget` allows, so a small room
/// shows shorter wavelengths than a hall. Fitted zones do not scatter it: the wave solver has no model
/// of them.
public struct WavePlan: Sendable, Equatable {
    /// About how many cells the room's bounding box is divided into.
    public static let defaultCellBudget = 500_000
    /// The wave is followed for about this many crossings of the room's diagonal.
    static let crossings = 2.5
    /// Long, narrow rooms stop sooner, but never before the wave has crossed them.
    static let leastCrossings = 1.2
    static let usualFrames = 160
    static let mostFrames = 320
    /// Seconds a whole run takes to watch.
    public static let playbackDuration = 11.0

    public let topFrequency: Double
    public let soundSpeed: Double
    /// The pulse's width σ in seconds.
    public let pulseWidth: Double
    /// Seconds from the solver's start to the pulse's peak, which is time zero on the display's clock.
    public let leadIn: Double
    /// Seconds watched after the pulse's peak.
    public let duration: Double
    let solver: WaveSolver
    let stepsPerFrame: Int
    let frameCount: Int

    public static func == (a: Self, b: Self) -> Bool {
        a.topFrequency == b.topFrequency && a.duration == b.duration && a.frameCount == b.frameCount
            && a.solver.cells == b.solver.cells && a.solver.spacing == b.solver.spacing
    }

    public init(_ settings: RoomResponseSettings, cellBudget: Int = WavePlan.defaultCellBudget) throws {
        try settings.validate()
        let size = settings.room.size
        let c = settings.atmosphere.soundSpeed
        let cell = cbrt(size.x * size.y * size.z / Double(max(cellBudget, 64)))
        let top = c / (WaveSolver.pointsPerWavelength * cell)
        func solver(sampleRate: Int) -> WaveSolver {
            WaveSolver(
                room: settings.room, sampleRate: sampleRate, topFrequency: top,
                atmosphere: settings.atmosphere, openings: settings.openings)
        }
        // The audio solver rounds its step down to a power of two of samples. Nothing here needs to line
        // up with audio, so the step is the longest stable one.
        let spacing = solver(sampleRate: settings.sampleRate).spacing
        let inverse = (1 / (spacing * spacing)).sum().squareRoot()
        var chosen = solver(sampleRate: Int((c * inverse / WaveSolver.courantSafety).rounded(.up)))
        // A very large room's grid resolves no octave band; its walls then take the lowest band's.
        if OctaveBands.centres[0] > top * 1.2 { chosen.impedanceBands = [0] }

        // The pressure of the pulse below is strongest at 1/(πσ) and down to about 5% of that at the top
        // frequency, so little of it travels at the grid's slightly wrong speeds.
        let width = 2.4 / (Double.pi * top)
        let dt = chosen.timeStep
        // Neighbouring frames overlap enough to blend between them.
        let stride = max(1, Int(width / 2.5 / dt))
        let frame = Double(stride) * dt
        let crossing = simd_length(size) / c
        let lead = 3.5 * width
        let wanted = min(Self.crossings * crossing, Double(Self.usualFrames) * frame)
        let watched = max(Self.leastCrossings * crossing, wanted)
        let frames = min(Int(((lead + watched) / frame).rounded(.up)), Self.mostFrames)

        topFrequency = top
        soundSpeed = c
        pulseWidth = width
        leadIn = lead
        self.solver = chosen
        stepsPerFrame = stride
        frameCount = frames
        duration = Double(frames) * frame - lead
    }

    /// Cells along each axis of the room's bounding box.
    public var cells: SIMD3<Int> { solver.cells }
    public var spacing: SIMD3<Double> { solver.spacing }
    public var timeStep: Double { solver.timeStep }
    public var frameInterval: Double { Double(stepsPerFrame) * timeStep }
    /// How many times slower than life the wave is shown.
    public var slowdown: Double { Self.playbackDuration / duration }

    /// Volume velocity at `time` on the solver's clock: q = x exp(-x²) with x = (t - t₀)/σ. The pressure
    /// it radiates, its derivative, is a compression with a shallow rarefaction on either side.
    func pulse(_ time: Double) -> Double {
        let x = (time - leadIn) / pulseWidth
        return x * exp(-x * x)
    }

    /// The pulse's peak pressure over density at `distance` in open air, in the solver's units.
    func freeFieldPeak(at distance: Double) -> Double { 1 / (4 * .pi * pulseWidth * distance) }
}
