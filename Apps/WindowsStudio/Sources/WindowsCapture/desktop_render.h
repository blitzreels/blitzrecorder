#pragma once

#include "include/windows_capture.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>
#include <vector>

struct StudioZoomEvent {
    double start, peakStart, peakEnd, end, x, y, scale;
};

struct SceneMarker {
    double time;
    br_scene_style style;
};

struct CanvasMask {
    double x, y, width, height;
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

struct StudioExportRecipe {
    int fps = 30;
    std::vector<StudioZoomEvent> zoom;
    std::vector<SceneMarker> scenes;
    std::vector<CanvasMask> masks;
    double microphoneVolume = 1;
    double systemVolume = 1;
    bool smartCamera = false;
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
    if (!recipe.pointer || !style.screen_enabled) return;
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

inline br_scene_style desktopStyleAt(const br_scene_style& base, const StudioExportRecipe& recipe, double seconds) {
    auto style = base;
    auto next = std::upper_bound(recipe.scenes.begin(), recipe.scenes.end(), seconds,
        [](double t, const SceneMarker& marker) { return t < marker.time; });
    if (next != recipe.scenes.begin()) style = std::prev(next)->style;
    style.canvas_width = base.canvas_width;
    style.canvas_height = base.canvas_height;
    applyPointer(recipe, seconds, style);
    if (recipe.zoom.empty()) return style;
    style.zoom_scale = 1;
    style.zoom_center_x = style.zoom_center_y = 0.5;
    auto upcoming = std::upper_bound(recipe.zoom.begin(), recipe.zoom.end(), seconds,
        [](double t, const StudioZoomEvent& z) { return t < z.start; });
    if (upcoming == recipe.zoom.begin()) return style;
    const auto& z = *std::prev(upcoming);
    if (z.end <= seconds) return style;
    const double t = std::clamp((std::min)(
        (seconds - z.start) / (std::max)(.001, z.peakStart - z.start),
        (z.end - seconds) / (std::max)(.001, z.end - z.peakEnd)), 0.0, 1.0);
    const double weight = t * t * (3 - 2 * t);
    style.zoom_scale += (z.scale - 1) * weight;
    style.zoom_center_x += (z.x - .5) * weight;
    style.zoom_center_y += (z.y - .5) * weight;
    if (recipe.smartCamera && style.screen_enabled && style.screen_w >= 0.7 && style.camera_w < 0.5
        && (style.camera_x + style.camera_w / 2 > 0.5) == (z.x >= 0.5)) {
        style.camera_x += (1.0 - style.camera_w - 2 * style.camera_x) * weight;
    }
    return style;
}

inline void applyPrivacyMasks(unsigned char* pixels, unsigned width, unsigned height, const StudioExportRecipe& recipe) {
    if (!pixels) return;
    for (auto mask : recipe.masks) {
        auto left = static_cast<unsigned>(width * std::clamp(mask.x, 0.0, 1.0));
        auto top = static_cast<unsigned>(height * std::clamp(mask.y, 0.0, 1.0));
        auto right = static_cast<unsigned>(std::ceil(width * std::clamp(mask.x + mask.width, 0.0, 1.0)));
        auto bottom = static_cast<unsigned>(std::ceil(height * std::clamp(mask.y + mask.height, 0.0, 1.0)));
        if (right <= left || bottom <= top) continue;
        for (auto y = top; y < bottom; ++y) {
            auto* p = pixels + (y * width + left) * 4;
            for (auto x = left; x < right; ++x, p += 4) {
                p[0] = p[1] = p[2] = 0;
                p[3] = 255;
            }
        }
    }
}

inline std::int16_t scaledAudio(int sample, double gain) {
    return static_cast<std::int16_t>(std::clamp(std::lround(sample * gain), -32768L, 32767L));
}
