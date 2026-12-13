#pragma once
#include <cstdint>
#include <filesystem>
#include <vector>
#include <d3d11.h>
#include <wrl/client.h>

namespace desktop_portrait {

struct Frame {
    ID3D11Device* device;
    ID3D11DeviceContext* context;
    const unsigned char* pixels;
    unsigned width;
    unsigned height;
};

class CameraMatte {
    using Create = void* (*)();
    using Close = void (*)(void*);
    using Predict = int (*)(void*, const uint8_t*, unsigned, unsigned, uint8_t*);
    HMODULE library = nullptr;
    void* session = nullptr;
    Close close = nullptr;
    Predict predict = nullptr;
    std::vector<uint8_t> alpha;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;

    bool load() {
        if (library) return session != nullptr;
        std::vector<wchar_t> path(32768);
        const auto count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
        if (!count || count >= path.size()) return false;
        const auto file = std::filesystem::path(path.data()).parent_path() / L"Portrait" / L"blitzportrait.dll";
        library = LoadLibraryExW(file.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!library) return false;
        const auto create = reinterpret_cast<Create>(GetProcAddress(library, "br_create_portrait"));
        close = reinterpret_cast<Close>(GetProcAddress(library, "br_close_portrait"));
        predict = reinterpret_cast<Predict>(GetProcAddress(library, "br_portrait"));
        if (!create || !close || !predict) return false;
        session = create();
        return session != nullptr;
    }

public:
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> view;

    CameraMatte() = default;
    CameraMatte(const CameraMatte&) = delete;
    CameraMatte& operator=(const CameraMatte&) = delete;
    ~CameraMatte() {
        if (session) close(session);
        if (library) FreeLibrary(library);
    }

    void reset() {
        view.Reset();
        texture.Reset();
    }

    HRESULT update(Frame frame) {
        if (!load()) return E_FAIL;
        if (!view) {
            reset();
            D3D11_TEXTURE2D_DESC desc{};
            desc.Width = 256;
            desc.Height = 256;
            desc.MipLevels = 1;
            desc.ArraySize = 1;
            desc.Format = DXGI_FORMAT_R8_UNORM;
            desc.SampleDesc.Count = 1;
            desc.Usage = D3D11_USAGE_DEFAULT;
            desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
            auto hr = frame.device->CreateTexture2D(&desc, nullptr, &texture);
            if (FAILED(hr)) return hr;
            hr = frame.device->CreateShaderResourceView(texture.Get(), nullptr, &view);
            if (FAILED(hr)) return hr;
            alpha.resize(256 * 256);
        }
        if (!predict(session, frame.pixels, frame.width, frame.height, alpha.data())) return E_FAIL;
        frame.context->UpdateSubresource(texture.Get(), 0, nullptr, alpha.data(), 256, 0);
        return S_OK;
    }
};
}
