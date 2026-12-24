#ifndef VL_RANGE_H
#define VL_RANGE_H

#include "Filter.h"

// At the nearest integer decimation factor the analysis rate is below 9 kHz.
// Duplicate the ring so the analysis window is always contiguous.
typedef struct {
    VLEqualizer low, high;
    VLHistory lp, hp;
    int divisor, skip, head, hop, until, size, lag;
    float rate, history[2 * 336];
    float voiced[81], center, period, peak, confidence;
    int count, cursor, missing, parity;
} VLRange;

void vl_range_init(VLRange *r, double rate);
void vl_range_clear(VLRange *r);
void vl_range_tick(VLRange *r, float x);

#endif
