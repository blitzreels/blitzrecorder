#pragma once

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <vector>

#include <d3d11.h>
#include <wrl/client.h>

namespace desktop_color {

inline std::vector<std::filesystem::path> tables;
inline std::mutex tableMutex;

inline int registerLook(const std::wstring& file) {
    if (file.empty()) return 0;
    const std::filesystem::path path(file);
    if (!path.is_absolute() || path.extension() != L".brlut" ||
        path.parent_path().filename().wstring().rfind(L"BlitzRecorder-Color-", 0) != 0) return -1;
    const std::lock_guard<std::mutex> guard(tableMutex);
    auto found = std::find(tables.begin(), tables.end(), path);
    if (found != tables.end()) return static_cast<int>(found - tables.begin()) + 1;
    tables.push_back(path);
    return static_cast<int>(tables.size());
}

struct ColorRequest {
    ID3D11Device* device;
    int index;
};

struct CameraTable {
    int index = 0;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> view;

    HRESULT load(ColorRequest request) {
        if (request.index == index) return S_OK;
        view.Reset();
        index = 0;
        if (request.index == 0) return S_OK;
        std::filesystem::path file;
        {
            const std::lock_guard<std::mutex> guard(tableMutex);
            if (request.index < 1 || static_cast<size_t>(request.index) > tables.size()) return E_INVALIDARG;
            file = tables[request.index - 1];
        }
        const DWORD attributes = GetFileAttributesW(file.c_str());
        if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))
            return E_INVALIDARG;
        constexpr UINT side = 33;
        constexpr UINT row = side * 4 * sizeof(unsigned short);
        constexpr UINT bytes = side * side * row;
        std::ifstream stream(file, std::ios::binary | std::ios::ate);
        if (!stream || stream.tellg() != std::streampos(bytes)) return E_FAIL;
        std::vector<char> pixels(bytes);
        stream.seekg(0);
        if (!stream.read(pixels.data(), bytes)) return E_FAIL;
        D3D11_TEXTURE3D_DESC description{};
        description.Width = description.Height = description.Depth = side;
        description.MipLevels = 1;
        description.Format = DXGI_FORMAT_R16G16B16A16_UNORM;
        description.Usage = D3D11_USAGE_IMMUTABLE;
        description.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        const D3D11_SUBRESOURCE_DATA content{pixels.data(), row, side * row};
        Microsoft::WRL::ComPtr<ID3D11Texture3D> texture;
        HRESULT result = request.device->CreateTexture3D(&description, &content, texture.GetAddressOf());
        if (FAILED(result)) return result;
        result = request.device->CreateShaderResourceView(texture.Get(), nullptr, view.GetAddressOf());
        if (SUCCEEDED(result)) index = request.index;
        return result;
    }
};
}
