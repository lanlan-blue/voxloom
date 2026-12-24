// Wall-clock smoke test: the real streaming model and packaged cable, with
// file/synthetic mic input and private clients instead of system audio devices.
#include "CAudioBridge.h"
#include "CVoiceAI.h"
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum {
    MIC = 480, MON = 441, BLOCK = 4 * MIC,   // 10 ms endpoints, 40 ms model
    SPEECH = 800, CANCEL = SPEECH + 100, TOTAL = CANCEL + 40
};

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static CFURLRef fileURL(const char *path, bool directory) {
    return CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), directory);
}

static AudioServerPlugInDriverRef driver;
static AudioObjectID device, streams[2];
#define OK(method, ...) assert((*driver)->method(driver, __VA_ARGS__) == noErr)
static AudioObjectID object(AudioObjectID parent, UInt32 selector, UInt32 scope) {
    AudioObjectPropertyAddress address = {selector, scope, kAudioObjectPropertyElementMain};
    AudioObjectID child = 0;
    UInt32 size;
    OK(GetPropertyData, parent, 0, &address, 0, NULL, sizeof(child), &size, &child);
    assert(size == sizeof(child) && child);
    return child;
}

static void loopback(int tick, const float *source, float *dest) {
    float stereo[MIC * 2], reply[MIC * 2] = {0};
    for (int i = 0; i < MIC; ++i) stereo[2*i] = stereo[2*i+1] = source[i];
    for (int step = 0; step < 2; ++step) {
        AudioServerPlugInIOCycleInfo cycle = {.mNominalIOBufferFrameSize = MIC};
        cycle.mInputTime.mSampleTime = (tick - (step ? 0 : 2)) * MIC;
        cycle.mOutputTime.mSampleTime = cycle.mInputTime.mSampleTime + 2 * MIC;
        UInt32 op = step ? kAudioServerPlugInIOOperationReadInput : kAudioServerPlugInIOOperationWriteMix;
        UInt32 client = 11 + step;
        OK(BeginIOOperation, device, client, op, MIC, &cycle);
        OK(DoIOOperation, device, streams[step], client, op, MIC, &cycle, step ? reply : stereo, NULL);
        OK(EndIOOperation, device, client, op, MIC, &cycle);
    }
    assert(memcmp(stereo, reply, sizeof(stereo)) == 0);
    for (int i = 0; i < MIC; ++i) dest[i] = reply[2*i];
}

static void load(const char *path, float *buffer, size_t count) {
    FILE *file = fopen(path, "rb");
    if (!file || fread(buffer, sizeof(float), count, file) != count) {
        fprintf(stderr, "Missing or short fixture. Need %zu float32 samples.\n", count);
        exit(2);
    }
    fclose(file);
    for (size_t i = 0; i < count; ++i) assert(isfinite(buffer[i]));
}

static float mic[SPEECH * 160], vector[256];
static void fixtures(const char *dry, const char *speaker) {
    // Deterministic numerical excitation for checkouts without recordings.
    // The synthetic case tests transport, not character resemblance.
    if (dry) load(dry, mic, SPEECH * 160);
    else {
        uint32_t state = 47;
        float low = 0;
        for (int i = 0; i < SPEECH * 160; ++i) {
            state = state * 1664525u + 1013904223u;
            low = .95f * low + .05f * (float)((double)state / UINT32_MAX - .5);
            float pulse = (i % 107) < 12 ? .25f : -.032f;
            bool active = (i / 1370) % 7 < 4 && (i / 3251) % 5;
            mic[i] = active ? pulse + low : 0;
        }
    }
    if (speaker) load(speaker, vector, 256);
    else for (int i = 0; i < 256; ++i) vector[i] = sin(i * 9.17) * .18;
}

typedef struct {
    VLPort *port;
    VLNeural *model;
    int count;
    double times[TOTAL / 4 + 1], converted[TOTAL];
    char error[512];
} Worker;

static double rms(const float *x, int n);

static void *infer(void *context) {
    Worker *w = context;
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    float input[BLOCK], output[BLOCK];
    while (vl_port_running(w->port)) {
        if (!vl_port_receive(w->port, input, BLOCK)) {
            usleep(1000);
            continue;
        }
        double start = now();
        if (!vlai_process(w->model, input, output, w->error)) {
            vl_port_cancel(w->port);
            break;
        }
        assert(4 * w->count < CANCEL);
        w->times[w->count] = (now() - start) * 1000;
        for (int j = 0; j < 4; ++j)
            w->converted[4 * w->count + j] = rms(output + j * MIC, MIC);
        w->count++;
        if (!vl_port_submit(w->port, output, BLOCK)) break;
    }
    return NULL;
}

static double rms(const float *x, int n) {
    double e = 0;
    for (int i = 0; i < n; ++i) {
        assert(isfinite(x[i]) && fabsf(x[i]) <= 1.f);
        e += x[i] * x[i];
    }
    return sqrt(e / n);
}

static double correlation(const double *raw, const double *converted, int n, int lag) {
    double a = 0, b = 0, aa = 0, bb = 0, ab = 0;
    for (int i = 0; i < n; ++i) {
        double x = raw[i], y = converted[i + lag];
        a += x; b += y; aa += x*x; bb += y*y; ab += x*y;
    }
    return (n*ab - a*b) / sqrt(fmax(1e-22, (n*aa - a*a) * (n*bb - b*b)));
}

static int compare(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static void verifyRecording(CFURLRef url, double *recorded, int warmup) {
    ExtAudioFileRef file = NULL;
    assert(ExtAudioFileOpenURL(url, &file) == noErr);
    AudioStreamBasicDescription format = {.mSampleRate = 48000, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked, .mBytesPerPacket = sizeof(float),
        .mFramesPerPacket = 1, .mBytesPerFrame = sizeof(float), .mChannelsPerFrame = 1, .mBitsPerChannel = 32};
    assert(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(format), &format) == noErr);
    float buf[MIC];
    for (int t = 0; t <= TOTAL; ++t) {
        UInt32 count = MIC;
        AudioBufferList list = {1, {{1, sizeof(buf), buf}}};
        assert(ExtAudioFileRead(file, &count, &list) == noErr);
        assert(count == (t == TOTAL ? 0 : MIC));
        if (t == TOTAL) break;
        recorded[t] = rms(buf, MIC);
        if (t < warmup || t >= CANCEL) assert(recorded[t] < 0.0001);
    }
    assert(ExtAudioFileDispose(file) == noErr);
}

static void test(const char *runtime, const char *models, CFURLRef recording) {
    Worker w = {0};
    double start = now();
    const char *mode = getenv("VOXLOOM_MODE");
    int chunk = mode ? atoi(mode) : 40;
    assert(chunk == 40 || chunk == 120);
    w.model = vlai_open_mode(runtime, models, BLOCK, vector, chunk, w.error);
    printf("Preset %d ms | ", chunk);
    if (!w.model) { fprintf(stderr, "%s\n", w.error); exit(1); }
    double loadMs = 1000 * (now() - start);
    int warmup = vlai_delay(w.model) / MIC;
    // Bypass local effects so all outputs represent only the neural path.
    VLParams patch = {.mix = 0, .gain = 1};
    VLStream *s = vl_stream_create(48000, 48000, 44100, patch);
    assert(s);
    w.port = vl_stream_attach_processor(s, BLOCK, 3);
    assert(w.port && vl_stream_record(s, recording) == noErr);
    pthread_t thread;
    assert(pthread_create(&thread, NULL, infer, &w) == 0);

    double original[TOTAL], cable[TOTAL], headphones[TOTAL], recorded[TOTAL], latencies[TOTAL];
    int measured = 0;
    start = now();
    for (int t = 0; t < TOTAL; ++t) {
        double remain = start + .01 * t - now();
        if (remain > 0) usleep((useconds_t)(remain * 1e6));
        // Simulate a model failure. Continue speaking loudly into the mic.
        if (t == CANCEL) {
            assert(vl_port_running(w.port));
            vl_port_cancel(w.port);
        }
        float input[MIC], send[MIC], reply[MIC], monitor[MON];
        for (int i = 0; i < MIC; ++i) {
            int k = t * 160 + i / 3;
            float x = t < SPEECH ? mic[k] : 0;
            float y = k + 1 < SPEECH * 160 ? mic[k+1] : 0;
            input[i] = t >= CANCEL ? .4f : x + (y - x) * ((i % 3) / 3.f);
            if (t == 0) input[i] = .25f; // canary during model warm-up
        }
        vl_stream_push(s, input, MIC);
        vl_stream_pull(s, 0, send, MIC);
        vl_stream_pull(s, 1, monitor, MON);
        loopback(t, send, reply);
        original[t] = rms(input, MIC);
        cable[t] = rms(reply, MIC);
        headphones[t] = rms(monitor, MON);
        if (t < warmup || t >= CANCEL + 8) assert(cable[t] == 0 && headphones[t] == 0);
        if (t >= 100 && t < CANCEL) latencies[measured++] = vl_port_latency(w.port) * 1000;
    }
    assert(pthread_join(thread, NULL) == 0);
    if (w.error[0]) { fprintf(stderr, "%s\n", w.error); exit(1); }
    assert(vl_stream_health(s) == noErr && vl_stream_finish(s) == noErr);
    vl_stream_destroy(s);
    vl_port_release(w.port);
    verifyRecording(recording, recorded, warmup);

    // The two output device clocks should carry the same envelope. The WAV
    // has no output FIFO. Allow for the latter's short lookahead.
    double mon = correlation(cable, headphones, CANCEL, 0), wav = -1, score = -1;
    int lag = 0;
    for (int i = 0; i <= 6; ++i) wav = fmax(wav, correlation(recorded, cable, CANCEL - 6, i));
    for (int i = 0; i <= 100; ++i) {
        double r = correlation(original, cable, SPEECH, i);
        if (r > score) { score = r; lag = i; }
    }
    // Compare the actual model output with the recording, even if the
    // converted voice sounds similar to its source. Never infer a pass
    // solely because there was non-silent data at all three destinations.
    double model = -1;
    for (int i = 0; i <= 30; ++i)
        model = fmax(model, correlation(w.converted, recorded, CANCEL - 30, i));
    assert(mon > .90 && wav > .90 && model > .70 && w.count > 20 && measured > 0);
    qsort(w.times, w.count, sizeof(double), compare);
    qsort(latencies, measured, sizeof(double), compare);
    double sum = 0;
    for (int i = 0; i < w.count; ++i) sum += w.times[i];
    printf("MeanVC2 load %.0f ms | %d x 40 ms blocks | inference mean %.2f, p95 %.2f, max %.2f ms\n",
           loadMs, w.count, sum / w.count, w.times[w.count*95/100], w.times[w.count-1]);
    printf("Model lookahead %.1f ms | bridge p50 %.1f, p95 %.1f ms | mic to cable envelope lag ~%d ms (r=%.3f)\n",
           vlai_delay(w.model)/48., latencies[measured/2], latencies[measured*95/100], lag*10, score);
    printf("PASS  48 kHz cable %d stereo frames bit-exact | monitor r=%.4f | WAV r=%.4f"
           " | model to WAV r=%.4f | warm-up and failure silence\n", TOTAL * MIC, mon, wav, model);
    vlai_close(w.model);
}

int main(int argc, char **argv) {
    assert(argc >= 5 && argc <= 7);
    fixtures(argc > 5 ? argv[5] : NULL, argc > 6 ? argv[6] : NULL);
    CFURLRef url = fileURL(argv[1], true), recording = fileURL(argv[4], false);
    CFPlugInRef bundle = CFPlugInCreate(NULL, url);
    assert(bundle);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, bundle);
    assert(factories && CFArrayGetCount(factories) == 1);
    driver = CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    assert(driver && *driver);
    const AudioServerPlugInHostInterface host = {0};
    OK(Initialize, &host);
    device = object(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal);
    streams[0] = object(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
    streams[1] = object(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
    OK(StartIO, device, 11);
    OK(StartIO, device, 12);
    test(argv[2], argv[3], recording);
    OK(StopIO, device, 12);
    OK(StopIO, device, 11);
    (*driver)->Release(driver);
    CFRelease(factories);
    CFRelease(bundle);
    CFRelease(url);
    CFRelease(recording);
    return 0;
}
