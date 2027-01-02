#include <metal_stdlib>
using namespace metal;

// Each quadrant is a pre-lit slice of the same volume, ordered near to far.
// The atlas spans both pages plus overscan for tilt and the settling motion.
[[ stitchable ]] half4 homeMist(float2 position, texture2d<half> volume, float4 bounds,
                               float4 layout, float4 swipe, float4 response, float3 touch,
                               float2 tint) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float width = max(1.0f, bounds.z);
    float height = max(1.0f, layout.x);
    float top = bounds.w - layout.y - height;
    float phase = layout.z;
    float2 point = position - bounds.xy;
    float2 screen = (point - float2(0, top)) / float2(width, height);
    float2 delta = (point - touch.xy) / min(width, height);
    float pressure = touch.z * exp(-dot(delta, delta) * 13.0f);
    float bass = saturate(response.w);
    float glow = saturate(response.z);
    float2 uv = screen;
    // Keep the focus aligned to the portrait as the card height changes.
    uv.y = 0.44f + (uv.y - 0.46f) * (0.86f - 0.09f * bass);
    uv.y += 0.04f * swipe.w + 0.025f * bass;
    uv -= delta * pressure * 0.32f;

    // Scroll offset is signed by page order. Only vertical lift uses the
    // symmetric mid-swipe envelope. The whole cloud crosses in both directions.
    float drive = swipe.z;
    float2 ripple = float2(sin(uv.y * 6.4f + 0.7f), sin(uv.x * 6.3f - 1.1f));
    uv += drive * float2(0.23f * (uv.y - 0.44f) * (uv.y - 0.44f) - 0.042f * ripple.x,
                         0.035f * ripple.y);

    half4 cloud = half4(0);
    for (int i = 0; i < 4; ++i) {
        float depth = float(i) / 3.0f;
        float travel = mix(swipe.x, swipe.y, 0.32f + 0.66f * depth);
        float2 p = uv - response.xy * float2(0.095f, 0.075f) * (1.0f - 0.44f * depth);
        p.x -= travel * (0.884f - 0.08f * depth);
        float angle = phase + 1.65f * depth;
        p += float2(-0.027f * sin(angle + 2.3f * p.y), 0.027f * cos(angle + 5.3f * p.x));

        // Roll the material around local centres, so the wisps curl back
        // into the body instead of stretching like a rigid background image.
        float2 radio = p - float2(0.69f, 0.38f);
        float2 morning = p - float2(-0.14f, 0.40f);
        float2 rolls = radio * exp(-dot(radio, radio) * 16.0f)
                     - morning * exp(-dot(morning, morning) * 16.0f);
        p += float2(-rolls.y, rolls.x) * (0.28f * sin(angle) + 0.66f * drive);
        p += 0.011f * sin(float2(18.0f * p.y, 15.0f * p.x) + 2.0f * angle);
        float2 tile = float2(i % 2, i / 2);
        float2 local = (p - float2(0, 0.44f)) / float2(2.64f, 1.54f) + 0.5f;
        half4 layer = volume.sample(linearSampler, 0.5f * (tile + clamp(local, 0.002f, 0.998f)));
        cloud += layer * (1.0h - cloud.a);
    }

    // Rotate around the neutral axis without changing the soft alpha edges.
    half3 axis = half3(0.57735027h);
    half3 rgb = cloud.rgb * half(tint.x) + cross(axis, cloud.rgb) * half(tint.y)
              + axis * dot(axis, cloud.rgb) * half(1.0f - tint.x);
    cloud.rgb = clamp(rgb * half(1.0f + 0.19f * glow + 0.12f * bass + 0.25f * pressure),
                      half3(0), half3(cloud.a));

    // Follow the text on each page. The opening between pages stays luminous.
    float radioX = (screen.x - swipe.x) * width;
    float morningX = radioX + width;
    float radio = smoothstep(-42.0f, 22.0f, radioX) * (1.0f - smoothstep(128.0f, 256.0f, radioX));
    float morning = 1.0f - smoothstep(154.0f, 286.0f, morningX);
    float shade = radio * (0.48f + 0.32f * (1.0f - smoothstep(0.14f, 0.46f, screen.y)));
    shade = max(shade, 0.74f * morning);
    return cloud * half(layout.w * (1.0f - shade));
}
