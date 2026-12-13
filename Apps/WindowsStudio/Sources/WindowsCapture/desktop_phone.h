#pragma once
#if defined(_WIN32)

#include "../../../Desktop/Native/phone_monitor.h"
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <thread>
#include <vector>

class PhoneReader {
    BRPhoneFeed feed_{};
    Microsoft::WRL::ComPtr<IWICImagingFactory> factory_;
    std::vector<std::uint8_t> jpeg_;
    std::vector<std::uint8_t> pixels_;
    UINT width_ = 0, height_ = 0;
    uint32_t previous_ = 0;
    using Clock = std::chrono::steady_clock;
    Clock::time_point next_{};
    Clock::duration period_{};

    HRESULT decode() {
        using Microsoft::WRL::ComPtr;
        ComPtr<IWICStream> stream;
        ComPtr<IWICBitmapDecoder> decoder;
        ComPtr<IWICBitmapFrameDecode> frame;
        ComPtr<IWICFormatConverter> convert;
        UINT width = 0, height = 0;
        if (FAILED(factory_->CreateStream(&stream)) ||
            FAILED(stream->InitializeFromMemory(jpeg_.data(), static_cast<DWORD>(jpeg_.size()))) ||
            FAILED(factory_->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) ||
            FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&width, &height)) ||
            width < 2 || height < 2 || width > 2048 || height > 2048 ||
            (width_ && (width != width_ || height != height_)) ||
            FAILED(factory_->CreateFormatConverter(&convert)) ||
            FAILED(convert->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                                       nullptr, 0, WICBitmapPaletteTypeCustom))) return E_FAIL;
        pixels_.resize(static_cast<size_t>(width) * height * 4);
        if (FAILED(convert->CopyPixels(nullptr, width * 4, static_cast<UINT>(pixels_.size()), pixels_.data()))) {
            return E_FAIL;
        }
        width_ = width;
        height_ = height;
        return S_OK;
    }

    HRESULT update() {
        if (!br_acquire_phone_feed(&feed_)) return S_FALSE;
        const auto* frame = feed_.frame;
        const bool current = frame->size && frame->size <= BR_PHONE_FRAME_SIZE &&
            GetTickCount64() - frame->stamp < 15000;
        const bool changed = current && previous_ != frame->sequence;
        if (changed) {
            jpeg_.assign(frame->bytes, frame->bytes + frame->size);
            previous_ = frame->sequence;
        }
        ReleaseMutex(feed_.mutex);
        if (!current) return HRESULT_FROM_WIN32(ERROR_DEVICE_NOT_CONNECTED);
        return changed ? decode() : S_OK;
    }

public:
    bool active() const { return feed_.frame != nullptr; }
    void close() {
        br_close_phone_feed(&feed_);
        factory_.Reset();
        jpeg_.clear();
        pixels_.clear();
        width_ = height_ = previous_ = 0;
    }

    HRESULT open(const char* token, int fps, UINT& width, UINT& height) {
        if (!br_attach_phone_feed(&feed_, token, 0)) return HRESULT_FROM_WIN32(ERROR_DEVICE_NOT_CONNECTED);
        HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory_));
        if (FAILED(hr)) return hr;
        hr = update();
        if (hr != S_OK || pixels_.empty()) return E_FAIL;
        width = width_;
        height = height_;
        period_ = std::chrono::microseconds(1000000 / (fps > 0 && fps <= 60 ? fps : 30));
        next_ = Clock::now();
        return S_OK;
    }

    HRESULT read(std::vector<std::uint8_t>& bgra, UINT& width, UINT& height) {
        std::this_thread::sleep_until(next_);
        next_ = (std::max)(next_ + period_, Clock::now());
        auto hr = update();
        if (hr != S_OK) return hr;
        width = width_;
        height = height_;
        bgra = pixels_;
        return S_OK;
    }
};
#endif
