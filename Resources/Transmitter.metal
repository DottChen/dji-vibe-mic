// A signed-distance model of the Mic 3 transmitter. Coordinates are in half-widths.
// +z faces the badge, +y points to the grille, +x carries both switches.
// The camera, shape and materials are all evaluated for the requested view only.
#include <metal_stdlib>
using namespace metal;

// Shared with MicPose in TransmitterRenderer.swift, eight packed floats.
struct MicPose {
  float yaw, pitch, roll;
  float link, power, connected;
  float span, samples;
};

struct Surface {
  texture2d<float> emblem;
  float link, power, connected;

  float mark(float x, float y) const {
    float2 pixel = float2(512 + 861 * x, 320 - 861 * y);
    if (any(pixel < 5) || any(pixel > float2(1018, 635)))
      return .1f;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (pixel + .5f) / float2(1024, 640);
    return (.502f - emblem.sample(s, uv, level(0.f)).r) * .0593f;
  }
};

inline float len(float x, float y) { return sqrt(x * x + y * y); }
inline float3 unit(float3 a) { return a / sqrt(dot(a, a) + 1e-18f); }
inline float sat(float a) { return min(1.f, max(0.f, a)); }
inline float smoothRamp(float a, float b, float x) {
  x = sat((x - a) / (b - a));
  return x * x * (3 - 2 * x);
}

inline float bell(float x) { return exp(-x * x); }
inline float box(float a, float b) { return len(max(a, 0.f), max(b, 0.f)) + min(0.f, max(a, b)); }
inline float roundedRect(float x, float y, float w, float h, float r) {
  return box(abs(x) - w + r, abs(y) - h + r) - r;
}
inline float extrude(float d, float z, float dep, float r) {
  return box(d + r, abs(z) - dep + r) - r;
}
inline float fraction(float u) { return u - floor(u); }
inline float grainHash(int a) {
  unsigned x = a;
  x ^= x >> 16;
  x *= 0x7feb352du;
  x ^= x >> 15;
  x *= 0x846ca68bu;
  x ^= x >> 16;
  return (x & 0xffffff) * (1.f / 16777216.f);
}
inline float split(float x, float y, float z) {
  return max(roundedRect(x, y + .117f, .998f, .878f, .433f), .277f - z);
}
// The nearest solid determines both distance and material.
inline float shape(float3 p, Surface tex, thread int &id) {
  float x = p.x, y = p.y, z = p.z;
  float base = roundedRect(x + .019f * x * y * y, y + .019f * y * x * x, 1.f, .992f, .474f);
  float front = z + .018f * (x * x + y * y);
  float m = extrude(base, front, .448f, .302f);
  id = 1;
#define ADD(DIST, ID)                                                                              \
  {                                                                                                \
    float tmp = (DIST);                                                                            \
    if (tmp < m) {                                                                                 \
      m = tmp;                                                                                     \
      id = (ID);                                                                                   \
    }                                                                                              \
  }
  if (z > .205f) {
    float line = split(x, y, z);
    if (line < 0)
      id = 2;
    if (z > .387f && abs(x) < .615f && abs(y) < .38f) {
      float sd = tex.mark(x * 1.125f, y * 1.125f);
      ADD(extrude(sd, front - .446f, .013f, .006f), 3);
    }
  }
  // Rear magnet, spring hinge, clip and inset.
  if (z < -.235f) {
    float r = len(x, y);
    ADD(extrude(r - .685f, z + .432f, .065f, .034f), 5)
    ADD(extrude(r - .594f, z + .502f, .061f, .037f), 4)
    ADD(extrude(roundedRect(x, y, .601f, .87f, .32f), z + .535f, .092f, .06f), 4)
    ADD(extrude(roundedRect(x, y, .545f, .812f, .266f), z + .619f, .017f, .009f), 1)
    ADD(extrude(roundedRect(z + .69f, y - .47f, .124f, .115f, .044f), x, .252f, .021f), 5)
    ADD(extrude(len(z + .75f, y - .47f) - .102f, x, .325f, .019f), 4)
    ADD(extrude(len(z + .75f, y - .47f) - .055f, x, .33f, .006f), 5)
    ADD(extrude(len(z + .75f, y - .47f) - .029f, x, .34f, .005f), 6)
    float hinge = z + .797f + .073f * y;
    ADD(extrude(roundedRect(x, y, .618f, 1.f, .36f), hinge, .073f, .042f), 4)
    ADD(extrude(roundedRect(x, y, .598f, .988f, .34f), hinge + .071f, .014f, .011f), 14)
    ADD(extrude(roundedRect(x, y - .798f, .267f, .04f, .039f), hinge + .086f, .017f, .014f), 5)
    ADD(extrude(roundedRect(x, y + .49f, .448f, .341f, .106f), hinge - .08f, .049f, .019f), 5)
    ADD(extrude(roundedRect(z + .673f - .19f * y, y + .03f, .024f, .31f, .015f), x, .218f, .015f),
        6)
  }
  // Recessed grille and underside charging contacts.
  if (y > .81f) {
    float rim = roundedRect(x, z, .244f, .111f, .075f);
    ADD(extrude(rim, y - .976f, .024f, .012f), 5)
    ADD(extrude(rim + .019f, y - .999f, .005f, .004f), 9)
  }
  if (y < -.81f) {
    float slot = extrude(roundedRect(x, z, .312f, .17f, .083f), y + 1.01f, .043f, .012f);
    if (-slot > m) {
      m = -slot;
      id = 5;
    }
    for (int row = -1; row <= 1; row += 2) {
      for (int k = -1; k <= 1; k++)
        ADD(extrude(len(x - .16f * k, z - .075f * row) - .048f, y + .972f, .012f, .006f), 15)
    }
  }
  // Separate power (upper) and link (lower) travel.
  if (x > .72f) {
    for (int n = 0; n < 2; n++) {
      float dy = y - (n ? -.403f : .194f);
      float sd = roundedRect(z - .01f, dy, .15f, n ? .186f : .257f, .145f);
      // Machined opening with an internal rail and a black cavity. Both remain visible on
      // compression.
      float cut = extrude(sd, x - 1.055f, .182f, .009f);
      if (-cut > m) {
        m = -cut;
        id = 5;
      }
      ADD(extrude((abs(sd + .002f) - .006f), x - .982f, .026f, .004f), 6)
      ADD(extrude(sd + .009f, x - .88f, .039f, .008f), 5)
      float down = n ? tex.link : tex.power;
      float motion = .094f * down;
      ADD(extrude(sd + .021f, x - (.963f - motion), .099f, .022f), 10 + n)
      if (!n) {
        float a = roundedRect(z - .01f, dy, .063f, .171f, .062f);
        ADD(extrude(a, x - (1.056f - motion), .012f, .008f), 16)
      }
    }
    ADD(extrude(roundedRect(z, y - .688f, .134f, .061f, .059f), x - .929f, .034f, .011f), 5)
    ADD(extrude(roundedRect(z, y - .688f, .119f, .047f, .046f), x - .962f, .009f, .006f), 12)
  }
  if (x < -.75f)
    ADD(extrude(roundedRect(z, y - .688f, .123f, .053f, .049f), x + .944f, .025f, .009f), 13)
  return m;
}

#undef ADD
// Clip rays to the geometry bounds before marching.
inline float intersect(float3 ro, float3 rd, Surface tex, thread int &id) {
  float3 b = float3(1.084f, 1.038f, 1.025f);
  float3 c = float3(0);
  float3 base = float3(1 / (rd.x + 1e-12f), 1 / (rd.y + 1e-12f), 1 / (rd.z + 1e-12f));
  float3 q = base * (c - ro), r = float3(abs(base.x), abs(base.y), abs(base.z)) * b;
  float3 lo = q - r, hi = q + r;
  float t = max(0.f, max(lo.x, max(lo.y, lo.z))), mx = min(hi.x, min(hi.y, hi.z));
  if (mx < t)
    return 1e5f;
  for (int j = 0; j < 80 && t <= mx; j++) {
    float3 p = ro + rd * t;
    float a = shape(p, tex, id);
    if (a < .00025f)
      return t;
    t += a * .94f;
  }
  return 1e5f;
}
inline float3 surfaceNormal(float3 p, Surface tex, float e) {
  int id = 0;
  float3 a = float3(1, -1, -1), b = float3(-1, -1, 1), c = float3(-1, 1, -1), d = float3(1, 1, 1);
  return unit(a * shape(p + a * e, tex, id) + b * shape(p + b * e, tex, id) +
              c * shape(p + c * e, tex, id) + d * shape(p + d * e, tex, id));
}

inline float noise3(float3 p, float freq) {
  return grainHash((int)((p.x + 10) * freq) + (int)((p.y + 10) * freq) * 29171 +
                   (int)((p.z + 10) * freq) * 813) -
         .5f;
}
inline float occlude(float3 p, float3 n, Surface tex) {
  float ao = 0;
  int id = 0;
  for (int i = 0; i < 4; i++) {
    float d = .009f * (1 << i * 2);
    float a = shape(p + n * d, tex, id);
    ao += sat(1 - a / d) * (.24f - i * .025f);
  }
  return sat(1 - ao);
}
// Cool studio strips on brushed metal, glass and molded graphite.
inline float3 frost(float f) { return float3(.875f, .937f, 1.f) * f; }
inline float3 pearl(float f) { return float3(.955f, .976f, 1) * f; }
inline float3 ice(float f) { return float3(.67f, .842f, 1.02f) * f; }
inline float strip(float x, float w) { return bell(x / w) + .22f * bell(x / (w * 2.22f)); }
inline float3 micShade(int id, float3 p, float3 pos, float3 N, float3 n, float3 rd, Surface tex) {
  float t = .94f, sweep = .14f, x = p.x, y = p.y, z = p.z;
  float grain = noise3(p, 609.f) * .61f + noise3(p, 1146.f) * .39f;
  float ao = occlude(p, n, tex);
  float dotVN = sat(-dot(rd, N));
  float rim = pow(1 - dotVN, 3.4f);
  float3 R = rd - N * (2 * dot(rd, N));
  bool polished = (id == 6 || id == 3 || id == 10 || id == 11 || id == 16);
  float metal = polished ? 1.f : 0.f;
  float glass = id == 2 ? 1.f : 0.f;
  float r = metal ? .075f : (glass ? .087f : .167f);
  r += .029f * grain;
  float d = R.x * .79f + R.y * .58f - .199f * pos.x + .135f * pos.y;
  float soft = strip(d - .514f - .18f * sin(t * 1.65f), r + .055f) * (.52f + .41f * R.z);
  float streak = strip(d - sweep, r * .71f) * .61f + strip(d - sweep + .265f, r * 2.6f) * .23f;
  float top =
      strip(R.y - .758f + .035f * pos.y, r * .52f) * .61f + bell((R.y - .94f) / .27f) * .45f;
  float kick =
      strip(R.x + .726f + .051f * pos.x + .29f * R.y, r * .42f) * smoothRamp(.23f, -.68f, R.z);
  float broad =
      bell((R.x + .37f + .5f * R.y + .07f * x) / .62f) * smoothRamp(-.65f, .8f, R.y + .65f * R.z);
  float diffuse = sat(.39f + .48f * N.y - .24f * N.x + .091f * N.z);
  float right = strip(R.x - .82f - .07f * pos.x - .225f * R.y, .064f + .022f * metal) *
                    (.487f - .401f * R.z) +
                bell((R.x + .95f - .12f * R.y) / .166f) * .18f;
  float light = .82f * soft + streak + top + broad * .24f + .92f * kick + .26f * rim;
  float glint = smoothRamp(.67f, .996f, -R.z);
  float refl = metal ? .49f : glass ? .154f : .224f;
  if (id == 5)
    refl = .045f;
  float3 col = pearl(.026f + .073f * diffuse + light * refl + .24f * glint);
  col = col + frost((right * (.24f + .83f * rim) + rim * .18f) * .87f);
  if (id == 3) {
    float brush = grainHash((int)((y + 3) * 2445));
    float face = .48f + .265f * diffuse +
                 .322f * bell((x + .43f * y - .62f * sin(t * 1.6f)) / .18f) + .234f * light +
                 .041f * (brush - .5f);
    col = pearl((face * (.37f + .63f * sat(n.z))) + .36f * right);
  }
  // Smoked cover: perimeter, inlay shadow and internal traces.
  if (id == 2) {
    float edge = split(x, y, z);
    float u = x + .068f * rd.x, v = y + .055f * rd.y;
    float inner = roundedRect(u, v, .453f, .461f, .088f);
    float rail = bell(inner / .024f);
    float scr = bell((len(u - .656f, v + .679f) - .077f) / .027f);
    float pin = sat(1 - abs(fraction(v * 12) - .5f) * 1.76f) * bell((u + .55f) / .05f) *
                smoothRamp(.54f, .34f, abs(v));
    float traces = bell(roundedRect(u, v + .642f, .245f, .13f, .066f) / .021f);
    float detail = smoothRamp(.0f, -.05f, roundedRect(u, v + .64f, .29f, .158f, .074f));
    float glows = bell((u - .4f) / .099f) * bell((v - .632f) / .049f) +
                  bell((u + .331f) / .035f) * bell((v + .612f) / .032f) +
                  bell((u + .806f) / .023f) * bell((v + .088f) / .022f);
    float shiny = smoothRamp(-.04f, -.145f, edge);
    col = col * .76f + pearl((.044f + .064f * bell((x + .32f) * 1.24f)) * (.27f + .69f * shiny) +
                             .032f * rail - .023f * detail - .018f * traces + .027f * pin);
    col = col + pearl(.084f * scr + .126f * glows + .045f * pin +
                      .059f * bell((v - .626f) / .056f) * bell(u / .207f));
    col = col * (1 - .65f * bell(edge / .008f) - .23f * bell((edge + .053f) / .03f));
    col = col * (1 - .74f * smoothRamp(.022f, .000f,
                                       tex.mark((x - .004f) * 1.125f, (y + .006f) * 1.125f)));
    col = col + pearl(bell((edge + .016f) / .006f) * (.037f + .089f * light));
  }
  if (id == 1) {
    float seam = 1 - .748f * bell((y - .493f) / .005f) - .53f * bell(split(x, y, z) / .006f);
    col = (col * .938f + .021f) * seam;
  }
  if (id == 4 || id == 14) {
    col = col * .67f + .012f;
    if (id == 14)
      col = col * (1 - .38f * smoothRamp(.006f, -.001f, tex.mark(y * 1.22f, x * 1.22f)));
  }
  if (id == 5)
    col = col * .149f;
  if (id == 6)
    col = col * .54f;
  if (id == 15)
    col = float3(1, .79f, .43f) * (.56f + .6f * light);
  if (id == 9) {
    float u = x * 61, v = z * 56;
    float cell = len(fraction(u + .5f * floor(v)) - .5f, fraction(v) - .5f);
    col = col * (.087f + 1.36f * smoothRamp(.21f, .48f, cell));
  }
  if (id == 12)
    col = mix(float3(.17f, .19f, .205f), float3(.46f, .96f, .64f), tex.connected);
  if (id == 13)
    col = pearl(.36f);

  // Anodized switches and the engraved link glyph.
  if (id == 10 || id == 11 || id == 16) {
    float a = z - .01f, b = y - (id == 11 ? -.403f : .194f);
    float press = max(0.f, id == 11 ? tex.link : tex.power);
    col = col * (.56f + .25f * diffuse) + pearl(.062f);
    if (id == 10) {
      float sd = roundedRect(a, b, .062f, .17f, .061f);
      col = col * (1 - .64f * bell(sd / .01f));
    } else if (id == 16) {
      float satin = .039f * grainHash((int)((y + 1.f) * 1050));
      col = float3(.96f, .492f, .189f) *
                (.79f + .19f * bell((a - .026f) / .05f) + .149f * light + satin) +
            pearl(.13f * right + .05f);
    } else {
      float ink = 1;
      for (int l = -1; l < 2; l += 2) {
        float U = a * l, B = b * l;
        float chain = abs(roundedRect(U, B - .055f, .039f, .061f, .038f)) - .0107f;
        chain = max(chain, min(.054f - B, .012f - U));
        ink = min(ink, chain);
      }
      ink = min(ink, roundedRect(a, b, .0099f, .031f, .009f));
      col = mix(col, pearl(.75f + press * .6f),
                smoothRamp(.001f, -.001f, ink) * smoothRamp(.87f, .98f, n.x));
    }
    col = col + ice(press * .32f);
  }
  if (id == 2 || id == 1) {
    float diag = R.x + .41f * R.y - pos.x * .235f + pos.y * .065f - sweep;
    col = col + pearl((bell(diag / .06f) * .167f + bell(diag / .319f) * .055f) *
                      smoothRamp(-.75f, .65f, R.z));
  }
  if (x > .75f && z > -.32f) {
    for (int k = 0; k <= 1; k++) {
      float sd = roundedRect(z - .01f, y - (k ? -.403f : .194f), .15f, k ? .186f : .257f, .145f);
      float proximity = smoothRamp(.94f, 1.f, x);
      float amount = sat(k ? tex.link : tex.power);
      if (id == 1)
        col = col * (1 - .49f * bell(sd / .042f) * proximity);
      col = col + ice((amount * (1.52f * bell((sd + .006f) / .009f) + .16f * bell(sd / .047f) +
                                 .066f * bell(sd / .25f))) *
                      proximity);
    }
  }
  float edgebox = strip(R.x - .55f * R.y + .276f * pos.x - .185f * pos.y - .78f * sweep,
                        .036f + .064f * (1 - metal));

  if (id == 1 || id == 2 || id == 4 || id == 6 || id == 10 || id == 11)
    col = col * (.757f + .156f * light) + frost((.046f + .139f * rim) * edgebox + .04f * glint);
  if (id == 2 || id == 3 || id == 1)
    col = col + pearl(.23f * bell((d - sweep - .071f) / .036f) * bell(pos.y - .5f) *
                      (.67f - .63f * dotVN + .24f * glass));
  col = col * (.24f + .76f * ao) + grain * (glass ? .059f : .045f);
  return col;
}

inline float3x3 rotation(float a, float b, float c) {
  float3x3 yaw(float3(cos(a), 0, -sin(a)), float3(0, 1, 0), float3(sin(a), 0, cos(a)));
  float3x3 pitch(float3(1, 0, 0), float3(0, cos(b), sin(b)), float3(0, -sin(b), cos(b)));
  float3x3 roll(float3(cos(c), sin(c), 0), float3(-sin(c), cos(c), 0), float3(0, 0, 1));
  return roll * pitch * yaw;
}

kernel void transmitter(texture2d<float, access::write> output [[texture(0)]],
                        texture2d<float> emblem [[texture(1)]],
                        constant MicPose &pose [[buffer(0)]],
                        uint2 pixel [[thread_position_in_grid]]) {
  if (pixel.x >= output.get_width() || pixel.y >= output.get_height())
    return;
  Surface surface{emblem, pose.link, pose.power, pose.connected};
  float3x3 model = rotation(pose.yaw, pose.pitch, pose.roll);
  float3 eye(0, 0, 9);
  float3 origin = transpose(model) * eye;
  float3 color(0);
  float hits = 0;
  int samples = int(pose.samples);
  for (int i = 0; i < samples * samples; ++i) {
    float2 offset = (float2(i % samples, i / samples) + .5f) / pose.samples;
    float2 plane = ((float2(pixel) + offset) / float(output.get_width()) - .5f) * pose.span;
    float3 ray = normalize(float3(plane.x, -plane.y, -9));
    float3 direction = transpose(model) * ray;
    int material = 0;
    float t = intersect(origin, direction, surface, material);
    if (t > 100)
      continue;
    float3 p = origin + direction * t;
    float3 normal = surfaceNormal(p, surface, .001f);
    float3 lit =
        saturate(micShade(material, p, eye + ray * t, model * normal, normal, ray, surface));
    color += lit * lit;
    hits += 1;
  }
  float alpha = hits / (pose.samples * pose.samples);
  output.write(float4(sqrt(color / max(1.f, hits)) * alpha, alpha), pixel);
}
