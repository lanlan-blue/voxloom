// A single producer and a single consumer run on independent HAL clocks.
// The producer owns 'written', the consumer owns 'read'. Neither blocks.
#include "BridgeInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { TAPS = 32, PHASES = 256 };
struct VLFifo {
    _Atomic uint64_t written, read;
    _Atomic UInt32 block;
    _Atomic bool overflow;
    size_t capacity, mask;
    float kernel[PHASES][TAPS];
    double rate, step, fraction, error;
    bool primed;
    float fade;
    float samples[];
};

VLFifo *vl_fifo_create(double sourceRate, double sinkRate) {
    // Prime even at the largest callback and a 192 kHz -> 8 kHz ratio.
    size_t capacity = 65536;
    while (capacity < VL_MAX_BLOCK * (sourceRate / sinkRate + 2) + TAPS) capacity *= 2;
    VLFifo *q = calloc(1, sizeof(*q) + capacity * sizeof(float));
    if (!q) return NULL;
    q->capacity = capacity;
    q->mask = capacity - 1;
    q->rate = sourceRate;
    q->step = sourceRate / sinkRate;

    // Polyphase windowed sinc, normalized for unity DC gain. Narrow the
    // passband when decimating so upper harmonics do not fold into speech.
    double cutoff = 0.94 * fmin(1.0, sinkRate / sourceRate);
    for (int p = 0; p < PHASES; ++p) {
        double sum = 0;
        for (int k = 0; k < TAPS; ++k) {
            double x = k - (TAPS / 2 - 1) - (double)p / PHASES;
            double sinc = x == 0 ? cutoff : sin(M_PI * x * cutoff) / (M_PI * x);
            double window = .5 * (1 + cos(2 * M_PI * x / TAPS));
            q->kernel[p][k] = sinc * window;
            sum += q->kernel[p][k];
        }
        for (int k = 0; k < TAPS; ++k) q->kernel[p][k] /= sum;
    }
    return q;
}

void vl_fifo_write(VLFifo *q, const float *samples, UInt32 count) {
    uint64_t w = atomic_load_explicit(&q->written, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&q->read, memory_order_acquire);
    if (w - r + count > q->capacity) {
        atomic_store(&q->overflow, true);
        return;
    }
    size_t first = q->capacity - (w & q->mask);
    if (first > count) first = count;
    memcpy(q->samples + (w & q->mask), samples, first * sizeof(float));
    memcpy(q->samples, samples + first, (count - first) * sizeof(float));
    atomic_store_explicit(&q->block, count, memory_order_relaxed);
    atomic_store_explicit(&q->written, w + count, memory_order_release);
}

void vl_fifo_read(VLFifo *q, float *samples, UInt32 count) {
    uint64_t r = atomic_load_explicit(&q->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&q->written, memory_order_acquire);
    if (atomic_exchange(&q->overflow, false)) {
        // Do not replay stale mic audio after a long device stall or sleep.
        atomic_store_explicit(&q->read, w, memory_order_release);
        q->primed = false;
        memset(samples, 0, count * sizeof(float));
        return;
    }
    UInt32 block = atomic_load_explicit(&q->block, memory_order_relaxed);
    double request = count * q->step;
    // Leave one input block beyond the output callback plus filter lookahead.
    double target = fmax(.012 * q->rate, request + block) + TAPS;
    if (w - r > 3 * target) {
        r = w - (uint64_t)ceil(target);
        q->primed = false;
    }
    if (!q->primed) {
        memset(samples, 0, count * sizeof(float));
        if (w - r < target) return;
        q->fraction = q->error = q->fade = 0;
        q->primed = true;
    }

    // Correct slow drift only. Smooth callback jitter over half a second.
    double error = ((w - r) - target) / target;
    q->error += fmin(1, 2 * request / q->rate) * (error - q->error);
    double step = q->step * (1 + fmax(-.003, fmin(.003, .006 * q->error)));

    UInt32 i = 0;
    for (; i < count && w - r >= TAPS; ++i) {
        const float *filter = q->kernel[(int)(q->fraction * PHASES)];
        float y = 0;
        for (int k = 0; k < TAPS; ++k) y += q->samples[(r + k) & q->mask] * filter[k];
        q->fade = fminf(1, q->fade + 1.f / 64);
        // Sinc interpolation can overshoot even limited input samples.
        // Round only the last 0.35 dB at the device boundary.
        y *= q->fade;
        float excess = fabsf(y) - 0.96f;
        samples[i] = excess > 0 ? copysignf(0.96f + 0.04f * excess / (0.04f + excess), y) : y;
        q->fraction += step;
        unsigned consumed = (unsigned)q->fraction;
        q->fraction -= consumed;
        r += consumed;
    }
    if (i < count) {
        // A genuine dropout. Fade out the tail and rebuffer before resuming.
        for (UInt32 j = 0; j < 64 && j < i; ++j) samples[i - j - 1] *= j / 64.f;
        memset(samples + i, 0, (count - i) * sizeof(float));
        q->primed = false;
    }
    atomic_store_explicit(&q->read, r, memory_order_release);
}
