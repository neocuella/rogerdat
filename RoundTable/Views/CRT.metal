#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The console screen as an old tube: slightly bulging glass, scanlines, phosphor bloom, a hint of
// color fringing and darker edges. `lit` scales the glow, `power` (0 to 1) is the turn-on sweep from a
// bright line, `flicker` (0 to 1) adds a faint shimmer while Dispatch talks, driven by `time`.
[[ stitchable ]] half4 crt(float2 position, SwiftUI::Layer layer, float2 size,
                          float lit, float power, float flicker, float time) {
    float2 c = position / size * 2.0 - 1.0;   // -1...1 across the screen

    // Curvature, in points: rows bow up to ~2.4 pt at the ends, columns pull in ~1.5 pt at the top and bottom.
    float2 p = position;
    p.y += c.y * 0.12 * c.x * c.x * size.y * 0.5;
    p.x += c.x * 0.004 * c.y * c.y * size.x * 0.5;
    if (p.x < 0.0 || p.y < 0.0 || p.x > size.x || p.y > size.y) {
        return half4(0.0, 0.0, 0.0, 1.0);
    }

    // Color fringing, stronger toward the ends.
    float fringe = 0.25 + 0.35 * abs(c.x);
    half4 base = layer.sample(p);
    half r = layer.sample(p + float2(fringe, 0.0)).r;
    half b = layer.sample(p - float2(fringe, 0.0)).b;
    half3 color = half3(r, base.g, b);

    // Phosphor bloom: lit pixels bleed softly into their neighbors.
    half3 glow = half3(0.0);
    for (int i = 0; i < 8; i++) {
        float angle = float(i) * 0.785398;
        glow += layer.sample(p + float2(cos(angle), sin(angle)) * 2.2).rgb;
    }
    color += glow / 8.0 * half(0.55 * lit);

    // Scanlines every 3 pt, and edges darkened like thick glass.
    float scan = 0.80 + 0.20 * sin(position.y * 2.094395);
    float vignette = (1.0 - 0.28 * c.y * c.y) * (1.0 - 0.45 * pow(abs(c.x), 10.0));
    color *= half(scan * vignette);

    // A faint shimmer and a slow rolling band while Dispatch talks.
    if (flicker > 0.0) {
        float shimmer = 1.0 - 0.035 * flicker * (0.5 + 0.5 * sin(time * 113.0));
        float band = 1.0 + 0.06 * flicker * exp(-pow(fract(position.y / size.y - time * 0.6) * 6.0 - 3.0, 2.0));
        color *= half(shimmer * band);
    }

    // Turn-on: the picture opens from a bright horizontal line.
    if (power < 1.0) {
        float open = max(power, 0.04);
        if (abs(c.y) > open) { return half4(0.0, 0.0, 0.0, 1.0); }
        color += half3(0.35, 0.55, 0.3) * half(1.0 - power);
    }
    return half4(color, base.a);
}
