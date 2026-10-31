import Foundation

/// Expression targets an emotion pulls the face and body toward.
public struct Expression: Sendable, Equatable {
    public var smile: Float = 0.6
    public var eyeHappy: Float = 0
    public var lidAngry: Float = 0
    public var lidSad: Float = 0
    public var eyeScale: Float = 1
    public var eyeOpen: Float = 1
    public var brow: Float = 0
    public var browTilt: Float = 0
    public var blush: Float = 0
    public var mouthOpen: Float = 0
    public var mouthSpread: Float = 0
    public var skew: Float = 0
    /// Ears perked (+) or drooping (-), radians.
    public var ears: Float = 0
    /// Ear asymmetry, radians (confusion, thinking).
    public var earTilt: Float = 0
    /// Both arms up (+) or tucked in (-), radians.
    public var arms: Float = 0
    /// Right paw forward and up (paw to chin, a little "hi"), 0...1.3.
    public var armAsym: Float = 0
    /// Pupil size, 1 neutral.
    public var pupil: Float = 1
    /// Heart glints, 0...1.
    public var sparkle: Float = 0
    /// Tears, 0...1.
    public var tears: Float = 0
    public var roll: Float = 0
    public var pitch: Float = 0
    public var lift: Float = 0
    /// Gaze offset while holding this expression.
    public var gaze: SIMD2<Float> = .zero
    /// Rhythmic bounce (laughter), 0...1.
    public var bounce: Float = 0

    public init() {}

    fileprivate init(_ configure: (inout Expression) -> Void) {
        configure(&self)
    }

    nonisolated(unsafe) static let numericKeyPaths: [WritableKeyPath<Expression, Float>] = [
        \.smile, \.eyeHappy, \.lidAngry, \.lidSad, \.eyeScale, \.eyeOpen, \.brow, \.browTilt, \.blush,
        \.mouthOpen, \.mouthSpread, \.skew, \.ears, \.earTilt, \.arms, \.armAsym, \.pupil, \.sparkle,
        \.tears, \.roll, \.pitch, \.lift, \.bounce,
    ]

    /// Linear blend toward `other`.
    public func blended(with other: Expression, _ t: Float) -> Expression {
        var out = self
        for key in Self.numericKeyPaths { out[keyPath: key] += (other[keyPath: key] - self[keyPath: key]) * t }
        out.gaze += (other.gaze - gaze) * t
        return out
    }

    public static func preset(_ emotion: Emotion) -> Expression { presets[emotion]! }

    private static let presets: [Emotion: Expression] = [
        .neutral: Expression { $0.smile = 0.35 },
        .happy: Expression { $0.smile = 0.85; $0.eyeHappy = 0.12; $0.blush = 0.2; $0.ears = 0.1; $0.arms = 0.08 },
        .laughing: Expression {
            $0.smile = 1; $0.eyeHappy = 0.95; $0.blush = 0.5; $0.mouthOpen = 0.5; $0.ears = 0.18; $0.arms = 0.55
            $0.bounce = 1; $0.pitch = -0.06
        },
        .loving: Expression {
            $0.smile = 0.95; $0.eyeHappy = 0.2; $0.blush = 0.9; $0.sparkle = 1; $0.pupil = 1.15; $0.ears = 0.06
            $0.arms = 0.2; $0.roll = 0.09
        },
        .kissy: Expression {
            $0.smile = 0.2; $0.eyeHappy = 0.6; $0.blush = 0.75; $0.mouthSpread = -1; $0.mouthOpen = 0.14
            $0.eyeOpen = 0.6; $0.arms = 0.15
        },
        .winking: Expression { $0.smile = 0.9; $0.eyeHappy = 0.2; $0.skew = 0.5; $0.blush = 0.25; $0.roll = 0.07; $0.armAsym = 0.9 },
        .cool: Expression { $0.smile = 0.55; $0.skew = 0.6; $0.eyeOpen = 0.7; $0.lidAngry = 0.15; $0.pitch = -0.06; $0.ears = -0.04 },
        .confident: Expression {
            $0.smile = 0.7; $0.skew = 0.55; $0.eyeOpen = 0.86; $0.brow = 0.25; $0.pitch = -0.07; $0.ears = 0.1; $0.arms = -0.12
        },
        .relaxed: Expression { $0.smile = 0.65; $0.eyeHappy = 0.55; $0.eyeOpen = 0.8; $0.ears = -0.12; $0.roll = 0.06 },
        .delicious: Expression { $0.smile = 0.95; $0.eyeHappy = 0.85; $0.blush = 0.5; $0.skew = 0.3; $0.mouthOpen = 0.16; $0.arms = 0.3 },
        .silly: Expression { $0.smile = 0.9; $0.skew = 0.8; $0.eyeHappy = 0.4; $0.earTilt = 0.35; $0.roll = 0.13; $0.bounce = 0.4; $0.arms = 0.3 },
        .thinking: Expression {
            $0.smile = 0.15; $0.skew = 0.45; $0.brow = 0.3; $0.browTilt = 0.25; $0.earTilt = 0.25; $0.roll = 0.1
            $0.gaze = [0.55, 0.6]; $0.pitch = -0.05; $0.armAsym = 1.25
        },
        .sleepy: Expression { $0.smile = 0.3; $0.eyeOpen = 0.32; $0.ears = -0.45; $0.pitch = 0.09; $0.lift = -0.02; $0.arms = -0.1 },
        .embarrassed: Expression {
            $0.smile = 0.45; $0.eyeHappy = 0.3; $0.blush = 1; $0.gaze = [-0.35, -0.5]; $0.roll = -0.09; $0.ears = -0.3; $0.arms = -0.15
        },
        .confused: Expression { $0.smile = -0.1; $0.skew = -0.6; $0.brow = 0.3; $0.browTilt = 0.5; $0.earTilt = 0.45; $0.roll = -0.15 },
        .surprised: Expression {
            $0.smile = 0.1; $0.eyeScale = 1.14; $0.pupil = 0.78; $0.brow = 0.9; $0.mouthOpen = 0.42; $0.mouthSpread = -0.7
            $0.ears = 0.32; $0.arms = 0.4; $0.lift = 0.03
        },
        .shocked: Expression {
            $0.smile = -0.2; $0.eyeScale = 1.2; $0.pupil = 0.68; $0.brow = 1; $0.mouthOpen = 0.6; $0.mouthSpread = -0.5
            $0.ears = 0.42; $0.arms = 0.75; $0.lift = 0.04
        },
        .sad: Expression {
            $0.smile = -0.55; $0.lidSad = 0.5; $0.browTilt = 0.7; $0.pupil = 1.12; $0.ears = -0.65; $0.pitch = 0.11
            $0.lift = -0.02; $0.gaze = [0, -0.35]; $0.arms = -0.12
        },
        .crying: Expression {
            $0.smile = -0.8; $0.lidSad = 0.65; $0.eyeHappy = 0.35; $0.browTilt = 0.9; $0.tears = 1; $0.ears = -0.8
            $0.pitch = 0.13; $0.lift = -0.03; $0.arms = -0.05
        },
        .angry: Expression {
            $0.smile = -0.45; $0.lidAngry = 0.65; $0.browTilt = -0.9; $0.pupil = 0.85; $0.ears = -0.18; $0.pitch = 0.07; $0.arms = -0.2
        },
    ]
}

/// Lightweight sentence-level cue when the server sends no emotion (realtime
/// mode). Bilingual on purpose: Vietnamese first, English parity.
public enum EmotionCues {
    /// Whole-word, case-insensitive; ICU lookarounds, since `\b` is not
    /// reliable around Vietnamese letters.
    private static func words(_ alternatives: String...) -> NSRegularExpression {
        let pattern = "(?<![\\p{L}\\p{N}])(?:\(alternatives.joined(separator: "|")))(?![\\p{L}\\p{N}])"
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let cues: [(NSRegularExpression, Emotion)] = [
        (words("ha ?ha", "hihi", "hehe", "lol"), .laughing),
        (words("xin lỗi", "rất tiếc", "tiếc quá", "buồn", "sorry", "unfortunately", "sadly"), .sad),
        (words("wow", "ồ", "ôi", "trời ơi", "thật sao", "really", "no way"), .surprised),
        (words("tuyệt", "tuyệt vời", "chúc mừng", "giỏi quá", "great", "awesome", "congrat\\w*", "amazing", "wonderful"), .happy),
        (words("hmm+", "ừm+", "để xem", "để mình xem", "let me see", "let me think"), .thinking),
    ]

    public static func emotion(in text: String) -> Emotion? {
        let normalized = text.precomposedStringWithCanonicalMapping
        let range = NSRange(normalized.startIndex..., in: normalized)
        for (pattern, emotion) in cues where pattern.firstMatch(in: normalized, range: range) != nil {
            return emotion
        }
        return nil
    }

    /// The emotion of the first emoji Mochi knows in `text`. Chat models often
    /// open a reply with one even when the server sends no emotion event.
    public static func emotion(forEmojiIn text: String) -> Emotion? {
        for character in text {
            // The base scalar, without variation selector, skin tone or ZWJ tail.
            if let base = character.unicodeScalars.first, let emotion = emoji[base] { return emotion }
        }
        return nil
    }

    private static let emoji: [Unicode.Scalar: Emotion] = {
        let groups: [(String, Emotion)] = [
            ("😊🙂😄😃😀😁☺🤗✨🎉🥳", .happy),
            ("😂🤣😆😹", .laughing),
            ("🥰😍❤💕💖💗💞😻🫶", .loving),
            ("😘😗😙😚", .kissy),
            ("😉😜", .winking),
            ("😎", .cool),
            ("😏💪", .confident),
            ("😌🍵", .relaxed),
            ("😋🤤", .delicious),
            ("🤪😛😝", .silly),
            ("🤔🧐", .thinking),
            ("😴😪🥱💤", .sleepy),
            ("😳😅🙈", .embarrassed),
            ("😕🤨😵", .confused),
            ("😮😯😲", .surprised),
            ("😱🤯", .shocked),
            ("😢😞😔🥺☹🙁💔", .sad),
            ("😭", .crying),
            ("😠😡🤬💢", .angry),
            ("😐😶", .neutral),
        ]
        var map: [Unicode.Scalar: Emotion] = [:]
        for (characters, emotion) in groups {
            for scalar in characters.unicodeScalars { map[scalar] = emotion }
        }
        return map
    }()
}

/// Caption text without emoji (TTS display text may carry them).
public func strippingEmoji(_ text: String) -> String {
    let range = NSRange(text.startIndex..., in: text)
    let stripped = emojiPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private let emojiPattern = try! NSRegularExpression(pattern: "\\p{Extended_Pictographic}[\\x{FE0F}\\x{200D}\\x{1F3FB}-\\x{1F3FF}]*")
