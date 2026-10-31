import Foundation

/// Face pose in the painted face's own units. All values are continuous so
/// the behavior layer can blend expressions, blinks and lip sync freely.
public struct FacePose: Sendable, Equatable {
    /// Per-eye lid opening, 0 closed ... 1 open (blinks multiply into this).
    public var eyeOpen: SIMD2<Float> = [1, 1]
    /// Lower-lid crescent ("^ ^" smiling eyes), 0...1.
    public var eyeHappy: Float = 0
    /// Inner-top lid cut (anger, determination), 0...1.
    public var lidAngry: Float = 0
    /// Outer-top lid cut (sadness, worry), 0...1.
    public var lidSad: Float = 0
    /// Eye size multiplier (surprise > 1).
    public var eyeScale: Float = 1
    /// Gaze inside the eye, -1...1 on each axis.
    public var gaze: SIMD2<Float> = .zero
    /// Pupil size, 0.7 small (surprise) ... 1.3 large (affection).
    public var pupil: Float = 1
    public var mouthOpen: Float = 0
    /// -1 rounded ... 1 spread.
    public var mouthSpread: Float = 0
    public var mouthTeeth: Float = 0
    /// Curvature, -1 frown ... 1 smile.
    public var mouthSmile: Float = 0.6
    /// Asymmetry, -1...1 (smirk, "hmm").
    public var mouthSkew: Float = 0
    /// Brow raise, 0...1; brows fade in with raise or tilt.
    public var brow: Float = 0
    /// Brow tilt: > 0 inner ends up (worry), < 0 inner ends down (anger).
    public var browTilt: Float = 0
    public var blush: Float = 0
    /// Heart-shaped highlights (loving), 0...1.
    public var sparkle: Float = 0
    /// Tears welling on the lower lid (crying), 0...1.
    public var tears: Float = 0

    public init() {}
}

public struct EarPose: Sendable, Equatable {
    /// Lean away from upright, radians (droopy ears fall outward).
    public var spread: Float
    /// Curl along the ear, radians: > 0 tips back, < 0 tips forward.
    public var bend: Float
}

public struct ArmPose: Sendable, Equatable {
    /// Outward / upward lift from hanging, radians.
    public var raise: Float
    /// Forward (+) or back swing, radians.
    public var swing: Float
}

/// Whole-body pose. Head angles are split between the head and the body.
public struct BodyPose: Sendable, Equatable {
    public var yaw: Float = 0
    public var pitch: Float = 0
    public var roll: Float = 0
    /// Vertical offset (hops, bobbing), body units.
    public var lift: Float = 0
    /// Squash and stretch, 1 neutral; volume is preserved.
    public var stretch: Float = 1
    public var ears: [EarPose] = [EarPose(spread: 0.32, bend: 0.2), EarPose(spread: 0.32, bend: 0.2)]
    public var arms: [ArmPose] = [ArmPose(raise: 0, swing: 0), ArmPose(raise: 0, swing: 0)]
    /// Sprout sway, radians.
    public var sprout: Float = 0
    /// Sprout glow, 0...1 ("an idea is growing" while thinking).
    public var glow: Float = 0

    public init() {}
}

public struct CharacterPose: Sendable, Equatable {
    public var face: FacePose
    public var body: BodyPose

    public init(face: FacePose = FacePose(), body: BodyPose = BodyPose()) {
        self.face = face
        self.body = body
    }
}
