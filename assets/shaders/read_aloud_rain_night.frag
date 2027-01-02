// Legado NG 18f1160b theme-rain-night scene compositor, GNU GPL version 3.
#include <flutter/runtime_effect.glsl>
precision highp float;
uniform vec2 uSize;
uniform float uTime;
uniform float uIntensity;
uniform sampler2D uScene;
out vec4 fragColor;
void main() {
    vec2 uv = FlutterFragCoord().xy / uSize;
    vec3 color = texture(uScene, clamp(uv, vec2(.001), vec2(.999))).rgb;
    float loop = mod(uTime, 20.0) / 20.0;
    float sceneY = 1.0 - uv.y;
    float wetZone = 1.0 - smoothstep(.0, .31, sceneY);
    float wetPulse = .5 + .5 * sin(uv.x * 22.0 - loop * 6.28318530718);
    color += vec3(.014, .020, .016) * wetZone * (.35 + .18 * wetPulse) * uIntensity;
    fragColor = vec4(color, 1.0);
}
