#include "../Desktop/Native/camera_modes.h"

#include "camera-controls.h"

#include <charconv>
#include <cstring>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <utility>
#include <vector>

using desktop_camera::Mode;

namespace {
bool query(int fd, unsigned long command, void* data) {
    int result;
    do {
        result = ioctl(fd, command, data);
    } while (result == -1 && errno == EINTR);
    return result == 0;
}

const char* pixelFormat(unsigned code) {
    switch (code) {
        case V4L2_PIX_FMT_MJPEG: return "mjpeg";
        case V4L2_PIX_FMT_YUYV: return "yuyv422";
        case V4L2_PIX_FMT_UYVY: return "uyvy422";
        case V4L2_PIX_FMT_NV12: return "nv12";
        case V4L2_PIX_FMT_YUV420: return "yuv420p";
        case V4L2_PIX_FMT_RGB24: return "rgb24";
        case V4L2_PIX_FMT_BGR24: return "bgr24";
        default: return nullptr;
    }
}

struct Format {
    Mode mode;
    const char* pixel;
    v4l2_fract interval;
};

double rate(v4l2_fract interval) {
    return interval.numerator ? double(interval.denominator) / interval.numerator : 0;
}

void addSize(std::vector<Format>& formats, int fd, unsigned code, unsigned w, unsigned h, unsigned requested) {
    if (!Mode{w, h, 0}.valid()) return;
    v4l2_frmivalenum timing{};
    timing.pixel_format = code;
    timing.width = w;
    timing.height = h;
    const auto pixel = pixelFormat(code);
    for (; timing.index < 256 && query(fd, VIDIOC_ENUM_FRAMEINTERVALS, &timing); ++timing.index) {
        v4l2_fract interval{};
        if (timing.type == V4L2_FRMIVAL_TYPE_DISCRETE) {
            interval = timing.discrete;
        } else {
            interval = timing.stepwise.min;
            if (rate(interval) >= requested && rate(timing.stepwise.max) <= requested) interval = {1, requested};
        }
        Mode mode{w, h, rate(interval)};
        if (mode.valid() && mode.fps > 0) formats.push_back({mode, pixel, interval});
        if (timing.type != V4L2_FRMIVAL_TYPE_DISCRETE) return;
    }
    if (timing.index == 0) formats.push_back({{w, h, 0}, pixel, {}});
}

std::vector<Format> enumerate(int fd, unsigned requested) {
    std::vector<Format> formats;
    v4l2_fmtdesc fmt{};
    fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    for (; fmt.index < 128 && query(fd, VIDIOC_ENUM_FMT, &fmt); ++fmt.index) {
        if (!pixelFormat(fmt.pixelformat)) continue;
        v4l2_frmsizeenum size{};
        size.pixel_format = fmt.pixelformat;
        for (; size.index < 256 && query(fd, VIDIOC_ENUM_FRAMESIZES, &size); ++size.index) {
            if (size.type == V4L2_FRMSIZE_TYPE_DISCRETE) {
                addSize(formats, fd, fmt.pixelformat, size.discrete.width, size.discrete.height, requested);
                continue;
            }
            const auto& range = size.stepwise;
            for (const auto& pair : {std::pair{3840u,2160u}, {2560u,1440u}, {1920u,1080u}, {1280u,720u}, {640u,480u},
                                     {range.max_width, range.max_height}}) {
                const auto [w, h] = pair;
                if (w < range.min_width || w > range.max_width || h < range.min_height || h > range.max_height) continue;
                if (range.step_width && (w - range.min_width) % range.step_width) continue;
                if (range.step_height && (h - range.min_height) % range.step_height) continue;
                addSize(formats, fd, fmt.pixelformat, w, h, requested);
            }
            break;
        }
    }
    return formats;
}
}

int main(int argc, char** argv) {
    if ((argc == 3 || argc == 5) && std::strcmp(argv[2], "--controls") == 0) {
        int value = 0;
        if (argc == 5) {
            const char* end = argv[4] + std::strlen(argv[4]);
            const auto parsed = std::from_chars(argv[4], end, value);
            if (!argv[3][0] || parsed.ec != std::errc{} || parsed.ptr != end) return 1;
        }
        const int access = argc == 3 ? O_RDONLY : O_RDWR;
        const int fd = open(argv[1], access | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) return 1;
        auto settings = desktop_camera::linuxControls(
            [fd](unsigned long cmd, void* data) { return query(fd, cmd, data); },
            argc == 3 ? "" : argv[3], value);
        close(fd);
        if (!settings) return 1;
        std::puts(settings->c_str());
        return 0;
    }
    if (argc != 4) return 1;
    const int requested = std::atoi(argv[2]);
    const bool preview = std::atoi(argv[3]) == 1;
    if (requested != 24 && requested != 30 && requested != 60) return 1;
    int fd = open(argv[1], O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return 1;
    const auto formats = enumerate(fd, requested);
    close(fd);
    if (formats.empty()) return 1;
    const auto& best = *std::min_element(formats.begin(), formats.end(), [&](const Format& a, const Format& b) {
        return a.mode.rank(requested, preview) < b.mode.rank(requested, preview);
    });
    std::printf("%s %u %u %u %u %u\n", best.pixel, best.mode.width, best.mode.height, best.interval.denominator,
                best.interval.numerator, best.mode.bitrate(requested));
}
