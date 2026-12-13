#pragma once

#include "desktop_render.h"
#include <array>
#include <cstring>
#include <filesystem>
#include <fstream>

using MusicHeader = std::array<unsigned char, 44>;

inline MusicHeader musicHeader(std::uint32_t bytes) {
    MusicHeader data = {'R','I','F','F', 0,0,0,0, 'W','A','V','E','f','m','t',' ',
        16,0,0,0, 1,0,2,0, 128,187,0,0, 0,238,2,0, 4,0,16,0, 'd','a','t','a', 0,0,0,0};
    for (int i = 0; i < 4; ++i) {
        data[4 + i] = static_cast<unsigned char>((bytes + 36) >> (8 * i));
        data[40 + i] = static_cast<unsigned char>(bytes >> (8 * i));
    }
    return data;
}

inline int64_t editedFrame(int64_t hns, const std::vector<br_kept_range>& ranges) {
    int64_t edited = ranges.empty() ? (std::max)(int64_t{0}, hns) : 0;
    for (const auto& range : ranges) {
        if (range.take_start_hns >= hns) break;
        edited += (std::min)(range.take_end_hns, hns) - range.take_start_hns;
    }
    return std::llround(static_cast<double>(edited) * 0.0048);
}

class MusicTrack {
    std::ifstream input;
    int64_t frames = 0;
    int64_t next = 0;
    int64_t end = 0;
    int64_t total = 0;
    std::vector<std::int16_t> buffer;
    std::vector<DuckRange> ducking;
    std::size_t duckIndex = 0;

public:
    bool open(const std::filesystem::path& path) {
        input = std::ifstream(path, std::ios::binary | std::ios::ate);
        frames = 0;
        if (!input) return false;
        const auto bytes = static_cast<std::streamoff>(input.tellg()) - 44;
        if (bytes < 4 || bytes % 4 != 0 || bytes > 4294967251LL) return false;
        MusicHeader data{};
        input.seekg(0);
        if (!input.read(reinterpret_cast<char*>(data.data()), data.size()) ||
            data != musicHeader(static_cast<std::uint32_t>(bytes))) return false;
        frames = bytes / 4;
        return true;
    }

    void setDucking(const std::vector<DuckRange>& ranges) {
        ducking = ranges;
        duckIndex = 0;
    }

    void seek(int64_t frame, int64_t limit, int64_t duration) {
        duckIndex = 0;
        next = frame;
        end = limit;
        total = duration;
        input.clear();
    }

    bool active() const { return frames > 0 && next < end; }

    int read(std::int16_t* output, int requested, double gain) {
        if (!active()) return 0;
        const int count = static_cast<int>((std::min)(int64_t{requested}, end - next));
        buffer.resize(static_cast<size_t>(count) * 2);
        int completed = 0;
        while (completed < count) {
            const int64_t cursor = (next + completed) % frames;
            const auto part = static_cast<int>((std::min)(int64_t{count - completed}, frames - cursor));
            input.seekg(44 + cursor * 4);
            if (!input.read(reinterpret_cast<char*>(buffer.data() + completed * 2), part * 4)) {
                frames = 0;
                return -1;
            }
            completed += part;
        }
        const int64_t fadeFrames = std::clamp(total, int64_t{1}, int64_t{36000});
        for (int i = 0; i < count; ++i) {
            const double time = static_cast<double>(next + i) / 48000;
            while (duckIndex < ducking.size() && time >= ducking[duckIndex].end) ++duckIndex;
            const double volume = duckIndex < ducking.size() ? gain * ducking[duckIndex].gain(time) : gain;
            const double level = volume * std::clamp(static_cast<double>(total - next - i) / fadeFrames, 0.0, 1.0);
            for (int j = 2 * i; j < 2 * i + 2; ++j) {
                const int sum = output[j] + scaledAudio(buffer[j], level);
                output[j] = static_cast<std::int16_t>(std::clamp(sum, -32768, 32767));
            }
        }
        next += count;
        return count;
    }
};
