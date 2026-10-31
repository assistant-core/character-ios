// Uniform layouts shared by Swift (through the bridging header) and Metal.
#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

typedef struct {
    simd_float4x4 viewProjection;
    simd_float4 cameraPosition;  // xyz
    simd_float4 cameraRight;     // world-space camera axes, for sprites
    simd_float4 cameraUp;
    simd_float4 cameraForward;
    simd_float4 lightDirection[3]; // key, rim A, rim B (toward the light)
    simd_float4 lightColor[3];     // linear rgb * intensity
    simd_float4 hemiSky;           // linear rgb * intensity
    simd_float4 hemiGround;
    simd_float4 fuzz;              // plush: rgb rim fuzz, w = grain strength
    simd_float4 params;            // x = env intensity, y = exposure, z = time, w = pixel scale
    simd_float4 resolution;        // xy = drawable px
} FrameUniforms;

typedef struct {
    simd_float4x4 model;
    simd_float4x4 normalMatrix;    // inverse transpose of the model's 3x3
    simd_float4 color;             // linear rgb multiplier, w = roughness
    simd_float4 sheen;             // linear sheen color * sheen weight, w = sheen roughness
    simd_float4 emissive;          // linear rgb * intensity, w = base clearcoat
    simd_float4 flags;             // x = face, y = plush, z = clearcoat roughness
} DrawUniforms;

typedef struct {
    simd_float4 eyeL;       // open, happy, angry, sad
    simd_float4 eyeR;
    simd_float4 eyeMisc;    // scale, gazeX, gazeY, brow raise
    simd_float4 mouth;      // open, spread, teeth, smile
    simd_float4 mouthMisc;  // skew, blush, brow tilt, pupil
    simd_float4 faceFx;     // sparkle (hearts), tears, time, -
    simd_float4 ink;
    simd_float4 irisDeep;
    simd_float4 irisLight;
    simd_float4 mouthInside;
    simd_float4 tongue;
    simd_float4 blushColor;
    simd_float4 nose;
} FaceUniforms;

typedef struct {
    simd_float4 top;
    simd_float4 bottom;
    simd_float4 glow;
    simd_float4 glow2;
    simd_float4 floorColor;
    simd_float4 center;     // xy = halo centre in uv, z = stars, w = time
    simd_float4 resolution; // xy
} BackdropUniforms;

typedef struct {
    simd_float4 colorA;     // linear rgb, w = opacity
    simd_float4 colorB;
    simd_float4 params;     // x = time, y = pixel ratio, z = loop height
} ParticleUniforms;

typedef struct {
    simd_float4x4 model;
    simd_float4 color;      // linear rgb, w = opacity
    simd_float4 params;     // x = kind (0 shadow, 1 halo), y = squash
} FlatUniforms;

#endif
