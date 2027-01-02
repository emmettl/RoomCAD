import AcousticCore
import Foundation
import RoomDocument
import SceneRender
import SceneView
import Testing
import simd

@testable import RoomCAD

/// Where the room is seen from: the seat, and the framing from outside.
@MainActor
@Suite("Seeing the room")
struct SeatViewTests {
    static func settings(_ id: String) throws -> RoomResponseSettings {
        try #require(RoomPresets.all.first { $0.id == id }).applied(to: RoomProject.starter)
    }

    @Test("From the seat the source is straight ahead, from between the receivers")
    func facing() throws {
        for preset in RoomPresets.all {
            let settings = try Self.settings(preset.id)
            let viewport = RoomViewport()
            viewport.show(settings)
            viewport.look(from: .seat)
            let camera = viewport.viewCamera
            let ears = (settings.receivers[0].position + settings.receivers[1].position) / 2
            #expect(simd_distance(camera.eye, SIMD3<Float>(ears)) < 1e-3)
            let ray = camera.ray(ndc: .zero, aspectRatio: 1.5)
            let ahead = simd_normalize(SIMD3<Float>(settings.source.position) - camera.eye)
            #expect(simd_dot(ray.direction, ahead) > 0.9999, "\(preset.id)")
            // The whole room is before the far plane, twenty times the camera's distance.
            #expect(20 * camera.distance > simd_length(SIMD3<Float>(settings.room.size)))
            // The listener's own head is not in the way.
            #expect(
                !(try #require(viewport.scene)).geometry.solid.contains {
                    (10_001..<20_000).contains($0.pick)
                })
        }
    }

    @Test("Dragging turns the head without moving it, up as well as down, and pinching narrows the view")
    func turning() throws {
        let viewport = RoomViewport()
        viewport.show(try Self.settings("shoebox-concert-hall"))
        let outside = viewport.viewCamera
        viewport.look(from: .seat)
        let start = viewport.viewCamera
        // As OrbitControlView does for a drag to the right and down: the room follows the pointer.
        let ahead = start.target - start.eye
        viewport.camera.orbit(deltaAzimuth: -0.2, deltaElevation: 0.3)
        let turned = viewport.viewCamera
        #expect(simd_distance(turned.eye, start.eye) < 1e-4)
        let looking = turned.target - turned.eye
        #expect(simd_cross(ahead, looking).z > 0, "turns left")
        #expect(looking.z > ahead.z, "looks up")
        viewport.camera.orbit(deltaAzimuth: 0, deltaElevation: 20)
        #expect(simd_normalize(viewport.viewCamera.target - viewport.viewCamera.eye).z < 0.999)
        viewport.camera.zoom(by: 0.5)
        #expect(viewport.viewCamera.fieldOfView < 0.6 * start.fieldOfView)
        viewport.frame()
        #expect(simd_distance(viewport.viewCamera.target, start.target) < 1e-4)
        #expect(viewport.viewCamera.fieldOfView == start.fieldOfView)
        // Outside, the camera is where it was left.
        viewport.look(from: .outside)
        #expect(viewport.viewCamera == outside)
    }

    @Test("Receivers far apart are not one head")
    func listening() throws {
        var settings = try Self.settings("shoebox-concert-hall")
        settings.receivers[1].position.x += 4
        #expect(settings.listeningPoint == settings.receivers[0].position)
        settings.receivers = []
        #expect(settings.listeningPoint == settings.room.size / 2)
    }

    @Test("From outside the room is centred and as large as fits, in a wide window or a tall one")
    func framing() {
        for (size, aspect) in [
            (SIMD3<Float>(28, 18, 11), Float(1.9)), ([36, 14, 16], 0.8), ([5.5, 4.2, 2.5], 1.6),
            ([24, 16, 5], 3),
        ] {
            let camera = RoomViewport.framing(size, aspectRatio: aspect)
            let projection = MeshRenderer.viewProjection(camera, aspectRatio: aspect)
            let points = (0..<8).map { i -> SIMD2<Float> in
                let corner = SIMD3(
                    i & 1 == 0 ? 0 : size.x, i & 2 == 0 ? 0 : size.y, i & 4 == 0 ? 0 : size.z)
                let clip = projection * SIMD4(corner, 1)
                return SIMD2(clip.x, clip.y) / clip.w
            }
            let low = points.reduce(points[0]) { simd_min($0, $1) }
            let high = points.reduce(points[0]) { simd_max($0, $1) }
            #expect(low.min() >= -0.851 && high.max() <= 0.851)
            #expect(simd_abs(low + high).max() < 0.05, "centred: \(low) \(high)")
            #expect(max(high.x, high.y) > 0.78, "fills the view: \(high)")
        }
    }

    @Test("The room is framed again when the window changes shape, unless its camera was moved")
    func resizing() throws {
        let viewport = RoomViewport()
        viewport.show(try Self.settings("stone-church"))
        let first = viewport.viewCamera
        viewport.resized(aspectRatio: 0.7)
        #expect(viewport.viewCamera != first)
        viewport.camera.orbit(deltaAzimuth: 0.5, deltaElevation: 0)
        let moved = viewport.viewCamera
        viewport.resized(aspectRatio: 2)
        #expect(viewport.viewCamera == moved)
    }

    @Test("Clicking a surface names it, and its material can be changed there")
    func surface() throws {
        let viewport = RoomViewport()
        var edited: RoomResponseSettings?
        viewport.onEdit = { edited = $0 }
        viewport.show(try Self.settings("living-room"))
        #expect(viewport.selectedSurface == nil)
        viewport.select(.surface(4))
        let floor = try #require(viewport.selectedSurface)
        #expect(floor.name == "Floor" && abs(floor.area - 5.5 * 4.2) < 1e-6)
        let preset = try #require(MaterialPresets.absorption.first { $0.name != floor.material.name })
        viewport.applyToSelected(preset)
        #expect(edited?.room.floor.absorption == viewport.selectedSurface?.material.absorption)
        #expect(edited?.room.floor != floor.material)
        viewport.select(.source)
        #expect(viewport.selectedSurface == nil)
    }
}
