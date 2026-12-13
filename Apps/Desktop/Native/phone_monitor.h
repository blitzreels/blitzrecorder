#pragma once
#if defined(_WIN32)
#include <windows.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <wchar.h>

enum { BR_PHONE_FRAME_SIZE = 2 * 1024 * 1024 };

typedef struct {
    uint64_t stamp;
    uint32_t size;
    uint32_t sequence;
    uint8_t bytes[BR_PHONE_FRAME_SIZE];
} BRPhoneJPEG;

typedef struct {
    HANDLE mapping;
    HANDLE mutex;
    BRPhoneJPEG* frame;
} BRPhoneFeed;

static inline void br_close_phone_feed(BRPhoneFeed* feed) {
    if (!feed) return;
    if (feed->frame) UnmapViewOfFile(feed->frame);
    if (feed->mapping) CloseHandle(feed->mapping);
    if (feed->mutex) CloseHandle(feed->mutex);
    memset(feed, 0, sizeof(*feed));
}

static inline int br_attach_phone_feed(BRPhoneFeed* feed, const char* token, int writer) {
    if (!feed || !token || strlen(token) != 32 || strspn(token, "0123456789abcdef") != 32) return 0;
    wchar_t image[128], gate[128];
    swprintf_s(image, 128, L"Local\\BlitzRecorder-Frame-%hs", token);
    swprintf_s(gate, 128, L"Local\\BlitzRecorder-Gate-%hs", token);
    feed->mutex = writer ? CreateMutexW(NULL, FALSE, gate) : OpenMutexW(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, gate);
    if (!feed->mutex || (writer && GetLastError() == ERROR_ALREADY_EXISTS)) {
        br_close_phone_feed(feed);
        return 0;
    }
    feed->mapping = writer ? CreateFileMappingW(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE, 0, sizeof(BRPhoneJPEG), image)
                           : OpenFileMappingW(FILE_MAP_READ, FALSE, image);
    if (feed->mapping && (!writer || GetLastError() != ERROR_ALREADY_EXISTS)) {
        feed->frame = (BRPhoneJPEG*)MapViewOfFile(feed->mapping, writer ? FILE_MAP_WRITE : FILE_MAP_READ, 0, 0, sizeof(BRPhoneJPEG));
    }
    if (!feed->frame) {
        br_close_phone_feed(feed);
        return 0;
    }
    return 1;
}

static inline int br_acquire_phone_feed(BRPhoneFeed* feed) {
    DWORD result = WaitForSingleObject(feed->mutex, 40);
    return result == WAIT_OBJECT_0 || result == WAIT_ABANDONED;
}
#endif
