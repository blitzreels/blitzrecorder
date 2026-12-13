#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <vector>

class MicrophoneMixer {
    struct Channel {
        std::deque<std::int16_t> queued;
        bool started = false;
    };
    std::vector<Channel> channels_;
    static constexpr std::size_t tolerance = 48000 * 2 / 4;

public:
    using Stereo = std::vector<std::int16_t>;
    explicit MicrophoneMixer(std::size_t count) : channels_(count) {}

    void append(std::size_t channel, const Stereo& packet) {
        if (packet.empty() || packet.size() % 2 != 0 || channel >= channels_.size()) return;
        auto& track = channels_[channel];
        track.started = true;
        track.queued.insert(track.queued.end(), packet.begin(), packet.end());
    }

    bool stalled() const {
        return std::any_of(channels_.begin(), channels_.end(), [](const Channel& c) {
            return c.queued.size() > 2 * 48000 * 2;
        });
    }

    std::size_t read(std::vector<Stereo>& isolated, Stereo& mixed, bool flush) {
        if (channels_.empty()) return 0;
        auto range = std::minmax_element(channels_.begin(), channels_.end(), [](const Channel& a, const Channel& b) {
            return a.queued.size() < b.queued.size();
        });
        const auto largest = range.second->queued.size();
        std::size_t samples = flush ? largest : range.first->queued.size();
        if (!flush && largest > samples + tolerance &&
            std::all_of(channels_.begin(), channels_.end(), [](const Channel& c) { return c.started; })) {
            samples = largest - tolerance;
        }
        if (!samples) return 0;
        isolated.resize(channels_.size());
        mixed.resize(samples);
        for (std::size_t i = 0; i < channels_.size(); ++i) {
            auto& data = channels_[i].queued;
            auto& output = isolated[i];
            const auto used = (std::min)(samples, data.size());
            output.assign(data.begin(), data.begin() + used);
            output.resize(samples, 0);
            data.erase(data.begin(), data.begin() + used);
        }
        for (std::size_t sample = 0; sample < samples; ++sample) {
            std::int64_t sum = 0;
            for (const auto& track : isolated) sum += track[sample];
            mixed[sample] = static_cast<std::int16_t>(sum / static_cast<std::int64_t>(isolated.size()));
        }
        return samples / 2;
    }
};
