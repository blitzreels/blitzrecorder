#pragma once

#include "voice_filter.h"
#include <filesystem>
#include <memory>
#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#endif
#endif

namespace desktop_voice {

class VoiceIsolation {
    using Create = void* (*)(void*);
    using Destroy = void (*)(void*);
    using Run = float (*)(void*, float*, const float*);
    using FrameSize = int (*)();
    using Buffer = std::array<float, 480>;
    std::array<void*, 2> channels{};
    Destroy destroy = nullptr;
    Run run = nullptr;
#if defined(_WIN32)
    HMODULE library = nullptr;
#else
    void* library = nullptr;
#endif

    template<typename Function>
    Function symbol(const char* name) {
#if defined(_WIN32)
        return reinterpret_cast<Function>(GetProcAddress(library, name));
#else
        return reinterpret_cast<Function>(dlsym(library, name));
#endif
    }

public:
    static constexpr int frames = 480;
    static constexpr int delay = 2 * frames;
    using Block = std::array<PCM, frames>;

    VoiceIsolation() = default;
    VoiceIsolation(const VoiceIsolation&) = delete;
    VoiceIsolation& operator=(const VoiceIsolation&) = delete;

    ~VoiceIsolation() {
        for (auto channel : channels) if (channel) destroy(channel);
#if defined(_WIN32)
        if (library) FreeLibrary(library);
#else
        if (library) dlclose(library);
#endif
    }

    bool open() {
#if defined(_WIN32)
        std::vector<wchar_t> path(32768);
        const auto count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
        if (!count || count >= path.size()) return false;
        const auto file = std::filesystem::path(path.data()).parent_path() / L"VoiceModels" / L"blitzvoice.dll";
        library = LoadLibraryExW(file.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
#else
#if defined(__APPLE__)
        uint32_t size = 0;
        _NSGetExecutablePath(nullptr, &size);
        std::vector<char> path(size);
        if (_NSGetExecutablePath(path.data(), &size)) return false;
        const auto file = std::filesystem::canonical(path.data()).parent_path() / "VoiceModels" / "blitzvoice.dylib";
#else
        const auto file = std::filesystem::canonical("/proc/self/exe").parent_path() / "VoiceModels" / "blitzvoice.so";
#endif
        library = dlopen(file.c_str(), RTLD_NOW | RTLD_LOCAL);
#endif
        if (!library) return false;
        const auto create = symbol<Create>("rnnoise_create");
        destroy = symbol<Destroy>("rnnoise_destroy");
        run = symbol<Run>("rnnoise_process_frame");
        const auto frameSize = symbol<FrameSize>("rnnoise_get_frame_size");
        if (!create || !destroy || !run || !frameSize || frameSize() != frames) return false;
        for (auto& channel : channels) {
            channel = create(nullptr);
            if (!channel) return false;
        }
        return true;
    }

    bool apply(Block& samples) {
        Buffer buffer{};
        for (unsigned c = 0; c < channels.size(); ++c) {
            for (int i = 0; i < frames; ++i) buffer[i] = static_cast<float>(samples[i][c]);
            run(channels[c], buffer.data(), buffer.data());
            for (int i = 0; i < frames; ++i) {
                if (!std::isfinite(buffer[i])) return false;
                samples[i][c] = static_cast<std::int16_t>(std::lround(std::clamp(buffer[i], -32768.f, 32767.f)));
            }
        }
        return true;
    }
};
}
