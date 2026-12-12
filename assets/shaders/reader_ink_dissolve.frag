#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform float uOriginY;
uniform sampler2D uOutgoing;
uniform sampler2D uIncoming;
out vec4 fragColor;

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
             mix(hash(i + vec2(0, 1)), hash(i + vec2(1)), f.x), f.y);
}
vec2 bounded(vec2 uv) { return clamp(uv, vec2(0.001), vec2(0.999)); }

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float envelope = sin(uProgress * 3.14159265);
  float t = uProgress * 1.6;
  // Reference 1: small torn wisps along a mostly vertical ink boundary.
  float ragged = noise(vec2(uv.y * 13.0, t))
               - noise(vec2(uOriginY * 13.0, t));
  float d = x - (1.12 - 1.24 * uProgress) + ragged * 0.065 * envelope;
  vec4 oldInk = texture(uOutgoing, uv);
  vec4 newInk = texture(uIncoming, uv);
  float reveal = smoothstep(-0.022, 0.022, d);
  float wet = exp(-d * d / 0.0028) * envelope;
  if (wet > 0.01) {
    float smoke = noise(vec2(x * 45.0 - t, uv.y * 75.0 + t)) * 0.65
                + noise(vec2(x * 93.0 + t, uv.y * 151.0)) * 0.35;
    reveal = smoothstep(-0.023, 0.023, d + (smoke - 0.5) * 0.045 * wet);
    vec2 flow = vec2((smoke - 0.5) * 0.022, sin(uv.y * 47.0 + t) * 0.004)
              * wet;
    flow.x *= mix(-1.0, 1.0, uForward);
    vec2 spread = vec2(0.006 * wet, 0.002 * wet);
    oldInk = texture(uOutgoing, bounded(uv + flow)) * 0.5
           + texture(uOutgoing, bounded(uv + flow + spread)) * 0.25
           + texture(uOutgoing, bounded(uv + flow - spread)) * 0.25;
    // Local wisps fade the old ink; the settled page stays untouched.
    newInk = texture(uIncoming, bounded(uv - flow * 0.25));
  }
  fragColor = mix(oldInk, newInk, reveal);
  fragColor.rgb *= 1.0 - wet * (1.0 - reveal) * 0.035;
  fragColor.rgb = mix(fragColor.rgb, vec3(1.0), wet * 0.07);
  if (uProgress <= 0.0) fragColor = texture(uOutgoing, uv);
  else if (uProgress >= 1.0) fragColor = texture(uIncoming, uv);
}
