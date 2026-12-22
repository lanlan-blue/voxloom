#include "BridgeInternal.h"
#include <math.h>
#include <string.h>

static OSStatus capture(void *context, AudioUnitRenderActionFlags *flags,
                        const AudioTimeStamp *timestamp, UInt32 bus,
                        UInt32 frames, AudioBufferList *unused) {
    VLStream *s = context;
    (void)bus;
    (void)unused;
    if (!frames) return noErr;
    if (frames > VL_MAX_BLOCK) {
        s->source.error = kAudioUnitErr_TooManyFramesToProcess;
        return s->source.error;
    }
    AudioBufferList list = {1, {{1, frames * sizeof(float), s->source.scratch}}};
    OSStatus status = AudioUnitRender(s->source.unit, flags, timestamp, 1, frames, &list);
    if (status) {
        s->source.error = status;
        return status;
    }
    vl_stream_push(s, list.mBuffers[0].mData, frames);
    return noErr;
}

static OSStatus playback(void *context, AudioUnitRenderActionFlags *flags,
                         const AudioTimeStamp *timestamp, UInt32 bus,
                         UInt32 frames, AudioBufferList *output) {
    VLEndpoint *sink = context;
    (void)timestamp;
    (void)bus;
    if (!frames) return noErr;
    if (!output || !output->mNumberBuffers || frames > VL_MAX_BLOCK) {
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
        sink->error = kAudioUnitErr_TooManyFramesToProcess;
        return sink->error;
    }
    vl_fifo_read(sink->fifo, sink->scratch, frames);
    for (UInt32 b = 0; b < output->mNumberBuffers; ++b) {
        AudioBuffer *buffer = &output->mBuffers[b];
        if (buffer->mNumberChannels != 1 ||
            (buffer->mData && buffer->mDataByteSize < frames * sizeof(float))) {
            *flags |= kAudioUnitRenderAction_OutputIsSilence;
            sink->error = kAudioUnitErr_FormatNotSupported;
            return sink->error;
        }
        buffer->mDataByteSize = frames * sizeof(float);
        if (!buffer->mData) buffer->mData = sink->scratch;
        else if (buffer->mData != sink->scratch) {
            memcpy(buffer->mData, sink->scratch, buffer->mDataByteSize);
        }
    }
    return noErr;
}

#define CHECK(call) do { OSStatus result = (call); if (result) return result; } while (0)

// One AUHAL per endpoint. Never set global input/output, sample rate,
// hardware volume, or the device buffer size on behalf of other clients.
static OSStatus configure(VLEndpoint *endpoint, AudioDeviceID device, VLStream *source) {
    bool input = source != NULL;
    AudioComponentDescription description = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple
    };
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (!component) return kAudioUnitErr_FailedInitialization;
    CHECK(AudioComponentInstanceNew(component, &endpoint->unit));
    AudioUnit unit = endpoint->unit;
    if (input) {
        UInt32 on = 1, off = 0;
        CHECK(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                   kAudioUnitScope_Input, 1, &on, sizeof(on)));
        CHECK(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                   kAudioUnitScope_Output, 0, &off, sizeof(off)));
    }
    CHECK(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                               kAudioUnitScope_Global, 0, &device, sizeof(device)));

    UInt32 bus = input ? 1 : 0;
    AudioStreamBasicDescription hardware = {0};
    UInt32 size = sizeof(hardware);
    CHECK(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                               input ? kAudioUnitScope_Input : kAudioUnitScope_Output,
                               bus, &hardware, &size));
    if (!hardware.mChannelsPerFrame || fabs(hardware.mSampleRate - endpoint->rate) > .5) {
        return kAudioUnitErr_FormatNotSupported;
    }

    // Capture the first mic channel, mirror the resulting mono signal to
    // the first one or two channels of the selected sink.
    AudioStreamBasicDescription client = {
        .mSampleRate = hardware.mSampleRate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        .mBytesPerPacket = sizeof(float),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(float),
        .mChannelsPerFrame = input || hardware.mChannelsPerFrame == 1 ? 1 : 2,
        .mBitsPerChannel = 32
    };
    CHECK(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                               input ? kAudioUnitScope_Output : kAudioUnitScope_Input,
                               bus, &client, sizeof(client)));
    if (input && hardware.mChannelsPerFrame > 1) {
        SInt32 channel = 0;
        CHECK(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_ChannelMap,
                                   kAudioUnitScope_Output, 1, &channel, sizeof(channel)));
    }

    AURenderCallbackStruct callback = {
        .inputProc = input ? capture : playback,
        .inputProcRefCon = input ? (void *)source : (void *)endpoint
    };
    CHECK(AudioUnitSetProperty(unit, input ? kAudioOutputUnitProperty_SetInputCallback
                                          : kAudioUnitProperty_SetRenderCallback,
                               input ? kAudioUnitScope_Global : kAudioUnitScope_Input,
                               0, &callback, sizeof(callback)));
    return AudioUnitInitialize(unit);
}

OSStatus vl_stream_start(VLStream *s, AudioDeviceID input, AudioDeviceID main, AudioDeviceID monitor) {
    if (!input || input == main || (main && main == monitor) || s->source.unit ||
        (!!main != !!s->sinks[VL_MAIN].fifo) ||
        (!!monitor != !!s->sinks[VL_MONITOR].fifo)) return kAudio_ParamError;
    CHECK(configure(&s->source, input, s));
    if (main) CHECK(configure(&s->sinks[VL_MAIN], main, NULL));
    if (monitor) CHECK(configure(&s->sinks[VL_MONITOR], monitor, NULL));

    for (int i = 0; i < VL_SINKS; ++i) {
        if (s->sinks[i].unit) CHECK(AudioOutputUnitStart(s->sinks[i].unit));
    }
    return AudioOutputUnitStart(s->source.unit);
}

static void dispose_unit(VLEndpoint *endpoint) {
    if (!endpoint->unit) return;
    AudioOutputUnitStop(endpoint->unit);
    AudioUnitUninitialize(endpoint->unit);
    AudioComponentInstanceDispose(endpoint->unit);
    endpoint->unit = NULL;
}

void vl_stop_devices(VLStream *s) {
    dispose_unit(&s->source);
    for (int i = 0; i < VL_SINKS; ++i) dispose_unit(&s->sinks[i]);
}
