// The microphone callback owns the audio clock. A second, non-realtime
// thread exchanges complete blocks with it. Each SPSC ring transfers slot
// ownership by release/acquire, including the original capture timestamp.
#include "BridgeInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { SLOTS = 8, RUNNING = 0, STOPPED, EXPIRED };

typedef struct {
    _Atomic uint64_t read, written;
    uint64_t start[SLOTS];
    float *samples;
} Queue;

struct VLPort {
    Queue dry, wet;
    _Atomic unsigned owners, state;
    _Atomic uint64_t clock;
    _Atomic UInt32 delay;
    UInt32 size, jitter, lead, fadeSize;
    double rate;
    uint64_t timeout, maxAge;
    // Worker-owned block stamp. The worker never touches VLStream.
    uint64_t origin;
    bool busy;
    // Capture callback only
    float *partial;
    UInt32 collected, consumed, wait, fade;
    uint64_t discardBefore, silence;
    bool playing;
    float storage[];
};

VLPort *vl_stream_attach_processor(VLStream *s, UInt32 frames, double timeoutSeconds) {
    if (!s || s->port || s->source.unit || frames == 0 || frames > s->source.rate ||
        !isfinite(timeoutSeconds) || timeoutSeconds <= frames / s->source.rate ||
        timeoutSeconds > 600) return NULL;
    VLPort *p = calloc(1, sizeof(*p) + (2 * SLOTS + 1) * frames * sizeof(float));
    if (!p) return NULL;
    p->owners = 2; // stream and worker
    p->size = frames;
    p->rate = s->source.rate;
    p->jitter = (UInt32)ceil(fmin(p->rate * .014, fmax(p->rate * .002, frames * .25)));
    p->lead = (UInt32)ceil(fmin(p->rate * .040, frames));
    p->fadeSize = (UInt32)ceil(p->rate * .001);
    p->maxAge = 3 * frames + (uint64_t)ceil(p->rate * .030);
    p->timeout = (uint64_t)ceil(p->rate * timeoutSeconds);
    p->dry.samples = p->storage;
    p->wet.samples = p->dry.samples + SLOTS * frames;
    p->partial = p->wet.samples + SLOTS * frames;
    s->port = p;
    return p;
}

void vl_port_release(VLPort *p) {
    if (atomic_fetch_sub(&p->owners, 1) == 1) free(p);
}

void vl_port_cancel(VLPort *p) {
    unsigned state = RUNNING;
    atomic_compare_exchange_strong(&p->state, &state, STOPPED);
}

bool vl_port_running(VLPort *p) { return atomic_load(&p->state) == RUNNING; }
bool vl_port_timed_out(VLPort *p) { return atomic_load(&p->state) == EXPIRED; }
double vl_port_latency(VLPort *p) { return atomic_load(&p->delay) / p->rate; }

// Never overwrite memory potentially in use by the reader.
static bool offer(Queue *q, const float *data, UInt32 frames, uint64_t stamp) {
    uint64_t w = atomic_load_explicit(&q->written, memory_order_relaxed);
    if (w - atomic_load_explicit(&q->read, memory_order_acquire) >= SLOTS) return false;
    size_t slot = w % SLOTS;
    memcpy(q->samples + slot * frames, data, frames * sizeof(float));
    q->start[slot] = stamp;
    atomic_store_explicit(&q->written, w + 1, memory_order_release);
    return true;
}

bool vl_port_receive(VLPort *p, float *input, UInt32 frames) {
    if (!input || frames != p->size || p->busy || !vl_port_running(p)) return false;
    Queue *q = &p->dry;
    uint64_t r = atomic_load_explicit(&q->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&q->written, memory_order_acquire);
    if (r == w) return false;
    // Recover from a stall at the live edge rather than replaying old speech.
    if (w - r > 2) r = w - 1;
    size_t slot = r % SLOTS;
    p->origin = q->start[slot];
    p->busy = atomic_load(&p->clock) - p->origin <= p->maxAge;
    if (p->busy) memcpy(input, q->samples + slot * frames, frames * sizeof(float));
    atomic_store_explicit(&q->read, r + 1, memory_order_release);
    return p->busy;
}

bool vl_port_submit(VLPort *p, const float *output, UInt32 frames) {
    if (!p->busy || !vl_port_running(p)) return false;
    if (!output || frames != p->size) { vl_port_cancel(p); return false; }
    p->busy = false;
    if (atomic_load(&p->clock) - p->origin > p->maxAge) return true;
    // If the capture callback stalled, the queue may be full. It will expire
    // the obsolete slots itself. Only the consumer may change its read cursor.
    offer(&p->wet, output, frames, p->origin);
    return true;
}

static void capture(VLPort *p, const float *in, UInt32 n, uint64_t start) {
    UInt32 i = 0;
    while (i < n) {
        UInt32 m = p->size - p->collected;
        if (m > n - i) m = n - i;
        if (in) memcpy(p->partial + p->collected, in + i, m * sizeof(float));
        else memset(p->partial + p->collected, 0, m * sizeof(float));
        i += m;
        p->collected += m;
        if (p->collected == p->size) {
            offer(&p->dry, p->partial, p->size, start + i - p->size);
            p->collected = 0;
        }
    }
}

static void render(VLPort *p, float *out, UInt32 n, uint64_t start) {
    Queue *q = &p->wet;
    uint64_t r = atomic_load_explicit(&q->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&q->written, memory_order_acquire);
    UInt32 i = 0;
    while (i < n && r != w) {
        size_t slot = r % SLOTS;
        uint64_t stamp = q->start[slot];
        if (stamp < p->discardBefore || start + i > stamp + p->consumed + p->maxAge) {
            p->playing = false;
            p->consumed = 0;
            ++r;
            continue;
        }
        if (!p->playing) {
            // Encoder warm-up can return silence almost immediately. Do not
            // mistake that for the steady-state inference cost. Reserve a
            // single block (at most 40 ms), or a little more if already late.
            uint64_t earliest = stamp + p->size + p->lead;
            p->wait = p->jitter;
            if (start + i + p->wait < earliest)
                p->wait = (UInt32)(earliest - start - i);
            p->fade = 0;
            p->playing = true;
        }
        if (p->wait) {
            UInt32 skip = p->wait < n - i ? p->wait : n - i;
            p->wait -= skip;
            i += skip;
            if (i == n) break;
        }
        UInt32 m = p->size - p->consumed;
        if (m > n - i) m = n - i;
        atomic_store(&p->delay, (UInt32)(start + i - stamp - p->consumed));
        memcpy(out + i, q->samples + slot * p->size + p->consumed, m * sizeof(float));
        for (UInt32 j = 0; j < m && p->fade < p->fadeSize; ++j)
            out[i + j] *= (float)++p->fade / p->fadeSize;
        p->consumed += m;
        i += m;
        p->silence = 0;
        if (p->consumed == p->size) {
            p->consumed = 0;
            ++r;
        }
    }
    if (i < n) {
        if (p->playing) {
            for (UInt32 j = 0; j < p->fadeSize && j < i; ++j)
                out[i - 1 - j] *= (float)j / p->fadeSize;
        }
        p->playing = false;
        p->silence += n - i;
        if (p->silence >= p->timeout) {
            unsigned state = RUNNING;
            atomic_compare_exchange_strong(&p->state, &state, EXPIRED);
        }
    }
    atomic_store_explicit(&q->read, r, memory_order_release);
}

void vl_port_exchange(VLPort *p, const float *input, float *out, UInt32 n, bool muted) {
    memset(out, 0, n * sizeof(float));
    if (!vl_port_running(p)) return;
    uint64_t start = atomic_load(&p->clock);
    // Consume only replies that predate this callback, even on fast workers.
    if (muted) {
        p->discardBefore = start + n;
        p->playing = false;
        p->silence = 0;
    } else {
        render(p, out, n, start);
    }
    atomic_store(&p->clock, start + n);
    capture(p, muted ? NULL : input, n, start);
}
