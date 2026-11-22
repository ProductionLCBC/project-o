// OEngine — Spec 4 §10, the encode pass every sink shares: "mix the stack
// texture with a second texture when an output transition is running (the
// previous stack for a switch, black for blackout ...), apply the output's
// transfer function, and write the output's pixel format." The weave is a
// variant: "the encode pass takes two consecutive stack frames and writes a
// single frame whose first field is the first tick's even lines and second
// field the next tick's odd lines, top field first as 1080i SDI expects."

#include <metal_stdlib>
using namespace metal;

// true: the display sink writes 10-bit encoded values; false: the capture sink keeps linear light.
constant bool kToDisplay [[function_constant(0)]];
// true: even rows come from the first field's textures (2 and 3), odd rows from this tick's (0 and 1).
constant bool kWeave [[function_constant(1)]];
// Spec 4 §10 as corrected 2026-11-28 — the output's color range: "`full`, or `limited` (video levels, 64–940 in ten
// bits), for a display and a DeckLink output alike, the range a function constant of the pass".
constant bool kLimited [[function_constant(2)]];

struct EncodeUniforms {
    float4 mix;    // amount of the second texture, hasSecond, secondIsBlack, unused
    float4 size;   // width, height
    uint4 stamp;   // stamp (0/1), row 0's tick, row 1's tick, unused (Spec 4 §15)
};

/// Spec 4 §15 — the frame stamp a test run carries (FrameStamp.swift): word
/// `index` (0 to 10) of the first line of a field, bit i of the tick as
/// component i at peak white (940) or black (64), component 32 the marker.
static inline uint stampWord(uint tick, uint index) {
    uint word = 0;
    for (uint k = 0; k < 3; k++) {
        uint component = index * 3 + k;
        uint value = component >= 32 ? 940u : (((tick >> component) & 1u) != 0 ? 940u : 64u);
        word |= value << (10 * k);
    }
    return word;
}

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut encodeVertex(uint id [[vertex_id]]) {
    float2 positions[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    VertexOut out;
    out.position = float4(positions[id], 0, 1);
    out.uv = float2((positions[id].x + 1) * 0.5, 1 - (positions[id].y + 1) * 0.5);
    return out;
}

static inline float3 srgbEncode(float3 v) {
    float3 x = saturate(v);
    float3 low = x * 12.92;
    float3 high = 1.055 * pow(x, 1 / 2.4) - 0.055;
    return select(high, low, x <= 0.0031308);
}

/// The mixed linear pixel at uv from one field's pair of textures.
static inline float4 mixed(float2 uv, texture2d<float> stack, texture2d<float> second, constant EncodeUniforms &u) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    float4 a = stack.sample(s, uv);
    if (u.mix.y < 0.5 || u.mix.x <= 0) return a;
    float4 b = u.mix.z > 0.5 ? float4(0, 0, 0, 1) : second.sample(s, uv);
    return mix(a, b, u.mix.x);
}

/// Spec 4 §10 — the weave: even rows from the first field's textures, odd rows from the second's.
static inline float4 woven(float2 uv, uint row,
                           texture2d<float> stack, texture2d<float> second,
                           texture2d<float> firstStack, texture2d<float> firstSecond, constant EncodeUniforms &u) {
    if (kWeave && (row % 2) == 0) return mixed(uv, firstStack, firstSecond, u);
    return mixed(uv, stack, second, u);
}

fragment float4 encodeFragment(VertexOut in [[stage_in]],
                               texture2d<float> stack [[texture(0)]],
                               texture2d<float> second [[texture(1)]],
                               texture2d<float> firstStack [[texture(2)]],
                               texture2d<float> firstSecond [[texture(3)]],
                               constant EncodeUniforms &u [[buffer(0)]]) {
    uint row = uint(in.uv.y * u.size.y);
    float4 c = woven(in.uv, row, stack, second, firstStack, firstSecond, u);
    if (kToDisplay) {
        // Spec 4 §10 — "pixel format bgr10a2Unorm (10-bit) ... color space sRGB/Rec.709".
        float3 e = srgbEncode(c.rgb);
        if (kLimited) e = (64.0 + 876.0 * e) / 1023.0;
        return float4(e, c.a);
    }
    return c;
}

/// Spec 4 §10 — "The encode pass is a compute shader that writes v210 directly
/// into an MTLBuffer with shared storage": six pixels of Rec.709 10-bit 4:2:2
/// per four 32-bit words, chroma from the mean of each pair, in limited range
/// (Y 64–940, chroma 64–960) or full (4–1019, the codes SDI keeps for itself left out).
kernel void encodeV210(texture2d<float> stack [[texture(0)]],
                       texture2d<float> second [[texture(1)]],
                       texture2d<float> firstStack [[texture(2)]],
                       texture2d<float> firstSecond [[texture(3)]],
                       device uint *out [[buffer(0)]],
                       constant EncodeUniforms &u [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint width = uint(u.size.x);
    uint height = uint(u.size.y);
    uint groups = (width + 5) / 6;
    if (gid.x >= groups || gid.y >= height) return;
    uint rowWords = ((width + 47) / 48) * 32;   // rows are padded to a multiple of 128 bytes
    float y[6];
    float cb[6];
    float cr[6];
    for (uint i = 0; i < 6; i++) {
        uint x = min(width - 1, gid.x * 6 + i);
        float2 uv = (float2(x, gid.y) + 0.5) / float2(width, height);
        float4 c = woven(uv, gid.y, stack, second, firstStack, firstSecond, u);
        float3 e = srgbEncode(c.rgb);
        float luma = 0.2126 * e.r + 0.7152 * e.g + 0.0722 * e.b;
        y[i] = luma;
        cb[i] = (e.b - luma) / 1.8556;
        cr[i] = (e.r - luma) / 1.5748;
    }
    uint yc[6];
    uint cbc[3];
    uint crc[3];
    float yBase = kLimited ? 64.0 : 4.0;
    float yScale = kLimited ? 876.0 : 1015.0;
    float cScale = kLimited ? 896.0 : 1015.0;
    for (uint i = 0; i < 6; i++) yc[i] = uint(round(yBase + yScale * saturate(y[i])));
    for (uint p = 0; p < 3; p++) {
        cbc[p] = uint(round(512 + cScale * clamp((cb[p * 2] + cb[p * 2 + 1]) * 0.5, -0.5, 0.5)));
        crc[p] = uint(round(512 + cScale * clamp((cr[p * 2] + cr[p * 2 + 1]) * 0.5, -0.5, 0.5)));
    }
    uint base = gid.y * rowWords + gid.x * 4;
    uint words[4];
    words[0] = cbc[0] | (yc[0] << 10) | (crc[0] << 20);
    words[1] = yc[1] | (cbc[1] << 10) | (yc[2] << 20);
    words[2] = crc[1] | (yc[3] << 10) | (cbc[2] << 20);
    words[3] = yc[4] | (crc[2] << 10) | (yc[5] << 20);
    // Spec 4 §15 — the first line of each field (rows 0 and 1) starts with the stamp when the run asks for it.
    if (u.stamp.x != 0 && gid.y < 2 && gid.x < 3) {
        uint tick = gid.y == 0 ? u.stamp.y : u.stamp.z;
        for (uint j = 0; j < 4; j++) {
            uint index = gid.x * 4 + j;
            if (index < 11) words[j] = stampWord(tick, index);
        }
    }
    for (uint j = 0; j < 4; j++) out[base + j] = words[j];
}
