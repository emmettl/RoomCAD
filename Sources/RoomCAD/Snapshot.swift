import AcousticCore
import AppKit
import RoomDocument
import SwiftUI
import WaveDisplay

/// Renders the starter room's drawings and a generated response offscreen, so the drawing code can be
/// checked without a window: `RoomCAD --snapshot file.png [preset]`. Controls are not rendered.
@MainActor
enum Snapshot {
    static func write(to url: URL, preset id: String? = nil) -> Bool {
        do {
            // By default the L-shaped living room, with a door in one wall and a hatch in the ceiling, and
            // an ORTF pair; or the preset named.
            let preset = RoomPresets.all.first { $0.id == (id ?? "l-shaped-living-room") }
            guard let preset else { throw CocoaError(.fileNoSuchFile) }
            var settings = StereoPair.ortf.arranged(in: preset.applied(to: RoomProject.starter))
            if id == nil {
                settings.openings = [
                    Opening(name: "Door", surface: .north, wall: 5, centre: [2, 1], size: [0.9, 2]),
                    Opening(name: "Hatch", surface: .ceiling, centre: [6, 1.5], size: [0.8, 0.8]),
                ]
            }
            let result = try RoomResponseGenerator.generate(settings)
            let player = AuditionPlayer()
            try player.prepareImmediately(result)
            player.wetMix = 0.7
            player.seek(to: 1.5)
            let view = SnapshotView(
                settings: settings, result: result, summary: ResponseSummary(result), player: player,
                threeD: threeD(settings), wave: try wave(settings))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: url)
            print("Wrote \(url.path)")
            return true
        } catch {
            FileHandle.standardError.write(Data("Snapshot failed: \(error.localizedDescription)\n".utf8))
            return false
        }
    }
}

/// The room in 3D from the view's starting camera, with the first surface selected, and the caption the
/// view would show for it.
@MainActor
private func threeD(_ settings: RoomResponseSettings) -> (image: CGImage, caption: String)? {
    let viewport = RoomViewport()
    viewport.show(settings)
    viewport.select(.surface(0))
    guard let renderer = viewport.renderer, let queue = viewport.commandQueue,
        let (image, _) = renderer.snapshot(
            commandQueue: queue, width: 1920, height: 880, camera: viewport.camera, time: 0)
    else { return nil }
    return (image, viewport.caption ?? "")
}

/// The pulse crossing the room at two moments, the second also from the seat, and how long it took to
/// solve and to draw.
@MainActor
private func wave(_ settings: RoomResponseSettings) throws -> [(image: CGImage, caption: String)] {
    let viewport = RoomViewport()
    viewport.show(settings)
    guard let device = viewport.device, let queue = viewport.commandQueue, let scene = viewport.scene else {
        return []
    }
    let renderer = try RoomRenderer(device: device)
    renderer.setGeometry(scene.geometry)
    renderer.isDimmed = true
    let started = ContinuousClock.now
    guard let recording = try WaveRecorder.record(settings) else { return [] }
    let solving = (ContinuousClock.now - started) / .milliseconds(1)
    renderer.setRecording(recording)
    return [(0.12, RoomViewport.Place.outside), (0.3, .outside), (0.3, .seat)].compactMap { fraction, place in
        let time = recording.duration * fraction
        viewport.look(from: place)
        if let scene = viewport.scene { renderer.setGeometry(scene.geometry) }
        return renderer.snapshot(
            commandQueue: queue, width: 1280, height: 800, camera: viewport.viewCamera, time: time
        )
        .map { image, seconds in
            func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
            let caption =
                "\(place == .seat ? "From the seat" : "Wave") after \(number(time * 1000)) ms; solved in \(number(solving)) ms, drawn in "
                + "\(number(seconds * 1000)) ms"
            print(caption)
            return (image, caption)
        }
    }
}

private struct SnapshotView: View {
    let settings: RoomResponseSettings
    let result: RoomResponse
    let summary: ResponseSummary
    let player: AuditionPlayer
    let threeD: (image: CGImage, caption: String)?
    let wave: [(image: CGImage, caption: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let threeD {
                VStack(alignment: .leading, spacing: 4) {
                    Text("3D").font(.caption.bold()).foregroundStyle(.secondary)
                    Image(decorative: threeD.image, scale: 2).frame(width: 960, height: 440)
                    Text(threeD.caption).font(.caption)
                }
            }
            HStack(spacing: 8) {
                ForEach(wave.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        Image(decorative: wave[index].image, scale: 1).resizable().frame(
                            width: 314, height: 196)
                        Text(wave[index].caption).font(.caption2)
                    }
                }
            }
            HStack(spacing: 0) {
                ForEach(RoomProjection.allCases) { projection in
                    VStack(alignment: .leading) {
                        Text(projection.title).font(.caption.bold()).foregroundStyle(.secondary)
                        RoomDrawing(settings: .constant(settings), projection: projection, editable: false)
                    }
                    .frame(width: 480, height: 320)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Audition: \(player.clip?.name ?? "—"), 70% wet").font(.caption.bold()).foregroundStyle(
                    .secondary)
                AuditionWaveform(player: player).frame(width: 960, height: 96)
                Text(player.clip?.credit ?? "").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 12) {
                    EnvelopeChart(summary: summary).frame(width: 560, height: 240)
                    SpectrumChart(summary: summary, crossover: result.diagnostics.waveCrossover)
                        .frame(width: 560, height: 200)
                    EarlyChart(summary: summary).frame(width: 560, height: 200)
                }
                VStack(alignment: .leading, spacing: 10) {
                    DecayTable(summary: summary, diagnostics: result.diagnostics)
                    DiagnosticsList(result: result)
                }
                .frame(width: 380)
            }
        }
        .padding(16)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }
}
