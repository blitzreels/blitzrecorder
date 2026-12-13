#pragma once

#if defined(_WIN32)
#include "capture_common.h"
#include "desktop_muxer.h"

#include <optional>
#include <stdexcept>
#include <utility>

namespace recording_recovery {
namespace fs = std::filesystem;
using Handle = desktop_muxer::Handle;
constexpr auto marker = L".blitzrecorder-recording";
constexpr auto receipt = L".blitzrecorder-recovered";
constexpr auto pointer = L".blitzrecorder-cursor.jsonl";

inline bool plain(const fs::path& path, bool directory = false) {
    const auto flags = GetFileAttributesW(path.c_str());
    return flags != INVALID_FILE_ATTRIBUTES && !(flags & FILE_ATTRIBUTE_REPARSE_POINT)
        && static_cast<bool>(flags & FILE_ATTRIBUTE_DIRECTORY) == directory;
}

inline Handle saveNew(const fs::path& path, const std::string& value) {
    Handle handle(CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_DELETE, nullptr,
                              CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (handle.get() == INVALID_HANDLE_VALUE) return {};
    if (!desktop_muxer::send(handle.get(), value.data(), static_cast<DWORD>(value.size()))
        || !FlushFileBuffers(handle.get())) {
        DeleteFileW(path.c_str());
        return {};
    }
    return handle;
}

class Recording {
    fs::path path_;
    Handle handle_;
public:
    bool begin(const std::string& take) {
        path_ = fs::path(br::utf8ToWide(take)) / marker;
        handle_ = saveNew(path_, br::newTakeId());
        return handle_ != nullptr;
    }
    bool finish() {
        if (!handle_) return true;
        const bool ok = DeleteFileW(path_.c_str()) != FALSE;
        handle_.reset();
        return ok;
    }
};

struct Result {
    std::string directory;
    std::string error;
    std::vector<std::string> notes;
};

inline bool numbered(const std::wstring& name, const std::wstring& start, const std::wstring& end) {
    if (name.size() <= start.size() + end.size() || name.size() > start.size() + end.size() + 5) return false;
    return name.compare(0, start.size(), start) == 0 &&
           name.compare(name.size() - end.size(), end.size(), end) == 0 &&
           name.find_first_not_of(L"0123456789", start.size()) == name.size() - end.size();
}

inline void restorePointer(const fs::path& folder, const fs::path& stage) {
    const auto saved = folder / L"cursor-track.json";
    const auto target = stage / L"cursor-track.json";
    if (plain(saved)) {
        fs::copy_file(saved, target);
        return;
    }
    const auto log = folder / pointer;
    if (!plain(log)) return;
    std::ifstream input(log, std::ios::binary);
    std::ofstream output(target, std::ios::binary);
    output << "{\"version\":2,\"samples\":[";
    bool first = true;
    char line[256];
    while (input.getline(line, sizeof(line))) {
        const std::string row(line);
        if (row.empty() || row.back() != '}' || row.compare(0, 8, "{\"time\":") != 0) break;
        if (!first) output << ',';
        output << row;
        first = false;
    }
    output << "]}";
}

inline void rebuild(const fs::path& folder, const fs::path& stage, Result& result) {
    bool video = false;
    for (const auto& entry : fs::directory_iterator(folder)) {
        const auto& file = entry.path();
        const auto name = file.filename().wstring();
        if (!plain(file)) continue;
        if (name != L"screen.mp4" && name != L"camera.mp4" && name != L"audio.m4a" && name != L"system-audio.m4a"
            && !numbered(name, L"camera-", L".mp4") && !numbered(name, L"microphone-", L".m4a")) continue;
        if (!desktop_muxer::recover(file, stage / name)) {
            result.notes.push_back(br::wideToUtf8(name.c_str()) + " could not be recovered.");
            continue;
        }
        if (name == L"screen.mp4" || name == L"camera.mp4") video = true;
    }
    if (!video) throw std::runtime_error("No complete video frames were found.");
    const auto project = folder / L"project.blitzrecorder.json";
    if (plain(project) && fs::file_size(project) < 32 * 1024 * 1024)
        fs::copy_file(project, stage / project.filename());
    restorePointer(folder, stage);
    const auto path = br::wideToUtf8(stage.c_str());
    if (!br::syncTakeSidecarsFromDisk(path.c_str())) throw std::runtime_error("Could not save the recovered project.");
}

template <class SetName>
std::optional<Result> tryFolder(const fs::path& folder, SetName setName) {
    const auto lock = folder / marker;
    if (!plain(folder, true) || !plain(lock) || plain(folder / receipt)) return std::nullopt;
    Handle file(CreateFileW(lock.c_str(), GENERIC_READ, 0, nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
    if (file.get() == INVALID_HANDLE_VALUE) return std::nullopt;
    char data[37]{};
    DWORD length = 0;
    if (!ReadFile(file.get(), data, 37, &length, nullptr) || length != 36) return std::nullopt;
    const std::string id(data, 36);
    if (id.find_first_not_of("0123456789abcdefABCDEF-") != std::string::npos) return std::nullopt;
    Result result;
    result.directory = br::wideToUtf8(folder.c_str());
    const auto target = folder.parent_path() / (folder.filename().wstring() + L"-recovered-" + br::utf8ToWide(id.substr(0, 8)));
    const auto stage = folder.parent_path() / (L".recovering-" + br::utf8ToWide(br::newTakeId()));
    bool created = false;
    try {
        if (plain(target, true) && plain(target / receipt)) {
            std::ifstream previous(target / receipt, std::ios::binary);
            std::string token;
            previous >> token;
            if (token != id) throw std::runtime_error("The recovery destination already exists.");
        } else {
            created = fs::create_directory(stage);
            if (!created) throw std::runtime_error("Could not prepare recovery.");
            rebuild(folder, stage, result);
            if (!setName(br::wideToUtf8(stage.c_str()))) throw std::runtime_error("The project could not be reopened.");
            if (!saveNew(stage / receipt, id)) throw std::runtime_error("Could not save the recovery result.");
            if (!MoveFileExW(stage.c_str(), target.c_str(), MOVEFILE_WRITE_THROUGH))
                throw std::runtime_error("Could not move the recovered project into Library.");
            created = false;
        }
        result.directory = br::wideToUtf8(target.c_str());
        if (!saveNew(folder / receipt, id)) result.notes.push_back("The original folder could not be marked as recovered.");
    } catch (const fs::filesystem_error&) {
        result.error = "Check that the folder is writable and the disk has room for a copy.";
    } catch (const std::exception& error) {
        result.error = error.what();
    }
    if (created) {
        std::error_code ec;
        fs::remove_all(stage, ec);
    }
    return result;
}

template <class SetName>
std::vector<Result> scan(const std::string& root, SetName setName) {
    std::vector<Result> results;
    std::error_code ec;
    fs::directory_iterator directory(br::utf8ToWide(root), ec);
    for (; !ec && directory != fs::directory_iterator{}; directory.increment(ec)) {
        const auto& folder = directory->path();
        if (folder.filename().wstring().compare(0, 5, L"take-") != 0) continue;
        if (auto result = tryFolder(folder, setName)) results.push_back(std::move(*result));
    }
    return results;
}
}
#endif
