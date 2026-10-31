import simd

typealias float2 = SIMD2<Float>
typealias float3 = SIMD3<Float>
typealias float4 = SIMD4<Float>

extension float4x4 {
    static let identity = matrix_identity_float4x4

    init(translation t: float3) {
        self = .identity
        columns.3 = float4(t, 1)
    }

    init(scale s: float3) {
        self = float4x4(diagonal: float4(s, 1))
    }

    static func rotationX(_ a: Float) -> float4x4 {
        let c = cos(a), s = sin(a)
        return float4x4(columns: ([1, 0, 0, 0], [0, c, s, 0], [0, -s, c, 0], [0, 0, 0, 1]))
    }

    static func rotationY(_ a: Float) -> float4x4 {
        let c = cos(a), s = sin(a)
        return float4x4(columns: ([c, 0, -s, 0], [0, 1, 0, 0], [s, 0, c, 0], [0, 0, 0, 1]))
    }

    static func rotationZ(_ a: Float) -> float4x4 {
        let c = cos(a), s = sin(a)
        return float4x4(columns: ([c, s, 0, 0], [-s, c, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]))
    }

    /// three.js Euler order: "XYZ" means Rx * Ry * Rz.
    enum EulerOrder { case xyz, yxz, xzy }

    static func euler(_ x: Float, _ y: Float, _ z: Float, _ order: EulerOrder = .xyz) -> float4x4 {
        switch order {
        case .xyz: return rotationX(x) * rotationY(y) * rotationZ(z)
        case .yxz: return rotationY(y) * rotationX(x) * rotationZ(z)
        case .xzy: return rotationX(x) * rotationZ(z) * rotationY(y)
        }
    }

    /// three.js object matrix: translate, rotate, scale.
    static func compose(_ position: float3 = .zero, _ rotation: float4x4 = .identity, _ scale: float3 = .one) -> float4x4 {
        float4x4(translation: position) * rotation * float4x4(scale: scale)
    }

    /// Right-handed perspective with Metal's 0...1 depth.
    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
        let y = 1 / tan(fovY / 2)
        let x = y / aspect
        let z = far / (near - far)
        return float4x4(columns: ([x, 0, 0, 0], [0, y, 0, 0], [0, 0, z, -1], [0, 0, z * near, 0]))
    }

    static func lookAt(eye: float3, target: float3, up: float3 = [0, 1, 0]) -> float4x4 {
        let z = normalize(eye - target)
        let x = normalize(cross(up, z))
        let y = cross(z, x)
        return float4x4(columns: (
            [x.x, y.x, z.x, 0],
            [x.y, y.y, z.y, 0],
            [x.z, y.z, z.z, 0],
            [-dot(x, eye), -dot(y, eye), -dot(z, eye), 1]))
    }

    /// Inverse transpose of the upper 3x3, for normals under non-uniform scale.
    var normalMatrix: float4x4 {
        let m = float3x3(columns.0.xyz, columns.1.xyz, columns.2.xyz)
        let n = m.inverse.transpose
        return float4x4(columns: (float4(n.columns.0, 0), float4(n.columns.1, 0), float4(n.columns.2, 0), [0, 0, 0, 1]))
    }

    func transformPoint(_ p: float3) -> float3 {
        let r = self * float4(p, 1)
        return r.xyz / r.w
    }
}

extension float4 {
    var xyz: float3 { float3(x, y, z) }
}

@inline(__always) func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

/// sRGB hex to linear color, like three.js `Color.set("#...")` with color management.
func linearColor(_ hex: UInt32) -> float3 {
    func channel(_ v: UInt32) -> Float {
        let c = Float(v) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return float3(channel((hex >> 16) & 0xFF), channel((hex >> 8) & 0xFF), channel(hex & 0xFF))
}
