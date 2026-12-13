#pragma once

#if defined(_WIN32)
#include <windows.h>
#include <objbase.h>
#include "recording_fragments.h"
#include <algorithm>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

namespace desktop_muxer {

struct Close {
    void operator()(HANDLE value) const {
        if (value != INVALID_HANDLE_VALUE) CloseHandle(value);
    }
};
using Handle = std::unique_ptr<void, Close>;

inline bool send(HANDLE pipe, const void* data, DWORD size) {
    auto bytes = static_cast<const unsigned char*>(data);
    while (size) {
        DWORD written = 0;
        if (!WriteFile(pipe, bytes, size, &written, nullptr) || !written) return false;
        size -= written;
        bytes += written;
    }
    return true;
}

inline std::filesystem::path executablePath() {
    std::wstring module(32768, L'\0');
    DWORD length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    if (!length || length >= module.size()) return {};
    module.resize(length);
    return std::filesystem::path(module).parent_path() / L"muxer" / L"ffmpeg.exe";
}

template <class WriteInput>
bool convert(const std::wstring& arguments, WriteInput write) {
    const auto executable = executablePath();
    if (executable.empty()) return false;
    std::wstring command = L"\"" + executable.wstring() + L"\" -v error -n -nostdin " + arguments;
    if (command.size() >= 32767) return false;

    SECURITY_ATTRIBUTES security{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
    HANDLE readEnd = nullptr, writeEnd = nullptr;
    if (!CreatePipe(&readEnd, &writeEnd, &security, 65536)) return false;
    Handle input(readEnd), writer(writeEnd);
    Handle sink(CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &security,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (sink.get() == INVALID_HANDLE_VALUE || !SetHandleInformation(writer.get(), HANDLE_FLAG_INHERIT, 0)) return false;

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    if (!size) return false;
    std::vector<unsigned char> storage(size);
    STARTUPINFOEXW start{};
    start.StartupInfo.cb = sizeof(start);
    start.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    start.StartupInfo.hStdInput = input.get();
    start.StartupInfo.hStdOutput = start.StartupInfo.hStdError = sink.get();
    start.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    if (!InitializeProcThreadAttributeList(start.lpAttributeList, 1, 0, &size)) return false;
    HANDLE handles[] = {input.get(), sink.get()};
    PROCESS_INFORMATION process{};
    const bool launched = UpdateProcThreadAttribute(start.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                                    handles, sizeof(handles), nullptr, nullptr) &&
        CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr, TRUE,
                       CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr, &start.StartupInfo, &process);
    DeleteProcThreadAttributeList(start.lpAttributeList);
    if (!launched) return false;
    Handle child(process.hProcess), thread(process.hThread);
    input.reset();
    const bool sent = write(writer.get());
    writer.reset();
    DWORD code = 1;
    return WaitForSingleObject(child.get(), INFINITE) == WAIT_OBJECT_0 && sent &&
        GetExitCodeProcess(child.get(), &code) && code == 0;
}

template <class Recipe, class Frames>
bool encode(const std::wstring& video, const Recipe& recipe, unsigned width, unsigned height, Frames frames) {
    std::wstring args = L"-f rawvideo -pix_fmt bgra -s " + std::to_wstring(width) + L"x" + std::to_wstring(height) +
        L" -r " + std::to_wstring(recipe.fps) + L" -i pipe:0 -an ";
    if (recipe.videoCodec == "prores") {
        if (recipe.outputFormat != "mov") return false;
        args += L"-c:v prores_ks -profile:v 2 -pix_fmt yuv422p10le -threads 4 -f mov";
    } else {
        args += L"-c:v libkvazaar -kvazaar-params preset=ultrafast,threads=4,owf=1 -tag:v hvc1 -b:v " +
            std::to_wstring(recipe.videoBitrate) + L" -pix_fmt yuv420p -f mp4";
    }
    return convert(args + L" \"" + video + L"\"", frames);
}

inline bool verify(const std::wstring& video, double duration) {
    const auto seek = std::to_wstring((std::max)(0.0, duration - 0.12));
    return convert(L"-xerror -abort_on empty_output -ss " + seek + L" -i \"" + video +
                   L"\" -map 0:v:0 -frames:v 1 -f null -", [](HANDLE) { return true; });
}

template <class Recipe, class WriteAudio>
bool finish(const std::wstring& video, const Recipe& recipe, bool audio, double duration, WriteAudio write) {
    GUID guid{};
    wchar_t key[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, key, 40)) return false;
    const auto output = video + L"." + key + L".tmp";
    std::wstring command = L"-i \"" + video + L"\"";
    if (audio) {
        command += L" -f s16le -ar 48000 -ac 2 -i pipe:0 -c:a aac -b:a " + std::to_wstring(recipe.audioBitrate);
        if (recipe.speedTenths != 10) {
            command += L" -af atempo=" + std::to_wstring(recipe.rate()) +
                       L",apad,atrim=duration=" + std::to_wstring(duration);
        }
    }
    command += audio ? L" -map 0:v:0 -map 1:a:0" : L" -map 0:v:0";
    command += L" -c:v copy -movflags +faststart -f ";
    if (recipe.outputFormat == "m4v" && recipe.videoCodec == "hevc") command += L"mp4 -brand \"M4V \"";
    else command += recipe.outputFormat == "mov" ? L"mov" : recipe.outputFormat == "m4v" ? L"ipod" : L"mp4";
    command += L" \"" + output + L"\"";
    if (convert(command, [&](HANDLE pipe) { return !audio || write(pipe); }) &&
        MoveFileExW(output.c_str(), video.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
    DeleteFileW(output.c_str());
    return false;
}

inline bool recover(const std::filesystem::path& input, const std::filesystem::path& output) {
    std::ifstream stream(input, std::ios::binary);
    uint64_t bytes = completeFragments(stream);
    if (!bytes) return false;
    const bool audio = input.extension() == L".m4a";
    std::wstring command = L"-protocol_whitelist pipe -f mov -i pipe:0 -map ";
    command += audio ? L"0:a:0" : L"0:v:0";
    command += L" -c copy -map_metadata -1 -movflags +faststart -f ";
    command += audio ? L"ipod" : L"mp4";
    command += L" \"" + output.wstring() + L"\"";
    const bool ok = convert(command, [&](HANDLE pipe) {
        std::vector<char> buffer(262144);
        while (bytes) {
            const auto count = static_cast<DWORD>((std::min)(bytes, static_cast<uint64_t>(buffer.size())));
            if (!stream.read(buffer.data(), count) || !send(pipe, buffer.data(), count)) return false;
            bytes -= count;
        }
        return true;
    });
    if (!ok) DeleteFileW(output.c_str());
    return ok;

}
}
#endif
