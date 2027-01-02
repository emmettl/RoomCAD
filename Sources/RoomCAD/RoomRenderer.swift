import CoreGraphics
import Foundation
import Metal
import SceneRender
import SceneView
import WaveDisplay
import simd

/// Layout matches `RoomUniforms` in `RoomShader`.
private struct RoomUniforms {
    var viewProjection: simd_float4x4
    var eye: SIMD4<Float>
    var room: SIMD4<Float>
    var cell: SIMD4<Float>
    var options: SIMD4<Float>
}

/// Draws the room on a dark ground and, when there is one, a wave crossing it: a glow through the air,
/// and the pressure on its surfaces.
///
/// The room dims for a wave, so that the wave is the brightest thing in it. Each surface's pixels add up
/// the glow of the air in front of them, so balconies and points hide what is behind them. ContinuumKit's
/// `MeshRenderer` gives the projection and the formats.
@MainActor
final class RoomRenderer {
    enum Failure: Error { case allocation(String) }

    static let background = MTLClearColor(red: 0.085, green: 0.088, blue: 0.10, alpha: 1)
    /// More than can be waiting for the display, so a frame being drawn is never overwritten.
    private static let textureCount = 4

    let device: MTLDevice
    var highlighted: Int32?
    /// Whether the room is darkened for a wave, whether or not there is one yet.
    var isDimmed = false
    private let depthPipeline: MTLRenderPipelineState
    private let surfacePipeline: MTLRenderPipelineState
    private let translucentPipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let writesDepth: MTLDepthStencilState
    private let readsDepth: MTLDepthStencilState
    private var buffers: [(buffer: MTLBuffer, count: Int)?] = [nil, nil, nil]
    private var recording: WaveRecording?
    private var textures: [MTLTexture] = []
    private var current = 0
    /// The pair of frames in the current texture.
    private var loaded: (lower: Int, upper: Int)?
    private let silence: MTLTexture

    init(device: MTLDevice) throws {
        self.device = device
        let options = MTLCompileOptions()
        // The depth pass and the surfaces drawn over it must agree exactly.
        options.preserveInvariance = true
        let library = try device.makeLibrary(source: RoomShader.source, options: options)
        func pipeline(vertex: String, fragment: String?, blended: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
            descriptor.depthAttachmentPixelFormat = MeshRenderer.depthFormat
            descriptor.rasterSampleCount = MeshRenderer.sampleCount
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = MeshRenderer.pixelFormat
            if fragment == nil { attachment.writeMask = [] }
            if blended {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        depthPipeline = try pipeline(vertex: "waveVertex", fragment: nil, blended: false)
        surfacePipeline = try pipeline(vertex: "waveVertex", fragment: "waveSurfaceFragment", blended: false)
        translucentPipeline = try pipeline(
            vertex: "waveVertex", fragment: "waveTranslucentFragment", blended: true)
        linePipeline = try pipeline(vertex: "waveLineVertex", fragment: "waveLineFragment", blended: true)
        func depth(writes: Bool) throws -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = .lessEqual
            descriptor.isDepthWriteEnabled = writes
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                throw Failure.allocation("depth state")
            }
            return state
        }
        writesDepth = try depth(writes: true)
        readsDepth = try depth(writes: false)
        guard let silence = Self.texture(device, cells: [1, 1, 1]) else {
            throw Failure.allocation("wave texture")
        }
        Self.load([0, 0], cells: [1, 1, 1], into: silence)
        self.silence = silence
    }

    func setGeometry(_ geometry: SceneGeometry) {
        buffers = [geometry.solid, geometry.translucent, geometry.lines].map { vertices in
            guard !vertices.isEmpty else { return nil }
            return vertices.withUnsafeBytes { bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            }
            .map { ($0, vertices.count) }
        }
    }

    /// Replaces the wave, or with nil leaves the darkened room without one.
    func setRecording(_ recording: WaveRecording?) {
        loaded = nil
        self.recording = nil
        guard let recording else { return }
        let cells = recording.plan.cells
        if textures.first.map({ [$0.width, $0.height, $0.depth] != [cells.x, cells.y, cells.z] }) ?? true {
            textures = (0..<Self.textureCount).compactMap { _ in Self.texture(device, cells: cells) }
        }
        guard textures.count == Self.textureCount else { return }
        self.recording = recording
    }

    /// Two frames side by side, so one sample gives both and the GPU blends between them.
    private static func texture(_ device: MTLDevice, cells: SIMD3<Int>) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rg8Snorm
        descriptor.width = cells.x
        descriptor.height = cells.y
        descriptor.depth = cells.z
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        return device.makeTexture(descriptor: descriptor)
    }

    private static func load(_ pairs: [Int8], cells: SIMD3<Int>, into texture: MTLTexture) {
        pairs.withUnsafeBytes {
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, cells.x, cells.y, cells.z), mipmapLevel: 0, slice: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 2 * cells.x, bytesPerImage: 2 * cells.x * cells.y)
        }
    }

    /// Puts the frames either side of `time` in a texture, and returns how far it is between them.
    private func load(_ time: Double, of recording: WaveRecording) -> Float {
        let (lower, upper, fraction) = recording.position(at: time)
        if loaded?.lower != lower || loaded?.upper != upper {
            let (a, b) = (recording.frames[lower], recording.frames[upper])
            let pairs = [Int8](unsafeUninitializedCapacity: 2 * a.count) { pairs, count in
                for i in a.indices {
                    pairs[2 * i] = a[i]
                    pairs[2 * i + 1] = b[i]
                }
                count = 2 * a.count
            }
            current = (current + 1) % textures.count
            Self.load(pairs, cells: recording.plan.cells, into: textures[current])
            loaded = (lower, upper)
        }
        return fraction
    }

    /// Encodes one frame, `time` seconds after the pulse's peak, into a pass whose colour and depth
    /// attachments are multisampled.
    func encode(
        into commandBuffer: MTLCommandBuffer, descriptor: MTLRenderPassDescriptor, camera: OrbitCamera,
        aspectRatio: Float, time: Double
    ) {
        descriptor.colorAttachments[0].clearColor = Self.background
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.depthAttachment.clearDepth = 1
        descriptor.depthAttachment.loadAction = .clear
        let fraction = recording.map { load(time, of: $0) } ?? 0
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let cells = recording?.plan.cells ?? [1, 1, 1]
        let cell = SIMD3<Float>(recording?.plan.spacing ?? [1, 1, 1])
        let room = cell * SIMD3<Float>(cells)
        // Dimming over the first part leaves the later, crowded reflections behind the fronts that made them.
        let strength = recording.map { Float(1 - 0.5 * min(max(time / (0.6 * $0.duration), 0), 1)) } ?? 0
        var uniforms = RoomUniforms(
            viewProjection: MeshRenderer.viewProjection(camera, aspectRatio: aspectRatio),
            eye: SIMD4(camera.eye, Float(highlighted ?? -1)),
            // The same number of wavefronts deep in a booth as in a hall looks as bright.
            room: SIMD4(room, 36 / max(simd_length(room), 0.1)),
            cell: SIMD4(cell, strength), options: SIMD4(fraction, 2e-4, isDimmed ? 0 : 1, 0))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RoomUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RoomUniforms>.stride, index: 1)
        encoder.setFragmentTexture(recording == nil ? silence : textures[current], index: 0)
        encoder.setFrontFacing(.counterClockwise)
        if let (solid, count) = buffers[0] {
            encoder.setCullMode(.back)
            encoder.setVertexBuffer(solid, offset: 0, index: 0)
            // Depth first, so the air is added up once for each pixel.
            encoder.setRenderPipelineState(depthPipeline)
            encoder.setDepthStencilState(writesDepth)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
            encoder.setRenderPipelineState(surfacePipeline)
            encoder.setDepthStencilState(readsDepth)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
        }
        encoder.setDepthStencilState(readsDepth)
        encoder.setCullMode(.none)
        if let (translucent, count) = buffers[1] {
            encoder.setRenderPipelineState(translucentPipeline)
            encoder.setVertexBuffer(translucent, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
        }
        if let (lines, count) = buffers[2] {
            encoder.setRenderPipelineState(linePipeline)
            encoder.setVertexBuffer(lines, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: count)
        }
        encoder.endEncoding()
    }

    /// Renders one frame offscreen at the given size in pixels, blocking until the GPU has finished.
    /// `seconds` is the time the GPU took.
    func snapshot(
        commandQueue: MTLCommandQueue, width: Int, height: Int, camera: OrbitCamera, time: Double
    ) -> (image: CGImage, seconds: Double)? {
        func texture(_ format: MTLPixelFormat, multisampled: Bool) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            if multisampled {
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = MeshRenderer.sampleCount
                descriptor.storageMode = .private
            } else {
                descriptor.storageMode = .shared
            }
            return device.makeTexture(descriptor: descriptor)
        }
        guard width > 0, height > 0, let colour = texture(MeshRenderer.pixelFormat, multisampled: true),
            let depth = texture(MeshRenderer.depthFormat, multisampled: true),
            let resolved = texture(MeshRenderer.pixelFormat, multisampled: false),
            let commandBuffer = commandQueue.makeCommandBuffer()
        else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.storeAction = .dontCare
        encode(
            into: commandBuffer, descriptor: pass, camera: camera,
            aspectRatio: Float(width) / Float(height), time: time)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        resolved.getBytes(
            &pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return (image, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
    }
}
