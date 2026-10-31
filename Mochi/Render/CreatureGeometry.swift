import Foundation
import simd

/// One vertex as the shaders read it (four packed float3, 48 bytes).
struct MeshVertex {
    var position: (Float, Float, Float)
    var normal: (Float, Float, Float)
    var color: (Float, Float, Float)
    var faceDir: (Float, Float, Float)

    init(position p: float3, normal n: float3 = .zero, color c: float3 = .one, faceDir f: float3 = .zero) {
        position = (p.x, p.y, p.z)
        normal = (n.x, n.y, n.z)
        color = (c.x, c.y, c.z)
        faceDir = (f.x, f.y, f.z)
    }
}

/// Indexed triangle mesh on the CPU.
struct MeshData {
    var positions: [float3] = []
    var normals: [float3] = []
    var colors: [float3] = []
    var faceDirs: [float3] = []
    var indices: [UInt32] = []

    var vertices: [MeshVertex] {
        positions.indices.map { i in
            MeshVertex(
                position: positions[i],
                normal: i < normals.count ? normals[i] : .zero,
                color: i < colors.count ? colors[i] : .one,
                faceDir: i < faceDirs.count ? faceDirs[i] : .zero)
        }
    }

    /// Weld vertices that share a position (three.js `mergeVertices`), so
    /// seams and poles shade smoothly.
    mutating func weld() {
        var map: [SIMD3<Int32>: UInt32] = [:]
        var remap = [UInt32](repeating: 0, count: positions.count)
        var kept: [float3] = []
        for (i, p) in positions.enumerated() {
            let key = SIMD3<Int32>(Int32((p.x * 1e5).rounded()), Int32((p.y * 1e5).rounded()), Int32((p.z * 1e5).rounded()))
            if let existing = map[key] {
                remap[i] = existing
            } else {
                let index = UInt32(kept.count)
                map[key] = index
                remap[i] = index
                kept.append(p)
            }
        }
        positions = kept
        indices = indices.map { remap[Int($0)] }
        normals = []
        colors = []
        faceDirs = []
    }

    /// Area-weighted smooth normals (three.js `computeVertexNormals`).
    mutating func computeNormals() {
        var accumulated = [float3](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = cross(positions[c] - positions[b], positions[a] - positions[b])
            accumulated[a] += n
            accumulated[b] += n
            accumulated[c] += n
        }
        normals = accumulated.map { length($0) > 0 ? normalize($0) : float3(0, 1, 0) }
    }

    mutating func tint(_ colorAt: (float3) -> float3) {
        colors = positions.map(colorAt)
    }
}

// MARK: - Primitive builders (three.js conventions)

/// three.js `SphereGeometry` grid, welded.
func sphere(radius: Float = 1, widthSegments: Int, heightSegments: Int) -> MeshData {
    var mesh = MeshData()
    var grid: [[UInt32]] = []
    for iy in 0...heightSegments {
        let v = Float(iy) / Float(heightSegments)
        var row: [UInt32] = []
        for ix in 0...widthSegments {
            let u = Float(ix) / Float(widthSegments)
            let phi = u * 2 * .pi
            let theta = v * .pi
            mesh.positions.append(float3(-radius * cos(phi) * sin(theta), radius * cos(theta), radius * sin(phi) * sin(theta)))
            row.append(UInt32(mesh.positions.count - 1))
        }
        grid.append(row)
    }
    for iy in 0..<heightSegments {
        for ix in 0..<widthSegments {
            let a = grid[iy][ix + 1], b = grid[iy][ix], c = grid[iy + 1][ix], d = grid[iy + 1][ix + 1]
            if iy != 0 { mesh.indices += [a, b, d] }
            if iy != heightSegments - 1 { mesh.indices += [b, c, d] }
        }
    }
    mesh.weld()
    return mesh
}

/// three.js `LatheGeometry` around +Y, welded.
func lathe(_ points: [float2], segments: Int) -> MeshData {
    var mesh = MeshData()
    for i in 0...segments {
        let phi = Float(i) / Float(segments) * 2 * .pi
        for p in points {
            mesh.positions.append(float3(p.x * sin(phi), p.y, p.x * cos(phi)))
        }
    }
    let n = UInt32(points.count)
    for i in 0..<UInt32(segments) {
        for j in 0..<(n - 1) {
            let base = j + i * n
            let a = base, b = base + n, c = base + n + 1, d = base + 1
            mesh.indices += [a, b, d, c, d, b]
        }
    }
    mesh.weld()
    return mesh
}

/// three.js `SplineCurve` (uniform Catmull-Rom) sampled into `divisions + 1` points.
func splinePoints(_ points: [float2], divisions: Int) -> [float2] {
    func catmullRom(_ t: Float, _ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float) -> Float {
        let v0 = (p2 - p0) * 0.5
        let v1 = (p3 - p1) * 0.5
        let t2 = t * t
        let t3 = t * t2
        return (2 * p1 - 2 * p2 + v0 + v1) * t3 + (-3 * p1 + 3 * p2 - 2 * v0 - v1) * t2 + v0 * t + p1
    }
    let count = points.count
    return (0...divisions).map { d in
        let p = Float(count - 1) * Float(d) / Float(divisions)
        let i = min(Int(p), count - 1)
        let w = p - Float(i)
        let p0 = points[i == 0 ? i : i - 1]
        let p1 = points[i]
        let p2 = points[i > count - 2 ? count - 1 : i + 1]
        let p3 = points[i > count - 3 ? count - 1 : i + 2]
        return float2(catmullRom(w, p0.x, p1.x, p2.x, p3.x), catmullRom(w, p0.y, p1.y, p2.y, p3.y))
    }
}

/// three.js `CapsuleGeometry` profile, lathed.
func capsule(radius: Float, length: Float, capSegments: Int, radialSegments: Int) -> MeshData {
    var profile: [float2] = []
    for i in 0...capSegments {
        let a = -Float.pi / 2 + Float(i) / Float(capSegments) * (Float.pi / 2)
        profile.append(float2(radius * cos(a), -length / 2 + radius * sin(a)))
    }
    for i in 0...capSegments {
        let a = Float(i) / Float(capSegments) * (Float.pi / 2)
        profile.append(float2(radius * cos(a), length / 2 + radius * sin(a)))
    }
    profile[0].x = 0
    profile[profile.count - 1].x = 0
    return lathe(profile, segments: radialSegments)
}

/// A tube along a quadratic Bézier, with parallel-transported frames.
func tube(_ p0: float3, _ p1: float3, _ p2: float3, segments: Int, radius: Float, radialSegments: Int) -> MeshData {
    var mesh = MeshData()
    func point(_ t: Float) -> float3 { (1 - t) * (1 - t) * p0 + 2 * (1 - t) * t * p1 + t * t * p2 }
    func tangent(_ t: Float) -> float3 { normalize(2 * (1 - t) * (p1 - p0) + 2 * t * (p2 - p1)) }
    var normal = normalize(cross(tangent(0), float3(0, 0, 1)))
    for i in 0...segments {
        let t = Float(i) / Float(segments)
        let T = tangent(t)
        normal = normalize(normal - dot(normal, T) * T)
        let binormal = cross(T, normal)
        let center = point(t)
        for j in 0...radialSegments {
            let a = Float(j) / Float(radialSegments) * 2 * .pi
            let n = -cos(a) * normal + sin(a) * binormal
            mesh.positions.append(center + radius * n)
            mesh.normals.append(n)
        }
    }
    let ring = UInt32(radialSegments + 1)
    for i in 1...UInt32(segments) {
        for j in 1...UInt32(radialSegments) {
            let a = ring * (i - 1) + (j - 1), b = ring * i + (j - 1), c = ring * i + j, d = ring * (i - 1) + j
            mesh.indices += [a, b, d, b, c, d]
        }
    }
    return mesh
}

// MARK: - Mochi's parts

enum Creature {
    static let floorY: Float = -1
    static let headRadius: Float = 0.6
    /// Neck pivot above the floor, inside the squash group.
    static let neckY: Float = 0.6
    /// Head center above the neck pivot.
    static let headUp: Float = 0.42
    static let earLength: Float = 0.6
    static let earWidth: Float = 0.12
    static let earRings = 28
    static let earSides = 28

    static let fur = linearColor(0xFFF7F0)
    static let belly = linearColor(0xFFFFFF)
    static let innerEar = linearColor(0xFFB4C2)

    /// Head shape from a unit direction: wide mochi cheeks, a soft flat face.
    static func sculptHead(_ d: float3) -> float3 {
        let cheeks = smoothstep(0.3, -0.5, d.y) * (1 - 0.4 * abs(d.z))
        let x = d.x * 1.1 * (1 + 0.075 * cheeks)
        var y = d.y * 0.9
        if d.y < 0 { y *= 0.95 }
        let z = d.z * (d.z > 0 ? 0.92 : 0.97) * (1 + 0.04 * cheeks)
        return float3(x, y, z) * headRadius
    }

    static func head() -> MeshData {
        var mesh = sphere(widthSegments: 160, heightSegments: 112)
        mesh.faceDirs = mesh.positions.map { normalize($0) }
        mesh.colors = mesh.faceDirs.map { d in
            // Baked occlusion under the chin, where the head meets the body.
            fur * (1 - 0.22 * smoothstep(-0.55, -0.98, d.y))
        }
        mesh.positions = mesh.faceDirs.map(sculptHead)
        mesh.computeNormals()
        return mesh
    }

    static func body() -> MeshData {
        let outline: [float2] = [
            [0, 0.015], [0.17, 0.02], [0.28, 0.06], [0.345, 0.15], [0.365, 0.27],
            [0.345, 0.39], [0.29, 0.5], [0.2, 0.61], [0.09, 0.69], [0, 0.71],
        ]
        var points = splinePoints(outline, divisions: 90)
        points[0].x = 0
        points[points.count - 1].x = 0
        var mesh = lathe(points, segments: 96)
        mesh.positions = mesh.positions.map { float3($0.x, $0.y, $0.z * 0.9) }
        mesh.colors = mesh.positions.map { p in
            let phi = atan2(p.x, p.z)
            let bellyAmount = 1 - smoothstep(0.7, 1, simd_length(float2(phi / 1.0, (p.y - 0.27) / 0.22)))
            var color = simd_mix(fur, belly, float3(repeating: bellyAmount))
            let occlusion = (1 - 0.32 * smoothstep(0.46, 0.68, p.y)) * (1 - 0.18 * smoothstep(0.12, 0.02, p.y))
            color *= occlusion
            return color
        }
        mesh.computeNormals()
        return mesh
    }

    static func tail() -> MeshData {
        var mesh = sphere(radius: 0.11, widthSegments: 28, heightSegments: 20)
        mesh.tint { p in fur * (0.97 + 0.03 * normalize(p).z) }
        mesh.computeNormals()
        return mesh
    }

    static func arm() -> MeshData {
        var mesh = capsule(radius: 0.074, length: 0.15, capSegments: 10, radialSegments: 20)
        mesh.positions = mesh.positions.map { float3($0.x, $0.y - 0.115, $0.z * 0.92) }
        mesh.tint { p in fur * (1 - 0.12 * smoothstep(-0.02, 0.05, p.y)) }
        mesh.computeNormals()
        return mesh
    }

    static func foot() -> MeshData {
        var mesh = sphere(widthSegments: 32, heightSegments: 20)
        mesh.positions = mesh.positions.map { $0 * float3(0.125, 0.07, 0.16) }
        mesh.tint { p in
            simd_mix(fur, innerEar, float3(repeating: smoothstep(-0.02, -0.06, p.y) * 0.6)) * (1 - 0.08 * smoothstep(0.02, 0.07, p.y))
        }
        mesh.computeNormals()
        return mesh
    }

    static func leaf() -> MeshData {
        var mesh = sphere(widthSegments: 24, heightSegments: 12)
        mesh.positions = mesh.positions.map { p in
            let u = (p.x + 1) / 2
            // Pointed at both ends, widest a third of the way along, slightly cupped.
            let width = pow(sin(.pi * u), 0.8) * (1 - 0.25 * u)
            return float3(u * 0.11, p.y * 0.012 + 0.012 * sin(.pi * u) * abs(p.z), p.z * 0.045 * width)
        }
        mesh.computeNormals()
        return mesh
    }

    static func stem() -> MeshData {
        tube([0, -0.02, 0], [0, 0.07, 0], [0.015, 0.13, 0], segments: 12, radius: 0.013, radialSegments: 8)
    }

    /// Ear at rest: a flattened, tapering capsule with a pink inner face.
    /// `ringT` holds each vertex's position along the ear for bending.
    static func ear() -> (mesh: MeshData, ringT: [Float]) {
        var mesh = MeshData()
        var ringT: [Float] = []
        for i in 0...earRings {
            let t = Float(i) / Float(earRings)
            // Wide in the middle, rounded at the tip, embedded at the base.
            let r = earWidth * (0.72 + 0.42 * sin(.pi * min(1, t * 1.05))) * max(0, 1 - pow(t, 5)).squareRoot()
            for j in 0..<earSides {
                let a = Float(j) / Float(earSides) * 2 * .pi
                let cx = sin(a)
                let cz = cos(a)
                // Front face slightly cupped, back rounded.
                let depth: Float = cz > 0 ? 0.42 : 0.55
                let cup: Float = cz > 0 ? 0.012 * (1 - cx * cx) * sin(.pi * t) : 0
                mesh.positions.append(float3(cx * r, t * earLength, cz * r * depth - cup))
                let inner = smoothstep(0.35, 0.7, cz) * smoothstep(0.08, 0.22, t) * smoothstep(0.98, 0.82, t) * smoothstep(0.92, 0.6, abs(cx))
                mesh.colors.append(simd_mix(fur, innerEar, float3(repeating: inner)) * (1 - 0.18 * smoothstep(0.15, 0, t)))
                ringT.append(t)
            }
        }
        let sides = UInt32(earSides)
        for i in 0..<UInt32(earRings) {
            for j in 0..<sides {
                let a = i * sides + j
                let a1 = i * sides + (j + 1) % sides
                let b = a + sides
                let b1 = a1 + sides
                mesh.indices += [a, a1, b, b, a1, b1]
            }
        }
        mesh.computeNormals()
        return (mesh, ringT)
    }
}

/// Curls an ear along its length, in place, each frame.
struct EarBender {
    let basePositions: [float3]
    let baseNormals: [float3]
    let ringT: [Float]
    let colors: [float3]
    let indices: [UInt32]

    init() {
        let (mesh, ringT) = Creature.ear()
        basePositions = mesh.positions
        baseNormals = mesh.normals
        colors = mesh.colors
        indices = mesh.indices
        self.ringT = ringT
    }

    /// Writes the bent ear into `out` (one `MeshVertex` per base vertex).
    func bend(_ amount: Float, into out: UnsafeMutablePointer<MeshVertex>) {
        let steps = Creature.earRings
        let length = Creature.earLength
        var cy = [Float](repeating: 0, count: steps + 1)
        var cz = [Float](repeating: 0, count: steps + 1)
        func angle(_ t: Float) -> Float { amount * pow(t, 1.4) }
        var y: Float = 0
        var z: Float = 0
        for i in 0...steps {
            cy[i] = y
            cz[i] = z
            let a = angle((Float(i) + 0.5) / Float(steps))
            y += cos(a) * length / Float(steps)
            z -= sin(a) * length / Float(steps)
        }
        for v in 0..<basePositions.count {
            let t = ringT[v]
            let f = t * Float(steps)
            let i = min(steps - 1, Int(f))
            let k = f - Float(i)
            let py = cy[i] + (cy[i + 1] - cy[i]) * k
            let pz = cz[i] + (cz[i + 1] - cz[i]) * k
            let a = angle(t)
            let s = sin(a)
            let c = cos(a)
            let base = basePositions[v]
            let by = base.y - t * length
            let n = baseNormals[v]
            // Offset from the centerline in the bent frame: d = (0, c, -s), ez = (0, s, c).
            out[v] = MeshVertex(
                position: float3(base.x, py + by * c + base.z * s, pz - by * s + base.z * c),
                normal: float3(n.x, n.y * c + n.z * s, -n.y * s + n.z * c),
                color: colors[v])
        }
    }
}
