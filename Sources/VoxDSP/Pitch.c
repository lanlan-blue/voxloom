#include "Pitch.h"
#include "Filter.h"
#include <stdint.h>
#include <stdlib.h>

// A pair of variable-speed read heads. Every hop we splice in a new grain
// without changing the stream length. The splice is aligned to the waveform,
// not a fixed period. This is important on voiced consonants and low voices.
struct VLPitch {
    double rate;
    int started;
    int hop, fade, radius, stride, age;
    float center, pitch, ratio, nextRatio, lag, oldLag, blend, ramp;
    VLEqualizer low[2];
    VLHistory history[2];
    float smooth, smoothRate;
    uint32_t cursor, mask;
    float *alignment;
    float samples[];
};

void vl_pitch_prepare(VLPitch *s, float semitones) {
    if (s->pitch == semitones) return;
    s->pitch = semitones;
    s->nextRatio = exp2f(semitones / 12.0f);

    // Roll off frequencies which would fold over when reading faster.
    double edge = s->rate * 0.435 / fmax(1, s->nextRatio);
    s->low[0] = vl_filter(VL_LowPass, edge, s->rate, 0.541196);
    s->low[1] = vl_filter(VL_LowPass, edge, s->rate, 1.306563);
}

VLPitch *vl_pitch_create(double rate) {
    uint32_t size = 1;
    while (size < 0.065 * rate) size *= 2;
    VLPitch *s = calloc(1, sizeof(*s) + 2 * size * sizeof(float));
    if (!s) return NULL;
    s->rate = rate;
    s->mask = size - 1;
    s->alignment = s->samples + size;
    s->hop = (int)lrint(rate * 0.012);
    s->fade = (int)lrint(rate * 0.006);
    s->radius = (int)lrint(rate * 0.007);
    s->center = rate * 0.027;
    s->stride = (int)fmax(1, floor(rate / 11000));
    s->ramp = 1.0f / s->fade;
    s->smoothRate = vl_follow(1.0 / (VL_TAU * 2700.0), rate);
    s->pitch = -100;
    vl_pitch_prepare(s, 0);
    return s;
}

// Normalized correlation over the upcoming overlap. A weak displacement
// penalty breaks ties between equally good periods in favor of stable delay.
static float correlation(const VLPitch *s, uint32_t old, int lag, int length, int center) {
    uint32_t candidate = s->cursor - lag;
    const float *a = s->alignment;
    float cross = 0, ea = 0, eb = 0;
    for (int i = 0; i < length; i += s->stride) {
        float x = a[(old + i) & s->mask];
        float y = a[(candidate + i) & s->mask];
        cross += x * y;
        ea += x * x;
        eb += y * y;
    }
    float distance = (float)(lag - center) / s->radius;
    return cross / sqrtf(ea * eb + 1e-20f) - 0.025f * distance * distance;
}

static float find_lag(const VLPitch *s, int center) {
    int previous = (int)lrintf(s->oldLag);
    uint32_t old = s->cursor - previous;
    int length = (int)ceilf(s->ratio * s->fade);
    int low = center - s->radius, high = center + s->radius;
    int best = center;
    float score = correlation(s, old, center, length, center);
    for (int lag = low; lag <= high; lag += s->stride) {
        float test = correlation(s, old, lag, length, center);
        if (test > score) { score = test; best = lag; }
    }
    int start = best - s->stride + 1, end = best + s->stride - 1;
    for (int lag = start; lag <= end; ++lag) {
        if (lag < low || lag > high) continue;
        float test = correlation(s, old, lag, length, center);
        if (test > score) { score = test; best = lag; }
    }
    // Interpolate the peak, retaining the sub-sample phase of the old head.
    float l = correlation(s, old, best - 1, length, center);
    float r = correlation(s, old, best + 1, length, center);
    float curvature = 2 * score - l - r;
    float fraction = curvature > 1e-6f ? (r - l) * 0.5f / curvature : 0;
    return best + (s->oldLag - previous) + fminf(0.5f, fmaxf(-0.5f, fraction));
}

static float at(const VLPitch *s, float lag) {
    int whole = (int)lag;
    float t = lag - whole;
    uint32_t i = s->cursor - whole;
    float a = s->samples[(i + 1) & s->mask], b = s->samples[i & s->mask];
    float c = s->samples[(i - 1) & s->mask], d = s->samples[(i - 2) & s->mask];
    return b + 0.5f * t * (c - a + t * (2*a - 5*b + 4*c - d + t * (3*(b-c) + d-a)));
}

float vl_pitch_tick(VLPitch *s, float sample) {
    float value = vl_filter_tick(s->low[0], &s->history[0], sample);
    value = vl_filter_tick(s->low[1], &s->history[1], value);
    s->samples[s->cursor] = value;
    s->smooth += s->smoothRate * (value - s->smooth);
    s->alignment[s->cursor] = s->smooth;

    // Keep the history warm on bypass, but avoid adding latency or changing
    // the frequency response of a neutral voice.
    float result = sample;
    if (s->nextRatio != 1 || s->blend > 0) {
        if (s->blend == 0) {
            // Start a wet stream fully wet. Crossfade only when enabling
            // pitch during a running stream, where a dry path already exists.
            if (!s->started) s->blend = 1;
            s->ratio = s->nextRatio;
            s->age = 0;
            s->lag = s->oldLag = s->center + 0.5f * s->hop * (s->ratio - 1);
        } else if (s->age >= s->hop) {
            s->oldLag = s->lag;
            s->ratio = s->nextRatio;
            // Even at +12 st the earliest old head has ~14 ms of history,
            // enough for the entire 6 ms overlap at double speed.
            int target = (int)lrintf(s->center + 0.5f * s->hop * (s->ratio - 1));
            s->lag = find_lag(s, target);
            s->age = 0;
        }
        float y = at(s, s->lag);
        if (s->age < s->fade) {
            float x = at(s, s->oldLag);
            float t = s->age * s->ramp;
            y = x + (t * t * (3 - 2 * t)) * (y - x);
            s->oldLag += 1 - s->ratio;
        }
        s->lag += 1 - s->ratio;
        s->age++;
        s->blend = s->nextRatio == 1 ? fmaxf(0, s->blend - s->ramp)
                                     : fminf(1, s->blend + s->ramp);
        result += s->blend * (y - sample);
    }
    s->started = 1;
    s->cursor = (s->cursor + 1) & s->mask;
    return result;
}
