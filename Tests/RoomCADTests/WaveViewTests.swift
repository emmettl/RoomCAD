import AcousticCore
import CoreGraphics
import Foundation
import Metal
import RoomDocument
import Testing
import WaveDisplay
import simd

@testable import RoomCAD

/// The pulse in the 3D view, on the GPU it is drawn with.
@MainActor
@Suite("Watching a pulse")
struct WaveViewTests {
    static var settings: RoomResponseSettings { RoomProject.starter }

    static func player() -> WavePlayer {
        let player = WavePlayer()
        player.cellBudget = 20_000
        return player
    }

    @Test("A pulse plays once shown, runs to its end on the display's clock, and can be replayed")
    func playing() async throws {
        let player = Self.player()
        var handed: [Bool] = []
        player.onRecording = { handed.append($0 != nil) }
        player.show(Self.settings)
        #expect(player.isShown && player.isPreparing && player.recording == nil)
        await player.finished()
        let recording = try #require(player.recording)
        #expect(player.isPlaying && !player.isPreparing && player.time == recording.start)
        #expect(handed == [false, true])
        player.tick(100)
        player.tick(100.05)
        #expect(abs(player.time - recording.start - 0.05 / recording.plan.slowdown) < 1e-9)
        // A stall moves it on by no more than a tenth of a second.
        let before = player.time
        player.tick(200)
        #expect(abs(player.time - before - 0.1 / recording.plan.slowdown) < 1e-9)
        for frame in 1...200 { player.tick(200 + Double(frame) * 0.1) }
        #expect(!player.isPlaying && player.time == recording.duration)
        player.play()
        #expect(player.isPlaying && player.time == recording.start)
        player.seek(to: 9)
        #expect(!player.isPlaying && player.time == recording.duration)
        player.close()
        #expect(!player.isShown && player.recording == nil)
    }

    @Test("Moving the source solves the wave again; lengthening the response does not")
    func restarting() async throws {
        let player = Self.player()
        var settings = Self.settings
        player.show(settings)
        await player.finished()
        player.pause()
        settings.duration += 0.5
        player.update(settings)
        #expect(player.recording != nil && !player.isPreparing)
        settings.source.position.x += 0.3
        player.update(settings)
        #expect(player.recording == nil && player.isPreparing)
        await player.finished()
        #expect(player.recording != nil && player.isPlaying)
        // A room that cannot be solved says why.
        settings.source.position.x = -5
        player.update(settings)
        await player.finished()
        #expect(player.recording == nil && player.message?.contains("Source") == true)
        player.close()
        player.update(Self.settings)
        #expect(!player.isPreparing)
    }

    @Test("The GPU and the CPU solve the same wave")
    func engines() throws {
        let gpu = try #require(try WaveRecorder.record(Self.settings, cellBudget: 20_000))
        let cpu = try #require(try WaveRecorder.record(Self.settings, cellBudget: 20_000, engine: .cpu))
        #expect(gpu.frames.count == cpu.frames.count)
        for (a, b) in zip(gpu.frames, cpu.frames) {
            let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(worst <= 1)
        }
    }

    /// Mean brightness of an image, from 0 to 1.
    static func brightness(_ image: CGImage) throws -> Double {
        let data = try #require(image.dataProvider?.data as Data?)
        var total = 0
        for pixel in stride(from: 0, to: data.count, by: 4) {
            total += Int(data[pixel]) + Int(data[pixel + 1]) + Int(data[pixel + 2])
        }
        return Double(total) / Double(data.count / 4 * 3 * 255)
    }

    @Test("The wave lights a box, a floor plan and a hall as it passes")
    func drawing() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let renderer = try RoomRenderer(device: device)
        renderer.isDimmed = true
        for id in ["living-room", "l-shaped-living-room", "raked-auditorium"] {
            let preset = try #require(RoomPresets.all.first { $0.id == id })
            let settings = preset.applied(to: RoomProject.starter)
            let viewport = RoomViewport()
            viewport.show(settings)
            renderer.setGeometry(try #require(viewport.scene).geometry)
            func draw(_ time: Double) throws -> Double {
                try Self.brightness(
                    try #require(
                        renderer.snapshot(
                            commandQueue: queue, width: 320, height: 200, camera: viewport.camera,
                            time: time)
                    ).image)
            }
            renderer.setRecording(nil)
            let dark = try draw(0)
            let recording = try #require(try WaveRecorder.record(settings, cellBudget: 60_000))
            renderer.setRecording(recording)
            let lit = try draw(recording.duration * 0.15)
            #expect(dark > 0.05, "\(id): the room itself is drawn")
            #expect(lit > dark * 1.03, "\(id): \(dark) to \(lit)")
            #expect(lit < 0.7)
        }
    }
}
