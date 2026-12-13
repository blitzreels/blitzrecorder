#include "Companion.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#include <wincred.h>
#include <shellapi.h>
#include <string.h>

static wchar_t service[] = L"BlitzRecorder:BlitzReels:OAuth";
static wchar_t identity[] = L"BlitzRecorder";

int br_desktop_sha256(const uint8_t* data, size_t count, uint8_t* digest) {
    BCRYPT_ALG_HANDLE algorithm = NULL;
    if (count > UINT32_MAX || !BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0))) return 0;
    int ok = BCRYPT_SUCCESS(BCryptHash(algorithm, NULL, 0, (PUCHAR)data, (ULONG)count, digest, 32));
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
}

int br_reels_store(const uint8_t* data, int count) {
    if (!data || count <= 0 || count > CRED_MAX_CREDENTIAL_BLOB_SIZE) return 0;
    CREDENTIALW item = {0};
    item.Type = CRED_TYPE_GENERIC;
    item.TargetName = service;
    item.UserName = identity;
    item.CredentialBlob = (LPBYTE)data;
    item.CredentialBlobSize = (DWORD)count;
    item.Persist = CRED_PERSIST_LOCAL_MACHINE;
    return CredWriteW(&item, 0) != FALSE;
}

int br_reels_restore(uint8_t* data, int capacity) {
    PCREDENTIALW item = NULL;
    if (!data || capacity < 1 || !CredReadW(service, CRED_TYPE_GENERIC, 0, &item)) return 0;
    int size = item->CredentialBlobSize <= (DWORD)capacity ? (int)item->CredentialBlobSize : 0;
    if (size > 0) memcpy(data, item->CredentialBlob, size);
    CredFree(item);
    return size;
}

int br_reels_forget(void) {
    return CredDeleteW(service, CRED_TYPE_GENERIC, 0) || GetLastError() == ERROR_NOT_FOUND;
}

int br_reels_browser(const char* url) {
    if (!url || strncmp(url, "https://", 8) != 0) return 0;
    wchar_t wide[8192];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, url, -1, wide, 8192)) return 0;
    return (INT_PTR)ShellExecuteW(NULL, L"open", wide, NULL, NULL, SW_SHOWNORMAL) > 32;
}

#elif !defined(__APPLE__)
#include <openssl/evp.h>

int br_desktop_sha256(const uint8_t* data, size_t count, uint8_t* digest) {
    unsigned int length = 0;
    return EVP_Digest(data, count, digest, &length, EVP_sha256(), NULL) == 1 && length == 32;
}
#endif
