#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <string.h>

typedef void *(*Factory)(CFAllocatorRef, CFUUIDRef);

static dispatch_semaphore_t changed;

static OSStatus devicesChanged(AudioServerPlugInHostRef host, AudioObjectID id, UInt32 count,
                               const AudioObjectPropertyAddress *addresses) {
    assert(id == kAudioObjectPlugInObject && count == 2);
    assert(addresses[0].mSelector == kAudioPlugInPropertyDeviceList);
    assert(addresses[1].mSelector == kAudioObjectPropertyOwnedObjects);
    dispatch_semaphore_signal(changed);
    return noErr;
}

static AudioObjectID publicDevice(AudioServerPlugInDriverRef ref) {
    CFStringRef uid = CFSTR("dev.blitzreels.blitzrecorder.microphone");
    AudioObjectPropertyAddress addr = {kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 used = 0;
    AudioObjectID id = 0;
    assert(!(*ref)->GetPropertyData(ref, kAudioObjectPlugInObject, 0, &addr, sizeof(uid), &uid, sizeof(id), &used, &id));
    addr.mSelector = kAudioPlugInPropertyDeviceList;
    AudioObjectID devices[2];
    assert(!(*ref)->GetPropertyData(ref, kAudioObjectPlugInObject, 0, &addr, 0, NULL, sizeof(devices), &used, devices));
    assert(used == (id ? 2 : 1) * sizeof(id));
    if (id) assert(devices[1] == id);
    return id;
}

static void waitForChange(void) {
    assert(!dispatch_semaphore_wait(changed, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)));
}

int main(int argc, char **argv) {
    assert(argc == 2);
    CFURLRef path = CFURLCreateFromFileSystemRepresentation(NULL, (UInt8 *)argv[1], strlen(argv[1]), true);
    CFBundleRef bundle = CFBundleCreate(NULL, path);
    assert(bundle);
    Factory factory = (Factory)CFBundleGetFunctionPointerForName(bundle, CFSTR("BlitzMicrophoneFactory"));
    assert(factory && !factory(NULL, IUnknownUUID));
    AudioServerPlugInDriverRef ref = factory(NULL, kAudioServerPlugInTypeUUID);
    assert(ref && *ref);
    AudioServerPlugInDriverInterface *api = *ref;
    AudioServerPlugInDriverRef queried = NULL;
    assert(!api->QueryInterface(ref, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (void **)&queried));
    assert(queried == ref);
    changed = dispatch_semaphore_create(0);
    AudioServerPlugInHostInterface host = {.PropertiesChanged = devicesChanged};
    assert(!api->Initialize(ref, &host));
    assert(!publicDevice(ref));
    CFStringRef uid = CFSTR("dev.blitzreels.blitzrecorder.microphone.mix");
    AudioObjectPropertyAddress addr = {kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 used = 0;
    AudioObjectID mixer = 0;
    assert(!api->GetPropertyData(ref, kAudioObjectPlugInObject, 0, &addr, sizeof(uid), &uid, sizeof(mixer), &used, &mixer));
    assert(mixer && used == sizeof(mixer));
    addr.mSelector = kAudioDevicePropertyIsHidden;
    UInt32 hidden = 0;
    assert(!api->GetPropertyData(ref, mixer, 0, &addr, 0, NULL, sizeof(hidden), &used, &hidden) && hidden);
    AudioServerPlugInClientInfo idle = {.mClientID=9, .mBundleID=CFSTR("dev.blitzreels.blitzrecorder")};
    AudioServerPlugInClientInfo clients[] = {
        {.mClientID=10, .mBundleID=CFSTR("some.listener")},
        {.mClientID=11, .mBundleID=CFSTR("another.listener")},
        {.mClientID=12, .mBundleID=CFSTR("dev.blitzreels.blitzrecorder.debug")}
    };
    assert(!api->AddDeviceClient(ref, mixer, &idle));
    assert(!api->AddDeviceClient(ref, mixer, &clients[0]));
    assert(!api->StartIO(ref, mixer, 10));
    assert(!publicDevice(ref));
    assert(!api->StopIO(ref, mixer, 10));
    assert(!api->RemoveDeviceClient(ref, mixer, &clients[0]));
    assert(!api->AddDeviceClient(ref, mixer, &clients[2]));
    assert(!api->StartIO(ref, mixer, 12));
    waitForChange();
    AudioObjectID device = publicDevice(ref);
    assert(device && device != mixer);
    assert(!api->GetPropertyData(ref, device, 0, &addr, 0, NULL, sizeof(hidden), &used, &hidden) && !hidden);
    addr.mSelector = kAudioDevicePropertyStreams;
    AudioObjectID streams[2];
    assert(!api->GetPropertyData(ref, device, 0, &addr, 0, NULL, sizeof(*streams), &used, &streams[0]));
    assert(!api->GetPropertyData(ref, mixer, 0, &addr, 0, NULL, sizeof(*streams), &used, &streams[1]));
    addr.mSelector = kAudioStreamPropertyVirtualFormat;
    AudioStreamBasicDescription format;
    assert(api->GetPropertyData(ref, streams[0], 0, &addr, 0, NULL, 1, &used, &format) == kAudioHardwareBadPropertySizeError);
    assert(!api->GetPropertyData(ref, streams[0], 0, &addr, 0, NULL, sizeof(format), &used, &format));
    assert(format.mSampleRate == 48000 && format.mChannelsPerFrame == 2 && format.mBytesPerFrame == 8);
    for (int i = 0; i < 2; i++) {
        assert(!api->AddDeviceClient(ref, device, &clients[i]));
        assert(!api->StartIO(ref, device, clients[i].mClientID));
    }
    Float64 time;
    UInt64 hostTime, seed;
    assert(!api->GetZeroTimeStamp(ref, device, 12, &time, &hostTime, &seed));
    assert(time >= 0 && hostTime && seed);
    AudioServerPlugInIOCycleInfo cycle = {0};
    float audio[] = {0.25, -0.5, 0.75, -1};
    float zero[4] = {0};
    float data[4];
    memcpy(data, audio, sizeof(audio));
    assert(!api->DoIOOperation(ref, mixer, streams[1], 10, kAudioServerPlugInIOOperationProcessOutput, 2, &cycle, data, NULL));
    assert(!memcmp(data, zero, sizeof(zero)));
    for (int i = 0; i < 80000; i += 2) {
        cycle.mOutputTime.mSampleTime = cycle.mInputTime.mSampleTime = i;
        memcpy(data, audio, sizeof(audio));
        assert(!api->DoIOOperation(ref, mixer, streams[1], 12, kAudioServerPlugInIOOperationProcessOutput, 2, &cycle, data, NULL));
        assert(!api->DoIOOperation(ref, mixer, streams[1], 12, kAudioServerPlugInIOOperationWriteMix, 2, &cycle, data, NULL));
        for (UInt32 client = 10; client <= 11; client++) {
            memset(data, 0, sizeof(data));
            assert(!api->DoIOOperation(ref, device, streams[0], client, kAudioServerPlugInIOOperationReadInput, 2, &cycle, data, NULL));
            assert(!memcmp(data, audio, sizeof(audio)));
        }
    }
    cycle.mInputTime.mSampleTime += 65536;
    assert(!api->DoIOOperation(ref, device, streams[0], 10, kAudioServerPlugInIOOperationReadInput, 2, &cycle, data, NULL));
    assert(!memcmp(data, zero, sizeof(zero)));
    cycle.mInputTime.mSampleTime -= 65536;
    assert(!api->StopIO(ref, mixer, 12));
    waitForChange();
    assert(!publicDevice(ref));
    assert(!api->DoIOOperation(ref, device, streams[0], 10, kAudioServerPlugInIOOperationReadInput, 2, &cycle, data, NULL));
    assert(!memcmp(data, zero, sizeof(zero)));
    assert(!api->StartIO(ref, mixer, 12));
    waitForChange();
    assert(publicDevice(ref) == device);
    assert(!api->DoIOOperation(ref, device, streams[0], 10, kAudioServerPlugInIOOperationReadInput, 2, &cycle, data, NULL));
    assert(!memcmp(data, zero, sizeof(zero)));
    assert(!api->RemoveDeviceClient(ref, mixer, &idle));
    assert(publicDevice(ref) == device);
    assert(!api->RemoveDeviceClient(ref, mixer, &clients[2]));
    waitForChange();
    assert(!publicDevice(ref));
    assert(!api->StopIO(ref, mixer, 12));
    for (int i = 0; i < 2; i++) {
        assert(!api->StopIO(ref, device, clients[i].mClientID));
        assert(!api->RemoveDeviceClient(ref, device, &clients[i]));
    }
    api->Release(queried);
    api->Release(ref);
    CFRelease(bundle);
    CFRelease(path);
    puts("Driver bundle passed. Publication, removal, stereo routing, two listeners, client filtering, wraparound and stop silence.");
}
