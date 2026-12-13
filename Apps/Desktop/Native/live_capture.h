#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <utility>
#include <vector>

namespace br {

class LiveCapture {
public:
    struct Packet {
        bool system;
        double start;
        std::vector<std::int16_t> pcm;
    };

    struct Screen {
        std::uint32_t width = 0;
        std::uint32_t height = 0;
        double time = 0;
        std::vector<unsigned char> bgra;
    };

    void begin(bool listen, bool read) {
        enabled_ = false;
        visual_ = false;
        std::lock_guard<std::mutex> guard(lock_);
        streams_ = {};
        screen_ = {};
        next_ = 0;
        if (listen) {
            for (auto& stream : streams_) stream.buffer.resize(limit * 2);
        }
        enabled_ = listen;
        visual_ = read;
    }

    void push(bool system, const std::int16_t* pcm, std::size_t frames, std::int64_t now) {
        if (!enabled_ || !frames || now < 0 || !pcm) return;
        std::lock_guard<std::mutex> guard(lock_);
        if (!enabled_) return;
        Stream& stream = streams_[system ? 1 : 0];
        const double seconds = static_cast<double>(now) / 10000000;
        if (frames >= limit) {
            stream.start = seconds + static_cast<double>(frames - limit) / 48000;
            stream.first = 0;
            stream.size = limit;
            std::copy_n(pcm + 2 * (frames - limit), 2 * limit, stream.buffer.data());
            return;
        }
        if (stream.size == 0) stream.start = seconds;
        if (stream.size + frames > limit) {
            const auto overflow = stream.size + frames - limit;
            stream.first = (stream.first + overflow) % limit;
            stream.size -= overflow;
            stream.start += static_cast<double>(overflow) / 48000;
        }
        const auto at = (stream.first + stream.size) % limit;
        const auto count = (std::min)(frames, limit - at);
        std::copy_n(pcm, count * 2, stream.buffer.data() + at * 2);
        if (frames > count) std::copy_n(pcm + count * 2, (frames - count) * 2, stream.buffer.data());
        stream.size += frames;
    }

    std::vector<Packet> drain() {
        std::vector<Packet> result;
        std::lock_guard<std::mutex> guard(lock_);
        for (auto& stream : streams_) {
            if (!stream.size) continue;
            Packet packet{&stream == &streams_[1], stream.start, {}};
            packet.pcm.resize(stream.size * 2);
            const auto count = (std::min)(stream.size, limit - stream.first);
            std::copy_n(stream.buffer.data() + stream.first * 2, 2 * count, packet.pcm.data());
            if (stream.size > count) {
                std::copy_n(stream.buffer.data(), 2 * (stream.size - count), packet.pcm.data() + count * 2);
            }
            result.push_back(std::move(packet));
            stream.first = stream.size = 0;
        }
        return result;
    }

    void frame(const std::uint8_t* pixels, std::uint32_t stride, std::uint32_t width,
               std::uint32_t height, std::int64_t now) {
        if (!visual_ || !pixels || now < next_ || width < 2 || height < 2 ||
            width > 32768 || height > 32768 || stride < width * 4) return;
        next_ = now + 8000000;
        const double scale = (std::min)({1., 1600. / width, 1080. / height});
        Screen screen;
        screen.time = static_cast<double>(now) / 10000000;
        screen.width = (std::max)(2u, static_cast<std::uint32_t>(width * scale));
        screen.height = (std::max)(2u, static_cast<std::uint32_t>(height * scale));
        screen.bgra.resize(screen.width * screen.height * 4);
        for (std::uint32_t y = 0; y < screen.height; ++y) {
            auto* dest = screen.bgra.data() + y * screen.width * 4;
            const auto* row = pixels + static_cast<std::size_t>(y * height / screen.height) * stride;
            if (screen.width == width) std::memcpy(dest, row, width * 4);
            else for (std::uint32_t x = 0; x < screen.width; ++x) {
                std::memcpy(dest + x * 4, row + x * width / screen.width * 4, 4);
            }
        }
        std::lock_guard<std::mutex> guard(lock_);
        if (visual_) screen_ = std::move(screen);
    }

    Screen snapshot() {
        std::lock_guard<std::mutex> guard(lock_);
        return screen_;
    }

private:
    static constexpr std::size_t limit = 48000 * 20;
    struct Stream {
        std::vector<std::int16_t> buffer;
        double start = 0;
        std::size_t first = 0;
        std::size_t size = 0;
    };
    std::mutex lock_;
    std::atomic<bool> enabled_{false};
    std::atomic<bool> visual_{false};
    std::atomic<std::int64_t> next_{0};
    std::array<Stream, 2> streams_;
    Screen screen_;
};

inline LiveCapture liveCapture;

}
