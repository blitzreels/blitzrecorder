#if defined(_WIN32)

#include "capture_session.h"

#include "capture_common.h"
#include "../../../Desktop/Native/live_capture.h"
#include "compose_export.h"
#include "dxgi_duplicator.h"
#include "mf_camera.h"
#include "../../../Desktop/Native/camera_modes.h"
#include "../../../Desktop/Native/microphone_mixer.h"
#include <memory>
#include "mf_sink.h"
#include "monitor_list.h"
#include "wasapi_capture.h"
#include "wgc_capturer.h"
#include "window_fit.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>

#include <avrt.h>
#include <mfapi.h>
#include <mferror.h>
#include <windows.h>

int CaptureSession::start(
    const char* outputDir,
    int monitorIndex,
    bool systemAudio,
    bool mic,
    bool camera,
    void* hwnd,
    int cropX,
    int cropY,
    int cropW,
    int cropH
) {
    if (running_.load()) {
        br::setLastError("Capture is already running");
        return 1;
    }
    if (!outputDir || !outputDir[0]) {
        br::setLastError("output_dir is empty");
        return 1;
    }
    br::setLastError("");
    const std::wstring directory = br::utf8ToWide(outputDir);
    if (directory.empty()) {
        br::setLastError("output_dir is not valid UTF-8");
        return 1;
    }

    HRESULT mfHr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(mfHr) && mfHr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed (install the Media Feature Pack on N/KN SKUs)", mfHr);
        return 1;
    }

    running_ = true;
    switchesWindows_ = options_.screen && hwnd && !options_.region.selected() && !cropW && !cropH;
    previewCamera_ = camera;
    takeDir_ = outputDir;
    pipX_ = 0.68;
    pipY_ = 0.68;
    pipW_ = 0.28;
    pipH_ = 0.28;
    br::readCameraPip(outputDir, pipX_, pipY_, pipW_, pipH_);
    if (hwnd) {
        cropX_ = 0;
        cropY_ = 0;
        cropW_ = 0;
        cropH_ = 0;
    } else {
        cropX_ = cropX;
        cropY_ = cropY;
        cropW_ = cropW;
        cropH_ = cropH;
    }
    {
        std::lock_guard<std::mutex> lock(previewMu_);
        preview_.clear();
        previewW_ = 0;
        previewH_ = 0;
        cameraSamples_.clear();
        if (camera) cameraSamples_.resize(1 + options_.extraCameraIds.size());
    }
    videoReady_ = false;
    camerasPending_ = camera ? options_.extraCameraIds.size() + 1 : 0;
    cameraReady_ = !camera;
    inputInterrupted_ = false;
    for (std::size_t i = 0; i < camerasPending_; ++i)
        cameras_.push_back(std::make_unique<CameraReader>());
    loopbackReady_ = !systemAudio;
    micReady_ = !mic;
    videoHr_ = static_cast<long>(0x80004005L);
    cameraHr_ = 0;
    loopbackHr_ = 0;
    micHr_ = 0;

    if (options_.screen) videoThread_ = std::thread(&CaptureSession::videoMain, this, directory, monitorIndex, hwnd);
    for (std::size_t i = 0; i < cameras_.size(); ++i)
        cameraThreads_.emplace_back(&CaptureSession::cameraMain, this, directory, i);
    if (systemAudio) {
        loopbackThread_ = std::thread(
            &CaptureSession::audioMain,
            this,
            br::joinPath(directory, L"system-audio.m4a"),
            true
        );
    }
    if (mic && !options_.extraMicrophoneIds.empty()) {
        micThread_ = std::thread(&CaptureSession::recordMicrophones, this, directory);
    } else if (mic) {
        micThread_ = std::thread(
            &CaptureSession::audioMain,
            this,
            br::joinPath(directory, L"audio.m4a"),
            false
        );
    }

    const ULONGLONG deadline = GetTickCount64() + 70000;
    ULONGLONG optionalDeadline = 0;
    ULONGLONG micDeadline = 0;
    auto requiredReady = [&] {
        return videoReady_ && (!mic || micReady_) && (!camera || cameraReady_);
    };
    std::unique_lock<std::mutex> lock(readyMu_);
    for (;;) {
        if ((requiredReady() && loopbackReady_) || (cameraReady_ && FAILED(cameraHr_)) || (videoReady_ && FAILED(videoHr_))) {
            break;
        }
        if (GetTickCount64() >= deadline) {
            break;
        }
        if (videoReady_ && !FAILED(videoHr_) && mic) {
            if (micDeadline == 0) {
                // First-run Microphone consent sits on this thread's wait. 8s
                // was killing Start while the user was still clicking Allow.
                micDeadline = GetTickCount64() + 60000;
            }
            if (FAILED(micHr_) || (!micReady_ && GetTickCount64() >= micDeadline)) {
                break;
            }
        }
        if (requiredReady()) {
            if (FAILED(videoHr_) || (mic && FAILED(micHr_))) {
                break;
            }
            if (optionalDeadline == 0) {
                optionalDeadline = GetTickCount64() + 4000;
            }
            if (GetTickCount64() >= optionalDeadline) {
                break;
            }
        }
        const ULONGLONG now = GetTickCount64();
        const DWORD slice = static_cast<DWORD>((std::min)(static_cast<ULONGLONG>(50), deadline - now));
        readyCv_.wait_for(lock, std::chrono::milliseconds(slice));
        lock.unlock();
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) {
                running_ = false;
                PostQuitMessage(static_cast<int>(msg.wParam));
                br::setLastError("capture start cancelled");
                stop();
                return 1;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        lock.lock();
    }
    if (camera && (FAILED(cameraHr_) || (!cameraReady_ && (videoReady_ ? SUCCEEDED(videoHr_) : !options_.screen)))) {
        const bool denied = cameraHr_ == static_cast<long>(0x80070005L);
        lock.unlock();
        if (denied) br::openSettingsUri(L"ms-settings:privacy-webcam");
        br::setLastError("Camera unavailable. Check your selected camera and Windows permissions, or turn off the camera.");
        stop();
        return 1;
    }
    if (!videoReady_ || FAILED(videoHr_)) {
        lock.unlock();
        const bool denied = videoHr_ == static_cast<long>(0x80070005L)
            || videoHr_ == static_cast<long>(0x887A002BL);
        if (!videoReady_) {
            br::setLastError("No screen frame. Allow Screen recording in Windows Settings > Privacy.");
            br::openSettingsUri(L"ms-settings:privacy-graphicscapture");
        } else if (denied) {
            br::openSettingsUri(L"ms-settings:privacy-graphicscapture");
        }
        stop();
        return 1;
    }
    if (mic && (!micReady_ || FAILED(micHr_))) {
        lock.unlock();
        const bool denied = micHr_ == static_cast<long>(0x80070005L)
            || micHr_ == static_cast<long>(0x887A002BL);
        if (!micReady_) {
            br::setLastError("Microphone did not start. Allow Microphone in Windows Settings > Privacy.");
            br::openSettingsUri(L"ms-settings:privacy-microphone");
        } else if (denied) {
            br::openSettingsUri(L"ms-settings:privacy-microphone");
        } else if (!options_.extraMicrophoneIds.empty()) {
            br::setLastError("Could not start all selected microphones. Check the devices and try again.");
        }
        stop();
        return 1;
    }
    if (systemAudio && (FAILED(loopbackHr_) || !loopbackReady_)) {
        br::setLastError(loopbackReady_ ? "System audio failed to start." : "Waiting for system audio.");
    }
    return 0;
}

std::int64_t CaptureSession::sampleTime() {
    std::lock_guard<std::mutex> lock(clockMu_);
    if (pausedHns_) return -1;
    auto now = br::qpcHns();
    if (!startHns_) startHns_ = now;
    return now - startHns_;
}

bool CaptureSession::togglePause() {
    std::lock_guard<std::mutex> lock(clockMu_);
    auto now = br::qpcHns();
    if (!pausedHns_) {
        pausedHns_ = now;
        return true;
    }
    startHns_ += now - pausedHns_;
    pausedHns_ = 0;
    return false;
}

double CaptureSession::seconds() {
    std::lock_guard<std::mutex> lock(clockMu_);
    if (!startHns_) return 0;
    return static_cast<double>((pausedHns_ ? pausedHns_ : br::qpcHns()) - startHns_) / 1e7;
}

bool CaptureSession::switchWindow(WindowChange change) {
    if (!switchesWindows_ || !running_ || sampleTime() < 0) return false;
    std::lock_guard<std::mutex> lock(windowMu_);
    if (windowRequest_) return false;
    windowRequest_ = std::make_unique<WindowChange>(std::move(change));
    return true;
}

int CaptureSession::stop() {
    running_ = false;
    for (auto& device : cameras_) device->abort();
    if (videoThread_.joinable()) {
        videoThread_.join();
    }
    {
        std::lock_guard<std::mutex> lock(windowMu_);
        if (windowRequest_) windowRequest_->finish(false);
        windowRequest_.reset();
    }
    for (auto& thread : cameraThreads_) if (thread.joinable()) thread.join();
    cameraThreads_.clear();
    if (loopbackThread_.joinable()) {
        loopbackThread_.join();
    }
    if (micThread_.joinable()) {
        micThread_.join();
    }
    cameras_.clear();
    if (inputInterrupted_) {
        br::setLastError("A recording input stopped. The captured files are in your recordings folder.");
        return 1;
    }
    return 0;
}

int CaptureSession::copyPreview(unsigned char* bgra, unsigned int maxBytes, unsigned int* width, unsigned int* height) {
    std::vector<std::uint8_t> screen;
    std::vector<std::uint8_t> camera;
    unsigned int screenW = 0;
    unsigned int screenH = 0;
    unsigned int camW = 0;
    unsigned int camH = 0;
    {
        std::lock_guard<std::mutex> lock(previewMu_);
        if (preview_.empty() || previewW_ == 0 || previewH_ == 0) {
            return 1;
        }
        screen = preview_;
        screenW = previewW_;
        screenH = previewH_;
        if (!cameraSamples_.empty()) {
            camera = cameraSamples_.front().frame;
            camW = cameraSamples_.front().width;
            camH = cameraSamples_.front().height;
        }
    }
    if (width) {
        *width = screenW;
    }
    if (height) {
        *height = screenH;
    }
    const size_t needed = static_cast<size_t>(screenW) * screenH * 4;
    if (!bgra || maxBytes < needed) {
        return 1;
    }
    if (previewCamera_ && !camera.empty() && camW >= 2 && camH >= 2) {
        composePipBGRA(
            screen.data(),
            screenW,
            screenH,
            camera.data(),
            camW,
            camH,
            bgra,
            maxBytes,
            pipX_,
            pipY_,
            pipW_,
            pipH_
        );
    } else {
        std::memcpy(bgra, screen.data(), needed);
    }
    if (width) {
        *width = screenW;
    }
    if (height) {
        *height = screenH;
    }
    return 0;
}

void CaptureSession::publishPreview(const std::vector<std::uint8_t>& bgra, unsigned int width, unsigned int height) {
    std::lock_guard<std::mutex> lock(previewMu_);
    preview_ = bgra;
    previewW_ = width;
    previewH_ = height;
}

void CaptureSession::publishCameraPreview(std::size_t angle, const std::vector<std::uint8_t>& bgra, unsigned width, unsigned height) {
    std::lock_guard<std::mutex> lock(previewMu_);
    auto& sample = cameraSamples_[angle];
    sample.frame = bgra;
    sample.width = width;
    sample.height = height;
}

int CaptureSession::copyMonitor(const br_scene_style& style, unsigned char* pixels, unsigned capacity,
                                unsigned* width, unsigned* height) {
    if (!options_.monitorRecording) return 1;
    CameraSample main, second;
    unsigned sw = 0, sh = 0;
    std::vector<std::uint8_t> screen;
    {
        std::lock_guard<std::mutex> lock(previewMu_);
        if (style.screen_enabled) {
            if (preview_.empty()) return 1;
            screen = preview_;
            sw = previewW_;
            sh = previewH_;
        }
        auto select = [this](int angle, CameraSample& sample) {
            if (angle < 1 || static_cast<std::size_t>(angle) > cameraSamples_.size()) return false;
            sample = cameraSamples_[static_cast<std::size_t>(angle - 1)];
            return !sample.frame.empty();
        };
        if (style.camera_enabled && !select(style.camera_angle, main)) return 1;
        if (style.second_camera_enabled && !select(style.second_camera_angle, second)) return 1;
    }
    return composeStyledBGRA(screen.empty() ? nullptr : screen.data(), sw, sh,
        main.frame.empty() ? nullptr : main.frame.data(), main.width, main.height,
        &style, pixels, capacity, width, height,
        {second.frame.empty() ? nullptr : second.frame.data(), second.width, second.height});
}

bool CaptureSession::waitForVideoReady() {
    std::unique_lock<std::mutex> lock(readyMu_);
    while (running_.load() && !videoReady_) {
        readyCv_.wait_for(lock, std::chrono::milliseconds(50));
    }
    return running_.load() && videoReady_ && !FAILED(videoHr_);
}

void CaptureSession::videoMain(std::wstring directory, int monitorIndex, void* hwnd) {
    br::ComInit com;
    const long comHr = com.init(COINIT_MULTITHREADED);
    if (FAILED(comHr)) {
        br::setLastError("CoInitializeEx failed on the video thread", comHr);
        std::lock_guard<std::mutex> lock(readyMu_);
        videoReady_ = true;
        videoHr_ = comHr;
        readyCv_.notify_all();
        return;
    }
    br::RoInit ro;
    ro.init();
    DWORD mmcssIndex = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Capture", &mmcssIndex);

    auto wgc = std::make_unique<WgcCapturer>();
    std::unique_ptr<WgcCapturer> candidate;
    std::unique_ptr<WindowChange> change;
    std::vector<std::uint8_t> nextPixels;
    ULONGLONG windowDeadline = 0;
    DesktopDuplicator dxgi;
    dxgi.requestSeparateCursor(options_.separateCursor);
    wgc->requestSeparateCursor(options_.separateCursor);
    HWND window = static_cast<HWND>(hwnd);
    HRESULT hr = E_FAIL;
    bool useWgc = false;
    if (window) {
        hr = wgc->openWindow(window);
        useWgc = SUCCEEDED(hr);
    } else {
        hr = wgc->open(monitorIndex);
        useWgc = SUCCEEDED(hr);
        if (!useWgc) {
            hr = dxgi.open(monitorIndex);
        }
    }
    UINT width0 = 0;
    UINT height0 = 0;
    UINT areaPickerW = 0;
    UINT areaPickerH = 0;
    LONG desktopX = 0, desktopY = 0;
    if (!window) {
        const std::vector<br::AttachedOutput> outputs = br::listAttachedOutputs();
        if (monitorIndex >= 0 && static_cast<size_t>(monitorIndex) < outputs.size()) {
            desktopX = outputs[static_cast<size_t>(monitorIndex)].left;
            desktopY = outputs[static_cast<size_t>(monitorIndex)].top;
            areaPickerW = outputs[static_cast<size_t>(monitorIndex)].width;
            areaPickerH = outputs[static_cast<size_t>(monitorIndex)].height;
        }
    }
    VideoSink sink;
    sink.enableRecovery();
    bool sinkOpen = false;
    struct CursorRecSample {
        double time;
        double x;
        double y;
        bool clicked;
        bool visible;
        bool rendered;
    };
    const auto logPath = br::joinPath(directory, L".blitzrecorder-cursor.jsonl");
    std::ofstream checkpoint(logPath, std::ios::binary | std::ios::trunc);
    const auto makeRow = [](const CursorRecSample& s) {
        char row[200];
        std::snprintf(
            row,
            sizeof(row),
            "{\"time\":%.4f,\"x\":%.4f,\"y\":%.4f,\"clicked\":%s,\"visible\":%s,\"rendered\":%s,\"segment\":0}",
            s.time,
            s.x,
            s.y,
            s.clicked ? "true" : "false",
            s.visible ? "true" : "false",
            s.rendered ? "true" : "false"
        );
        return std::string(row);
    };
    std::vector<CursorRecSample> cursorSamples;
    bool prevLeftDown = false;
    RECT captureBounds{};
    if (window && IsWindow(window)) {
        GetWindowRect(window, &captureBounds);
    } else {
        captureBounds.left = desktopX + cropX_;
        captureBounds.top = desktopY + cropY_;
        captureBounds.right = captureBounds.left + (cropW_ > 0 ? cropW_ :
            areaPickerW > 0 ? static_cast<LONG>(areaPickerW) : GetSystemMetrics(SM_CXSCREEN));
        captureBounds.bottom = captureBounds.top + (cropH_ > 0 ? cropH_ :
            areaPickerH > 0 ? static_cast<LONG>(areaPickerH) : GetSystemMetrics(SM_CYSCREEN));
    }

    auto signalVideo = [&](HRESULT value) {
        std::lock_guard<std::mutex> lock(readyMu_);
        if (videoReady_) {
            return;
        }
        videoReady_ = true;
        videoHr_ = value;
        readyCv_.notify_all();
    };

    if (FAILED(hr)) {
        signalVideo(hr);
        if (mmcss) {
            AvRevertMmThreadCharacteristics(mmcss);
        }
        return;
    }

    const std::int64_t frameDuration = 10'000'000 / options_.fps;
    std::vector<std::uint8_t> bgra;
    std::vector<std::uint8_t> fitted;
    std::int64_t nextFrame = 0;
    const ULONGLONG firstFrameDeadline = GetTickCount64() + 60000;
    ULONGLONG silentGiveUp = GetTickCount64() + 60000;
    bool gotFrame = false;
    videoLooping_ = true;
    while (running_.load()) {
        UINT width = 0;
        UINT height = 0;
        if (useWgc) {
            bool switched = false;
            if (switchesWindows_ && !change) {
                std::lock_guard<std::mutex> guard(windowMu_);
                change = std::move(windowRequest_);
                windowDeadline = GetTickCount64() + 5000;
            }
            if (change) {
                DWORD owner = 0;
                GetWindowThreadProcessId(change->window, &owner);
                bool valid = GetTickCount64() < windowDeadline && owner && owner == change->owner &&
                    IsWindowVisible(change->window) && !IsIconic(change->window) && sampleTime() >= 0 &&
                    (!change->follow || GetForegroundWindow() == change->window);
                if (valid && !candidate) {
                    candidate = std::make_unique<WgcCapturer>();
                    candidate->requestSeparateCursor(options_.separateCursor);
                    valid = SUCCEEDED(candidate->openWindow(change->window));
                }
                if (valid) {
                    UINT nextW = 0, nextH = 0;
                    hr = candidate->acquireBGRA(4, nextPixels, nextW, nextH);
                    valid = SUCCEEDED(hr);
                    if (hr == S_OK && nextW >= 2 && nextH >= 2 && !nextPixels.empty() && running_) {
                        window = change->window;
                        wgc = std::move(candidate);
                        bgra.swap(nextPixels);
                        width = nextW;
                        height = nextH;
                        switched = true;
                    }
                }
                if (!valid || switched) {
                    change->finish(switched);
                    change.reset();
                    candidate.reset();
                }
            }
            if (!switched) hr = wgc->acquireBGRA(80, bgra, width, height);
            const bool wgcDead = FAILED(hr) && hr != S_FALSE;
            const bool wgcSilent = !gotFrame && (hr == S_FALSE || bgra.empty()) &&
                GetTickCount64() >= silentGiveUp;
            if (wgcDead || wgcSilent) {
                if (!window && SUCCEEDED(dxgi.open(monitorIndex))) {
                    wgc->close();
                    useWgc = false;
                    silentGiveUp = GetTickCount64() + 3000;
                    continue;
                }
                if (window && wgcSilent) {
                    br::setLastError("No window frames. Restore the window; DXGI cannot capture a single window.");
                } else if (wgcSilent) {
                    br::setLastError(
                        "No screen frames from Graphics Capture or Desktop Duplication. Allow Screen recording in Windows Settings > Privacy, and use an interactive desktop (not Session 0 / RDP service session)."
                    );
                }
                signalVideo(FAILED(hr) ? hr : HRESULT_FROM_WIN32(ERROR_TIMEOUT));
                running_ = false;
                break;
            }
        } else {
            hr = dxgi.acquireBGRA(80, bgra, width, height);
            if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_INVALID_CALL) {
                dxgi.rebind();
                continue;
            }
            if (hr == DXGI_ERROR_ACCESS_DENIED || hr == DXGI_ERROR_UNSUPPORTED) {
                br::setLastError(
                    "Desktop Duplication access denied. Allow Screen recording in Windows Settings > Privacy, and use an interactive desktop (not Session 0 / RDP service session).",
                    hr
                );
                signalVideo(hr);
                running_ = false;
                break;
            }
            const bool dxgiSilent = !gotFrame && (hr == S_FALSE || bgra.empty()) &&
                GetTickCount64() >= silentGiveUp;
            if (dxgiSilent) {
                br::setLastError(
                    "No screen frames from Desktop Duplication. Allow Screen recording in Windows Settings > Privacy, and use an interactive desktop (not Session 0 / RDP service session)."
                );
                signalVideo(HRESULT_FROM_WIN32(ERROR_TIMEOUT));
                running_ = false;
                break;
            }
        }
        const bool timedOut = !gotFrame && GetTickCount64() >= firstFrameDeadline;
        if (hr == S_FALSE || FAILED(hr) || bgra.empty() || width < 2 || height < 2) {
            if (timedOut) {
                br::setLastError("No screen frame. Allow Screen recording in Windows Settings > Privacy.");
                signalVideo(HRESULT_FROM_WIN32(ERROR_TIMEOUT));
                break;
            }
            continue;
        }
        if (!options_.region.crop(bgra, width, height)) {
            br::setLastError("Screen size changed. Select the recording area again.");
            signalVideo(E_INVALIDARG);
            break;
        }
        int cropX = 0;
        int cropY = 0;
        int cropW = 0;
        int cropH = 0;
        if (!window && cropW_ >= 16 && cropH_ >= 16) {
            const UINT srcW = areaPickerW >= 16 ? areaPickerW : width;
            const UINT srcH = areaPickerH >= 16 ? areaPickerH : height;
            cropX = static_cast<int>((static_cast<std::int64_t>(cropX_) * width + srcW / 2) / srcW) & ~1;
            cropY = static_cast<int>((static_cast<std::int64_t>(cropY_) * height + srcH / 2) / srcH) & ~1;
            cropW = static_cast<int>((static_cast<std::int64_t>(cropW_) * width + srcW / 2) / srcW) & ~1;
            cropH = static_cast<int>((static_cast<std::int64_t>(cropH_) * height + srcH / 2) / srcH) & ~1;
            if (cropX < 0) {
                cropX = 0;
            }
            if (cropY < 0) {
                cropY = 0;
            }
            if (cropX > static_cast<int>(width) - 16) {
                cropX = 0;
            }
            if (cropY > static_cast<int>(height) - 16) {
                cropY = 0;
            }
            cropW = (std::min)(cropW, static_cast<int>(width) - cropX) & ~1;
            cropH = (std::min)(cropH, static_cast<int>(height) - cropY) & ~1;
            if (cropW < 16 || cropH < 16) {
                cropX = 0;
                cropY = 0;
                cropW = 0;
                cropH = 0;
            }
        }
        const UINT outW = cropW >= 16 ? static_cast<UINT>(cropW) : width;
        const UINT outH = cropH >= 16 ? static_cast<UINT>(cropH) : height;
        if (!sinkOpen) {
            const HRESULT openHr = sink.open(br::joinPath(directory, L"screen.mp4"), outW, outH, options_.fps, false, options_.screenBitrate);
            if (FAILED(openHr)) {
                signalVideo(openHr);
                break;
            }
            sinkOpen = true;
            width0 = outW;
            height0 = outH;
        }
        const WindowFit fit(width0, height0, width, height);
        const std::uint8_t* pixels = bgra.data();
        UINT stride = width * 4;
        if (cropW >= 16 && cropH >= 16) {
            fitted.assign(static_cast<size_t>(width0) * height0 * 4, 0);
            const int srcX = (std::min)(cropX, static_cast<int>(width) - 2) & ~1;
            const int srcY = (std::min)(cropY, static_cast<int>(height) - 2) & ~1;
            const UINT copyW = (std::min)(width0, width - static_cast<UINT>((std::max)(0, srcX)));
            const UINT copyH = (std::min)(height0, height - static_cast<UINT>((std::max)(0, srcY)));
            for (UINT y = 0; y < copyH; ++y) {
                std::memcpy(
                    fitted.data() + static_cast<size_t>(y) * width0 * 4,
                    bgra.data() + (static_cast<size_t>(srcY + static_cast<int>(y)) * width + static_cast<size_t>(srcX)) * 4,
                    static_cast<size_t>(copyW) * 4
                );
            }
            pixels = fitted.data();
            stride = width0 * 4;
            width = width0;
            height = height0;
        } else if (window && (width != width0 || height != height0)) {
            fit.draw(bgra, width, height, fitted);
            pixels = fitted.data();
            stride = width0 * 4;
            width = width0;
            height = height0;
        } else if (width != width0 || height != height0) {
            fitted.assign(static_cast<size_t>(width0) * height0 * 4, 0);
            const UINT copyW = (std::min)(width, width0);
            const UINT copyH = (std::min)(height, height0);
            for (UINT y = 0; y < copyH; ++y) {
                std::memcpy(
                    fitted.data() + static_cast<size_t>(y) * width0 * 4,
                    bgra.data() + static_cast<size_t>(y) * width * 4,
                    static_cast<size_t>(copyW) * 4
                );
            }
            pixels = fitted.data();
            stride = width0 * 4;
            width = width0;
            height = height0;
        }
        const std::int64_t now = sampleTime();
        if (now < 0 || now + frameDuration / 5 < nextFrame) continue;
        nextFrame = (std::max)(nextFrame + frameDuration, now + frameDuration * 4 / 5);
        const HRESULT writeHr = sink.writeBGRA(pixels, stride, now, frameDuration);
        if (SUCCEEDED(writeHr)) br::liveCapture.frame(pixels, stride, width, height, now);
        if (FAILED(writeHr)) {
            if (timedOut) {
                br::setLastError("H.264 screen write failed", writeHr);
                signalVideo(writeHr);
                break;
            }
            continue;
        }
        publishPreview(pixels == bgra.data() ? bgra : fitted, width, height);
        {
            CURSORINFO cursor{};
            cursor.cbSize = sizeof(cursor);
            if (GetCursorInfo(&cursor)) {
                const POINT pt = cursor.ptScreenPos;
                if (window && IsWindow(window)) {
                    GetWindowRect(window, &captureBounds);
                }
                RECT bounds = captureBounds;
                if (options_.region.selected()) {
                    bounds.left += options_.region.x;
                    bounds.top += options_.region.y;
                    bounds.right = bounds.left + options_.region.width;
                    bounds.bottom = bounds.top + options_.region.height;
                }
                const double bw = static_cast<double>((std::max)(1L, bounds.right - bounds.left));
                const double bh = static_cast<double>((std::max)(1L, bounds.bottom - bounds.top));
                const double nx = (std::min)(1.0, (std::max)(0.0, static_cast<double>(pt.x - bounds.left) / bw));
                const double ny = (std::min)(1.0, (std::max)(0.0, static_cast<double>(pt.y - bounds.top) / bh));
                const bool leftDown = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
                const bool visible = (cursor.flags & CURSOR_SHOWING) && PtInRect(&bounds, pt);
                const bool rendered = useWgc ? wgc->hasSeparateCursor() : dxgi.hasSeparateCursor();
                const bool clicked = visible && leftDown && !prevLeftDown;
                prevLeftDown = leftDown;
                const double sec = static_cast<double>(now) / 10'000'000.0;
                cursorSamples.push_back(CursorRecSample{sec, window ? fit.x(nx) : nx, window ? fit.y(ny) : ny,
                                                        clicked, visible, rendered});
                checkpoint << makeRow(cursorSamples.back()) << '\n';
                if (cursorSamples.size() % 15 == 0) checkpoint.flush();
            }
        }
        if (!gotFrame) {
            gotFrame = true;
            signalVideo(S_OK);
        }
    }
    if (!gotFrame) {
        signalVideo(HRESULT_FROM_WIN32(ERROR_CANCELLED));
    }
    if (sinkOpen && FAILED(sink.finalize())) inputInterrupted_ = true;
    if (!cursorSamples.empty()) {
        std::ofstream out(br::joinPath(directory, L"cursor-track.json"), std::ios::binary | std::ios::trunc);
        if (out.is_open()) {
            out << "{\"version\":2,\"samples\":[";
            for (size_t i = 0; i < cursorSamples.size(); ++i) {
                if (i > 0) out << ",";
                out << makeRow(cursorSamples[i]);
            }
            out << "]}";
            out.close();
            checkpoint.close();
            if (out) DeleteFileW(logPath.c_str());
        }
    } else {
        checkpoint.close();
        DeleteFileW(logPath.c_str());
    }
    if (change) change->finish(false);
    videoLooping_ = false;
    if (mmcss) {
        AvRevertMmThreadCharacteristics(mmcss);
    }
}

void CaptureSession::cameraMain(std::wstring directory, std::size_t index) {
    auto& camera = *cameras_[index];
    const auto& id = index == 0 ? options_.cameraId : options_.extraCameraIds[index - 1];
    const std::wstring name = index == 0 ? L"camera.mp4" : L"camera-" + std::to_wstring(index + 1) + L".mp4";
    const auto path = br::joinPath(directory, name.c_str());
    br::ComInit com;
    const long comHr = com.init(COINIT_MULTITHREADED);
    HRESULT hr = static_cast<HRESULT>(comHr);
    VideoSink sink;
    sink.enableRecovery();
    bool sinkOpen = false;
    bool announced = false;
    auto signal = [&](HRESULT value) {
        if (announced) {
            if (FAILED(value) && running_.load()) inputInterrupted_ = true;
            return;
        }
        announced = true;
        std::lock_guard<std::mutex> lock(readyMu_);
        if (FAILED(value)) cameraHr_ = value;
        cameraReady_ = --camerasPending_ == 0 || FAILED(cameraHr_);
        if (!options_.screen && index == 0) {
            videoReady_ = true;
            videoHr_ = value;
        }
        readyCv_.notify_all();
    };
    if (SUCCEEDED(hr)) {
        hr = camera.open(id, options_.fps, false);
    }
    if (FAILED(hr)) {
        signal(hr);
        return;
    }
    if ((options_.screen || index != 0) && !waitForVideoReady()) {
        signal(HRESULT_FROM_WIN32(ERROR_CANCELLED));
        return;
    }

    const std::int64_t frameDuration = 10'000'000 / options_.fps;
    std::int64_t nextFrame = 0;
    std::vector<std::uint8_t> bgra;
    while (running_.load()) {
        UINT width = 0;
        UINT height = 0;
        hr = camera.readBGRA(bgra, width, height);
        if (hr == S_FALSE || FAILED(hr) || bgra.empty() || width < 2 || height < 2) {
            if (FAILED(hr)) {
                signal(hr);
                break;
            }
            Sleep(8);
            continue;
        }
        if (!sinkOpen) {
            const auto mode = desktop_camera::Mode{width, height, double(options_.fps)};
            const auto bitrate = mode.bitrate(options_.fps, options_.cameraFloor, options_.cameraScale);
            hr = sink.open(path, width, height, options_.fps, false, bitrate);
            if (FAILED(hr)) {
                signal(hr);
                return;
            }
            sinkOpen = true;
        }
        const std::int64_t now = sampleTime();
        if (now < 0 || now + frameDuration / 5 < nextFrame) continue;
        nextFrame = (std::max)(nextFrame + frameDuration, now + frameDuration * 4 / 5);
        hr = sink.writeBGRA(bgra.data(), width * 4, now, frameDuration);
        if (FAILED(hr)) {
            signal(hr);
            break;
        }
        if (!options_.screen && index == 0) videoLooping_ = true;
        signal(S_OK);
        if (index == 0 || options_.monitorRecording) publishCameraPreview(index, bgra, width, height);
    }
    if (!options_.screen && index == 0) videoLooping_ = false;
    if (sinkOpen && FAILED(sink.finalize())) inputInterrupted_ = true;
}

void CaptureSession::updateMicPeak(const std::vector<std::int16_t>& pcm) {
    int peak = 0;
    for (auto sample : pcm) {
        const int value = static_cast<int>(sample);
        peak = (std::max)(peak, value < 0 ? -value : value);
    }
    int previous = micPeak_.load();
    while (previous < peak && !micPeak_.compare_exchange_weak(previous, peak)) {}
}

void CaptureSession::recordMicrophones(std::wstring directory) {
    br::ComInit com;
    HRESULT hr = com.init(COINIT_MULTITHREADED);
    struct Track {
        WasapiCapture source;
        AudioSink sink;
        ~Track() { source.stop(); source.close(); }
    };
    std::vector<std::unique_ptr<Track>> tracks;
    AudioSink mix;
    mix.enableRecovery();
    auto ids = options_.extraMicrophoneIds;
    ids.insert(ids.begin(), options_.microphoneId);
    bool started = false;
    auto signal = [&](HRESULT result) {
        std::lock_guard<std::mutex> lock(readyMu_);
        if (!micReady_) {
            micReady_ = true;
            micHr_ = result;
            readyCv_.notify_all();
        } else if (FAILED(result)) {
            inputInterrupted_ = true;
        }
    };
    for (const auto& id : ids) {
        if (FAILED(hr)) break;
        auto track = std::make_unique<Track>();
        hr = track->source.open(WasapiCapture::Kind::Microphone, id);
        tracks.push_back(std::move(track));
    }
    if (SUCCEEDED(hr) && !waitForVideoReady()) hr = HRESULT_FROM_WIN32(ERROR_CANCELLED);
    if (SUCCEEDED(hr)) hr = mix.open(br::joinPath(directory, L"audio.m4a"), 48000, 2);
    for (size_t i = 0; SUCCEEDED(hr) && i < tracks.size(); ++i) {
        auto filename = L"microphone-" + std::to_wstring(i + 1) + L".m4a";
        tracks[i]->sink.enableRecovery();
        hr = tracks[i]->sink.open(br::joinPath(directory, filename.c_str()), 48000, 2);
    }
    for (auto& track : tracks) {
        if (FAILED(hr)) break;
        hr = track->source.start();
    }
    if (FAILED(hr)) {
        signal(hr);
        return;
    }
    DWORD index = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &index);
    MicrophoneMixer mixer(tracks.size());
    MicrophoneMixer::Stereo packet, combined;
    std::vector<MicrophoneMixer::Stereo> isolated;
    const auto offset = (std::max)(std::int64_t{0}, sampleTime());
    std::int64_t recordedFrames = 0;
    auto write = [&](bool flush) -> HRESULT {
        auto frames = static_cast<UINT32>(mixer.read(isolated, combined, flush));
        if (!frames) return S_FALSE;
        auto now = offset + recordedFrames * 10'000'000 / 48000;
        for (size_t i = 0; i < tracks.size(); ++i) {
            auto result = tracks[i]->sink.writePCM16(isolated[i].data(), frames, now);
            if (FAILED(result)) return result;
        }
        updateMicPeak(combined);
        br::liveCapture.push(false, combined.data(), frames, now);
        recordedFrames += frames;
        return mix.writePCM16(combined.data(), frames, now);
    };
    while (running_.load()) {
        const bool active = sampleTime() >= 0;
        for (size_t i = 0; i < tracks.size(); ++i) {
            UINT32 frames = 0;
            hr = tracks[i]->source.read(packet, frames);
            if (FAILED(hr)) break;
            if (active && frames) mixer.append(i, packet);
        }
        if (FAILED(hr)) break;
        if (mixer.stalled()) {
            hr = HRESULT_FROM_WIN32(ERROR_NO_DATA);
            break;
        }
        hr = write(false);
        if (FAILED(hr)) break;
        if (!started && hr == S_OK) {
            started = true;
            signal(S_OK);
        }
        Sleep(5);
    }
    if (started && SUCCEEDED(hr)) hr = write(true);
    for (auto& track : tracks) {
        if (FAILED(track->sink.finalize())) hr = E_FAIL;
    }
    if (FAILED(mix.finalize())) hr = E_FAIL;
    if (started && FAILED(hr)) inputInterrupted_ = true;
    if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    if (FAILED(hr) || !started) signal(FAILED(hr) ? hr : HRESULT_FROM_WIN32(ERROR_NO_DATA));
}

void CaptureSession::audioMain(std::wstring path, bool loopback) {
    br::ComInit com;
    const long comHr = com.init(COINIT_MULTITHREADED);
    HRESULT hr = static_cast<HRESULT>(comHr);
    WasapiCapture capture;
    AudioSink sink;
    sink.enableRecovery();
    bool sinkOpen = false;
    if (SUCCEEDED(hr)) {
        hr = capture.open(loopback ? WasapiCapture::Kind::Loopback : WasapiCapture::Kind::Microphone,
                          loopback ? options_.outputId : options_.microphoneId);
    }
    if (SUCCEEDED(hr)) {
        hr = capture.start();
    }
    DWORD mmcssIndex = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &mmcssIndex);
    auto signal = [&](HRESULT value) {
        std::lock_guard<std::mutex> lock(readyMu_);
        if (loopback) {
            if (loopbackReady_) {
                return;
            }
            loopbackReady_ = true;
            loopbackHr_ = value;
        } else {
            if (micReady_) {
                return;
            }
            micReady_ = true;
            micHr_ = value;
        }
        readyCv_.notify_all();
    };
    if (FAILED(hr)) {
        signal(hr);
        if (mmcss) {
            AvRevertMmThreadCharacteristics(mmcss);
        }
        return;
    }
    while (running_.load()) {
        {
            std::unique_lock<std::mutex> lock(readyMu_);
            if (videoReady_) {
                if (FAILED(videoHr_)) {
                    lock.unlock();
                    signal(HRESULT_FROM_WIN32(ERROR_CANCELLED));
                    if (mmcss) {
                        AvRevertMmThreadCharacteristics(mmcss);
                    }
                    return;
                }
                break;
            }
        }
        UINT32 drainFrames = 0;
        std::vector<std::int16_t> drain;
        capture.read(drain, drainFrames);
        Sleep(8);
    }
    if (!running_.load()) {
        signal(HRESULT_FROM_WIN32(ERROR_CANCELLED));
        if (mmcss) {
            AvRevertMmThreadCharacteristics(mmcss);
        }
        return;
    }
    std::vector<std::int16_t> pcm;
    bool gotPcm = false;
    while (running_.load()) {
        UINT32 frames = 0;
        const HRESULT readHr = capture.read(pcm, frames);
        if (FAILED(readHr)) {
            if (!gotPcm) {
                signal(readHr);
            }
            break;
        }
        if (frames > 0) {
            if (!sinkOpen) {
                hr = sink.open(path, WasapiCapture::kOutRate, WasapiCapture::kOutChannels);
                if (FAILED(hr)) {
                    signal(hr);
                    break;
                }
                sinkOpen = true;
            }
            const std::int64_t now = sampleTime();
            if (now < 0) continue;
            if (!loopback) updateMicPeak(pcm);
            br::liveCapture.push(loopback, pcm.data(), frames, now);
            hr = sink.writePCM16(pcm.data(), frames, now);
            if (FAILED(hr)) {
                if (gotPcm) inputInterrupted_ = true;
                signal(hr);
                break;
            }
            if (!gotPcm) {
                gotPcm = true;
                signal(S_OK);
            }
        } else {
            Sleep(8);
        }
    }
    if (!gotPcm) {
        if (!loopback) {
            br::setLastError("Microphone produced no samples. Allow Microphone in Windows Settings > Privacy.");
        }
        signal(HRESULT_FROM_WIN32(ERROR_NO_DATA));
    }
    capture.stop();
    if (sinkOpen && FAILED(sink.finalize())) inputInterrupted_ = true;
    if (mmcss) {
        AvRevertMmThreadCharacteristics(mmcss);
    }
}

#else
[[maybe_unused]] static int br_windows_capture_tu_session = 0;
#endif
