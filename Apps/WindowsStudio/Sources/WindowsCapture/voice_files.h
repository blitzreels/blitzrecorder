#pragma once

#include "../../../Desktop/Native/voice_cleanup.h"
#include "capture_common.h"
#include "compose_export.h"

#include <atomic>
#include <mutex>

class VoiceFiles {
    struct Result {
        std::string token;
        desktop_voice::Options settings;
        std::string file;
        std::filesystem::file_time_type modified;
        std::uintmax_t bytes;
    };
    std::mutex worker;
    std::mutex results;
    std::filesystem::path folder;
    std::vector<Result> files;
    const std::string original;
    std::atomic<bool> cancelled{false};

    static std::string uniqueId() {
        GUID guid{};
        wchar_t id[40]{};
        if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) return {};
        return br::wideToUtf8(id).substr(1,36);
    }

    bool current(const Result& item) const {
        std::error_code error;
        const std::filesystem::path source(br::utf8ToWide(original));
        return std::filesystem::last_write_time(source, error) == item.modified && !error &&
               std::filesystem::file_size(source, error) == item.bytes && !error &&
               br::fileExistsUtf8(item.file.c_str());
    }

public:
    explicit VoiceFiles(const std::string& path) : original(path) {}

    ~VoiceFiles() {
        std::error_code error;
        if (!folder.empty()) std::filesystem::remove_all(folder, error);
    }

    void cancel() { cancelled.store(true); }

    std::string path(const std::string& token) {
        if (token.empty()) return original;
        std::lock_guard<std::mutex> lock(results);
        for (const auto& file : files) {
            if (file.token == token && current(file)) return file.file;
        }
        return {};
    }

    std::string prepare(const desktop_voice::Options& options, std::function<void(double)> progress) {
        std::lock_guard<std::mutex> operation(worker);
        if (cancelled.load() || !std::isfinite(options.strength) || options.strength < 0 || options.strength > 1) return {};
        {
            std::lock_guard<std::mutex> lock(results);
            for (const auto& file : files) {
                if (options.strength == file.settings.strength && options.enhance == file.settings.enhance &&
                    options.normalize == file.settings.normalize && options.isolate == file.settings.isolate && current(file)) return file.token;
            }
        }
        const auto token = uniqueId();
        if (token.empty()) return {};
        if (folder.empty()) {
            const auto temp = std::filesystem::temp_directory_path() / ("BlitzRecorder-voice-" + token);
            if (!std::filesystem::create_directory(temp)) return {};
            folder = temp;
        }
        const auto target = folder / (token + ".wav");
        const auto source = std::filesystem::path(br::utf8ToWide(original));
        Result file{token, options, br::wideToUtf8(target.c_str()), std::filesystem::last_write_time(source),
                    std::filesystem::file_size(source)};
        struct Input {
            std::filesystem::path wav;
            ~Input() {
                std::error_code error;
                std::filesystem::remove(wav, error);
            }
        } input{folder / "input.wav"};
        if (!importDesktopMusic(original.c_str(), br::wideToUtf8(input.wav.c_str()).c_str()) || cancelled.load()) return {};
        if (!desktop_voice::process({input.wav, target, options, [&](double amount) {
            if (cancelled.load()) return false;
            progress(amount);
            return true;
        }}) || !current(file)) {
            std::error_code error;
            std::filesystem::remove(target, error);
            return {};
        }
        std::lock_guard<std::mutex> lock(results);
        files.push_back(file);
        return token;
    }
};
