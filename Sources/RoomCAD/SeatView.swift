import AcousticCore
import SceneView
import simd

/// Looking round the room from where it is listened to. The eye stays put and the view turns, where an
/// `OrbitCamera` stays pointed at one place and moves.
struct SeatView: Equatable {
    var eye: SIMD3<Float>
    /// Which way it looks, in radians: round from x towards y, and up from level.
    var heading: Float
    var pitch: Float
    var fieldOfView = Self.usualFieldOfView
    /// How far ahead the camera's target is put. Its near and far planes are set from this.
    var reach: Float

    static let usualFieldOfView: Float = 1.1
    static let fieldsOfView: ClosedRange<Float> = 0.3...1.6
    static let steepest: Float = 1.45

    /// From `eye` towards `point`, in a room of `size`.
    init(eye: SIMD3<Float>, facing point: SIMD3<Float>, size: SIMD3<Float>) {
        self.eye = eye
        // The far plane is twenty times this, so the whole room is in front of it.
        reach = max(simd_length(size) / 12, 0.3)
        heading = 0
        pitch = 0
        let ahead = point - eye
        let level = simd_length(SIMD2(ahead.x, ahead.y))
        if level > 1e-3 {
            heading = atan2(ahead.y, ahead.x)
            pitch = min(max(atan2(ahead.z, level), -Self.steepest), Self.steepest)
        }
    }

    var direction: SIMD3<Float> {
        SIMD3(cos(pitch) * cos(heading), cos(pitch) * sin(heading), sin(pitch))
    }

    /// The camera that sees this.
    var camera: OrbitCamera {
        var camera = OrbitCamera(
            target: eye + reach * direction, distance: reach, azimuth: heading + .pi, elevation: -pitch)
        camera.fieldOfView = fieldOfView
        return camera
    }

    /// What the view's drag, scroll and pinch steer. They move an orbiting camera, so this stands in for
    /// one, far from its limits, and `steer` turns what was done to it into a turn of the head.
    static let handle = OrbitCamera(target: .zero, distance: 30, azimuth: 0, elevation: 0.79)

    /// Follows the pointer as if it held the room: a drag to the right turns to the left.
    mutating func steer(_ moved: OrbitCamera) {
        heading -= moved.azimuth - Self.handle.azimuth
        pitch = min(max(pitch + moved.elevation - Self.handle.elevation, -Self.steepest), Self.steepest)
        fieldOfView = min(
            max(fieldOfView * moved.distance / Self.handle.distance, Self.fieldsOfView.lowerBound),
            Self.fieldsOfView.upperBound)
    }
}

extension RoomResponseSettings {
    /// Where a listener's head is: between the receivers when they are as close as ears or a stereo pair,
    /// otherwise at the first.
    var listeningPoint: SIMD3<Double> {
        guard let first = receivers.first?.position else { return room.size / 2 }
        guard receivers.allSatisfy({ simd_distance($0.position, first) <= 1.5 }) else { return first }
        return receivers.reduce(SIMD3<Double>()) { $0 + $1.position } / Double(receivers.count)
    }
}
