import SwiftUI
import WaveDisplay

/// Controls for the wave in the 3D view: transport, and what reaches the first listener as it passes.
struct WaveBar: View {
    let player: WavePlayer
    /// The first listener's name.
    let listener: String
    @State private var explains = false

    var body: some View {
        HStack(spacing: 10) {
            Button(
                player.isPlaying ? "Pause Wave" : "Play Wave",
                systemImage: player.isPlaying ? "pause.fill" : "play.fill"
            ) {
                player.isPlaying ? player.pause() : player.play()
            }
            .help(player.isPlaying ? "Pause the wave" : "Play the wave")
            .disabled(player.recording == nil)
            Button("Replay Wave", systemImage: "arrow.counterclockwise") { player.replay() }
                .help("Send the pulse again")
                .disabled(player.recording == nil)
            if let message = player.message {
                Text(message).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity)
            } else if let recording = player.recording {
                if !recording.traces.isEmpty {
                    ArrivalStrip(player: player, recording: recording, listener: listener)
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(Int((max(player.time, 0) * 1000).rounded())) ms").monospacedDigit()
                    Text("\(Self.rounded(recording.plan.slowdown))× slower than life").foregroundStyle(
                        .secondary)
                }
                .font(.caption)
                .fixedSize()
            } else {
                ProgressView().controlSize(.small)
                Text("Working out the wave…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            Button("About the Wave", systemImage: "info.circle") { explains.toggle() }
                .help("What the wave shows")
                .popover(isPresented: $explains) {
                    Text(Self.explanation(player.recording?.plan)).font(.callout).padding().frame(width: 330)
                }
            Button("Close Wave", systemImage: "xmark") { player.close() }
                .help("Go back to the plain view")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    /// To two figures: the comparison is only for a sense of scale.
    static func rounded(_ value: Double) -> Int {
        guard value >= 10 else { return Int(value.rounded()) }
        let step = pow(10, floor(log10(value)) - 1)
        return Int((value / step).rounded() * step)
    }

    static func explanation(_ plan: WavePlan?) -> String {
        let pitch = plan.map { "below about \(rounded($0.topFrequency)) Hz" } ?? "at low frequencies"
        return """
            This is a single low pulse from the source, worked out from the room's shape and materials. It \
            shows sound \(pitch); higher pitches need a finer grid.

            Pale light is pressure above normal, and deep blue is below. Brightness is adjusted from moment \
            to moment, so late reflections stay visible although they are much quieter.

            It is not the clip you are listening to, and it does not affect the response. Seating zones do \
            not scatter it, though they do scatter the response.
            """
    }
}

/// The pressure at a listener over time, with where the wave has got to. Drag along it to scrub.
private struct ArrivalStrip: View {
    let player: WavePlayer
    let recording: WaveRecording
    let listener: String

    private var trace: WaveRecording.Trace { recording.traces[0] }
    private var span: Double { recording.duration - recording.start }

    private var caption: String {
        let milliseconds = (recording.firstArrival(0) * 1000).formatted(
            .number.precision(.fractionLength(0...1)))
        let metres = trace.distance.formatted(.number.precision(.fractionLength(1)))
        return "\(listener): first sound at \(milliseconds) ms, \(metres) m from the source"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            GeometryReader { geometry in
                Canvas { context, size in draw(in: context, size: size) }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { drag in
                            let fraction = drag.location.x / max(geometry.size.width, 1)
                            player.seek(to: recording.start + span * fraction)
                        })
            }
            .frame(height: 30)
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .help("Pressure at the first receiver. Drag to move through the wave.")
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { player.time }, set: { player.seek(to: $0) }),
                in: recording.start...recording.duration
            ) {
                Text("Wave time. \(caption)")
            }
        }
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        func x(_ time: Double) -> Double { size.width * (time - recording.start) / span }
        let loudest = max(trace.pressure.map { abs($0) }.max() ?? 0, .leastNormalMagnitude)
        var path = Path()
        for (index, pressure) in trace.pressure.enumerated() {
            let point = CGPoint(
                x: x(recording.traceTime(index)),
                y: size.height * (0.5 - 0.46 * Double(pressure / loudest)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        let now = x(player.time)
        context.stroke(path, with: .color(.secondary.opacity(0.45)), lineWidth: 1)
        var heard = context
        heard.clip(to: Path(CGRect(x: 0, y: 0, width: max(now, 0), height: size.height)))
        heard.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        let due = x(recording.firstArrival(0))
        context.stroke(
            Path { $0.addLines([CGPoint(x: due, y: 0), CGPoint(x: due, y: size.height)]) },
            with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        context.stroke(
            Path { $0.addLines([CGPoint(x: now, y: 0), CGPoint(x: now, y: size.height)]) },
            with: .color(.primary), lineWidth: 1.5)
    }
}
