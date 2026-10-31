import MetalKit
import MochiKit
import QuartzCore
import simd

/// What the renderer needs from the app each frame.
struct StageFrame {
    var pose: CharacterPose
    var theme: StageTheme
}

/// Renders Mochi with Metal: a painted backdrop, floating motes, the plush
/// character with its SDF face, a contact shadow and the sprout's halo.
@MainActor
final class CharacterRenderer: NSObject, MTKViewDelegate {
    /// Called once per frame with the frame time; returns the pose to draw.
    var update: (Float) -> StageFrame = { _ in StageFrame(pose: CharacterPose(), theme: .light) }
    /// Where the UI floating over the full-screen view starts, in points
    /// from its top: the top bar's bottom edge and the overlay's top edge.
    /// The character is framed between them.
    var chrome: (top: Float, bottom: Float) = (72, 480) {
        didSet { layoutCamera() }
    }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private var pipelines: Pipelines
    #if DEBUG && targetEnvironment(simulator)
    private let shaderReloader: ShaderReloader
    #endif
    private let depthWrite: any MTLDepthStencilState
    private let depthRead: any MTLDepthStencilState
    private let depthNone: any MTLDepthStencilState

    private struct GPUMesh {
        var vertices: any MTLBuffer
        var indices: any MTLBuffer
        var count: Int
    }

    private let head: GPUMesh
    private let body: GPUMesh
    private let tail: GPUMesh
    private let arm: GPUMesh
    private let foot: GPUMesh
    private let leaf: GPUMesh
    private let stem: GPUMesh
    private let earBender = EarBender()
    private let earIndices: any MTLBuffer
    private var earVertices: [[any MTLBuffer]] = []
    private let particles: any MTLBuffer
    private static let particleCount = 90
    private static let inFlight = 3
    private let frameSemaphore = DispatchSemaphore(value: CharacterRenderer.inFlight)
    private var frameIndex = 0

    private let startTime = CACurrentMediaTime()
    private var lastTime = CACurrentMediaTime()
    private var viewSize = CGSize(width: 1, height: 1)
    private var pixelScale: Float = 2
    private let fov: Float = 26 * .pi / 180
    private var cameraPosition: float3 = [0, 0.4, 6]
    private var cameraTarget: float3 = [0, 0.06, 0]
    /// Where the camera is heading (distance, target height); it eases there
    /// so the keyboard or a new layout moves Mochi instead of cutting.
    private var cameraGoal: float2?
    private var camera: float2?
    private var backdropCenter: float2 = [0.5, 0.55]
    private var viewProjection = float4x4.identity

    // Last frame's transforms, for hit testing.
    private var headMatrix = float4x4.identity
    private var bodyMatrix = float4x4.identity

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 4
        view.clearColor = MTLClearColor(red: 0.85, green: 0.83, blue: 0.96, alpha: 1)
        let formats = Pipelines.Formats(color: view.colorPixelFormat, depth: view.depthStencilPixelFormat, samples: view.sampleCount)
        #if DEBUG && targetEnvironment(simulator)
        // Shaders compile from source here, so edits show up without a rebuild.
        let reloader = ShaderReloader(device: device, formats: formats)
        guard let pipelines = reloader.initial ?? device.makeDefaultLibrary().flatMap({ Pipelines(library: $0, device: device, formats: formats) })
        else { return nil }
        shaderReloader = reloader
        #else
        guard let library = device.makeDefaultLibrary(), let pipelines = Pipelines(library: library, device: device, formats: formats) else { return nil }
        #endif
        self.device = device
        self.queue = queue
        self.pipelines = pipelines

        func depthState(compare: MTLCompareFunction, write: Bool) -> any MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)!
        }
        depthWrite = depthState(compare: .less, write: true)
        depthRead = depthState(compare: .less, write: false)
        depthNone = depthState(compare: .always, write: false)

        func upload(_ mesh: MeshData) -> GPUMesh {
            let vertices = mesh.vertices
            return GPUMesh(
                vertices: device.makeBuffer(bytes: vertices, length: MemoryLayout<MeshVertex>.stride * vertices.count)!,
                indices: device.makeBuffer(bytes: mesh.indices, length: MemoryLayout<UInt32>.stride * mesh.indices.count)!,
                count: mesh.indices.count)
        }
        head = upload(Creature.head())
        body = upload(Creature.body())
        tail = upload(Creature.tail())
        arm = upload(Creature.arm())
        foot = upload(Creature.foot())
        leaf = upload(Creature.leaf())
        stem = upload(Creature.stem())
        earIndices = device.makeBuffer(bytes: earBender.indices, length: MemoryLayout<UInt32>.stride * earBender.indices.count)!
        let earLength = MemoryLayout<MeshVertex>.stride * earBender.basePositions.count
        earVertices = (0..<Self.inFlight).map { _ in
            (0..<2).map { _ in device.makeBuffer(length: earLength, options: .storageModeShared)! }
        }
        particles = device.makeBuffer(bytes: Self.particleField(), length: MemoryLayout<float4>.stride * Self.particleCount)!
        super.init()
        view.delegate = self
        #if DEBUG && targetEnvironment(simulator)
        shaderReloader.onReload = { [weak self] in self?.pipelines = $0 }
        #endif
    }

    // MARK: Layout

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        viewSize = view.bounds.size
        pixelScale = Float(view.contentScaleFactor)
        camera = nil
        layoutCamera()
    }

    /// Fit the character (floor to ear tips, about 2.15 tall and 1.7 wide)
    /// in the band between the top bar and the dock.
    private func layoutCamera() {
        let width = Float(max(1, viewSize.width))
        let height = Float(max(1, viewSize.height))
        let aspect = width / height
        let top = min(chrome.top, height * 0.25)
        // A 12 pt gap keeps the feet and contact shadow clear of the bubble.
        // The keyboard can push the overlay most of the way up.
        let bottom = min(max(0, height - chrome.bottom + 12), height * 0.85 - top)
        let band = max(0.15, (height - top - bottom) / height)
        // A little taller than the character, so the contact shadow fits too.
        let fitHeight = 2.45 / band
        let fitWidth: Float = 1.85
        let distanceForHeight = fitHeight / 2 / tan(fov / 2)
        let distanceForWidth = fitWidth / 2 / tan(fov / 2) / aspect
        let distance = min(32, max(distanceForHeight, distanceForWidth, 4.2))
        let halfHeight = distance * tan(fov / 2)
        // Put the character's middle at the middle of the free band.
        let bandCenterNDC = (bottom - top) / height
        let goal = float2(distance, 0.1 - bandCenterNDC * halfHeight)
        cameraGoal = goal
        // The first layout (and a resize) places the camera at once.
        if camera == nil { camera = goal }
        applyCamera()
    }

    /// Eases the camera toward its goal.
    private func stepCamera(_ dt: Float) {
        guard let goal = cameraGoal, let current = camera, current != goal else { return }
        // Critically damped feel, settling in about 0.4 s.
        let next = mix(current, goal, t: float2(repeating: 1 - exp(-dt * 9)))
        camera = simd_distance(next, goal) < 0.002 ? goal : next
        applyCamera()
    }

    private func applyCamera() {
        guard let camera else { return }
        let aspect = Float(max(1, viewSize.width)) / Float(max(1, viewSize.height))
        cameraTarget = [0, camera.y, 0]
        cameraPosition = [0, camera.y + 0.35, camera.x]
        let projection = float4x4.perspective(fovY: fov, aspect: aspect, near: 0.1, far: 50)
        viewProjection = projection * .lookAt(eye: cameraPosition, target: cameraTarget)
        // The backdrop halo sits behind the head.
        let head = viewProjection * float4(0, 0.15, 0, 1)
        backdropCenter = [0.5, head.y / head.w * 0.5 + 0.5]
    }

    // MARK: Hit testing

    /// Whether a point in view coordinates (points, y down) lands on the character.
    func hits(_ point: CGPoint) -> Bool {
        let ndc = float2(Float(point.x / max(1, viewSize.width)) * 2 - 1, 1 - Float(point.y / max(1, viewSize.height)) * 2)
        let inverse = viewProjection.inverse
        let near = inverse.transformPoint([ndc.x, ndc.y, 0])
        let far = inverse.transformPoint([ndc.x, ndc.y, 1])
        // The head and body as ellipsoids in their own spaces.
        let headRadii = float3(0.69, 0.54, 0.56)
        let bodyRadii = float3(0.37, 0.36, 0.33)
        return Self.rayHitsEllipsoid(near, far, headMatrix.inverse, center: .zero, radii: headRadii)
            || Self.rayHitsEllipsoid(near, far, bodyMatrix.inverse, center: [0, 0.36, 0], radii: bodyRadii)
    }

    private static func rayHitsEllipsoid(_ near: float3, _ far: float3, _ toLocal: float4x4, center: float3, radii: float3) -> Bool {
        let o = (toLocal.transformPoint(near) - center) / radii
        let d = (toLocal.transformPoint(far) - center) / radii - o
        let a = dot(d, d)
        let b = 2 * dot(o, d)
        let c = dot(o, o) - 1
        return b * b - 4 * a * c >= 0
    }

    // MARK: Frame

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.1, now - lastTime))
        lastTime = now
        let time = Float(now - startTime)
        #if DEBUG && targetEnvironment(simulator)
        shaderReloader.poll(at: now)
        #endif
        let frame = update(dt)
        stepCamera(dt)

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        frameSemaphore.wait()
        frameIndex = (frameIndex + 1) % Self.inFlight
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            frameSemaphore.signal()
            return
        }
        let semaphore = frameSemaphore
        commands.addCompletedHandler { _ in semaphore.signal() }

        let palette = Palette.of(frame.theme)
        var uniforms = frameUniforms(palette: palette, time: time)
        encodeBackdrop(encoder, palette: palette, time: time)
        encodeCharacter(encoder, pose: frame.pose, time: time, uniforms: &uniforms, palette: palette)
        encodeParticles(encoder, palette: palette, time: time, uniforms: &uniforms)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private func frameUniforms(palette: Palette, time: Float) -> FrameUniforms {
        let forward = normalize(cameraTarget - cameraPosition)
        let right = normalize(cross(forward, [0, 1, 0]))
        let up = cross(right, forward)
        var u = FrameUniforms()
        u.viewProjection = viewProjection
        u.cameraPosition = float4(cameraPosition, 1)
        u.cameraRight = float4(right, 0)
        u.cameraUp = float4(up, 0)
        u.cameraForward = float4(forward, 0)
        // Key light warm from the upper left, two coloured rims from behind.
        u.lightDirection = (float4(normalize(float3(-2.4, 3.2, 3.4)), 0), float4(normalize(float3(2.8, 1.8, -2.6)), 0), float4(normalize(float3(-2.8, 0.6, -2.2)), 0))
        u.lightColor = (float4(linearColor(0xFFF1E2) * palette.key, 0), float4(palette.rimA * 2.6, 0), float4(palette.rimB * 2.0, 0))
        u.hemiSky = float4(palette.hemiSky * palette.hemi, 0)
        u.hemiGround = float4(palette.hemiGround * palette.hemi, 0)
        // Fine grain; a little under the web's 0.0016, which reads gritty at 3x.
        u.fuzz = float4(linearColor(0xFFF1F6), 0.0011)
        u.params = [0.55, 1.05, time, pixelScale]
        u.resolution = [Float(viewSize.width) * pixelScale, Float(viewSize.height) * pixelScale, 0, 0]
        return u
    }

    private func encodeBackdrop(_ encoder: any MTLRenderCommandEncoder, palette: Palette, time: Float) {
        var u = BackdropUniforms()
        u.top = float4(palette.top, 0)
        u.bottom = float4(palette.bottom, 0)
        u.glow = float4(palette.glow, 0)
        u.glow2 = float4(palette.glow2, 0)
        u.floorColor = float4(palette.floor, 0)
        u.center = [backdropCenter.x, backdropCenter.y, palette.stars, time]
        u.resolution = [Float(viewSize.width), Float(viewSize.height), 0, 0]
        encoder.setRenderPipelineState(pipelines.backdrop)
        encoder.setDepthStencilState(depthNone)
        encoder.setFragmentBytes(&u, length: MemoryLayout<BackdropUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private struct Material {
        var color: float3 = .one
        var roughness: Float = 0.78
        var sheen: float3 = linearColor(0xFFF4F8)
        var sheenRoughness: Float = 0.42
        var emissive: float3 = .zero
        var clearcoat: Float = 0
        var clearcoatRoughness: Float = 0.5
        var face = false
        var plush = true

        static let plush = Material()
        static let plushFace = Material(face: true)
    }

    private func encodeCharacter(_ encoder: any MTLRenderCommandEncoder, pose: CharacterPose, time: Float, uniforms: inout FrameUniforms, palette: Palette) {
        let b = pose.body
        encoder.setRenderPipelineState(pipelines.lit)
        encoder.setDepthStencilState(depthWrite)
        encoder.setCullMode(.back)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        var face = faceUniforms(pose.face, time: time)
        encoder.setFragmentBytes(&face, length: MemoryLayout<FaceUniforms>.stride, index: 3)

        func draw(_ mesh: GPUMesh, _ model: float4x4, _ material: Material = .plush) {
            drawIndexed(encoder, vertices: mesh.vertices, indices: mesh.indices, count: mesh.count, model: model, material: material)
        }

        let lift = float4x4(translation: [0, max(b.lift, -0.05), 0])
        let widen = 1 / b.stretch.squareRoot()
        // The body follows the head a little; the neck takes the rest.
        let squash = lift * .compose([0, Creature.floorY, 0], .euler(b.pitch * 0.22, b.yaw * 0.3, b.roll * 0.35, .yxz), [widen, b.stretch, widen])
        bodyMatrix = squash
        draw(body, squash)
        draw(tail, squash * float4x4(translation: [0, 0.2, -0.31]))
        for (index, side) in [Float(-1), 1].enumerated() {
            let a = b.arms[index]
            draw(arm, squash * .compose([side * 0.255, 0.47, 0.05], .euler(-a.swing, 0, side * (0.32 + a.raise), .xzy)))
        }
        // Feet stay planted: they lift with hops but never squash.
        for side in [Float(-1), 1] {
            draw(foot, lift * .compose([side * 0.16, Creature.floorY + 0.055, 0.1], .rotationY(side * 0.25)))
        }

        let headGroup = squash * .compose([0, Creature.neckY, 0], .euler(b.pitch * 0.85, b.yaw * 0.75, b.roll * 0.7, .yxz))
        headMatrix = headGroup * float4x4(translation: [0, Creature.headUp, 0])
        draw(head, headMatrix, .plushFace)

        // Ears: curled on the CPU into this frame's buffers.
        for (index, side) in [Float(-1), 1].enumerated() {
            let buffer = earVertices[frameIndex][index]
            earBender.bend(b.ears[index].bend, into: buffer.contents().assumingMemoryBound(to: MeshVertex.self))
            var base = Creature.sculptHead(normalize(float3(side * 0.5, 0.86, -0.1))) * 0.9
            base.y += Creature.headUp
            let model = headGroup * .compose(base, .euler(-0.18, side * 0.12, -side * b.ears[index].spread))
            drawIndexed(encoder, vertices: buffer, indices: earIndices, count: earBender.indices.count, model: model, material: .plush)
        }

        // Sprout, glowing while an idea grows.
        var top = Creature.sculptHead(normalize(float3(0, 1, 0.12))) * 0.97
        top.y += Creature.headUp
        let sprout = headGroup * .compose(top, .euler(0.12, 0, b.sprout))
        var sproutMaterial = Material(
            color: linearColor(0x7DDBA8), roughness: 0.45, sheen: linearColor(0xE6FFF0) * 0.5, sheenRoughness: 1,
            emissive: linearColor(0x6CFFB8) * b.glow * 0.85, clearcoat: 0.6, clearcoatRoughness: 0.3, plush: false)
        sproutMaterial.face = false
        encoder.setCullMode(.none)
        draw(stem, sprout, sproutMaterial)
        for side in [Float(-1), 1] {
            let leafModel = sprout * .compose([0.015, 0.13, 0], .euler(side * 0.15, side < 0 ? .pi : 0, 0.45), float3(repeating: side < 0 ? 0.85 : 1))
            draw(leaf, leafModel, sproutMaterial)
        }

        // Contact shadow: tightens and darkens as the body comes closer to the floor.
        let height = max(0, b.lift + 0.03)
        let spread = 1 + height * 1.4
        var shadow = FlatUniforms()
        shadow.model = .compose([0, Creature.floorY + 0.002, 0], .rotationX(-.pi / 2), [1.6 * spread, 1.0 * spread, 1])
        shadow.color = float4(palette.shadow, palette.shadowStrength / (1 + height * 4))
        shadow.params = [0, 0.62, 0, 0]
        encoder.setRenderPipelineState(pipelines.shadow)
        encoder.setDepthStencilState(depthRead)
        encoder.setVertexBytes(&shadow, length: MemoryLayout<FlatUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&shadow, length: MemoryLayout<FlatUniforms>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        if b.glow > 0.01 {
            var halo = FlatUniforms()
            halo.model = sprout * .compose([0.015, 0.14, 0], .identity, float3(repeating: 0.38 + b.glow * 0.2))
            halo.color = float4(linearColor(0x9DFFD0), b.glow * 0.75)
            halo.params = [1, 1, 0, 0]
            encoder.setRenderPipelineState(pipelines.halo)
            encoder.setVertexBytes(&halo, length: MemoryLayout<FlatUniforms>.stride, index: 2)
            encoder.setFragmentBytes(&halo, length: MemoryLayout<FlatUniforms>.stride, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private func drawIndexed(_ encoder: any MTLRenderCommandEncoder, vertices: any MTLBuffer, indices: any MTLBuffer, count: Int, model: float4x4, material: Material) {
        var u = DrawUniforms()
        u.model = model
        u.normalMatrix = model.normalMatrix
        u.color = float4(material.color, material.roughness)
        u.sheen = float4(material.sheen, material.sheenRoughness)
        u.emissive = float4(material.emissive, material.clearcoat)
        u.flags = [material.face ? 1 : 0, material.plush ? 1 : 0, material.clearcoatRoughness, 0]
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32, indexBuffer: indices, indexBufferOffset: 0)
    }

    private func encodeParticles(_ encoder: any MTLRenderCommandEncoder, palette: Palette, time: Float, uniforms: inout FrameUniforms) {
        var u = ParticleUniforms()
        u.colorA = float4(palette.particles.0, palette.particleOpacity)
        u.colorB = float4(palette.particles.1, palette.particleOpacity)
        u.params = [time, pixelScale, 3.4, 0]
        encoder.setRenderPipelineState(pipelines.particle)
        encoder.setDepthStencilState(depthRead)
        encoder.setVertexBuffer(particles, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setVertexBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 2)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.particleCount)
    }

    private func faceUniforms(_ face: FacePose, time: Float) -> FaceUniforms {
        var u = FaceUniforms()
        u.eyeL = [face.eyeOpen.x, face.eyeHappy, face.lidAngry, face.lidSad]
        u.eyeR = [face.eyeOpen.y, face.eyeHappy, face.lidAngry, face.lidSad]
        u.eyeMisc = [face.eyeScale, face.gaze.x, face.gaze.y, face.brow]
        u.mouth = [face.mouthOpen, face.mouthSpread, face.mouthTeeth, face.mouthSmile]
        u.mouthMisc = [face.mouthSkew, face.blush, face.browTilt, face.pupil]
        u.faceFx = [face.sparkle, face.tears, time, 0]
        u.ink = float4(linearColor(0x2A2343), 0)
        u.irisDeep = float4(linearColor(0x1F3D99), 0)
        u.irisLight = float4(linearColor(0x74E0FF), 0)
        u.mouthInside = float4(linearColor(0x7A2E45), 0)
        u.tongue = float4(linearColor(0xFF8DA1), 0)
        u.blushColor = float4(linearColor(0xFF8FA3), 0)
        u.nose = float4(linearColor(0xF2788F), 0)
        return u
    }

    /// A loose shell of motes around the character, keeping its silhouette clear.
    private static func particleField() -> [float4] {
        var state: Int64 = 7
        func random() -> Float {
            state = (state * 16807) % 2_147_483_647
            return Float(Double(state - 1) / 2_147_483_646)
        }
        return (0..<particleCount).map { _ in
            let angle = random() * .pi * 2
            let radius = 1.1 + random() * 2.2
            let x = cos(angle) * radius * 1.3
            let y = random() * 3.4
            let z = sin(angle) * radius * 0.6 - 1.2
            return float4(x, y, z, random())
        }
    }
}
