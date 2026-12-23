#include "Character.h"
#include "Filter.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Analyse only the vocal tract band. With the nearest integer decimator the
// internal rate is never over 19.5 kHz, so a 24 ms window fits in 512 slots.
enum { HISTORY = 512, ORDER = 22, BELLS = 22 };
typedef struct {
    int head, skip, countdown;
    float history[HISTORY], previous;
    double corr[ORDER + 1];
    VLHistory low[2];
} Analysis;

typedef struct {
    float s1, s2, gain, target;
} Resonator;

typedef struct {
    double omega;
    float a, b, c, weight;
} Center;

struct VLCharacter {
    Analysis lpc;
    int decimation, length, order, hop, bands, active, wasNasal, wasBreathy, wasRough;
    float preemphasis, adjust, window;
    VLEqualizer antialias[2];
    Center centers[BELLS];
    Resonator bells[BELLS];

    VLEqualizer nose[4], low, bass, air, airBody;
    VLHistory nasal[4], lows[2], octave, hiss, body;
    float fast, slow, energy, lowEnergy, rising, sign, noiseGain;
    uint32_t seed;
};

static const float width = 0.16f;

VLCharacter *vl_character_create(double rate) {
    VLCharacter *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->decimation = (int)floor(rate / 13000.0 + 0.5);
    double fs = rate / s->decimation;
    s->length = (int)lrint(fs * 0.024);
    s->hop = (int)lrint(fs * 0.004);
    s->order = (int)lrint(fs * 0.001) + 2;
    s->preemphasis = exp(-VL_TAU * 120 / fs);
    s->window = exp(-VL_TAU * 38 / fs);
    s->adjust = vl_follow(0.006, rate);
    s->antialias[0] = vl_filter(VL_LowPass, fs * 0.42, rate, 0.541196);
    s->antialias[1] = vl_filter(VL_LowPass, fs * 0.42, rate, 1.306563);

    for (int i = 0; i < BELLS; ++i) {
        double f = 285 * exp2(i / 5.0);
        if (f >= 0.385 * fs) break;
        Center *c = &s->centers[s->bands++];
        c->omega = VL_TAU * f / fs;
        double g = tan(0.5 * VL_TAU * f / rate);
        c->a = 1.0 / (1.0 + g * (g + width));
        c->b = g * c->a;
        c->c = g * c->b;
        // Leave the fundamental and sibilants mostly alone.
        c->weight = fmin(1, fmin((f - 225) / 205, (0.397 * fs - f) / (0.078 * fs)));
    }
    s->nose[0] = vl_filter(VL_BandPass, 310, rate, 2.6);
    s->nose[1] = vl_filter(VL_BandPass, 750, rate, 1.9);
    s->nose[2] = vl_filter(VL_BandPass, 1260, rate, 2.7);
    s->nose[3] = vl_filter(VL_BandPass, 2570, rate, 2.2);
    s->low = vl_filter(VL_LowPass, 292, rate, 0.707);
    s->bass = vl_filter(VL_LowPass, 192, rate, 0.79);
    s->air = vl_filter(VL_BandPass, fmin(4940, rate * 0.35), rate, 1.35);
    s->airBody = vl_filter(VL_BandPass, 1920, rate, 1.6);
    s->noiseGain = sqrt(rate / 48000);
    s->fast = vl_follow(0.002, rate);
    s->slow = vl_follow(0.013, rate);
    s->seed = 0x76d67bbdu;
    s->sign = 1;
    return s;
}

// Magnitude squared of the inverse prediction filter at angular frequency w.
// Evaluate A(z) by complex Horner recursion. It is used only to compute the
// EQ gains; the time-varying all-pole predictor never filters output audio.
static double power_at(const double *a, int n, double w) {
    double re = a[n], im = 0, c = cos(w), d = sin(w);
    while (n > 0) {
        double next = re * c - im * d + a[--n];
        im = re * d + im * c;
        re = next;
    }
    return re * re + im * im + 1e-10;
}

static void estimate(VLCharacter *s, float amount) {
    const double *r = s->lpc.corr;
    if (r[0] < 1e-10) {
        for (int i = 0; i < s->bands; ++i) s->bells[i].target = 0;
        return;
    }
    // Levinson-Durbin with a small diagonal load and bandwidth expansion.
    // This keeps narrow, pitched harmonics out of the envelope estimate.
    double a[ORDER + 1] = {1};
    double residual = 1.0003 * r[0];
    for (int n = 1; n <= s->order; ++n) {
        double sum = r[n];
        for (int i = 1; i < n; ++i) sum += a[i] * r[n - i];
        double k = fmax(-0.997, fmin(0.997, -sum / residual));
        for (int i = 1; i <= n / 2; ++i) {
            double left = a[i], right = a[n - i];
            a[i] = left + k * right;
            a[n - i] = right + k * left;
        }
        a[n] = k;
        residual *= 1 - k * k;
    }
    double factor = 1;
    for (int i = 1; i <= s->order; ++i) a[i] *= (factor *= s->window);

    // Shift the *envelope*, retaining the original excitation, phase
    // continuity and fundamental. Remove most mean gain to avoid level jumps.
    double inv = exp2(-amount / 12.0), mean = 0, total = 0;
    double gain[BELLS], weight[BELLS];
    for (int i = 0; i < s->bands; ++i) {
        double w = s->centers[i].omega;
        weight[i] = s->centers[i].weight * fmax(0, fmin(1, (0.42 - w * inv / VL_TAU) / 0.06));
        gain[i] = 0.5 * log(power_at(a, s->order, w) / power_at(a, s->order, w * inv));
        mean += gain[i] * weight[i];
        total += weight[i];
    }
    mean /= total;
    for (int i = 0; i < s->bands; ++i) {
        double shift = fmax(-1.58, fmin(1.34, (gain[i] - 0.82 * mean) * 1.97));
        // Adjacent bell responses overlap. Smaller positive gains compensate
        // for their wider skirts at high boost.
        double g = shift * weight[i] * (shift > 0 ? 0.52 : 0.82);
        s->bells[i].target = expm1(g) * width;
    }
}

static void analyse(VLCharacter *s, float x, float amount) {
    Analysis *d = &s->lpc;
    if (s->decimation > 1) {
        x = vl_filter_tick(s->antialias[0], &d->low[0], x);
        x = vl_filter_tick(s->antialias[1], &d->low[1], x);
    }
    if (++d->skip < s->decimation) return;
    d->skip = 0;
    float y = x - s->preemphasis * d->previous;
    d->previous = x;
    // Exact sliding-window autocorrelation with O(order) work per sample.
    int i = d->head, old = (i + HISTORY - s->length) % HISTORY;
    double removed = d->history[old];
    d->history[i] = y;
    for (int k = 0; k <= s->order; ++k)
        d->corr[k] += (double)y * d->history[(i + HISTORY - k) % HISTORY]
                      - removed * d->history[(old + k) % HISTORY];
    d->head = (i + 1) % HISTORY;
    if (++d->countdown == s->hop) {
        d->countdown = 0;
        estimate(s, amount);
    }
}

static float tract(VLCharacter *s, float x, float amount) {
    if (amount == 0) {
        if (s->active) {
            memset(&s->lpc, 0, sizeof(s->lpc));
            memset(s->bells, 0, sizeof(s->bells));
            s->active = 0;
        }
        return x;
    }
    s->active = 1;
    analyse(s, x, amount);
    // Trapezoidal state-variable sections with fixed, stable poles.
    // Only the parallel bandpass mix changes as vowels move.
    for (int i = 0; i < s->bands; ++i) {
        const Center c = s->centers[i];
        Resonator *f = &s->bells[i];
        float delta = x - f->s2;
        float bp = c.a * f->s1 + c.b * delta;
        float lp = f->s2 + c.b * f->s1 + c.c * delta;
        f->s1 = 2 * bp - f->s1;
        f->s2 = 2 * lp - f->s2;
        f->gain += s->adjust * (f->target - f->gain);
        x += bp * f->gain;
    }
    return x;
}

static float air(VLCharacter *s, float x) {
    float envelope = fabsf(x);
    s->energy += (envelope - s->energy) * (envelope > s->energy ? s->fast : s->slow);
    uint32_t bits = s->seed;
    bits ^= bits << 13;
    bits ^= bits >> 17;
    bits ^= bits << 5;
    s->seed = bits;
    float white = (float)(bits >> 8) * (1.f / 8388608) - 1;
    float noise = vl_filter_tick(s->air, &s->hiss, white)
                  + 0.75f * vl_filter_tick(s->airBody, &s->body, white);
    return 0.88f * s->energy * s->noiseGain * noise;
}

static float gravel(VLCharacter *s, float x) {
    // Divide voiced cycles by two. Adaptive hysteresis avoids generating
    // full-strength octave pops from a tiny zero crossing or unvoiced hiss.
    float low = vl_filter_tick(s->low, &s->lows[0], x);
    low = vl_filter_tick(s->low, &s->lows[1], low);
    float amp = fabsf(low);
    s->lowEnergy += (amp - s->lowEnergy) * (amp > s->lowEnergy ? s->fast : s->slow);
    float threshold = 0.39f * s->lowEnergy + 1e-6f;
    if (low < -threshold) s->rising = 1;
    if (s->rising && low > threshold) {
        s->sign = -s->sign;
        s->rising = 0;
    }
    float octave = vl_filter_tick(s->bass, &s->octave, s->sign * s->lowEnergy);
    float pulse = octave / (s->lowEnergy + 0.002f);
    return 0.73f * octave + 0.46f * x * fmaxf(-1, fminf(1, pulse));
}

float vl_character_tick(VLCharacter *s, float x, const VLParams *p) {
    x = tract(s, x, p->formant);
    if (p->nasal > 0) {
        s->wasNasal = 1;
        float low = vl_filter_tick(s->nose[0], &s->nasal[0], x);
        float notch = vl_filter_tick(s->nose[1], &s->nasal[1], x);
        float mid = vl_filter_tick(s->nose[2], &s->nasal[2], x);
        float top = vl_filter_tick(s->nose[3], &s->nasal[3], x);
        x += p->nasal * (0.54f * low - 0.62f * notch + 1.25f * mid + 0.67f * top - 0.17f * x);
    } else if (s->wasNasal) {
        memset(s->nasal, 0, sizeof(s->nasal));
        s->wasNasal = 0;
    }
    if (p->growl > 0) {
        s->wasRough = 1;
        x += p->growl * gravel(s, x);
    } else if (s->wasRough) {
        memset(s->lows, 0, sizeof(s->lows));
        s->octave = (VLHistory){0};
        s->lowEnergy = s->rising = 0;
        s->sign = 1;
        s->wasRough = 0;
    }
    if (p->breath > 0) {
        s->wasBreathy = 1;
        x += p->breath * (air(s, x) - 0.24f * x);
    } else if (s->wasBreathy) {
        s->hiss = s->body = (VLHistory){0};
        s->energy = 0;
        s->wasBreathy = 0;
    }
    return x;
}
