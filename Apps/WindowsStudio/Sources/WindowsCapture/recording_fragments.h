#pragma once

#include <cstdint>
#include <istream>
#include <limits>

inline uint64_t completeFragments(std::istream& source) {
    source.seekg(0, std::ios::end);
    const auto length = source.tellg();
    if (length <= 0) return 0;
    const auto size = static_cast<uint64_t>(length);
    uint64_t offset = 0, last = 0;
    bool header = false, fragment = false;
    auto read = [&](size_t count) {
        uint64_t number = 0;
        for (size_t i = 0; i < count; ++i) number = (number << 8) | static_cast<uint8_t>(source.get());
        return number;
    };
    while (size - offset >= 8) {
        source.seekg(static_cast<std::streamoff>(offset));
        uint64_t bytes = read(4);
        const auto kind = read(4);
        const bool extended = bytes == 1;
        if (extended) bytes = read(8);
        if (!source || bytes < (extended ? 16u : 8u) || bytes > size - offset) break;
        offset += bytes;
        if (kind == 0x6d6f6f76) header = true;
        if (kind == 0x6d6f6f66 && header) fragment = true;
        if (kind == 0x6d646174 && fragment && bytes > (extended ? 16u : 8u)) {
            last = offset;
            fragment = false;
        }
    }
    source.clear();
    source.seekg(0);
    return last;
}
