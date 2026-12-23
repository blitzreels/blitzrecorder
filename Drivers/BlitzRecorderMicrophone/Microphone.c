#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectID ID;
typedef const AudioObjectPropertyAddress *Address;
typedef const AudioServerPlugInIOCycleInfo *Cycle;
typedef const AudioServerPlugInClientInfo *Client;

enum { plugin = kAudioObjectPlugInObject, device, mixer, inputStream, outputStream, rate = 48000, period = 16384 };
#define UID CFSTR("dev.blitzreels.blitzrecorder.microphone")
#define MIX_UID CFSTR("dev.blitzreels.blitzrecorder.microphone.mix")
#define NAME CFSTR("BlitzRecorder Microphone")

static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *interface = &methods;
static _Atomic UInt32 references = 0;
static _Atomic UInt32 running[2];
static AudioServerPlugInHostRef audioHost;
static _Atomic bool active[2] = {true, true};
static _Atomic UInt64 anchor;
static _Atomic UInt64 seed;
static Float64 ticksPerFrame;
static pthread_mutex_t stateLock = PTHREAD_MUTEX_INITIALIZER;
enum { producerLimit = 32 };
static UInt64 producers[producerLimit];
static _Atomic UInt64 runningProducer;
static const AudioStreamBasicDescription pcm = {
    rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0
};

typedef struct {
    _Atomic UInt64 tag;
    _Atomic UInt64 stereo;
} Slot;

static Slot ring[period * 4];
static const UInt32 capacity = sizeof(ring) / sizeof(*ring);

static ULONG retainDriver(void *self) { return atomic_fetch_add(&references, 1) + 1; }

static ULONG releaseDriver(void *self) {
    UInt32 old = atomic_load(&references);
    while (old && !atomic_compare_exchange_weak(&references, &old, old - 1)) {}
    return old ? old - 1 : 0;
}

void *BlitzMicrophoneFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retainDriver(&interface);
    return &interface;
}

static HRESULT query(void *self, REFIID requested, LPVOID *result) {
    if (!result) return E_POINTER;
    *result = NULL;
    CFUUIDRef type = CFUUIDCreateFromUUIDBytes(NULL, requested);
    bool supported = CFEqual(type, IUnknownUUID) || CFEqual(type, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(type);
    if (!supported) return E_NOINTERFACE;
    retainDriver(self);
    *result = &interface;
    return S_OK;
}

static void announceDevices(void *context) {
    AudioObjectPropertyAddress changes[] = {
        {kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, 0},
        {kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal, 0}
    };
    audioHost->PropertiesChanged(audioHost, plugin, 2, changes);
}

static void setProducer(UInt64 key) {
    if (runningProducer == key) return;
    runningProducer = key;
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), NULL, announceDevices);
}

static bool isDevice(ID id) { return id == device || id == mixer; }

static OSStatus initialize(Driver self, AudioServerPlugInHostRef host) {
    audioHost = host;
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    ticksPerFrame = (1e9 / rate) * info.denom / info.numer;
    anchor = mach_absolute_time();
    return noErr;
}

static OSStatus create(Driver self, CFDictionaryRef config, Client client, ID *result) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroy(Driver self, ID id) { return kAudioHardwareUnsupportedOperationError; }

static OSStatus configuration(Driver self, ID id, UInt64 action, void *details) {
    return isDevice(id) ? noErr : kAudioHardwareBadDeviceError;
}

static OSStatus addClient(Driver self, ID id, Client client) {
    if (!isDevice(id) || !client) return kAudioHardwareBadDeviceError;
    if (id != mixer) return noErr;
    CFStringRef bundle = client->mBundleID;
    if (bundle && (CFEqual(bundle, CFSTR("dev.blitzreels.blitzrecorder")) ||
                   CFEqual(bundle, CFSTR("dev.blitzreels.blitzrecorder.debug")))) {
        UInt64 key = (UInt64)client->mClientID + 1;
        pthread_mutex_lock(&stateLock);
        for (UInt32 i = 0; i < producerLimit; ++i) {
            if (!producers[i] || producers[i] == key) {
                producers[i] = key;
                break;
            }
        }
        pthread_mutex_unlock(&stateLock);
    }
    return noErr;
}

static OSStatus removeClient(Driver self, ID id, Client client) {
    if (!isDevice(id) || !client) return kAudioHardwareBadDeviceError;
    if (id != mixer) return noErr;
    UInt64 key = (UInt64)client->mClientID + 1;
    pthread_mutex_lock(&stateLock);
    if (runningProducer == key) setProducer(0);
    for (UInt32 i = 0; i < producerLimit; ++i) {
        if (producers[i] == key) producers[i] = 0;
    }
    pthread_mutex_unlock(&stateLock);
    return noErr;
}

typedef struct {
    ID object;
    Address address;
    UInt32 qualifierSize;
    const void *qualifier;
    UInt32 available;
    UInt32 *used;
    void *destination;
} Property;

static OSStatus copyValue(Property request, const void *data, UInt32 bytes) {
    if (!request.used) return kAudioHardwareIllegalOperationError;
    *request.used = bytes;
    if (!request.destination || !bytes) return noErr;
    if (request.available < bytes) return kAudioHardwareBadPropertySizeError;
    memcpy(request.destination, data, bytes);
    return noErr;
}

#define VALUE(type,x) return copyValue(p, &(type){(x)}, sizeof(type))
#define NUMBER(x) VALUE(UInt32,x)
#define STRING(x) VALUE(CFStringRef,x)
#define EMPTY return copyValue(p, NULL, 0)

static OSStatus property(Property p) {
    ID id = p.object;
    if (!p.address || id < plugin || id > outputStream) return kAudioHardwareBadObjectError;
    UInt32 selector = p.address->mSelector;
    UInt32 scope = p.address->mScope;
    bool stream = id == inputStream || id == outputStream;
    bool input = id == inputStream;
    switch (selector) {
        case kAudioObjectPropertyBaseClass: NUMBER(kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            NUMBER(stream ? kAudioStreamClassID : isDevice(id) ? kAudioDeviceClassID : kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: NUMBER(stream ? (input ? device : mixer) : isDevice(id) ? plugin : kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: STRING(CFSTR("BlitzReels"));
        case kAudioObjectPropertyName:
            if (id == outputStream || id == mixer) STRING(CFSTR("BlitzRecorder Mix"));
            STRING(NAME);
        case kAudioObjectPropertyOwnedObjects:
            if (stream) { EMPTY; }
            break;
    }
    if (id == plugin) {
        switch (selector) {
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList: {
                ID ids[] = {mixer, device};
                return copyValue(p, ids, runningProducer ? sizeof(ids) : sizeof(ID));
            }
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                CFStringRef target = NULL;
                if (p.qualifier && p.qualifierSize == sizeof(target)) memcpy(&target, p.qualifier, sizeof(target));
                if (target && CFEqual(target, MIX_UID)) NUMBER(mixer);
                NUMBER(runningProducer && target && CFEqual(target, UID) ? device : kAudioObjectUnknown);
            }
            case kAudioPlugInPropertyResourceBundle: STRING(CFSTR(""));
            case kAudioPlugInPropertyBoxList: EMPTY;
            case kAudioPlugInPropertyTranslateUIDToBox: NUMBER(kAudioObjectUnknown);
        }
    }
    if (isDevice(id)) {
        switch (selector) {
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams: {
                UInt32 direction = id == mixer ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput;
                if (scope != kAudioObjectPropertyScopeGlobal && scope != direction) { EMPTY; }
                NUMBER(id == mixer ? outputStream : inputStream);
            }
            case kAudioObjectPropertyControlList: EMPTY;
            case kAudioDevicePropertyDeviceUID: STRING(id == mixer ? MIX_UID : UID);
            case kAudioDevicePropertyModelUID: STRING(id == mixer ? MIX_UID : CFSTR("dev.blitzreels.blitzrecorder.microphone.model"));
            case kAudioDevicePropertyTransportType: NUMBER(kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices: NUMBER(id);
            case kAudioDevicePropertyIsHidden: NUMBER(id == mixer);
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: NUMBER(0);
            case kAudioDevicePropertyDeviceIsAlive: NUMBER(id == mixer || runningProducer);
            case kAudioDevicePropertyDeviceIsRunning: NUMBER(running[id - device] > 0);
            case kAudioDevicePropertyNominalSampleRate: VALUE(Float64, rate);
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                AudioValueRange range = {rate, rate};
                return copyValue(p, &range, sizeof(range));
            }
            case kAudioDevicePropertyPreferredChannelsForStereo: {
                UInt32 channels[] = {1, 2};
                return copyValue(p, channels, sizeof(channels));
            }
            case kAudioDevicePropertyZeroTimeStampPeriod: NUMBER(period);
            case kAudioDevicePropertyClockAlgorithm: NUMBER(kAudioDeviceClockAlgorithmRaw);
        }
    }
    if (stream) {
        switch (selector) {
            case kAudioStreamPropertyIsActive: NUMBER(active[id - inputStream]);
            case kAudioStreamPropertyDirection: NUMBER(input);
            case kAudioStreamPropertyTerminalType:
                NUMBER(input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
            case kAudioStreamPropertyStartingChannel: NUMBER(1);
            case kAudioStreamPropertyLatency: NUMBER(0);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat: return copyValue(p, &pcm, sizeof(pcm));
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                AudioStreamRangedDescription format = {pcm, {rate, rate}};
                return copyValue(p, &format, sizeof(format));
            }
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static Boolean has(Driver self, ID id, pid_t pid, Address address) {
    UInt32 size;
    return property((Property){.object=id, .address=address, .used=&size}) == noErr;
}

static OSStatus settable(Driver self, ID id, pid_t pid, Address address, Boolean *result) {
    if (!result || !has(self, id, pid, address)) return kAudioHardwareUnknownPropertyError;
    *result = id >= inputStream && address->mSelector == kAudioStreamPropertyIsActive;
    return noErr;
}

static OSStatus sizeOf(Driver self, ID id, pid_t pid, Address address, UInt32 n, const void *q, UInt32 *size) {
    return property((Property){id, address, n, q, 0, size, NULL});
}

static OSStatus get(Driver self, ID id, pid_t pid, Address address, UInt32 n, const void *q,
                    UInt32 available, UInt32 *used, void *destination) {
    if (available && !destination) return kAudioHardwareIllegalOperationError;
    return property((Property){id, address, n, q, available, used, destination});
}

static OSStatus set(Driver self, ID id, pid_t pid, Address address, UInt32 n, const void *q,
                    UInt32 size, const void *data) {
    Boolean allowed = false;
    if (settable(self, id, pid, address, &allowed) || !allowed) return kAudioHardwareIllegalOperationError;
    if (!data || size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    active[id - inputStream] = *(const UInt32 *)data != 0;
    return noErr;
}

static OSStatus start(Driver self, ID id, UInt32 client) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&stateLock);
    if (!running[0] && !running[1]) {
        anchor = mach_absolute_time();
        ++seed;
    }
    ++running[id - device];
    if (id == mixer) {
        UInt64 key = (UInt64)client + 1;
        for (UInt32 i = 0; i < producerLimit; ++i) {
            if (producers[i] == key && !runningProducer) {
                for (UInt32 j = 0; j < capacity; ++j) ring[j].tag = 0;
                setProducer(key);
                break;
            }
        }
    }
    pthread_mutex_unlock(&stateLock);
    return noErr;
}

static OSStatus stop(Driver self, ID id, UInt32 client) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&stateLock);
    if (running[id - device]) --running[id - device];
    if (id == mixer && (!running[1] || runningProducer == (UInt64)client + 1)) setProducer(0);
    pthread_mutex_unlock(&stateLock);
    return noErr;
}

static OSStatus timeStamp(Driver self, ID id, UInt32 client, Float64 *sample, UInt64 *host, UInt64 *revision) {
    if (!isDevice(id) || !sample || !host || !revision) return kAudioHardwareIllegalOperationError;
    UInt64 base = anchor;
    *sample = floor((mach_absolute_time() - base) / (ticksPerFrame * period)) * period;
    *host = base + (UInt64)(*sample * ticksPerFrame);
    *revision = seed;
    return noErr;
}

static OSStatus supports(Driver self, ID id, UInt32 client, UInt32 op, Boolean *willDo, Boolean *inPlace) {
    if (!isDevice(id) || !willDo || !inPlace) return kAudioHardwareIllegalOperationError;
    *inPlace = true;
    *willDo = id == device ? op == kAudioServerPlugInIOOperationReadInput :
              op == kAudioServerPlugInIOOperationWriteMix || op == kAudioServerPlugInIOOperationProcessOutput;
    return noErr;
}

static OSStatus boundary(Driver self, ID id, UInt32 client, UInt32 op, UInt32 frames, Cycle cycle) {
    return isDevice(id) ? noErr : kAudioHardwareBadDeviceError;
}

static OSStatus process(Driver self, ID id, ID stream, UInt32 client, UInt32 op, UInt32 frames,
                        Cycle cycle, void *data, void *secondary) {
    if (!isDevice(id) || !data || !cycle || frames > capacity) return kAudioHardwareIllegalOperationError;
    UInt64 writer = runningProducer;
    if (id == mixer && op == kAudioServerPlugInIOOperationProcessOutput) {
        if (writer != (UInt64)client + 1) memset(data, 0, frames * sizeof(UInt64));
        return noErr;
    }
    bool write = id == mixer && op == kAudioServerPlugInIOOperationWriteMix && stream == outputStream;
    if (!write && (id != device || op != kAudioServerPlugInIOOperationReadInput || stream != inputStream))
        return kAudioHardwareUnsupportedOperationError;
    bool enabled = writer && active[0] && active[1];
    Float64 time = write ? cycle->mOutputTime.mSampleTime : cycle->mInputTime.mSampleTime;
    if (!isfinite(time) || time < -1e6 || time > 9e15) {
        if (!write) memset(data, 0, frames * sizeof(UInt64));
        return noErr;
    }
    SInt64 first = (SInt64)time;
    for (UInt32 i = 0; i < frames; ++i) {
        SInt64 sample = first + i;
        UInt64 tag = (UInt64)sample + 1;
        Slot *slot = &ring[(UInt64)sample % capacity];
        UInt64 bits = 0;
        UInt8 *bytes = (UInt8 *)data + i * sizeof(bits);
        if (write) {
            if (enabled && sample >= 0) memcpy(&bits, bytes, sizeof(bits));
            slot->tag = 0;
            slot->stereo = bits;
            slot->tag = tag;
        } else {
            if (enabled && sample >= 0 && slot->tag == tag) {
                bits = slot->stereo;
                if (slot->tag != tag) bits = 0;
            }
            memcpy(bytes, &bits, sizeof(bits));
        }
    }
    return noErr;
}

static AudioServerPlugInDriverInterface methods = {
    .QueryInterface = query, .AddRef = retainDriver, .Release = releaseDriver, .Initialize = initialize,
    .CreateDevice = create, .DestroyDevice = destroy, .AddDeviceClient = addClient, .RemoveDeviceClient = removeClient,
    .PerformDeviceConfigurationChange = configuration, .AbortDeviceConfigurationChange = configuration,
    .HasProperty = has, .IsPropertySettable = settable, .GetPropertyDataSize = sizeOf,
    .GetPropertyData = get, .SetPropertyData = set,
    .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = timeStamp, .WillDoIOOperation = supports,
    .BeginIOOperation = boundary, .DoIOOperation = process, .EndIOOperation = boundary
};
