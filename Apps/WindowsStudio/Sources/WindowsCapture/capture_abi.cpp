#if defined(_WIN32)

#include "windows_capture.h"
#include "capture_common.h"
#include "recording_recovery.h"
#include "capture_session.h"
#include "compose_export.h"
#include "dxgi_duplicator.h"
#include "mf_camera.h"
#include "camera_controls_win.h"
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
        auto watch = [this, fps = options.fps](CameraPreview& track, const std::string& id) {
            track.id = id;
            track.worker = std::thread([this, &track, id, fps]() {
                br::ComInit com;
                com.init(COINIT_MULTITHREADED);
                if (FAILED(track.reader.open(id, fps, true))) return;
                std::vector<std::uint8_t> frame;
                while (running_.load()) {
                    UINT w = 0, h = 0;
                    HRESULT hr = track.reader.readBGRA(frame, w, h);
                    if (FAILED(hr)) break;
                    if (w >= 2 && h >= 2 && frame.size() >= static_cast<size_t>(w) * h * 4) {
                        std::lock_guard<std::mutex> lock(frameMu_);
                        track.frame.swap(frame);
                        track.width = w;
                        track.height = h;
                    } else {
                        std::this_thread::sleep_for(std::chrono::milliseconds(25));
                    }
                }
                track.reader.close();
            });
        };
        if (includeCamera) {
            watch(camera_, options.cameraId);
            if (!options.extraCameraIds.empty()) watch(second_, options.extraCameraIds.front());
        }
        return 0;
    }

    Microsoft::WRL::ComPtr<IMFMediaSource> sourceFor(const std::string& id) {
        for (auto* camera : {&camera_, &second_}) {
            if (camera->id == id) return camera->reader.activeSource();
        }
        return {};
    }

    void stop() {
        running_.store(false);
        camera_.reader.abort();
        second_.reader.abort();
        if (screenThread_.joinable()) screenThread_.join();
        for (auto* camera : {&camera_, &second_}) {
            if (camera->worker.joinable()) camera->worker.join();
            camera->frame.clear();
            camera->width = camera->height = 0;
        }
        screenBuf_.clear();
        screenW_ = screenH_ = 0;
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
        std::vector<std::uint8_t> cam, other;
        UINT sw = 0, sh = 0, cw = 0, ch = 0, ow = 0, oh = 0;
        {
            std::lock_guard<std::mutex> lock(frameMu_);
            if ((wantCamera_ || screenBuf_.empty()) && camera_.frame.empty()) return 1;
            if (style->second_camera_enabled && second_.frame.empty()) return 1;
            scr = screenBuf_;
            sw = screenW_;
            sh = screenH_;
            if (wantCamera_) {
                cam = camera_.frame;
                cw = camera_.width;
                ch = camera_.height;
            }
            if (style->second_camera_enabled) {
                other = second_.frame;
                ow = second_.width;
                oh = second_.height;
            }
        }
        if (!other.empty()) applyPrivacyMasks(other.data(), ow, oh, recipe_, 0, MaskTarget::camera);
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
            &outH,
            {other.empty() ? nullptr : other.data(), ow, oh}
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
    struct CameraPreview {
        CameraReader reader;
        std::string id;
        std::thread worker;
        std::vector<std::uint8_t> frame;
        UINT width = 0, height = 0;
    };
    CameraPreview camera_, second_;
    std::mutex frameMu_;
    std::vector<std::uint8_t> screenBuf_;
    UINT screenW_ = 0;
    UINT screenH_ = 0;
};

std::mutex gSessionMu;
std::unique_ptr<CaptureSession> gSession;
std::unique_ptr<LivePreviewSession> gPreview;
std::string gTakeDir;
recording_recovery::Recording gRecording;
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

std::string readCameraControls(const std::string& id, const std::string& key, int requested) {
    const auto cameras = CameraReader::devices();
    if (id.empty() || std::none_of(cameras.begin(), cameras.end(), [&](const auto& c) { return c.id == id; })) return {};
    Microsoft::WRL::ComPtr<IMFMediaSource> source;
    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        if (gSession || gStarting) return {};
        if (gPreview) source = gPreview->sourceFor(id);
    }
    desktop_camera::CameraProperties device;
    return device.settings(source.Get(), id, key, requested).value_or("");
}

bool toggleCapturePause() {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession && gSession->togglePause();
}

double takeCaptureMicPeak() {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession ? gSession->takeMicPeak() : 0;
}

bool switchCaptureWindow(WindowChange change) {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession && gSession->switchWindow(std::move(change));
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

    recording_recovery::Recording marker;
    if (!output_dir || !output_dir[0] || !marker.begin(output_dir)) {
        br::setLastError("Could not start recording safely. Choose a writable recording folder.");
        return 1;
    }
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
        marker.finish();
        br::removeTakeDirectory(output_dir);
        return rc;
    }
    std::lock_guard<std::mutex> lock(gSessionMu);
    gRecording = std::move(marker);
    gSession = std::move(session);
    gTakeDir = output_dir ? output_dir : "";
    gWantMic = include_mic != 0;
    return 0;
}

int br_capture_stop(void) {
    std::unique_ptr<CaptureSession> session;
    std::string takeDir;
    recording_recovery::Recording marker;
    bool wantMic = false;
    // Release live pre-record preview before opening exclusive webcam/capture handles.
    br_preview_stop();

    {
        std::lock_guard<std::mutex> lock(gSessionMu);
        session = std::move(gSession);
        takeDir = std::move(gTakeDir);
        marker = std::move(gRecording);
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
        if (!br::syncTakeSidecarsFromDisk(takeDir.c_str())) return 1;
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
    if (!rc && !marker.finish()) {
        br::setLastError("Could not finish saving the recording. Reopen BlitzRecorder for recovery.");
        return 1;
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
    if (gSession && style) return gSession->copyMonitor(*style, bgra, max_bytes, width, height);
    if (!gPreview) return 1;
    return gPreview->copyComposed(style, bgra, max_bytes, width, height);
}

int br_capture_alive(void) {
    std::lock_guard<std::mutex> lock(gSessionMu);
    return gSession && gSession->videoLooping() ? 1 : 0;
}

#else
[[maybe_unused]] static int br_windows_capture_tu_capture_abi = 0;
#endif
