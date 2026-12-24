#include "BridgeInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { SLOT_READY = 4 };

static bool valid_rate(double rate) { return rate >= 8000 && rate <= 192000; }

VLStream *vl_stream_create(double sourceRate, double mainRate, double monitorRate, VLParams params) {
    if (!valid_rate(sourceRate) || (mainRate && !valid_rate(mainRate)) ||
        (monitorRate && !valid_rate(monitorRate))) return NULL;

    VLStream *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->source.rate = sourceRate;
    s->dsp = vl_create(sourceRate);
    if (!s->dsp) { free(s); return NULL; }
    s->params[0] = params;
    s->reader = 0;
    s->writer = 1;
    s->middle = 2;
    s->sinks[VL_MAIN].rate = mainRate;
    s->sinks[VL_MONITOR].rate = monitorRate;
    for (int i = 0; i < VL_SINKS; ++i) {
        VLEndpoint *endpoint = &s->sinks[i];
        if (!endpoint->rate) continue;
        endpoint->fifo = vl_fifo_create(sourceRate, endpoint->rate);
        if (!endpoint->fifo) {
            vl_stream_destroy(s);
            return NULL;
        }
    }
    return s;
}

void vl_stream_destroy(VLStream *s) {
    if (!s) return;
    vl_stop_devices(s);
    if (s->port) {
        vl_port_cancel(s->port);
        vl_port_release(s->port);
    }
    vl_stream_finish(s);
    vl_destroy(s->dsp);
    for (int i = 0; i < VL_SINKS; ++i) free(s->sinks[i].fifo);
    free(s);
}

OSStatus vl_stream_health(VLStream *s) {
    if (s->source.error) return s->source.error;
    for (int i = 0; i < VL_SINKS; ++i) {
        if (s->sinks[i].error) return s->sinks[i].error;
    }
    return s->recordError;
}

void vl_stream_update(VLStream *s, VLParams params) {
    s->params[s->writer] = params;
    s->writer = atomic_exchange(&s->middle, s->writer | SLOT_READY) & ~SLOT_READY;
}

void vl_stream_trigger(VLStream *s, int index) {
    if (index >= 0 && index < 6) atomic_fetch_or(&s->triggers, 1u << index);
}

void vl_stream_levels(VLStream *s, float *input, float *output) {
    *input = s->inPeak;
    *output = s->outPeak;
}

static void save_block(VLStream *s, UInt32 count) {
    // Mark the reader before loading the pointer so finish() can safely
    // detach and dispose the file. Only the control thread ever waits.
    s->writing = true;
    ExtAudioFileRef recorder = s->recorder;
    if (recorder && !s->recordError) {
        AudioBufferList list = {1, {{1, count * sizeof(float), s->processed}}};
        s->recordError = ExtAudioFileWriteAsync(recorder, count, &list);
    }
    s->writing = false;
}

void vl_stream_push(VLStream *s, const float *input, UInt32 count) {
    if (atomic_load(&s->middle) & SLOT_READY) {
        s->reader = atomic_exchange(&s->middle, s->reader) & ~SLOT_READY;
    }
    unsigned bits = atomic_exchange(&s->triggers, 0);
    for (int i = 0; i < 6; ++i) {
        if (bits & (1u << i)) vl_trigger(s->dsp, i);
    }
    while (count) {
        UInt32 n = count > VL_MAX_BLOCK ? VL_MAX_BLOCK : count;
        VLParams patch = s->params[s->reader];
        const float *source = input;
        if (s->port) {
            // No dry fallback. Mix/bypass is relative to the converted voice.
            bool muted = !isfinite(patch.gain) || patch.gain <= 0;
            vl_port_exchange(s->port, input, s->processed, n, muted);
            // A failed session must also silence pending pitch/reverb tails.
            if (!vl_port_running(s->port)) patch.gain = 0;
            source = s->processed;
        }
        vl_process(s->dsp, source, s->processed, (int)n, patch);
        float decay = expf(-6.f * n / s->source.rate);
        float inPeak = s->inPeak * decay, outPeak = s->outPeak * decay;
        for (UInt32 i = 0; i < n; ++i) {
            if (input) inPeak = fmaxf(inPeak, fabsf(input[i]));
            outPeak = fmaxf(outPeak, fabsf(s->processed[i]));
        }
        s->inPeak = inPeak;
        s->outPeak = outPeak;
        for (int i = 0; i < VL_SINKS; ++i) {
            if (s->sinks[i].fifo) vl_fifo_write(s->sinks[i].fifo, s->processed, n);
        }
        save_block(s, n);
        count -= n;
        if (input) input += n;
    }
}

void vl_stream_pull(VLStream *s, unsigned destination, float *output, UInt32 count) {
    if (destination < VL_SINKS && s->sinks[destination].fifo) {
        vl_fifo_read(s->sinks[destination].fifo, output, count);
    } else {
        memset(output, 0, count * sizeof(float));
    }
}

OSStatus vl_stream_record(VLStream *s, CFURLRef url) {
    if (s->recorder || !url) return kAudio_ParamError;
    AudioStreamBasicDescription fileFormat = {
        .mSampleRate = s->source.rate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 2,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = 2,
        .mChannelsPerFrame = 1,
        .mBitsPerChannel = 16
    };
    ExtAudioFileRef file = NULL;
    OSStatus status = ExtAudioFileCreateWithURL(url, kAudioFileWAVEType, &fileFormat,
                                                NULL, kAudioFileFlags_EraseFile, &file);
    if (status) return status;
    AudioStreamBasicDescription client = fileFormat;
    client.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
    client.mBitsPerChannel = 32;
    client.mBytesPerPacket = client.mBytesPerFrame = sizeof(float);
    status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                     sizeof(client), &client);
    // Allocate the async writer outside the render callback.
    if (!status) status = ExtAudioFileWriteAsync(file, 0, NULL);
    if (status) {
        ExtAudioFileDispose(file);
        return status;
    }
    s->recordError = noErr;
    s->recorder = file;
    return noErr;
}

OSStatus vl_stream_finish(VLStream *s) {
    ExtAudioFileRef file = atomic_exchange(&s->recorder, NULL);
    if (!file) return noErr;
    while (s->writing) usleep(100);
    OSStatus pending = atomic_exchange(&s->recordError, noErr);
    OSStatus close = ExtAudioFileDispose(file);
    return pending ? pending : close;
}
