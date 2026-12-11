#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform sampler2D uOutgoing;
uniform sampler2D uIncoming;
out vec4 fragColor;

vec2 bounded(vec2 uv) {
  return clamp(uv, vec2(0.001), vec2(0.999));
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  // Mirror the entire field, including its corrugated edge, for a back turn.
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float envelope = sin(uProgress * 3.14159265);
  float bend = sin(uv.y * 9.0 + uProgress * 2.1) * 0.042
             + sin(uv.y * 23.0 - uProgress * 3.5) * 0.014;
  float front = 1.13 - uProgress * 1.26 + bend * envelope;
  float d = x - front;
  float band = exp(-d * d / 0.006);
  float ripple = sin(d * 66.0 - uProgress * 5.0 + uv.y * 3.0);
  float direction = mix(1.0, -1.0, uForward);
  vec2 displacement = vec2(
    direction * ripple * 0.026,
    sin(uv.y * 19.0 + d * 38.0) * 0.006
  ) * band * envelope;

  // A narrow, irregular wet edge; text outside the wave stays motionless.
  float grain = sin(uv.y * 137.0 + sin(uv.y * 51.0) * 2.0
                    + x * 43.0) * 0.006 * envelope;
  float reveal = smoothstep(-0.025, 0.025, d + grain);
  vec2 smear = vec2(direction * 0.013, 0.002) * band * envelope;
  vec2 oldUV = uv + displacement;
  vec2 newUV = uv - displacement * 0.65;
  vec4 oldInk = texture(uOutgoing, bounded(oldUV)) * 0.50
              + texture(uOutgoing, bounded(oldUV + smear)) * 0.30
              + texture(uOutgoing, bounded(oldUV - smear * 1.8)) * 0.20;
  vec4 newInk = texture(uIncoming, bounded(newUV)) * 0.60
              + texture(uIncoming, bounded(newUV + smear)) * 0.25
              + texture(uIncoming, bounded(newUV - smear)) * 0.15;
  fragColor = mix(oldInk, newInk, reveal);
  // Keep one exit: some Windows drivers miscompile sampler early returns.
  if (uProgress <= 0.0) {
    fragColor = texture(uOutgoing, bounded(uv));
  } else if (uProgress >= 1.0) {
    fragColor = texture(uIncoming, bounded(uv));
  }
}
