import Foundation
import simd

/// A wave crossing a room, kept so it can be played, paused and scrubbed.
///
/// Each frame holds one signed byte per cell, x fastest. Loud and quiet moments are each scaled to fill
/// that range: otherwise nothing after the first reflections would show. The listeners' traces are not
/// scaled.
public struct WaveRecording: Sendable {
    /// One listener's pressure after each solver step.
    public struct Trace: Sendable {
        /// Relative to the pulse's peak 1 m from the source in open air.
        public var pressure: [Float]
        /// Metres from the source.
        public var distance: Double
    }

    public let plan: WavePlan
    /// Whether each cell is air in the room. Cells just outside it hold their neighbours' average, so
    /// sampling beside a wall does not fade towards nothing.
    public let inside: [UInt8]
    public internal(set) var frames: [[Int8]] = []
    public internal(set) var traces: [Trace]

    public var duration: Double { plan.duration }
    /// Seconds from the pulse's peak to the first frame, which is negative.
    public var start: Double { plan.frameInterval - plan.leadIn }

    /// The time, after the pulse's peak, of a trace's sample.
    public func traceTime(_ index: Int) -> Double { Double(index + 1) * plan.timeStep - plan.leadIn }

    /// The frames either side of `time`, and how far it is from the first to the second.
    public func position(at time: Double) -> (lower: Int, upper: Int, fraction: Float) {
        guard !frames.isEmpty else { return (0, 0, 0) }
        let exact = min(max((time - start) / plan.frameInterval, 0), Double(frames.count - 1))
        let lower = Int(exact)
        return (lower, min(lower + 1, frames.count - 1), Float(exact - Double(lower)))
    }

    /// When the pulse is due straight from the source at a listener.
    public func firstArrival(_ listener: Int) -> Double { traces[listener].distance / plan.soundSpeed }
}

/// Turns the solver's field into frames.
struct WaveFrameEncoder {
    let inside: [UInt8]
    /// Cells outside the room that touch it, each with the cells of air round it.
    let edges: [(cell: Int, neighbours: [Int])]
    /// The pressure below which a frame is not brightened further.
    let floor: Float
    private var level: Float

    init(inside: [UInt8], cells: SIMD3<Int>, floor: Float) {
        self.inside = inside
        self.floor = floor
        level = floor
        var edges: [(Int, [Int])] = []
        if inside.contains(0) {
            for k in 0..<cells.z {
                for j in 0..<cells.y {
                    for i in 0..<cells.x where inside[i + cells.x * (j + cells.y * k)] == 0 {
                        var near: [Int] = []
                        for z in max(k - 1, 0)...min(k + 1, cells.z - 1) {
                            for y in max(j - 1, 0)...min(j + 1, cells.y - 1) {
                                for x in max(i - 1, 0)...min(i + 1, cells.x - 1) {
                                    let other = x + cells.x * (y + cells.y * z)
                                    if inside[other] != 0 { near.append(other) }
                                }
                            }
                        }
                        if !near.isEmpty { edges.append((i + cells.x * (j + cells.y * k), near)) }
                    }
                }
            }
        }
        self.edges = edges
    }

    /// The pressure shown at full strength: nearly the loudest in the room, so a few cells beside the
    /// source do not hide the rest. It may fall at once but rises by no more than a fifth a frame, which
    /// keeps quiet moments from flaring.
    private mutating func fullScale(_ field: [Float]) -> Float {
        var loudest: Float = 0
        var active = 0
        for (value, air) in zip(field, inside) where air != 0 {
            loudest = max(loudest, abs(value))
            active += 1
        }
        guard loudest > floor else {
            level = max(floor, level * 0.8)
            return level
        }
        var histogram = [Int](repeating: 0, count: 256)
        let scale = 255 / loudest
        for (value, air) in zip(field, inside) where air != 0 { histogram[Int(abs(value) * scale)] += 1 }
        var remaining = active / 200
        var bin = 255
        while bin > 0, remaining >= histogram[bin] {
            remaining -= histogram[bin]
            bin -= 1
        }
        let wanted = max(Float(bin + 1) / 256 * loudest, 0.2 * loudest, floor)
        level = max(wanted, level * 0.8)
        return level
    }

    mutating func encode(_ field: [Float]) -> [Int8] {
        let scale = 1 / fullScale(field)
        // A gentle curve, x^¾, lifts the spreading front beside what still rings near the source.
        var frame = field.map { value -> Int8 in
            let share = min(abs(value) * scale, 1)
            let shown = Int8((127 * (share * share * share).squareRoot().squareRoot()).rounded())
            return value < 0 ? -shown : shown
        }
        for (cell, neighbours) in edges {
            let sum = neighbours.reduce(0) { $0 + Int(frame[$1]) }
            frame[cell] = Int8(sum / neighbours.count)
        }
        return frame
    }
}
