#pragma once

#include "include/windows_capture.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

struct CaptureRegion {
    int x = 0, y = 0, width = 0, height = 0;
    int sourceWidth = 0, sourceHeight = 0;

    bool selected() const {
        return x || y || width || height || sourceWidth || sourceHeight;
    }

    bool valid() const {
        return width >= 16 && height >= 16 && x >= 0 && y >= 0 &&
            sourceWidth >= width && sourceHeight >= height && sourceWidth <= 65536 && sourceHeight <= 65536 &&
            x <= sourceWidth - width && y <= sourceHeight - height && !((x | y | width | height) & 1);
    }

    bool crop(std::vector<std::uint8_t>& bgra, unsigned& w, unsigned& h) const {
        if (!selected()) return true;
        if (!valid() || static_cast<unsigned>(sourceWidth) != w || static_cast<unsigned>(sourceHeight) != h ||
            bgra.size() < static_cast<size_t>(w) * h * 4) return false;
        const size_t stride = static_cast<size_t>(width) * 4;
        for (int row = 0; row < height; ++row) {
            const size_t offset = (static_cast<size_t>(row + y) * w + x) * 4;
            std::memmove(bgra.data() + row * stride, bgra.data() + offset, stride);
        }
        bgra.resize(stride * height);
        w = width;
        h = height;
        return true;
    }
};

struct DesktopZoomKey {
    double time, amount, x, y;
    bool linear;
};

struct StudioZoomEvent {
    double start, peakStart, peakEnd, end, x, y, scale;
};

struct SceneTransition {
    double duration = 0;
    std::string curve;
    br_scene_style from{};
    br_scene_style to{};

    double progress(double elapsed) const {
        const double t = duration > 0 ? std::clamp(elapsed / duration, 0., 1.) : 1;
        if (curve == "quick") return t*t*(6 - 8*t + 3*t*t);
        if (curve == "glide") return t*t*t*(10 + t*(6*t - 15));
        if (curve == "easeInOut") return t*t*(3 - 2*t);
        return t;
    }

    void apply(br_scene_style& style, double elapsed) const {
        if (elapsed < 0 || elapsed >= duration) return;
        const double t = progress(elapsed);
        const auto& active = t < .5 ? from : to;
        style.screen_enabled = from.screen_enabled;
        style.camera_enabled = from.camera_enabled;
        style.second_camera_enabled = from.second_camera_enabled;
        style.camera_look = active.camera_look;
        style.second_camera_look = active.second_camera_look;
        style.camera_angle = active.camera_angle;
        style.second_camera_angle = active.second_camera_angle;
        style.camera_shape = from.camera_shape;
        style.camera_headroom = active.camera_headroom;
        style.camera_behind = from.camera_behind;
        style.screen_shadow = from.screen_shadow;
        style.camera_shadow = from.camera_shadow;
        style.second_camera_shadow = from.second_camera_shadow;
        style.previous_background = from.background_style;
        style.background_blend = 1 - t;
        const auto mix = [t](double a, double b) { return a + (b - a) * t; };
        for (auto property : {&br_scene_style::screen_x, &br_scene_style::screen_y, &br_scene_style::screen_w,
                 &br_scene_style::screen_h, &br_scene_style::camera_x, &br_scene_style::camera_y,
                 &br_scene_style::camera_w, &br_scene_style::camera_h, &br_scene_style::screen_opacity,
                 &br_scene_style::camera_opacity, &br_scene_style::second_camera_opacity,
                 &br_scene_style::screen_corner_radius, &br_scene_style::camera_corner_radius,
                 &br_scene_style::second_camera_radius}) {
            style.*property = mix(from.*property, to.*property);
        }
        for (int i = 0; i < 4; ++i) {
            style.screen_uv[i] = mix(from.screen_uv[i], to.screen_uv[i]);
            style.camera_uv[i] = mix(from.camera_uv[i], to.camera_uv[i]);
            style.second_camera_uv[i] = mix(from.second_camera_uv[i], to.second_camera_uv[i]);
            style.second_camera_rect[i] = mix(from.second_camera_rect[i], to.second_camera_rect[i]);
        }
    }
};

struct SceneMarker {
    double time;
    br_scene_style style;
    SceneTransition transition{};
};

enum class MaskTarget { canvas, screen, camera };

struct CanvasMask {
    double x, y, width, height;
    MaskTarget target = MaskTarget::canvas;
    double start = 0;
    double end = 0;
    bool blur = false;

    bool applies(MaskTarget layer, double time) const {
        return target == layer && time >= start && (end <= 0 || time < end);
    }
};

struct PointerSample {
    double time, x, y;
    bool visible, rendered, clicked;
    int segment;
};

struct PointerTrack {
    std::vector<PointerSample> samples;
    std::vector<PointerSample> clicks;
    bool hasPointer = false;
};

struct TitleImage {
    double start = 0, end = 0, fade = 0;
    int x = 0, y = 0;
    unsigned width = 0, height = 0;
    std::vector<std::uint8_t> pixels;
};

inline void blendTitles(std::uint8_t* output, unsigned width, unsigned height, double time,
                        const std::vector<TitleImage>& titles) {
    for (const auto& title : titles) {
        if (time < title.start || time >= title.end) continue;
        const double fade = (std::min)(title.fade, (title.end - title.start) / 2);
        const double opacity = fade > 0 ? (std::min)({1., (time - title.start) / fade, (title.end - time) / fade}) : 1;
        const int right = (std::min)(static_cast<int>(width), title.x + static_cast<int>(title.width));
        const int bottom = (std::min)(static_cast<int>(height), title.y + static_cast<int>(title.height));
        for (int y = (std::max)(0, title.y); y < bottom; ++y) {
            for (int x = (std::max)(0, title.x); x < right; ++x) {
                const auto* src = title.pixels.data() + ((y - title.y) * title.width + x - title.x) * 4;
                if (!src[3]) continue;
                auto* dest = output + (y * width + x) * 4;
                const auto alpha = static_cast<unsigned>(src[3] * opacity + .5);
                for (int channel = 0; channel < 3; ++channel) {
                    dest[channel] = static_cast<std::uint8_t>((src[channel] * alpha + dest[channel] * (255 - alpha) + 127) / 255);
                }
            }
        }
    }
}

struct CaptionSpan {
    double start, end;
};

struct CaptionLayer {
    std::string folder;
    int x = 0, y = 0;
    std::vector<CaptionSpan> spans;
};

struct VolumeRegion {
    std::int64_t startFrame;
    std::int64_t endFrame;
    double gain;

    bool operator==(const VolumeRegion& other) const {
        return startFrame == other.startFrame && endFrame == other.endFrame && gain == other.gain;
    }
};

struct DuckRange {
    double start;
    double end;

    double gain(double time) const {
        if (time < start || time >= end) return 1;
        const double attack = std::min(start + 0.08, end);
        const double release = std::max(attack, end - 0.25);
        if (time < attack) return 1 - 0.75 * (time - start) / std::max(0.001, attack - start);
        if (time > release) return 0.25 + 0.75 * (time - release) / std::max(0.001, end - release);
        return 0.25;
    }
};

struct StudioExportRecipe {
    int fps = 30;
    int videoBitrate = 0;
    int audioBitrate = 192000;
    std::string outputFormat = "mp4";
    std::string videoCodec = "h264";
    int speedTenths = 10;
    double rate() const { return speedTenths / 10.0; }
    double outputDuration() const { return editedDuration / rate(); }
    bool portableEncoder() const { return videoCodec == "prores" || videoCodec == "hevc"; }
    std::vector<StudioZoomEvent> zoom;
    std::vector<DesktopZoomKey> zoomKeys;
    std::vector<SceneMarker> scenes;
    std::vector<CanvasMask> masks;
    std::vector<TitleImage> titles;
    CaptionLayer captions;
    std::vector<VolumeRegion> microphoneRegions;
    std::vector<VolumeRegion> systemRegions;
    double microphoneVolume = 1;
    std::string processedMicrophone;
    double systemVolume = 1;
    std::vector<DuckRange> musicDucking;
    std::string musicPath;
    double musicVolume = 0;
    bool smartCamera = false;
    bool showCursor = true;
    bool smoothed = true;
    bool emphasize = true;
    double pointerScale = 1.5;
    int ink = 0;
    int effect = 0;
    std::shared_ptr<const PointerTrack> pointer;
    double editedDuration = 0;
    void (*progress)(int percent) = nullptr;
};

inline PointerSample smoothedPointer(const std::vector<PointerSample>& samples, std::size_t index) {
    auto point = samples[index];
    if (point.clicked || !point.visible || !point.rendered) return point;
    double x = 0, y = 0;
    int count = 0;
    const auto end = (std::min)(index + 5, samples.size());
    for (auto i = index > 4 ? index - 4 : 0; i < end; ++i) {
        const auto& item = samples[i];
        if (item.rendered && item.visible && item.segment == point.segment && std::abs(item.time - point.time) < 0.065) {
            x += item.x;
            y += item.y;
            ++count;
        }
    }
    if (count) {
        point.x = x / count;
        point.y = y / count;
    }
    return point;
}

inline void applyPointer(const StudioExportRecipe& recipe, double seconds, br_scene_style& style) {
    if (!recipe.showCursor || !recipe.pointer || !style.screen_enabled) return;
    auto after = [](double t, const PointerSample& p) { return t < p.time; };
    const auto& points = recipe.pointer->samples;
    const auto& clicks = recipe.pointer->clicks;
    auto next = std::upper_bound(points.begin(), points.end(), seconds, after);
    if (next != points.begin()) {
        auto index = static_cast<std::size_t>(next - points.begin() - 1);
        auto p = recipe.smoothed ? smoothedPointer(points, index) : points[index];
        if (p.visible && p.rendered) {
            if (next != points.end() && next->visible && next->rendered && next->segment == p.segment &&
                next->time - p.time < 0.15 && next->time > p.time) {
                auto q = recipe.smoothed ? smoothedPointer(points, index + 1) : *next;
                const auto t = (seconds - p.time) / (q.time - p.time);
                p.x += (q.x - p.x) * t;
                p.y += (q.y - p.y) * t;
            }
            style.pointer_x = p.x;
            style.pointer_y = p.y;
            style.pointer_scale = recipe.pointerScale;
            style.pointer_ink = recipe.ink;
        }
    }
    if (!recipe.emphasize) return;
    auto afterClick = std::upper_bound(clicks.begin(), clicks.end(), seconds, after);
    if (afterClick != clicks.begin()) {
        const auto& click = *std::prev(afterClick);
        const auto age = seconds - click.time;
        if (age < 0.66) {
            style.click_x = click.x;
            style.click_y = click.y;
            style.click_age = age;
            style.click_effect = recipe.effect + 1;
        }
    }
}

inline br_scene_style sampleZoom(br_scene_style style, const std::vector<DesktopZoomKey>& keys, double seconds) {
    if (keys.empty()) return style;
    auto after = std::upper_bound(keys.begin(), keys.end(), seconds,
        [](double t, const DesktopZoomKey& key) { return t < key.time; });
    const auto& from = after == keys.begin() ? keys.front() : *std::prev(after);
    const auto& to = after == keys.end() ? keys.back() : *after;
    const auto span = to.time - from.time;
    const auto t = span <= .0001 ? 1.0 : std::clamp((seconds - from.time) / span, 0.0, 1.0);
    const auto weight = to.linear ? t : t * t * (3 - 2 * t);
    const auto amount = std::clamp(from.amount + (to.amount - from.amount) * weight, 0.0, .75);
    style.zoom_scale = 1 / (1 - amount);
    style.zoom_center_x = .5 + (from.x + (to.x - from.x) * weight) * amount * .5;
    style.zoom_center_y = .5 + (from.y + (to.y - from.y) * weight) * amount * .5;
    return style;
}

inline br_scene_style desktopStyleAt(const br_scene_style& base, const StudioExportRecipe& recipe, double seconds) {
    auto style = base;
    auto next = std::upper_bound(recipe.scenes.begin(), recipe.scenes.end(), seconds,
        [](double t, const SceneMarker& marker) { return t < marker.time; });
    if (next != recipe.scenes.begin()) {
        const auto& marker = *std::prev(next);
        style = marker.style;
        marker.transition.apply(style, seconds - marker.time);
    }
    style.canvas_width = base.canvas_width;
    style.canvas_height = base.canvas_height;
    applyPointer(recipe, seconds, style);
    if (recipe.zoom.empty()) return sampleZoom(style, recipe.zoomKeys, seconds);
    style.zoom_scale = 1;
    style.zoom_center_x = style.zoom_center_y = 0.5;
    auto upcoming = std::upper_bound(recipe.zoom.begin(), recipe.zoom.end(), seconds,
        [](double t, const StudioZoomEvent& z) { return t < z.start; });
    if (upcoming == recipe.zoom.begin()) return sampleZoom(style, recipe.zoomKeys, seconds);
    const auto& z = *std::prev(upcoming);
    if (z.end <= seconds) return sampleZoom(style, recipe.zoomKeys, seconds);
    const double t = std::clamp((std::min)(
        (seconds - z.start) / (std::max)(.001, z.peakStart - z.start),
        (z.end - seconds) / (std::max)(.001, z.end - z.peakEnd)), 0.0, 1.0);
    const double weight = t * t * (3 - 2 * t);
    style.zoom_scale = 1 / (1 - (1 - 1 / std::clamp(z.scale, 1.0, 4.0)) * weight);
    style.zoom_center_x += (z.x - .5) * weight;
    style.zoom_center_y += (z.y - .5) * weight;
    if (recipe.smartCamera && style.screen_enabled && style.screen_w >= 0.7 && style.camera_w < 0.5
        && (style.camera_x + style.camera_w / 2 > 0.5) == (z.x >= 0.5)) {
        style.camera_x += (1.0 - style.camera_w - 2 * style.camera_x) * weight;
    }
    return sampleZoom(style, recipe.zoomKeys, seconds);
}

inline void blurRegion(unsigned char* pixels, unsigned width, unsigned height, unsigned stride, unsigned radius) {
    std::vector<unsigned char> temp(static_cast<std::size_t>(width) * height * 4);
    auto pass = [radius](const unsigned char* src, unsigned char* dest, unsigned length, unsigned lines,
                         unsigned srcStep, unsigned srcLine, unsigned destStep, unsigned destLine) {
        for (unsigned j = 0; j < lines; ++j) {
            unsigned sums[3]{};
            unsigned front = 0, back = 0;
            for (unsigned i = 0; i < length; ++i) {
                while (front < length && front <= i + radius) {
                    const auto* p = src + j * srcLine + front++ * srcStep;
                    for (int c = 0; c < 3; ++c) sums[c] += p[c];
                }
                while (back + radius < i) {
                    const auto* p = src + j * srcLine + back++ * srcStep;
                    for (int c = 0; c < 3; ++c) sums[c] -= p[c];
                }
                auto* out = dest + j * destLine + i * destStep;
                for (int c = 0; c < 3; ++c) out[c] = static_cast<unsigned char>(sums[c] / (front - back));
                out[3] = 255;
            }
        }
    };
    for (int i = 0; i < 3; ++i) {
        pass(pixels, temp.data(), width, height, 4, stride, 4, 4 * width);
        pass(temp.data(), pixels, height, width, 4 * width, 4, stride, 4);
    }
}

inline void applyPrivacyMasks(unsigned char* pixels, unsigned width, unsigned height, const StudioExportRecipe& recipe,
                              double time, MaskTarget target = MaskTarget::canvas) {
    if (!pixels) return;
    for (const auto& mask : recipe.masks) {
        if (!mask.applies(target, time)) continue;
        auto left = static_cast<unsigned>(width * std::clamp(mask.x, 0.0, 1.0));
        auto top = static_cast<unsigned>(height * std::clamp(mask.y, 0.0, 1.0));
        auto right = static_cast<unsigned>(std::ceil(width * std::clamp(mask.x + mask.width, 0.0, 1.0)));
        auto bottom = static_cast<unsigned>(std::ceil(height * std::clamp(mask.y + mask.height, 0.0, 1.0)));
        if (right <= left || bottom <= top) continue;
        if (mask.blur) {
            blurRegion(pixels + (top * width + left) * 4, right - left, bottom - top, width * 4,
                       (std::max)(8u, (std::min)(width, height) / 40));
            continue;
        }
        for (auto y = top; y < bottom; ++y) {
            auto* p = pixels + (y * width + left) * 4;
            for (auto x = left; x < right; ++x, p += 4) {
                p[0] = p[1] = p[2] = 0;
                p[3] = 255;
            }
        }
    }
}

struct CameraFrameView {
    const unsigned char* pixels = nullptr;
    unsigned width = 0;
    unsigned height = 0;
};

struct ProtectedFrame {
    std::vector<unsigned char> scratch;

    const unsigned char* render(const std::vector<unsigned char>& original, unsigned width, unsigned height,
                                const StudioExportRecipe& recipe, double time, MaskTarget target) {
        if (original.empty() || original.size() < static_cast<std::size_t>(width) * height * 4) return nullptr;
        for (const auto& mask : recipe.masks) {
            if (!mask.applies(target, time)) continue;
            scratch = original;
            applyPrivacyMasks(scratch.data(), width, height, recipe, time, target);
            return scratch.data();
        }
        return original.data();
    }
};

inline std::int16_t scaledAudio(int sample, double gain) {
    return static_cast<std::int16_t>(std::clamp(std::lround(sample * gain), -32768L, 32767L));
}

inline void applyVolumeRegions(std::int16_t* samples, std::int64_t startFrame, std::int64_t frames,
                               const std::vector<VolumeRegion>& regions) {
    if (!samples || frames <= 0 || regions.empty()) return;
    auto it = std::partition_point(regions.begin(), regions.end(),
        [startFrame](const VolumeRegion& region) { return region.endFrame <= startFrame; });
    for (; it != regions.end() && it->startFrame < startFrame + frames; ++it) {
        const auto first = (std::max)(startFrame, it->startFrame) - startFrame;
        const auto end = (std::min)(startFrame + frames, it->endFrame) - startFrame;
        for (auto sample = first * 2; sample < end * 2; ++sample) {
            samples[sample] = scaledAudio(samples[sample], it->gain);
        }
    }
}
