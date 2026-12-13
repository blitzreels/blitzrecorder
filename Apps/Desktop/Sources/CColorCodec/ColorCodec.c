#include "ColorCodec.h"

#if defined(__APPLE__)
#include <compression.h>
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif

size_t br_color_transfer(BRColorData data) {
    if (!data.input || !data.output || !data.inputSize || !data.outputSize) return 0;
#if defined(__APPLE__)
    if (data.encode)
        return compression_encode_buffer(data.output, data.outputSize, data.input, data.inputSize, NULL, COMPRESSION_LZFSE);
    return compression_decode_buffer(data.output, data.outputSize, data.input, data.inputSize, NULL, COMPRESSION_LZFSE);
#else
    typedef size_t (*Codec)(uint8_t*, size_t, const uint8_t*, size_t, void*);
    const char* name = data.encode ? "lzfse_encode_buffer" : "lzfse_decode_buffer";
#if defined(_WIN32)
    wchar_t file[32768];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, data.library, -1, file, 32768)) return 0;
    HMODULE handle = LoadLibraryExW(file, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32 | LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR);
    if (!handle) return 0;
    Codec codec = (Codec)GetProcAddress(handle, name);
#else
    void* handle = dlopen(data.library, RTLD_LOCAL | RTLD_NOW);
    if (!handle) return 0;
    Codec codec = (Codec)dlsym(handle, name);
#endif
    size_t count = codec ? codec(data.output, data.outputSize, data.input, data.inputSize, NULL) : 0;
#if defined(_WIN32)
    FreeLibrary(handle);
#else
    dlclose(handle);
#endif
    return count;
#endif
}
