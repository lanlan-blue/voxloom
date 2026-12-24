#ifndef VL_BRIDGE_INTERNAL_H
#define VL_BRIDGE_INTERNAL_H

#include "CAudioBridge.h"
#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>

enum { VL_MAX_BLOCK = 8192, VL_MAIN = 0, VL_MONITOR = 1, VL_SINKS = 2 };

typedef struct VLFifo VLFifo;
VLFifo *vl_fifo_create(double sourceRate, double sinkRate);
void vl_fifo_write(VLFifo *q, const float *samples, UInt32 count);
void vl_fifo_read(VLFifo *q, float *samples, UInt32 count);

typedef struct {
    AudioUnit unit;
    double rate;
    VLFifo *fifo;
    float scratch[VL_MAX_BLOCK];
    _Atomic OSStatus error;
} VLEndpoint;

struct VLStream {
    VLEndpoint source, sinks[VL_SINKS];
    VLProcessor *dsp;
    VLPort *port;
    float processed[VL_MAX_BLOCK];

    // Each thread owns one slot and swaps with the atomic middle slot.
    VLParams params[3];
    unsigned writer, reader;
    _Atomic unsigned middle, triggers;
    _Atomic float inPeak, outPeak;

    _Atomic ExtAudioFileRef recorder;
    _Atomic bool writing;
    _Atomic OSStatus recordError;
};

void vl_port_exchange(VLPort *port, const float *input, float *output, UInt32 frames, bool muted);
void vl_stop_devices(VLStream *stream);

#endif
