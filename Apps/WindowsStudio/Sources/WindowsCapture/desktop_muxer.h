#pragma once

#if defined(_WIN32)
#include <windows.h>
#include <objbase.h>
#include <filesystem>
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

template <class WriteAudio>
bool finish(const std::wstring& video, const std::string& format, int bitrate, bool audio, WriteAudio write) {
    std::wstring module(32768, L'\0');
    DWORD length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    if (!length || length >= module.size()) return false;
    module.resize(length);
    const auto executable = std::filesystem::path(module).parent_path() / L"muxer" / L"ffmpeg.exe";
    GUID guid{};
    wchar_t key[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, key, 40)) return false;
    const auto output = video + L"." + key + L".tmp";
    std::wstring command = L"\"" + executable.wstring() + L"\" -v error -n -nostdin -i \"" + video + L"\"";
    if (audio) {
        command += L" -f s16le -ar 48000 -ac 2 -i pipe:0 -c:a aac -b:a " + std::to_wstring(bitrate);
    }
    command += audio ? L" -map 0:v:0 -map 1:a:0" : L" -map 0:v:0";
    command += L" -c:v copy -movflags +faststart -f ";
    command += format == "mov" ? L"mov" : format == "m4v" ? L"ipod" : L"mp4";
    command += L" \"" + output + L"\"";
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
    const bool sent = !audio || write(writer.get());
    writer.reset();
    DWORD code = 1;
    if (WaitForSingleObject(child.get(), INFINITE) == WAIT_OBJECT_0 && sent &&
        GetExitCodeProcess(child.get(), &code) && code == 0 &&
        MoveFileExW(output.c_str(), video.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return true;
    DeleteFileW(output.c_str());
    return false;
}
}
#endif
