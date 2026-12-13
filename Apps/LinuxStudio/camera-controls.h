#pragma once

#include "../Desktop/Native/camera_controls.h"

#include <linux/videodev2.h>
#include <optional>

namespace desktop_camera {

struct LinuxControl {
    unsigned id;
    const char* name;
};

static constexpr LinuxControl hardware[] = {
    {V4L2_CID_FOCUS_AUTO, "autoFocus"},
    {V4L2_CID_FOCUS_ABSOLUTE, "focus"},
    {V4L2_CID_EXPOSURE_AUTO, "autoExposure"},
    {V4L2_CID_EXPOSURE_ABSOLUTE, "exposure"},
    {V4L2_CID_GAIN, "gain"},
    {V4L2_CID_AUTO_WHITE_BALANCE, "autoWhiteBalance"},
    {V4L2_CID_WHITE_BALANCE_TEMPERATURE, "whiteBalance"},
    {V4L2_CID_BRIGHTNESS, "brightness"},
    {V4L2_CID_CONTRAST, "contrast"},
    {V4L2_CID_SATURATION, "saturation"},
    {V4L2_CID_SHARPNESS, "sharpness"},
    {V4L2_CID_PAN_ABSOLUTE, "pan"},
    {V4L2_CID_TILT_ABSOLUTE, "tilt"},
    {V4L2_CID_ZOOM_ABSOLUTE, "zoom"}
};

template <typename Device>
std::optional<Setting> readSetting(Device& device, LinuxControl descriptor, int& autoMode) {
    v4l2_queryctrl bounds{};
    bounds.id = descriptor.id;
    if (!device(VIDIOC_QUERYCTRL, &bounds) || bounds.flags & V4L2_CTRL_FLAG_DISABLED) return {};
    v4l2_control current{bounds.id, 0};
    if (!device(VIDIOC_G_CTRL, &current)) return {};
    const auto flags = V4L2_CTRL_FLAG_READ_ONLY | V4L2_CTRL_FLAG_GRABBED | V4L2_CTRL_FLAG_INACTIVE;
    Setting setting{descriptor.name, bounds.minimum, bounds.maximum, std::max(1, bounds.step),
                    current.value, bounds.default_value, (bounds.flags & flags) != 0};
    if (bounds.id == V4L2_CID_EXPOSURE_AUTO) {
        const auto supports = [&](unsigned mode) {
            v4l2_querymenu item{};
            item.id = bounds.id;
            item.index = mode;
            return device(VIDIOC_QUERYMENU, &item);
        };
        if (!supports(V4L2_EXPOSURE_MANUAL)) return {};
        if (supports(V4L2_EXPOSURE_AUTO)) autoMode = V4L2_EXPOSURE_AUTO;
        else if (supports(V4L2_EXPOSURE_APERTURE_PRIORITY)) autoMode = V4L2_EXPOSURE_APERTURE_PRIORITY;
        else return {};
        setting.minimum = 0;
        setting.maximum = setting.step = 1;
        setting.value = current.value != V4L2_EXPOSURE_MANUAL;
        setting.initial = bounds.default_value != V4L2_EXPOSURE_MANUAL;
    }
    if (setting.minimum >= setting.maximum) return {};
    return setting;
}

template <typename Device>
std::optional<std::string> linuxControls(Device device, const std::string& key, int requested) {
    if (!key.empty()) {
        auto it = std::find_if(std::begin(hardware), std::end(hardware),
            [&](LinuxControl c) { return key == c.name; });
        if (it == std::end(hardware)) return {};
        int automatic = 0;
        const auto setting = readSetting(device, *it, automatic);
        if (!setting || !setting->accepts(requested)) return {};
        v4l2_control change{it->id, requested};
        if (change.id == V4L2_CID_EXPOSURE_AUTO) change.value = requested ? automatic : V4L2_EXPOSURE_MANUAL;
        if (!device(VIDIOC_S_CTRL, &change)) return {};
    }
    std::vector<Setting> result;
    for (auto descriptor : hardware) {
        int automatic = 0;
        if (auto setting = readSetting(device, descriptor, automatic)) result.push_back(*setting);
    }
    return controlsJson(result);
}

}
