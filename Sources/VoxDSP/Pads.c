#include "Pads.h"
#include "Filter.h"

// All pads are synthesized. Use seconds rather than a fixed sample count
// so both the music and its envelopes translate across device rates.
static float wave(double cycles) {
    return (float)sin(VL_TAU * cycles);
}

static float attack(double t) {
    return fmin(1, t * 400);
}

static float chime(double t) {
    static const double notes[] = {1046.5, 1318.5, 1568};
    float sum = 0;
    for (int i = 0; i < 3; ++i) {
        double u = t - i * 0.095;
        if (u < 0) break;
        double phase = notes[i] * u;
        float decay = exp(-4.8 * u);
        sum += 0.18f * attack(u) * decay *
               (wave(phase) + 0.34f * decay * wave(2.15 * phase));
    }
    return sum;
}

static float level_up(double t) {
    static const double notes[] = {523.25, 659.25, 784, 1046.5, 1318.5, 1568};
    int i = (int)fmin(5, floor(t / 0.073));
    double u = t - i * 0.073;
    double phase = u * notes[i];
    double env = i == 5 ? exp(-12 * u) : fmin(1, (0.073 - u) * 250);
    return 0.24 * attack(u) * env * (wave(phase) + 0.28 * wave(3 * phase));
}

static float laser(double t) {
    float sum = 0;
    for (int i = 0; i < 3; ++i) {
        double u = t - i * 0.092;
        if (u < 0) break;
        double phase = 96 * u + 150 * (1 - exp(-12 * u));
        sum += 0.36 * attack(u) * exp(-8 * u - 1.12 * i) * wave(phase + 0.24 * wave(53 * u));
    }
    return sum;
}

static float rimshot(VLPads *p, double t) {
    p->noise ^= p->noise << 13;
    p->noise ^= p->noise >> 17;
    p->noise ^= p->noise << 5;
    float noise = (p->noise >> 8) * (1.0f / 8388608) - 1;
    float metal = noise - p->previousNoise;
    p->previousNoise = noise;
    double u = t < 0.13 ? t : (t < 0.32 ? t - 0.13 : t - 0.32);
    float drum = wave(100 * u + 2.2 * (1 - exp(-75 * u)));
    float body = 0.38 * exp(-28 * u) * drum;
    if (t < 0.32) return body + 0.12 * exp(-75 * u) * noise;
    return body + 0.17 * exp(-19 * u) * noise + 0.16 * exp(-6.8 * u) * metal;
}

static float bubbles(double t) {
    static const double times[] = {0, 0.105, 0.185, 0.31, 0.395};
    static const double pitch[] = {415, 630, 515, 750, 985};
    float sum = 0;
    for (int i = 0; i < 5; ++i) {
        double u = t - times[i];
        if (u < 0) break;
        if (u < 0.16)
            sum += 0.37 * attack(u) * exp(-47 * u) * wave(pitch[i] * u * (1 + 10 * u));
    }
    return sum;
}

static float womp(double t) {
    static const double notes[] = {293.66, 277.18, 261.63, 233.08};
    int i = (int)fmin(3, floor(t / 0.21));
    double u = t - i * 0.21;
    double phase = notes[i] * u - (i == 3 ? 57 * u * u : 34 * u * u);
    phase += (i == 3 ? 0.12 : 0.04) * wave(5 * u);
    float env = fmin(1, 36 * u) * fmin(1, ((i == 3 ? 0.64 : 0.19) - u) * 13);
    return 0.2f * fmaxf(0, env) * (wave(phase) + 0.65f * wave(2 * phase) + 0.31f * wave(3 * phase));
}

void vl_pad_trigger(VLPads *p, int index) {
    if (index < 0 || index > 5) return;
    p->active |= 1u << index;
    p->age[index] = 0;
    if (index == 3) {
        p->noise = 0x725e39a1;
        p->previousNoise = 0;
    }
}

float vl_pad_tick(VLPads *p) {
    static const double duration[] = {1.46, 0.94, 0.94, 1.35, 0.56, 1.28};
    float result = 0;
    for (int i = 0; i < 6; ++i) {
        if (!(p->active & (1u << i))) continue;
        double t = p->age[i]++ * p->secondsPerSample;
        if (t >= duration[i]) {
            p->active &= ~(1u << i);
            continue;
        }
        float y;
        switch (i) {
            case 0: y = chime(t); break;
            case 1: y = level_up(t); break;
            case 2: y = laser(t); break;
            case 3: y = rimshot(p, t); break;
            case 4: y = bubbles(t); break;
            default: y = womp(t); break;
        }
        result += y * fmin(1, 80 * (duration[i] - t));
    }
    return result;
}
