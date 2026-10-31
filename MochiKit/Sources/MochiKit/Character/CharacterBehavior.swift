import Foundation
import simd

/// What the character is doing in the conversation.
public enum CharacterState: String, Sendable, CaseIterable {
    /// No call yet.
    case idle
    /// Call starting.
    case connecting
    /// Call open, nobody talking.
    case listening
    /// The user is talking.
    case hearing
    /// The user finished; the reply has not started playing.
    case thinking
    /// The reply is playing.
    case speaking
}

public struct BehaviorInput: Sendable {
    public var state: CharacterState
    /// Lip-sync shape for the audio being heard right now.
    public var mouth: MouthShape
    /// User's microphone level, 0...1.
    public var micLevel: Float
    /// Touch point in normalized view coordinates (-1...1, y up), when recent.
    public var pointer: SIMD2<Float>?
    public var reducedMotion: Bool

    public init(state: CharacterState, mouth: MouthShape = .rest, micLevel: Float = 0, pointer: SIMD2<Float>? = nil, reducedMotion: Bool = false) {
        self.state = state
        self.mouth = mouth
        self.micLevel = micLevel
        self.pointer = pointer
        self.reducedMotion = reducedMotion
    }
}

public enum Gesture: Sendable {
    case nod, hop, perk, wave, giggle
}

/// Default mood between replies: friendly, attentive.
private let baseline: Emotion = .happy

/// Procedural performance: blinks, saccades, eye-head coordination, breathing,
/// prosody-driven head motion, backchannel nods and spring physics. Layered
/// on top of an expression chosen by emotion and conversation state.
public final class CharacterBehavior {
    private var random: Mulberry32
    private var time: Float = 0
    public private(set) var emotion: Emotion = baseline
    private var emotionUntil: Float = 0
    private var emotionStart: Float = 0
    private var expression = Expression.preset(baseline)
    private var state: CharacterState = .idle

    // Eyes.
    private var gazeX = Spring(0, frequency: 34, damping: 1)
    private var gazeY = Spring(0, frequency: 34, damping: 1)
    private var saccadeAt: Float = 0
    private var saccade: SIMD2<Float> = .zero
    private var aversionUntil: Float = 0
    private var aversion: SIMD2<Float> = .zero
    private var blinkStart: Float = -1
    private var nextBlink: Float = 2
    private var doubleBlink = false

    // Head and body.
    private var yaw = Spring(0, frequency: 5, damping: 0.9)
    private var pitch = Spring(0, frequency: 6, damping: 0.75)
    private var roll = Spring(0, frequency: 5, damping: 0.85)
    private var lift = Spring(0, frequency: 7, damping: 0.55)
    private var stretch = Spring(1, frequency: 14, damping: 0.4)
    // Ears and arms are soft and lag the body: low damping, visible follow-through.
    private var earSpread = [Spring(0.32, frequency: 9, damping: 0.28), Spring(0.32, frequency: 9, damping: 0.28)]
    private var earBend = [Spring(0.2, frequency: 8, damping: 0.22), Spring(0.2, frequency: 8, damping: 0.22)]
    private var armRaise = [Spring(0, frequency: 10, damping: 0.45), Spring(0, frequency: 10, damping: 0.45)]
    private var armSwing = [Spring(0, frequency: 9, damping: 0.5), Spring(0, frequency: 9, damping: 0.5)]
    private var sproutSway = Spring(0, frequency: 11, damping: 0.16)
    private var waveUntil: Float = -1
    private var nextTwitch: Float = 3
    private var slowEnergy: Float = 0
    private var lastAccent: Float = 0
    private var lipActive: Float = 0
    private var glow: Float = 0

    // Listening.
    private var userTalk: Float = 0
    private var lastBackchannel: Float = 0

    public init(seed: UInt32 = 1) {
        random = Mulberry32(seed: seed)
        nextBlink = 1 + random.next() * 2
    }

    /// Show `emotion` for `seconds`, then drift back to the baseline mood.
    public func setEmotion(_ emotion: Emotion, seconds: Float = 5) {
        if emotion != self.emotion { emotionStart = time }
        self.emotion = emotion
        emotionUntil = time + seconds
    }

    /// A short gesture: a nod, a hop of excitement, ears up, a wave, a giggle.
    public func cue(_ gesture: Gesture) {
        switch gesture {
        case .nod:
            pitch.kick(1.6)
            for i in 0..<2 { earBend[i].kick(2.6) }
            sproutSway.kick(1.5)
        case .hop:
            lift.kick(0.9)
            stretch.kick(1.6)
            for i in 0..<2 {
                earSpread[i].kick(2.2)
                earBend[i].kick(-2)
                armRaise[i].kick(4)
            }
            sproutSway.kick(3)
        case .perk:
            for i in 0..<2 { earSpread[i].kick(-2.6) }
            stretch.kick(0.8)
        case .wave:
            waveUntil = time + 1.7
        case .giggle:
            setEmotion(.laughing, seconds: 1.6)
            cue(.hop)
            roll.kick(random.next() < 0.5 ? -0.8 : 0.8)
        }
    }

    public func update(_ dtIn: Float, _ input: BehaviorInput) -> CharacterPose {
        let dt = min(dtIn, 0.1)
        time += dt
        let t = time
        let motion: Float = input.reducedMotion ? 0.3 : 1

        if input.state != state { enter(input.state) }
        if t > emotionUntil && emotion != baseline { emotion = baseline }

        // Expression: emotion, tinted by what the conversation is doing.
        var target = Expression.preset(emotion)
        if state == .thinking && emotion == baseline {
            target = target.blended(with: .preset(.thinking), 0.8)
        }
        for key in Expression.numericKeyPaths {
            expression[keyPath: key] = approach(expression[keyPath: key], target[keyPath: key], dt, 0.16)
        }
        expression.gaze = [approach(expression.gaze.x, target.gaze.x, dt, 0.25), approach(expression.gaze.y, target.gaze.y, dt, 0.25)]
        let expr = expression
        let attentive: Float = state == .listening || state == .hearing ? 1 : 0

        // Lip sync weight: on while reply audio is audible.
        let mouth = input.mouth
        let talking = mouth.energy > 0.02
        lipActive = approach(lipActive, talking ? 1 : 0, dt, talking ? 0.03 : 0.25)
        let lip = lipActive

        // --- Eyes: saccades, aversion, pointer, blinks ---------------------------------
        let pointer = input.pointer
        if t >= saccadeAt {
            let listeningLike = attentive > 0 || state == .speaking
            let radius = (state == .idle && pointer == nil ? 0.55 : listeningLike ? 0.1 : 0.16) * (0.4 + 0.6 * motion)
            let angle = random.next() * .pi * 2
            let previous = saccade
            if state == .idle && pointer == nil && random.next() < 0.35 {
                saccade = .zero
            } else {
                saccade = [cos(angle) * radius * random.next(), sin(angle) * radius * 0.7 * random.next()]
            }
            saccadeAt = t + (listeningLike ? 0.5 + random.next() * 1.6 : 1.2 + random.next() * 3)
            // Large gaze shifts often carry a blink.
            if simd_length(saccade - previous) > 0.3 && random.next() < 0.5 { startBlink() }
        }
        var gazeTarget = saccade + expr.gaze
        if let pointer, state != .thinking {
            gazeTarget = [pointer.x * 0.75 + saccade.x * 0.3, pointer.y * 0.6 + saccade.y * 0.3]
        }
        if t < aversionUntil { gazeTarget = aversion }
        let gx = gazeX.update(clamp(gazeTarget.x, -1, 1), dt)
        let gy = gazeY.update(clamp(gazeTarget.y, -1, 1), dt)

        if blinkStart < 0 && t >= nextBlink { startBlink() }
        var blink: Float = 1
        if blinkStart >= 0 {
            let age = t - blinkStart
            let sleepy: Float = emotion == .sleepy ? 2.2 : 1
            let close = 0.055 * sleepy
            let hold = 0.03 * sleepy
            let open = 0.13 * sleepy
            if age < close {
                blink = 1 - age / close
            } else if age < close + hold {
                blink = 0
            } else if age < close + hold + open {
                blink = easeOut((age - close - hold) / open)
            } else {
                blink = 1
                blinkStart = -1
                if doubleBlink {
                    doubleBlink = false
                    nextBlink = t + 0.08
                } else {
                    // Humans blink every 2-6 s; a little more while speaking.
                    let base: Float = state == .speaking ? 2.2 : 3.2
                    nextBlink = t + base * (0.45 + random.next() * 1.1)
                    doubleBlink = random.next() < 0.15
                }
            }
        }
        var eyeOpen = SIMD2<Float>(repeating: expr.eyeOpen * blink)
        if emotion == .winking && t - emotionStart < 0.9 { eyeOpen.y *= 0.06 }

        // --- Head: follows the eyes, then prosody and listening on top -----------------------
        let energy = mouth.energy * lip
        slowEnergy = approach(slowEnergy, energy, dt, 0.35)
        let accent = energy - slowEnergy
        if accent > 0.22 && t - lastAccent > 0.28 {
            // Stressed syllable: a small nod and a bounce, like a beat gesture.
            lastAccent = t
            pitch.kick(0.9 * accent * motion)
            lift.kick(0.18 * accent * motion)
            stretch.kick(-0.6 * accent * motion)
            for i in 0..<2 { earBend[i].kick(1.6 * accent * motion) }
            // Beat gesture with one paw, alternating sides.
            armRaise[random.next() < 0.5 ? 0 : 1].kick(2.4 * accent * motion)
        }

        if state == .hearing {
            userTalk += input.micLevel > 0.08 ? dt : 0
            if input.micLevel < 0.04 && userTalk > 1.4 && t - lastBackchannel > 2.6 {
                // A pause after a stretch of speech: "mm-hm" nod.
                lastBackchannel = t
                userTalk = 0
                if random.next() < 0.6 { cue(.nod) }
            }
        }

        let idleSway = motion * (state == .idle ? 1 : 0.6)
        let px = pointer?.x ?? 0
        let py = pointer?.y ?? 0
        let headYaw = gx * 0.2 + px * 0.28 + noise(t * 0.23, 1) * 0.05 * idleSway + noise(t * 0.9, 2) * 0.04 * energy * motion
        let headPitch = -gy * 0.1 - py * 0.12 + expr.pitch + attentive * 0.05 + 0.05 * energy * motion + noise(t * 0.31, 3) * 0.02 * idleSway
        let headRoll = expr.roll + noise(t * 0.27, 4) * 0.035 * idleSway + noise(t * 1.1, 5) * 0.03 * energy * motion
        let yawValue = yaw.update(headYaw, dt)
        let pitchValue = pitch.update(headPitch, dt)
        let rollValue = roll.update(headRoll, dt)

        // Floating bob, breathing, laughter bounce.
        let bob = sin(t * .pi * 2 * 0.32) * 0.014 * motion
        let breath = sin(t * .pi * 2 * 0.24)
        let laugh = expr.bounce * (emotion == .laughing || emotion == .silly ? 1 : 0)
        let laughWave = abs(sin(t * .pi * 4.6))
        let liftValue = lift.update(expr.lift + bob + laugh * laughWave * 0.03 * motion, dt)
        let stretchValue = stretch.update(1 + breath * 0.009 * motion + laugh * (laughWave - 0.5) * 0.035 * motion, dt)

        // Now and then one ear twitches, like a small animal hearing something.
        if t >= nextTwitch {
            let index = random.next() < 0.5 ? 0 : 1
            earBend[index].kick((random.next() < 0.5 ? -1 : 1) * 3.2 * motion)
            earSpread[index].kick(-1.6 * motion)
            nextTwitch = t + 3.5 + random.next() * 6
        }

        // Ears: expression pose plus follow-through from head and body motion.
        let droop = max(0, -expr.ears)
        let perk = max(0, expr.ears)
        var ears: [EarPose] = []
        for index in 0..<2 {
            let side: Float = index == 0 ? -1 : 1
            let spreadTarget = 0.3 + droop * 1.05 - perk * 0.55 - attentive * 0.07 + side * expr.earTilt * 0.5
                + roll.velocity * 0.12 * side + lift.velocity * 0.7 + noise(t * 0.5, Float(11 + index)) * 0.03 * motion
            let bendTarget = 0.2 + droop * 0.55 - perk * 0.3 + (side > 0 ? expr.earTilt * 1.4 : 0) - pitch.velocity * 0.3
                + noise(t * 0.7, Float(13 + index)) * 0.05 * motion
            ears.append(EarPose(
                spread: clamp(earSpread[index].update(spreadTarget, dt), -0.15, 1.5),
                bend: clamp(earBend[index].update(bendTarget, dt), -0.6, 1.4)))
        }

        // Arms: hang, gesture, wave.
        let waving = t < waveUntil
        var arms: [ArmPose] = []
        for index in 0..<2 {
            let right = index == 1
            // armAsym brings the right paw forward and up (to the chin, a little "hi").
            let reach = right ? expr.armAsym : 0
            var raiseTarget = expr.arms - reach * 0.35 + breath * 0.03 * motion + energy * 0.12 * motion + laugh * laughWave * 0.25 * motion
            var swingTarget = noise(t * 0.4, Float(21 + index)) * 0.06 * motion + reach * 1.55
            raiseTarget -= lift.velocity * 0.25
            if right && waving {
                raiseTarget = 1.5 + sin(t * 12) * 0.36
                swingTarget = 0.95
            }
            arms.append(ArmPose(raise: armRaise[index].update(raiseTarget, dt), swing: armSwing[index].update(swingTarget, dt)))
        }

        let sprout = sproutSway.update(-roll.value * 0.6 + noise(t * 0.45, 31) * 0.08 * motion, dt)

        glow = approach(glow, state == .thinking ? 1 : 0, dt, 0.25)
        let glowValue = glow * (0.6 + 0.4 * sin(t * .pi * 2 * 1.1))

        // --- Mouth: lip sync blended with the expression ---------------------------------
        let mouthOpen = clamp(mouth.open * lip + expr.mouthOpen * (1 - lip) + laugh * laughWave * 0.25 * (1 - lip), 0, 1)
        var face = FacePose()
        face.eyeOpen = eyeOpen
        face.eyeHappy = clamp(expr.eyeHappy + laugh * 0.1, 0, 1)
        face.lidAngry = expr.lidAngry
        face.lidSad = expr.lidSad
        face.eyeScale = expr.eyeScale + attentive * 0.03
        face.gaze = [gx, gy]
        face.pupil = expr.pupil * (1 + attentive * 0.06)
        face.mouthOpen = mouthOpen
        face.mouthSpread = clamp(mouth.spread * lip * 0.9 + expr.mouthSpread * (1 - 0.6 * lip), -1, 1)
        face.mouthTeeth = mouth.teeth * lip
        face.mouthSmile = expr.smile * (1 - 0.3 * mouthOpen)
        face.mouthSkew = expr.skew * (1 - 0.5 * lip)
        face.brow = expr.brow
        face.browTilt = expr.browTilt
        face.blush = expr.blush
        face.sparkle = expr.sparkle
        face.tears = expr.tears

        var body = BodyPose()
        body.yaw = yawValue
        body.pitch = pitchValue
        body.roll = rollValue
        body.lift = liftValue
        body.stretch = stretchValue
        body.ears = ears
        body.arms = arms
        body.sprout = sprout
        body.glow = glowValue
        return CharacterPose(face: face, body: body)
    }

    private func enter(_ next: CharacterState) {
        let previous = state
        state = next
        if next == .connecting { cue(.perk) }
        if next == .listening && previous == .connecting { cue(.hop) }
        if next == .hearing { userTalk = 0 }
        if next == .thinking && previous == .hearing { cue(.nod) }
        if next == .speaking && random.next() < 0.4 {
            // Speakers often glance away as they start an utterance.
            let side: Float = random.next() < 0.5 ? -1 : 1
            aversion = [side * 0.5, 0.3]
            aversionUntil = time + 0.5 + random.next() * 0.6
        }
    }

    private func startBlink() {
        if blinkStart < 0 { blinkStart = time }
    }
}

@inline(__always) private func easeOut(_ x: Float) -> Float { 1 - (1 - x) * (1 - x) }
