#include "Range.h"
#include <string.h>

void vl_range_init(VLRange *r, double rate) {
    // A requested 8–768 kHz yields 1–128 samples per analysis step.
    r->divisor = (int)floor(rate / 6000.0 + 0.5);
    r->rate = rate / r->divisor;
    r->lag = (int)ceil(r->rate / 65);
    r->size = (int)lrint(r->rate * 0.036);
    r->hop = (int)lrint(r->rate * 0.006);
    r->high = vl_filter(VL_HighPass, 70, rate, 0.707);
    r->low = vl_filter(VL_LowPass, 1450, rate, 0.707);
    vl_range_clear(r);
}

void vl_range_clear(VLRange *r) {
    r->lp = r->hp = (VLHistory){0};
    r->skip = r->head = r->cursor = r->count = r->missing = r->parity = 0;
    r->until = r->size;
    r->period = r->center = r->peak = r->confidence = 0;
    memset(r->history, 0, sizeof(r->history));
}

// YIN cumulative mean normalized difference, first confident dip. Look
// backwards from the newest samples to avoid following the end of a vowel
// into the next consonant. Level alone cannot distinguish speech from air.
static float estimate(VLRange *r) {
    const float *x = r->history + r->head + r->lag;
    int n = r->size - r->lag;
    float energy = 0;
    for (int j = 0; j < n; ++j) energy += x[j] * x[j];
    r->peak = fmaxf(energy, r->peak * 0.967f);
    if (energy < fmaxf(1.6e-7f * n, r->peak * 0.004f)) return 0;
    float sum = 0, left = 1, middle = 1;
    for (int lag = 1; lag <= r->lag; ++lag) {
        float diff = 0;
        for (int j = 0; j < n; ++j) {
            float d = x[j] - x[j - lag];
            diff += d * d;
        }
        sum += diff;
        float right = sum > 1e-12f ? lag * diff / sum : 1;
        if (lag - 1 >= r->rate / 590 && middle < 0.23f && middle <= right && middle < left) {
            float sub = (left - right) / fmaxf(1e-8f, 2 * (left - 2 * middle + right));
            r->confidence = 1 - middle;
            return lag - 1 + sub;
        }
        left = middle;
        middle = right;
    }
    return 0;
}

void vl_range_tick(VLRange *r, float x) {
    float band = vl_filter_tick(r->high, &r->hp, x);
    band = vl_filter_tick(r->low, &r->lp, band);
    if (++r->skip != r->divisor) return;
    r->skip = 0;
    r->history[r->head] = r->history[r->head + r->size] = band;
    if (++r->head == r->size) r->head = 0;
    if (--r->until) return;
    r->until = r->hop;

    float period = estimate(r);
    r->parity ^= 1;
    if (period == 0) {
        r->confidence = 0;
        if (r->missing < 500 && ++r->missing == 500) {
            r->count = r->cursor = 0;
            r->center = 0;
        }
        return;
    }
    r->period = period * r->divisor;
    r->missing = 0;
    if (!r->parity) return;
    // Median of about one second of *voiced* frames. A short silence,
    // an octave error or a single emphatic syllable must not retune a call.
    int capacity = sizeof(r->voiced) / sizeof(*r->voiced);
    r->voiced[r->cursor] = r->rate / period;
    if (++r->cursor == capacity) r->cursor = 0;
    if (r->count < capacity) ++r->count;
    if (r->count < 5) return;
    float sorted[81];
    for (int i = 0; i < r->count; ++i) {
        int j = i;
        while (j > 0 && sorted[j-1] > r->voiced[i]) {
            sorted[j] = sorted[j-1];
            --j;
        }
        sorted[j] = r->voiced[i];
    }
    r->center = sorted[r->count / 2];
}
