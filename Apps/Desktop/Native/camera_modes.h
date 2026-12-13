#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <tuple>

namespace desktop_camera {

struct Mode {
    std::uint32_t width;
    std::uint32_t height;
    double fps;

    bool valid() const {
        return width >= 320 && height >= 240 && width <= 8192 && height <= 8192 &&
               (width & 1u) == 0 && (height & 1u) == 0 &&
               std::uint64_t{width} * height <= 35'389'440 &&
               std::isfinite(fps) && fps >= 0 && fps <= 1000;
    }

    auto rank(int requested, bool preview) const {
        const bool tooBig = width > (preview ? 1920u : 3840u) || height > (preview ? 1080u : 2160u);
        const auto aspectError = std::lround(10'000 * std::abs(double(width) / height - 16.0 / 9.0));
        const auto area = (std::min)(9'999'999u, width * height);
        const bool tooSlow = fps + 0.5 < requested;
        const auto error = std::lround(100 * std::abs(fps - requested));
        return std::make_tuple(tooBig, tooSlow, aspectError, 10'000'000u - area, error);
    }

    unsigned bitrate(unsigned requested, unsigned floor = 0, double factor = 1) const {
        const auto pixels = std::uint64_t{width} * height * requested;
        const unsigned minimum = requested > 30 ? 8'000'000 : 6'000'000;
        const auto target = pixels * (requested > 30 ? 7 : 10) / 100;
        if (floor) return (std::max)(floor, static_cast<unsigned>(factor * (std::min<std::uint64_t>)(target, 60'000'000)));
        return static_cast<unsigned>(std::clamp<std::uint64_t>(target, minimum, 60'000'000));
    }
};

}
