#include "VoxDSP.h"
#include "Character.h"
#include "Filter.h"
#include "Pads.h"
#include "Pitch.h"
#include <stdlib.h>

enum { BANDS = 16 };

typedef struct {
    int cursor, size;
    float *line;
    float low;
} Delay;

typedef struct {
    VLEqualizer coefficients;
    VLHistory input, carrier;
    float envelope, scale;
} Band;

typedef struct {
    Band bands[BANDS];
    int count;
    double phase, step;
    float pulse, follow;
    int active;
} Vocoder;

struct VLProcessor {
    VLPitch *pitch;
    VLCharacter *character;
    VLPads pads;
    VLParams smooth;
    int initialized;
    float slew;
    float peak, gateOpen, gateAttack, gateRelease, peakRelease;
    float low, lowRate;
    Vocoder vocoder;
    VLEqualizer highPass, lowPass;
    VLHistory highState, lowState;
    Delay echo, comb[4], diffuser[2];
    float damping;
    float memory[];
};

static void init_vocoder(Vocoder *v, double rate) {
    v->step = 112 / rate;
    v->pulse = sqrt(1 / v->step);
    v->follow = vl_follow(0.008, rate);
    for (int i = 0; i < BANDS; ++i) {
        double hz = 112 * pow(1.32, i);
        if (hz > 0.43 * rate) break;
        Band *b = &v->bands[v->count++];
        b->coefficients = vl_filter(VL_BandPass, hz, rate, 3.2);
        // Match the energy per carrier band. Alternating polarity prevents
        // all filters from reinforcing the leading edge of the same pulse.
        b->scale = (i & 1 ? -1 : 1) * sqrt(rate * 3.2 / (0.5 * VL_TAU * hz));
    }
}

static float robot_voice(Vocoder *v, float x, float amount) {
    if (amount == 0) {
        if (v->active) {
            for (int i = 0; i < v->count; ++i) {
                Band *b = &v->bands[i];
                b->input = b->carrier = (VLHistory){0};
                b->envelope = 0;
            }
            v->active = 0;
        }
        return x;
    }
    v->active = 1;
    // Three carrier periods per ring-modulator period.
    int previous = (int)v->phase;
    v->phase += v->step;
    float excitation = previous != (int)v->phase ? v->pulse : 0;
    if (v->phase >= 3) v->phase -= 3;
    float synth = 0;
    for (int i = 0; i < v->count; ++i) {
        Band *b = &v->bands[i];
        float voice = vl_filter_tick(b->coefficients, &b->input, x);
        b->envelope += v->follow * (fabsf(voice) - b->envelope);
        float carrier = vl_filter_tick(b->coefficients, &b->carrier, excitation);
        synth += b->scale * b->envelope * carrier;
    }
    float modulated = x * (0.19f + 0.61f * (float)sin(v->phase * VL_TAU / 3));
    return x + amount * (0.76f * synth + modulated - x);
}

static float *init_line(Delay *d, float *memory, double rate, double seconds) {
    d->line = memory;
    d->size = (int)lrint(rate * seconds);
    return memory + d->size;
}

VLProcessor *vl_create(double rate) {
    if (!isfinite(rate) || rate < 8000 || rate > 768000) return NULL;
    // All delays share a single slab. Their combined length is under 430 ms.
    VLProcessor *s = calloc(1, sizeof(*s) + (size_t)ceil(rate * 0.45) * sizeof(float));
    if (!s) return NULL;
    s->pitch = vl_pitch_create(rate);
    s->character = vl_character_create(rate);
    if (!s->pitch || !s->character) {
        vl_destroy(s);
        return NULL;
    }
    s->pads.secondsPerSample = 1 / rate;
    s->slew = vl_follow(0.004, rate);
    s->gateOpen = 1;
    s->gateAttack = vl_follow(0.001, rate);
    s->gateRelease = vl_follow(0.046, rate);
    s->peakRelease = 1 - vl_follow(0.065, rate);
    s->lowRate = vl_follow(1 / (VL_TAU * 960), rate);
    init_vocoder(&s->vocoder, rate);
    s->highPass = vl_filter(VL_HighPass, 370, rate, 0.82);
    s->lowPass = vl_filter(VL_LowPass, 2820, rate, 0.82);
    s->damping = vl_follow(1 / (VL_TAU * 4100), rate);
    float *memory = init_line(&s->echo, s->memory, rate, 0.268);
    static const double seconds[] = {0.0297, 0.0331, 0.0371, 0.0411};
    for (int i = 0; i < 4; ++i)
        memory = init_line(&s->comb[i], memory, rate, seconds[i]);
    memory = init_line(&s->diffuser[0], memory, rate, 0.00503);
    init_line(&s->diffuser[1], memory, rate, 0.00171);
    return s;
}

void vl_destroy(VLProcessor *s) {
    if (!s) return;
    free(s->pitch);
    free(s->character);
    free(s);
}

void vl_trigger(VLProcessor *s, int index) {
    if (s) vl_pad_trigger(&s->pads, index);
}

static float bounded(float v, float lo, float hi) {
    return isfinite(v) ? fminf(hi, fmaxf(lo, v)) : 0;
}

static VLParams clean(VLParams p) {
    p.pitch = bounded(p.pitch, -12, 12);
    p.tone = bounded(p.tone, -1, 1);
    p.robot = bounded(p.robot, 0, 1);
    p.radio = bounded(p.radio, 0, 1);
    p.reverb = bounded(p.reverb, 0, 1);
    p.echo = bounded(p.echo, 0, 1);
    p.drive = bounded(p.drive, 0, 1);
    p.mix = bounded(p.mix, 0, 1);
    p.gain = bounded(p.gain, 0, 2);
    p.gate = bounded(p.gate, 0, 1);
    p.formant = bounded(p.formant, -6, 6);
    p.nasal = bounded(p.nasal, 0, 1);
    p.breath = bounded(p.breath, 0, 1);
    p.growl = bounded(p.growl, 0, 1);
    p.wobble = bounded(p.wobble, 0, 1);
    p.tail = bounded(p.tail, -1, 1);
    p.adapt = p.referenceHz >= 65 && p.referenceHz <= 580 ? bounded(p.adapt, 0, 1) : 0;
    if (!p.adapt) p.referenceHz = 0;
    return p;
}

static inline float approach(float x, float target, float speed) {
    return fabsf(target - x) < 1e-5f ? target : x + speed * (target - x);
}

static inline void update(VLParams *p, VLParams target, float speed) {
    p->tone = approach(p->tone, target.tone, speed);
    p->robot = approach(p->robot, target.robot, speed);
    p->radio = approach(p->radio, target.radio, speed);
    p->reverb = approach(p->reverb, target.reverb, speed);
    p->echo = approach(p->echo, target.echo, speed);
    p->drive = approach(p->drive, target.drive, speed);
    p->mix = approach(p->mix, target.mix, speed);
    p->gain = target.gain == 0 ? 0 : approach(p->gain, target.gain, speed);
    p->gate = approach(p->gate, target.gate, speed);
    p->formant = approach(p->formant, target.formant, speed);
    p->nasal = approach(p->nasal, target.nasal, speed);
    p->breath = approach(p->breath, target.breath, speed);
    p->growl = approach(p->growl, target.growl, speed);
}

static inline float gated(VLProcessor *s, float x, float amount) {
    s->peak = fmaxf(fabsf(x), s->peak * s->peakRelease);
    if (amount == 0) {
        s->gateOpen = 1;
        return x;
    }
    // A soft knee, plus a decaying peak detector, avoids chopping syllables.
    float threshold = 0.0007f + 0.036f * amount * amount;
    float level = bounded(s->peak / threshold - 0.5f, 0, 1);
    s->gateOpen = approach(s->gateOpen, level, level > s->gateOpen ? s->gateAttack : s->gateRelease);
    return x * s->gateOpen;
}

static inline float saturate(float x) {
    return x / (1 + fabsf(x));
}

static inline float color(VLProcessor *s, float x, VLParams p) {
    s->low += s->lowRate * (x - s->low);
    float high = x - s->low;
    x += p.tone * ((p.tone < 0 ? 0.89f : 1.6f) * high - 0.43f * s->low);
    x = robot_voice(&s->vocoder, x, p.robot);
    float radio = vl_filter_tick(s->highPass, &s->highState, x);
    radio = vl_filter_tick(s->lowPass, &s->lowState, 0.62f * saturate(7 * radio));
    x += p.radio * (radio - x);
    return x + p.drive * (0.86f * saturate((2 + 11 * p.drive) * x) - x);
}

static inline void write_line(Delay *d, float value) {
    d->line[d->cursor] = value;
    if (++d->cursor == d->size) d->cursor = 0;
}

static inline float comb(Delay *d, float x, float feedback, float damping) {
    float y = d->line[d->cursor];
    d->low += damping * (y - d->low);
    write_line(d, x + d->low * feedback);
    return y;
}

static inline float diffuse(Delay *d, float x) {
    float y = d->line[d->cursor] - 0.61f * x;
    write_line(d, x + 0.61f * y);
    return y;
}

static inline float space(VLProcessor *s, float x, VLParams p) {
    // Scale both sends and returns so a disabled effect cannot record dry
    // audio or bleed tails into the neutral output.
    float repeats = comb(&s->echo, x * p.echo, 0.2f + 0.45f * p.echo, s->damping);
    x += fminf(1, p.echo * 10) * 0.78f * repeats;
    float wet = 0;
    for (int i = 0; i < 4; ++i)
        wet += comb(&s->comb[i], x * p.reverb, 0.57f + 0.31f * p.reverb, s->damping);
    for (int i = 0; i < 2; ++i)
        wet = diffuse(&s->diffuser[i], wet);
    return x * (1 - 0.23f * p.reverb) + fminf(1, p.reverb * 10) * 0.31f * wet;
}

static inline float limit(float x) {
    if (!isfinite(x)) return 0;
    float excess = fabsf(x) - 0.88f;
    if (excess <= 0) return x;
    return copysignf(0.88f + 0.12f * excess / (0.12f + excess), x);
}

void vl_process(VLProcessor *s, const float *input, float *output, int count, VLParams params) {
    if (!s || !output || count <= 0) return;
    params = clean(params);
    // A muted phrase must not be replayed by the pitch and delay buffers
    // when gain returns. Advance the histories with silence instead.
    if (params.gain == 0) {
        input = NULL;
        s->pads.active = 0;
    }
    if (!s->initialized) {
        s->smooth = params;
        s->initialized = 1;
    }
    vl_pitch_prepare(s->pitch, params.pitch, params.wobble, params.tail, params.referenceHz, params.adapt);
    VLParams *p = &s->smooth;
    for (int i = 0; i < count; ++i) {
        update(p, params, s->slew);
        float x = input ? bounded(input[i], -8, 8) : 0;
        float dry = gated(s, x, p->gate);
        float wet = vl_pitch_tick(s->pitch, dry);
        // The character presets were voiced for full-rate transposition.
        // Restore part of that spectral movement while compensating only
        // the extra movement due to the talker's register.
        VLParams timbre = *p;
        if (params.adapt)
            timbre.formant = bounded(p->formant + 0.57f * params.pitch - 0.23f * vl_pitch_correction(s->pitch), -8, 8);
        wet = vl_character_tick(s->character, wet, &timbre);
        wet = color(s, wet, *p);
        wet = space(s, wet, *p);
        float voice = dry + p->mix * (wet - dry);
        float pads = s->pads.active ? vl_pad_tick(&s->pads) : 0;
        output[i] = limit((voice + pads) * p->gain);
    }
}
