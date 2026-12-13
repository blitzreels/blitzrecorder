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
    std::string voicePath;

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
        const auto activity = json + L".vad";
        const auto voices = json + L".voices";
        files.push_back(activity);
        files.push_back(voices);
        voicePath = br::wideToUtf8(voices.c_str());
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
        if (!run({settings.program, arguments, settings.duration}) || !br::fileExistsUtf8(outJson.c_str())) {
            return "The speech model could not transcribe this audio. Try a smaller model or a different audio source.";
        }
        std::vector<wchar_t> path(32768);
        const auto length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
        if (!length || length >= path.size()) return "Unable to locate the local voice model.";
        const auto directory = std::filesystem::path(std::wstring(path.data(), length)).parent_path() / L"Portrait";
        const auto tool = (directory / L"speaker.exe").wstring();
        const auto model = (directory / L"wespeaker.onnx").wstring();
        const auto command = desktop_speech::quoted(tool) + L" " + desktop_speech::quoted(wav)
            + L" " + desktop_speech::quoted(activity) + L" " + desktop_speech::quoted(voices)
            + L" " + desktop_speech::quoted(model);
        if (!run({tool, command, settings.duration}) || br::fileSizeUtf8(voicePath.c_str()) < 2) {
            return "The local voice model could not separate the speakers.";
        }
        return {};
    }

private:
    struct Launch {
        std::wstring program;
        std::wstring arguments;
        double duration;
    };

    static bool run(Launch job) {
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        PROCESS_INFORMATION process{};
        if (!CreateProcessW(job.program.c_str(), job.arguments.data(), nullptr, nullptr, FALSE,
                            CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process)) {
            return false;
        }
        const auto timeout = static_cast<DWORD>(std::clamp(job.duration * 4000, 600000.0, 86400000.0));
        DWORD exitCode = 1;
        if (WaitForSingleObject(process.hProcess, timeout) == WAIT_OBJECT_0) {
            GetExitCodeProcess(process.hProcess, &exitCode);
        } else {
            TerminateProcess(process.hProcess, 1);
            WaitForSingleObject(process.hProcess, 5000);
        }
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        return exitCode == 0;
    }
};
}
#endif
