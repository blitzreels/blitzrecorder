#pragma once
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BRPhoneStream BRPhoneStream;
BRPhoneStream* br_phone_network(const char* host, uint16_t port, int timeout_ms);
BRPhoneStream* br_phone_usb(void);
int br_phone_send(BRPhoneStream* stream, const uint8_t* data, size_t count);
int br_phone_read(BRPhoneStream* stream, uint8_t* data, int count, int timeout_ms);
void br_phone_interrupt(BRPhoneStream* stream);
void br_phone_close(BRPhoneStream* stream);

BRPhoneStream* br_reels_listener(uint16_t* port);
BRPhoneStream* br_reels_client(BRPhoneStream* listener, int timeout_ms);
#if !defined(__APPLE__)
int br_desktop_sha256(const uint8_t* data, size_t count, uint8_t* digest);
#endif
#if defined(_WIN32)
int br_reels_store(const uint8_t* data, int count);
int br_reels_restore(uint8_t* data, int capacity);
int br_reels_forget(void);
int br_reels_browser(const char* url);
#endif

typedef void (*br_phone_discovery_reply)(const uint8_t*, int, const char*, void*);
int br_phone_browse(const uint8_t* query, int length, int timeout_ms, br_phone_discovery_reply reply, void* context);

#if !defined(__APPLE__)
int br_phone_signature(const uint8_t* seed, uint8_t* public_key, const uint8_t* payload, int count, uint8_t* signature);
int br_phone_fingerprint(const uint8_t* public_key, uint8_t* fingerprint);
#endif
#if defined(_WIN32)
typedef struct BRPhoneWriter BRPhoneWriter;
BRPhoneWriter* br_phone_writer(const char* token);
void br_phone_publish(BRPhoneWriter* writer, const uint8_t* jpeg, int count);
void br_phone_release(BRPhoneWriter* writer);
int br_phone_seal(const uint8_t* seed, uint8_t* encrypted, int capacity);
int br_phone_unseal(const uint8_t* encrypted, int count, uint8_t* seed);
#endif

#ifdef __cplusplus
}
#endif
