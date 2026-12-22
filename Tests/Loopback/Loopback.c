// Exercise the packaged CFPlugIn under a private host. A synthetic tone
// replaces the input AUHAL, so this needs neither TCC access nor speakers.
#include "CAudioBridge.h"
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static AudioServerPlugInDriverRef driver;
static AudioObjectID device, inputStream, outputStream;
#define OK(method, ...) assert((*driver)->method(driver, __VA_ARGS__) == noErr)

static AudioObjectID child(AudioObjectID object, UInt32 selector, UInt32 scope) {
    AudioObjectPropertyAddress property = {selector, scope, kAudioObjectPropertyElementMain};
    AudioObjectID id;
    UInt32 bytes;
    OK(GetPropertyData, object, 0, &property, 0, NULL, sizeof(id), &bytes, &id);
    assert(bytes == sizeof(id) && id != kAudioObjectUnknown);
    return id;
}

static void transfer(bool write, double position, UInt32 frames, float *samples) {
    AudioServerPlugInIOCycleInfo cycle = {.mNominalIOBufferFrameSize = frames};
    cycle.mInputTime.mSampleTime = position - (write ? 2 * frames : 0);
    cycle.mOutputTime.mSampleTime = cycle.mInputTime.mSampleTime + 2 * frames;
    UInt32 client = write ? 22 : 11;
    UInt32 operation = write ? kAudioServerPlugInIOOperationWriteMix
                             : kAudioServerPlugInIOOperationReadInput;
    AudioObjectID stream = write ? outputStream : inputStream;
    OK(BeginIOOperation, device, client, operation, frames, &cycle);
    OK(DoIOOperation, device, stream, client, operation, frames, &cycle, samples, NULL);
    OK(EndIOOperation, device, client, operation, frames, &cycle);
}

typedef struct { float previous; int crossings; } Meter;

static void observe(Meter *meter, float sample) {
    assert(isfinite(sample));
    if (sample > 0 && meter->previous <= 0) meter->crossings++;
    meter->previous = sample;
}

static void exercise(void) {
    OK(StartIO, device, 11);
    OK(StartIO, device, 22);
    VLParams params = {.pitch = 12, .gain = 1, .mix = 1};
    VLStream *s = vl_stream_create(44100, 48000, 44100, params);
    assert(s);
    float voice[441], cable[480], monitor[441], stereo[960], readback[960];
    Meter mainMeter = {0}, monitorMeter = {0};
    // 300 x 10 ms spans two complete turns of the driver's 65536-frame ring.
    for (int step = 0; step < 300; ++step) {
        for (int i = 0; i < 441; ++i) {
            voice[i] = .3 * sin(2 * M_PI * 220 * (441 * step + i) / 44100.);
        }
        vl_stream_push(s, voice, 441);
        vl_stream_pull(s, 0, cable, 480);
        vl_stream_pull(s, 1, monitor, 441);
        for (int i = 0; i < 480; ++i) stereo[2 * i] = stereo[2 * i + 1] = cable[i];

        // A call client can read the same interval in different block sizes.
        transfer(true, 480 * step, 480, stereo);
        transfer(false, 480 * step, 96, readback);
        transfer(false, 480 * step + 96, 384, readback + 192);
        assert(memcmp(stereo, readback, sizeof(stereo)) == 0);

        // Let both clock bridges prime, then estimate pitch for two seconds.
        if (step < 100) continue;
        for (int i = 0; i < 480; ++i) observe(&mainMeter, readback[2 * i]);
        for (int i = 0; i < 441; ++i) observe(&monitorMeter, monitor[i]);
    }
    assert(abs(mainMeter.crossings - 880) < 6 && abs(monitorMeter.crossings - 880) < 6);
    assert(vl_stream_health(s) == noErr);
    vl_stream_destroy(s);
    OK(StopIO, device, 11);
    OK(StopIO, device, 22);
    printf("PASS  220 Hz +12 st | 48 kHz cable %.1f Hz | 44.1 kHz monitor %.1f Hz"
           " | 144000 stereo frames identical\n", mainMeter.crossings * .5, monitorMeter.crossings * .5);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (UInt8 *)argv[1], strlen(argv[1]), true);
    CFPlugInRef bundle = CFPlugInCreate(NULL, url);
    assert(bundle);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, bundle);
    assert(factories && CFArrayGetCount(factories) == 1);
    CFUUIDRef factory = CFArrayGetValueAtIndex(factories, 0);
    driver = CFPlugInInstanceCreate(NULL, factory, kAudioServerPlugInTypeUUID);
    assert(driver && *driver);
    const AudioServerPlugInHostInterface host = {0};
    OK(Initialize, &host);
    device = child(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal);
    inputStream = child(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
    outputStream = child(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
    exercise();
    (*driver)->Release(driver);
    CFRelease(factories);
    CFRelease(bundle);
    CFRelease(url);
    return 0;
}
