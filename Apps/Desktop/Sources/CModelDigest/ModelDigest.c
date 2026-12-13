#include "ModelDigest.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
typedef BCRYPT_HASH_HANDLE Digest;
static FILE* open_binary(const char* path) {
    wchar_t* name = malloc(32768 * sizeof(wchar_t));
    if (!name) return NULL;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, name, 32768);
    FILE* file = count ? _wfopen(name, L"rb") : NULL;
    free(name);
    return file;
}
static int compute(FILE* file, unsigned char* output) {
    BCRYPT_ALG_HANDLE algorithm = NULL;
    Digest digest = NULL;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0))) return 0;
    int ok = BCRYPT_SUCCESS(BCryptCreateHash(algorithm, &digest, NULL, 0, NULL, 0, 0));
    unsigned char bytes[32768];
    size_t read;
    while (ok && (read = fread(bytes, 1, sizeof(bytes), file))) {
        ok = BCRYPT_SUCCESS(BCryptHashData(digest, bytes, (ULONG)read, 0));
    }
    ok = ok && BCRYPT_SUCCESS(BCryptFinishHash(digest, output, 32, 0));
    if (digest) BCryptDestroyHash(digest);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
}
#else
static FILE* open_binary(const char* path) { return fopen(path, "rb"); }

#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
static int compute(FILE* file, unsigned char* output) {
    CC_SHA256_CTX digest;
    if (!CC_SHA256_Init(&digest)) return 0;
    unsigned char bytes[32768];
    size_t read;
    while ((read = fread(bytes, 1, sizeof(bytes), file))) {
        if (!CC_SHA256_Update(&digest, bytes, (CC_LONG)read)) return 0;
    }
    return CC_SHA256_Final(output, &digest);
}
#else
#include <openssl/evp.h>
static int compute(FILE* file, unsigned char* output) {
    EVP_MD_CTX* digest = EVP_MD_CTX_new();
    if (!digest) return 0;
    int ok = EVP_DigestInit_ex(digest, EVP_sha256(), NULL);
    unsigned char bytes[32768];
    size_t read;
    while (ok && (read = fread(bytes, 1, sizeof(bytes), file))) {
        ok = EVP_DigestUpdate(digest, bytes, read);
    }
    unsigned int length = 0;
    ok = ok && EVP_DigestFinal_ex(digest, output, &length) && length == 32;
    EVP_MD_CTX_free(digest);
    return ok;
}
#endif
#endif

int br_media_sha256(const char* path, unsigned char* bytes) {
    if (!path || !bytes) return 0;
    FILE* file = open_binary(path);
    if (!file) return 0;
    int ok = compute(file, bytes) && feof(file) && !ferror(file);
    fclose(file);
    return ok;
}

int br_model_matches_sha256(const char* path, const char* sha256) {
    if (!sha256 || strlen(sha256) != 64) return 0;
    unsigned char bytes[32];
    if (!br_media_sha256(path, bytes)) return 0;
    const char* hex = "0123456789abcdef";
    for (size_t i = 0; i < 32; ++i) {
        if (hex[bytes[i] >> 4] != sha256[2*i] || hex[bytes[i] & 15] != sha256[2*i+1]) return 0;
    }
    return 1;
}
