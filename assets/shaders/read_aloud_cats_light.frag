// Legado NG 18f1160b theme-cats light compositor, GNU GPL version 3.
#include <flutter/runtime_effect.glsl>
precision highp float;
uniform vec2 uSize;
uniform float uTime;
uniform float uIntensity;
out vec4 fragColor;
void main() {
    vec2 uv = FlutterFragCoord().xy / uSize;
    vec2 p = vec2(uv.x, 1.0 - uv.y) - vec2(.34, .58);
    float radial = 1.0 - smoothstep(.05, .72, length(p));
    float ray = exp(-abs(p.x + p.y * .22) * 7.5) * radial;
    float pulse = .82 + .18 * sin(uTime * .63);
    float alpha = ray * pulse * uIntensity * .055;
    fragColor = vec4(vec3(.84, 1.0, .62) * alpha, alpha);
}
