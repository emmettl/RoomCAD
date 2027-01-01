import AcousticCore
import Foundation
import LinearAcoustics
import simd

#if canImport(Metal)
    import LinearAcousticsMetal
    import Metal
#endif

/// Solves a room's wave for display.
public enum WaveRecorder {
    public enum Engine: Sendable {
        /// The GPU when there is one, otherwise the CPU.
        case automatic
        case cpu
    }

    #if canImport(Metal)
        private static let context: MetalWaveContext? = MTLCreateSystemDefaultDevice().flatMap {
            try? MetalWaveContext(device: $0)
        }
    #endif

    /// The wave from `settings`' source, or nil once `stop` asks for it to end. Blocks until it is done.
    public static func record(
        _ settings: RoomResponseSettings, cellBudget: Int = WavePlan.defaultCellBudget,
        engine: Engine = .automatic, stop: @Sendable () -> Bool = { false }
    ) throws -> WaveRecording? {
        let plan = try WavePlan(settings, cellBudget: cellBudget)
        let solver = plan.solver
        let source = settings.source.position
        // Pressure is what is drawn, so every listener is heard as an omnidirectional one.
        let receivers = settings.receivers.map { (position: $0.position, microphone: Microphone.omni) }
        let prepared = try SharedWavePreparation(solver: solver, source: source, receivers: receivers)
        if stop() { return nil }
        let inside = prepared.grid.activeCells
        let reference = plan.freeFieldPeak(at: 1)
        var encoder = WaveFrameEncoder(
            inside: inside, cells: solver.cells, floor: Float(reference) * 1e-3)
        var recording = WaveRecording(
            plan: plan, inside: inside,
            traces: receivers.map { .init(pressure: [], distance: simd_distance($0.position, source)) })
        recording.frames.reserveCapacity(plan.frameCount)

        let (advance, field) = try stepper(prepared, engine: engine)
        for frame in 0..<plan.frameCount {
            if stop() { return nil }
            let first = frame * plan.stepsPerFrame
            let amplitudes = (first..<(first + plan.stepsPerFrame)).map {
                Float(plan.pulse((Double($0) + 0.5) * plan.timeStep))
            }
            for observed in try advance(amplitudes) {
                for listener in recording.traces.indices {
                    recording.traces[listener].pressure.append(
                        Float(observed.pressureOverDensity[listener] / reference))
                }
            }
            recording.frames.append(encoder.encode(try field()))
        }
        return recording
    }

    private typealias Stepper = (
        advance: ([Float]) throws -> [WaveObservationFrame], field: () throws -> [Float]
    )

    private static func stepper(_ prepared: SharedWavePreparation, engine: Engine) throws -> Stepper {
        #if canImport(Metal)
            if engine == .automatic, let context {
                let stepper = try MetalWaveStepper(
                    context: context, grid: prepared.grid, initialFields: prepared.zeroFields)
                let source = try stepper.prepareSource(prepared.source)
                let observation = try stepper.prepareObservation(prepared.observation)
                return (
                    { try stepper.advance(source: source, amplitudes: $0, observing: observation) },
                    { try stepper.snapshot().pressureOverDensity }
                )
            }
        #endif
        let stepper = try CPUWaveStepper(
            grid: prepared.grid, initialFields: prepared.zeroFields,
            execution: .parallel(slabs: min(prepared.grid.dimensions.z, 16)))
        return (
            {
                try stepper.advance(
                    source: prepared.source, amplitudes: $0, observing: prepared.observation)
            },
            { try stepper.snapshot().pressureOverDensity }
        )
    }
}
