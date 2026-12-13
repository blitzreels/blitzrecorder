#if defined(_WIN32)

#include "windows_capture.h"
#include "capture_common.h"
#include "capture_session.h"
#include "compose_export.h"
#include "dxgi_duplicator.h"
#include "mf_camera.h"
#include "wgc_capturer.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

class LivePreviewSession {
public:
    ~LivePreviewSession() { stop(); }

    int start(int monitorIndex, void* hwnd, bool includeCamera, const CaptureOptions& options) {
        stop();
        running_.store(true);
        wantCamera_ = includeCamera;
        recipe_ = options.previewRecipe;
        if (options.screen) screenThread_ = std::thread([this, monitorIndex, hwnd, region = options.region]() {
            br::RoInit ro;
            ro.init();
            WgcCapturer wgc;
            DesktopDuplicator dxgi;
            bool useWgc = false;
            if (hwnd) {
                useWgc = SUCCEEDED(wgc.openWindow(reinterpret_cast<HWND>(hwnd)));
            } else {
                useWgc = SUCCEEDED(wgc.open(monitorIndex));
                if (!useWgc) {
                    dxgi.open(monitorIndex);
                }
            }
            std::vector<std::uint8_t> frame;
            while (running_.load()) {
                UINT w = 0, h = 0;
                HRESULT hr = useWgc
                    ? wgc.acquireBGRA(60, frame, w, h)
                    : dxgi.acquireBGRA(60, frame, w, h);
                if (SUCCEEDED(hr) && hr != S_FALSE && w >= 2 && h >= 2 && frame.size() >= static_cast<size_t>(w) * h * 4) {
                    std::lock_guard<std::mutex> lock(frameMu_);
                    if (!region.crop(frame, w, h)) {
                        br::setLastError("Screen size changed. Select the recording area again.");
                        screenBuf_.clear();
                        break;
                    }
                    screenBuf_ = frame;
                    screenW_ = w;
                    screenH_ = h;
                } else {
                    std::this_thread::sleep_for(std::chrono::milliseconds(20));
                }
            }
            wgc.close();
            dxgi.close();
        });
        if (includeCamera) {
            cameraThread_ = std::thread([this, id = options.cameraId, fps = options.fps]() {
                br::ComInit com;
                com.init(COINIT_MULTITHREADED);
                if (FAILED(camera_.open(id, fps, true))) {
                    return;
                }
                std::vector<std::uint8_t> frame;
                while (running_.load()) {
                    UINT w = 0, h = 0;
                    HRESULT hr = camera_.readBGRA(frame, w, h);
                    if (SUCCEEDED(hr) && w >= 2 && h >= 2 && frame.size() >= static_cast<size_t>(w) * h * 4) {
                        std::lock_guard<std::mutex> lock(frameMu_);
                        camBuf_ = frame;
                        camW_ = w;
                        camH_ = h;
                    } else {
                        std::this_thread::sleep_for(std::chrono::milliseconds(25));
                    }
                }
                camera_.close();
            });
        }
        return 0;
    }

    void stop() {
        running_.store(false);
        camera_.abort();
        if (screenThread_.joinable()) screenThread_.join();
        if (cameraThread_.joinable()) cameraThread_.join();
        std::lock_guard<std::mutex> lock(frameMu_);
        screenBuf_.clear();
        camBuf_.clear();
        screenW_ = 0;
        screenH_ = 0;
        camW_ = 0;
        camH_ = 0;
    }

    int copyComposed(
        const br_scene_style* style,
        unsigned char* bgra,
        unsigned int maxBytes,
        unsigned int* width,
        unsigned int* height
    ) {
        if (!style || !bgra) return 1;
        std::vector<std::uint8_t> scr;
        std::vector<std::uint8_t> cam;
        UINT sw = 0, sh = 0, cw = 0, ch = 0;
        {
            std::lock_guard<std::mutex> lock(frameMu_);
            if ((wantCamera_ || screenBuf_.empty()) && camBuf_.empty()) return 1;
            scr = screenBuf_;
            sw = screenW_;
            sh = screenH_;
            if (wantCamera_ && !camBuf_.empty()) {
                cam = camBuf_;
                cw = camW_;
                ch = camH_;
            }
        }
        if (!scr.empty()) applyPrivacyMasks(scr.data(), sw, sh, recipe_, 0, MaskTarget::screen);
        if (!cam.empty()) applyPrivacyMasks(cam.data(), cw, ch, recipe_, 0, MaskTarget::camera);
        unsigned outW = 0, outH = 0;
        const int rc = composeStyledBGRA(
            scr.empty() ? nullptr : scr.data(),
            sw,
            sh,
            cam.empty() ? nullptr : cam.data(),
            cw,
            ch,
            style,
            bgra,
            maxBytes,
            &outW,
            &outH
        );
        if (rc == 0) applyPrivacyMasks(bgra, outW, outH, recipe_, 0);
        if (width) *width = outW;
        if (height) *height = outH;
        return rc;
    }

private:
    std::atomic<bool> running_{false};
    StudioExportRecipe recipe_;
    bool wantCamera_ = false;
    std::thread screenThread_;
    std::thread cameraThread_;
    CameraReader camera_;
    std::mutex frameMu_;
    std::vector<std::uint8_t> screenBuf_;
    UINT screenW_ = 0;
    UINT screenH_ = 0;
    std::vector<std::uint8_t> camBuf_;
    UINT camW_ = 0;
    UINT camH_ = 0;
};

std::mutex gSessionMu;
std::unique_ptr<CaptureSession> gSession;
std::unique_ptr<LivePreviewSession> gPreview;
std::string gTakeDir;
bool gStarting = false;
bool gWantMic = false;

}  // namespace

int br_capture_start(
    const char* output_dir,
    int monitor_index,
    int include_system_audio,
    int include_mic,
    int include_camera,
    void* hwnd,
    int crop_x,
    int crop_y,
    int crop_width,
    int crop_height
) {
    return startDesktopCapture(output_dir, monitor_index, include_system_audio, include_mic, include_camera, hwnd,
                               crop_x, crop_y, crop_width, crop_height, {});
}

bool toggleCapturePause() {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession && gSession->togglePause();
}

double takeCaptureMicPeak() {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession ? gSession->takeMicPeak() : 0;
}

double captureSeconds() {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession ? gSession->seconds() : 0;
}

int startDesktopCapture(const char* output_dir, int monitor_index, int include_system_audio, int include_mic,
                        int include_camera, void* hwnd, int crop_x, int crop_y, int crop_width, int crop_height,
                        const CaptureOptions& options) {
    // Release live pre-record preview before opening exclusive webcam/capture handles.
    br_preview_stop();

    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        if (gSession || gStarting) {
            br::setLastError("Capture is already running");
            return 1;
        }
        gStarting = true;
    }
    struct StartingGuard {
        ~StartingGuard() {
            std::lock_guard<std::mutex> lock(gSessionMu);
            gStarting = false;
        }
    } startingGuard;

    auto session = std::make_unique<CaptureSession>(options);
    const int rc = session->start(
        output_dir,
        monitor_index,
        include_system_audio != 0,
        include_mic != 0,
        include_camera != 0,
        hwnd,
        crop_x,
        crop_y,
        crop_width,
        crop_height
    );
    if (rc != 0) {
        br::removeTakeDirectory(output_dir);
        return rc;
    }
    std::lock_guard<std::mutex> lock(gSessionMu);
    gSession = std::move(session);
    gTakeDir = output_dir ? output_dir : "";
    gWantMic = include_mic != 0;
    return 0;
}

int br_capture_stop(void) {
    std::unique_ptr<CaptureSession> session;
    std::string takeDir;
    bool wantMic = false;
    // Release live pre-record preview before opening exclusive webcam/capture handles.
    br_preview_stop();

    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        session = std::move(gSession);
        takeDir = std::move(gTakeDir);
        wantMic = gWantMic;
        gWantMic = false;
    }
    int rc = 0;
    if (session) {
        rc = session->stop();
    } else {
        br::setLastError("");
    }
    if (!takeDir.empty() && session) {
        const std::string screen = br::joinUtf8Path(takeDir, "screen.mp4");
        const std::string mic = br::joinUtf8Path(takeDir, "audio.m4a");
        const std::int64_t screenBytes = br::fileSizeUtf8(screen.c_str());
        const std::int64_t micBytes = br::fileSizeUtf8(mic.c_str());
        br::syncTakeSidecarsFromDisk(takeDir.c_str());
        if (!session->hasScreen() && br::fileSizeUtf8(br::joinUtf8Path(takeDir, "camera.mp4").c_str()) < 512) {
            br::setLastError("No camera video was recorded. Check the selected camera.");
            return 1;
        }
        if (session->hasScreen() && screenBytes < 512) {
            br::setLastError("Take is missing screen.mp4. Allow Screen recording in Windows Settings > Privacy.");
            br::openSettingsUri(L"ms-settings:privacy-graphicscapture");
            return 1;
        }
        if (wantMic && micBytes < 256) {
            br::setLastError("Take is missing microphone audio. Allow Microphone in Windows Settings > Privacy.");
            br::openSettingsUri(L"ms-settings:privacy-microphone");
            return 1;
        }
    }
    return rc;
}

int br_capture_copy_preview(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
) {
    std::lock_guard<std::mutex> lock(gSessionMu);
    if (!gSession) {
        return 1;
    }
    return gSession->copyPreview(bgra, max_bytes, width, height);
}

int br_preview_start(int monitor_index, void* hwnd, int include_camera) {
    return startDesktopPreview(monitor_index, hwnd, include_camera != 0, {});
}

int startDesktopPreview(int monitor_index, void* hwnd, bool include_camera, const CaptureOptions& options) {
    std::unique_ptr<LivePreviewSession> oldPreview;
    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        if (gSession || gStarting) {
            return 1;
        }
        oldPreview = std::move(gPreview);
    }
    oldPreview.reset();

    auto next = std::make_unique<LivePreviewSession>();
    next->start(monitor_index, hwnd, include_camera, options);
    std::lock_guard<std::mutex> lock(gSessionMu);
    if (gSession || gStarting) {
        return 1;
    }
    gPreview = std::move(next);
    return 0;
}

int br_preview_stop(void) {
    std::unique_ptr<LivePreviewSession> oldPreview;
    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        oldPreview = std::move(gPreview);
    }
    oldPreview.reset();
    return 0;
}

int br_preview_copy_composed(
    const br_scene_style* style,
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
) {
    std::lock_guard<std::mutex> lock(gSessionMu);
    if (!gPreview) {
        return 1;
    }
    return gPreview->copyComposed(style, bgra, max_bytes, width, height);
}

int br_capture_alive(void) {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession && gSession->videoLooping() ? 1 : 0;
}

#else
[[maybe_unused]] static int br_windows_capture_tu_capture_abi = 0;
#endif
