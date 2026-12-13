#include "Companion.h"
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include "../../Native/phone_monitor.h"
#include <stdlib.h>

struct BRPhoneWriter {
    BRPhoneFeed feed;
};

BRPhoneWriter* br_phone_writer(const char* token) {
    BRPhoneWriter* writer = calloc(1, sizeof(*writer));
    if (!writer) return NULL;
    if (br_attach_phone_feed(&writer->feed, token, 1)) return writer;
    free(writer);
    return NULL;
}

void br_phone_publish(BRPhoneWriter* writer, const uint8_t* jpeg, int count) {
    if (!writer || !jpeg || count <= 0 || count > BR_PHONE_FRAME_SIZE) return;
    if (!br_acquire_phone_feed(&writer->feed)) return;
    BRPhoneJPEG* frame = writer->feed.frame;
    memcpy(frame->bytes, jpeg, (size_t)count);
    frame->size = (uint32_t)count;
    frame->stamp = GetTickCount64();
    ++frame->sequence;
    ReleaseMutex(writer->feed.mutex);
}

void br_phone_release(BRPhoneWriter* writer) {
    if (!writer) return;
    br_close_phone_feed(&writer->feed);
    free(writer);
}
#endif
