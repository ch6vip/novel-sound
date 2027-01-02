// SPDX-License-Identifier: GPL-3.0-only
// Adapted for Flutter from Legado NG ReadAloudSakuraRenderer.kt (18f1160b).
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform float uIntensity;
uniform sampler2D uScene;
uniform sampler2D uNormal;
uniform sampler2D uPhase;
out vec4 fragColor;

vec3 sampleScene(vec2 uv) {
  vec2 bitmapUv = vec2(uv.x, 1.0 - uv.y);
  return texture(uScene, clamp(bitmapUv, vec2(.001), vec2(.999))).rgb;
}

vec4 lakeColor(vec2 bitmapUv) {
  // The canvas already crops the scene. NG's lake is at the bottom of the
  // picture, and its original GL shader measures height from the bottom.
  vec2 sceneUv = vec2(bitmapUv.x, 1.0 - bitmapUv.y);
  float lakeMask = 1.0 - smoothstep(.215, .265, sceneUv.y);
  vec3 base = sampleScene(sceneUv);
  vec3 color = base;
  if (lakeMask > 0.0) {
    // Flutter's image samplers clamp at the edges. Repeat both maps as in NG.
    float phase = texture(uPhase, fract(sceneUv * vec2(6.0, 12.0))).r;
    vec2 normalUvA = sceneUv * vec2(4.4, 9.8) +
        vec2(uTime * .0052, uTime * .0070);
    vec2 normalUvB = sceneUv * vec2(5.8, 12.9) -
        vec2(uTime * .0037, uTime * .0051);
    vec3 n1 = texture(uNormal, fract(normalUvA)).xyz * 2.0 - 1.0;
    vec3 n2 = texture(uNormal, fract(normalUvB)).xyz * 2.0 - 1.0;
    vec2 normal = normalize(vec3(n1.xy + n2.xy, n1.z)).xy;
    vec2 fineWave = vec2(
      sin(sceneUv.y * 180.0 + phase * 6.0 + uTime * .62) * .0018,
      cos(sceneUv.x * 86.0 - phase * 4.0 - uTime * .43) * .0008
    );
    vec2 offset = (normal * vec2(.0042, .0017) + fineWave) * lakeMask * uIntensity;
    color = mix(base, sampleScene(sceneUv + offset), lakeMask);
    float highlight = pow(max(0.0, normal.y * .5 + .5), 10.0) *
        .035 * lakeMask * uIntensity;
    color += highlight * vec3(1.0, .86, .96);
  }
  color = mix(color, color * vec3(1.015, 1.008, 1.028), .45);
  return vec4(color, 1.0);
}

void main() {
  vec2 bitmapUv = FlutterFragCoord().xy / uSize;
  if (uIntensity <= 0.0) {
    fragColor = texture(uScene, bitmapUv);
  } else {
    fragColor = lakeColor(bitmapUv);
  }
}
