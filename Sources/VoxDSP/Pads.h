#ifndef VL_PADS_H
#define VL_PADS_H

#include <stdint.h>

typedef struct {
    unsigned active;
    uint32_t age[6];
    uint32_t noise;
    float previousNoise;
    double secondsPerSample;
} VLPads;

void vl_pad_trigger(VLPads *pads, int index);
float vl_pad_tick(VLPads *pads);

#endif
