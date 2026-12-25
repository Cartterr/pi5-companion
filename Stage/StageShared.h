// One definition of every structure the CPU and GPU share, so the two can never disagree.
#ifndef StageShared_h
#define StageShared_h
#include <simd/simd.h>

#define STAGE_WAVES 3
#define STAGE_HISTORY 64
#define STAGE_LAMPS 3

typedef struct {
    simd_float4 position;   // mm, w = material
    simd_float4 normal;     // w = part index
    simd_float4 uv;         // xy surface coordinates, z = early, w spare
} StageVertex;

// A straight piece of ink or energy, expanded to a screen space capsule by the vertex shader.
typedef struct {
    simd_float4 a;          // mm, w = distance along the path
    simd_float4 b;          // mm, w = distance along the path
    simd_float4 info;       // x part, y width in points, z tone (ink) or channel (energy), w early: below 0 it is inked before the rest
} StageLine;

typedef struct {
    simd_float4x4 model;
    simd_float4 body;       // linear rgb, w = presence (0 fades into the paper)
    simd_float4 glow;       // linear rgb emitted, may exceed 1, w = heat 0…1
    simd_float4 line;       // linear rgb, w = brightness
    simd_float4 aux;        // cells: x fill 0…1, y agitation, z meniscus gain. Others: x highlight, y mm that energy is lifted, w plate
} StagePart;

typedef struct {
    simd_float4 color;      // linear rgb, w = intensity
    simd_float4 motion;     // x phase mm, y spacing mm, z pulse length mm, w resting glow
} StageFlow;

// A hairline from a point on the model to a fixed place on the screen.
typedef struct {
    simd_float4 anchor;     // mm, w = part index
    simd_float4 label;      // xy points on screen, z alpha, w +1 leaves to the right, -1 to the left
} StageLeader;

typedef struct {
    simd_float4 from;       // xy points on screen, zw = control point
    simd_float4 to;         // xy points on screen, z = progress 0…1.4, w = strength
    simd_float4 color;
} StageComet;

typedef struct {
    simd_float4x4 viewProj;
    simd_float4x4 invViewProj;
    simd_float4 eye;
    simd_float2 size;       // pixels
    float scale;            // pixels per point
    float time;
    float link;             // 1 live ink, 0 loose dots
    float reveal;           // -0.4…1.2, how far the ink has run from where the power comes in
    float floorY;
    float floorAlpha;
    simd_float4 contact;    // mm where the ink starts, w = mm it takes to reach the end
    simd_float4 ink;        // linear rgb of the drawing
    simd_float4 paper0;     // light centre of the background
    simd_float4 paper1;     // edge of the background
    simd_float4 pool;       // light spilled on the floor, w = strength
    simd_float4 center;     // xy in pixels where the background is lightest, z = light theme 0…1, w = focus distance mm
    simd_float4 edge;       // rgb of the glow along the glass of the phone, w = strength
    float edgePhase;        // 0…1 position of the light sweeping along that edge
    float cornerRadius;     // points
    simd_float4 waves[STAGE_WAVES];     // mm origin, w = radius in mm, negative when idle
    simd_float4 waveColor[STAGE_WAVES]; // rgb, w = strength
    simd_float4 waveScreen[STAGE_WAVES];// xy origin in pixels, z radius in pixels, w strength
    simd_float4 lamps[STAGE_LAMPS];     // mm, w = size of the source
    simd_float4 lampColor[STAGE_LAMPS]; // light that energy throws on whatever is near it
    simd_float4 cores;      // load per core 0…1
    float bloom;
    float headroom;         // EDR headroom, 1 on SDR
    float terrain;          // 0…1 presence of the CPU landscape
    float terrainShift;     // fraction of one sample since the newest arrived
    simd_float4 terrainSize;// x width, y height, z depth in mm, w base y
    simd_float4 terrainLow;
    simd_float4 terrainHigh;
    simd_float4 slice;      // x sample under the finger, y how much it is lifted out
} StageUniforms;

#endif
