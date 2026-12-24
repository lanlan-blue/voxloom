#include "Pitch.h"
#include "Range.h"
#include "Filter.h"
#include <stdint.h>
#include <stdlib.h>

// A pair of variable-speed read heads. Every hop we splice in a new grain
// without changing the stream length. The splice is aligned to the waveform,
// not a fixed period. This is important on voiced consonants and low voices.
struct VLPitch {
    VLRange range;
    float pulseAge, pulseStep, leftDelay, rightDelay, speed, lastSpeed;
    float referenceHz, adapt, correction, trackingMix;
    double rate;
    int started;
    int hop, fade, radius, stride, age;
    float center, pitch, ratio, oldRatio, nextRatio, lag, oldLag, blend, ramp;
    float wobble, fast, slow, attack, sustain;
    float tail, level, previousLevel, body, bodyAttack, bend;
    double phase;
    VLEqualizer low[2], target[2];
    int smoothing, rampLength;
    VLHistory history[2];
    float smooth, smoothRate;
    uint32_t cursor, mask;
    float *alignment;
    float samples[];
};

void vl_pitch_prepare(VLPitch *s, float semitones, float wobble, float tail, float referenceHz, float adapt) {
    if (referenceHz != s->referenceHz || (adapt == 0) != (s->adapt == 0)) {
        vl_range_clear(&s->range);
        // Finish the current overlap even when switching roles.
        s->correction = 0;
    }
    int change = s->adapt != adapt;
    s->referenceHz = referenceHz;
    s->adapt = adapt;
    if (!change && s->pitch == semitones && wobble == s->wobble && tail == s->tail) return;
    s->pitch = semitones;
    s->wobble = wobble;
    if (wobble == 0) s->fast = s->slow = 0;
    s->tail = tail;
    if (tail == 0) s->level = s->previousLevel = s->body = s->bend = 0;
    s->nextRatio = exp2f(semitones / 12.0f);

    // Roll off frequencies which would fold over when reading faster.
    double fastest = exp2(fmin(12, semitones + 8 * adapt + 2.75 * wobble + 3.5 * fmax(0, tail)) / 12.0);
    // The pitch-synchronous path changes the read rate by at most 37%
    // of the shift. Do not attenuate the upper speech band unnecessarily.
    if (adapt) fastest = 1 + 0.37 * (fastest - 1);
    double edge = s->rate * 0.435 / fmax(1, fastest);
    s->target[0] = vl_filter(VL_LowPass, edge, s->rate, 0.541196);
    s->target[1] = vl_filter(VL_LowPass, edge, s->rate, 1.306563);
    if (s->started) {
        s->smoothing = s->rampLength;
    } else {
        s->low[0] = s->target[0];
        s->low[1] = s->target[1];
    }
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
    s->attack = vl_follow(0.009, rate);
    s->sustain = vl_follow(0.091, rate);
    s->bodyAttack = vl_follow(0.023, rate);
    s->smoothRate = vl_follow(1.0 / (VL_TAU * 2700.0), rate);
    s->rampLength = (int)lrint(rate * 0.002);
    s->pitch = -100;
    vl_range_init(&s->range, rate);
    vl_pitch_prepare(s, 0, 0, 0, 0, 0);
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

// Two slow contours and a lift at the start of a syllable. Set the speed
// per grain; tying this to host callbacks would change the sound with device
// buffer size. Crossfades still use the old head's instantaneous speed.
static float grain_ratio(VLPitch *s) {
    if (!s->wobble && !s->tail && !s->adapt) return s->nextRatio;
    if (s->adapt) {
        float goal = 0;
        if (s->range.center > 0) {
            float delta = 12 * log2f(s->referenceHz / s->range.center);
            goal = s->adapt * fminf(8, fmaxf(-8, delta));
        }
        // Establish a new talker's register quickly, then preserve intonation.
        float speed = s->range.count < 24 ? 0.11f : 0.025f;
        s->correction += fminf(0.38f, fmaxf(-0.38f, speed * (goal - s->correction)));
    }
    float pitch = s->pitch + s->correction;
    if (s->wobble) {
        double t = s->phase;
        s->phase += s->hop / s->rate;
        if (s->phase >= 10) s->phase -= 10;
        float contour = 1.12f * sin(t * VL_TAU * 1.7)
                        + 0.67f * sin(t * VL_TAU * 4.3 + 0.65);
        float lift = (s->fast - s->slow) / (s->fast + s->slow + 0.004f);
        pitch += s->wobble * (contour + 0.93f * lift);
    }
    if (s->tail) {
        // The input envelope is already ~27 ms ahead of the read heads.
        // Ignore small ripples on sustained vowels and noise near silence.
        // Rebase on a fresh onset even when it is much quieter than
        // the preceding vowel, then ease in and out over a few grains.
        if (s->level > 1.28f * s->previousLevel + 0.0005f)
            s->body = fminf(s->body, s->level);
        s->previousLevel = s->level;
        float fall = (0.82f * s->body - s->level) / (0.6f * s->body + 0.003f);
        float target = fminf(1, fmaxf(0, fall));
        s->bend += (target > s->bend ? 0.46f : 0.83f) * (target - s->bend);
        pitch += 3.5f * s->tail * s->bend;
    }
    return exp2f(fminf(12, fmaxf(-12, pitch)) / 12);
}

// Pitch-synchronous overlap-add. Share part of each shift with the
// resampler to prevent cancellation on large pitch excursions. Both
// heads follow the same 27 ms history, so fricatives can pass unpitched.
static float tracked_voice(VLPitch *s) {
    if (s->pulseAge >= s->pulseStep) {
        s->pulseAge -= s->pulseStep;
        s->leftDelay = s->pulseStep ? s->rightDelay : s->center;
        s->lastSpeed = s->speed;
        float period = s->range.period, ratio = s->ratio;
        // The read heads lag the analysis window. Bridge up to four
        // missed 6 ms estimates instead of snapping back mid-vowel.
        if (s->range.missing > 4 || period <= 0) {
            s->pulseStep = s->rate * 0.004;
            s->rightDelay = s->center;
            s->speed = 0;
        } else {
            // Align to the closest input period. Repetition or omission
            // of whole cycles keeps the average delay bounded.
            float step = fminf(s->rate * 0.016, period / ratio);
            float cycles = roundf((s->leftDelay - s->center + step) / period);
            s->pulseStep = step;
            s->rightDelay = s->leftDelay + step - cycles * period;
            float delta = ratio - 1;
            s->speed = delta * fminf(0.37f, 0.15f + fabsf(delta) * 0.55f);
        }
    }
    float wall = s->pulseAge++;
    float x = at(s, s->leftDelay - wall * s->lastSpeed);
    float y = at(s, s->rightDelay + (s->pulseStep - wall) * s->speed);
    float t = wall / s->pulseStep;
    return x + t*t*(3 - 2*t)*(y-x);
}

float vl_pitch_tick(VLPitch *s, float sample) {
    // Abrupt coefficient changes invalidate the transposed biquad histories
    // and print a click into the delay line. Keep unity DC gain throughout
    // a short ramp, even when a new preset interrupts a previous transition.
    if (s->smoothing) {
        float a = 1.f / s->smoothing--;
        for (int i = 0; i < 2; ++i) {
            VLEqualizer *f = &s->low[i];
            const VLEqualizer g = s->target[i];
            f->b0 += a * (g.b0 - f->b0);
            f->b1 = 2.f * f->b0;
            f->b2 = f->b0;
            f->a1 += a * (g.a1 - f->a1);
            f->a2 += a * (g.a2 - f->a2);
        }
    }
    float value = vl_filter_tick(s->low[0], &s->history[0], sample);
    value = vl_filter_tick(s->low[1], &s->history[1], value);
    s->samples[s->cursor] = value;
    s->smooth += s->smoothRate * (value - s->smooth);
    s->alignment[s->cursor] = s->smooth;

    // Keep the history warm on bypass, but avoid adding latency or changing
    // the frequency response of a neutral voice.
    float result = sample;
    if (s->adapt) vl_range_tick(&s->range, sample);
    int shifting = s->nextRatio != 1 || s->wobble > 0 || s->tail != 0 || s->adapt > 0;
    if (s->tail) {
        s->level += s->attack * (fabsf(s->smooth) - s->level);
        float k = s->level > s->body ? s->bodyAttack : s->sustain;
        s->body += k * (s->level - s->body);
    }
    if (s->wobble > 0) {
        s->fast += s->attack * (fabsf(sample) - s->fast);
        s->slow += s->sustain * (fabsf(sample) - s->slow);
    }
    if (shifting || s->blend > 0) {
        if (s->blend == 0) {
            // Start a wet stream fully wet. Crossfade only when enabling
            // pitch during a running stream, where a dry path already exists.
            if (!s->started) s->blend = 1;
            s->trackingMix = s->adapt > 0;
            s->pulseAge = s->pulseStep = s->speed = 0;
            s->ratio = s->oldRatio = grain_ratio(s);
            s->age = 0;
            s->lag = s->oldLag = s->center + 0.5f * s->hop * (s->ratio - 1);
        } else if (s->age >= s->hop) {
            s->oldLag = s->lag;
            s->oldRatio = s->ratio;
            s->ratio = grain_ratio(s);
            // Even at +12 st the earliest old head has ~14 ms of history,
            // enough for the entire 6 ms overlap at double speed.
            int target = (int)lrintf(s->center + 0.5f * s->hop * (s->ratio - 1));
            if (s->trackingMix < 1) s->lag = find_lag(s, target);
            else s->lag = s->center;
            s->age = 0;
        }
        // Crossfade between algorithms when the control crosses zero.
        // While tracking, keep a valid fallback lag for the next transition.
        float y = 0;
        if (s->trackingMix < 1) {
            y = at(s, s->lag);
            if (s->age < s->fade) {
                float x = at(s, s->oldLag);
                float t = s->age * s->ramp;
                y = x + (t * t * (3 - 2 * t)) * (y - x);
                s->oldLag += 1 - s->oldRatio;
            }
            s->lag += 1 - s->ratio;
        }
        if (s->trackingMix > 0 || s->adapt) {
            float voiced = tracked_voice(s);
            y = s->trackingMix == 1 ? voiced : y + s->trackingMix * (voiced - y);
            s->trackingMix = s->adapt ? fminf(1, s->trackingMix + s->ramp)
                                      : fmaxf(0, s->trackingMix - s->ramp);
        }
        s->age++;
        s->blend = !shifting ? fmaxf(0, s->blend - s->ramp)
                             : fminf(1, s->blend + s->ramp);
        result += s->blend * (y - sample);
    }
    s->started = 1;
    s->cursor = (s->cursor + 1) & s->mask;
    return result;
}

float vl_pitch_correction(const VLPitch *s) {
    return fminf(12, fmaxf(-12, s->pitch + s->correction)) - s->pitch;
}
