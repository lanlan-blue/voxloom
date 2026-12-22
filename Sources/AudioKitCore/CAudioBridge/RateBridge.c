// A single producer and a single consumer run on independent HAL clocks.
// The producer owns 'written', the consumer owns 'read'. Neither blocks.
#include "BridgeInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { CAPACITY = 65536, MASK = CAPACITY - 1, TAPS = 32, PHASES = 256 };
struct VLFifo {
    _Atomic uint64_t written, read;
    _Atomic UInt32 block;
    float samples[CAPACITY];
    float kernel[PHASES][TAPS];
    double rate, step, fraction, error;
    bool primed;
    float fade;
};

VLFifo *vl_fifo_create(double sourceRate, double sinkRate) {
    VLFifo *q = calloc(1, sizeof(*q));
    if (!q) return NULL;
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
    if (w - r + count > CAPACITY) return;  // Consumer trims the backlog on resume.
    size_t first = CAPACITY - (w & MASK);
    if (first > count) first = count;
    memcpy(q->samples + (w & MASK), samples, first * sizeof(float));
    memcpy(q->samples, samples + first, (count - first) * sizeof(float));
    atomic_store_explicit(&q->block, count, memory_order_relaxed);
    atomic_store_explicit(&q->written, w + count, memory_order_release);
}

void vl_fifo_read(VLFifo *q, float *samples, UInt32 count) {
    uint64_t r = atomic_load_explicit(&q->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&q->written, memory_order_acquire);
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
        for (int k = 0; k < TAPS; ++k) y += q->samples[(r + k) & MASK] * filter[k];
        q->fade = fminf(1, q->fade + 1.f / 64);
        samples[i] = y * q->fade;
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
