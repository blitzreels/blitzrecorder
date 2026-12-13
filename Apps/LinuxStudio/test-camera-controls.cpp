#include "camera-controls.h"

#include <cassert>

int main() {
    int writes = 0;
    int exposure = V4L2_EXPOSURE_APERTURE_PRIORITY;
    int duration = 20;
    auto device = [&](unsigned long cmd, void* data) {
        if (cmd == VIDIOC_QUERYCTRL) {
            auto* control = static_cast<v4l2_queryctrl*>(data);
            if (control->id == V4L2_CID_EXPOSURE_AUTO) {
                control->maximum = 3;
                control->default_value = V4L2_EXPOSURE_APERTURE_PRIORITY;
                return true;
            }
            if (control->id != V4L2_CID_EXPOSURE_ABSOLUTE) return false;
            control->minimum = 10;
            control->maximum = 500;
            control->step = 5;
            control->default_value = 20;
            if (exposure != V4L2_EXPOSURE_MANUAL) control->flags = V4L2_CTRL_FLAG_INACTIVE;
            return true;
        }
        if (cmd == VIDIOC_QUERYMENU) {
            const auto value = static_cast<v4l2_querymenu*>(data)->index;
            return value == V4L2_EXPOSURE_MANUAL || value == V4L2_EXPOSURE_APERTURE_PRIORITY;
        }
        auto* current = static_cast<v4l2_control*>(data);
        int& property = current->id == V4L2_CID_EXPOSURE_AUTO ? exposure : duration;
        if (cmd == VIDIOC_G_CTRL) current->value = property;
        else if (cmd == VIDIOC_S_CTRL) {
            property = current->value;
            ++writes;
        } else return false;
        return true;
    };
    using desktop_camera::linuxControls;
    auto initial = linuxControls(device, "", 0);
    assert(initial && initial->find("\"locked\":true") != std::string::npos);
    assert(!linuxControls(device, "exposure", 35));
    assert(!linuxControls(device, "focus", 1));
    assert(!linuxControls(device, "unknown", 1));
    assert(!linuxControls(device, "autoExposure", 2));
    assert(writes == 0);
    auto unlocked = linuxControls(device, "autoExposure", 0);
    assert(unlocked && unlocked->find("\"locked\":true") == std::string::npos);
    assert(exposure == V4L2_EXPOSURE_MANUAL);
    assert(!linuxControls(device, "exposure", 13));
    assert(linuxControls(device, "exposure", 35));
    assert(duration == 35);
    assert(linuxControls(device, "autoExposure", 1));
    assert(writes == 3 && exposure == V4L2_EXPOSURE_APERTURE_PRIORITY);
}
