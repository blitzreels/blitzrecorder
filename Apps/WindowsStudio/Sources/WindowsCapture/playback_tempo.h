#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

struct PlaybackClock {
    double rate = 1;
    double monitor = 1;
    int64_t anchor = 0;
    int64_t start = 0;
    bool enabled = false;

    void reset(int64_t source, int64_t wall) {
        anchor = source;
        start = wall;
    }

    int64_t target(int64_t wall) const {
        return anchor + static_cast<int64_t>(static_cast<double>((std::max)(int64_t{0}, wall - start)) * rate);
    }

    static bool valid(double rate, double monitor) {
        return (rate == .5 || rate == .75 || rate == 1 || rate == 1.25 || rate == 1.5 || rate == 2 || rate == 2.5) &&
               monitor >= 0 && monitor <= 1;
    }
};

class StereoTempo {
    static constexpr int hop = 480;
    static constexpr int overlap = 240;
    static constexpr int radius = 240;
    std::vector<std::int16_t> input, output, tail;
    int expected = 0;
    int64_t received = 0;
    int64_t produced = 0;

    int align() const {
        if (tail.empty()) return expected;
        double bestScore = -2;
        int best = expected;
        const int low = (std::max)(0, expected - radius);
        const int high = expected + radius;
        const auto evaluate = [&](int pos) {
            double dot = 0, power = 1;
            for (int i = 0; i < overlap * 2; i += 8) {
                for (int ch = 0; ch < 2; ++ch) {
                    const double a = tail[i + ch];
                    const double b = input[2 * pos + i + ch];
                    power += a * a + b * b;
                    dot += a * b;
                }
            }
            const double score = 2 * dot / power - std::abs(pos - expected) * 0.00002;
            if (score > bestScore) {
                best = pos;
                bestScore = score;
            }
        };
        for (int n = low; n <= high; n += 4) evaluate(n);
        const int candidate = best;
        for (int n = (std::max)(low, candidate - 3); n <= (std::min)(high, candidate + 3); ++n) evaluate(n);
        return best;
    }

    void synthesize(double rate, int frames) {
        const auto* samples = input.data() + align() * 2;
        const int mixed = tail.empty() ? 0 : (std::min)(frames, overlap);
        for (int i = 0; i < mixed * 2; ++i) {
            const int weight = i / 2;
            const int value = tail[i] * (overlap - weight) + samples[i] * weight;
            output.push_back(static_cast<std::int16_t>(value / overlap));
        }
        output.insert(output.end(), samples + mixed * 2, samples + frames * 2);
        tail.assign(samples + hop * 2, samples + (hop + overlap) * 2);
        expected += static_cast<int>(hop * rate);
        const int consume = (std::max)(0, expected - radius);
        input.erase(input.begin(), input.begin() + consume * 2);
        expected -= consume;
        produced += frames;
    }

public:
    void append(const std::int16_t* data, int frames, double rate) {
        if (frames <= 0) return;
        if (rate == 1) {
            output.insert(output.end(), data, data + frames * 2);
            return;
        }
        input.insert(input.end(), data, data + frames * 2);
        received += frames;
        while (static_cast<int>(input.size()) >= (expected + radius + hop + overlap) * 2) synthesize(rate, hop);
    }

    void finish(double rate) {
        if (rate == 1) return;
        const auto total = static_cast<int64_t>(static_cast<double>(received) / rate);
        while (produced < total) {
            input.resize((expected + radius + hop + overlap) * 2, 0);
            synthesize(rate, static_cast<int>((std::min)(int64_t{hop}, total - produced)));
        }
    }

    int ready() const { return static_cast<int>(output.size() / 2); }

    void mix(std::int16_t* samples, int frames, double gain) {
        const int count = 2 * (std::min)(frames, ready());
        for (int i = 0; i < count; ++i) {
            const int value = samples[i] + static_cast<int>(std::lround(output[i] * gain));
            samples[i] = static_cast<std::int16_t>(std::clamp(value, -32768, 32767));
        }
        output.erase(output.begin(), output.begin() + count);
    }
};
