import Foundation

/// Damped spring toward a target; stable for any frame time.
public struct Spring: Sendable {
    public var value: Float
    public var velocity: Float = 0
    /// Angular frequency, rad/s: how fast it reaches the target.
    public var frequency: Float
    /// 1 = critically damped, < 1 overshoots and wobbles.
    public var damping: Float

    public init(_ value: Float, frequency: Float = 8, damping: Float = 1) {
        self.value = value
        self.frequency = frequency
        self.damping = damping
    }

    @discardableResult
    public mutating func update(_ target: Float, _ dt: Float) -> Float {
        // Semi-implicit Euler, sub-stepped so long frames stay stable.
        let steps = max(1, Int((dt / 0.008).rounded(.up)))
        let h = dt / Float(steps)
        let w = frequency
        for _ in 0..<steps {
            let acceleration = w * w * (target - value) - 2 * damping * w * velocity
            velocity += acceleration * h
            value += velocity * h
        }
        return value
    }

    /// Add an instantaneous push (velocity units).
    public mutating func kick(_ amount: Float) {
        velocity += amount
    }
}

/// Exponential approach with a time constant, for slow blends.
@inline(__always)
public func approach(_ current: Float, _ target: Float, _ dt: Float, _ seconds: Float) -> Float {
    target + (current - target) * exp(-dt / max(seconds, 1e-4))
}

/// Seeded RNG (mulberry32), so behavior is reproducible in tests.
public struct Mulberry32: Sendable {
    private var state: UInt32

    public init(seed: UInt32) { state = seed }

    /// Uniform in [0, 1).
    public mutating func next() -> Float {
        state = state &+ 0x6D2B_79F5
        var t = state
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Float(Double(t ^ (t >> 14)) / 4_294_967_296)
    }
}

/// Smooth 1D value noise in -1...1.
@inline(__always)
public func noise(_ t: Float, _ seed: Float = 0) -> Float {
    let i = t.rounded(.down)
    let f = t - i
    func hash(_ n: Float) -> Float {
        let x = sin((n + seed * 101.3) * 127.1) * 43758.5453
        return (x - x.rounded(.down)) * 2 - 1
    }
    let u = f * f * (3 - 2 * f)
    return hash(i) * (1 - u) + hash(i + 1) * u
}

@inline(__always) func clamp(_ x: Float, _ lo: Float, _ hi: Float) -> Float { x < lo ? lo : x > hi ? hi : x }
