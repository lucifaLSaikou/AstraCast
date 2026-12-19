#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uResolution;
uniform float uTime;
uniform float uIntensity; // 1.0 in lobby/room, 0.25 dimmed when watching 1080p60 stream

out vec4 fragColor;

float hash21(vec2 p) {
    p = fract(p * vec2(234.34, 435.345));
    p += dot(p, p + 34.23);
    return fract(p.x * p.y);
}

float valueNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm(vec2 p) {
    float v = 0.0;
    float amp = 0.5;
    mat2 rot = mat2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 4; i++) {
        v += amp * valueNoise(p);
        p = rot * p * 2.02;
        amp *= 0.5;
    }
    return v;
}

float starLayer(vec2 uv, float scale, float speed, float density, float t) {
    vec2 p = uv * scale + vec2(t * speed, -t * speed * 0.35);
    vec2 id = floor(p);
    vec2 gv = fract(p) - 0.5;

    float rnd = hash21(id);
    if (rnd < density) return 0.0;

    vec2 offset = vec2(hash21(id + 17.1), hash21(id + 53.7)) - 0.5;
    offset *= 0.65;

    float d = length(gv - offset);
    float size = mix(0.015, 0.055, fract(rnd * 19.7));
    float star = smoothstep(size, 0.0, d);
    float halo = exp(-d * 18.0) * 0.35;

    float twinkle = 0.62 + 0.38 * sin(t * (1.2 + fract(rnd * 7.3) * 2.4) + rnd * 62.83);
    return (star + halo) * twinkle;
}

void main() {
    vec2 fragCoord = FlutterFragCoord().xy;
    vec2 uv = fragCoord / max(uResolution, vec2(1.0));
    vec2 centered = (fragCoord - 0.5 * uResolution) / max(min(uResolution.x, uResolution.y), 1.0);

    float t = uTime * 0.25;

    // 1. Deep cosmos void gradient
    vec3 abyss = vec3(0.018, 0.025, 0.072);
    vec3 deepIndigo = vec3(0.043, 0.062, 0.155);
    vec3 radialBase = mix(deepIndigo, abyss, smoothstep(0.0, 1.25, length(centered * vec2(0.85, 1.05))));

    // 2. Soft drifting dual-tone nebula clouds (Cyan Starlight & Pulsar Violet)
    vec2 nebUv1 = centered * 1.45 + vec2(t * 0.08, -t * 0.05);
    vec2 nebUv2 = centered * 1.85 + vec2(-t * 0.06, t * 0.07) + vec2(3.7, 1.9);
    float n1 = fbm(nebUv1 + fbm(nebUv1 * 1.2));
    float n2 = fbm(nebUv2 + fbm(nebUv2 * 1.1));

    vec3 cyanNebula = vec3(0.18, 0.62, 0.78) * smoothstep(0.46, 0.92, n1) * 0.22;
    vec3 violetNebula = vec3(0.50, 0.28, 0.88) * smoothstep(0.48, 0.94, n2) * 0.26;

    // 3. Subtle upper-right celestial horizon glow
    float glowDist = length(uv - vec2(0.82, 0.12));
    vec3 horizonGlow = vec3(0.32, 0.22, 0.72) * exp(-glowDist * 3.2) * 0.18;

    float glowDist2 = length(uv - vec2(0.15, 0.88));
    vec3 cyanGlow = vec3(0.14, 0.58, 0.68) * exp(-glowDist2 * 3.5) * 0.14;

    // 4. Three parallax starfield layers
    float s1 = starLayer(centered, 11.0, 0.015, 0.86, uTime);
    float s2 = starLayer(centered + vec2(4.2, -2.1), 22.0, 0.028, 0.89, uTime);
    float s3 = starLayer(centered + vec2(-7.1, 3.8), 38.0, 0.045, 0.92, uTime);

    vec3 starColor =
        vec3(0.82, 0.94, 1.00) * s1 * 0.95 +
        vec3(0.76, 0.84, 1.00) * s2 * 0.68 +
        vec3(0.95, 0.88, 1.00) * s3 * 0.45;

    vec3 cosmic = radialBase + (cyanNebula + violetNebula + horizonGlow + cyanGlow + starColor) * clamp(uIntensity, 0.15, 1.0);

    // Subtle vignette to draw eye to center content
    float vignette = 1.0 - smoothstep(0.55, 1.45, length(centered));
    cosmic *= mix(0.84, 1.04, vignette);

    fragColor = vec4(cosmic, 1.0);
}
