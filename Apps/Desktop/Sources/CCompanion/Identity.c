#include "Companion.h"
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wincrypt.h>
#include <bcrypt.h>
#include <wchar.h>

typedef int (*SodiumInit)(void);
typedef int (*SeedKeypair)(unsigned char*, unsigned char*, const unsigned char*);
typedef int (*SignDetached)(unsigned char*, unsigned long long*, const unsigned char*,
                            unsigned long long, const unsigned char*);

static HMODULE pairing_module(void) {
    wchar_t file[32768];
    const DWORD capacity = sizeof(file) / sizeof(*file);
    DWORD length = GetModuleFileNameW(NULL, file, capacity);
    if (!length || length >= capacity) return NULL;
    wchar_t* slash = wcsrchr(file, L'\\');
    if (!slash) return NULL;
    slash[1] = 0;
    if (wcscat_s(file, capacity, L"Pairing\\libsodium.dll")) return NULL;
    return LoadLibraryExW(file, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
}

int br_phone_signature(const uint8_t* seed, uint8_t* public_key, const uint8_t* payload,
                       int count, uint8_t* signature) {
    if (!seed || !public_key || count < 0 || (count && !payload)) return 0;
    HMODULE library = pairing_module();
    if (!library) return 0;
    SodiumInit initialize = (SodiumInit)GetProcAddress(library, "sodium_init");
    SeedKeypair derive = (SeedKeypair)GetProcAddress(library, "crypto_sign_seed_keypair");
    SignDetached sign = (SignDetached)GetProcAddress(library, "crypto_sign_detached");
    unsigned char key[64] = {0};
    unsigned long long size = 0;
    int ok = initialize && derive && sign && initialize() >= 0 && derive(public_key, key, seed) == 0;
    if (ok && signature) ok = sign(signature, &size, payload, (unsigned long long)count, key) == 0 && size == 64;
    SecureZeroMemory(key, sizeof(key));
    FreeLibrary(library);
    return ok;
}

int br_phone_fingerprint(const uint8_t* public_key, uint8_t* fingerprint) {
    BCRYPT_ALG_HANDLE algorithm = NULL;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0))) return 0;
    int ok = BCRYPT_SUCCESS(BCryptHash(algorithm, NULL, 0, (PUCHAR)public_key, 32, fingerprint, 32));
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
}

int br_phone_seal(const uint8_t* seed, uint8_t* encrypted, int capacity) {
    DATA_BLOB input = {32, (BYTE*)seed}, output = {0};
    if (!CryptProtectData(&input, L"BlitzRecorder Camera", NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &output)) return 0;
    int length = output.cbData <= (DWORD)capacity ? (int)output.cbData : 0;
    if (length) memcpy(encrypted, output.pbData, length);
    LocalFree(output.pbData);
    return length;
}

int br_phone_unseal(const uint8_t* encrypted, int count, uint8_t* seed) {
    if (count < 1 || count > 4096) return 0;
    DATA_BLOB input = {(DWORD)count, (BYTE*)encrypted}, output = {0};
    if (!CryptUnprotectData(&input, NULL, NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &output)) return 0;
    int valid = output.cbData == 32;
    if (valid) memcpy(seed, output.pbData, 32);
    SecureZeroMemory(output.pbData, output.cbData);
    LocalFree(output.pbData);
    return valid;
}
#elif !defined(__APPLE__)
#include <openssl/evp.h>

int br_phone_signature(const uint8_t* seed, uint8_t* public_key, const uint8_t* payload,
                       int count, uint8_t* signature) {
    if (!seed || !public_key || count < 0 || (count && !payload)) return 0;
    EVP_PKEY* key = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed, 32);
    if (!key) return 0;
    size_t size = 32;
    int valid = EVP_PKEY_get_raw_public_key(key, public_key, &size) == 1 && size == 32;
    if (valid && signature) {
        size = 64;
        EVP_MD_CTX* ctx = EVP_MD_CTX_new();
        valid = ctx && EVP_DigestSignInit(ctx, NULL, NULL, NULL, key) == 1
            && EVP_DigestSign(ctx, signature, &size, payload, (size_t)count) == 1 && size == 64;
        EVP_MD_CTX_free(ctx);
    }
    EVP_PKEY_free(key);
    return valid;
}

int br_phone_fingerprint(const uint8_t* public_key, uint8_t* fingerprint) {
    unsigned int length = 0;
    return EVP_Digest(public_key, 32, fingerprint, &length, EVP_sha256(), NULL) == 1 && length == 32;
}
#endif
