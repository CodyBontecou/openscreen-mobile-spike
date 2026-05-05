#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct FrameUniforms {
    // Where the video sub-rect lives inside the canvas, in canvas-uv coords (0..1).
    float2 videoOrigin;
    float2 videoSize;

    // Zoom region applied within the video sub-rect.
    // focus is in source-uv coords (0..1). scale = 1.0 means no zoom.
    float2 zoomFocus;
    float zoomScale;

    // 0 = identity, 1 = 90° CW, 2 = 180°, 3 = 270° (applied to source UV before sampling).
    int sourceRotation;
    int _pad0;
    int _pad1;
    int _pad2;

    float4 gradientTop;
    float4 gradientBottom;
};

vertex VertexOut quadVertex(uint vid [[vertex_id]]) {
    // Triangle strip covering NDC.
    const float2 positions[4] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0),
        float2(-1.0,  1.0), float2( 1.0,  1.0)
    };
    // uv (0,0) at top-left of canvas, (1,1) at bottom-right.
    const float2 uvs[4] = {
        float2(0.0, 1.0), float2(1.0, 1.0),
        float2(0.0, 0.0), float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.uv = uvs[vid];
    return out;
}

static float2 applyRotation(float2 uv, int rotation) {
    if (rotation == 1) { return float2(uv.y, 1.0 - uv.x); }       // source is 90° CW → sample 90° CCW
    if (rotation == 2) { return float2(1.0 - uv.x, 1.0 - uv.y); } // 180°
    if (rotation == 3) { return float2(1.0 - uv.y, uv.x); }       // 270° / -90°
    return uv;
}

fragment float4 quadFragment(VertexOut in [[stage_in]],
                             constant FrameUniforms& u [[buffer(0)]],
                             texture2d<float> source [[texture(0)]],
                             sampler s [[sampler(0)]]) {
    // 1. Background gradient (top → bottom of canvas).
    float4 bg = mix(u.gradientTop, u.gradientBottom, in.uv.y);

    // 2. Test if pixel is inside the video sub-rect.
    float2 boxMin = u.videoOrigin;
    float2 boxMax = u.videoOrigin + u.videoSize;
    if (in.uv.x < boxMin.x || in.uv.x > boxMax.x ||
        in.uv.y < boxMin.y || in.uv.y > boxMax.y) {
        return bg;
    }

    // 3. Map canvas-uv → video-local uv (0..1 over the video sub-rect).
    float2 videoUV = (in.uv - boxMin) / u.videoSize;

    // 4. Apply zoom around focus point (in source-uv space).
    float2 sampleUV = u.zoomFocus + (videoUV - u.zoomFocus) / u.zoomScale;

    // 5. Apply source orientation correction.
    sampleUV = applyRotation(sampleUV, u.sourceRotation);

    // 6. Outside-source samples fall back to background (avoids clamp-extend bleeding).
    if (sampleUV.x < 0.0 || sampleUV.x > 1.0 ||
        sampleUV.y < 0.0 || sampleUV.y > 1.0) {
        return bg;
    }

    return source.sample(s, sampleUV);
}
