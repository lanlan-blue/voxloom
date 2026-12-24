#ifndef VL_AUDIO_BRIDGE_H
#define VL_AUDIO_BRIDGE_H

#include <CoreAudio/CoreAudio.h>
#include <VoxDSP.h>
#include <stdbool.h>

typedef struct VLStream VLStream;

// A rate of zero disables that destination. Control calls must be serialized.
// Destroy also stops all hardware, flushes recordings and releases the DSP.
VLStream *vl_stream_create(double sourceRate, double mainRate, double monitorRate, VLParams params);
OSStatus vl_stream_start(VLStream *stream, AudioDeviceID input, AudioDeviceID main, AudioDeviceID monitor);
void vl_stream_destroy(VLStream *stream);
OSStatus vl_stream_health(VLStream *stream);
void vl_stream_update(VLStream *stream, VLParams params);
void vl_stream_trigger(VLStream *stream, int index);
void vl_stream_levels(VLStream *stream, float *input, float *output);
OSStatus vl_stream_record(VLStream *stream, CFURLRef url);
OSStatus vl_stream_finish(VLStream *stream);

// Optional full-duplex fixed-block exchange for a single off-thread model.
// Install before starting hardware. The worker owns one reference until it
// releases the port. Destroying the stream stops the port without waiting
// for an in-flight inference to finish. No function below waits for data.
typedef struct VLPort VLPort;
VLPort *vl_stream_attach_processor(VLStream *stream, UInt32 frames, double timeoutSeconds);
void vl_port_release(VLPort *port);
void vl_port_cancel(VLPort *port);
bool vl_port_running(VLPort *port);
bool vl_port_timed_out(VLPort *port);
double vl_port_latency(VLPort *port);
// Worker only. On a successful receive, return the same number of frames
// exactly once before receiving another block. Both buffers are caller-owned.
bool vl_port_receive(VLPort *port, float *input, UInt32 frames);
bool vl_port_submit(VLPort *port, const float *output, UInt32 frames);

// Realtime entry points, also used for offline testing without HAL devices.
// One producer, one consumer per destination. Do not use alongside start().
void vl_stream_push(VLStream *stream, const float *input, UInt32 count);
void vl_stream_pull(VLStream *stream, unsigned destination, float *output, UInt32 count);

#endif
