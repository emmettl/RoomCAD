import AcousticCore
import Foundation
import Observation
import WaveDisplay

/// Solves and plays the wave shown in the 3D view. It has nothing to do with what is heard: the wave is
/// far slower than life, and the clip is not.
@MainActor
@Observable
final class WavePlayer {
    /// What the wave depends on. Other settings, such as the response's length, leave it alone.
    private struct Inputs: Equatable {
        var room: ShoeboxRoom
        var source: SIMD3<Double>
        var receivers: [SIMD3<Double>]
        var openings: [Opening]
        var atmosphere: Atmosphere

        init(_ settings: RoomResponseSettings) {
            room = settings.room
            source = settings.source.position
            receivers = settings.receivers.map(\.position)
            openings = settings.openings
            atmosphere = settings.atmosphere
        }
    }

    /// Whether the 3D view shows the wave, or the room waiting for one.
    private(set) var isShown = false
    private(set) var isPreparing = false
    private(set) var isPlaying = false
    private(set) var recording: WaveRecording?
    /// Seconds after the pulse's peak.
    private(set) var time = 0.0
    private(set) var message: String?
    /// Hands over each new recording, and nil when the last one no longer fits the room.
    @ObservationIgnored var onRecording: (WaveRecording?) -> Void = { _ in }
    @ObservationIgnored private var inputs: Inputs?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var lastTick: Double?
    /// For tests: a coarser grid, and the CPU.
    @ObservationIgnored var cellBudget = WavePlan.defaultCellBudget
    @ObservationIgnored var engine = WaveRecorder.Engine.automatic

    /// How long the room must stay still before its wave is solved again.
    static let settlingDelay = Duration.milliseconds(150)

    func show(_ settings: RoomResponseSettings) {
        isShown = true
        inputs = nil
        prepare(settings, after: .zero)
    }

    func close() {
        isShown = false
        inputs = nil
        discard()
    }

    /// Starts the wave again if `settings` changed anything it depends on.
    func update(_ settings: RoomResponseSettings) {
        guard isShown, Inputs(settings) != inputs else { return }
        prepare(settings, after: Self.settlingDelay)
    }

    private func discard() {
        work?.cancel()
        work = nil
        isPreparing = false
        isPlaying = false
        message = nil
        recording = nil
        time = 0
        onRecording(nil)
    }

    private func prepare(_ settings: RoomResponseSettings, after delay: Duration) {
        discard()
        inputs = Inputs(settings)
        isPreparing = true
        let (budget, engine) = (cellBudget, engine)
        work = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let solving = Task.detached(priority: .userInitiated) {
                try WaveRecorder.record(
                    settings, cellBudget: budget, engine: engine, stop: { Task.isCancelled })
            }
            let result = await withTaskCancellationHandler {
                await solving.result
            } onCancel: {
                solving.cancel()
            }
            guard !Task.isCancelled else { return }
            isPreparing = false
            switch result {
            case .success(let recording?):
                self.recording = recording
                onRecording(recording)
                replay()
            case .success(nil): break
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    /// Plays on from here, or from the start if it has ended.
    func play() {
        guard let recording else { return }
        if time >= recording.duration { time = recording.start }
        lastTick = nil
        isPlaying = true
    }

    func pause() { isPlaying = false }

    func replay() {
        guard let recording else { return }
        time = recording.start
        play()
    }

    /// Goes to `time` and stays there.
    func seek(to time: Double) {
        guard let recording else { return }
        pause()
        self.time = min(max(time, recording.start), recording.duration)
    }

    /// Moves on to the display's next frame, at `now` on any steady clock in seconds.
    func tick(_ now: Double) {
        guard isPlaying, let recording else { return }
        defer { lastTick = now }
        guard let lastTick else { return }
        // After a stall, such as a window being moved, carry on rather than jump.
        time += min(max(now - lastTick, 0), 0.1) / recording.plan.slowdown
        if time >= recording.duration {
            time = recording.duration
            isPlaying = false
        }
    }

    /// Waits for the wave being solved; for tests.
    func finished() async { await work?.value }
}
