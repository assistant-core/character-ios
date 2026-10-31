import simd

enum StageTheme {
    case light, dark
}

/// Backdrop, lights and shadow for each theme (the web build's palettes).
struct Palette {
    var top: float3
    var bottom: float3
    var glow: float3
    var glow2: float3
    var floor: float3
    var particles: (float3, float3)
    var particleOpacity: Float
    var stars: Float
    var shadow: float3
    var shadowStrength: Float
    var key: Float
    var rimA: float3
    var rimB: float3
    var hemiSky: float3
    var hemiGround: float3
    var hemi: Float

    static func of(_ theme: StageTheme) -> Palette {
        switch theme {
        case .light:
            Palette(
                top: linearColor(0xA9BEFF), bottom: linearColor(0xFAD6E6), glow: linearColor(0xF3EEFF),
                glow2: linearColor(0xFFC6B3), floor: linearColor(0xE7C4E4),
                particles: (linearColor(0xFFFFFF), linearColor(0xFFF0F6)), particleOpacity: 0.9, stars: 0,
                shadow: linearColor(0x4A2F78), shadowStrength: 0.4, key: 2.6,
                rimA: linearColor(0xB4CCFF), rimB: linearColor(0xFFC2DA),
                hemiSky: linearColor(0xEEF2FF), hemiGround: linearColor(0xF3E2EC), hemi: 0.95)
        case .dark:
            Palette(
                top: linearColor(0x0B1030), bottom: linearColor(0x2A1840), glow: linearColor(0x4B4FA8),
                glow2: linearColor(0x7A3B78), floor: linearColor(0x3A2A5C),
                particles: (linearColor(0xBFD7FF), linearColor(0xFFC4E1)), particleOpacity: 0.9, stars: 1,
                shadow: linearColor(0x05030F), shadowStrength: 0.55, key: 2.1,
                rimA: linearColor(0x7FA6FF), rimB: linearColor(0xFF8CC6),
                hemiSky: linearColor(0xB9C6FF), hemiGround: linearColor(0x4A2E5E), hemi: 0.75)
        }
    }
}
