#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <fstream>
#include <vector>

namespace desktop_voice {

constexpr double pi = 3.14159265358979323846;
constexpr int sampleRate = 48000;
constexpr int blockSize = 512;
constexpr int spectrumSize = blockSize * 2;
using Stereo = std::array<float, 2>;
using PCM = std::array<std::int16_t, 2>;
using Samples = std::array<Stereo, blockSize>;
using Block = std::array<float, spectrumSize>;
using Spectrum = std::array<std::complex<float>, spectrumSize>;

struct Options {
    double strength = 0.65;
    bool normalize = true;
    bool enhance = true;
    bool isolate = false;
};

class Fourier {
    std::array<std::complex<float>, blockSize> weights{};
    std::array<int, spectrumSize> reverse{};
    Block window{};

    void transform(Spectrum& bins) const {
        for (int i = 1; i < spectrumSize; ++i) {
            if (reverse[i] > i) std::swap(bins[i], bins[reverse[i]]);
        }
        for (int span = 2; span <= spectrumSize; span *= 2) {
            const int stride = spectrumSize / span;
            for (int base = 0; base < spectrumSize; base += span) {
                for (int offset = 0; offset < span / 2; ++offset) {
                    auto& left = bins[base + offset];
                    auto& right = bins[base + span / 2 + offset];
                    const auto product = right * weights[offset * stride];
                    right = left - product;
                    left += product;
                }
            }
        }
    }

public:
    Fourier() {
        for (int i = 0; i < spectrumSize; ++i) {
            const double angle = 2 * pi * i / spectrumSize;
            window[i] = static_cast<float>(std::sqrt(0.5 - 0.5 * std::cos(angle)));
            reverse[i] = (reverse[i / 2] >> 1) | ((i & 1) * blockSize);
            if (i < blockSize) weights[i] = {static_cast<float>(std::cos(angle)), static_cast<float>(-std::sin(angle))};
        }
    }

    Spectrum forward(const Block& samples) const {
        Spectrum result{};
        for (int i = 0; i < spectrumSize; ++i) result[i] = samples[i] * window[i];
        transform(result);
        return result;
    }

    Block inverse(Spectrum& bins) const {
        for (auto& value : bins) value = std::conj(value);
        transform(bins);
        Block result{};
        for (int i = 0; i < spectrumSize; ++i) result[i] = bins[i].real() * window[i] / spectrumSize;
        return result;
    }
};

class NoiseFilter {
    struct Candidate {
        float energy;
        Block mono;
    };
    Fourier fft;
    Block noise{};
    float floor = 0;
    float gain = 1;
    Samples overlap{};
    Samples previous{};
    Options options;

    void level(Samples& data, int count) {
        float sum = 0, peak = 0;
        for (int i = 0; i < count; ++i) {
            sum += data[i][0] * data[i][0];
            peak = std::max({peak, std::abs(data[i][0]), std::abs(data[i][1])});
        }
        const float energy = std::sqrt(sum / count);
        float target = options.normalize ? gain : 1;
        if (options.normalize && energy > std::max(0.003f, floor * 2)) {
            target = std::clamp(0.125f / energy, 0.5f, 3.0f);
        }
        const float next = std::min(gain + (target - gain) * 0.06f, 0.97f / std::max(peak, 0.0001f));
        for (int i = 0; i < count; ++i) {
            const float scale = gain + (next - gain) * (i + 1) / count;
            for (auto& value : data[i]) value = std::clamp(value * scale, -0.98f, 0.98f);
        }
        gain = next;
    }

public:
    explicit NoiseFilter(Options settings) : options(settings) {}

    bool learn(std::istream& source) {
        const auto start = source.tellg();
        float loudest = 0;
        std::vector<Candidate> quiet;
        quiet.reserve(25);
        std::array<PCM, spectrumSize> frame{};
        for (int elapsed = 0; elapsed < 45 * sampleRate; elapsed += spectrumSize) {
            source.read(reinterpret_cast<char*>(frame.data()), sizeof(frame));
            const auto count = static_cast<int>(source.gcount() / sizeof(PCM));
            if (count < 1) break;
            Block mono{};
            float sum = 0;
            for (int i = 0; i < count; ++i) {
                mono[i] = (frame[i][0] + frame[i][1]) / 65536.f;
                sum += mono[i] * mono[i];
            }
            const float rms = std::sqrt(sum / spectrumSize);
            loudest = std::max(loudest, rms);
            if (rms > 0.00001f && (quiet.size() < 24 || rms < quiet.back().energy)) {
                const auto where = std::lower_bound(quiet.begin(), quiet.end(), rms,
                    [](const auto& candidate, float limit) { return candidate.energy < limit; });
                quiet.insert(where, Candidate{rms, mono});
                if (quiet.size() > 24) quiet.pop_back();
            }
            if (count < spectrumSize) break;
        }
        source.clear();
        source.seekg(start);
        if (!quiet.empty()) {
            floor = quiet.front().energy;
            const auto amount = (floor > loudest * 0.7f ? 0.25f : 1.f) / static_cast<float>(quiet.size());
            for (const auto& candidate : quiet) {
                const auto bins = fft.forward(candidate.mono);
                for (int i = 0; i < spectrumSize; ++i) noise[i] += std::norm(bins[i]) * amount;
            }
        }
        return source.good();
    }

    Samples process(const Samples& incoming, int outputCount) {
        Samples result{};
        for (int channel = 0; channel < 2; ++channel) {
            Block data{};
            for (int i = 0; i < blockSize; ++i) {
                data[i] = previous[i][channel];
                data[i + blockSize] = incoming[i][channel];
            }
            auto bins = fft.forward(data);
            for (int i = 0; i < spectrumSize; ++i) {
                const auto power = std::max(1e-8f, std::norm(bins[i]));
                const auto reduction = std::max(0.1f, std::sqrt(std::max(0.f, 1 - 1.4f * noise[i] / power)));
                bins[i] *= 1.f - static_cast<float>(options.strength) * (1.f - reduction);
            }
            const auto block = fft.inverse(bins);
            for (int i = 0; i < blockSize; ++i) {
                result[i][channel] = block[i] + overlap[i][channel];
                overlap[i][channel] = block[blockSize + i];
            }
        }
        previous = incoming;
        if (outputCount > 0) level(result, outputCount);
        return result;
    }
};

}
