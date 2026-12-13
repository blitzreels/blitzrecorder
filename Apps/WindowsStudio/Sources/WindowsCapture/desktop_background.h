#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

namespace desktop_background {
constexpr int custom = 1024;
inline bool moves(int code) {
    return (code >= 106 && code <= 111) || (code >= 120 && code <= 140);
}
inline int frame(double seconds) {
    if (!std::isfinite(seconds) || seconds < 0) return 0;
    return static_cast<int>(std::floor(std::fmod(seconds, 8.) * 12. + .00001)) % 96;
}
struct Image {
    std::wstring path;
    double blur;
};

class Registry {
    std::mutex guard;
    std::vector<Image> entries;
public:
    int insert(const Image& image) {
        std::lock_guard<std::mutex> lock(guard);
        for (size_t i = 0; i < entries.size(); ++i) {
            if (entries[i].path == image.path && entries[i].blur == image.blur)
                return custom + static_cast<int>(i);
        }
        if (entries.size() >= 65536 || !std::isfinite(image.blur) || image.blur < 0 || image.blur > .035001)
            return custom - 1;
        entries.push_back(image);
        return custom + static_cast<int>(entries.size()) - 1;
    }
    Image image(int code) {
        std::lock_guard<std::mutex> lock(guard);
        return code >= custom && static_cast<size_t>(code - custom) < entries.size() ?
            entries[code - custom] : Image{};
    }
};
inline Registry library;

struct Crop {
    int x;
    int y;
    int width;
    int height;
};

inline Crop cover(int w, int h, int targetW, int targetH) {
    const double ratio = static_cast<double>(targetW) / targetH;
    const int width = (std::min)(w, (std::max)(1, static_cast<int>(std::lround(h * ratio))));
    const int height = (std::min)(h, (std::max)(1, static_cast<int>(std::lround(w / ratio))));
    return {(w - width) / 2, (h - height) / 2, width, height};
}

inline void blur(std::vector<uint8_t>& bgra, int width, int height, double fraction) {
    if (fraction <= 0 || width < 1 || height < 1 || bgra.size() != size_t(width) * height * 4) return;
    const int radius = (std::max)(1, static_cast<int>(std::lround((std::max)(width, height) * fraction)));
    const int count = 2 * radius + 1;
    std::vector<uint8_t> temp(bgra.size());
    const auto pass = [&](const uint8_t* src, uint8_t* dst, int columns, int rows) {
        for (int y = 0; y < rows; ++y) {
            const auto* line = src + size_t(y) * columns * 4;
            std::array<int, 3> sums{};
            auto accumulate = [&](int x, int sign) {
                const auto* pixel = line + 4 * (std::clamp)(x, 0, columns - 1);
                for (int c = 0; c < 3; ++c) sums[c] += pixel[c] * sign;
            };
            for (int x = -radius; x <= radius; ++x) accumulate(x, 1);
            for (int x = 0; x < columns; ++x) {
                auto* out = dst + (size_t(x) * rows + y) * 4;
                for (int c = 0; c < 3; ++c) out[c] = static_cast<uint8_t>((sums[c] + count / 2) / count);
                out[3] = 255;
                accumulate(x - radius, -1);
                accumulate(x + radius + 1, 1);
            }
        }
    };
    for (int i = 0; i < 3; ++i) {
        pass(bgra.data(), temp.data(), width, height);
        pass(temp.data(), bgra.data(), height, width);
    }
}
}
