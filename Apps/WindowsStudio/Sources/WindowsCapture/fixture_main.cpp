#if !defined(_WIN32)

int main() {
    return 1;
}

#else

#include "windows_capture.h"
#include "capture_common.h"
#include "compose_export.h"
#include "mf_sink.h"
#include "recording_recovery.h"
#include <cmath>
#include <cstdlib>
#include <cstring>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include <windows.h>
#include <objbase.h>

namespace {

std::string joinUtf8(const char* directory, const char* name) {
    std::string path = directory ? directory : "";
    if (!path.empty() && path.back() != '\\' && path.back() != '/') {
        path += '\\';
    }
    path += name;
    return path;
}

bool privacyExample(std::vector<std::uint8_t>& pixels) {
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = 320;
    info.bmiHeader.biHeight = -180;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    void* bits = nullptr;
    HDC dc = CreateCompatibleDC(nullptr);
    if (!dc) return false;
    auto image = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    auto font = CreateFontW(-25, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                            CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH, L"Arial");
    bool ok = false;
    if (image && font && bits) {
        const auto oldImage = SelectObject(dc, image);
        const auto oldFont = SelectObject(dc, font);
        RECT page{0, 0, 320, 180};
        RECT strip{0, 148, 320, 180};
        FillRect(dc, &page, reinterpret_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
        SetDCBrushColor(dc, RGB(0, 255, 0));
        FillRect(dc, &strip, reinterpret_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
        constexpr wchar_t email[] = L"alex@example.com";
        constexpr wchar_t card[] = L"4242 4242 4242 4242";
        ok = TextOutW(dc, 22, 23, email, ARRAYSIZE(email) - 1) &&
             TextOutW(dc, 22, 88, card, ARRAYSIZE(card) - 1) && GdiFlush();
        if (ok) {
            std::memcpy(pixels.data(), bits, pixels.size());
            for (size_t i = 3; i < pixels.size(); i += 4) pixels[i] = 255;
        }
        SelectObject(dc, oldFont);
        SelectObject(dc, oldImage);
    }
    if (font) DeleteObject(font);
    if (image) DeleteObject(image);
    DeleteDC(dc);
    return ok;
}

int interruptFixture(const char* root) {
    if (FAILED(MFStartup(MF_VERSION))) return 1;
    const auto directory = br::utf8ToWide(root);
    recording_recovery::Recording recording;
    if (!recording.begin(root)) return 4;
    VideoSink screen;
    AudioSink mic;
    screen.enableRecovery();
    mic.enableRecovery();
    HRESULT hr = screen.open(br::joinPath(directory, L"screen.mp4"), 320, 180, 30, false, 1200000);
    if (FAILED(hr)) {
        std::fprintf(stderr, "Interrupted video setup failed 0x%08lx %s\n", hr, br_capture_last_error());
        return 2;
    }
    hr = mic.open(br::joinPath(directory, L"audio.m4a"), 48000, 2);
    if (FAILED(hr)) {
        std::fprintf(stderr, "Interrupted audio setup failed 0x%08lx %s\n", hr, br_capture_last_error());
        return 3;
    }
    std::vector<std::uint8_t> pixels(320 * 180 * 4, 255);
    if (!privacyExample(pixels)) return 6;
    std::vector<std::int16_t> audio(3200);
    for (int frame = 0; frame < 360; ++frame) {
        const auto pts = frame * 10000000LL / 30;
        for (int i = 0; i < 1600; ++i) {
            const auto v = static_cast<std::int16_t>(12100 * std::sin((frame * 1600 + i) * (2 * 3.14159265 * 440 / 48000)));
            audio[i * 2] = audio[i * 2 + 1] = v;
        }
        const auto end = (frame + 1) * 10000000LL / 30;
        if (FAILED(screen.writeBGRA(pixels.data(), 320 * 4, pts, end - pts)) ||
            FAILED(mic.writePCM16(audio.data(), 1600, pts))) return 4;
    }
    Sleep(200);
    std::puts("Exiting without finalizing 12s of camera-free screen and audio data");
    std::_Exit(23);
}

int fail(const char* prefix) {
    std::fprintf(stderr, "%s: %s\n", prefix, br_capture_last_error());
    return 1;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2 || !argv[1] || !argv[1][0]) {
        std::fprintf(stderr, "usage: BlitzRecorderFixture OUTPUT_DIR\n");
        return 1;
    }
    const char* directory = argv[1];
    CreateDirectoryW(br::utf8ToWide(directory).c_str(), nullptr);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);

    std::setvbuf(stdout, nullptr, _IONBF, 0);
    if (argc == 3 && std::string(argv[2]) == "--interrupt") return interruptFixture(directory);
    if (!validateDesktopCompositor()) return fail("D3D11 renderer validation failed");
    std::puts("Validated D3D11 screen and camera layers");

    const int exported = br_export_composed_fixture(
        directory,
        1280,
        720,
        0.68,
        0.68,
        0.28,
        0.28,
        90,
        30
    );
    if (exported != 0) {
        return fail("fixture export failed");
    }
    std::printf("exported fixture %s encoder=%s\n", directory, br_last_video_encoder());

    const std::string screen = joinUtf8(directory, "screen.mp4");
    const std::string camera = joinUtf8(directory, "camera.mp4");
    const std::string mic = joinUtf8(directory, "audio.m4a");
    const std::string composed = joinUtf8(directory, "export.mp4");
    if (br_compose_take(screen.c_str(), camera.c_str(), composed.c_str(), 0.68, 0.68, 0.28, 0.28) != 0) {
        return fail("take compose failed");
    }

    if (br_player_open_take(
            screen.c_str(),
            camera.c_str(),
            mic.c_str(),
            "",
            nullptr,
            0,
            0.68,
            0.68,
            0.28,
            0.28
        )
        != 0) {
        return fail("fixture playback failed");
    }

    std::vector<unsigned char> pixels(static_cast<size_t>(7680) * 4320 * 4);
    int frames = 0;
    int ended = 0;
    int ticks = 0;
    unsigned int width = 0;
    unsigned int height = 0;
    int64_t takeHns = 0;
    while (ended == 0 && ticks < 500) {
        const int code = br_player_tick(
            pixels.data(),
            static_cast<unsigned int>(pixels.size()),
            &width,
            &height,
            &takeHns,
            &ended
        );
        ++ticks;
        if (code != 0) {
            break;
        }
        ++frames;
    }
    br_player_close();
    if (frames <= 0) {
        std::fprintf(stderr, "fixture playback decoded 0 frames\n");
        return 1;
    }
    std::printf("decoded %d parallel frames from %s\n", frames, directory);
    return 0;
}

#endif
