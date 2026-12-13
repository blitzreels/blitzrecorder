#pragma once

#if defined(_WIN32)
#include "capture_common.h"
#include "windows_capture.h"
#include <windows.h>
#include <objbase.h>
#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>

namespace desktop_speech {

struct Options {
    std::wstring program;
    std::wstring model;
    std::wstring detector;
    std::wstring language;
    std::wstring prompt;
    double duration;
};

struct Track {
    std::string source;
    std::string path;
};

inline std::wstring quoted(const std::wstring& value) {
    std::wstring result(1, L'"');
    size_t escapes = 0;
    for (wchar_t c : value) {
        if (c == L'\\') {
            ++escapes;
            continue;
        }
        result.append(c == L'"' ? 2 * escapes + 1 : escapes, L'\\');
        result += c;
        escapes = 0;
    }
    result.append(2 * escapes, L'\\');
    result += L'"';
    return result;
}

class Session {
    std::vector<std::wstring> files;

public:
    Session() = default;
    Session(const Session&) = delete;
    Session& operator=(const Session&) = delete;
    ~Session() {
        for (const auto& file : files) DeleteFileW(file.c_str());
    }

    struct Job {
        const Options& options;
        const Track& input;
    };

    std::string wavPath;
    std::string outJson;

    std::string transcribe(const Job& job) {
        std::error_code error;
        const auto folder = std::filesystem::temp_directory_path(error);
        GUID guid{};
        wchar_t id[40]{};
        if (error || FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) {
            return "Cannot create temporary files for transcription.";
        }
        const auto prefix = (folder / (std::wstring(L"BlitzRecorder-") + id)).wstring();
        const auto wav = prefix + L".wav";
        const auto json = prefix + L".json";
        files.push_back(wav);
        files.push_back(json);
        wavPath = br::wideToUtf8(wav.c_str());
        outJson = br::wideToUtf8(json.c_str());
        if (br_export_wav_16k(job.input.path.c_str(), wavPath.c_str()) != 0) {
            return "Could not read the selected audio track.";
        }
        const auto& settings = job.options;
        auto arguments = desktop_speech::quoted(settings.program) + L" -m " + desktop_speech::quoted(settings.model)
            + L" -f " + desktop_speech::quoted(wav) + L" -ojf -np -l " + desktop_speech::quoted(settings.language)
            + L" -of " + desktop_speech::quoted(prefix);
        arguments += L" --vad -vt 0.35 -vp 180 -vm " + desktop_speech::quoted(settings.detector);
        if (!settings.prompt.empty()) arguments += L" --prompt " + desktop_speech::quoted(settings.prompt);
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        PROCESS_INFORMATION process{};
        if (!CreateProcessW(settings.program.c_str(), arguments.data(), nullptr, nullptr, FALSE,
                            CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process)) {
            return "Failed to launch the local speech model.";
        }
        const auto timeout = static_cast<DWORD>(std::clamp(settings.duration * 4000, 600000.0, 86400000.0));
        DWORD exitCode = 1;
        if (WaitForSingleObject(process.hProcess, timeout) == WAIT_OBJECT_0) {
            GetExitCodeProcess(process.hProcess, &exitCode);
        } else {
            TerminateProcess(process.hProcess, 1);
            WaitForSingleObject(process.hProcess, 5000);
        }
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        if (exitCode != 0 || !br::fileExistsUtf8(outJson.c_str())) {
            return "The speech model could not transcribe this audio. Try a smaller model or a different audio source.";
        }
        return {};
    }
};
}
#endif
