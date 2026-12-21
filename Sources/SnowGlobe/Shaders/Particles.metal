#include <metal_stdlib>
using namespace metal;

// UNITS AND COORDINATES. The simulation works in globe radii: the origin is
// the center, +y is up and +z points toward the viewer (particles are drawn
// with a camera at z = 3.8). The glass interior is radius 0.94; context
// particles keep inside 0.86 to 0.90. On screen the globe's radius is
// GLOBE_RADIUS_FRACTION (0.445) of the view's shorter side, its diameter 0.89.
// Times are seconds; every clock arrives modulo TIME_PERIOD (see the clock
// helpers). Velocities are radii per second of flow time (Uniforms.motion.x):
// the flow clock runs at motion.y times real time, so real speed is
// velocity * motion.y. Kernels advance by the fixed step timing.y (1/120 s).
//
// TUNED NUMBERS. Most coefficients in currentPoint, advanceParticle and
// makeParticleVertex were tuned by eye for the look; they are positions and
// amplitudes in radii, rates per flow-second, and brightness factors. The
// regression tests in RenderValidation.swift pin the resulting behavior.

// Mirrors Particle and Uniforms in ParticleRenderer.swift; field order and
// sizes must match exactly (LayoutTests checks every offset). Four-float
// fields keep the CPU/GPU layout explicit, including on a future iOS host.
struct Particle {
    float4 position;   // xyz in radii, visibility 0...1
    float4 velocity;   // xyz in radii per flow-second, collision afterglow
    float4 orbit;      // phase (radians), radial seed, vertical seed, current (ring) index 0...4 as a float
    // random seed, energy, size seed, and w, which is overloaded: the speech
    // ribbon or live-waveform phase (radians), or -100 meaning "asleep in the
    // snow bed" (set and tested with < -50 in advanceParticle).
    float4 appearance;
};
struct Uniforms {
    float4 timing;     // time, fixed dt, smoothed activity, smoothed dark mode
    float4 viewport;   // pixels wide, pixels high, backing scale, EDR headroom
    uint4 counts;     // particle count, grid side, cell capacity, latest history sample
    float4 motion;    // integrated flow time, motion clock rate, spatial fullness, effective disc blend
    float4 controls;  // particle density multiplier, particle size multiplier, trail length, activity sparkle
    float4 orientation; // integrated current-frame quaternion, xyz imaginary / w real
    float4 response; // effort boost, speech history cursor, speech expression, history span
    float4 speech; // audio envelope, syllable accent, speech time, ribbon presence
    float4 speechLight; // flash gain, fast loudness envelope, fast onset envelope, speech presence
    float4 speechMode; // live waveform blend, live history span, PCM data available, PCM sample count
    float4 connection; // eased connection/lift, requested connected state, transparent background, reserved
    float4 optics; // glass strength, glass opacity, live backdrop available, saturation of the snow's own colors (1 = original)
    float4 backdropUV; // viewport origin and size in normalized backdrop coordinates
    float4 inertia; // opposite container acceleration in radii/s², decaying agitation
    float4 gravity; // normalized down direction, physical input enabled
    float4 presentation; // cloud (1: the snow alone on black, no glass), drawing scale, edge fade start and end (see edgeFade)
    float4 olderFlurry; // the older of the two flurries drawn: hue, start (a clock reading), number (picks its grains), 1 in use / 0 empty
    float4 newerFlurry; // the newer, likewise; where the two color a grain equally, its hue shows
    float4 tints; // saturation of the older flurry, of the newer; the accent's hue, its share of the activity (eased)
};

// Shared with ParticleRenderer.swift, ContextParticles.swift and
// Flurries.swift, which keep their own copies of these numbers; LayoutTests
// reads every value below through layoutProbe and fails if the two sides
// disagree.
constant float TAU = 6.28318530718;
constant uint GRID = 32;              // collision grid cells per side (ParticleRenderer.gridSide)
constant uint CELL_CAPACITY = 32;     // particle slots per grid cell (cellCapacity)
constant uint HISTORY_SAMPLES = 256;  // trail positions kept per particle (historySamples)
constant uint TRAIL_SEGMENTS = 24;    // segments drawn per trail (trailSegments)
constant uint SPEECH_SAMPLES = 480;   // speech level history, one per step (speechHistorySamples)
// The particle population: two banks of 16,800 (the original population and a
// second bank for densities from 100% to 200%). Within a bank, the first 7,200
// slots are the main stream and four rings of 2,400 follow.
constant uint BANK_PARTICLES = 16800;        // ParticleRenderer.baseParticleCount
constant uint TOTAL_PARTICLES = 33600;       // ParticleRenderer.particleCount
constant uint MAIN_STREAM_PARTICLES = 7200;  // ParticleRenderer.mainStreamParticles
constant uint RING_PARTICLES = 2400;         // per extra current; Swift has no copy
// Effort above which crossing currents collide (ParticleRenderer.collisionActivity).
constant float COLLISION_ACTIVITY = 0.79;
// The globe's on-screen radius as a fraction of the view's shorter side; its
// diameter is twice this (ParticleRenderer.globeRadiusFraction).
constant float GLOBE_RADIUS_FRACTION = 0.445;
// Seconds a released fragment keeps its tint (ContextParticles.fragmentAfterglow).
constant float FRAGMENT_AFTERGLOW = 6.0;
// Seconds a flurry lasts (SnowGlobeFlurry.duration).
constant float FLURRY_DURATION = 5.0;

// A flurry (Uniforms.olderFlurry, newerFlurry) colors FLURRY_SHARE of the
// grains, a different set for each, toward its hue at its own saturation
// (Uniforms.tints): the color rises over FLURRY_RISE seconds, holds until
// FLURRY_HOLD and is gone by FLURRY_DURATION. Swift has no copy of the share,
// the rise or the hold; see flurryAmount.
constant float FLURRY_SHARE = 0.30;
constant float FLURRY_RISE = 0.3;
constant float FLURRY_HOLD = 1.0;

// An accent (Uniforms.tints.zw) shows in the crossing rings that carry its
// share of the activity (see accentTint): ACCENT_SHARE of such a ring's
// grains, a set of their own, turn toward the accent's hue, as far as the
// ring carries it. The shade is pale: ACCENT_SATURATION is its saturation,
// as a color and as a pigment in the light appearance. Swift has no copy.
constant float ACCENT_SHARE = 0.50;
constant float ACCENT_SATURATION = 0.50;

// Per-particle random numbers in [0, 1). The argument of sin() reaches
// several million, where Metal's fast sin() is not accurate on every GPU (on
// an M1 Max it gave 65 distinct values in 1,000 bins for 33,600 consecutive
// ids, and the particles' random choices clumped). precise::sin more than
// doubles the idle frame's GPU time, so the argument is reduced here instead,
// by whole turns in two parts (Cody-Waite: 2*pi as a float and its
// remainder). For every input the shader uses (ids up to about 40,000, drift
// cells up to 140,000) that leaves it within +-4.7, where the fast sin()
// errs by under 1e-6; past n of about 800,000 k no longer fits a float. Both
// fma() calls must stay fused: as a separate multiply and subtract,
// x - k*hi loses the low bits this relies on. HashQualityTests checks it.
float hash(float n) {
    float x = n * 127.1 + 311.7;
    float k = rint(x * 0.159154943);          // whole turns, 1/(2*pi)
    float r = fma(-k, 6.28318548, x);         // 2*pi rounded to float
    r = fma(k, 1.74845553e-07, r);            // ... plus what that rounding lost
    return fract(sin(r) * 43758.5453);
}
// Test hook for HashQualityTests (not used by the renderer):
// out[i] = hash(float(i)*mapping.x + mapping.y).
kernel void hashProbe(device float *out [[buffer(0)]],
                      constant float2 &mapping [[buffer(1)]],
                      uint id [[thread_position_in_grid]]) {
    out[id] = hash(float(id)*mapping.x + mapping.y);
}

// ---- Time on the GPU -------------------------------------------------------
// The CPU sends every clock (simulation, flow and speech time, and context
// breakup start times) modulo TIME_PERIOD seconds; ShaderClock.swift sets the
// value. Every time-driven term below goes through one of these helpers,
// which make it exactly periodic over TIME_PERIOD, so the wrap is seamless,
// and keep every sin()/cos() argument small, where the fast sin() is
// accurate (on an M1 Max its error grows about 8.6e-8 per unit of argument).
constant float TIME_PERIOD [[function_constant(0)]];

// Value noise over time: random values per cell, joined by quintic
// interpolation, which gives continuous velocity and acceleration. Slowly
// changing random values create drift without a repeating sine-wave cadence.
// The noise is read at t*rate + offset, made exactly periodic in t: the rate
// is rounded to a whole number n of noise cells per period (a change of at
// most 0.5/TIME_PERIOD cells per second), and the time part of the cell
// index wraps modulo n. The whole part of the offset is added after the wrap,
// so each constant offset (and so each particle) keeps its own cells. Because
// the rate is rounded, the cells' timing drifts from floor(t*rate + offset)
// by up to half a cell by the end of the period. Cell numbers stay below
// 114,843 (fastest rate 14 cells/s plus offsets). n/TIME_PERIOD is exact
// because TIME_PERIOD is a power of two. t must be in [0, TIME_PERIOD). The
// offset must not vary continuously (with position, say): it would jump
// where it crosses a whole number during the last cell of a period; use
// clockDriftField for that.
float clockDrift(float t, float rate, float offset) {
    float n = max(1.0, rint(rate*TIME_PERIOD));
    float whole = floor(offset);
    // x is in [0, n+1]. It can round to exactly n+1 just below the period:
    // then cell is n+1, a is 1 and f is 0, the same value as cell n with f -> 1.
    float x = t*(n/TIME_PERIOD) + (offset-whole);
    float cell = floor(x), f = x-cell;
    float a = cell >= n ? cell-n : cell;            // cell modulo n
    float b = a+1.0 >= n ? a+1.0-n : a+1.0;         // next cell modulo n
    float blend = f*f*f*(f*(f*6.0-15.0)+10.0);
    return mix(hash(a+whole),hash(b+whole),blend)*2.0-1.0;
}

// clockDrift for an offset that varies continuously, such as one computed from
// a particle's position. clockDrift adds the whole part of its offset after
// the wrap, which keeps constant per-particle offsets from aliasing but makes
// the value jump where the offset crosses a whole number during the last cell
// of each period. Here the whole x = t*n/period + offset wraps modulo n
// instead, so the value is continuous in both t and offset. The offset must
// stay in [0, n-1); the two callers use about 31 to 165 against n of 1,802
// and 1,884, so no two offsets share cells.
float clockDriftField(float t, float rate, float offset) {
    float n = max(1.0, rint(rate*TIME_PERIOD));
    float x = t*(n/TIME_PERIOD) + offset;           // in [offset, n+offset+1]
    float cell = floor(x), f = x-cell;
    float a = cell >= n ? cell-n : cell;            // cell modulo n
    float b = a+1.0 >= n ? a+1.0-n : a+1.0;         // next cell modulo n
    float blend = f*f*f*(f*(f*6.0-15.0)+10.0);
    return mix(hash(a),hash(b),blend)*2.0-1.0;
}

// The two noise fields that vary with a particle's position: the pressure that
// bunches the flow and the traveling return plumes. Named so ShaderClockTests
// can probe exactly what the integrator uses.
float pressureNoise(float t, float3 position, float ring) {
    return clockDriftField(t,0.22,dot(position,float3(1.7,2.1,0.5))+ring*31.0+59.0);
}
float returnPlumeNoise(float t, float3 position, float ring) {
    return clockDriftField(t,0.23,ring*7.0+dot(position,float3(1.1,0.6,-0.4))+33.0);
}

// The angle t*rate, exactly periodic in t: the rate is rounded to whole turns
// per period, and the result is reduced to [0, TAU) so sin() and cos() of it
// stay accurate. A negative rate turns the other way. The rounding changes a
// rate by at most 0.29% (the slowest, 0.13 per second).
float clockAngle(float t, float rate) {
    float turns = rint(rate*TIME_PERIOD/TAU);
    return TAU*fract(t*(turns/TIME_PERIOD));
}

// The difference between two clock readings sent modulo TIME_PERIOD, folded
// into [-TIME_PERIOD/2, TIME_PERIOD/2). Exact for the few-second spans the
// shader compares (fragment release and afterglow, context breakups).
float clockDelta(float d) {
    return d - TIME_PERIOD*floor(d/TIME_PERIOD + 0.5);
}

// The time-driven noise of a particle's shimmer and of the live waveform's
// jitter, named so ShaderClockTests can probe exactly what is drawn.
float shimmerNoise(float t, float seed) {
    return clockDrift(t,0.70+seed*0.85,seed*165.0+19);
}
float speechJitterNoise(float t, uint id) {
    return clockDrift(t,0.8,float(id)*0.73);
}

// Test hook for ShaderClockTests (not used by the renderer). For particle i at
// clock reading params.x: mode 0 is shimmerNoise, 1 a copy of the fragment
// twinkle in fragmentGlow (moved into a function of its own it drew one pixel
// differently), 2 speechJitterNoise, 3 sin(clockAngle(t, params.y)), 4
// clockDrift(t, params.y, float(i)*params.w), and 5 and 6 the integrator's
// pressureNoise and returnPlumeNoise for ring params.y at the position
// (-0.9 + i*params.w, 0.1, -0.2), a line through the globe.
kernel void clockProbe(device float *out [[buffer(0)]],
                       constant float4 &params [[buffer(1)]],
                       uint id [[thread_position_in_grid]]) {
    float t = params.x;
    float seed = hash(float(id)+47.0);   // p.appearance.x, as initializeParticles sets it
    uint mode = uint(params.z);
    float value;
    if (mode == 0) value = shimmerNoise(t,seed);
    else if (mode == 1) value = clockDrift(t,6.0+3.0*hash(float(id)+6101.0),hash(float(id)+6113.0)*91.0);
    else if (mode == 2) value = speechJitterNoise(t,id);
    else if (mode == 3) value = sin(clockAngle(t,params.y));
    else if (mode == 4) value = clockDrift(t,params.y,float(id)*params.w);
    else {
        float3 position = float3(-0.9+float(id)*params.w,0.1,-0.2);
        value = mode == 5 ? pressureNoise(t,position,params.y) : returnPlumeNoise(t,position,params.y);
    }
    out[id] = value;
}

float3 curlLayer(float3 q, float phase) {
    // Curl of A = (sin(y+phase)cos(z), sin(z+phase)cos(x),
    //              sin(x+phase)cos(y)). Nearby particles share these eddies.
    return float3(-sin(q.x+phase)*sin(q.y)-cos(q.z+phase)*cos(q.x),
                  -sin(q.y+phase)*sin(q.z)-cos(q.x+phase)*cos(q.y),
                  -sin(q.z+phase)*sin(q.x)-cos(q.y+phase)*cos(q.z));
}

float3 eddies(float3 position, float time) {
    float3 offset = float3(clockDrift(time,0.11,31.0),clockDrift(time,0.09,79.0),clockDrift(time,0.13,137.0));
    return curlLayer(position*3.7+offset,clockAngle(time,0.16))*0.65
         + curlLayer(position*8.1-offset*0.7,clockAngle(time,-0.21))*0.20;
}

float3 rotateX(float3 v, float a) {
    float s = sin(a), c = cos(a);
    return float3(v.x, c*v.y-s*v.z, s*v.y+c*v.z);
}
float3 rotateZ(float3 v, float a) {
    float s = sin(a), c = cos(a);
    return float3(c*v.x-s*v.y, s*v.x+c*v.y, v.z);
}
float3 orientCurrent(float3 v, constant Uniforms &u) {
    // Rotate the guiding flow, not the rendered particles. Inertia, eddies and
    // the glass still determine how each particle follows the moving plane.
    float3 q = u.orientation.xyz;
    return v + 2.0*cross(q,cross(q,v)+u.orientation.w*v);
}
float ringPresence(uint ring, float activity) {
    if (ring == 0) return 1.0;
    if (ring == 1) return smoothstep(0.32,0.50,activity);
    float start = 0.46 + float(ring-1)*0.085;
    return smoothstep(start, start+0.22, activity);
}

float2 currentTilt(float ring, float activity, float time) {
    float2 tilt = float2(0.20,0.015*sin(clockAngle(time,0.13)));
    if (ring < 1.5) {
        // Share the primary current's slow wandering so the second stays
        // roughly perpendicular. Small independent drift keeps it alive.
        tilt.x += (0.045+activity*0.19)*clockDrift(time,0.16,17.0);
        tilt.y += (0.035+activity*0.23)*clockDrift(time,0.12,91.0);
        if (ring > 0.5) {
            tilt.x += TAU*0.25+0.045*clockDrift(time,0.17,137.0);
            tilt.y += 0.045*clockDrift(time,0.14,163.0);
        }
        return tilt;
    }
    tilt.x = ring == 2 ? -0.72 : ring == 3 ? 1.10 : -1.05;
    tilt.y = ring == 2 ? 0.50 : ring == 3 ? 0.70 : -0.67;
    tilt.x += (0.045+activity*0.19)*clockDrift(time,0.16,ring*21.7+17.0);
    tilt.y += (0.035+activity*0.23)*clockDrift(time,0.12,ring*17.3+91.0);
    return tilt;
}

float3 currentCenter(float ring, float activity, float time) {
    float expansion = smoothstep(0.02,0.55,activity);
    float y = ring < 0.5 ? mix(-0.55,-0.02,expansion) : (ring-2.5)*0.08;
    return float3(0,y,0)
         + float3(clockDrift(time,0.13,ring*17+31),clockDrift(time,0.11,ring*23+61),0)
         * (0.013+0.030*activity);
}

// Where on its current a particle with this orbit phase should be: radius,
// tilt, center and cross-section all wander with flow time. Tuned by eye.
float3 currentPoint(Particle p, float phase, constant Uniforms &u) {
    float a = u.motion.z;
    float t = u.motion.x;
    float ring = p.orbit.w;
    float seed = p.appearance.x;
    float expansion = smoothstep(0.02, 0.75, a);
    float radius = mix(0.47, 0.84, expansion);
    float2 tilt = currentTilt(ring,a,t);
    if (ring > 0.5) {
        radius = 0.80 - 0.035 * cos(ring*2.0);
    }
    radius *= 1.0+(0.035+0.035*a)*clockDrift(t,0.19,ring*19+57);

    // A bell-shaped cross-section feathers into wisps instead of terminating
    // at a uniformly populated tube edge. Its lanes keep migrating over time.
    float spread = sqrt(-2.0*log(max(0.012,p.orbit.y)));
    float2 section = spread*float2(cos(p.orbit.z*TAU),sin(p.orbit.z*TAU));
    float laneRate = 0.14+seed*0.12, laneOffset = seed*37.0;
    float thickness = mix(0.037,0.155,smoothstep(0.0,0.85,a));
    float swell = 1.0+0.32*sin(phase*2.0+clockDrift(t,0.15,23+ring)*2.0);
    float r = radius + section.x*thickness*swell;
    r += (0.013+0.040*a)*clockDrift(t,laneRate,laneOffset+81.0);
    r += (0.016+0.048*a)*sin(2.0*phase+clockDrift(t,0.17,ring*11+9)*2.0);
    r += (0.009+0.024*a)*sin(3.0*phase+clockDrift(t,0.13,ring*17+44)*3.0);
    float height = section.y*thickness*1.05*swell;
    height += (0.010+0.035*a)*clockDrift(t,laneRate,laneOffset+177.0);
    height += (0.015+0.051*a)*sin(phase*2.0+clockDrift(t,0.14,ring*23+73)*2.0);
    height += (0.006+0.020*a)*sin(phase*3.0+clockDrift(t,0.18,ring*19+101)*3.0);
    if (u.motion.w > 0) {
        // Square-root sampling distributes particles across the disc's area,
        // including the center, without concentrating them into a bright knot.
        float areaSeed = hash(seed*403.0+101.0);
        // The glass sets the disc's reach, even at rest. Outer lanes aim
        // slightly through it so the wall, rather than a smaller invisible
        // orbit, bends their motion. The inner area remains populated.
        float discRadius = 1.06*sqrt(max(0.002,areaSeed));
        discRadius += section.x*thickness*0.25+(0.008+0.015*a)*clockDrift(t,laneRate,laneOffset+81.0);
        r = mix(r,max(0.025,discRadius),u.motion.w);
    }
    float3 q = float3(r*cos(phase), height, r*sin(phase));
    q = orientCurrent(rotateZ(rotateX(q, tilt.x), tilt.y),u);
    q += currentCenter(ring,a,t);
    return q;
}

// Mirrors ContextSlot and ContextBody in ContextParticles.swift. Each slot is
// one large particle standing for a file the agent can see.
struct ContextSlot {
    float4 orbit; // phase, presence, remaining fraction, hue of the large form (the fragments take it too)
    float4 merge; // breakup start, duration (0 = none), fragment target, recruit gate
    float4 look;  // size scale, snap to orbit, emphasis (0 to 1, eased on the CPU), bead amount (0 large, 1 bead, eased on the CPU)
    float beadHue; // hue of the bead form
    float ring;    // ring amount (0 solid, 1 open ring, eased on the CPU)
    float ripple;  // ripple amount (0 none, 1 full, eased on the CPU)
};
struct ContextBody {
    float4 position; // xyz, unused
    float4 velocity; // xyz in real time, unused
};
constant uint CONTEXT_SLOTS = 6;
// A context particle that asks for attention (look.z) swells to
// 1 + CONTEXT_PULSE_GROWTH times its size and back once every
// CONTEXT_PULSE_PERIOD seconds (see contextPulse).
constant float CONTEXT_PULSE_PERIOD = 1.0;
constant float CONTEXT_PULSE_GROWTH = 0.4;
// A context particle with a ring amount (ring) is drawn as an open ring: its
// body becomes a band from CONTEXT_RING_INNER of its core radius to the edge,
// at CONTEXT_RING_LEVEL, its hot center goes, and its halo and star glints
// fall to CONTEXT_RING_HALO and CONTEXT_RING_GLINT of theirs. The band carries
// more light than the body it replaces, to make up for the center.
constant float CONTEXT_RING_INNER = 0.62;
constant float CONTEXT_RING_LEVEL = 0.55;
constant float CONTEXT_RING_HALO = 0.30;
constant float CONTEXT_RING_GLINT = 0.25;
// One with a ripple amount (ripple) sends a thin ring from its edge once every
// CONTEXT_RIPPLE_PERIOD seconds, out to CONTEXT_RIPPLE_REACH core radii at
// rest, CONTEXT_RIPPLE_WIDTH core radii wide but never under
// CONTEXT_RIPPLE_MIN_PIXELS pixels, at CONTEXT_RIPPLE_STRENGTH as it leaves,
// rising over the first CONTEXT_RIPPLE_RISE of its period so it does not
// flash on, and fading as (1 - phase)^CONTEXT_RIPPLE_FADE. In the light
// appearance it takes CONTEXT_RIPPLE_LIGHT of the pigment and as much of the alpha.
constant float CONTEXT_RIPPLE_PERIOD = 1.2;
constant float CONTEXT_RIPPLE_REACH = 3.0;
constant float CONTEXT_RIPPLE_WIDTH = 0.07;
constant float CONTEXT_RIPPLE_MIN_PIXELS = 0.8;
constant float CONTEXT_RIPPLE_STRENGTH = 0.85;
constant float CONTEXT_RIPPLE_RISE = 0.06;
constant float CONTEXT_RIPPLE_FADE = 1.3;
constant float CONTEXT_RIPPLE_LIGHT = 0.9;
// A flurry's wide ripple (SnowGlobeFlurry.ripple, see wideRippleVertex) is
// one such ring, sent once: from 1 to FLURRY_RIPPLE_REACH core radii of a
// bead at its place, at FLURRY_RIPPLE_STRENGTH, over
// SnowGlobeFlurry.rippleDuration (the CPU sends its phase), with the width,
// rise, fade and light of the ripple above.
constant float FLURRY_RIPPLE_REACH = 9.0;
constant float FLURRY_RIPPLE_STRENGTH = 1.3;
// A bead (look.w) is a lighter, brighter shade of its hue than a large
// particle of that hue: less saturated and brighter by CONTEXT_BEAD_GAIN. In
// the light appearance its pigment is fully saturated and darker than a large
// particle's, its value CONTEXT_BEAD_PIGMENT_VALUE times theirs, so that it
// stands out from the snow's blue body (see contextColor, contextPigment).
constant float CONTEXT_BEAD_SATURATION = 0.70;
constant float CONTEXT_BEAD_GAIN = 1.15;
constant float CONTEXT_BEAD_PIGMENT_SATURATION = 1.0;
constant float CONTEXT_BEAD_PIGMENT_VALUE = 0.55;
// A bead's width as a fraction of a large particle's (ContextParticles.beadSize).
constant float CONTEXT_BEAD_SIZE = 0.55;
// A particle's followers (SnowGlobeContextItem.followers, see
// followerVertex): small dots along the path it has traveled, measured in the
// core radius of a bead at its place whatever the particle is, so that a dot
// is the same thing behind every form. Each is FOLLOWER_SIZE of that radius
// but never under FOLLOWER_MIN_PIXELS pixels, and they are FOLLOWER_SPACING
// apart. The first stands FOLLOWER_FIRST radii behind a bead, and
// FOLLOWER_CLEAR radii beyond the edge of a large particle or a ring. They
// are a pale shade of their hue, FOLLOWER_SATURATION, so that they read as
// white with a breath of it; in the light appearance they are a pigment of
// FOLLOWER_PIGMENT_SATURATION at FOLLOWER_PIGMENT_VALUE of a large
// particle's value, darker than the snow, so that they show on it in gray too.
constant float FOLLOWER_SIZE = 0.58;
constant float FOLLOWER_MIN_PIXELS = 1.2;
constant float FOLLOWER_FIRST = 2.2;
constant float FOLLOWER_CLEAR = 1.4;
constant float FOLLOWER_SPACING = 1.6;
constant float FOLLOWER_SATURATION = 0.24;
constant float FOLLOWER_PIGMENT_SATURATION = 0.50;
constant float FOLLOWER_PIGMENT_VALUE = 0.35;
// Matches ContextParticles.releaseExponent: sparse first fragments, then a crumble.
constant float RELEASE_EXPONENT = 0.6;

// Each context particle rides its own ring inside the stream's volume: a
// distinct tilt, radius, and height per slot, sharing the stream's slow
// wandering so the rings stay related as it moves.
constant float2 CONTEXT_TILT[6] = {float2(0.00,0.00),float2(0.34,0.22),float2(-0.30,0.30),
                                   float2(0.18,-0.36),float2(-0.40,-0.16),float2(0.46,-0.06)};
constant float CONTEXT_RADIUS[6] = {0.92,0.78,0.86,0.70,0.96,0.82};
constant float CONTEXT_LIFT[6] = {0.00,0.07,-0.06,0.10,-0.09,0.03};

// Test hook for LayoutTests (not used by the renderer): writes the constants
// shared with Swift, then each shared struct's size and field offsets in bytes,
// in the order LayoutTests reads them.
kernel void layoutProbe(device float *out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    if (id != 0) return;
    uint i = 0;
    out[i++] = GRID; out[i++] = CELL_CAPACITY; out[i++] = HISTORY_SAMPLES; out[i++] = TRAIL_SEGMENTS;
    out[i++] = SPEECH_SAMPLES; out[i++] = BANK_PARTICLES; out[i++] = TOTAL_PARTICLES;
    out[i++] = MAIN_STREAM_PARTICLES; out[i++] = RING_PARTICLES; out[i++] = COLLISION_ACTIVITY;
    out[i++] = GLOBE_RADIUS_FRACTION; out[i++] = FRAGMENT_AFTERGLOW; out[i++] = RELEASE_EXPONENT;
    out[i++] = CONTEXT_SLOTS; out[i++] = FLURRY_DURATION; out[i++] = CONTEXT_BEAD_SIZE;
    out[i++] = sizeof(Particle);
    out[i++] = __builtin_offsetof(Particle, position); out[i++] = __builtin_offsetof(Particle, velocity);
    out[i++] = __builtin_offsetof(Particle, orbit); out[i++] = __builtin_offsetof(Particle, appearance);
    out[i++] = sizeof(Uniforms);
    out[i++] = __builtin_offsetof(Uniforms, timing); out[i++] = __builtin_offsetof(Uniforms, viewport);
    out[i++] = __builtin_offsetof(Uniforms, counts); out[i++] = __builtin_offsetof(Uniforms, motion);
    out[i++] = __builtin_offsetof(Uniforms, controls); out[i++] = __builtin_offsetof(Uniforms, orientation);
    out[i++] = __builtin_offsetof(Uniforms, response); out[i++] = __builtin_offsetof(Uniforms, speech);
    out[i++] = __builtin_offsetof(Uniforms, speechLight); out[i++] = __builtin_offsetof(Uniforms, speechMode);
    out[i++] = __builtin_offsetof(Uniforms, connection); out[i++] = __builtin_offsetof(Uniforms, optics);
    out[i++] = __builtin_offsetof(Uniforms, backdropUV); out[i++] = __builtin_offsetof(Uniforms, inertia);
    out[i++] = __builtin_offsetof(Uniforms, gravity); out[i++] = __builtin_offsetof(Uniforms, presentation);
    out[i++] = __builtin_offsetof(Uniforms, olderFlurry); out[i++] = __builtin_offsetof(Uniforms, newerFlurry);
    out[i++] = __builtin_offsetof(Uniforms, tints);
    out[i++] = sizeof(ContextSlot);
    out[i++] = __builtin_offsetof(ContextSlot, orbit); out[i++] = __builtin_offsetof(ContextSlot, merge);
    out[i++] = __builtin_offsetof(ContextSlot, look);
    out[i++] = __builtin_offsetof(ContextSlot, look) + 2*sizeof(float);   // look.z, the emphasis
    out[i++] = __builtin_offsetof(ContextSlot, look) + 3*sizeof(float);   // look.w, the bead amount
    out[i++] = __builtin_offsetof(ContextSlot, beadHue);
    out[i++] = __builtin_offsetof(ContextSlot, ring); out[i++] = __builtin_offsetof(ContextSlot, ripple);
    out[i++] = sizeof(ContextBody);
    out[i++] = __builtin_offsetof(ContextBody, position); out[i++] = __builtin_offsetof(ContextBody, velocity);
}

float3 contextPoint(ContextSlot s, uint slot, constant Uniforms &u) {
    float a = u.motion.z, t = u.motion.x;
    float phase = s.orbit.x;
    float radius = mix(0.47,0.84,smoothstep(0.02,0.75,a))*CONTEXT_RADIUS[slot];
    radius *= 1.0+0.04*clockDrift(t,0.19,float(slot)*13.0+57.0);
    float height = CONTEXT_LIFT[slot]+(0.015+0.03*a)*sin(phase*2.0+clockDrift(t,0.14,float(slot)*7.0+5.0)*2.0);
    float3 q = float3(radius*cos(phase),height,radius*sin(phase));
    float2 tilt = currentTilt(0.0,a,t)+CONTEXT_TILT[slot]
                + float2(0.05*clockDrift(t,0.11,float(slot)*29.0),0.04*clockDrift(t,0.13,float(slot)*37.0));
    q = orientCurrent(rotateZ(rotateX(q,tilt.x),tilt.y),u)+currentCenter(0.0,a,t);
    float reach = length(q);
    return reach > 0.86 ? q*0.86/reach : q;
}

// Speech enters behind the left shoulder; older syllables cross the front. Samples
// come from the audio player's timeline, with a small spatial filter to soften
// 10 ms envelope edges without inventing a periodic carrier wave.
float2 speechAt(float age, constant float2 *samples, constant Uniforms &u) {
    float lookback = clamp(age/u.timing.y,0.0,float(SPEECH_SAMPLES-4));
    uint whole = uint(lookback);
    float f = fract(lookback);
    uint cursor = uint(u.response.y);
    float2 a = samples[(cursor+SPEECH_SAMPLES-whole)%SPEECH_SAMPLES];
    float2 b = samples[(cursor+SPEECH_SAMPLES-whole-1)%SPEECH_SAMPLES];
    float2 c = samples[(cursor+SPEECH_SAMPLES-whole-2)%SPEECH_SAMPLES];
    return mix(a*0.65+b*0.35,b*0.65+c*0.35,f*f*(3.0-2.0*f));
}

float speechAge(float phase, constant Uniforms &u) {
    float progress = (cos(phase)+1.0)*0.5;
    float age = 0.35+progress*u.response.w;
    // The newest sound begins on the rear-left arc, before the visible front
    // sweep. By the time it rounds the shoulder the syllable is established.
    float normalized = fmod(phase+TAU,TAU);
    if (normalized > TAU*0.5 && normalized < TAU*0.5+0.55) {
        age = 0.35*(1.0-(normalized-TAU*0.5)/0.55);
    }
    return age;
}

float speechFacing(float phase) {
    // Release amplitude behind the glass so the returning traces do not
    // compete with the front waveform or draw duplicate peaks across it.
    return smoothstep(-0.50,0.20,sin(phase));
}

float liveWaveformWeight(constant Uniforms &u) {
    return u.speechMode.x*u.speechLight.w*smoothstep(0.0,0.10,u.response.z);
}

float liveWaveformAge(uint id, constant Uniforms &u) {
    // New speech enters at the left; increasing age carries its shape right.
    return hash(float(id)+3571.0)*u.speechMode.y;
}

float3 liveWaveformPosition(uint id, constant float2 *samples, constant float2 *waveform, constant Uniforms &u) {
    // Stable horizontal stations sample only the most recent audio. No phase
    // clock or scrolling particle transport: all ongoing motion is vertical.
    float x = (hash(float(id)+3571.0)*2.0-1.0)*0.84;
    float z = 0.16+0.025*(hash(float(id)+3617.0)-0.5);
    float age = liveWaveformAge(id,u);
    float amplitude = min(1.0,speechAt(age,samples,u).x*u.response.z);
    float prior = min(1.0,speechAt(age+0.025,samples,u).x*u.response.z);
    float room = sqrt(max(0.001,0.855*0.855-x*x-z*z));
    uint band = id%3;
    float y = band == 0 ? (0.02+0.86*amplitude)*room
            : band == 1 ? -(0.02+0.86*amplitude)*room
            : (amplitude-prior)*0.35*room;
    if (u.speechMode.z > 0.5) {
        float station = (1.0-hash(float(id)+3571.0))*(u.speechMode.w-1.0);
        uint index = uint(station);
        float2 peaks = mix(waveform[index],waveform[min(index+1,uint(u.speechMode.w)-1)],fract(station));
        peaks = clamp(peaks*u.response.z,-0.95,0.95);
        // Most particles trace the signed outlines; some fill between them.
        // This is one detailed waveform around zero, not three broad ribbons.
        float lane = smoothstep(0.38,0.62,hash(float(id)+3727.0));
        y = mix(peaks.x,peaks.y,lane)*room;
    }
    y += 0.004*(hash(float(id)+3671.0)-0.5)
       + 0.002*speechJitterNoise(u.speech.z,id);
    return float3(x,y,z);
}

float3 speechRibbon(uint id, float phase, constant float2 *samples, constant Uniforms &u) {
    uint band = id%3;
    float seed = hash(float(id)+2219.0);
    float x = 0.92*cos(phase);
    float age = speechAge(phase,u);
    float facing = speechFacing(phase);
    float amplitude = speechAt(age,samples,u).x*u.response.z*facing;
    float prior = speechAt(age+0.12,samples,u).x*u.response.z*facing;
    float edge = sqrt(max(0.025,1.0-x*x/(0.95*0.95)));
    float y = band == 0 ? 0.105+0.47*amplitude
            : band == 1 ? -0.105-0.47*amplitude
            : (amplitude-prior)*0.45;
    // A deeper loop brings the voiced arc toward the viewer and carries the
    // return around the rear. Broad central room lets peaks develop fully.
    float z = sin(phase)*0.48-0.06+(float(band)-1.0)*0.08;
    z += amplitude*(seed-0.5)*0.08;
    float softness = 0.028+0.020*hash(float(id)+2381.0);
    y = y*edge + softness*clockDrift(u.speech.z,0.65,seed*137.0);
    z += softness*clockDrift(u.speech.z,0.48,seed*191.0+53.0);
    return float3(x,y,z);
}

// Separate admission seeds preserve the energy palette when density changes.
// The first bank is the original population; the second supplies 100–200%.
float densityAdmission(uint id, float density) {
    // A coprime integer permutation assigns a unique rank to every particle.
    // This keeps tiny count limits exact, with one softly entering particle
    // between integer budgets. Separate banks preserve the original 16,800.
    uint rank = (id%BANK_PARTICLES*7919+104729)%BANK_PARTICLES+(id/BANK_PARTICLES)*BANK_PARTICLES;
    float budget = clamp(density*float(BANK_PARTICLES),10.0,float(TOTAL_PARTICLES));
    return smoothstep(float(rank),float(rank+1),budget);
}

// Seeds every particle and fills all HISTORY_SAMPLES of its trail with its
// starting position, so the first trails are valid: each thread writes 256
// samples, about 137 MB in all, once when the renderer is created.
kernel void initializeParticles(device Particle *particles [[buffer(0)]],
                               constant Uniforms &u [[buffer(1)]],
                               device float4 *history [[buffer(2)]],
                               uint id [[thread_position_in_grid]]) {
    if (id >= u.counts.x) return;
    Particle p;
    uint laneID = id % BANK_PARTICLES;
    uint ring = laneID < MAIN_STREAM_PARTICLES ? 0 : 1 + (laneID-MAIN_STREAM_PARTICLES)/RING_PARTICLES;
    p.orbit = float4(hash(float(id)+1)*TAU, hash(float(id)+11), hash(float(id)+23), float(ring));
    p.appearance = float4(hash(float(id)+47), 0, hash(float(id)+89), 0);
    p.position = float4(currentPoint(p, p.orbit.x, u), ring == 0 ? smoothstep(p.appearance.x-0.035,p.appearance.x+0.035,0.33) : 0.0);
    p.position.w *= densityAdmission(id,u.controls.x);
    p.velocity = float4(0);
    particles[id] = p;
    for (uint sample=0; sample<HISTORY_SAMPLES; ++sample) {
        history[sample*u.counts.x+id] = p.position;
    }
}

float settledHeight(float2 horizontal, float layer) {
    float bottom = -sqrt(max(0.0,0.94*0.94-dot(horizontal,horizontal)));
    return bottom+layer*max(0.0,-0.74-bottom);
}

float3 settledPosition(uint id) {
    float radius = 0.50*sqrt(hash(float(id)+4001.0));
    float angle = TAU*hash(float(id)+4013.0);
    float2 horizontal = radius*float2(cos(angle),sin(angle));
    return float3(horizontal.x,settledHeight(horizontal,hash(float(id)+4027.0)),horizontal.y);
}

// One fixed step for one particle: settling and the snow bed when
// disconnected, otherwise following its current, eddies, pressure, return
// plumes and speech. The many coefficients here were tuned by eye; amplitudes
// are in radii and rates per flow-second unless a comment says real time.
Particle advanceParticle(Particle p, uint id, constant Uniforms &u,
                         constant float2 *speechSamples, constant float2 *waveform) {
    // Fullness and kinetic energy are independent. Idle uses a cloud shaped
    // like the former 40% state, advancing on a much slower flow clock.
    float realDT = u.timing.y;
    if (u.connection.y < 0.5 && u.gravity.w > 0.5) {
        float3 up = -u.gravity.xyz;
        float layer = hash(float(id)+4027.0)*(1.0-smoothstep(0.10,0.70,u.connection.x));
        float height = dot(p.position.xyz,up);
        float3 horizontal = p.position.xyz-up*height;
        float bed = settledHeight(float2(length(horizontal),0),layer);
        // Sleep is exact until force or a changed gravity direction disturbs the bed.
        bool disturbed = length(u.inertia.xyz) > 0.08 || abs(height-bed) > 0.012;
        if (p.appearance.w < -50.0 && !disturbed) {
            p.velocity = float4(0);
            p.appearance.y *= exp(-realDT*3.0);
            return p;
        }
        p.appearance.w = 0;
        float rate = max(0.05,u.motion.y);
        float3 velocity = p.velocity.xyz*rate;
        bool grounded = height <= bed+0.006;
        float agitation = u.inertia.w;
        // Retain the seeded pile, but loosen its attraction and friction during
        // a shake. Contact against the curved bed converts sideways momentum
        // into an upward tumble instead of pinning grains to a horizontal plane.
        float3 right = normalize(cross(up,abs(up.z) < 0.9 ? float3(0,0,1) : float3(1,0,0)));
        float3 depth = cross(right,up);
        float3 rest = settledPosition(id);
        float3 targetHorizontal = right*rest.x+depth*rest.z;
        float pull = mix(grounded ? 12.0 : 2.0,grounded ? 0.6 : 0.1,agitation);
        velocity += ((targetHorizontal-horizontal)*pull + u.gravity.xyz*2.4 + u.inertia.xyz)*realDT;
        float drag = mix(grounded ? 7.0 : 1.5,grounded ? 0.8 : 0.35,agitation);
        velocity *= exp(-drag*realDT);
        velocity *= min(1.0,4.0/max(0.001,length(velocity)));
        p.position.xyz += velocity*realDT;
        float radius = length(p.position.xyz);
        if (radius > 0.94) {
            float3 normal = p.position.xyz/radius;
            p.position.xyz = normal*0.94;
            float impact = max(0.0,dot(velocity,normal));
            // A firm hit rebounds even after the shake ends. Fade out rebound
            // for gentle contact so settled snow does not chatter against glass.
            float bounce = (0.24+0.18*agitation)*smoothstep(0.08,0.5,impact);
            velocity -= normal*impact*(1.0+bounce);
        }
        height = dot(p.position.xyz,up);
        horizontal = p.position.xyz-up*height;
        float bottom = sqrt(max(0.0001,0.94*0.94-dot(horizontal,horizontal)));
        bed = -bottom+layer*max(0.0,bottom-0.74);
        if (height < bed) {
            p.position.xyz += up*(bed-height);
            float slope = bottom > 0.74 ? 1.0-layer : 1.0;
            float3 normal = normalize(up-horizontal*(slope/bottom));
            float impact = max(0.0,-dot(velocity,normal));
            float bounce = (0.20+0.18*agitation)*smoothstep(0.08,0.5,impact);
            velocity += normal*impact*(1.0+bounce);
        }
        radius = length(p.position.xyz);
        if (radius > 0.94) { p.position.xyz *= 0.94/radius; }
        if (u.connection.x < 0.02 && agitation < 0.015 && !disturbed
            && length(velocity) < 0.035) {
            p.appearance.w = -100.0;
            velocity = float3(0);
        }
        p.velocity = float4(velocity/rate,p.velocity.w*exp(-realDT*8.0));
        p.appearance.y *= exp(-realDT*3.0);
        return p;
    }
    if (u.connection.y < 0.5) {
        // Gravity replaces the currents. Preserve admission so every particle
        // that was visible at disconnect reaches the bed instead of fading out.
        // A sleeping grain stays exactly where it settled. This avoids tiny
        // perpetual slides caused by gravity against the curved glass.
        if (p.appearance.w < -50.0) {
            p.velocity = float4(0);
            p.appearance.y *= exp(-realDT*3.0);
            return p;
        }
        float rate = max(0.05,u.motion.y);
        float3 velocity = p.velocity.xyz*rate;
        float3 rest = settledPosition(id);
        // Build the soft bed as snow arrives; do not push particles already
        // near the glass instantly upward into an invisible preformed pile.
        float layer = hash(float(id)+4027.0)*(1.0-smoothstep(0.10,0.70,u.connection.x));
        float bed = settledHeight(p.position.xz,layer);
        bool grounded = p.position.y <= bed+0.006;
        float pull = grounded ? 12.0 : 2.0;
        float drag = grounded ? 7.0 : 1.5;
        velocity.xz += (rest.xz-p.position.xz)*pull*realDT;
        velocity.xz *= exp(-drag*realDT);
        velocity.y = (velocity.y-2.4*realDT)*exp(-0.6*realDT);
        p.position.xyz += velocity*realDT;
        float radius = length(p.position.xyz);
        if (radius > 0.94) {
            float3 normal = p.position.xyz/radius;
            p.position.xyz = normal*0.94;
            velocity -= normal*max(0.0,dot(velocity,normal));
        }
        bed = settledHeight(p.position.xz,layer);
        if (p.position.y < bed) { p.position.y = bed; velocity.y = max(0.0,velocity.y)*0.08; }
        radius = length(p.position.xyz);
        if (radius > 0.94) { p.position.xyz *= 0.94/radius; }
        if (u.connection.x < 0.02 && p.position.y < -0.73
            && abs(p.position.y-bed) < 0.01 && length(velocity) < 0.02) {
            p.appearance.w = -100.0;
            velocity = float3(0);
        }
        p.velocity = float4(velocity/rate,p.velocity.w*exp(-realDT*8.0));
        p.appearance.y *= exp(-realDT*3.0);
        return p;
    }
    if (p.appearance.w < -50.0) {
        p.appearance.w = atan2((p.position.z+0.06)/0.48,p.position.x/0.92);
    }
    float dt = realDT*u.motion.y, a = u.motion.z, t = u.motion.x;
    float activity = u.timing.z;
    uint ring = uint(p.orbit.w);
    float seed = p.appearance.x;
    float direction = (ring == 1 || ring == 4) ? -1.0 : 1.0;
    // ContextParticles.advance copies this stream-speed formula; keep them in step.
    float speed = (0.13 + 1.48*pow(a, 1.6)) * direction;
    speed *= (0.82+0.31*seed)*(1.0+float(ring)*0.07);
    // Shared local surges bunch and release the flow; independent drift lets
    // particles overtake each other instead of keeping a fixed formation.
    speed *= 1.0+0.22*clockDrift(t,0.21,float(ring)*31+53)
                +0.17*sin(p.orbit.x*2.0+clockDrift(t,0.17,41.0)*2.0)
                +0.14*clockDrift(t,0.28,seed*113+97);
    float phase = p.orbit.x;
    p.orbit.x = fmod(phase + speed*dt + TAU, TAU);
    float3 target = currentPoint(p, p.orbit.x, u);
    // Central differences with phase step h = 0.025 rad: 20 = 1/(2h) for the
    // tangent and 1600 = 1/h^2 for the curvature. Change h and these together.
    float3 ahead = currentPoint(p,p.orbit.x+0.025,u);
    float3 behind = currentPoint(p,p.orbit.x-0.025,u);
    float3 tangent = (ahead-behind)*20.0*speed;
    float3 curvature = (ahead-2.0*target+behind)*1600.0*speed*speed;
    float3 along = normalize(ahead-behind);
    float3 error = target-p.position.xyz;
    float3 crossCurrent = error-along*dot(error,along)*0.78;
    float entrainment = 0.82+0.32*clockDrift(t,0.15,seed*71+113);
    float3 orbitalAcceleration = crossCurrent*mix(11.0,17.0,a)*entrainment
                               + (tangent-p.velocity.xyz)*mix(3.6,4.8,a)
                               + curvature*0.82
                               + eddies(p.position.xyz,t)*(0.045+0.36*a*a);

    // As energy arrives, particles leave their low orbital guide and are
    // carried by broad inertial flow. This field supplies forward motion, not
    // a prescribed circle: the glass supplies the force that turns the stream.
    float2 tilt = currentTilt(float(ring),a,t);
    float3 axis = orientCurrent(rotateZ(rotateX(float3(0,1,0),tilt.x),tilt.y),u);
    float3 center = currentCenter(float(ring),a,t);
    float3 fromCenter = p.position.xyz-center;
    float3 circulation = cross(fromCenter,axis)*direction;
    float3 flowVelocity = circulation/max(0.03,length(circulation))*abs(speed)*(0.55+0.25*a);
    // A minority of the main stream gets lifted into slow, suspended wisps
    // early, so the upper volume wakes up before the additional currents do.
    float suspension = smoothstep(0.02,0.30,a)
                     * (1.0-smoothstep(0.20,0.40,hash(seed*211.0+51.0)));
    float loft = ring == 0 ? suspension*(0.45+0.35*clockDrift(t,0.12,seed*41+75)) : 0.0;
    float layerOffset = dot(p.position.xyz-target,axis)-loft;
    float3 pressureDirection = fromCenter/max(0.05,length(fromCenter));
    float pressure = 0.06+(0.18+0.25*a)*pressureNoise(t,p.position.xyz,float(ring));
    float3 fluidAcceleration = (flowVelocity-p.velocity.xyz)*1.65
                             - axis*layerOffset*(0.65+seed*0.45)
                             + eddies(p.position.xyz,t)*(0.20+0.44*a)
                             + pressureDirection*pressure;
    // Traveling return plumes peel portions of the wall flow back into the
    // volume. Without this turnover, sustained activity settles into a shell.
    float returnPlume = smoothstep(0.05,0.65,
        returnPlumeNoise(t,p.position.xyz,float(ring)));
    // Keep a small population in the return flow between traveling plumes,
    // so changing the motion clock cannot leave the entire cloud on the wall.
    float returning = 1.0-smoothstep(0.14,0.24,hash(seed*331.0+173.0));
    returnPlume = max(returnPlume,0.85*returning);
    fluidAcceleration -= pressureDirection*returnPlume*(1.4+2.2*a)
                       * (0.4+0.6*hash(seed*177+83))
                       * smoothstep(0.30,0.72,length(fromCenter));
    float releaseSeed = hash(seed*151.0+19.0);
    float release = smoothstep(releaseSeed*0.38,releaseSeed*0.38+0.24,a)
                  * smoothstep(0.015,0.10,a);
    release = max(release,suspension);
    float3 acceleration = mix(orbitalAcceleration,fluidAcceleration,release);
    if (u.motion.w > 0) {
        float3 radial = fromCenter-axis*dot(fromCenter,axis);
        float radialDistance = length(radial);
        float3 radialDirection = radial/max(0.025,radialDistance);
        // Intersect this particle's actual layer with the sphere. Lofted
        // wisps and tilted layers therefore reach the same curved boundary.
        float3 layerCenter = center+axis*dot(fromCenter,axis);
        float projectedCenter = dot(layerCenter,radialDirection);
        float wallRadius = max(0.08,-projectedCenter+sqrt(max(0.0,
            projectedCenter*projectedCenter+0.94*0.94-dot(layerCenter,layerCenter))));
        float areaSeed = hash(seed*403.0+101.0);
        float breathing = 1.13+0.045*clockDrift(t,0.19,seed*37.0+81);
        float targetRadius = wallRadius*breathing*sqrt(max(0.002,areaSeed));
        // Inner lanes turn at the same gentle angular cadence. A loose radial
        // guide supplies their centripetal force, so the center stays populated
        // instead of being emptied by the wall-following flow.
        float3 discVelocity = flowVelocity*min(1.0,radialDistance/0.82);
        float centripetal = dot(discVelocity,discVelocity)/max(0.08,radialDistance);
        float3 discAcceleration = (discVelocity-p.velocity.xyz)*3.5
                                + radialDirection*((targetRadius-radialDistance)*7.0-centripetal)
                                - axis*layerOffset*0.95
                                + eddies(p.position.xyz,t)*(0.11+0.30*a);
        acceleration = mix(acceleration,discAcceleration,u.motion.w);
    }
    // Loosely entrain the existing particles in three audio-history ribbons.
    // Only forces change: heads and their true path histories never teleport.
    if (u.speech.w < 0.005) {
        p.appearance.w = atan2((p.position.z+0.06)/0.48,p.position.x/0.92);
    }
    if (u.speech.w > 0.001) {
        float phase = p.appearance.w;
        // Approximately even path speed keeps the thin loop's ends from
        // accumulating bright knots as the particles turn behind the globe.
        float arcLength = length(float2(0.92*sin(phase),0.48*cos(phase)));
        float cadence = min(2.0,(0.60+0.08*hash(float(id)+2551.0))/max(0.48,arcLength));
        phase -= realDT*cadence*(1.0-u.speechMode.x);
        p.appearance.w = fmod(phase+TAU,TAU);
        float3 ribbon = speechRibbon(id,phase,speechSamples,u);
        float3 travel = float3(0.92*sin(phase)*cadence,0,-0.48*cos(phase)*cadence);
        float rate = max(0.05,u.motion.y);
        float3 ribbonAcceleration = ((ribbon-p.position.xyz)*52.0
                                  + (travel-p.velocity.xyz*rate)*11.0)/(rate*rate);
        ribbonAcceleration += eddies(p.position.xyz,t)*0.14;
        float participation = mix(0.84,0.96,hash(float(id)+2671.0));
        acceleration = mix(acceleration,ribbonAcceleration,u.speech.w*participation);
    }
    float liveWeight = liveWaveformWeight(u);
    if (liveWeight > 0.00001) {
        float3 target = liveWaveformPosition(id,speechSamples,waveform,u);
        float rate = max(0.05,u.motion.y);
        // Soft layout acquisition in x/z; fast, critically damped response in
        // y. Real-time coefficients keep speech independent of the effort clock.
        float3 liveAcceleration = ((target-p.position.xyz)*float3(64,6400,64)
                                - p.velocity.xyz*rate*float3(16,160,16))/(rate*rate);
        acceleration = mix(acceleration,liveAcceleration,liveWeight);
    }
    float distanceBefore = length(p.position.xyz);
    // Reconnecting provides a brief upward lift, then the existing idle
    // currents take over. Keep the current positions and trail history intact.
    float rate = max(0.05,u.motion.y);
    acceleration.y += 3.5*(1.0-u.connection.x)/(rate*rate);
    // AI currents remain dominant. Physical force is in real time, independent
    // of the animation clock, and is applied after speech/current blending.
    acceleration += u.inertia.xyz*mix(0.30,0.18,u.timing.z)/(rate*rate);
    float3 wallNormal = p.position.xyz/max(0.001,distanceBefore);
    float wallPressure = smoothstep(0.87,0.94,distanceBefore);
    acceleration -= wallNormal*wallPressure
                  *(8.0*wallPressure+max(0.0,dot(p.velocity.xyz,wallNormal))*5.0);
    p.velocity.xyz += acceleration*dt;
    p.position.xyz += p.velocity.xyz*dt;
    // Keep tangential momentum at contact: particles slide along the glass
    // and peel away with the eddies, with only a very small normal rebound.
    float distance = length(p.position.xyz);
    if (distance > 0.94) {
        float3 normal = p.position.xyz / distance;
        p.position.xyz = normal*0.94;
        p.velocity.xyz -= normal*max(0.0, dot(p.velocity.xyz, normal))*1.08;
    }
    float presence = ringPresence(ring, activity);
    // A stable seed orders admission into each stream, avoiding global recoloring.
    float energy = smoothstep(seed*0.86, seed*0.86+0.14, activity);
    energy *= smoothstep(0.015, 0.12, activity);
    // Keep colors and current admission responsive to the same effort swing,
    // rather than adding a second long visual delay after the flow accelerates.
    p.appearance.y += (energy-p.appearance.y)*(1.0-exp(-realDT*(2.6+6.0*u.response.x)));
    float density = ring == 0 ? mix(0.33, 1.0, smoothstep(0.02, 0.70, activity)) : 1.0;
    float visibility = smoothstep(seed-0.035, seed+0.035, density)*presence
                     *densityAdmission(id,u.controls.x);
    p.position.w += (visibility-p.position.w)*(1.0-exp(-realDT*(3.0+6.0*u.response.x)));
    p.velocity.w *= exp(-realDT*(3.8+seed*2.2));
    return p;
}

kernel void advanceContextItems(device ContextBody *bodies [[buffer(0)]],
                                constant Uniforms &u [[buffer(1)]],
                                constant ContextSlot *slots [[buffer(2)]],
                                device float4 *history [[buffer(3)]],
                                uint id [[thread_position_in_grid]]) {
    if (id >= CONTEXT_SLOTS) return;
    ContextSlot s = slots[id];
    ContextBody b = bodies[id];
    float dt = u.timing.y;
    float3 target = contextPoint(s,id,u);
    if (s.look.y > 0.5) {
        b.position = float4(target,0); b.velocity = float4(0);
        // A new particle starts with no trail behind it.
        for (uint sample=0; sample<HISTORY_SAMPLES; ++sample) {
            history[sample*CONTEXT_SLOTS+id] = float4(target,1);
        }
    }
    float3 x = b.position.xyz, v = b.velocity.xyz;
    if (u.connection.y > 0.5) {
        // Critically damped follow. Reconnecting rises gently from the bed.
        float stiffness = mix(5.0,90.0,u.connection.x);
        v += ((target-x)*stiffness-v*2.0*sqrt(stiffness)+u.inertia.xyz*0.25)*dt;
        x += v*dt;
    } else {
        // Fall with the snow and rest on top of the bed, spread around its center.
        float3 down = u.gravity.xyz, up = -down;
        float3 right = normalize(cross(up,abs(up.z) < 0.9 ? float3(0,0,1) : float3(1,0,0)));
        float3 depth = cross(right,up);
        float angle = TAU*(float(id)+0.5)/float(CONTEXT_SLOTS);
        float restHeight = -0.70;
        float3 toRest = (right*cos(angle)+depth*sin(angle))*0.28-x;
        toRest -= up*dot(toRest,up);
        bool grounded = dot(x,up) <= restHeight+0.004;
        v += (toRest*(grounded ? 6.0 : 1.2)+down*2.4+u.inertia.xyz)*dt;
        v *= exp(-(grounded ? 5.0 : 0.6)*dt);
        x += v*dt;
        float height = dot(x,up);
        if (height < restHeight) {
            x += up*(restHeight-height);
            float impact = max(0.0,-dot(v,up));
            v += up*impact*(1.0+0.25*smoothstep(0.08,0.5,impact));
        }
    }
    float r = length(x);
    if (r > 0.90) {
        float3 normal = x/r;
        x = normal*0.90;
        v -= normal*max(0.0,dot(v,normal))*1.2;
    }
    bodies[id] = {float4(x,0),float4(v,0)};
    history[u.counts.w*CONTEXT_SLOTS+id] = float4(x,1);
}

// The nearest phase on this particle's own guide, so a released fragment joins
// the stream where it is instead of racing back to its old place.
float nearestPhase(Particle p, float3 position, constant Uniforms &u) {
    float best = p.orbit.x, bestDistance = 1e9;
    for (uint n=0; n<32; ++n) {
        float phase = float(n)*TAU/32.0;
        float3 d = currentPoint(p,phase,u)-position;
        if (dot(d,d) < bestDistance) { bestDistance = dot(d,d); best = phase; }
    }
    for (float step = TAU/64.0; step > TAU/1024.0; step *= 0.5) {
        float3 a = currentPoint(p,best-step,u)-position;
        float3 b = currentPoint(p,best+step,u)-position;
        if (dot(a,a) < bestDistance) { bestDistance = dot(a,a); best -= step; }
        if (dot(b,b) < bestDistance) { bestDistance = dot(b,b); best += step; }
    }
    return fmod(best+TAU,TAU);
}

// Fragment state per particle: hue, release time, state (0 none, 1 waiting,
// 2 released), slot. Fragments are existing stream particles, so the visible
// total never changes: each fades out where it is, then reappears at the
// breaking particle with the file's hue and a sparkle.
kernel void integrateParticles(device const Particle *source [[buffer(0)]],
                               device Particle *destination [[buffer(1)]],
                               constant Uniforms &u [[buffer(2)]],
                               device float4 *history [[buffer(3)]],
                               constant float2 *speechSamples [[buffer(4)]],
                               constant float2 *waveform [[buffer(5)]],
                               device float4 *fragments [[buffer(6)]],
                               device const ContextBody *bodies [[buffer(7)]],
                               constant ContextSlot *slots [[buffer(8)]],
                               device atomic_uint *recruitCounts [[buffer(9)]],
                               uint id [[thread_position_in_grid]]) {
    if (id >= u.counts.x) return;
    Particle p = source[id];
    float4 shard = fragments[id];
    float now = u.timing.x;
    if (shard.z < 0.5 && p.orbit.w < 0.5 && p.position.w > 0.85) {
        for (uint slot=0; slot<CONTEXT_SLOTS; ++slot) {
            ContextSlot s = slots[slot];
            // Fold the start time into a small offset: sin-based hashes lose
            // precision with large arguments.
            float event = fract(s.merge.x*0.1373)*211.0+float(slot)*13.0;
            if (s.merge.w <= 0.0 || hash(float(id)*0.618+event) >= s.merge.w) continue;
            if (atomic_fetch_add_explicit(&recruitCounts[slot],1,memory_order_relaxed) >= uint(s.merge.z)) continue;
            float release = s.merge.x+s.merge.y*pow(hash(float(id)+5813.0+event),RELEASE_EXPONENT);
            shard = float4(s.orbit.w,release,1,float(slot));
            break;
        }
    }
    if (shard.z > 0.5 && shard.z < 1.5 && clockDelta(now-shard.y) >= 0.0) {
        ContextBody b = bodies[uint(shard.w)];
        float3 direction = normalize(float3(hash(float(id)+6007.0),hash(float(id)+6011.0),hash(float(id)+6029.0))*2.0-1.0+0.0001);
        float3 position = b.position.xyz+direction*0.028*pow(hash(float(id)+6047.0),0.33);
        float reach = length(position);
        if (reach > 0.93) position *= 0.93/reach;
        float rate = max(0.05,u.motion.y);
        // Shed from the surface with its parent's motion plus a gentle burst.
        float burst = 0.16+0.42*hash(float(id)+6067.0);
        p.position = float4(position,1);
        p.velocity = float4((b.velocity.xyz+direction*burst)/rate,1);
        p.appearance.w = 0;
        if (u.connection.y > 0.5) p.orbit.x = nearestPhase(p,position,u);
        // Start the path history here so the trail grows from the break point.
        for (uint sample=0; sample<HISTORY_SAMPLES; ++sample) {
            history[sample*u.counts.x+id] = p.position;
        }
        shard.z = 2;
    }
    p = advanceParticle(p,id,u,speechSamples,waveform);
    if (shard.z > 0.5 && shard.z < 1.5) {
        // Fade out where it is just before reappearing as a fragment.
        p.position.w = min(p.position.w,saturate(clockDelta(shard.y-now)/0.25));
    } else if (shard.z > 1.5 && clockDelta(now-shard.y) > FRAGMENT_AFTERGLOW) {
        shard = float4(0);
    }
    fragments[id] = shard;
    destination[id] = p;
    history[u.counts.w*u.counts.x+id] = p.position;
}

uint gridIndex(int3 c) { return uint(c.x + c.y*int(GRID) + c.z*int(GRID*GRID)); }
int3 cellFor(float3 p) { return clamp(int3((p+1.0)*0.5*float(GRID)), int3(0), int3(GRID-1)); }

kernel void buildGrid(device const Particle *particles [[buffer(0)]],
                      device atomic_uint *counts [[buffer(1)]],
                      device uint *indices [[buffer(2)]],
                      constant Uniforms &u [[buffer(3)]],
                      uint id [[thread_position_in_grid]]) {
    if (id >= u.counts.x || particles[id].position.w < 0.2) return;
    uint cell = gridIndex(cellFor(particles[id].position.xyz));
    uint slot = atomic_fetch_add_explicit(&counts[cell], 1, memory_order_relaxed);
    if (slot < CELL_CAPACITY) indices[cell*CELL_CAPACITY+slot] = id;
}

kernel void collideParticles(device const Particle *source [[buffer(0)]],
                             device Particle *destination [[buffer(1)]],
                             device const uint *counts [[buffer(2)]],
                             device const uint *indices [[buffer(3)]],
                             constant Uniforms &u [[buffer(4)]],
                             uint id [[thread_position_in_grid]]) {
    if (id >= u.counts.x) return;
    Particle p = source[id];
    float strength = smoothstep(COLLISION_ACTIVITY, 0.99, u.timing.z)*(1.0-liveWaveformWeight(u));
    float3 impulse = 0;
    float flash = 0;
    if (p.position.w > 0.2 && strength > 0) {
        int3 cell = cellFor(p.position.xyz);
        for (int z=-1; z<=1; ++z) for (int y=-1; y<=1; ++y) for (int x=-1; x<=1; ++x) {
            int3 c = cell+int3(x,y,z);
            if (any(c < 0) || any(c >= int(GRID))) continue;
            uint index = gridIndex(c);
            uint count = min(counts[index], CELL_CAPACITY);
            for (uint n=0; n<count; ++n) {
                uint other = indices[index*CELL_CAPACITY+n];
                if (other == id) continue;
                Particle q = source[other];
                if (q.orbit.w == p.orbit.w) continue;
                float3 delta = p.position.xyz-q.position.xyz;
                float d2 = dot(delta,delta);
                // Collision radius 0.010 globe radii (d^2 < 0.0001); closer than
                // 0.001 counts as the same point and is skipped.
                if (d2 > 0.000001 && d2 < 0.000100) {
                    float d = sqrt(d2);
                    float3 normal = delta/d;
                    float closingSpeed = max(0.0, -dot(p.velocity.xyz-q.velocity.xyz,normal));
                    float impact = (1.0-d/0.010)*max(0.0,closingSpeed-0.18)*strength;
                    impulse += normal*impact*0.32;
                    flash = max(flash, impact*1.4);
                }
            }
        }
        float magnitude = length(impulse);
        if (magnitude > 0.45) impulse *= 0.45/magnitude;
        p.velocity.xyz += impulse;
        p.velocity.w = max(p.velocity.w, min(flash, 1.0));
    }
    destination[id] = p;
}

struct ScreenVertex { float4 position [[position]]; float2 uv; };
vertex ScreenVertex fullscreenVertex(uint id [[vertex_id]]) {
    float2 p = float2(id == 2 ? 3.0 : -1.0, id == 1 ? 3.0 : -1.0);
    return { float4(p,0,1), p };
}

// The globe's on-screen radius in pixels: GLOBE_RADIUS_FRACTION of the view's
// shorter side, times the host's drawing scale (presentation.y; always 1 for
// the glass globe, which must fit its view; the cloud may be drawn larger
// than its view, so that it runs off the edges).
float globePixelRadius(constant Uniforms &u) {
    return min(u.viewport.x,u.viewport.y)*GLOBE_RADIUS_FRACTION*u.presentation.y;
}

// THE CLOUD (presentation.x = 1): the snow alone on black. No glass is drawn
// and nothing is cut off at the sphere, so the particles' own brightness has
// to end the picture. Each stream particle and each point of its trail is
// dimmed by where it appears on screen: untouched within presentation.z globe
// radii of the center, gone at presentation.w and beyond, a smooth step
// between. Measured on screen (after projection) and not in depth, so snow
// passing in front of or behind the center keeps its full brightness and only
// the outline dissolves. The sphere's silhouette is at about 0.97 radii, so
// an end at or below that leaves no visible rim where the snow slides along
// the unseen wall. The large context particles are not dimmed: they stand
// for something the user should see. Returns 1 for the glass globe.
float edgeFade(float3 position, constant Uniforms &u) {
    if (u.presentation.x < 0.5) return 1.0;
    float perspective = 3.8/(3.8-position.z);
    float reach = length(position.xy)*perspective;
    float left = 1.0-smoothstep(u.presentation.z,max(u.presentation.z+0.001,u.presentation.w),reach);
    // Squared: brightness is linear light, and the eye sees a tenth of the
    // light as about a third as bright. Without this the outer part of the
    // step still shows clearly, and where the snow piles up along the wall it
    // draws the sphere's outline after all.
    return left*left;
}

float2 globeCoordinates(float2 ndc, constant Uniforms &u) {
    return ndc*u.viewport.xy/(2.0*globePixelRadius(u));
}
float3 backgroundColor(float dark) {
    // Linear Display P3 values, matching the SwiftUI surround after conversion.
    return mix(float3(0.869,0.880,0.901), float3(0.00163,0.00224,0.00385), dark);
}

float globeCoverage(float2 pixelPosition, constant Uniforms &u) {
    if (u.connection.z < 0.5) return 1.0;
    float2 ndc = pixelPosition/u.viewport.xy*2.0-1.0;
    float radius = length(globeCoordinates(ndc,u));
    return 1.0-smoothstep(0.995,1.005,radius);
}

float4 globeSurface(float2 ndc, float2 pixelPosition, constant Uniforms &u) {
    float2 p = globeCoordinates(ndc,u);
    float r = length(p);
    float dark = u.timing.w;
    float a = u.timing.z;
    float3 background = backgroundColor(dark);
    float inside = 1.0-smoothstep(0.995,1.005,r);
    float depth = sqrt(max(0.0,1.0-r*r));
    float3 tint = mix(float3(-0.045,-0.033,-0.010),float3(0.004,0.009,0.016),dark);
    float3 color = background + tint*inside*(0.25+0.75*depth);
    if (dark < 0.9999) {
        // A steady tint leaves the motion to the snow. Smooth optical thickness
        // and a narrow edge gradient suggest curved glass without moving smoke.
        // A faint neutral tint gives the globe presence without a heavy gray
        // fill. Keep the interior steady so the particles supply all motion.
        float3 glassTint = float3(0.72,0.72,0.72);
        float opticalDepth = 0.58+0.10*depth;
        float3 glass = mix(background,glassTint,opticalDepth);
        float edgeBend = pow(1.0-depth,4.0);
        glass -= float3(0.022)*edgeBend;
        float3 lightBody = mix(background,glass,inside);
        color = mix(lightBody,color,dark);
    }
    float angle = atan2(p.y,p.x);
    float edgeWidth = 2.0/max(300.0,min(u.viewport.x,u.viewport.y));
    float rim = exp(-pow((r-0.999)/edgeWidth,2.0));
    float arc = 0.1 + 0.75*pow(max(0.0,cos(angle-2.0)),14.0)
                    + 0.25*pow(max(0.0,cos(angle+0.8)),18.0);
    color += mix(float3(-0.23,-0.25,-0.26),float3(0.12,0.17,0.21),dark)*rim*arc;
    float innerRim = exp(-pow((r-0.983)/0.011,2.0));
    color += mix(float3(0.21,0.23,0.24),float3(0.016,0.024,0.030),dark)*innerRim*arc*0.6;
    float topReflection = exp(-pow((r-0.944)/0.016,2.0))*pow(max(0.0,cos(angle-1.9)),32.0);
    color += mix(float3(0.25,0.27,0.29),float3(0.05,0.07,0.08),dark)*topReflection;
    float bottomGlow = exp(-dot((p-float2(0,-0.68))*float2(2.8,9.0),
                               (p-float2(0,-0.68))*float2(2.8,9.0)));
    color += float3(0.009,0.019,0.025)*bottomGlow*dark*(0.5+a*0.5);
    float coverage = globeCoverage(pixelPosition,u);
    return float4(color*coverage,coverage);
}

fragment float4 globeFragment(ScreenVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    return globeSurface(in.uv,in.position.xy,u);
}

// An inverse lens map through a rounded glass wall. Its displacement is tiny
// at the center, peaks in the outer tenth, and rejoins the silhouette at the edge.
// Sampling the completed particle image bends the heads AND their curved trails.
float2 glassRay(float2 p, float strength) {
    float r = length(p);
    if (r <= 0.0001 || r >= 1.0) return p;
    float wall = pow(r,5.0)*sqrt(max(0.0,1.0-r*r));
    return p*(1.0-strength*0.45*wall/r);
}

fragment float4 glassLensFragment(ScreenVertex in [[stage_in]],
                                 constant Uniforms &u [[buffer(0)]],
                                 texture2d<float> particles [[texture(0)]],
                                 texture2d<float> desktop [[texture(1)]]) {
    float glassOpacity = u.optics.y;
    constexpr sampler linearSampler(coord::normalized,address::clamp_to_edge,filter::linear);
    float2 uv = in.position.xy/u.viewport.xy;
    float2 globeScale = globePixelRadius(u)/u.viewport.xy;
    float2 p = (uv-0.5)/globeScale;
    float radius = length(p);
    float2 ray = glassRay(p,u.optics.x);
    float2 particleUV = 0.5+ray*globeScale;
    float4 snow = particles.sample(linearSampler,particleUV);
    float4 body = globeSurface(in.uv,in.position.xy,u);
    float mask = globeCoverage(in.position.xy,u);
    // Grazing reflections strengthen with the wall's optical effect.
    float depth = sqrt(max(0.0,1.0-radius*radius));
    float fresnel = pow(1.0-depth,4.0)*(1.0-smoothstep(0.995,1.005,radius));
    float reflection = u.optics.x*fresnel*(0.018+0.045*pow(max(0.0,-p.x-p.y)*0.707,6.0));
    body.rgb += float3(0.82,0.93,1.0)*reflection;
    float4 glass = body*glassOpacity;
    if (u.optics.z > 0.5 && u.connection.z > 0.5 && radius < 1.005) {
        // Clear glass still lenses the desktop at the full optical strength.
        float2 desktopUV = u.backdropUV.xy+particleUV*u.backdropUV.zw;
        if (all(desktopUV >= 0.0) && all(desktopUV <= 1.0)) {
            float3 behind = desktop.sample(linearSampler,desktopUV).rgb;
            // Composite the captured refracted image once. Using window alpha
            // here would superimpose the undistorted desktop as a second image.
            float3 tinted = mix(behind,body.rgb/max(0.0001,body.a),glassOpacity);
            glass = float4(tinted*mask,mask);
        }
    }
    // The slider changes the glass behind the snow. Particle heads, trails,
    // and their emission keep their own alpha and brightness at every setting.
    snow *= mask;
    return snow+glass*(1.0-snow.a);
}

float3 hsv(float h, float s, float v) {
    float3 rgb = clamp(abs(fract(h+float3(0,2.0/3.0,1.0/3.0))*6.0-3.0)-1.0,0.0,1.0);
    return v*mix(float3(1),rgb,s);
}
float2 project(float3 p) {
    float perspective = 3.8/(3.8-p.z);
    return p.xy*perspective;
}
// The snow's body in the light appearance while idle: a saturated sky blue.
constant float3 SNOW_IDLE_PIGMENT = float3(0.045,0.29,0.66);
struct ParticleVertex {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float sparkle;
    float dark;
    float visible;
    float4 pigment; // blue idle body / saturated active pigment, energy
    float bloom;
};

float globePointDiameter(constant Uniforms &u) {
    return 2.0*globePixelRadius(u)/max(1.0,u.viewport.z);
}

float particleFootprint(constant Uniforms &u) {
    // Match the sprite/trail footprint to the available globe area instead of
    // packing full-size sprites into a shrinking circle. Use logical points
    // so moving between Retina displays does not change the appearance.
    return clamp(globePointDiameter(u)/360.0,0.10,1.0);
}

float bloomVisibility(constant Uniforms &u) {
    float room = smoothstep(90.0,360.0,globePointDiameter(u));
    return mix(1.0,mix(0.25,1.0,room),smoothstep(0.15,0.80,u.timing.z));
}

float speechReturnVisibility(float3 position, uint id, constant Uniforms &u) {
    float depth = position.z+0.06-(float(id%3)-1.0)*0.08;
    // Finish fading on the front shoulder, before the current turns away.
    // The entire return stays at 1%, until it enters the front waveform again.
    float front = smoothstep(0.04,0.14,depth);
    // Expression scales the waves, not rear visibility. Only the final 10%
    // near expression Off restores ordinary currents, with a smooth handoff.
    float speaking = u.speechLight.w*smoothstep(0.0,0.10,u.response.z);
    return mix(mix(1.0,mix(0.01,1.0,front),speaking),1.0,u.speechMode.x);
}

// A released fragment carries its file's hue and a fading sparkle back into
// the stream: x is tint, y is glitter, z is hue.
float3 fragmentGlow(float4 shard, uint id, constant Uniforms &u) {
    if (shard.z < 1.5) return float3(0);
    float age = max(0.0,clockDelta(u.timing.x-shard.y));
    float twinkle = 0.55+0.45*clockDrift(u.timing.x,6.0+3.0*hash(float(id)+6101.0),hash(float(id)+6113.0)*91.0);
    return float3(exp(-age/1.8),exp(-age/0.7)*twinkle,shard.x);
}

// How far one flurry (hue, start, number, in use) turns a grain toward its
// hue, 0 to 1. Its number picks which grains take part, so that each flurry
// colors a set of its own.
float flurryAmount(float4 flurry, float seed, constant Uniforms &u) {
    if (flurry.w < 0.5) return 0.0;
    float age = clockDelta(u.timing.x-flurry.y);
    if (age < 0.0) return 0.0;
    if (hash(seed*733.0+flurry.z*17.0+5.0) >= FLURRY_SHARE) return 0.0;
    return smoothstep(0.0,FLURRY_RISE,age)*(1.0-smoothstep(FLURRY_HOLD,FLURRY_DURATION,age));
}

// color mixed toward target by amount, and color itself, untouched, when
// the amount is 0: a grain no flurry reaches is drawn exactly as without one.
float3 towardFlurry(float3 color, float3 target, float amount) {
    return amount > 0.0 ? mix(color,target,amount) : color;
}

// How far a ring carries the accent's share of the activity, 0 to 1. The
// main ring and the crossing rings, each as present as the activity makes it
// (ringPresence), are the streams; the share of them all, at most what the
// crossing rings hold, fills the crossing rings from the last one down. The
// main ring never carries it.
float accentTint(uint ring, float share, float activity) {
    if (ring == 0 || share <= 0.0) return 0.0;
    float streams = 1.0;
    for (uint r = 1; r <= 4; r++) streams += ringPresence(r,activity);
    float remaining = min(share*streams,streams-1.0);
    for (uint r = 4; r > ring; r--) {
        float presence = ringPresence(r,activity);
        remaining -= presence*clamp(remaining/max(presence,0.001),0.0,1.0);
    }
    return clamp(remaining/max(ringPresence(ring,activity),0.001),0.0,1.0);
}

// A particle's on-screen quad and color: projection, size, energy color,
// shimmer, glints, speech light, the color of an accent and of a flurry, and
// fragment glow.
// Brightness factors were tuned by eye; values above 1 use the display's EDR
// headroom (viewport.w).
ParticleVertex makeParticleVertex(uint vertexID, uint id,
                                  device const Particle *particles, constant Uniforms &u, constant float2 *speechSamples,
                                  device const float4 *fragments, bool trailAppearance) {
    Particle p = particles[id];
    float3 glow = fragmentGlow(fragments[id],id,u);
    float2 corners[] = {float2(-1,-1),float2(1,-1),float2(-1,1),
                        float2(-1,1),float2(1,-1),float2(1,1)};
    float2 uv = corners[vertexID];
    float seed = p.appearance.x, energy = p.appearance.y;
    float flash = p.velocity.w;
    float front = smoothstep(-0.8,0.8,p.position.z);
    float shimmer = 0.5+0.5*shimmerNoise(u.timing.x,seed);
    shimmer = mix(0.5,shimmer,u.connection.x);
    float quietSparkle = smoothstep(0.64,0.94,shimmer)*smoothstep(0.68,1.0,p.appearance.z);
    // Independent drifting glints: effort widens the participating population
    // and raises peak brightness, without synchronizing particles into pulses.
    float glintSeed = hash(float(id)+947.0);
    float glintNoise = 0.5+0.5*clockDrift(u.timing.x,1.25+glintSeed*1.4,glintSeed*271.0+113.0);
    float threshold = mix(0.87,0.57,u.controls.w);
    float glint = smoothstep(threshold,min(0.99,threshold+0.19),glintNoise)
                *u.controls.w*(0.60+hash(float(id)+1291.0));
    float2 localSpeech = speechAt(speechAge(p.appearance.w,u),speechSamples,u)*u.response.z*speechFacing(p.appearance.w);
    localSpeech = mix(localSpeech,speechAt(liveWaveformAge(id,u),speechSamples,u)*u.response.z,u.speechMode.x);
    float accentSeed = smoothstep(0.35,0.95,hash(float(id)+1871.0));
    float voiceShape = u.speech.w*(localSpeech.x*0.85+localSpeech.y*accentSeed*0.7);
    // Retain the traveling syllable highlights, but the stronger flash follows
    // the sound playing now, independent of the longer waveform history.
    float liveLight = u.speechLight.y*0.50+u.speechLight.z*accentSeed*0.65;
    float historicalGlow = localSpeech.x*0.35+localSpeech.y*accentSeed*0.20;
    float voiceLight = u.speech.w*(min(1.0,u.speechLight.x)*historicalGlow
                                 + u.speechLight.x*liveLight);
    float sparkle = (quietSparkle+glint+voiceLight*0.7)*u.connection.x+glow.y*1.4;
    float radius = (0.66+pow(p.appearance.z,4.0)*0.85)*(0.72+front*0.45);
    radius *= 1.0+0.55*glow.y;
    radius *= (1.0+0.35*energy+flash*0.9)*(1.0+0.15*glint);
    radius *= mix(1.16,1.0,u.timing.w)*u.controls.y*(1.0+voiceShape*0.16);
    radius *= particleFootprint(u);
    // Quad includes a wide analytic halo; the core is about one logical pixel.
    float quadRadius = radius*5.5*u.viewport.z;
    float2 center = project(p.position.xyz);
    float2 screenVelocity = project(p.position.xyz+p.velocity.xyz*u.motion.y*0.008)-center;
    float velocityLength = length(screenVelocity);
    float2 along = velocityLength > 0.00001 ? screenVelocity/velocityLength : float2(1,0);
    float2 across = float2(-along.y,along.x);
    float stretch = 1.0+min(1.1,velocityLength*55.0)*energy + flash*0.5;
    float2 offset = (along*uv.x*stretch+across*uv.y)*quadRadius;
    float globeRadius = globePixelRadius(u);
    float2 ndc = (center*globeRadius+offset)*2.0/u.viewport.xy;
    // 76% cool colors, with a smaller gold/coral part of the spectrum.
    float colorSeed = hash(seed*713.0+29.0);
    float hue = colorSeed < 0.76 ? mix(0.46,0.83,colorSeed/0.76) : mix(0.0,0.15,(colorSeed-0.76)/0.24);
    float3 white = float3(0.88,0.94,1.0);
    // The grain's own color turned toward the snow's white by the saturation
    // (optics.w). A weighted sum, so that at 1 it is the color exactly and at
    // 0 it is white exactly, and every grain is white whatever its energy.
    float3 vivid = hsv(hue,0.72,1.0)*u.optics.w+white*(1.0-u.optics.w);
    // The stronger of the two flurries colors the grain, at its own
    // saturation; where both reach it equally, the newer.
    float olderFlurry = flurryAmount(u.olderFlurry,seed,u);
    float newerFlurry = flurryAmount(u.newerFlurry,seed,u);
    float flurry = max(olderFlurry,newerFlurry);
    float flurryHue = newerFlurry >= olderFlurry ? u.newerFlurry.x : u.olderFlurry.x;
    float flurrySaturation = newerFlurry >= olderFlurry ? u.tints.y : u.tints.x;
    // A grain of the accent's set in a ring that carries it; a flurry goes over it.
    float accent = hash(seed*419.0+11.0) < ACCENT_SHARE ? accentTint(uint(p.orbit.w),u.tints.w,u.timing.z) : 0.0;
    float3 base = mix(white,vivid,energy);
    if (accent > 0.0) base = mix(base,hsv(u.tints.z,ACCENT_SATURATION,1.0),accent);
    float3 snow = towardFlurry(base,hsv(flurryHue,flurrySaturation,1.0),flurry);
    float3 color = mix(snow,hsv(glow.z,0.82,1.0),glow.x);
    float brightness = (0.45+front*0.65)*(1.0+energy*0.5+sparkle*1.2);
    brightness *= (0.88+0.24*shimmer)*(1.0+voiceLight*0.75);
    brightness *= mix(0.45,1.0,u.connection.x);
    float hdrPeak = max(1.0,u.viewport.w);
    brightness += pow(flash,1.8)*(0.7+hdrPeak*0.9);
    brightness += energy*sparkle*max(0.0,hdrPeak-1.0)*0.65;
    brightness += glow.y*(0.5+max(0.0,hdrPeak-1.0)*0.45);
    float returnVisibility = trailAppearance ? 1.0 : speechReturnVisibility(p.position.xyz,id,u);
    float opacity = p.position.w*mix(0.60+front*0.40,0.35+front*0.65,u.timing.w)*returnVisibility;
    // The cloud's soft outline. A trail fades by each of its own points
    // (trailVertex), not by where its head is.
    if (!trailAppearance) opacity *= edgeFade(p.position.xyz,u);
    ParticleVertex out;
    out.position = float4(ndc,0,1);
    out.uv = uv;
    color *= brightness;
    // Hue-preserving highlight shoulder follows real display headroom.
    float peak = max(color.r,max(color.g,color.b));
    float knee = hdrPeak*0.72;
    if (peak > knee) {
        float mapped = knee+(hdrPeak-knee)*(1.0-exp(-(peak-knee)/(hdrPeak-knee)));
        color *= mapped/peak;
    }
    // Dense compact globes need less sustained emission as well as narrower
    // halos. Keep the highlight shoulder above SDR for isolated bright glints.
    color *= mix(0.35,1.0,bloomVisibility(u));
    out.color = float4(color,opacity);
    out.sparkle = (sparkle+flash)*returnVisibility;
    out.dark = u.timing.w;
    out.visible = p.position.w;
    float pigmentValue = mix(0.62,0.86,front);
    // Turned down toward the idle blue as the vivid color is toward white;
    // written so that at saturation 1 it is the jewel exactly.
    float3 jewel = mix(hsv(hue,1.0,pigmentValue),SNOW_IDLE_PIGMENT,1.0-u.optics.w);
    float3 basePigment = mix(SNOW_IDLE_PIGMENT,jewel,energy);
    if (accent > 0.0) basePigment = mix(basePigment,hsv(u.tints.z,ACCENT_SATURATION,pigmentValue),accent);
    float3 pigment = towardFlurry(basePigment,hsv(flurryHue,1.0,pigmentValue),flurry);
    out.pigment = float4(mix(pigment,hsv(glow.z,1.0,pigmentValue),glow.x),energy);
    out.bloom = bloomVisibility(u);
    return out;
}

vertex ParticleVertex particleVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                                     device const Particle *particles [[buffer(0)]],
                                     constant Uniforms &u [[buffer(1)]],
                                     constant float2 *speechSamples [[buffer(3)]],
                                     device const float4 *fragments [[buffer(4)]]) {
    return makeParticleVertex(vertexID,id,particles,u,speechSamples,fragments,false);
}

// Look backward through the actual simulated path, interpolating fixed-step
// samples so trail-length changes and variable refresh rates stay smooth.
float4 pathSample(uint id, float age, device const float4 *history, constant Uniforms &u) {
    float bounded = clamp(age,0.0,float(HISTORY_SAMPLES-2));
    uint steps = uint(floor(bounded));
    uint newer = (u.counts.w+HISTORY_SAMPLES-steps)%HISTORY_SAMPLES;
    uint older = (newer+HISTORY_SAMPLES-1)%HISTORY_SAMPLES;
    return mix(history[newer*u.counts.x+id],history[older*u.counts.x+id],fract(bounded));
}

struct TrailVertex {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float3 pigment;
    float dark;
    float fade;
};

vertex TrailVertex trailVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                               device const Particle *particles [[buffer(0)]],
                               constant Uniforms &u [[buffer(1)]],
                               device const float4 *history [[buffer(2)]],
                               constant float2 *speechSamples [[buffer(3)]],
                               device const float4 *fragments [[buffer(4)]]) {
    Particle p = particles[id];
    // New fragments get a brief trail of their own, even with trails off.
    float fragmentTrail = 0.45*fragmentGlow(fragments[id],id,u).y;
    if (p.position.w < 0.003 || (u.controls.z <= 0.0005 && fragmentTrail < 0.01)) {
        return {float4(2,2,0,1),float2(0),float4(0),float3(0),u.timing.w,0};
    }
    float age = float(vertexID/2)/float(TRAIL_SEGMENTS);
    float side = vertexID%2 == 0 ? -1.0 : 1.0;
    float seed = hash(float(id)+283.0);
    float wanderingLength = 1.0+0.12*clockDrift(u.motion.x,0.24,seed*137.0+47.0);
    float duration = min(float(HISTORY_SAMPLES-2)*u.timing.y,
        u.controls.z*1.5*(0.50+0.65*seed)*wanderingLength*(1.0+u.speech.y*0.22*seed));
    // Stationary traces otherwise stack into luminous curtains of stale audio.
    // Live mode uses a shorter scale: about 0.2 s at the 50% trail setting.
    duration = mix(duration,min(duration,u.controls.z*0.4*(0.7+0.3*seed)*wanderingLength),liveWaveformWeight(u));
    duration = max(duration,fragmentTrail);
    float lookback = age*duration/u.timing.y;
    float4 point = pathSample(id,lookback,history,u);
    float2 center = project(point.xyz);
    float2 tangent = project(pathSample(id,lookback-0.75,history,u).xyz)
                   - project(pathSample(id,lookback+0.75,history,u).xyz);
    float tangentLength = length(tangent);
    float2 normal = tangentLength > 0.000001 ? float2(-tangent.y,tangent.x)/tangentLength : float2(0,1);
    float front = smoothstep(-0.8,0.8,point.z);
    float width = (0.60+0.55*front)*u.controls.y*u.viewport.z*3.0;
    width *= particleFootprint(u);
    width *= mix(1.0,0.48,liveWaveformWeight(u));
    width *= 0.30+0.70*sqrt(max(0.0,1.0-age));
    float globeRadius = globePixelRadius(u);
    float2 ndc = (center*globeRadius+normal*side*width)*2.0/u.viewport.xy;
    ParticleVertex appearance = makeParticleVertex(0,id,particles,u,speechSamples,fragments,true);
    float brightnessSeed = hash(float(id)+619.0);
    float brightness = (0.45+0.80*brightnessSeed)
                     *(0.90+0.24*clockDrift(u.timing.x,0.43,brightnessSeed*173.0+97.0));
    brightness *= mix(1.0,0.25,liveWaveformWeight(u));
    brightness *= pow(bloomVisibility(u),2.0);
    float fade = pow(max(0.0,1.0-age),1.65)*brightness;
    // Dim each historical point by its own depth. The bright front segment
    // remains visible even after its particle head has rounded into the rear.
    fade *= speechReturnVisibility(point.xyz,id,u);
    // Historical visibility prevents trails from appearing behind newly admitted
    // particles. Subpixel paths fade away instead of forming tiny bright knots.
    fade *= min(p.position.w,point.w)*smoothstep(0.0005,0.004,tangentLength*duration/(1.5*u.timing.y));
    fade *= edgeFade(point.xyz,u);
    return {float4(ndc,0,1),float2(side,age),appearance.color,
            appearance.pigment.rgb,u.timing.w,fade};
}

fragment float4 trailFragment(TrailVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    if (in.fade < 0.001) discard_fragment();
    float across = in.uv.x*in.uv.x;
    float coverage = (exp(-across*28.0)*0.25+exp(-across*5.0)*0.075)*in.fade*in.color.a;
    coverage = min(0.75,coverage);
    float3 darkGlow = in.color.rgb;
    // Saturated bodies keep light-mode tails visible; their narrow luminous
    // core carries a small glint without washing the whole ribbon white.
    float3 lightGlow = mix(in.pigment,in.color.rgb,0.08*exp(-across*45.0));
    return float4(mix(lightGlow,darkGlow,in.dark)*coverage,coverage)*globeCoverage(in.position.xy,u);
}

fragment float4 particleFragment(ParticleVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    if (in.visible < 0.003) discard_fragment();
    float r2 = dot(in.uv,in.uv);
    float core = exp(-r2*75.0)*0.88;
    float halo = exp(-r2*7.0)*0.080*in.bloom;
    float star = (exp(-abs(in.uv.x)*72.0-abs(in.uv.y)*6.0)
                 +exp(-abs(in.uv.y)*72.0-abs(in.uv.x)*6.0))*in.sparkle*0.045*in.bloom;
    float coverage = clamp((core+halo+star)*in.color.a,0.0,0.98);
    float4 darkParticle = float4(in.color.rgb*coverage,coverage);
    float mask = globeCoverage(in.position.xy,u);
    if (in.dark > 0.9999) return darkParticle*mask;

    // Light mode uses pigment plus specular glints, rather than washing the
    // pigment out with its emitted brightness. Idle has a saturated sky-blue body.
    float bodyAlpha = exp(-r2*58.0)*0.96*in.color.a;
    float surroundAlpha = (exp(-r2*23.0)*0.20+exp(-r2*7.0)*0.035)*in.color.a*in.bloom;
    float3 surround = in.pigment.rgb;
    float3 lightColor = in.pigment.rgb*bodyAlpha+surround*surroundAlpha*(1.0-bodyAlpha);
    float lightAlpha = bodyAlpha+surroundAlpha*(1.0-bodyAlpha);
    float glint = clamp(exp(-r2*210.0)*in.sparkle*0.27*in.color.a+star*0.35,0.0,0.65);
    lightColor = lightColor*(1.0-glint)+in.color.rgb*glint;
    lightAlpha += (1.0-lightAlpha)*glint;
    return mix(float4(lightColor,lightAlpha),darkParticle,in.dark)*mask;
}

// The large context particles are drawn like an enlarged stream particle:
// a hot center inside a translucent glowing body, a luminous rim where that
// body meets the surrounding glow, a broad halo, and star glints. Brightness
// sits a little above SDR white where the display allows.
struct ContextVertex {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float3 pigment;
    float dark;
    float crackle;
    float sparkle;
    float4 shape; // ring amount, ripple amount, pulse, core radius in pixels (only where CONTEXT_SHAPES)
};

// Rings and ripples are drawn by a pipeline of their own, made from
// contextVertex with function constant 1 true and contextShapedFragment
// (ParticleRenderer). The constant guards only what contextVertex hands on for
// them (shape); every other pipeline leaves it out, so that line is not
// compiled into contextVertex there.
constant bool CONTEXT_SHAPES_GIVEN [[function_constant(1)]];
constant bool CONTEXT_SHAPES = is_function_constant_defined(CONTEXT_SHAPES_GIVEN) && CONTEXT_SHAPES_GIVEN;

// The attention pulse: 1 at rest, swelling smoothly to 1 + CONTEXT_PULSE_GROWTH
// and back once per CONTEXT_PULSE_PERIOD, scaled by the emphasis (look.z,
// eased on the CPU, 0 for a plain particle). clockAngle rounds the rate to
// whole cycles per TIME_PERIOD (exactly 8,192 for 1 s), so the pulse is
// periodic over the clock and has no jump at the wrap.
float contextPulse(float emphasis, float t) {
    return 1.0+CONTEXT_PULSE_GROWTH*emphasis*(0.5-0.5*cos(clockAngle(t,TAU/CONTEXT_PULSE_PERIOD)));
}

// t is the simulation clock (u.timing.x); sizeControl is u.controls.y.
float contextSizeAt(ContextSlot s, float t, float sizeControl) {
    float remaining = s.orbit.z;
    float size = s.orbit.y*s.look.x*contextPulse(s.look.z,t)
               *(0.30+0.70*sqrt(remaining))*smoothstep(0.0,0.06,remaining);
    return size*clamp(sqrt(sizeControl/1.75),0.8,2.0);
}
float contextSize(ContextSlot s, constant Uniforms &u) {
    return contextSizeAt(s,u.timing.x,u.controls.y);
}
// Test hook for ShaderClockTests (not used by the renderer): each slot's
// size as the drawing code takes it, out[i] = contextSize(slots[i], u).
kernel void contextSizeProbe(device float *out [[buffer(0)]],
                             constant ContextSlot *slots [[buffer(1)]],
                             constant Uniforms &u [[buffer(2)]],
                             uint id [[thread_position_in_grid]]) {
    out[id] = contextSize(slots[id],u);
}

// A context particle's emitted color, between its large form and its bead
// by the bead amount; with none it is the large form's exactly.
float3 contextColor(ContextSlot s) {
    return mix(hsv(s.orbit.w,0.82,1.0),hsv(s.beadHue,CONTEXT_BEAD_SATURATION,1.0)*CONTEXT_BEAD_GAIN,s.look.w);
}
// Its pigment in the light appearance, at the given value, mixed the same way.
float3 contextPigment(ContextSlot s, float value) {
    float3 bead = hsv(s.beadHue,CONTEXT_BEAD_PIGMENT_SATURATION,CONTEXT_BEAD_PIGMENT_VALUE*value);
    return mix(hsv(s.orbit.w,1.0,value),bead,s.look.w);
}

// Core radius in pixels for a context particle at this point.
float contextCoreRadius(ContextSlot s, float3 x, constant Uniforms &u) {
    float globeRadius = globePixelRadius(u);
    float front = smoothstep(-0.8,0.8,x.z);
    float perspective = 3.8/(3.8-x.z);
    return max(5.0*u.viewport.z,globeRadius*0.053)*contextSize(s,u)*perspective*(0.85+0.25*front);
}

float contextLevel(constant Uniforms &u, float front) {
    float hdrPeak = max(1.0,u.viewport.w);
    return min(hdrPeak,1.4)*mix(0.80,1.0,front)*mix(0.45,1.0,u.connection.x);
}

// Step back while speech is on screen rather than compete with it.
float contextOpacity(ContextSlot s, float front, constant Uniforms &u) {
    return min(1.0,s.orbit.y*1.2)*mix(0.75,1.0,front)*mix(1.0,0.6,u.speechLight.w);
}

vertex ContextVertex contextVertex(uint vertexID [[vertex_id]], uint slot [[instance_id]],
                                   device const ContextBody *bodies [[buffer(0)]],
                                   constant Uniforms &u [[buffer(1)]],
                                   constant ContextSlot *slots [[buffer(2)]]) {
    ContextSlot s = slots[slot];
    if (s.orbit.y < 0.003 || s.orbit.z < 0.003) {
        return {float4(2,2,0,1),float2(0),float4(0),float3(0),u.timing.w,0,0};
    }
    float2 corners[] = {float2(-1,-1),float2(1,-1),float2(-1,1),
                        float2(-1,1),float2(1,-1),float2(1,1)};
    float2 uv = corners[vertexID];
    float3 x = bodies[slot].position.xyz;
    float3 v = bodies[slot].velocity.xyz;
    float t = u.timing.x;
    float front = smoothstep(-0.8,0.8,x.z);
    bool breaking = s.merge.y > 0.0 && clockDelta(t-s.merge.x) >= 0.0;
    // While breaking, the core flickers as pieces leave and shrinks with the
    // fraction it still holds, vanishing as the last of it crumbles.
    float crackle = breaking ? (0.5+0.5*clockDrift(t,9.0+float(slot),float(slot)*31.0))*(0.4+0.6*(1.0-s.orbit.z)) : 0.0;
    float twinkle = 0.5+0.5*clockDrift(t,0.9+0.15*float(slot),float(slot)*17.0);
    float core = contextCoreRadius(s,x,u);
    // Stretch gently along the motion, as the stream particles do.
    float2 center = project(x);
    float2 screenVelocity = project(x+v*0.03)-center;
    float speed = length(screenVelocity);
    float2 along = speed > 0.00001 ? screenVelocity/speed : float2(1,0);
    float2 across = float2(-along.y,along.x);
    float stretch = 1.0+min(0.35,speed*9.0);
    float globeRadius = globePixelRadius(u);
    float2 offset = (along*uv.x*stretch+across*uv.y)*core*3.6;
    float2 ndc = (center*globeRadius+offset)*2.0/u.viewport.xy;
    float level = contextLevel(u,front)*(0.94+0.12*twinkle)*(1.0+0.35*crackle);
    float3 color = contextColor(s)*level;
    ContextVertex out = {float4(ndc,0,1),uv,float4(color,contextOpacity(s,front,u)),
                         contextPigment(s,mix(0.62,0.86,front)),u.timing.w,crackle,
                         smoothstep(0.55,1.0,twinkle)*0.8+crackle};
    if (CONTEXT_SHAPES) out.shape = float4(s.ring,s.ripple,contextPulse(s.look.z,t),core);
    return out;
}

// contextFragment with rings and ripples, for the pipeline that draws them
// (ParticleRenderer). It makes contextFragment's layers itself and repeats the
// lines that join them, with the ripple added: any reference to this code from
// contextFragment, even one compiled out by a function constant, changes how
// the fast-math compiler arranges contextFragment's arithmetic, and moves a
// plain particle by a level here and there.
fragment float4 contextShapedFragment(ContextVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float r2 = dot(in.uv,in.uv);
    if (r2 > 1.0) discard_fragment();
    float r = sqrt(r2);
    float edge = 1.0/3.6;
    float hdrPeak = max(1.0,u.viewport.w);
    float body = (1.0-smoothstep(edge*0.75,edge*1.05,r))*0.42;
    float hot = exp(-r2*70.0)*0.95;
    float rim = exp(-pow((r-edge*0.92)/(edge*0.16),2.0))*0.80;
    float halo = (exp(-r2*9.0)*0.20+exp(-r2*26.0)*0.16)*(1.0+0.6*in.crackle);
    float star = (exp(-abs(in.uv.x)*40.0-abs(in.uv.y)*4.0)
                 +exp(-abs(in.uv.y)*40.0-abs(in.uv.x)*4.0))*in.sparkle*0.22;
    // The ring reshapes the layers; the ripple is lit with the body and the halo.
    float ring = in.shape.x;
    if (ring > 0.0) {
        float band = smoothstep(edge*(CONTEXT_RING_INNER-0.08),edge*(CONTEXT_RING_INNER+0.04),r)
                   *(1.0-smoothstep(edge*0.95,edge*1.05,r))*CONTEXT_RING_LEVEL;
        body = mix(body,band,ring);
        hot *= 1.0-ring;
        halo *= mix(1.0,CONTEXT_RING_HALO,ring);
        star *= mix(1.0,CONTEXT_RING_GLINT,ring);
    }
    // The ripple's phase runs on the simulation clock, so it is periodic over
    // the clock as the pulse is. Its radius and width are measured in core
    // radii at rest, the quad in pulsed ones.
    float ripple = 0.0;
    if (in.shape.y > 0.0) {
        float phase = clockAngle(u.timing.x,TAU/CONTEXT_RIPPLE_PERIOD)/TAU;
        float grow = 1.0-(1.0-phase)*(1.0-phase);
        float radius = (1.0+(CONTEXT_RIPPLE_REACH-1.0)*grow)/in.shape.z;
        float width = max(CONTEXT_RIPPLE_WIDTH,CONTEXT_RIPPLE_MIN_PIXELS/max(in.shape.w,1.0))/in.shape.z;
        float fade = pow(1.0-phase,CONTEXT_RIPPLE_FADE)*smoothstep(0.0,CONTEXT_RIPPLE_RISE,phase);
        ripple = exp(-pow((r-edge*radius)/(edge*width),2.0))*fade*in.shape.y*CONTEXT_RIPPLE_STRENGTH;
    }
    float coverage = clamp(body+hot+rim+halo+star+ripple,0.0,0.98)*in.color.a;
    float3 white = float3(0.92,0.96,1.0)*min(hdrPeak,1.4);
    float3 lit = in.color.rgb*(body+halo+ripple)+mix(in.color.rgb,white,0.30)*(hot*1.25+rim*1.15)+white*star;
    float4 dark = float4(lit*in.color.a,coverage);
    float lightAlpha = clamp(body*1.6+rim*0.9+halo*0.7+hot*0.4+ripple*CONTEXT_RIPPLE_LIGHT,0.0,0.97)*in.color.a;
    float3 lightRGB = (in.pigment*(body*1.6+rim*0.9+halo*0.7+ripple*CONTEXT_RIPPLE_LIGHT)
                     +mix(in.pigment,float3(1),0.6)*hot*0.4
                     +float3(1)*star*0.5)*in.color.a;
    float4 light = float4(lightRGB,min(0.98,lightAlpha+star*0.4*in.color.a));
    return mix(light,dark,in.dark)*globeCoverage(in.position.xy,u);
}

fragment float4 contextFragment(ContextVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float r2 = dot(in.uv,in.uv);
    if (r2 > 1.0) discard_fragment();
    float r = sqrt(r2);
    float edge = 1.0/3.6;
    float hdrPeak = max(1.0,u.viewport.w);
    // Layers, inside out. The rim is brighter than the body it encloses.
    float body = (1.0-smoothstep(edge*0.75,edge*1.05,r))*0.42;
    float hot = exp(-r2*70.0)*0.95;
    float rim = exp(-pow((r-edge*0.92)/(edge*0.16),2.0))*0.80;
    float halo = (exp(-r2*9.0)*0.20+exp(-r2*26.0)*0.16)*(1.0+0.6*in.crackle);
    float star = (exp(-abs(in.uv.x)*40.0-abs(in.uv.y)*4.0)
                 +exp(-abs(in.uv.y)*40.0-abs(in.uv.x)*4.0))*in.sparkle*0.22;
    float coverage = clamp(body+hot+rim+halo+star,0.0,0.98)*in.color.a;
    // Center and rim run hotter and slightly whiter; the halo keeps the hue.
    float3 white = float3(0.92,0.96,1.0)*min(hdrPeak,1.4);
    float3 lit = in.color.rgb*(body+halo)+mix(in.color.rgb,white,0.30)*(hot*1.25+rim*1.15)+white*star;
    float4 dark = float4(lit*in.color.a,coverage);
    // Light mode: saturated pigment with the rim as the strongest edge.
    float lightAlpha = clamp(body*1.6+rim*0.9+halo*0.7+hot*0.4,0.0,0.97)*in.color.a;
    float3 lightRGB = (in.pigment*(body*1.6+rim*0.9+halo*0.7)+mix(in.pigment,float3(1),0.6)*hot*0.4
                     +float3(1)*star*0.5)*in.color.a;
    float4 light = float4(lightRGB,min(0.98,lightAlpha+star*0.4*in.color.a));
    return mix(light,dark,in.dark)*globeCoverage(in.position.xy,u);
}

// Trails for the context particles follow the trail-length setting exactly
// as the stream's do, reading the path recorded by advanceContextItems.
float4 contextPathSample(uint slot, float age, device const float4 *history, constant Uniforms &u) {
    float bounded = clamp(age,0.0,float(HISTORY_SAMPLES-2));
    uint steps = uint(floor(bounded));
    uint newer = (u.counts.w+HISTORY_SAMPLES-steps)%HISTORY_SAMPLES;
    uint older = (newer+HISTORY_SAMPLES-1)%HISTORY_SAMPLES;
    return mix(history[newer*CONTEXT_SLOTS+slot],history[older*CONTEXT_SLOTS+slot],fract(bounded));
}

TrailVertex contextTrailPoint(uint vertexID, uint slot, constant Uniforms &u,
                              constant ContextSlot *slots, device const float4 *history) {
    ContextSlot s = slots[slot];
    if (s.orbit.y < 0.003 || s.orbit.z < 0.003 || u.controls.z <= 0.0005) {
        return {float4(2,2,0,1),float2(0),float4(0),float3(0),u.timing.w,0};
    }
    float age = float(vertexID/2)/float(TRAIL_SEGMENTS);
    float side = vertexID%2 == 0 ? -1.0 : 1.0;
    float duration = min(float(HISTORY_SAMPLES-2)*u.timing.y,u.controls.z*1.5*0.85);
    float lookback = age*duration/u.timing.y;
    float4 point = contextPathSample(slot,lookback,history,u);
    float2 center = project(point.xyz);
    float2 tangent = project(contextPathSample(slot,lookback-0.75,history,u).xyz)
                   - project(contextPathSample(slot,lookback+0.75,history,u).xyz);
    float tangentLength = length(tangent);
    float2 normal = tangentLength > 0.000001 ? float2(-tangent.y,tangent.x)/tangentLength : float2(0,1);
    float front = smoothstep(-0.8,0.8,point.z);
    // About as wide as the head's body, like the stream's trails.
    float width = contextCoreRadius(s,point.xyz,u)*0.95*(0.30+0.70*sqrt(max(0.0,1.0-age)));
    float globeRadius = globePixelRadius(u);
    float2 ndc = (center*globeRadius+normal*side*width)*2.0/u.viewport.xy;
    float3 color = contextColor(s)*contextLevel(u,front);
    float fade = pow(max(0.0,1.0-age),1.4)*2.4*point.w;
    fade *= smoothstep(0.0005,0.004,tangentLength*duration/(1.5*u.timing.y));
    return {float4(ndc,0,1),float2(side,age),float4(color,contextOpacity(s,front,u)),
            contextPigment(s,mix(0.62,0.86,front)),u.timing.w,fade};
}

vertex TrailVertex contextTrailVertex(uint vertexID [[vertex_id]], uint slot [[instance_id]],
                                      constant Uniforms &u [[buffer(1)]],
                                      constant ContextSlot *slots [[buffer(2)]],
                                      device const float4 *history [[buffer(3)]]) {
    return contextTrailPoint(vertexID,slot,u,slots,history);
}

// A ring's clear middle would show its own trail, which begins at the
// particle's center. While any particle has a ring or a ripple the context
// trails are drawn by these two functions instead, which take the trail away
// within the ring's outer edge by the ring amount; outside it, and for a
// particle without a ring, the trail is as contextTrailVertex and
// trailFragment draw it. The trail is cleared where it lies within
// CONTEXT_TRAIL_CLEAR core radii of the head's center, measured as
// contextVertex shapes the head, stretched along its motion, and comes back
// fully by CONTEXT_TRAIL_CLEAR + CONTEXT_TRAIL_RAMP.
constant float CONTEXT_TRAIL_CLEAR = 1.0;
constant float CONTEXT_TRAIL_RAMP = 0.3;

struct ContextTrailVertex {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float3 pigment;
    float dark;
    float fade;
    float3 head; // offset from the head's center in its core radii, unstretched; ring amount
};

vertex ContextTrailVertex contextShapedTrailVertex(uint vertexID [[vertex_id]], uint slot [[instance_id]],
                                                   device const ContextBody *bodies [[buffer(0)]],
                                                   constant Uniforms &u [[buffer(1)]],
                                                   constant ContextSlot *slots [[buffer(2)]],
                                                   device const float4 *history [[buffer(3)]]) {
    TrailVertex trail = contextTrailPoint(vertexID,slot,u,slots,history);
    ContextSlot s = slots[slot];
    float3 x = bodies[slot].position.xyz;
    float3 v = bodies[slot].velocity.xyz;
    float2 center = project(x);
    float2 screenVelocity = project(x+v*0.03)-center;
    float speed = length(screenVelocity);
    float2 along = speed > 0.00001 ? screenVelocity/speed : float2(1,0);
    float2 across = float2(-along.y,along.x);
    float stretch = 1.0+min(0.35,speed*9.0);
    float globeRadius = globePixelRadius(u);
    float2 offset = trail.position.xy*u.viewport.xy*0.5-center*globeRadius;
    float2 head = float2(dot(offset,along)/stretch,dot(offset,across))/max(contextCoreRadius(s,x,u),0.0001);
    return {trail.position,trail.uv,trail.color,trail.pigment,trail.dark,trail.fade,float3(head,s.ring)};
}

// trailFragment's lines, repeated rather than shared so that trailFragment
// compiles as it does for the snow, with the ring's middle cleared.
fragment float4 contextShapedTrailFragment(ContextTrailVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    if (in.fade < 0.001) discard_fragment();
    float across = in.uv.x*in.uv.x;
    float coverage = (exp(-across*28.0)*0.25+exp(-across*5.0)*0.075)*in.fade*in.color.a;
    coverage = min(0.75,coverage);
    float3 darkGlow = in.color.rgb;
    float3 lightGlow = mix(in.pigment,in.color.rgb,0.08*exp(-across*45.0));
    float clear = smoothstep(CONTEXT_TRAIL_CLEAR,CONTEXT_TRAIL_CLEAR+CONTEXT_TRAIL_RAMP,length(in.head.xy));
    float kept = mix(1.0,clear,in.head.z);
    return float4(mix(lightGlow,darkGlow,in.dark)*coverage,coverage)*kept*globeCoverage(in.position.xy,u);
}

// The core radius in pixels of a bead at this point, at rest:
// contextCoreRadius's rule with a bead's size, without a particle's own
// presence, pulse, arrival or breakup. The followers and the wide ripples are
// measured in it, whatever the particle they leave from is.
float beadCoreRadius(float3 x, constant Uniforms &u) {
    float front = smoothstep(-0.8,0.8,x.z);
    float perspective = 3.8/(3.8-x.z);
    return max(5.0*u.viewport.z,globePixelRadius(u)*0.053)*CONTEXT_BEAD_SIZE*clamp(sqrt(u.controls.y/1.75),0.8,2.0)
           *perspective*(0.85+0.25*front);
}

// ---- A particle's followers ------------------------------------------------
// Up to four small dots behind a pending particle of any form, one for each
// follower its item asks for, drawn after the context particles while one
// shows. Each sits on the path the particle has traveled on the screen, found
// by walking its recorded path from the particle back, and takes the depth of
// the point it sits at. A particle that has not yet traveled that far has the
// dot where its path ends. The first dot's distance eases with the bead
// amount between a bead's and the one that clears a larger particle, so the
// dots slide as the particle changes form. Where the path bends back on the
// screen and brings a dot over the particle, within its edge and a dot's
// radius, the dot fades rather than lie on it; moving the dot elsewhere along
// the path would make it jump. A dot shows as far as the particle is present
// and has not broken up. No other pipeline calls these functions, so a globe
// without followers is drawn exactly as before.
struct Follower {
    float4 a; // the particle's slot, the dot's place behind it (0 the nearest), how much it shows 0...1, hue
};
struct FollowerVertex {
    float4 position [[position]];
    float2 offset;  // from the dot's center, in pixels
    float radius;   // the dot's radius in pixels
    float4 color;   // emitted color, opacity
    float3 pigment; // the light appearance's
    float dark;
};

vertex FollowerVertex followerVertex(uint vertexID [[vertex_id]], uint index [[instance_id]],
                                     device const ContextBody *bodies [[buffer(0)]],
                                     constant Uniforms &u [[buffer(1)]],
                                     constant ContextSlot *slots [[buffer(2)]],
                                     device const float4 *history [[buffer(3)]],
                                     constant Follower *followers [[buffer(4)]]) {
    Follower f = followers[index];
    uint slot = uint(f.a.x);
    ContextSlot s = slots[slot];
    if (s.orbit.y < 0.003 || s.orbit.z < 0.003) {
        return {float4(2,2,0,1),float2(0),0,float4(0),float3(0),u.timing.w};
    }
    float3 x = bodies[slot].position.xyz;
    float globeRadius = globePixelRadius(u);
    float core = beadCoreRadius(x,u);
    // The particle's own core radius without its pulse, stretched along its
    // motion as contextVertex stretches it.
    float2 center = project(x);
    float2 screenVelocity = project(x+bodies[slot].velocity.xyz*0.03)-center;
    float own = contextCoreRadius(s,x,u)/contextPulse(s.look.z,u.timing.x)*(1.0+min(0.35,length(screenVelocity)*9.0));
    float first = mix(own+FOLLOWER_CLEAR*core,FOLLOWER_FIRST*core,s.look.w);
    float2 head = center*globeRadius;
    float2 previous = head;
    float2 at = previous;
    float depth = x.z;
    float wanted = first+core*FOLLOWER_SPACING*f.a.y;
    float traveled = 0.0;
    for (uint age = 1; age < HISTORY_SAMPLES-1; age++) {
        float4 point = contextPathSample(slot,float(age),history,u);
        float2 p = project(point.xyz)*globeRadius;
        float step = length(p-previous);
        if (traveled+step >= wanted) {
            at = mix(previous,p,(wanted-traveled)/max(step,0.0001));
            depth = point.z;
            break;
        }
        traveled += step;
        previous = p;
        at = p;
        depth = point.z;
    }
    float radius = max(FOLLOWER_SIZE*core,FOLLOWER_MIN_PIXELS);
    // Whole once its center clears the particle's edge by its own radius,
    // gone at four fifths of that distance.
    float clear = own+radius;
    float apart = smoothstep(0.8*clear,clear,length(at-head));
    float2 corners[] = {float2(-1,-1),float2(1,-1),float2(-1,1),
                        float2(-1,1),float2(1,-1),float2(1,1)};
    float2 offset = corners[vertexID]*radius*2.5;
    float2 ndc = (at+offset)*2.0/u.viewport.xy;
    float front = smoothstep(-0.8,0.8,depth);
    float3 color = hsv(f.a.w,FOLLOWER_SATURATION,1.0)*contextLevel(u,front);
    float3 pigment = hsv(f.a.w,FOLLOWER_PIGMENT_SATURATION,FOLLOWER_PIGMENT_VALUE*mix(0.62,0.86,front));
    float shown = f.a.z*s.orbit.z*contextOpacity(s,front,u)*apart;
    return {float4(ndc,0,1),offset,radius,float4(color,shown),pigment,u.timing.w};
}

// A soft disc with a faint halo.
fragment float4 followerFragment(FollowerVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float d = length(in.offset)/max(in.radius,0.0001);
    float body = 1.0-smoothstep(0.7,1.1,d);
    float halo = exp(-d*d*1.2)*0.25;
    float coverage = clamp(body*0.95+halo,0.0,0.98)*in.color.a;
    if (coverage < 0.001) discard_fragment();
    float4 dark = float4(in.color.rgb*coverage,coverage);
    float4 light = float4(in.pigment*coverage,coverage);
    return mix(light,dark,in.dark)*globeCoverage(in.position.xy,u);
}

// ---- A flurry's wide ripple ------------------------------------------------
// One thin ring that leaves a context particle, or the middle of the globe,
// as a flurry begins (SnowGlobeFlurry.ripple), drawn after the context
// particles while it runs. Its size is measured in the core radius a bead
// would have where it leaves from, at rest: the particle's own size, its
// pulse and its arrival do not change how far the ring goes. It takes the
// flurry's hue in a bead's shade, lit as a context particle at that place,
// and is clipped to the glass as they are. No other pipeline calls these
// functions, so a globe without ripples is drawn exactly as before.
struct WideRipple {
    float4 a; // the particle's slot (-1: the middle of the globe), phase 0...1, hue, unused
};
struct WideRippleVertex {
    float4 position [[position]];
    float2 offset;  // from the ring's center, in pixels
    float4 color;   // emitted color, opacity
    float3 pigment; // the light appearance's
    float dark;
    float2 ring;    // core radius in pixels, phase
};

vertex WideRippleVertex wideRippleVertex(uint vertexID [[vertex_id]], uint index [[instance_id]],
                                         device const ContextBody *bodies [[buffer(0)]],
                                         constant Uniforms &u [[buffer(1)]],
                                         constant WideRipple *ripples [[buffer(2)]]) {
    WideRipple w = ripples[index];
    float3 x = w.a.x < 0.0 ? float3(0) : bodies[uint(w.a.x)].position.xyz;
    float globeRadius = globePixelRadius(u);
    float front = smoothstep(-0.8,0.8,x.z);
    float core = beadCoreRadius(x,u);
    float2 corners[] = {float2(-1,-1),float2(1,-1),float2(-1,1),
                        float2(-1,1),float2(1,-1),float2(1,1)};
    float2 offset = corners[vertexID]*core*(FLURRY_RIPPLE_REACH+1.0);
    float2 ndc = (project(x)*globeRadius+offset)*2.0/u.viewport.xy;
    float3 color = hsv(w.a.z,CONTEXT_BEAD_SATURATION,1.0)*CONTEXT_BEAD_GAIN*contextLevel(u,front);
    float3 pigment = hsv(w.a.z,CONTEXT_BEAD_PIGMENT_SATURATION,CONTEXT_BEAD_PIGMENT_VALUE*mix(0.62,0.86,front));
    float opacity = mix(0.75,1.0,front)*mix(1.0,0.6,u.speechLight.w);
    return {float4(ndc,0,1),offset,float4(color,opacity),pigment,u.timing.w,float2(core,w.a.y)};
}

fragment float4 wideRippleFragment(WideRippleVertex in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float core = in.ring.x, phase = in.ring.y;
    float grow = 1.0-(1.0-phase)*(1.0-phase);
    float radius = core*(1.0+(FLURRY_RIPPLE_REACH-1.0)*grow);
    float width = max(CONTEXT_RIPPLE_WIDTH*core,CONTEXT_RIPPLE_MIN_PIXELS);
    float fade = pow(1.0-phase,CONTEXT_RIPPLE_FADE)*smoothstep(0.0,CONTEXT_RIPPLE_RISE,phase);
    float ripple = exp(-pow((length(in.offset)-radius)/width,2.0))*fade*FLURRY_RIPPLE_STRENGTH;
    if (ripple < 0.0005) discard_fragment();
    float4 dark = float4(in.color.rgb*ripple*in.color.a,min(0.98,ripple)*in.color.a);
    float4 light = float4(in.pigment*ripple*CONTEXT_RIPPLE_LIGHT*in.color.a,
                          min(0.97,ripple*CONTEXT_RIPPLE_LIGHT)*in.color.a);
    return mix(light,dark,in.dark)*globeCoverage(in.position.xy,u);
}
