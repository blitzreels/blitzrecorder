#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

struct WindowFit {
    unsigned width, height, left, top, contentWidth, contentHeight;

    WindowFit(unsigned outputWidth, unsigned outputHeight, unsigned inputWidth, unsigned inputHeight)
        : width(outputWidth), height(outputHeight) {
        const double scale = (std::min)(double(width) / inputWidth, double(height) / inputHeight);
        contentWidth = (std::max)(1U, static_cast<unsigned>(std::lround(inputWidth * scale)));
        contentHeight = (std::max)(1U, static_cast<unsigned>(std::lround(inputHeight * scale)));
        left = (width - contentWidth) / 2;
        top = (height - contentHeight) / 2;
    }

    double x(double original) const { return (left + contentWidth * original) / width; }
    double y(double original) const { return (top + contentHeight * original) / height; }

    struct Offset {
        unsigned a, b, weight;
        Offset(unsigned pixel, unsigned sourceLength, unsigned destinationLength) {
            double at = std::clamp((pixel + 0.5) * sourceLength / destinationLength - 0.5, 0., sourceLength - 1.);
            a = static_cast<unsigned>(at);
            b = (std::min)(a + 1, sourceLength - 1);
            weight = static_cast<unsigned>((at - a) * 256 + 0.5);
        }
    };

    void draw(const std::vector<std::uint8_t>& input, unsigned sw, unsigned sh,
              std::vector<std::uint8_t>& output) const {
        output.assign(static_cast<size_t>(width) * height * 4, 0);
        std::vector<Offset> columns;
        columns.reserve(contentWidth);
        for (unsigned i = 0; i < contentWidth; ++i) columns.emplace_back(i, sw, contentWidth);
        for (unsigned j = 0; j < contentHeight; ++j) {
            Offset row(j, sh, contentHeight);
            auto first = input.data() + static_cast<size_t>(row.a) * sw * 4;
            auto next = input.data() + static_cast<size_t>(row.b) * sw * 4;
            auto dst = output.data() + (static_cast<size_t>(j + top) * width + left) * 4;
            for (const auto& col : columns) {
                for (unsigned k = 0; k < 3; ++k) {
                    const unsigned a = col.a * 4 + k, b = col.b * 4 + k;
                    const unsigned above = first[a] * (256 - col.weight) + first[b] * col.weight;
                    const unsigned below = next[a] * (256 - col.weight) + next[b] * col.weight;
                    dst[k] = static_cast<std::uint8_t>(((256 - row.weight) * above + row.weight * below + 32768) >> 16);
                }
                dst[3] = 255;
                dst += 4;
            }
        }
    }
};
