#ifndef VL_FILTER_H
#define VL_FILTER_H

#include <math.h>

#define VL_TAU 6.28318530717958647692

typedef struct {
    float b0, b1, b2, a1, a2;
} VLEqualizer;

typedef struct {
    float z1, z2;
} VLHistory;

typedef enum { VL_LowPass, VL_HighPass, VL_BandPass } VLFilter;

static inline VLEqualizer vl_filter(VLFilter type, double hz, double rate, double q) {
    const double w = VL_TAU * hz / rate;
    const double c = cos(w);
    const double alpha = sin(w) / (2.0 * q);
    const double scale = 1.0 / (1.0 + alpha);
    double b0, b1, b2;
    if (type == VL_LowPass) {
        b0 = b2 = 0.5 * (1.0 - c);
        b1 = 2.0 * b0;
    } else if (type == VL_HighPass) {
        b0 = b2 = 0.5 * (1.0 + c);
        b1 = -2.0 * b0;
    } else {
        b0 = alpha;
        b1 = 0;
        b2 = -alpha;
    }
    return (VLEqualizer){b0 * scale, b1 * scale, b2 * scale,
                         -2.0 * c * scale, (1.0 - alpha) * scale};
}

static inline float vl_filter_tick(VLEqualizer f, VLHistory *h, float x) {
    float y = f.b0 * x + h->z1;
    h->z1 = f.b1 * x - f.a1 * y + h->z2;
    h->z2 = f.b2 * x - f.a2 * y;
    return y;
}

// Fraction of the remaining distance covered in one sample.
static inline float vl_follow(double seconds, double rate) {
    return -expm1(-1.0 / (seconds * rate));
}

#endif
