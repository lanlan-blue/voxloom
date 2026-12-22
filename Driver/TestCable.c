// Integration test for the compiled bundle. Emulate the driver host in this
// process, without connecting to system audio services or accessing devices.
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

enum {
    plugin = kAudioObjectPlugInObject,
    global = kAudioObjectPropertyScopeGlobal,
    input = kAudioObjectPropertyScopeInput,
    output = kAudioObjectPropertyScopeOutput,
    readOp = kAudioServerPlugInIOOperationReadInput,
    writeOp = kAudioServerPlugInIOOperationWriteMix
};

static AudioServerPlugInDriverRef driver;
static AudioObjectID device, reader, writer;
static UInt32 notifications;
#define CALL(method, ...) ((*driver)->method(driver, __VA_ARGS__))
#define OK(method, ...) assert(CALL(method, __VA_ARGS__) == noErr)

static OSStatus notification(AudioServerPlugInHostRef host, AudioObjectID id,
                             UInt32 count, const AudioObjectPropertyAddress *addresses) {
    assert(count == 1 && addresses->mSelector == kAudioStreamPropertyIsActive);
    assert(id == reader || id == writer);
    notifications++;
    return noErr;
}

static const AudioServerPlugInHostInterface mock = {.PropertiesChanged = notification};

static void query(AudioObjectID id, UInt32 selector, UInt32 scope, UInt32 bytes, void *value) {
    AudioObjectPropertyAddress address = {selector, scope, kAudioObjectPropertyElementMain};
    assert(CALL(HasProperty, id, 0, &address));
    UInt32 size = 0, used = 0;
    OK(GetPropertyDataSize, id, 0, &address, 0, NULL, &size);
    assert(size == bytes);
    OK(GetPropertyData, id, 0, &address, 0, NULL, bytes, &used, value);
    assert(used == bytes);
}

static UInt32 word(AudioObjectID id, UInt32 selector, UInt32 scope) {
    UInt32 result = 0;
    query(id, selector, scope, sizeof(result), &result);
    return result;
}

static void checkProperties(void) {
    assert(word(plugin, kAudioObjectPropertyClass, global) == kAudioPlugInClassID);
    device = word(plugin, kAudioPlugInPropertyDeviceList, global);
    assert(device == word(plugin, kAudioObjectPropertyOwnedObjects, global));
    assert(word(device, kAudioObjectPropertyOwner, global) == plugin);
    assert(word(device, kAudioObjectPropertyClass, global) == kAudioDeviceClassID);

    CFStringRef uid;
    query(device, kAudioDevicePropertyDeviceUID, global, sizeof(uid), &uid);
    assert(CFEqual(uid, CFSTR("io.github.lanlan-blue.voxloom.cable")));
    AudioObjectPropertyAddress translate = {kAudioPlugInPropertyTranslateUIDToDevice, global, 0};
    UInt32 found, written;
    OK(GetPropertyData, plugin, 0, &translate, sizeof(uid), &uid, sizeof(found), &written, &found);
    assert(written == sizeof(found) && found == device);
    CFRelease(uid);
    uid = CFSTR("io.test.device");
    OK(GetPropertyData, plugin, 0, &translate, sizeof(uid), &uid, sizeof(found), &written, &found);
    assert(found == kAudioObjectUnknown);
    assert(CALL(GetPropertyData, plugin, 0, &translate, 0, NULL, 4, &written, &found)
           == kAudioHardwareBadPropertySizeError);

    assert(word(device, kAudioDevicePropertyTransportType, global) == kAudioDeviceTransportTypeVirtual);
    assert(word(device, kAudioDevicePropertyDeviceIsAlive, global));
    assert(!word(device, kAudioDevicePropertyDeviceIsRunning, global));
    assert(!word(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, output));
    assert(!word(device, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, output));
    assert(word(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, input));
    Float64 rate;
    query(device, kAudioDevicePropertyNominalSampleRate, global, sizeof(rate), &rate);
    assert(rate == 48000);
    AudioObjectPropertyAddress sampleRate = {kAudioDevicePropertyNominalSampleRate, global, 0};
    assert(CALL(GetPropertyData, device, 0, &sampleRate, 0, NULL, 4, &written, &rate)
           == kAudioHardwareBadPropertySizeError);
    assert(!CALL(HasProperty, 9999, 0, &sampleRate));
    assert(CALL(SetPropertyData, device, 0, &sampleRate, 0, NULL, sizeof(rate), &rate)
           == kAudioHardwareIllegalOperationError);

    reader = word(device, kAudioDevicePropertyStreams, input);
    writer = word(device, kAudioDevicePropertyStreams, output);
    assert(reader != writer);
    AudioObjectID streams[2];
    query(device, kAudioDevicePropertyStreams, global, sizeof(streams), streams);
    assert(streams[0] == reader && streams[1] == writer);
    AudioClassID type = kAudioControlClassID;
    AudioObjectPropertyAddress owned = {kAudioObjectPropertyOwnedObjects, global, 0};
    OK(GetPropertyDataSize, device, 0, &owned, sizeof(type), &type, &written);
    assert(written == 0);
    type = kAudioStreamClassID;
    OK(GetPropertyDataSize, device, 0, &owned, sizeof(type), &type, &written);
    assert(written == sizeof(streams));
    for (int i = 0; i < 2; i++) {
        AudioObjectID stream = streams[i];
        assert(word(stream, kAudioObjectPropertyOwner, global) == device);
        assert(word(stream, kAudioStreamPropertyDirection, global) == (stream == reader));
        assert(word(stream, kAudioStreamPropertyIsActive, global));
        AudioStreamBasicDescription fmt;
        AudioStreamRangedDescription available;
        query(stream, kAudioStreamPropertyVirtualFormat, global, sizeof(fmt), &fmt);
        query(stream, kAudioStreamPropertyAvailablePhysicalFormats, global, sizeof(available), &available);
        assert(memcmp(&fmt, &available.mFormat, sizeof(fmt)) == 0);
        assert(fmt.mSampleRate == rate && fmt.mChannelsPerFrame == 2 && fmt.mBytesPerFrame == 8);
        assert(fmt.mFormatFlags == kAudioFormatFlagsNativeFloatPacked);
    }
}

static void enable(AudioObjectID stream, UInt32 value) {
    AudioObjectPropertyAddress active = {kAudioStreamPropertyIsActive, global, 0};
    Boolean writable = false;
    OK(IsPropertySettable, stream, 0, &active, &writable);
    assert(writable);
    OK(SetPropertyData, stream, 0, &active, 0, NULL, sizeof(value), &value);
    assert(word(stream, kAudioStreamPropertyIsActive, global) == value);
}

static UInt64 checkClock(void) {
    UInt32 period = word(device, kAudioDevicePropertyZeroTimeStampPeriod, global);
    assert(period >= 10923 && period <= 48000);
    Float64 first, last;
    UInt64 start, end, seed, nextSeed;
    OK(GetZeroTimeStamp, device, 11, &first, &start, &seed);
    usleep((useconds_t)(1e6 * period / 48000 + 25000));
    OK(GetZeroTimeStamp, device, 11, &last, &end, &nextSeed);
    assert(last > first && fmod(last - first, period) == 0);
    assert(end > start && end <= mach_absolute_time() && seed == nextSeed);
    mach_timebase_info_data_t timebase;
    assert(mach_timebase_info(&timebase) == KERN_SUCCESS);
    double elapsed = (end - start) * 1e-9 * timebase.numer / timebase.denom;
    assert(fabs(elapsed * 48000 - (last - first)) < 0.001);
    return seed;
}

static void transfer(UInt32 op, double position, UInt32 frames, float *data) {
    AudioServerPlugInIOCycleInfo info = {.mNominalIOBufferFrameSize = frames};
    info.mInputTime.mSampleTime = position - (op == writeOp ? 2 * frames : 0);
    info.mOutputTime.mSampleTime = info.mInputTime.mSampleTime + 2 * frames;
    UInt32 client = op == readOp ? 11 : 22;
    UInt32 stream = op == readOp ? reader : writer;
    OK(BeginIOOperation, device, client, op, frames, &info);
    OK(DoIOOperation, device, stream, client, op, frames, &info, data, NULL);
    OK(EndIOOperation, device, client, op, frames, &info);
}

static void silent(double time, UInt32 frames) {
    float buf[1024];
    assert(frames <= 512);
    memset(buf, 0xAE, sizeof(buf));
    transfer(readOp, time, frames, buf);
    for (unsigned i = 0; i < frames * 2; ++i) assert(buf[i] == 0);
}

// Write and read separate parts of the timeline concurrently. Leave room
// for at most 64 pending blocks so that the writer cannot lap the reader.
enum { blockSize = 257, blocks = 1024 };
static _Atomic unsigned produced, consumed;

static void *producer(void *unused) {
    float data[blockSize * 2];
    for (unsigned i = 0; i < blocks; ++i) {
        while (i >= atomic_load(&consumed) + 64) sched_yield();
        for (unsigned j = 0; j < blockSize * 2; ++j)
            data[j] = (float)(i * blockSize * 2 + j) / (1 << 20);
        transfer(writeOp, i * blockSize, blockSize, data);
        atomic_store(&produced, i + 1);
    }
    return NULL;
}

static void concurrentIO(void) {
    pthread_t thread;
    assert(pthread_create(&thread, NULL, producer, NULL) == 0);
    float data[blockSize * 2];
    for (unsigned i = 0; i < blocks; ++i) {
        while (atomic_load(&produced) <= i) sched_yield();
        transfer(readOp, i * blockSize, blockSize, data);
        for (unsigned j = 0; j < blockSize * 2; ++j)
            assert(data[j] == (float)(i * blockSize * 2 + j) / (1 << 20));
        atomic_store(&consumed, i + 1);
    }
    assert(pthread_join(thread, NULL) == 0);
}

static void checkAudio(void) {
    Boolean supported, inPlace;
    OK(WillDoIOOperation, device, 11, readOp, &supported, &inPlace);
    assert(supported && inPlace);
    OK(WillDoIOOperation, device, 22, writeOp, &supported, &inPlace);
    assert(supported && inPlace);
    OK(WillDoIOOperation, device, 22, kAudioServerPlugInIOOperationMixOutput, &supported, &inPlace);
    assert(!supported);
    OK(StartIO, device, 11);
    assert(word(device, kAudioDevicePropertyDeviceIsRunning, global));
    UInt64 seed = checkClock();
    silent(-512, 512);
    silent(0, 512);

    OK(StartIO, device, 22);
    UInt64 time, nextSeed;
    Float64 samples;
    OK(GetZeroTimeStamp, device, 22, &samples, &time, &nextSeed);
    assert(nextSeed == seed);
    concurrentIO();

    float source[1024], destination[1024];
    for (int i = 0; i < 1024; ++i) source[i] = (i % 2 ? -1 : 1) * (float)(i + 1) / 1024;
    for (int step = 0; step < 1024; step++) {
        // Start before frame zero and straddle ring boundaries. The producer
        // and consumer use different block lengths and a common timeline.
        double frame = step * 512 - 37;
        transfer(writeOp, frame, 512, source);
        transfer(readOp, frame, 101, destination);
        transfer(readOp, frame + 101, 411, destination + 202);
        assert(memcmp(destination, source, sizeof(source)) == 0);
        memset(destination, 0, sizeof(destination));
        transfer(readOp, frame, 512, destination);
        assert(memcmp(destination, source, sizeof(source)) == 0);
        silent(frame + 65536, 512);
    }
    enable(reader, 0);
    enable(reader, 0);
    transfer(writeOp, 600000, 512, source);
    silent(600000, 512);
    enable(reader, 1);
    enable(writer, 0);
    transfer(writeOp, 600512, 512, source);
    enable(writer, 1);
    assert(notifications == 4);
    silent(600512, 512);
    transfer(writeOp, 601024, 512, source);
    OK(StopIO, device, 22);
    assert(word(device, kAudioDevicePropertyDeviceIsRunning, global));
    OK(StopIO, device, 11);
    assert(!word(device, kAudioDevicePropertyDeviceIsRunning, global));
    assert(CALL(StopIO, device, 11) == kAudioHardwareNotRunningError);
    OK(StartIO, device, 11);
    OK(GetZeroTimeStamp, device, 11, &samples, &time, &nextSeed);
    assert(nextSeed != seed);
    silent(601024, 512);
    OK(StopIO, device, 11);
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
    void *iface;
    assert(CALL(QueryInterface, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &iface) == S_OK);
    assert(iface == driver);
    assert((*driver)->Release(driver) == 1);
    OK(Initialize, &mock);
    checkProperties();
    checkAudio();
    assert((*driver)->Release(driver) == 0);
    CFRelease(factories);
    CFRelease(bundle);
    CFRelease(url);
    puts("PASS  VoxLoom Cable | CFPlugIn discovery · device graph · clock · concurrent I/O · ring wrap · restart");
    return 0;
}
