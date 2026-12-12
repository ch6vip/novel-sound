#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform float uOriginY;
uniform sampler2D uOutgoing;
uniform sampler2D uIncoming;
out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float d = x - (1.12 - 1.24 * uProgress);
  float envelope = sin(uProgress * 3.14159265);
  // Reference 2: a straight vertical band. Neither page is displaced or blurred.
  vec4 oldPage = texture(uOutgoing, uv);
  vec4 newPage = texture(uIncoming, uv);
  fragColor = mix(oldPage, newPage, smoothstep(-0.026, 0.026, d));
  float shadow = exp(-((d + 0.032) * (d + 0.032)) / 0.0018);
  float light = exp(-((d - 0.010) * (d - 0.010)) / 0.0012);
  fragColor.rgb *= 1.0 - shadow * 0.10 * envelope;
  fragColor.rgb = mix(fragColor.rgb, vec3(1.0), light * 0.075 * envelope);
  if (uProgress <= 0.0) fragColor = oldPage;
  else if (uProgress >= 1.0) fragColor = newPage;
}
