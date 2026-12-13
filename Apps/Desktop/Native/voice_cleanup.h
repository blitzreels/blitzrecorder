#pragma once

#include "voice_enhancer.h"
#include "voice_isolation.h"
#include <filesystem>
#include <functional>
#include <memory>

namespace desktop_voice {

struct Processing {
    std::filesystem::path source;
    std::filesystem::path destination;
    Options settings;
    std::function<bool(double)> progress;
};

using Header = std::array<unsigned char, 44>;

inline bool validWave(const Header& header, std::int64_t size) {
    if (size <= 44 || size > 4294967295LL || (size - 44) % 4 != 0) return false;
    Header expected{'R','I','F','F', 0,0,0,0, 'W','A','V','E','f','m','t',' ',
        16,0,0,0, 1,0,2,0, 128,187,0,0, 0,238,2,0, 4,0,16,0, 'd','a','t','a', 0,0,0,0};
    for (int i = 0; i < 4; ++i) {
        expected[4+i] = static_cast<unsigned char>((size - 8) >> (8 * i));
        expected[40+i] = static_cast<unsigned char>((size - 44) >> (8 * i));
    }
    return header == expected;
}

inline bool writePCM(std::ostream& output, const Stereo* data, int count) {
    std::array<PCM, blockSize> samples{};
    for (int i = 0; i < count; ++i) {
        for (int c = 0; c < 2; ++c) {
            samples[i][c] = static_cast<std::int16_t>(std::lround(data[i][c] * 32768.f));
        }
    }
    return output.write(reinterpret_cast<const char*>(samples.data()), count * sizeof(PCM)).good();
}

inline bool filterVoice(const Processing& work) {
    static_assert(sizeof(Stereo) == 8 && sizeof(PCM) == 4);
    if (!std::isfinite(work.settings.strength) || work.settings.strength < 0 || work.settings.strength > 1 ||
        work.source == work.destination) return false;
    std::ifstream input(work.source, std::ios::binary | std::ios::ate);
    if (!input) return false;
    const auto size = static_cast<std::int64_t>(input.tellg());
    input.seekg(0);
    Header header{};
    if (!input.read(reinterpret_cast<char*>(header.data()), header.size()) || !validWave(header, size)) return false;
    const auto total = (size - 44) / 4;
    auto filter = std::make_unique<NoiseFilter>(work.settings);
    if (!filter->learn(input) || !work.progress(0)) return false;
    std::ofstream output(work.destination, std::ios::binary | std::ios::trunc);
    if (!output.write(reinterpret_cast<const char*>(header.data()), header.size())) return false;
    const bool enhance = work.settings.enhance;
    struct Scratch {
        std::filesystem::path file;
        ~Scratch() {
            if (file.empty()) return;
            std::error_code ec;
            std::filesystem::remove(file, ec);
        }
    } scratch;
    std::fstream temp;
    Loudness level;
    if (enhance) {
        scratch.file = work.destination;
        scratch.file += ".pcm";
        temp.open(scratch.file, std::ios::binary | std::ios::trunc | std::ios::out | std::ios::in);
        if (!temp) return false;
    }
    int previous = 0;
    for (std::int64_t offset = 0; offset < total || previous; offset += blockSize) {
        const int n = static_cast<int>(std::clamp<std::int64_t>(total - offset, 0, blockSize));
        std::array<PCM, blockSize> packed{};
        if (n && !input.read(reinterpret_cast<char*>(packed.data()), n * sizeof(PCM))) return false;
        Samples incoming{};
        for (int i = 0; i < n; ++i) {
            incoming[i] = {packed[i][0] / 32768.f, packed[i][1] / 32768.f};
        }
        const auto clean = filter->process(incoming, previous);
        if (previous > 0) {
            if (enhance) {
                for (int i = 0; i < previous; ++i) level.add(clean[i]);
                if (!temp.write(reinterpret_cast<const char*>(clean.data()), previous * sizeof(Stereo))) return false;
            } else if (!writePCM(output, clean.data(), previous)) return false;
        }
        previous = n;
        if (offset % (blockSize * 160) == 0 &&
            !work.progress((enhance ? 0.65 : 0.99) * static_cast<double>(std::min(total, offset)) / total)) return false;
    }
    if (enhance) {
        StudioVoice voice(level);
        Loudness shaped;
        PeakLimiter limiter;
        auto buffer = std::make_unique<std::array<Stereo, 16384>>();
        temp.seekg(0);
        const auto stride = static_cast<int>(buffer->size());
        for (std::int64_t offset = 0; offset < total; offset += stride) {
            const int count = static_cast<int>(std::min<std::int64_t>(total - offset, stride));
            const auto bytes = static_cast<std::streamsize>(count * sizeof(Stereo));
            if (!temp.read(reinterpret_cast<char*>(buffer->data()), bytes)) return false;
            for (int i = 0; i < count; i += segment) {
                limiter.measure(voice.shape(buffer->data() + i, std::min(count - i, segment)));
            }
            for (int i = 0; i < count; ++i) shaped.add((*buffer)[i]);
            temp.seekp(-bytes, std::ios::cur);
            if (!temp.write(reinterpret_cast<const char*>(buffer->data()), bytes)) return false;
            temp.seekg(0, std::ios::cur);
            if (offset % (stride * 8) == 0 && !work.progress(0.65 + 0.28 * offset / total)) return false;
        }
        limiter.prepare(shaped);
        temp.seekg(0);
        for (std::int64_t offset = 0; offset < total; offset += blockSize) {
            const int count = static_cast<int>(std::min<std::int64_t>(total - offset, blockSize));
            if (!temp.read(reinterpret_cast<char*>(buffer->data()), count * sizeof(Stereo))) return false;
            for (int i = 0; i < count; i += segment) {
                limiter.limit(buffer->data() + i, std::min(count - i, segment));
            }
            if (!writePCM(output, buffer->data(), count)) return false;
            if (offset % (blockSize * 256) == 0 && !work.progress(0.93 + 0.07 * offset / total)) return false;
        }
    }
    output.close();
    return output.good() && work.progress(1);
}

inline bool process(const Processing& work) {
    if (!work.settings.isolate) return filterVoice(work);
    if (work.source == work.destination) return false;
    std::ifstream input(work.source, std::ios::binary | std::ios::ate);
    if (!input) return false;
    const auto size = static_cast<std::int64_t>(input.tellg());
    input.seekg(0);
    Header header{};
    if (!input.read(reinterpret_cast<char*>(header.data()), header.size()) || !validWave(header, size)) return false;
    VoiceIsolation model;
    if (!model.open() || !work.progress(0)) return false;
    const bool polish = work.settings.normalize || work.settings.enhance;
    struct Intermediate {
        std::filesystem::path file;
        ~Intermediate() {
            if (file.empty()) return;
            std::error_code error;
            std::filesystem::remove(file, error);
        }
    } intermediate;
    auto target = work.destination;
    if (polish) {
        target += ".isolation.wav";
        if (target == work.source || std::filesystem::exists(target)) return false;
        intermediate.file = target;
    }
    std::ofstream output(target, std::ios::binary | std::ios::trunc);
    if (!output.write(reinterpret_cast<const char*>(header.data()), header.size())) return false;
    const auto total = (size - 44) / static_cast<std::int64_t>(sizeof(PCM));
    const auto share = polish ? 0.6 : 1.0;
    for (std::int64_t offset = 0; offset < total + model.delay; offset += model.frames) {
        const auto count = std::clamp<std::int64_t>(total - offset, 0, model.frames);
        VoiceIsolation::Block chunk{};
        if (count && !input.read(reinterpret_cast<char*>(chunk.data()), count * sizeof(PCM))) return false;
        if (!model.apply(chunk)) return false;
        if (offset >= model.delay) {
            const auto used = std::min<std::int64_t>(model.frames, total + model.delay - offset);
            if (!output.write(reinterpret_cast<const char*>(chunk.data()), used * sizeof(PCM))) return false;
        }
        if (offset % (model.frames * 40) == 0 && !work.progress(share * std::min(offset, total) / total)) return false;
    }
    output.close();
    if (!output.good()) return false;
    if (!polish) return work.progress(1);
    auto settings = work.settings;
    settings.strength = 0;
    settings.isolate = false;
    return filterVoice({target, work.destination, settings, [&](double amount) {
        return work.progress(share + (1 - share) * amount);
    }});
}

}
