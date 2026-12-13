#pragma once

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

namespace desktop_camera {

struct Setting {
    std::string name;
    int minimum = 0;
    int maximum = 0;
    int step = 1;
    int value = 0;
    int initial = 0;
    bool locked = false;

    bool accepts(int requested) const {
        return !locked && requested >= minimum && requested <= maximum && step > 0 &&
            (static_cast<std::int64_t>(requested) - minimum) % step == 0;
    }

    std::string json() const {
        return "{\"key\":\"" + name + "\",\"min\":" + std::to_string(minimum) +
            ",\"max\":" + std::to_string(maximum) + ",\"step\":" + std::to_string(step) +
            ",\"value\":" + std::to_string(value) + ",\"initial\":" + std::to_string(initial) +
            ",\"locked\":" + (locked ? "true" : "false") + "}";
    }
};

inline std::string controlsJson(const std::vector<Setting>& controls) {
    std::string result = "[";
    for (const auto& control : controls) {
        if (result.size() > 1) result += ",";
        result += control.json();
    }
    return result + "]";
}

}
