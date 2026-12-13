#pragma once

#include "voice_filter.h"
#include <numeric>
#include <optional>

namespace desktop_voice {

constexpr int segment = 64;
constexpr float ceiling = 0.84f;
using Slice = std::array<Stereo, segment>;

inline float gain(double dB) { return static_cast<float>(std::pow(10.0, dB / 20)); }
inline double decibels(double power) { return 10 * std::log10(std::max(power, 1e-12)); }
inline float smoothing(double seconds, int frames) {
    return static_cast<float>(1 - std::exp(-frames / (seconds * sampleRate)));
}

struct Biquad {
    double b0, b1, b2, a1, a2;
    double z1 = 0, z2 = 0;

    static Biquad highPass(double hz, double q) {
        const double w = 2 * pi * hz / sampleRate, c = std::cos(w);
        const double a = std::sin(w) / (2 * q), scale = 1 / (1 + a);
        const double half = (1 + c) * scale / 2;
        return {half, -2 * half, half, -2 * c * scale, (1 - a) * scale};
    }

    static Biquad peak(double hz, double db, double q) {
        const double w = 2 * pi * hz / sampleRate, amplitude = std::pow(10., db / 40);
        const double a = std::sin(w) / (2 * q), scale = 1 / (1 + a / amplitude);
        const double center = -2 * std::cos(w) * scale;
        return {(1 + a * amplitude) * scale, center, (1 - a * amplitude) * scale, center, (1 - a / amplitude) * scale};
    }

    static Biquad highShelf(double hz, double db) {
        const double w = 2 * pi * hz / sampleRate, c = std::cos(w), a = std::pow(10., db / 40);
        const double root = std::sqrt(2 * a) * std::sin(w);
        const double plus = a + 1, minus = a - 1, scale = 1 / (plus - minus * c + root);
        return {a * (plus + minus * c + root) * scale, -2 * a * (minus + plus * c) * scale,
                a * (plus + minus * c - root) * scale, 2 * (minus - plus * c) * scale,
                (plus - minus * c - root) * scale};
    }

    double apply(double input) {
        const double result = b0 * input + z1;
        z1 = b1 * input - a1 * result + z2;
        z2 = b2 * input - a2 * result;
        return result;
    }
};

class Loudness {
    struct Weighting {
        Biquad shelf{1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585};
        Biquad highPass{1, -2, 1, -1.99004745483398, 0.99007225036621};
    };
    std::array<Weighting, 2> filters{};
    int filled = 0;
    double total = 0;
    std::vector<double> powers;
    std::array<double, 4> quarters{};
    std::size_t next = 0;

public:
    void add(Stereo sample) {
        for (int c = 0; c < 2; ++c) {
            const double value = filters[c].highPass.apply(filters[c].shelf.apply(sample[c]));
            total += value * value;
        }
        if (++filled == sampleRate / 10) {
            quarters[next++ % 4] = total / filled;
            total = 0;
            filled = 0;
            if (next >= 4) {
                const double power = std::accumulate(quarters.begin(), quarters.end(), 0.0) / 4;
                if (decibels(power) - 0.691 > -70) powers.push_back(power);
            }
        }
    }

    std::optional<double> integrated() const {
        if (powers.empty()) return {};
        const double gate = std::accumulate(powers.begin(), powers.end(), 0.0) / (powers.size() * 10);
        double sum = 0;
        int count = 0;
        for (auto value : powers) {
            if (value <= gate) continue;
            sum += value;
            ++count;
        }
        if (!count) return {};
        return decibels(sum / count) - 0.691;
    }
};

class StudioVoice {
    struct Channel {
        std::array<Biquad, 5> tone{
            Biquad::highPass(70, 0.5412), Biquad::highPass(70, 1.3066),
            Biquad::peak(250, -1.5, 1), Biquad::peak(3200, 2.5, 0.9),
            Biquad::highShelf(9000, 1.5)
        };
        std::array<Biquad, 2> sibilance{Biquad::highPass(5500, 0.5412), Biquad::highPass(5500, 1.3066)};
    };
    Channel channels[2];
    float preGain = 1, deEssGain = 1, levelGain = 1;
    double compressor = -100, gate = -100;

    static double level(const Stereo* data, int count) {
        double energy = 0;
        for (int i = 0; i < count; ++i) {
            for (float value : data[i]) energy += value * value;
        }
        return decibels(energy / (2 * count));
    }

    static double compress(double level) {
        const auto over = level + 22;
        if (over < -4) return 0;
        if (over <= 4) return -0.6 * (over + 4) * (over + 4) / 16;
        return -0.6 * over;
    }

public:
    explicit StudioVoice(const Loudness& source) {
        if (auto lufs = source.integrated()) preGain = gain(std::clamp(-20 - *lufs, -20.0, 30.0));
    }

    float shape(Stereo* data, int count) {
        Slice side{};
        for (int i = 0; i < count; ++i) {
            for (int c = 0; c < 2; ++c) {
                double value = data[i][c] * preGain;
                for (auto& band : channels[c].tone) value = band.apply(value);
                data[i][c] = static_cast<float>(value);
                for (auto& band : channels[c].sibilance) value = band.apply(value);
                side[i][c] = static_cast<float>(value);
            }
        }
        const double high = level(side.data(), count), excess = high - level(data, count) + 9;
        const float target = high > -50 && excess > 0 ? gain(-std::min(6., excess * 0.75)) : 1;
        const float next = target < deEssGain ? target : deEssGain + (target - deEssGain) * smoothing(0.04, count);
        if (next < 0.999f || deEssGain < 0.999f) {
            for (int i = 0; i < count; ++i) {
                const float remove = (1 - deEssGain) + (deEssGain - next) * i / count;
                for (int c = 0; c < 2; ++c) data[i][c] -= side[i][c] * remove;
            }
        }
        deEssGain = next;
        const double volume = level(data, count);
        const double attack = smoothing(0.005, count), release = smoothing(0.12, count);
        compressor += (volume - compressor) * (volume > compressor ? attack : release);
        gate = volume > gate ? volume : gate + (volume - gate) * release;
        const float adjusted = gain(compress(compressor) + std::clamp(gate + 50, -12., 0.));
        float peak = 0;
        for (int i = 0; i < count; ++i) {
            const auto scale = levelGain + (adjusted - levelGain) * i / count;
            for (auto& sample : data[i]) {
                sample *= scale;
                peak = std::max(peak, std::abs(sample));
            }
        }
        levelGain = adjusted;
        return peak;
    }
};

class PeakLimiter {
    std::vector<float> peaks;
    float makeup = 1;
    std::size_t index = 0;

public:
    void measure(float peak) { peaks.push_back(peak); }

    void prepare(const Loudness& shaped) {
        if (const auto heard = shaped.integrated()) makeup = gain(std::clamp(-16 - *heard, -20.0, 20.0));
        const auto release = smoothing(0.08, segment);
        for (std::size_t i = 0; i < peaks.size(); ++i) {
            const auto next = std::min(peaks.size(), i + 5);
            const auto peak = *std::max_element(peaks.begin() + i, peaks.begin() + next);
            const float allowed = std::min(1.f, ceiling / std::max(peak * makeup, 1e-9f));
            peaks[i] = i ? std::min(allowed, peaks[i-1] + (1 - peaks[i-1]) * release) : allowed;
        }
    }

    void limit(Stereo* data, int count) {
        const auto current = peaks.at(index);
        const auto previous = index ? peaks[index - 1] : current;
        for (int i = 0; i < count; ++i) {
            const auto scale = (previous + (current - previous) * i / segment) * makeup;
            for (auto& sample : data[i]) sample = std::clamp(sample * scale, -ceiling, ceiling);
        }
        ++index;
    }
};

}
