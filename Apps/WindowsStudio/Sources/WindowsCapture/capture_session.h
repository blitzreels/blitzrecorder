#pragma once

#if defined(_WIN32)

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "mf_camera.h"
#include "desktop_render.h"

struct CaptureOptions {
    bool screen = true;
    bool separateCursor = false;
    bool monitorRecording = false;
    int fps = 30;
    UINT screenBitrate = 0;
    UINT cameraFloor = 0;
    double cameraScale = 1;
    std::string cameraId;
    std::vector<std::string> extraCameraIds;
    std::string microphoneId;
    std::vector<std::string> extraMicrophoneIds;
    std::string outputId;
    StudioExportRecipe previewRecipe;
    CaptureRegion region;
};

struct WindowChange {
    HWND window;
    DWORD owner;
    bool follow;
    std::function<void(bool)> finish;
};

bool switchCaptureWindow(WindowChange change);
int startDesktopPreview(int monitor, void* window, bool camera, const CaptureOptions& options);
int startDesktopCapture(const char* directory, int monitor, int systemAudio, int mic, int camera, void* window,
                        int x, int y, int width, int height, const CaptureOptions& options);
std::string readCameraControls(const std::string& id, const std::string& key, int requested);
bool toggleCapturePause();
double captureSeconds();
double takeCaptureMicPeak();

class CaptureSession {
public:
    explicit CaptureSession(const CaptureOptions& options) : options_(options) {}
    CaptureSession(const CaptureSession&) = delete;
    CaptureSession& operator=(const CaptureSession&) = delete;
    ~CaptureSession() { stop(); }

    int start(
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
    );
    bool switchWindow(WindowChange change);
    int stop();
    bool togglePause();
    double seconds();
    double takeMicPeak() { return micPeak_.exchange(0) / 32768.0; }
    bool hasScreen() const { return options_.screen; }
    int copyPreview(unsigned char* bgra, unsigned int maxBytes, unsigned int* width, unsigned int* height);
    int copyMonitor(const br_scene_style& style, unsigned char* pixels, unsigned capacity, unsigned* width, unsigned* height);
    bool videoLooping() const { return videoLooping_.load() && !inputInterrupted_; }

private:
    void videoMain(std::wstring directory, int monitorIndex, void* hwnd);
    void cameraMain(std::wstring directory, std::size_t index);
    void audioMain(std::wstring path, bool loopback);
    void recordMicrophones(std::wstring directory);
    void updateMicPeak(const std::vector<std::int16_t>& pcm);
    void publishPreview(const std::vector<std::uint8_t>& bgra, unsigned int width, unsigned int height);
    void publishCameraPreview(std::size_t angle, const std::vector<std::uint8_t>& bgra, unsigned width, unsigned height);
    bool waitForVideoReady();

    const CaptureOptions options_;
    std::mutex clockMu_;
    std::int64_t startHns_ = 0;
    std::int64_t pausedHns_ = 0;
    std::int64_t sampleTime();
    std::atomic<int> micPeak_{0};
    std::atomic<bool> inputInterrupted_{false};
    std::atomic<bool> running_{false};
    bool switchesWindows_ = false;
    std::mutex windowMu_;
    std::unique_ptr<WindowChange> windowRequest_;
    std::atomic<bool> videoLooping_{false};
    std::thread videoThread_;
    std::vector<std::thread> cameraThreads_;
    std::size_t camerasPending_ = 0;
    std::thread loopbackThread_;
    std::thread micThread_;

    std::mutex readyMu_;
    std::condition_variable readyCv_;
    bool videoReady_ = false;
    long videoHr_ = static_cast<long>(0x80004005L);
    bool cameraReady_ = true;
    long cameraHr_ = 0;
    bool loopbackReady_ = true;
    long loopbackHr_ = 0;
    bool micReady_ = true;
    long micHr_ = 0;

    std::mutex previewMu_;
    std::vector<std::uint8_t> preview_;
    unsigned int previewW_ = 0;
    unsigned int previewH_ = 0;
    struct CameraSample {
        std::vector<std::uint8_t> frame;
        unsigned width = 0, height = 0;
    };
    std::vector<CameraSample> cameraSamples_;
    bool previewCamera_ = false;
    std::string takeDir_;
    double pipX_ = 0.68;
    double pipY_ = 0.68;
    double pipW_ = 0.28;
    double pipH_ = 0.28;
    int cropX_ = 0;
    int cropY_ = 0;
    int cropW_ = 0;
    int cropH_ = 0;

    std::vector<std::unique_ptr<CameraReader>> cameras_;
};

#endif
