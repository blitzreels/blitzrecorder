#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <limits>
#include <numeric>
#include <utility>
#include <vector>

class SpeechFeatures {
    static constexpr int bins = 512;
    static constexpr int frame = 400;
    static constexpr int stride = 160;
    static constexpr int channels = 80;
    static constexpr double pi = 3.141592653589793;
    using Coefficient = std::complex<float>;
    using Spectrum = std::array<Coefficient, bins>;
    std::array<Coefficient, bins / 2> rotation;
    std::array<float, frame> hamming;
    std::array<std::vector<std::pair<int, float>>, channels> filters;

    static float mel(float hertz) {
        return 1127.0f * std::log1p(hertz / 700.0f);
    }

    void transform(Spectrum& spectrum) const {
        for (int i = 1, reversed = 0; i < bins; ++i) {
            int bit = bins / 2;
            for (; reversed & bit; bit /= 2) reversed ^= bit;
            reversed ^= bit;
            if (i < reversed) std::swap(spectrum[i], spectrum[reversed]);
        }
        for (int width = 2; width <= bins; width *= 2) {
            for (int offset = 0; offset < bins; offset += width) {
                for (int k = 0; k < width / 2; ++k) {
                    auto& first = spectrum[offset + k];
                    auto& second = spectrum[offset + k + width / 2];
                    const auto value = rotation[k * (bins / width)] * second;
                    second = first - value;
                    first += value;
                }
            }
        }
    }

    void row(const int16_t* samples, float* features) const {
        const auto mean = std::accumulate(samples, samples + frame, 0.0f) / frame;
        Spectrum spectrum{};
        float previous = samples[0] - mean;
        for (int i = 0; i < frame; ++i) {
            const float current = samples[i] - mean;
            spectrum[i] = hamming[i] * (current - 0.97f * previous);
            previous = current;
        }
        transform(spectrum);
        for (int i = 0; i < channels; ++i) {
            float power = 0;
            for (const auto& weight : filters[i]) {
                power += weight.second * std::norm(spectrum[weight.first]);
            }
            features[i] = std::log(std::max(std::numeric_limits<float>::epsilon(), power));
        }
    }

public:
    SpeechFeatures() {
        for (int k = 0; k < bins / 2; ++k) {
            rotation[k] = std::polar(1.0f, static_cast<float>(-2 * pi * k / bins));
        }
        for (int i = 0; i < frame; ++i) {
            hamming[i] = static_cast<float>(0.54 - 0.46 * std::cos(2 * pi * i / (frame - 1)));
        }
        const float spacing = (mel(8000) - mel(20)) / (channels + 1);
        for (int c = 0; c < channels; ++c) {
            const float center = mel(20) + spacing * (c + 1);
            for (int k = 0; k < bins / 2; ++k) {
                const float weight = 1 - std::abs(mel(k * 16000.0f / bins) - center) / spacing;
                if (weight > 0) filters[c].emplace_back(k, weight);
            }
        }
    }

    std::vector<float> extract(const std::vector<int16_t>& samples) const {
        if (samples.size() < frame) return {};
        const size_t count = 1 + (samples.size() - frame) / stride;
        std::vector<float> features(count * channels);
        std::array<double, channels> sums{};
        for (size_t i = 0; i < count; ++i) {
            auto* values = features.data() + i * channels;
            row(samples.data() + i * stride, values);
            for (int c = 0; c < channels; ++c) sums[c] += values[c];
        }
        for (size_t i = 0; i < features.size(); ++i) {
            features[i] -= static_cast<float>(sums[i % channels] / count);
        }
        return features;
    }
};
