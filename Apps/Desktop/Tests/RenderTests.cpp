#include "../../WindowsStudio/Sources/WindowsCapture/desktop_background.h"
#include "../../WindowsStudio/Sources/WindowsCapture/desktop_render.h"
#include "../../WindowsStudio/Sources/WindowsCapture/playback_tempo.h"
#include "../../WindowsStudio/Sources/WindowsCapture/music_track.h"
#include "../Native/camera_modes.h"
#include "../Native/live_capture.h"
#include "../Native/camera_controls.h"
#include "../Native/microphone_mixer.h"
#include "../../WindowsStudio/Sources/WindowsCapture/window_fit.h"
#include <cassert>
#include <chrono>
#include <sstream>
#include "../../WindowsStudio/Sources/WindowsCapture/recording_fragments.h"

void checkPlaybackTempo() {
    PlaybackClock clock;
    assert(!clock.valid(0, 1) && !clock.valid(3, 1) && !clock.valid(1, -1));
    for (double rate : {.5, .75, 1., 1.25, 1.5, 2., 2.5}) {
        assert(clock.valid(rate, .5));
        clock.rate = rate;
        clock.reset(1'500'000, 10'000);
        assert(clock.target(110'000) == 1'500'000 + static_cast<int64_t>(rate * 100'000));
        StereoTempo queue;
        std::vector<std::int16_t> stereo(48000 * 2);
        for (int i = 0; i < 48000; ++i) {
            stereo[2 * i] = static_cast<std::int16_t>(std::lround(16000 * std::sin(i * 2 * 3.14159265359 * 440 / 48000)));
            stereo[2 * i + 1] = -stereo[2 * i];
        }
        for (int i = 0; i < 48000; i += 773) queue.append(stereo.data() + i * 2, (std::min)(773, 48000 - i), rate);
        queue.finish(rate);
        assert(queue.ready() == static_cast<int>(48000 / rate));
        std::vector<std::int16_t> played(queue.ready() * 2);
        queue.mix(played.data(), queue.ready(), .5);
        assert(queue.ready() == 0);
        int crossings = 0;
        for (size_t i = 2; i < played.size(); i += 2) {
            assert(std::abs(played[i]) <= 8000 && played[i] == -played[i + 1]);
            if (played[i - 2] < 0 && played[i] >= 0) ++crossings;
        }
        assert(std::abs(crossings * rate - 440) < 8);
    }
}

void checkMusicTrack() {
    const auto path = std::filesystem::temp_directory_path() /
        ("Music " + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".wav");
    const auto header = musicHeader(16);
    const std::int16_t data[8] = {600, -600, 800, -800, 1000, -1000, 1200, -1200};
    {
        std::ofstream file(path, std::ios::binary);
        file.write(reinterpret_cast<const char*>(header.data()), header.size());
        file.write(reinterpret_cast<const char*>(data), sizeof(data));
    }
    const std::vector<br_kept_range> ranges{{0, 5000000}, {15000000, 30000000}};
    assert(editedFrame(30000000, ranges) == 96000);
    assert(editedFrame(15000000, ranges) == 24000);
    assert(editedFrame(15100000, ranges) == 24480);
    {
        MusicTrack music;
        assert(music.open(path));
        music.seek(24003, 96000, 96000);
        std::int16_t output[12] = {32700, -32700};
        assert(music.read(output, 6, 0.5) == 6);
        assert(output[0] == 32767 && output[1] == -32768);
        assert(output[2] == 300 && output[3] == -300 && output[10] == 300);
        music.seek(78000, 78001, 96000);
        std::int16_t tail[2]{};
        assert(music.read(tail, 4, 1) == 1 && tail[0] == 300 && tail[1] == -300);
        assert(!music.active());
        music.setDucking({{0.25, 0.9}});
        const auto level = [&](int frame) {
            music.seek(frame, 96000, 96000);
            std::int16_t samples[2]{};
            assert(music.read(samples, 1, 1.0) == 1);
            return samples[0];
        };
        assert(level(24000) == 150);
        assert(level(48000) == 600);
        assert(level(12000) == 600);
        assert(level(13920) == 375);
        assert(level(37200) == 375);
    }
    std::filesystem::remove(path);
}

void checkRecordingArea() {
    unsigned width = 64, height = 48;
    std::vector<std::uint8_t> screen(width * height * 4);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            screen[4 * (y * width + x)] = x;
            screen[4 * (y * width + x) + 1] = y;
        }
    }
    const auto copy = screen;
    for (auto invalid : std::vector<CaptureRegion>{{2, 0, 64, 32, 64, 48}, {-2, 4, 48, 36, 64, 48},
                                                   {0, 0, 48, 36, 80, 48}, {5, 0, 16, 16, 64, 48}}) {
        assert(!invalid.crop(screen, width, height) && screen == copy);
    }
    const CaptureRegion area{8, 12, 48, 36, 64, 48};
    assert(area.crop(screen, width, height));
    assert(width == 48 && height == 36 && screen.size() == width * height * 4);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            assert(screen[4 * (y * width + x)] == x + 8);
            assert(screen[4 * (y * width + x) + 1] == y + 12);
        }
    }
}

void checkCameraModeSelection() {
    using desktop_camera::Mode;
    const Mode hd{1920,1080,59.94};
    const Mode ultra{3840,2160,29.97};
    const Mode native{1920,1080,30};
    const Mode square{2160,2160,30};
    const Mode below{3840,2160,25};
    const Mode above{7680,4320,60};
    assert(hd.valid() && ultra.valid() && above.valid());
    assert(ultra.rank(30,false) < hd.rank(30,false));
    assert(hd.rank(60,false) < ultra.rank(60,false));
    assert(hd.rank(30,true) < ultra.rank(30,true));
    assert(native.rank(30,false) < square.rank(30,false));
    assert(native.rank(30,false) < below.rank(30,false));
    assert(native.rank(30,false) < hd.rank(30,false));
    assert(native.rank(30,false) < above.rank(30,false));
    assert((!Mode{320,0,30}.valid() && !Mode{1921,1080,30}.valid()));
    assert((!Mode{8192,8192,60}.valid()));
    assert(ultra.bitrate(30) == 24'883'200 && ultra.bitrate(60) == 34'836'480);
    assert(native.bitrate(30) == 6'220'800 && above.bitrate(60) == 60'000'000);
}

void checkMicrophoneMixer() {
    MicrophoneMixer mixer(2);
    std::vector<MicrophoneMixer::Stereo> isolated;
    MicrophoneMixer::Stereo mix;
    mixer.append(0, {-32768, 32767, 200, -100, 8000, 9000});
    assert(mixer.read(isolated, mix, false) == 0);
    mixer.append(1, {-32768, 32767, -200, 300});
    assert(mixer.read(isolated, mix, false) == 2);
    assert(mix == MicrophoneMixer::Stereo({-32768, 32767, 0, 100}));
    assert(isolated[0][2] == 200 && isolated[1][2] == -200);
    mixer.append(1, {2000, -9000, 4000, 2000});
    assert(mixer.read(isolated, mix, false) == 1 && mix[0] == 5000 && mix[1] == 0);
    assert(mixer.read(isolated, mix, true) == 1 && mix[0] == 2000 && mix[1] == 1000);
    assert(!mixer.stalled());
    mixer.append(0, MicrophoneMixer::Stereo(48000, 2000));
    assert(mixer.read(isolated, mix, false) == 12000 && mix.back() == 1000);
    MicrophoneMixer unavailable(3);
    unavailable.append(1, MicrophoneMixer::Stereo(200000, 20));
    assert(unavailable.stalled() && unavailable.read(isolated, mix, false) == 0);
}

void checkBackgroundImages() {
    using namespace desktop_background;
    assert(moves(106) && moves(140) && !moves(112) && !moves(custom));
    assert(frame(0) == 0 && frame(.25) == 3 && frame(7.999) == 95 && frame(8) == 0);
    assert(frame(12345.25) == 15);
    const int token = library.insert({L"test.jpg", 0.012});
    assert(library.insert({L"test.jpg", 0.012}) == token);
    assert(library.image(token).path == L"test.jpg");
    assert(library.image(library.insert({L"test.jpg", 0.035})).blur == 0.035);
    assert(library.insert({L"test.jpg", 0.1}) < custom);
    const auto horizontal = cover(1000, 1000, 16, 9);
    const auto vertical = cover(1000, 1000, 9, 16);
    assert(horizontal.x == 0 && horizontal.height == 563 && horizontal.y == 218);
    assert(vertical.y == 0 && vertical.width == 563 && vertical.x == 218);
    std::vector<uint8_t> grid(128 * 64 * 4);
    for (int i = 0; i < 128 * 64; ++i) {
        grid[4*i] = i % 128 < 64 ? 0 : 255;
        grid[4*i+1] = i < 128 * 32 ? 255 : 0;
        grid[4*i+2] = 110;
    }
    blur(grid, 128, 64, 0.035);
    assert(grid[0] == 0 && grid[127*4] == 255);
    assert(grid[63*4] > 80 && grid[63*4] < 128);
    assert(grid[(128*32)*4+1] > 80 && grid[(128*32)*4+1] < 128);
    for (int i = 0; i < 128 * 64; ++i) assert(grid[4*i+2] == 110 && grid[4*i+3] == 255);
}

void checkRecordRecovery() {
    const std::string header("\0\0\0\010moov", 8);
    const std::string start("\0\0\0\010moof", 8);
    const std::string data("\0\0\0\014mdatdata", 12);
    const std::string large("\0\0\0\001mdat\0\0\0\0\0\0\0\024data", 20);
    const auto intact = header + start + data;
    auto length = [](const std::string& bytes) {
        std::istringstream input(bytes);
        auto count = completeFragments(input);
        assert(input.tellg() == std::streampos(0));
        return count;
    };
    assert(!length(header + data));
    assert(!length(start + data));
    assert(!length(header + start));
    assert(length(intact) == intact.size());
    assert(length(intact + start + large) == intact.size() + 28);
    for (size_t i = 0; i < large.size(); ++i)
        assert(length(intact + start + large.substr(0, i)) == intact.size());
}

void checkLiveCapture() {
    br::LiveCapture capture;
    std::vector<std::int16_t> audio(48000 * 2, 17);
    std::vector<std::uint8_t> screen(2048 * 1080 * 4, 137);
    capture.push(false, audio.data(), 48000, 0);
    capture.frame(screen.data(), 2048 * 4, 2048, 1080, 0);
    assert(capture.drain().empty() && capture.snapshot().bgra.empty());
    capture.begin(true, true);
    for (int i = 0; i < 21; ++i) {
        audio[0] = static_cast<std::int16_t>(i);
        capture.push(false, audio.data(), 48000, i * 10000000);
    }
    capture.push(true, audio.data(), 48000, 27000000);
    auto packets = capture.drain();
    assert(packets.size() == 2 && packets[0].start == 1 && packets[1].start == 2.7);
    assert(!packets[0].system && packets[1].system && packets[0].pcm.front() == 1);
    assert(packets[0].pcm.size() == 20 * 48000 * 2 && packets[0].pcm[19 * 48000 * 2] == 20);
    assert(capture.drain().empty());
    capture.frame(screen.data(), 2048 * 4, 2048, 1080, 10000000);
    auto image = capture.snapshot();
    assert(image.time == 1 && image.width == 1600 && image.bgra.back() == 137);
    capture.begin(false, false);
    assert(capture.snapshot().bgra.empty());
}

void checkWindowFit() {
    const WindowFit portrait(320,180,180,240);
    std::vector<std::uint8_t> pixels(180 * 240 * 4, 251), result;
    portrait.draw(pixels, 180, 240, result);
    assert(result.size() == 320 * 180 * 4 && portrait.contentWidth == 135);
    assert(result[4 * 160] == 251 && result[4 * 31] == 0);
    assert(std::abs(portrait.x(0.5) - 0.5) < 0.002 && portrait.y(0.) == 0.);
    const WindowFit wide(144,240,640,360);
    assert(wide.contentHeight == 81 && wide.y(0.05) > .3 && wide.y(.95) < .7);
    std::vector<std::uint8_t> corners = {0,0,0,255,255,255,255,255,255,255,255,255,0,0,0,255};
    WindowFit(3,3,2,2).draw(corners, 2, 2, result);
    assert(result[0] == 0 && result[16] == 128 && result[32] == 0);
}

int main() {
    checkWindowFit();
    checkLiveCapture();
    checkRecordRecovery();
    checkBackgroundImages();
    desktop_camera::Setting exposure{"exposure", -13, -1, 2, -3, -5, false};
    assert(exposure.accepts(-13) && exposure.accepts(-1) && exposure.accepts(-7));
    assert(!exposure.accepts(-12) && !exposure.accepts(1) && !exposure.accepts(-15));
    exposure.locked = true;
    assert(!exposure.accepts(-7));
    assert(desktop_camera::controlsJson({exposure}).find("\"locked\":true") != std::string::npos);
    checkCameraModeSelection();
    checkMicrophoneMixer();
    checkRecordingArea();
    std::vector<TitleImage> titles{{1., 3., .5, -1, 0, 2, 1, {10, 10, 10, 255, 40, 100, 200, 255}}};
    std::uint8_t titleFrame[8] = {};
    blendTitles(titleFrame, 2, 1, .9, titles);
    assert(titleFrame[2] == 0);
    blendTitles(titleFrame, 2, 1, 1.25, titles);
    assert(titleFrame[2] == 100 && titleFrame[6] == 0);
    blendTitles(titleFrame, 2, 1, 2., titles);
    assert(titleFrame[2] == 200);
    titleFrame[2] = 0;
    blendTitles(titleFrame, 2, 1, 3., titles);
    assert(titleFrame[2] == 0);
    checkMusicTrack();
    checkPlaybackTempo();
    br_scene_style base{};
    base.canvas_width = 1920;
    base.canvas_height = 1080;
    base.screen_enabled = base.camera_enabled = 1;
    base.screen_w = 1;
    base.camera_w = .2;
    base.camera_x = .75;
    StudioExportRecipe recipe;
    recipe.smartCamera = true;
    recipe.zoom.push_back({1, 1.5, 2, 2.5, .76, .35, 2});
    auto camera = base;
    camera.screen_enabled = 0;
    recipe.scenes.push_back({3, camera});
    auto target = base;
    target.camera_x = .25;
    target.camera_w = .7;
    target.camera_opacity = 1;
    target.camera_uv[2] = .5;
    target.background_style = 12;
    auto first = base;
    first.camera_uv[2] = 1;
    first.background_style = 23;
    StudioExportRecipe changing;
    changing.scenes.push_back({1, target, {.5, "quick", first, target}});
    auto middle = desktopStyleAt(base, changing, 1.25);
    assert(std::abs(middle.camera_x - .40625) < 1e-8);
    assert(std::abs(middle.camera_w - .54375) < 1e-8);
    assert(std::abs(middle.camera_opacity - .6875) < 1e-8);
    assert(std::abs(middle.camera_uv[2] - .65625) < 1e-8);
    assert(middle.previous_background == 23 && middle.background_style == 12);
    assert(std::abs(middle.background_blend - .3125) < 1e-8);
    assert(desktopStyleAt(base,changing,1.5).camera_x == .25);
    assert(desktopStyleAt(base,changing,1).camera_x == .75);
    assert(desktopStyleAt(base,changing,.99).background_style != 12);
    auto track = std::make_shared<PointerTrack>();
    track->samples.push_back({1, .2, .4, true, true, false, 1});
    track->samples.push_back({1.05, .6, .4, true, true, true, 1});
    track->samples.push_back({1.07, .9, .8, true, true, false, 2});
    track->clicks.push_back(track->samples[1]);
    recipe.pointer = track;
    auto keyed = recipe;
    keyed.zoomKeys = {{.5,.1,-1,.4,false},{1.5,.5,1,-.4,true},{2.5,.5,-1,.4,false}};
    auto linearPan = desktopStyleAt(base, keyed, .75);
    assert(std::abs(linearPan.zoom_scale - 1.25) < 1e-8);
    assert(std::abs(linearPan.zoom_center_x - .45) < 1e-8);
    assert(std::abs(linearPan.zoom_center_y - .52) < 1e-8);
    assert(std::abs(desktopStyleAt(base, keyed, 0).zoom_center_x - .45) < 1e-8);
    assert(std::abs(desktopStyleAt(base, keyed, 1.75).zoom_center_x - .671875) < 1e-8);
    assert(std::abs(desktopStyleAt(base, keyed, 3).zoom_center_x - .25) < 1e-8);
    auto start = desktopStyleAt(base, recipe, .2);
    assert(start.zoom_scale == 1 && start.pointer_scale == 0);
    auto peak = desktopStyleAt(base, recipe, 1.5);
    assert(peak.zoom_scale == 2 && std::abs(peak.camera_x - .05) < 1e-8);
    assert(peak.pointer_x == .9 && peak.pointer_scale == 1.5 && peak.click_effect);
    recipe.showCursor = false;
    auto hiddenPointer = desktopStyleAt(base, recipe, 1.5);
    assert(hiddenPointer.pointer_scale == 0 && !hiddenPointer.click_effect);
    assert(std::abs(desktopStyleAt(base, recipe, 1.25).zoom_scale - 4.0/3) < 1e-6);
    recipe.showCursor = true;
    assert(desktopStyleAt(base, recipe, 1.0).pointer_x == .4);
    assert(desktopStyleAt(base, recipe, 1.05).pointer_x == .6);
    auto end = desktopStyleAt(base, recipe, 2.7);
    assert(end.zoom_scale == 1 && !end.click_effect && end.camera_x == .75);
    assert(!desktopStyleAt(base, recipe, 3.2).screen_enabled);
    assert(desktopStyleAt(base, recipe, 2.0).screen_enabled);
    recipe.masks.push_back({.25, .25, .5, .5});
    recipe.masks.push_back({.85, .85, .7, .7});
    std::vector<unsigned char> data(4 * 4 * 4, 255);
    applyPrivacyMasks(data.data(), 4, 4, recipe, 0);
    for (unsigned i = 0; i < 16; ++i) {
        bool hidden = i == 5 || i == 6 || i == 9 || i == 10 || i == 15;
        assert(data[4 * i] == (hidden ? 0 : 255));
        assert(data[4 * i + 3] == 255);
    }
    ProtectedFrame frame;
    recipe.masks = {{0, 0, .5, .5, MaskTarget::screen, .2, 1, false},
                    {.5, 0, .5, 1, MaskTarget::camera, 0, 3, true}};
    auto raw = std::vector<unsigned char>(4 * 4 * 4, 255);
    raw[4 * 3] = 0;
    assert(frame.render(raw, 4, 4, recipe, .1, MaskTarget::screen) == raw.data());
    assert(frame.render(raw, 4, 4, recipe, .2, MaskTarget::screen)[0] == 0);
    assert(frame.render(raw, 4, 4, recipe, 1, MaskTarget::screen) == raw.data());
    assert(raw[0] == 255);
    auto blurred = frame.render(raw, 4, 4, recipe, 1, MaskTarget::camera);
    assert(blurred[4 * 3] == blurred[4 * 2] && blurred[4 * 3] > 0 && blurred[4 * 3] < 255);
    assert(blurred[0] == 255 && raw[4 * 3] == 0);
    std::vector<std::int16_t> audioBlock(20, 12000);
    const std::vector<VolumeRegion> volumeChanges = {{5, 10, .1}, {16, 22, .25}, {22, 24, 0}, {27, 38, .5}};
    applyVolumeRegions(audioBlock.data(), 20, 10, volumeChanges);
    for (int i = 0; i < 20; ++i) {
        assert(audioBlock[i] == (i < 4 ? 3000 : i < 8 ? 0 : i < 14 ? 12000 : 6000));
    }
    assert(scaledAudio(-21000, 2) == -32768 && scaledAudio(21000, 2) == 32767);
    assert(scaledAudio(21000, 0) == 0 && scaledAudio(12000, .25) == 3000);
}
