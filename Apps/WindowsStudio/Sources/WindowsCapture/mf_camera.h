#pragma once

#if defined(_WIN32)

#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include <windows.h>
#include <wrl/client.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include "desktop_phone.h"

class CameraReader {
public:
    ~CameraReader() { close(); }

    struct Device { std::string id; std::string label; };
    static std::vector<Device> devices();
    HRESULT open(const std::string& id, int fps, bool preview);
    Microsoft::WRL::ComPtr<IMFMediaSource> activeSource() {
        std::lock_guard<std::mutex> lock(deviceLock_);
        return source_;
    }
    void abort();
    void close();
    HRESULT readBGRA(std::vector<std::uint8_t>& bgra, UINT& width, UINT& height);
    UINT width() const { return width_; }
    UINT height() const { return height_; }

private:
    HRESULT tryOpenActivate(IMFActivate* activate, int fps, bool preview);
    void releaseDevice();
    std::mutex deviceLock_;
    bool started_ = false;
    PhoneReader phone_;

    Microsoft::WRL::ComPtr<IMFMediaSource> source_;
    Microsoft::WRL::ComPtr<IMFSourceReader> reader_;
    UINT width_ = 0;
    UINT height_ = 0;
    INT32 stride_ = 0;
};

#endif
