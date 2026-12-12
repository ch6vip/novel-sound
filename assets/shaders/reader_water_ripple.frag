#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform float uOriginY;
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
  // References 1/2 have an almost straight front; a corner touch in reference
  // 3 produces a broad arc. Keep the touch centre fixed during each turn.
  // A corner wave is circular in physical pixels, rather than stretched
  // vertically by the portrait page's aspect ratio.
  float curvature = mix(0.12, uSize.y / uSize.x,
      smoothstep(0.18, 0.44, abs(uOriginY - 0.5)));
  vec2 q = vec2(x - 1.12, (uv.y - uOriginY) * curvature);
  float distanceToOrigin = length(q);
  float reach = length(vec2(1.12,
      max(uOriginY, 1.0 - uOriginY) * curvature)) + 0.08;
  float bend = sin(uv.y * 12.0 + uProgress * 2.1) * 0.020
             + sin(uv.y * 31.0 - uProgress * 3.5) * 0.008;
  float d = mix(0.04, reach, uProgress) - distanceToOrigin
          + bend * envelope;
  float band = exp(-d * d / 0.0032);
  float ripple = sin(d * 55.0 - uProgress * 4.0 + uv.y * 3.0);
  vec2 normal = q / max(distanceToOrigin, 0.001);
  // q is measured in page-width units. Convert its vertical displacement
  // back to UV units; multiplying by curvature folded corner text repeatedly.
  normal.y /= uSize.y / uSize.x;
  normal.x *= mix(-1.0, 1.0, uForward);
  vec2 displacement = normal * ripple * 0.014 * band * envelope;

  // A narrow, irregular wet edge; text outside the wave stays motionless.
  float grain = sin(uv.y * 137.0 + sin(uv.y * 51.0) * 2.0
                    + x * 43.0) * 0.006 * envelope;
  float reveal = smoothstep(-0.019, 0.019, d + grain);
  vec2 smear = normal * 0.008 * band * envelope;
  vec2 oldUV = uv + displacement;
  vec2 newUV = uv - displacement * 0.65;
  // A symmetric binomial blur dissolves ink at the front. Three sparse,
  // unequal samples left recognisable copies of each letter on corner arcs.
  vec4 oldInk = texture(uOutgoing, bounded(oldUV));
  vec4 newInk = texture(uIncoming, bounded(newUV));
  // Most pixels lie outside the wet front. Keep their two original samples
  // instead of paying for fourteen texture reads over the whole page.
  if (band * envelope > 0.01) {
    oldInk = oldInk * 0.3125
              + (texture(uOutgoing, bounded(oldUV + smear))
               + texture(uOutgoing, bounded(oldUV - smear))) * 0.234375
              + (texture(uOutgoing, bounded(oldUV + smear * 2.0))
               + texture(uOutgoing, bounded(oldUV - smear * 2.0))) * 0.09375
              + (texture(uOutgoing, bounded(oldUV + smear * 3.0))
               + texture(uOutgoing, bounded(oldUV - smear * 3.0))) * 0.015625;
    newInk = newInk * 0.3125
              + (texture(uIncoming, bounded(newUV + smear))
               + texture(uIncoming, bounded(newUV - smear))) * 0.234375
              + (texture(uIncoming, bounded(newUV + smear * 2.0))
               + texture(uIncoming, bounded(newUV - smear * 2.0))) * 0.09375
              + (texture(uIncoming, bounded(newUV + smear * 3.0))
               + texture(uIncoming, bounded(newUV - smear * 3.0))) * 0.015625;
  }
  fragColor = mix(oldInk, newInk, reveal);
  // A soft wet rim remains visible between lines as in the recordings. Keep
  // it local to the front, so the page and its background never slide or fade.
  float shadowDistance = (d + 0.018) / 0.025;
  float lightDistance = (d - 0.014) / 0.024;
  float shadow = exp(-shadowDistance * shadowDistance);
  float light = exp(-lightDistance * lightDistance);
  fragColor.rgb *= 1.0 - shadow * 0.12 * envelope;
  fragColor.rgb = mix(fragColor.rgb, vec3(1.0), light * 0.045 * envelope);
  // Keep one exit: some Windows drivers miscompile sampler early returns.
  if (uProgress <= 0.0) {
    fragColor = texture(uOutgoing, bounded(uv));
  } else if (uProgress >= 1.0) {
    fragColor = texture(uIncoming, bounded(uv));
  }
}
