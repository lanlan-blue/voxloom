// A single, always-present duplex Core Audio device. Only HAL's final output
// mix is forwarded. The plug-in itself never opens a microphone or speaker.
#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

enum { plugin = kAudioObjectPlugInObject, device, inputStream, outputStream };
enum { sampleRate = 48000, clockPeriod = 12000, capacity = 65536 };
#define DEVICE_UID CFSTR("io.github.lanlan-blue.voxloom.cable")

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;
static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *instance = &methods;
static AudioServerPlugInHostRef host;
static _Atomic UInt32 references;
static _Atomic bool inputEnabled = true;
static _Atomic bool outputEnabled = true;
static _Atomic UInt32 clients;
static _Atomic UInt64 anchor;
static double ticksPerPeriod;
static pthread_mutex_t lifecycle = PTHREAD_MUTEX_INITIALIZER;

static const AudioStreamBasicDescription format = {
    .mSampleRate = sampleRate,
    .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8,
    .mChannelsPerFrame = 2, .mBitsPerChannel = 32
};

// The sample-time tag disambiguates wraparound, gaps in output, and multiple
// readers. Publish both channels together, even on concurrent HAL callbacks.
typedef struct {
    _Atomic int64_t time;
    _Atomic uint64_t stereo;
} Frame;
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "64-bit atomics required");
_Static_assert((capacity & (capacity - 1)) == 0, "ring must be a power of two");
static Frame ring[capacity];

static ULONG retainDriver(void *driver) {
    if (driver != &instance) return 0;
    return atomic_fetch_add(&references, 1) + 1;
}

static ULONG releaseDriver(void *driver) {
    if (driver != &instance) return 0;
    UInt32 previous = atomic_load(&references);
    while (previous && !atomic_compare_exchange_weak(&references, &previous, previous - 1)) {}
    return previous ? previous - 1 : 0;
}

__attribute__((visibility("default")))
void *VoxLoomFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retainDriver(&instance);
    return &instance;
}

static HRESULT queryInterface(void *driver, REFIID uuid, LPVOID *result) {
    if (!result) return E_POINTER;
    *result = NULL;
    if (driver != &instance) return E_INVALIDARG;
    CFUUIDRef id = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    if (!id) return E_OUTOFMEMORY;
    bool supported = CFEqual(id, IUnknownUUID) || CFEqual(id, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(id);
    if (!supported) return E_NOINTERFACE;
    retainDriver(driver);
    *result = driver;
    return S_OK;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef callbacks) {
    if (driver != &instance || !callbacks) return kAudioHardwareBadObjectError;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.numer)
        return kAudioHardwareUnspecifiedError;
    host = callbacks;
    ticksPerPeriod = (1e9 * clockPeriod / sampleRate) * timebase.denom / timebase.numer;
    atomic_store(&anchor, mach_absolute_time());
    return noErr;
}

static OSStatus createDevice(Driver d, CFDictionaryRef description,
                             const AudioServerPlugInClientInfo *info, AudioObjectID *id) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroyDevice(Driver d, AudioObjectID id) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus validate(Driver d, AudioObjectID id) {
    return d == &instance && id == device ? noErr : kAudioHardwareBadDeviceError;
}

static OSStatus clientChanged(Driver d, AudioObjectID id, const AudioServerPlugInClientInfo *info) {
    return validate(d, id);
}

// The single supported rate and format never require reconfiguration.
static OSStatus configurationChanged(Driver d, AudioObjectID id, UInt64 action, void *info) {
    return validate(d, id);
}

// One property resolver serves existence, size, readability and write checks.
typedef struct {
    UInt32 size;
    bool writable, isString, isList;
    union {
        UInt32 number;
        UInt32 list[2];
        Float64 rate;
        CFStringRef string;
        AudioValueRange range;
        AudioStreamBasicDescription format;
        AudioStreamRangedDescription available;
        struct {
            AudioChannelLayoutTag tag;
            AudioChannelBitmap bitmap;
            UInt32 count;
            AudioChannelDescription channels[2];
        } layout;
    } value;
} Property;
_Static_assert(offsetof(Property, value.layout.channels) - offsetof(Property, value)
               == offsetof(AudioChannelLayout, mChannelDescriptions), "channel layout ABI");

static void number(Property *p, UInt32 value) {
    p->size = sizeof(UInt32);
    p->value.number = value;
}

static void string(Property *p, CFStringRef value) {
    p->size = sizeof(CFStringRef);
    p->isString = true;
    p->value.string = value;
}

static void streams(Property *p, AudioObjectPropertyScope scope) {
    p->isList = true;
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput) {
        p->value.list[0] = inputStream;
        p->size += sizeof(UInt32);
    }
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeOutput) {
        p->value.list[p->size / sizeof(UInt32)] = outputStream;
        p->size += sizeof(UInt32);
    }
}

static bool matchesClass(AudioClassID expected, UInt32 bytes, const void *qualifier) {
    if (!bytes) return true;
    if (!qualifier || bytes % sizeof(AudioClassID)) return false;
    for (UInt32 i = 0; i < bytes / sizeof(AudioClassID); ++i) {
        AudioClassID requested = ((const AudioClassID *)qualifier)[i];
        if (requested == expected || requested == kAudioObjectClassID ||
            requested == kAudioObjectClassIDWildcard) return true;
    }
    return false;
}

static OSStatus resolve(Driver d, AudioObjectID id, const Address *address,
                        UInt32 bytes, const void *qualifier, bool reading, Property *p) {
    if (d != &instance || id < plugin || id > outputStream) return kAudioHardwareBadObjectError;
    if (!address) return kAudioHardwareIllegalOperationError;
    const UInt32 scope = address->mScope;
    const UInt32 key = address->mSelector;
    const bool global = scope == kAudioObjectPropertyScopeGlobal;
    const bool input = scope == kAudioObjectPropertyScopeInput;
    const bool output = scope == kAudioObjectPropertyScopeOutput;
    const bool directional = id == device && (input || output);

    if (address->mElement != kAudioObjectPropertyElementMain || (!global && !directional))
        return kAudioHardwareUnknownPropertyError;
    *p = (Property){0};
    switch (key) {
        case kAudioObjectPropertyBaseClass: number(p, kAudioObjectClassID); return noErr;
        case kAudioObjectPropertyClass:
            number(p, id == plugin ? kAudioPlugInClassID :
                      id == device ? kAudioDeviceClassID : kAudioStreamClassID);
            return noErr;
        case kAudioObjectPropertyOwner:
            number(p, id == plugin ? kAudioObjectUnknown : id == device ? plugin : device);
            return noErr;
        case kAudioObjectPropertyName:
            string(p, id == inputStream ? CFSTR("VoxLoom Cable In") :
                      id == outputStream ? CFSTR("VoxLoom Cable Out") : CFSTR("VoxLoom Cable"));
            return noErr;
        case kAudioObjectPropertyManufacturer: string(p, CFSTR("VoxLoom")); return noErr;
        case kAudioObjectPropertyCustomPropertyInfoList: return noErr;
        case kAudioObjectPropertyOwnedObjects:
            if (id == plugin && matchesClass(kAudioDeviceClassID, bytes, qualifier)) {
                number(p, device);
                p->isList = true;
            } else if (id == device && matchesClass(kAudioStreamClassID, bytes, qualifier)) {
                streams(p, scope);
            }
            return noErr;
    }
    if (id == plugin) {
        switch (key) {
            case kAudioPlugInPropertyBundleID:
                string(p, CFSTR("io.github.lanlan-blue.voxloom.driver")); break;
            case kAudioPlugInPropertyResourceBundle: string(p, CFSTR("")); break;
            case kAudioPlugInPropertyDeviceList: number(p, device); p->isList = true; break;
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                CFStringRef uid = NULL;
                if (reading) {
                    if (!qualifier || bytes != sizeof(uid)) return kAudioHardwareBadPropertySizeError;
                    memcpy(&uid, qualifier, sizeof(uid));
                }
                number(p, uid && CFEqual(uid, DEVICE_UID) ? device : kAudioObjectUnknown);
                break;
            }
            case kAudioPlugInPropertyBoxList:
            case kAudioPlugInPropertyClockDeviceList: break;
            case kAudioPlugInPropertyTranslateUIDToBox:
            case kAudioPlugInPropertyTranslateUIDToClockDevice: number(p, kAudioObjectUnknown); break;
            default: return kAudioHardwareUnknownPropertyError;
        }
    } else if (id == device) {
        switch (key) {
            case kAudioObjectPropertyModelName: string(p, CFSTR("VoxLoom Cable")); break;
            case kAudioDevicePropertyDeviceUID: string(p, DEVICE_UID); break;
            case kAudioDevicePropertyModelUID:
                string(p, CFSTR("io.github.lanlan-blue.voxloom.cable.stereo")); break;
            case kAudioDevicePropertyTransportType: number(p, kAudioDeviceTransportTypeVirtual); break;
            case kAudioDevicePropertyRelatedDevices: number(p, device); p->isList = true; break;
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden: number(p, 0); break;
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable: number(p, 1); break;
            case kAudioDevicePropertyDeviceIsRunning: number(p, atomic_load(&clients) > 0); break;
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: number(p, input); break;
            case kAudioDevicePropertyStreams: streams(p, scope); break;
            case kAudioObjectPropertyControlList: break;
            case kAudioDevicePropertyNominalSampleRate:
                p->size = sizeof(Float64);
                p->value.rate = sampleRate;
                break;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                p->size = sizeof(AudioValueRange);
                p->value.range = (AudioValueRange){sampleRate, sampleRate};
                break;
            case kAudioDevicePropertyZeroTimeStampPeriod: number(p, clockPeriod); break;
            case kAudioDevicePropertyClockAlgorithm: number(p, kAudioDeviceClockAlgorithmRaw); break;
            case kAudioDevicePropertyPreferredChannelsForStereo:
                p->size = sizeof(p->value.list);
                p->value.list[0] = 1;
                p->value.list[1] = 2;
                break;
            case kAudioDevicePropertyPreferredChannelLayout:
                p->size = sizeof(p->value.layout);
                p->value.layout.tag = kAudioChannelLayoutTag_UseChannelDescriptions;
                p->value.layout.count = 2;
                p->value.layout.channels[0].mChannelLabel = kAudioChannelLabel_Left;
                p->value.layout.channels[1].mChannelLabel = kAudioChannelLabel_Right;
                break;
            default: return kAudioHardwareUnknownPropertyError;
        }
    } else {
        switch (key) {
            case kAudioStreamPropertyIsActive:
                p->writable = true;
                number(p, atomic_load(id == inputStream ? &inputEnabled : &outputEnabled));
                break;
            case kAudioStreamPropertyDirection: number(p, id == inputStream); break;
            case kAudioStreamPropertyTerminalType:
                number(p, id == inputStream ? kAudioStreamTerminalTypeMicrophone
                                            : kAudioStreamTerminalTypeLine);
                break;
            case kAudioStreamPropertyStartingChannel: number(p, 1); break;
            case kAudioStreamPropertyLatency: number(p, 0); break;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                p->size = sizeof(format);
                p->value.format = format;
                break;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                p->size = sizeof(p->value.available);
                p->value.available.mFormat = format;
                p->value.available.mSampleRateRange = (AudioValueRange){sampleRate, sampleRate};
                break;
            default: return kAudioHardwareUnknownPropertyError;
        }
    }
    return noErr;
}

static Boolean hasProperty(Driver d, AudioObjectID id, pid_t pid, const Address *a) {
    Property p;
    return resolve(d, id, a, 0, NULL, false, &p) == noErr;
}

static OSStatus isSettable(Driver d, AudioObjectID id, pid_t pid, const Address *a, Boolean *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    Property p;
    OSStatus status = resolve(d, id, a, 0, NULL, false, &p);
    *out = status == noErr && p.writable;
    return status;
}

static OSStatus propertySize(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                             UInt32 bytes, const void *qualifier, UInt32 *size) {
    if (!size) return kAudioHardwareIllegalOperationError;
    Property p;
    OSStatus status = resolve(d, id, a, bytes, qualifier, false, &p);
    *size = status == noErr ? p.size : 0;
    return status;
}

static OSStatus getProperty(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                            UInt32 bytes, const void *qualifier, UInt32 room,
                            UInt32 *written, void *out) {
    if (!written) return kAudioHardwareIllegalOperationError;
    *written = 0;
    Property p;
    OSStatus status = resolve(d, id, a, bytes, qualifier, true, &p);
    if (status != noErr) return status;
    if (room < p.size) {
        if (!p.isList) return kAudioHardwareBadPropertySizeError;
        p.size = room - room % sizeof(UInt32);
    }
    if (!p.size) return noErr;
    if (!out) return kAudioHardwareIllegalOperationError;
    if (p.isString) CFRetain(p.value.string);
    memcpy(out, &p.value, p.size);
    *written = p.size;
    return noErr;
}

static OSStatus setProperty(Driver d, AudioObjectID id, pid_t pid, const Address *a,
                            UInt32 bytes, const void *qualifier, UInt32 size, const void *data) {
    Property p;
    OSStatus status = resolve(d, id, a, bytes, qualifier, false, &p);
    if (status != noErr) return status;
    if (!p.writable) return kAudioHardwareIllegalOperationError;
    if (!data || size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;

    UInt32 value;
    memcpy(&value, data, sizeof(value));
    _Atomic bool *flag = id == inputStream ? &inputEnabled : &outputEnabled;
    if (atomic_exchange(flag, value != 0) != (value != 0) && host && host->PropertiesChanged)
        host->PropertiesChanged(host, id, 1, a);
    return noErr;
}

// The lock is only for client lifecycle operations, never sample transfer or
// clock queries. Adding a second client must not interrupt existing streams.
static OSStatus start(Driver d, AudioObjectID id, UInt32 client) {
    if (validate(d, id)) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (!atomic_load(&clients)) {
        for (UInt32 i = 0; i < capacity; ++i)
            atomic_store_explicit(&ring[i].time, INT64_MIN, memory_order_relaxed);
        atomic_store(&anchor, mach_absolute_time());
    }
    atomic_fetch_add(&clients, 1);
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus stop(Driver d, AudioObjectID id, UInt32 client) {
    if (validate(d, id)) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    OSStatus status = noErr;
    if (atomic_load(&clients)) atomic_fetch_sub(&clients, 1);
    else status = kAudioHardwareNotRunningError;
    pthread_mutex_unlock(&lifecycle);
    return status;
}

static OSStatus getClock(Driver d, AudioObjectID id, UInt32 client,
                         Float64 *sample, UInt64 *time, UInt64 *seed) {
    if (validate(d, id)) return kAudioHardwareBadDeviceError;
    if (!sample || !time || !seed || ticksPerPeriod <= 0) return kAudioHardwareIllegalOperationError;
    UInt64 origin = atomic_load(&anchor);
    double elapsed = (double)(mach_absolute_time() - origin);
    double periods = floor(elapsed / ticksPerPeriod);
    *sample = periods * clockPeriod;
    *time = origin + (UInt64)(periods * ticksPerPeriod);
    *seed = origin;
    return noErr;
}

static OSStatus willDo(Driver d, AudioObjectID id, UInt32 client, UInt32 operation,
                       Boolean *supported, Boolean *inPlace) {
    if (validate(d, id)) return kAudioHardwareBadDeviceError;
    if (!supported || !inPlace) return kAudioHardwareIllegalOperationError;
    *supported = operation == kAudioServerPlugInIOOperationReadInput ||
                 operation == kAudioServerPlugInIOOperationWriteMix;
    *inPlace = true;
    return noErr;
}

static OSStatus boundary(Driver d, AudioObjectID id, UInt32 client,
                         UInt32 operation, UInt32 count, const Cycle *cycle) {
    return validate(d, id);
}

static OSStatus transfer(Driver d, AudioObjectID id, AudioObjectID stream, UInt32 client,
                         UInt32 operation, UInt32 count, const Cycle *cycle,
                         void *buffer, void *secondary) {
    if (validate(d, id)) return kAudioHardwareBadDeviceError;
    bool read = operation == kAudioServerPlugInIOOperationReadInput;
    if (!read && operation != kAudioServerPlugInIOOperationWriteMix)
        return kAudioHardwareUnsupportedOperationError;
    if (stream != (read ? inputStream : outputStream)) return kAudioHardwareBadStreamError;
    if (!cycle || !buffer || count > capacity) return kAudioHardwareIllegalOperationError;
    if (!atomic_load(&clients)) return kAudioHardwareNotRunningError;

    double startTime = (read ? cycle->mInputTime : cycle->mOutputTime).mSampleTime;
    if (!isfinite(startTime) || fabs(startTime) > 0x1p53) return kAudioHardwareIllegalOperationError;
    int64_t first = llround(startTime);
    bool send = atomic_load(&outputEnabled);
    bool hear = send && atomic_load(&inputEnabled);
    unsigned char *samples = buffer;
    for (UInt32 i = 0; i < count; ++i, samples += sizeof(uint64_t)) {
        int64_t time = first + i;
        Frame *slot = &ring[(uint64_t)time & (capacity - 1)];
        uint64_t stereo = 0;
        if (read) {
            if (hear && atomic_load(&slot->time) == time) {
                stereo = atomic_load(&slot->stereo);
                if (atomic_load(&slot->time) != time) stereo = 0;
            }
            memcpy(samples, &stereo, sizeof(stereo));
        } else {
            if (send) memcpy(&stereo, samples, sizeof(stereo));
            atomic_store(&slot->time, INT64_MIN);
            atomic_store(&slot->stereo, stereo);
            atomic_store(&slot->time, time);
        }
    }
    return noErr;
}

static AudioServerPlugInDriverInterface methods = {
    .QueryInterface = queryInterface,
    .AddRef = retainDriver,
    .Release = releaseDriver,
    .Initialize = initialize,
    .CreateDevice = createDevice,
    .DestroyDevice = destroyDevice,
    .AddDeviceClient = clientChanged,
    .RemoveDeviceClient = clientChanged,
    .PerformDeviceConfigurationChange = configurationChanged,
    .AbortDeviceConfigurationChange = configurationChanged,
    .HasProperty = hasProperty,
    .IsPropertySettable = isSettable,
    .GetPropertyDataSize = propertySize,
    .GetPropertyData = getProperty,
    .SetPropertyData = setProperty,
    .StartIO = start,
    .StopIO = stop,
    .GetZeroTimeStamp = getClock,
    .WillDoIOOperation = willDo,
    .BeginIOOperation = boundary,
    .DoIOOperation = transfer,
    .EndIOOperation = boundary
};
