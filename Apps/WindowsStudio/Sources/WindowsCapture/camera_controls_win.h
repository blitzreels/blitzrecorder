#pragma once

#include "../../../Desktop/Native/camera_controls.h"
#include "capture_common.h"

#include <dshow.h>
#include <wrl/client.h>
#include <optional>

#pragma comment(lib, "strmiids.lib")
#pragma comment(lib, "oleaut32.lib")

namespace desktop_camera {

using Microsoft::WRL::ComPtr;

inline ComPtr<IBaseFilter> findDirectShowCamera(const std::string& id) {
    ComPtr<ICreateDevEnum> catalog;
    ComPtr<IEnumMoniker> cameras;
    if (FAILED(CoCreateInstance(CLSID_SystemDeviceEnum, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&catalog))) ||
        catalog->CreateClassEnumerator(CLSID_VideoInputDeviceCategory, &cameras, 0) != S_OK) return {};
    ComPtr<IMoniker> camera;
    while (cameras->Next(1, camera.ReleaseAndGetAddressOf(), nullptr) == S_OK) {
        ComPtr<IPropertyBag> info;
        if (FAILED(camera->BindToStorage(nullptr, nullptr, IID_PPV_ARGS(&info)))) continue;
        VARIANT path;
        VariantInit(&path);
        const auto hr = info->Read(L"DevicePath", &path, nullptr);
        const bool same = SUCCEEDED(hr) && path.vt == VT_BSTR && path.bstrVal &&
            _wcsicmp(path.bstrVal, br::utf8ToWide(id).c_str()) == 0;
        VariantClear(&path);
        if (!same) continue;
        ComPtr<IBaseFilter> filter;
        if (SUCCEEDED(camera->BindToObject(nullptr, nullptr, IID_PPV_ARGS(&filter)))) return filter;
        break;
    }
    return {};
}

struct DriverControl {
    long id;
    const char* key;
    const char* automatic = nullptr;
};

struct CameraProperties {
    ComPtr<IAMCameraControl> camera;
    ComPtr<IAMVideoProcAmp> image;

    void query(IUnknown* device) {
        if (!device) return;
        if (!camera) device->QueryInterface(IID_PPV_ARGS(&camera));
        if (!image) device->QueryInterface(IID_PPV_ARGS(&image));
    }

    template<typename Interface>
    static bool collect(Interface* driver, std::initializer_list<DriverControl> properties,
                        const std::string& key, int requested, std::vector<Setting>& result) {
        if (!driver) return false;
        for (auto property : properties) {
            long minimum = 0, maximum = 0, step = 0, initial = 0, flags = 0, value = 0, mode = 0;
            if (FAILED(driver->GetRange(property.id, &minimum, &maximum, &step, &initial, &flags))
                || FAILED(driver->Get(property.id, &value, &mode))) continue;
            const bool canSet = (flags & CameraControl_Flags_Manual) != 0;
            const bool automatic = (mode & CameraControl_Flags_Auto) != 0;
            if (property.automatic && (flags & CameraControl_Flags_Auto)) {
                Setting toggle{property.automatic, 0, 1, 1, automatic ? 1 : 0, 1, !canSet};
                if (key == toggle.name) {
                    const long next = requested ? CameraControl_Flags_Auto : CameraControl_Flags_Manual;
                    const long manualValue = value >= minimum && value <= maximum ? value : initial;
                    return toggle.accepts(requested) && SUCCEEDED(driver->Set(property.id, manualValue, next));
                }
                result.push_back(toggle);
            }
            if (minimum >= maximum) continue;
            Setting slider{property.key, static_cast<int>(minimum), static_cast<int>(maximum),
                           static_cast<int>(step > 0 ? step : 1), static_cast<int>(value),
                           static_cast<int>(initial), !canSet || automatic};
            if (key == slider.name) {
                return slider.accepts(requested) &&
                    SUCCEEDED(driver->Set(property.id, requested, CameraControl_Flags_Manual));
            }
            result.push_back(slider);
        }
        return false;
    }

    bool read(const std::string& key, int requested, std::vector<Setting>& result) const {
        return collect(camera.Get(), {
            {CameraControl_Focus, "focus", "autoFocus"},
            {CameraControl_Exposure, "exposure", "autoExposure"},
            {CameraControl_Pan, "pan"},
            {CameraControl_Tilt, "tilt"},
            {CameraControl_Roll, "roll"},
            {CameraControl_Zoom, "zoom"}
        }, key, requested, result) || collect(image.Get(), {
            {VideoProcAmp_WhiteBalance, "whiteBalance", "autoWhiteBalance"},
            {VideoProcAmp_Gain, "gain"},
            {VideoProcAmp_Brightness, "brightness"},
            {VideoProcAmp_Contrast, "contrast"},
            {VideoProcAmp_Saturation, "saturation"},
            {VideoProcAmp_Sharpness, "sharpness"}
        }, key, requested, result);
    }

    std::optional<std::string> settings(IUnknown* source, const std::string& id, const std::string& key, int requested) {
        query(source);
        ComPtr<IBaseFilter> filter;
        if (!camera || !image) {
            filter = findDirectShowCamera(id);
            query(filter.Get());
        }
        std::vector<Setting> result;
        if (!key.empty() && !read(key, requested, result)) return {};
        result.clear();
        read("", 0, result);
        return controlsJson(result);
    }
};

}
