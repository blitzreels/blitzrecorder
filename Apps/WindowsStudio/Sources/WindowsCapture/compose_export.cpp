#if defined(_WIN32)

#include "compose_export.h"

#include "capture_common.h"
#include "mf_rgb32.h"
#include "mf_player.h"
#include "mf_sink.h"
#include "music_track.h"
#include "desktop_muxer.h"
#include "desktop_background.h"
#include "desktop_color.h"
#include "desktop_portrait.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include <d3d11.h>
#include <d3dcompiler.h>
#include <d2d1.h>
#include <dwrite.h>
#include <dxgi.h>
#include <objbase.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <filesystem>
#include <wincodec.h>

#include <fstream>
#include <sstream>

#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "d3dcompiler.lib")
#pragma comment(lib, "d2d1.lib")
#pragma comment(lib, "dwrite.lib")
#pragma comment(lib, "windowscodecs.lib")

namespace {

struct Vertex {
    float x, y, z;
    float u, v;
};

struct alignas(16) SceneCBData {
    float canvasSize[4];    // width, height, 1/width, 1/height
    float screenRect[4];    // x, y, w, h (pixels, upper-left origin)
    float cameraRect[4];    // x, y, w, h (pixels, upper-left origin)
    float screenParams[4];  // srcW, srcH, cornerRadiusPx, enabled (0/1)
    float cameraParams[4];  // srcW, srcH, cornerRadiusPx, enabled (0/1)
    float styleFlags[4];    // bgStyle (0..4), cameraShape (0=rect,1=circle), shadowEnabled, borderEnabled
    float zoomParams[4];    // zoomScale (>=1), zoomCenterX, zoomCenterY, 0
    float layerParams[4];
    float screenUV[4];
    float cameraUV[4];
    float secondRect[4];
    float secondUV[4];
    float secondParams[4];
    float secondLayer[4];
    float backgroundBlend[4];
    float pointerParams[4];
    float clickParams[4];
    float lookFlags[4];
    float camGrade[4];      // exposure EV, contrast, saturation, warmth
};

static_assert(sizeof(SceneCBData) % 16 == 0, "SceneCBData must be 16-byte aligned");

const char* kShader = R"(
cbuffer SceneCB : register(b0) {
    float4 canvasSize;
    float4 screenRect;
    float4 cameraRect;
    float4 screenParams;
    float4 cameraParams;
    float4 styleFlags;
    float4 zoomParams;
    float4 layerParams;
    float4 screenUV;
    float4 cameraUV;
    float4 secondRect;
    float4 secondUV;
    float4 secondParams;
    float4 secondLayer;
    float4 backgroundBlend;
    float4 pointerParams;
    float4 clickParams;
    float4 lookFlags;
    float4 camGrade;
};

Texture2D screenTex : register(t0);
Texture2D cameraTex : register(t1);
Texture2D backdropTex : register(t2);
Texture2D secondTex : register(t3);
Texture2D previousTex : register(t4);
Texture3D firstLook : register(t5);
Texture3D secondLook : register(t6);
Texture2D personMask : register(t7);
SamplerState samp : register(s0);

struct VSIn { float3 pos : POSITION; float2 uv : TEXCOORD; };
struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD; };

VSOut vs_main(VSIn input) {
    VSOut o;
    o.pos = float4(input.pos, 1.0);
    o.uv = input.uv;
    return o;
}

float sdRoundedBox(float2 p, float2 center, float2 halfSize, float radius) {
    float r = min(radius, min(halfSize.x, halfSize.y));
    float2 q = abs(p - center) - (halfSize - float2(r, r));
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float sdCircle(float2 p, float2 center, float radius) {
    return length(p - center) - radius;
}

float2 coverUv(float2 uv, float boxW, float boxH, float srcW, float srcH) {
    float boxAspect = max(0.001, boxW / max(1.0, boxH));
    float srcAspect = max(0.001, srcW / max(1.0, srcH));
    float2 outUv = uv;
    if (srcAspect > boxAspect) {
        float scale = boxAspect / srcAspect;
        outUv.x = (uv.x - 0.5) * scale + 0.5;
    } else {
        float scale = srcAspect / boxAspect;
        outUv.y = (uv.y - 0.5) * scale + 0.5;
    }
    return saturate(outUv);
}

float3 evalBackground(float2 uv, float bgStyle, bool previous) {
    if (bgStyle >= 106.0 && bgStyle <= 140.0) {
        float2 grid = float2(12., 8.);
        float2 cell = float2(fmod(backgroundBlend.z, 12.), floor(backgroundBlend.z / 12.));
        float2 cellSize = backgroundBlend.w == 0 ? float2(96., 96.) :
                          backgroundBlend.w < 0 ? float2(72., 128.) : float2(128., 72.);
        float2 inset = 0.5 / cellSize;
        float2 tileUV = clamp(uv, inset, 1.0 - inset);
        uv = (cell + tileUV) / grid;
    }
    if (bgStyle >= 5.0) return previous ? previousTex.SampleLevel(samp, uv, 0).rgb : backdropTex.SampleLevel(samp, uv, 0).rgb;
    if (bgStyle < 0.0) {
        float rgb = -1.0 - bgStyle;
        return fmod(floor(rgb / float3(65536.0, 256.0, 1.0)), 256.0) / 255.0;
    }
    if (bgStyle < 0.5) {
        return float3(0.0, 0.0, 0.0);
    }
    if (bgStyle < 1.5) {
        // Obsidian neutral dark (#111115 -> #09090B)
        float3 topC = float3(0.068, 0.068, 0.082);
        float3 botC = float3(0.035, 0.035, 0.043);
        float3 c = lerp(topC, botC, uv.y);
        float radial = saturate(1.0 - length((uv - float2(0.5, 0.25)) * float2(1.2, 1.6)));
        return c + float3(0.018, 0.018, 0.022) * radial * radial;
    }
    if (bgStyle < 2.5) {
        // Dark Slate
        float3 topC = float3(0.095, 0.112, 0.145);
        float3 botC = float3(0.047, 0.055, 0.075);
        return lerp(topC, botC, uv.y);
    }
    if (bgStyle < 3.5) {
        // Midnight Blue
        float3 topC = float3(0.055, 0.090, 0.165);
        float3 botC = float3(0.028, 0.043, 0.078);
        float glow = saturate(1.0 - length((uv - float2(0.75, 0.2)) * 1.4));
        return lerp(topC, botC, uv.y) + float3(0.03, 0.06, 0.12) * glow * glow;
    }
    // Emerald Mesh (subtle studio mint ambient over neutral obsidian)
    float3 baseC = lerp(float3(0.045, 0.055, 0.055), float3(0.031, 0.035, 0.039), uv.y);
    float g1 = saturate(1.0 - length((uv - float2(0.18, 0.22)) * 1.45));
    float g2 = saturate(1.0 - length((uv - float2(0.84, 0.78)) * 1.55));
    baseC += float3(0.015, 0.140, 0.095) * (g1 * g1 * 0.65);
    baseC += float3(0.012, 0.085, 0.110) * (g2 * g2 * 0.55);
    return baseC;
}

float clickRing(float d, float age) {
    if (age < 0.0 || age > 0.5) return 0.0;
    float radius = 13.0 + 15.0 * saturate(age / 0.42);
    float intensity = smoothstep(0.0, 0.025, age) * (1.0 - smoothstep(0.29, 0.5, age));
    if (clickParams.w > 2.5) return intensity * 0.53 * (1.0 - smoothstep(20.0, 40.0, d));
    return intensity * (1.0 - smoothstep(2.0, 3.75, abs(d - radius)));
}

float3 pointerOverlay(float2 uv, float3 rgb) {
    float2 dimensions = float2(1080.0 * screenParams.x / max(1.0, screenParams.y), 1080.0);
    float3 mint = float3(0.32, 1.0, 0.76);
    if (clickParams.w > 0.5) {
        float d = length((uv - clickParams.xy) * dimensions);
        float weight = clickRing(d, clickParams.z);
        if (clickParams.w > 1.5 && clickParams.w < 2.5)
            weight = max(weight, clickRing(d, clickParams.z - 0.16));
        rgb = lerp(rgb, mint, weight);
    }
    if (pointerParams.z > 0.0) {
        float2 p = (uv - pointerParams.xy) * dimensions / pointerParams.z;
        float arrowHead = max(max(-p.x, 0.70 * (p.x - p.y)), 0.88 * p.y + 0.44 * p.x - 19.8);
        float2 local = p - float2(9.0, 19.0);
        float stem = max(abs(dot(local, float2(0.91, -0.414))) - 2.25, abs(dot(local, float2(0.414, 0.91))) - 6.7);
        float edge = min(arrowHead, stem);
        float3 ink = pointerParams.w < 0.5 ? float3(0.06, 0.06, 0.06) :
            (pointerParams.w < 1.5 ? float3(1, 1, 1) : mint);
        float3 outline = pointerParams.w < 0.5 ? float3(1, 1, 1) : float3(0.08, 0.08, 0.08);
        rgb = lerp(rgb, outline, 1.0 - smoothstep(0.9, 2.1, edge));
        rgb = lerp(rgb, ink, 1.0 - smoothstep(-0.6, 0.6, edge));
    }
    return rgb;
}

float3 paintScreen(float2 p, float3 color, float borderOn) {
    if (screenParams.w > 0.5 && screenRect.z > 1.0 && screenRect.w > 1.0) {
        float2 halfS = screenRect.zw * 0.5;
        float2 centerS = screenRect.xy + halfS;
        float radiusS = max(0.0, screenParams.z);

        if (layerParams.x > 0.5) {
            float dSh = sdRoundedBox(p - float2(0.0, 14.0), centerS, halfS, radiusS);
            float tSh = saturate(1.0 - smoothstep(-2.0, 30.0, dSh));
            color = lerp(color, float3(0.0, 0.0, 0.0), 0.52 * tSh * tSh);
        }

        float dS = sdRoundedBox(p, centerS, halfS, radiusS);
        float maskS = 1.0 - smoothstep(-0.75, 0.75, dS);
        if (maskS > 0.001) {
            float2 localUv = (p - screenRect.xy) / screenRect.zw;
            float zScale = max(1.0, zoomParams.x);
            if (zScale > 1.001) {
                float2 zCenter = clamp(zoomParams.yz, float2(0.0, 0.0), float2(1.0, 1.0));
                float2 halfSpan = float2(0.5 / zScale, 0.5 / zScale);
                float2 clampedCenter = clamp(zCenter, halfSpan, float2(1.0, 1.0) - halfSpan);
                localUv = saturate((localUv - 0.5) / zScale + clampedCenter);
            }
            float2 sampledUv = screenUV.z > 0.0 ? screenUV.xy + localUv * screenUV.zw :
                coverUv(localUv, screenRect.z, screenRect.w, screenParams.x, screenParams.y);
            float3 texColor = pointerOverlay(sampledUv, screenTex.Sample(samp, sampledUv).rgb);
            if (borderOn > 0.5 && radiusS > 0.5) {
                float rim = smoothstep(-1.6, -0.4, dS) * (1.0 - smoothstep(-0.4, 0.6, dS));
                texColor = lerp(texColor, float3(1.0, 1.0, 1.0), 0.11 * rim);
            }
            color = lerp(color, texColor, maskS * layerParams.z);
        }
    }

    return color;
}

float3 paintCamera(float2 p, float3 color, float borderOn, bool secondary) {
    float4 uvRect = secondary ? secondUV : cameraUV;
    float4 frameRect = secondary ? secondRect : cameraRect;
    float4 params = secondary ? secondParams : cameraParams;
    float4 layer = secondary ? secondLayer : layerParams;
    if (params.w > 0.5 && frameRect.z > 1.0 && frameRect.w > 1.0) {
        float2 halfC = frameRect.zw * 0.5;
        float2 centerC = frameRect.xy + halfC;
        bool isCircle = !secondary && styleFlags.y > 0.5;
        float radiusC = max(0.0, params.z);
        float circleR = min(halfC.x, halfC.y);

        float headroom = secondary ? 0.0 : lookFlags.z;
        float2 halfPanel = halfC * float2(1.0, 1.0 - headroom);
        float2 panelCenter = centerC + float2(0, halfC.y * headroom);
        float panelRadius = min(radiusC, min(halfPanel.x, halfPanel.y));
        if (layer.y > 0.5 && headroom < 1.0) {
            float dSh = isCircle
                ? sdCircle(p - float2(0.0, 10.0), centerC, circleR)
                : sdRoundedBox(p - float2(0.0, 10.0), panelCenter, halfPanel, panelRadius);
            float tSh = saturate(1.0 - smoothstep(-2.0, 24.0, dSh));
            color = lerp(color, float3(0.0, 0.0, 0.0), 0.56 * tSh * tSh);
        }

        float dC = isCircle
            ? sdCircle(p, centerC, circleR)
            : sdRoundedBox(p, centerC, halfC, headroom > 0.0 ? 0.0 : radiusC);
        float maskC = 1.0 - smoothstep(-0.75, 0.75, dC);
        if (maskC > 0.001) {
            float2 boxOrigin = isCircle ? (centerC - float2(circleR, circleR)) : frameRect.xy;
            float2 boxSize = isCircle ? float2(circleR * 2.0, circleR * 2.0) : frameRect.zw;
            float2 localUv = (p - boxOrigin) / boxSize;
            float2 sampledUv = uvRect.z > 0.0 ? uvRect.xy + localUv * uvRect.zw :
                coverUv(localUv, boxSize.x, boxSize.y, params.x, params.y);
            if (headroom > 0.0) {
                float panelDistance = sdRoundedBox(p, panelCenter, halfPanel, panelRadius);
                float panel = headroom < 1.0 ? 1.0 - smoothstep(-0.75, 0.75, panelDistance) : 0.0;
                float person = personMask.SampleLevel(samp, sampledUv, 0).r;
                if (p.y > panelCenter.y - halfPanel.y + 2.0) person = 0.0;
                maskC *= max(person, panel);
            }
            float3 texColor = secondary ? secondTex.Sample(samp, sampledUv).rgb : cameraTex.Sample(samp, sampledUv).rgb;
            if ((secondary ? lookFlags.y : lookFlags.x) > 0.5) {
                float3 lookupUV = (saturate(texColor) * 32.0 + 0.5) / 33.0;
                texColor = secondary ? secondLook.SampleLevel(samp, lookupUV, 0).rgb : firstLook.SampleLevel(samp, lookupUV, 0).rgb;
            } else if (!secondary && (abs(camGrade.x) > 0.001 || abs(camGrade.y) > 0.001 || abs(camGrade.z) > 0.001 || abs(camGrade.w) > 0.001)) {
                texColor *= exp2(camGrade.x);
                texColor.r *= (1.0 + camGrade.w * 0.14);
                texColor.b *= (1.0 - camGrade.w * 0.14);
                texColor = (texColor - 0.5) * (1.0 + camGrade.y * 0.5) + 0.5;
                float luma = dot(texColor, float3(0.2126, 0.7152, 0.0722));
                texColor = lerp(float3(luma, luma, luma), texColor, max(0.0, 1.0 + camGrade.z));
                texColor = saturate(texColor);
            }
            if (borderOn > 0.5 && headroom == 0.0 && (radiusC > 0.5 || isCircle)) {
                float rim = smoothstep(-1.8, -0.5, dC) * (1.0 - smoothstep(-0.5, 0.6, dC));
                texColor = lerp(texColor, float3(1.0, 1.0, 1.0), 0.16 * rim);
            }
            color = lerp(color, texColor, maskC * layer.w);
        }
    }

    return color;
}

float4 ps_main(VSOut input) : SV_TARGET {
    float2 p = input.uv * canvasSize.xy;
    float3 color = evalBackground(input.uv, styleFlags.x, false);
    if (backgroundBlend.y > 0) color = lerp(color, evalBackground(input.uv, backgroundBlend.x, true), backgroundBlend.y);
    float borderOn = styleFlags.w;

    if (zoomParams.w > 0.5) {
        color = paintCamera(p, color, borderOn, false);
        color = paintCamera(p, color, borderOn, true);
        color = paintScreen(p, color, borderOn);
    } else {
        color = paintScreen(p, color, borderOn);
        color = paintCamera(p, color, borderOn, false);
        color = paintCamera(p, color, borderOn, true);
    }
    return float4(color, 1.0);
}
)";

br_scene_style makeLegacyStyle(
    UINT canvasW,
    UINT canvasH,
    bool hasCamera,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
) {
    br_scene_style style{};
    style.canvas_width = static_cast<int>(canvasW);
    style.canvas_height = static_cast<int>(canvasH);
    style.background_style = 0;
    style.screen_enabled = 1;
    style.camera_enabled = hasCamera ? 1 : 0;
    style.camera_shape = 0;
    style.shadow_enabled = 0;
    style.screen_x = 0.0;
    style.screen_y = 0.0;
    style.screen_w = 1.0;
    style.screen_h = 1.0;
    style.camera_x = cameraX;
    style.camera_y = cameraY;
    style.camera_w = cameraWidth;
    style.camera_h = cameraHeight;
    style.screen_corner_radius = 0.0;
    style.camera_corner_radius = 0.0;
    style.zoom_scale = 1.0;
    style.zoom_center_x = 0.5;
    style.zoom_center_y = 0.5;
    style.cam_exposure = 0.0;
    style.cam_contrast = 0.0;
    style.cam_saturation = 0.0;
    style.cam_warmth = 0.0;
    return style;
}

void fillBars(std::uint8_t* bgra, UINT width, UINT height, int frame) {
    const UINT bar = (std::max)(1u, width / 8);
    const std::uint8_t colors[8][3] = {
        {255, 255, 255}, {0, 255, 255}, {255, 255, 0}, {0, 255, 0},
        {255, 0, 255}, {0, 0, 255}, {255, 0, 0}, {32, 32, 32}
    };
    for (UINT y = 0; y < height; ++y) {
        for (UINT x = 0; x < width; ++x) {
            const UINT index = (std::min)(7u, x / bar);
            std::uint8_t* pixel = bgra + (static_cast<size_t>(y) * width + x) * 4;
            pixel[0] = colors[index][0];
            pixel[1] = colors[index][1];
            pixel[2] = colors[index][2];
            pixel[3] = 255;
        }
    }
    const UINT line = static_cast<UINT>((frame * 7) % (std::max)(1u, height));
    std::memset(bgra + static_cast<size_t>(line) * width * 4, 255, static_cast<size_t>(width) * 4);
}

void fillCamera(std::uint8_t* bgra, UINT width, UINT height, int frame) {
    const std::uint8_t b = 40;
    const std::uint8_t g = 160;
    const std::uint8_t r = static_cast<std::uint8_t>(50 + (frame * 5) % 180);
    for (UINT i = 0; i < width * height; ++i) {
        bgra[i * 4 + 0] = b;
        bgra[i * 4 + 1] = g;
        bgra[i * 4 + 2] = r;
        bgra[i * 4 + 3] = 255;
    }
}

void cpuCompose(
    const std::uint8_t* screen,
    UINT screenW,
    UINT screenH,
    const std::uint8_t* camera,
    UINT camW,
    UINT camH,
    std::uint8_t* dest,
    UINT pipX,
    UINT pipY,
    UINT pipW,
    UINT pipH
) {
    std::memcpy(dest, screen, static_cast<size_t>(screenW) * screenH * 4);
    if (!camera || pipW < 2 || pipH < 2 || camW < 2 || camH < 2) {
        return;
    }
    for (UINT y = 0; y < pipH; ++y) {
        const UINT dy = pipY + y;
        if (dy >= screenH) {
            break;
        }
            const UINT sy = (std::min)(camH - 1, y * camH / pipH);
        for (UINT x = 0; x < pipW; ++x) {
            const UINT dx = pipX + x;
            if (dx >= screenW) {
                break;
            }
            const UINT sx = (std::min)(camW - 1, x * camW / pipW);
            std::memcpy(
                dest + (static_cast<size_t>(dy) * screenW + dx) * 4,
                camera + (static_cast<size_t>(sy) * camW + sx) * 4,
                4
            );
        }
    }
}

HRESULT createDevice(ID3D11Device** device, ID3D11DeviceContext** context) {
    D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_0};
    D3D_FEATURE_LEVEL got{};
    HRESULT hr = D3D11CreateDevice(
        nullptr,
        D3D_DRIVER_TYPE_HARDWARE,
        nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        levels,
        2,
        D3D11_SDK_VERSION,
        device,
        &got,
        context
    );
    if (SUCCEEDED(hr)) {
        return hr;
    }
    return D3D11CreateDevice(
        nullptr,
        D3D_DRIVER_TYPE_WARP,
        nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        levels,
        2,
        D3D11_SDK_VERSION,
        device,
        &got,
        context
    );
}

HRESULT createTexture(
    ID3D11Device* device,
    UINT width,
    UINT height,
    D3D11_BIND_FLAG extraBind,
    ID3D11Texture2D** texture
) {
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | extraBind;
    return device->CreateTexture2D(&desc, nullptr, texture);
}

struct BurnCaptionCue {
    std::int64_t startHns = 0;
    std::int64_t endHns = 0;
    std::wstring text;
};

bool parseSrtTimestampHns(const std::string& ts, std::int64_t& outHns) {
    int hh = 0, mm = 0, ss = 0, ms = 0;
    if (sscanf_s(ts.c_str(), "%d:%d:%d,%d", &hh, &mm, &ss, &ms) != 4
        && sscanf_s(ts.c_str(), "%d:%d:%d.%d", &hh, &mm, &ss, &ms) != 4) {
        return false;
    }
    const std::int64_t totalMs = ((static_cast<std::int64_t>(hh) * 3600
        + static_cast<std::int64_t>(mm) * 60
        + static_cast<std::int64_t>(ss)) * 1000) + ms;
    outHns = (std::max)(std::int64_t{0}, totalMs) * 10'000;
    return true;
}

std::vector<BurnCaptionCue> parseSrtFile(const char* srtPath) {
    std::vector<BurnCaptionCue> cues;
    if (!srtPath || !srtPath[0]) return cues;
    std::ifstream in(br::utf8ToWide(srtPath), std::ios::binary);
    if (!in.is_open()) return cues;
    std::string line;
    auto trimCr = [](std::string& s) {
        if (!s.empty() && s.back() == '\r') s.pop_back();
    };
    while (std::getline(in, line)) {
        trimCr(line);
        const auto arrow = line.find("-->");
        if (arrow == std::string::npos) continue;
        std::string left = line.substr(0, arrow);
        std::string right = line.substr(arrow + 3);
        while (!left.empty() && left.back() == ' ') left.pop_back();
        while (!right.empty() && right.front() == ' ') right.erase(right.begin());
        std::int64_t startHns = 0;
        std::int64_t endHns = 0;
        if (!parseSrtTimestampHns(left, startHns) || !parseSrtTimestampHns(right, endHns) || endHns <= startHns) {
            continue;
        }
        std::string text;
        while (std::getline(in, line)) {
            trimCr(line);
            if (line.empty()) break;
            if (!text.empty()) text.push_back('\n');
            text += line;
        }
        if (!text.empty()) {
            cues.push_back(BurnCaptionCue{startHns, endHns, br::utf8TextToWide(text.c_str())});
        }
    }
    return cues;
}

const std::wstring* activeCaptionAt(const std::vector<BurnCaptionCue>& cues, std::int64_t timeHns) {
    for (const auto& cue : cues) {
        if (timeHns >= cue.startHns && timeHns < cue.endHns) {
            return &cue.text;
        }
    }
    return nullptr;
}

struct CaptionOverlay {
    size_t index = 0;
    std::vector<TitleImage> active;
    Microsoft::WRL::ComPtr<IWICImagingFactory> factory;

    bool load(TitleImage& image, const CaptionLayer& layer) {
        using Microsoft::WRL::ComPtr;
        if (!factory && FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                                  IID_PPV_ARGS(&factory)))) return false;
        const auto file = std::filesystem::path(br::utf8ToWide(layer.folder)) / (std::to_wstring(index + 1) + L".png");
        ComPtr<IWICBitmapDecoder> decoder;
        ComPtr<IWICBitmapFrameDecode> frame;
        ComPtr<IWICFormatConverter> convert;
        GUID codec{};
        if (FAILED(factory->CreateDecoderFromFilename(file.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &decoder)) ||
            FAILED(decoder->GetContainerFormat(&codec)) || !IsEqualGUID(codec, GUID_ContainerFormatPng) ||
            FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&image.width, &image.height)) ||
            !image.width || !image.height || image.width > 8192 || image.height > 8192) return false;
        image.x = layer.x;
        image.y = layer.y;
        image.start = layer.spans[index].start;
        image.end = layer.spans[index].end;
        const auto size = image.width * image.height * 4;
        image.pixels.resize(size);
        return SUCCEEDED(factory->CreateFormatConverter(&convert)) &&
               SUCCEEDED(convert->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                                              nullptr, 0, WICBitmapPaletteTypeCustom)) &&
               SUCCEEDED(convert->CopyPixels(nullptr, image.width * 4, size, image.pixels.data()));
    }

    bool render(std::uint8_t* output, unsigned width, unsigned height, double seconds, const CaptionLayer& layer) {
        while (index < layer.spans.size() && seconds >= layer.spans[index].end) {
            active.clear();
            ++index;
        }
        if (index >= layer.spans.size() || seconds < layer.spans[index].start) return true;
        if (active.empty() && !load(active.emplace_back(), layer)) return false;
        blendTitles(output, width, height, seconds, active);
        return true;
    }
};

struct GpuComposer {
    Microsoft::WRL::ComPtr<ID3D11Device> device;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
    Microsoft::WRL::ComPtr<ID3D11VertexShader> vs;
    Microsoft::WRL::ComPtr<ID3D11PixelShader> ps;
    Microsoft::WRL::ComPtr<ID3D11InputLayout> inputLayout;
    Microsoft::WRL::ComPtr<ID3D11Buffer> vb;
    Microsoft::WRL::ComPtr<ID3D11Buffer> cb;
    Microsoft::WRL::ComPtr<ID3D11SamplerState> sampler;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> screenTex;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> cameraTex;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> secondTex;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> secondSRV;
    UINT secondW = 0, secondH = 0;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> outputTex;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> staging;
    Microsoft::WRL::ComPtr<ID3D11RenderTargetView> rtv;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> screenSRV;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> cameraSRV;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> backdropSRV;
    int backdropCode = 0;
    Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> previousSRV;
    desktop_color::CameraTable primaryLook, secondaryLook;
    desktop_portrait::CameraMatte portrait;
    int previousCode = 0;
    Microsoft::WRL::ComPtr<ID2D1Factory> d2dFactory;
    Microsoft::WRL::ComPtr<IDWriteFactory> dwriteFactory;
    Microsoft::WRL::ComPtr<ID2D1RenderTarget> d2dRT;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> whiteBrush;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> blackBrush;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> pillBrush;
    Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> rimBrush;
    UINT width = 0;
    UINT height = 0;
    UINT screenW = 0;
    UINT screenH = 0;
    UINT camW = 0;
    UINT camH = 0;
    std::vector<std::uint8_t> blackScreen;
    std::vector<std::uint8_t> blackCam;

    bool matches(UINT canvasW, UINT canvasH, UINT srcScreenW, UINT srcScreenH, UINT cameraW, UINT cameraH) const {
        return cameraSRV && width == canvasW && height == canvasH
            && screenW == (std::max)(2u, srcScreenW) && screenH == (std::max)(2u, srcScreenH)
            && camW == (std::max)(2u, cameraW) && camH == (std::max)(2u, cameraH);
    }

    bool matches(UINT canvasW, UINT canvasH, UINT cameraW, UINT cameraH) const {
        return matches(canvasW, canvasH, canvasW, canvasH, cameraW, cameraH);
    }

    HRESULT init(UINT canvasW, UINT canvasH, UINT cameraW, UINT cameraH) {
        return init(canvasW, canvasH, canvasW, canvasH, cameraW, cameraH);
    }

    HRESULT init(UINT canvasW, UINT canvasH, UINT srcScreenW, UINT srcScreenH, UINT cameraW, UINT cameraH) {
        vs.Reset();
        ps.Reset();
        inputLayout.Reset();
        vb.Reset();
        cb.Reset();
        sampler.Reset();
        screenTex.Reset();
        cameraTex.Reset();
        secondTex.Reset();
        secondSRV.Reset();
        outputTex.Reset();
        staging.Reset();
        rtv.Reset();
        screenSRV.Reset();
        cameraSRV.Reset();
        backdropSRV.Reset();
        previousSRV.Reset();
        portrait.reset();
        primaryLook = {};
        secondaryLook = {};
        previousCode = 0;
        backdropCode = 0;
        whiteBrush.Reset();
        blackBrush.Reset();
        pillBrush.Reset();
        rimBrush.Reset();
        d2dRT.Reset();
        dwriteFactory.Reset();
        d2dFactory.Reset();
        context.Reset();
        device.Reset();
        width = (std::max)(2u, canvasW & ~1u);
        height = (std::max)(2u, canvasH & ~1u);
        screenW = (std::max)(2u, srcScreenW);
        screenH = (std::max)(2u, srcScreenH);
        camW = (std::max)(2u, cameraW);
        camH = (std::max)(2u, cameraH);
        blackScreen.assign(static_cast<size_t>(screenW) * screenH * 4, 0);
        blackCam.assign(static_cast<size_t>(camW) * camH * 4, 0);
        HRESULT hr = createDevice(device.ReleaseAndGetAddressOf(), context.ReleaseAndGetAddressOf());
        if (FAILED(hr)) {
            return hr;
        }
        Microsoft::WRL::ComPtr<ID3DBlob> vsBlob;
        Microsoft::WRL::ComPtr<ID3DBlob> psBlob;
        Microsoft::WRL::ComPtr<ID3DBlob> errors;
        hr = D3DCompile(
            kShader,
            std::strlen(kShader),
            nullptr,
            nullptr,
            nullptr,
            "vs_main",
            "vs_5_0",
            0,
            0,
            &vsBlob,
            &errors
        );
        if (FAILED(hr)) {
            const auto* detail = errors ? static_cast<const char*>(errors->GetBufferPointer()) : "No shader diagnostic";
            std::fprintf(stderr, "BlitzRecorder shader compilation failed: %s\n", detail);
            br::setLastError(detail, hr);
            return hr;
        }
        hr = D3DCompile(
            kShader,
            std::strlen(kShader),
            nullptr,
            nullptr,
            nullptr,
            "ps_main",
            "ps_5_0",
            0,
            0,
            &psBlob,
            &errors
        );
        if (FAILED(hr)) {
            const auto* detail = errors ? static_cast<const char*>(errors->GetBufferPointer()) : "No shader diagnostic";
            std::fprintf(stderr, "BlitzRecorder shader compilation failed: %s\n", detail);
            br::setLastError(detail, hr);
            return hr;
        }
        hr = device->CreateVertexShader(vsBlob->GetBufferPointer(), vsBlob->GetBufferSize(), nullptr, &vs);
        if (FAILED(hr)) {
            return hr;
        }
        hr = device->CreatePixelShader(psBlob->GetBufferPointer(), psBlob->GetBufferSize(), nullptr, &ps);
        if (FAILED(hr)) {
            return hr;
        }
        D3D11_INPUT_ELEMENT_DESC layout[] = {
            {"POSITION", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0},
            {"TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 12, D3D11_INPUT_PER_VERTEX_DATA, 0}
        };
        hr = device->CreateInputLayout(
            layout,
            2,
            vsBlob->GetBufferPointer(),
            vsBlob->GetBufferSize(),
            &inputLayout
        );
        if (FAILED(hr)) {
            return hr;
        }
        Vertex fullscreenQuad[4] = {
            {-1.0f,  1.0f, 0.0f, 0.0f, 0.0f},
            { 1.0f,  1.0f, 0.0f, 1.0f, 0.0f},
            {-1.0f, -1.0f, 0.0f, 0.0f, 1.0f},
            { 1.0f, -1.0f, 0.0f, 1.0f, 1.0f}
        };
        D3D11_BUFFER_DESC vbDesc{};
        vbDesc.ByteWidth = sizeof(fullscreenQuad);
        vbDesc.Usage = D3D11_USAGE_IMMUTABLE;
        vbDesc.BindFlags = D3D11_BIND_VERTEX_BUFFER;
        D3D11_SUBRESOURCE_DATA vbInit{};
        vbInit.pSysMem = fullscreenQuad;
        hr = device->CreateBuffer(&vbDesc, &vbInit, &vb);
        if (FAILED(hr)) {
            return hr;
        }
        D3D11_BUFFER_DESC cbDesc{};
        cbDesc.ByteWidth = sizeof(SceneCBData);
        cbDesc.Usage = D3D11_USAGE_DYNAMIC;
        cbDesc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
        cbDesc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
        hr = device->CreateBuffer(&cbDesc, nullptr, &cb);
        if (FAILED(hr)) {
            return hr;
        }
        D3D11_SAMPLER_DESC sampDesc{};
        sampDesc.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
        sampDesc.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
        sampDesc.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
        sampDesc.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
        hr = device->CreateSamplerState(&sampDesc, &sampler);
        if (FAILED(hr)) {
            return hr;
        }
        hr = createTexture(device.Get(), screenW, screenH, static_cast<D3D11_BIND_FLAG>(0), &screenTex);
        if (FAILED(hr)) {
            return hr;
        }
        hr = createTexture(device.Get(), camW, camH, static_cast<D3D11_BIND_FLAG>(0), &cameraTex);
        if (FAILED(hr)) {
            return hr;
        }
        hr = createTexture(device.Get(), width, height, D3D11_BIND_RENDER_TARGET, &outputTex);
        if (FAILED(hr)) {
            return hr;
        }
        D3D11_TEXTURE2D_DESC stagingDesc{};
        outputTex->GetDesc(&stagingDesc);
        stagingDesc.Usage = D3D11_USAGE_STAGING;
        stagingDesc.BindFlags = 0;
        stagingDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        hr = device->CreateTexture2D(&stagingDesc, nullptr, &staging);
        if (FAILED(hr)) {
            return hr;
        }
        hr = device->CreateRenderTargetView(outputTex.Get(), nullptr, &rtv);
        if (FAILED(hr)) {
            return hr;
        }
        hr = device->CreateShaderResourceView(screenTex.Get(), nullptr, &screenSRV);
        if (FAILED(hr)) {
            return hr;
        }
        return device->CreateShaderResourceView(cameraTex.Get(), nullptr, &cameraSRV);
    }

    void ensureD2DCaptions() {
        if (d2dRT || !outputTex) return;
        if (!d2dFactory) {
            D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2dFactory.ReleaseAndGetAddressOf());
        }
        if (!dwriteFactory) {
            DWriteCreateFactory(
                DWRITE_FACTORY_TYPE_SHARED,
                __uuidof(IDWriteFactory),
                reinterpret_cast<IUnknown**>(dwriteFactory.ReleaseAndGetAddressOf())
            );
        }
        if (!d2dFactory || !dwriteFactory) return;
        Microsoft::WRL::ComPtr<IDXGISurface> surface;
        if (FAILED(outputTex.As(&surface)) || !surface) return;
        D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
            D2D1_RENDER_TARGET_TYPE_DEFAULT,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
            96.0f,
            96.0f
        );
        if (FAILED(d2dFactory->CreateDxgiSurfaceRenderTarget(surface.Get(), &props, &d2dRT)) || !d2dRT) {
            return;
        }
        d2dRT->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &whiteBrush);
        d2dRT->CreateSolidColorBrush(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.92f), &blackBrush);
        d2dRT->CreateSolidColorBrush(D2D1::ColorF(0.047f, 0.047f, 0.058f, 0.84f), &pillBrush);
        d2dRT->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.16f), &rimBrush);
    }

    void drawCaptionOverlay(const std::wstring& text, int styleMode, int sizeMode, int positionMode) {
        if (text.empty()) return;
        ensureD2DCaptions();
        if (!d2dRT || !dwriteFactory || !whiteBrush || !blackBrush) return;

        const float fraction = (sizeMode == 0) ? 0.04f : ((sizeMode == 2) ? 0.065f : 0.05f);
        const float fontSize = (std::max)(16.0f, static_cast<float>(height) * fraction);
        const float maxW = static_cast<float>(width) * 0.84f;
        const float maxH = static_cast<float>(height) * 0.30f;

        Microsoft::WRL::ComPtr<IDWriteTextFormat> format;
        if (FAILED(dwriteFactory->CreateTextFormat(
                L"Segoe UI",
                nullptr,
                DWRITE_FONT_WEIGHT_BOLD,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                fontSize,
                L"en-us",
                &format)) || !format) {
            return;
        }
        format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
        format->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);

        Microsoft::WRL::ComPtr<IDWriteTextLayout> layout;
        if (FAILED(dwriteFactory->CreateTextLayout(
                text.c_str(),
                static_cast<UINT32>(text.size()),
                format.Get(),
                maxW,
                maxH,
                &layout)) || !layout) {
            return;
        }
        DWRITE_TEXT_METRICS metrics{};
        if (FAILED(layout->GetMetrics(&metrics))) return;

        const float padX = fontSize * 0.45f;
        const float padY = fontSize * 0.24f;
        const float boxW = (std::min)(maxW, metrics.widthIncludingTrailingWhitespace) + padX * 2.0f;
        const float boxH = metrics.height + padY * 2.0f;
        const float originX = (static_cast<float>(width) - maxW) * 0.5f;
        const float pillX = (static_cast<float>(width) - boxW) * 0.5f;
        const float pillY = (positionMode == 1)
            ? static_cast<float>(height) * 0.07f
            : static_cast<float>(height) * 0.92f - boxH;
        const float textY = pillY + padY;

        d2dRT->BeginDraw();
        if (styleMode == 1 && pillBrush) {
            D2D1_ROUNDED_RECT rr = D2D1::RoundedRect(
                D2D1::RectF(pillX, pillY, pillX + boxW, pillY + boxH),
                fontSize * 0.28f,
                fontSize * 0.28f
            );
            d2dRT->FillRoundedRectangle(rr, pillBrush.Get());
            if (rimBrush) {
                d2dRT->DrawRoundedRectangle(rr, rimBrush.Get(), 1.25f);
            }
            d2dRT->DrawTextLayout(D2D1::Point2F(originX, textY), layout.Get(), whiteBrush.Get());
        } else {
            const float stroke = (std::max)(1.5f, fontSize * 0.055f);
            const float offsets[8][2] = {
                {-stroke, 0.0f}, {stroke, 0.0f}, {0.0f, -stroke}, {0.0f, stroke},
                {-stroke * 0.7f, -stroke * 0.7f}, {stroke * 0.7f, -stroke * 0.7f},
                {-stroke * 0.7f, stroke * 0.7f}, {stroke * 0.7f, stroke * 0.7f}
            };
            d2dRT->DrawTextLayout(D2D1::Point2F(originX, textY + stroke * 1.4f), layout.Get(), blackBrush.Get());
            for (const auto& off : offsets) {
                d2dRT->DrawTextLayout(D2D1::Point2F(originX + off[0], textY + off[1]), layout.Get(), blackBrush.Get());
            }
            d2dRT->DrawTextLayout(D2D1::Point2F(originX, textY), layout.Get(), whiteBrush.Get());
        }
        d2dRT->EndDraw();
    }

    HRESULT loadBackground(int code, int& loadedCode, Microsoft::WRL::ComPtr<ID3D11ShaderResourceView>& loadedView) {
        if (code < 5 || loadedCode == code) return S_OK;
        const bool imported = code >= desktop_background::custom;
        if (!imported && code > 44 && !desktop_background::moves(code)) return E_INVALIDARG;
        const auto asset = desktop_background::library.image(code);
        if (imported && asset.path.empty()) return E_INVALIDARG;
        using Microsoft::WRL::ComPtr;
        std::wstring module(32768, L'\0');
        const DWORD length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
        if (!length || length >= module.size()) return E_FAIL;
        module.resize(length);
        const int aspect = width == height ? 2 : (width < height ? 1 : 0);
        const auto name = std::to_wstring(code) + L"-" + std::to_wstring(aspect) + L".jpg";
        const auto file = imported ? std::filesystem::path(asset.path)
                                   : std::filesystem::path(module).parent_path() / L"ui" / L"gradients" / name;
        ComPtr<IWICImagingFactory> factory;
        HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
        if (FAILED(hr)) return hr;
        ComPtr<IWICBitmapDecoder> decoder;
        hr = factory->CreateDecoderFromFilename(file.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnLoad, &decoder);
        if (FAILED(hr)) return hr;
        ComPtr<IWICBitmapFrameDecode> frame;
        hr = decoder->GetFrame(0, &frame);
        if (FAILED(hr)) return hr;
        ComPtr<IWICFormatConverter> image;
        hr = factory->CreateFormatConverter(&image);
        if (FAILED(hr)) return hr;
        ComPtr<IWICBitmapClipper> clip;
        ComPtr<IWICBitmapScaler> scale;
        IWICBitmapSource* source = frame.Get();
        if (imported) {
            UINT iw = 0, ih = 0;
            hr = frame->GetSize(&iw, &ih);
            if (FAILED(hr) || !iw || !ih || iw > 32768 || ih > 32768 || uint64_t(iw) * ih > 100'000'000) return E_INVALIDARG;
            const auto crop = desktop_background::cover(static_cast<int>(iw), static_cast<int>(ih),
                static_cast<int>(width), static_cast<int>(height));
            WICRect rect{crop.x, crop.y, crop.width, crop.height};
            if (FAILED(hr = factory->CreateBitmapClipper(&clip))) return hr;
            if (FAILED(hr = clip->Initialize(source, &rect))) return hr;
            source = clip.Get();
            const auto longest = (std::max)(crop.width, crop.height);
            const auto limit = asset.blur > 0 ? 1080 : 4096;
            if (longest > limit) {
                const auto scaled = [=](int n) {
                    return static_cast<UINT>((std::max)(1, n * limit / longest));
                };
                if (FAILED(hr = factory->CreateBitmapScaler(&scale))) return hr;
                hr = scale->Initialize(source, scaled(crop.width), scaled(crop.height), WICBitmapInterpolationModeFant);
                if (FAILED(hr)) return hr;
                source = scale.Get();
            }
        }
        hr = image->Initialize(source, GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                               nullptr, 0, WICBitmapPaletteTypeCustom);
        if (FAILED(hr)) return hr;
        UINT w = 0, h = 0;
        hr = image->GetSize(&w, &h);
        if (FAILED(hr) || !w || !h || w > 4096 || h > 4096) return E_INVALIDARG;
        std::vector<BYTE> pixels(w * h * 4);
        hr = image->CopyPixels(nullptr, w * 4, static_cast<UINT>(pixels.size()), pixels.data());
        if (FAILED(hr)) return hr;
        desktop_background::blur(pixels, static_cast<int>(w), static_cast<int>(h), asset.blur);
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width = w;
        desc.Height = h;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.Usage = D3D11_USAGE_IMMUTABLE;
        desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        const D3D11_SUBRESOURCE_DATA data{pixels.data(), w * 4, 0};
        ComPtr<ID3D11Texture2D> texture;
        hr = device->CreateTexture2D(&desc, &data, &texture);
        if (FAILED(hr)) return hr;
        ComPtr<ID3D11ShaderResourceView> view;
        hr = device->CreateShaderResourceView(texture.Get(), nullptr, &view);
        if (FAILED(hr)) return hr;
        loadedView = view;
        loadedCode = code;
        return S_OK;
    }

    HRESULT composeStyled(
        const std::uint8_t* screen,
        const std::uint8_t* camera,
        const br_scene_style& style,
        bool enableBorders,
        std::vector<std::uint8_t>& bgra,
        const std::wstring* captionText = nullptr,
        int captionStyle = 0,
        int captionSize = 1,
        int captionPosition = 0,
        CameraFrameView second = {}
    ) {
        if (!device || !context) {
            return E_FAIL;
        }
        context->UpdateSubresource(
            screenTex.Get(),
            0,
            nullptr,
            screen ? screen : blackScreen.data(),
            screenW * 4,
            0
        );
        context->UpdateSubresource(
            cameraTex.Get(),
            0,
            nullptr,
            camera ? camera : blackCam.data(),
            camW * 4,
            0
        );

        if (style.second_camera_enabled) {
            if (!second.pixels || second.width < 2 || second.height < 2) return E_INVALIDARG;
            if (!secondSRV || secondW != second.width || secondH != second.height) {
                secondTex.Reset();
                secondSRV.Reset();
                secondW = second.width;
                secondH = second.height;
                HRESULT result = createTexture(device.Get(), secondW, secondH, static_cast<D3D11_BIND_FLAG>(0), &secondTex);
                if (FAILED(result)) return result;
                result = device->CreateShaderResourceView(secondTex.Get(), nullptr, &secondSRV);
                if (FAILED(result)) return result;
            }
            context->UpdateSubresource(secondTex.Get(), 0, nullptr, second.pixels, secondW * 4, 0);
        }

        SceneCBData cbData{};
        const float fw = static_cast<float>(width);
        const float fh = static_cast<float>(height);
        cbData.canvasSize[0] = fw;
        cbData.canvasSize[1] = fh;
        cbData.canvasSize[2] = 1.0f / fw;
        cbData.canvasSize[3] = 1.0f / fh;

        cbData.screenRect[0] = static_cast<float>(style.screen_x) * fw;
        cbData.screenRect[1] = static_cast<float>(style.screen_y) * fh;
        cbData.screenRect[2] = static_cast<float>(style.screen_w) * fw;
        cbData.screenRect[3] = static_cast<float>(style.screen_h) * fh;

        cbData.cameraRect[0] = static_cast<float>(style.camera_x) * fw;
        cbData.cameraRect[1] = static_cast<float>(style.camera_y) * fh;
        cbData.cameraRect[2] = static_cast<float>(style.camera_w) * fw;
        cbData.cameraRect[3] = static_cast<float>(style.camera_h) * fh;

        cbData.screenParams[0] = static_cast<float>(screenW);
        cbData.screenParams[1] = static_cast<float>(screenH);
        cbData.screenParams[2] = static_cast<float>((std::max)(0.0, style.screen_corner_radius));
        cbData.screenParams[3] = (screen && style.screen_enabled != 0) ? 1.0f : 0.0f;

        cbData.cameraParams[0] = static_cast<float>(camW);
        cbData.cameraParams[1] = static_cast<float>(camH);
        cbData.cameraParams[2] = static_cast<float>((std::max)(0.0, style.camera_corner_radius));
        cbData.cameraParams[3] = (camera && style.camera_enabled != 0) ? 1.0f : 0.0f;
        cbData.secondParams[0] = static_cast<float>(secondW);
        cbData.secondParams[1] = static_cast<float>(secondH);
        cbData.secondParams[2] = static_cast<float>(style.second_camera_radius);
        cbData.secondParams[3] = style.second_camera_enabled ? 1.0f : 0.0f;
        cbData.secondLayer[1] = static_cast<float>(style.second_camera_shadow);
        cbData.secondLayer[3] = static_cast<float>(style.second_camera_opacity);
        for (int i = 0; i < 4; ++i) {
            cbData.secondRect[i] = static_cast<float>(style.second_camera_rect[i]) * (i % 2 == 0 ? fw : fh);
            cbData.secondUV[i] = static_cast<float>(style.second_camera_uv[i]);
        }

        cbData.backgroundBlend[0] = static_cast<float>(style.previous_background);
        cbData.backgroundBlend[1] = 0;
        cbData.backgroundBlend[2] = static_cast<float>(style.background_frame);
        cbData.backgroundBlend[3] = width == height ? 0.0f : width < height ? -1.0f : 1.0f;
        if (style.background_blend > 0 && style.previous_background != style.background_style) {
            cbData.backgroundBlend[1] = static_cast<float>(style.background_blend);
            const auto prior = loadBackground(style.previous_background, previousCode, previousSRV);
            if (FAILED(prior)) return prior;
        }
        const HRESULT backgroundResult = loadBackground(style.background_style, backdropCode, backdropSRV);
        if (FAILED(backgroundResult)) return backgroundResult;
        cbData.styleFlags[0] = static_cast<float>(style.background_style);
        cbData.styleFlags[1] = style.camera_shape != 0 ? 1.0f : 0.0f;
        cbData.styleFlags[2] = style.shadow_enabled != 0 ? 1.0f : 0.0f;
        cbData.styleFlags[3] = enableBorders ? 1.0f : 0.0f;

        cbData.zoomParams[0] = static_cast<float>((std::max)(1.0, style.zoom_scale));
        cbData.zoomParams[1] = static_cast<float>(style.zoom_center_x > 0.0 || style.zoom_center_y > 0.0 ? style.zoom_center_x : 0.5);
        cbData.zoomParams[2] = static_cast<float>(style.zoom_center_x > 0.0 || style.zoom_center_y > 0.0 ? style.zoom_center_y : 0.5);
        cbData.zoomParams[3] = style.camera_behind ? 1.0f : 0.0f;

        cbData.layerParams[0] = style.resolved_layers ? float(style.screen_shadow) : cbData.styleFlags[2];
        cbData.layerParams[1] = style.resolved_layers ? float(style.camera_shadow) : cbData.styleFlags[2];
        cbData.layerParams[2] = style.resolved_layers ? float(style.screen_opacity) : 1.0f;
        cbData.layerParams[3] = style.resolved_layers ? float(style.camera_opacity) : 1.0f;
        for (int i = 0; i < 4; ++i) {
            cbData.screenUV[i] = static_cast<float>(style.screen_uv[i]);
            cbData.cameraUV[i] = static_cast<float>(style.camera_uv[i]);
        }
        cbData.pointerParams[0] = static_cast<float>(style.pointer_x);
        cbData.pointerParams[1] = static_cast<float>(style.pointer_y);
        cbData.pointerParams[2] = static_cast<float>(style.pointer_scale);
        cbData.pointerParams[3] = static_cast<float>(style.pointer_ink);
        cbData.clickParams[0] = static_cast<float>(style.click_x);
        cbData.clickParams[1] = static_cast<float>(style.click_y);
        cbData.clickParams[2] = static_cast<float>(style.click_age);
        cbData.clickParams[3] = static_cast<float>(style.click_effect);
        const auto firstGrade = primaryLook.load({device.Get(), style.camera_look});
        if (FAILED(firstGrade)) return firstGrade;
        const auto otherGrade = secondaryLook.load({device.Get(), style.second_camera_look});
        if (FAILED(otherGrade)) return otherGrade;
        cbData.lookFlags[0] = primaryLook.index ? 1.0f : 0.0f;
        cbData.lookFlags[1] = secondaryLook.index ? 1.0f : 0.0f;
        if (style.camera_enabled && style.camera_headroom > 0 && camera) {
            const auto result = portrait.update({device.Get(), context.Get(), camera, camW, camH});
            if (FAILED(result)) return result;
            cbData.lookFlags[2] = static_cast<float>((std::min)(1.0, style.camera_headroom));
        }
        cbData.camGrade[0] = static_cast<float>(style.cam_exposure);
        cbData.camGrade[1] = static_cast<float>(style.cam_contrast);
        cbData.camGrade[2] = static_cast<float>(style.cam_saturation);
        cbData.camGrade[3] = static_cast<float>(style.cam_warmth);

        D3D11_MAPPED_SUBRESOURCE mappedCb{};
        HRESULT hr = context->Map(cb.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mappedCb);
        if (FAILED(hr)) {
            return hr;
        }
        std::memcpy(mappedCb.pData, &cbData, sizeof(cbData));
        context->Unmap(cb.Get(), 0);

        D3D11_VIEWPORT viewport{};
        viewport.Width = fw;
        viewport.Height = fh;
        viewport.MaxDepth = 1.0f;
        context->OMSetRenderTargets(1, rtv.GetAddressOf(), nullptr);
        context->RSSetViewports(1, &viewport);
        context->IASetInputLayout(inputLayout.Get());
        context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
        UINT stride = sizeof(Vertex);
        UINT offset = 0;
        context->IASetVertexBuffers(0, 1, vb.GetAddressOf(), &stride, &offset);
        context->VSSetShader(vs.Get(), nullptr, 0);
        context->PSSetShader(ps.Get(), nullptr, 0);
        context->PSSetConstantBuffers(0, 1, cb.GetAddressOf());
        context->PSSetSamplers(0, 1, sampler.GetAddressOf());
        ID3D11ShaderResourceView* srvs[8] = {screenSRV.Get(), cameraSRV.Get(), backdropSRV.Get(), secondSRV.Get(),
            previousSRV.Get(), primaryLook.view.Get(), secondaryLook.view.Get(), portrait.view.Get()};
        context->PSSetShaderResources(0, 8, srvs);
        context->Draw(4, 0);

        ID3D11ShaderResourceView* nulls[8] = {};
        context->PSSetShaderResources(0, 8, nulls);
        context->OMSetRenderTargets(0, nullptr, nullptr);

        if (captionText && !captionText->empty()) {
            drawCaptionOverlay(*captionText, captionStyle, captionSize, captionPosition);
        }

        context->CopyResource(staging.Get(), outputTex.Get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        hr = context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr)) {
            return hr;
        }
        bgra.resize(static_cast<size_t>(width) * height * 4);
        for (UINT y = 0; y < height; ++y) {
            std::memcpy(
                bgra.data() + static_cast<size_t>(y) * width * 4,
                static_cast<const std::uint8_t*>(mapped.pData) + static_cast<size_t>(y) * mapped.RowPitch,
                static_cast<size_t>(width) * 4
            );
        }
        context->Unmap(staging.Get(), 0);
        return S_OK;
    }

    HRESULT compose(
        const std::uint8_t* screen,
        const std::uint8_t* camera,
        float camX,
        float camY,
        float camNormW,
        float camNormH,
        std::vector<std::uint8_t>& bgra
    ) {
        const br_scene_style style = makeLegacyStyle(
            width,
            height,
            camera != nullptr,
            camX,
            camY,
            camNormW,
            camNormH
        );
        return composeStyled(screen, camera, style, false, bgra);
    }
};

bool timestampKept(std::int64_t hns, const std::vector<br_kept_range>& ranges) {
    if (ranges.empty()) {
        return true;
    }
    for (const br_kept_range& range : ranges) {
        if (hns >= range.take_start_hns && hns < range.take_end_hns) {
            return true;
        }
    }
    return false;
}

void keepPcmRanges(std::vector<std::int16_t>& mixed, const std::vector<br_kept_range>& ranges) {
    if (ranges.empty() || mixed.size() < 2) {
        return;
    }
    std::vector<std::int16_t> kept;
    const size_t frames = mixed.size() / 2;
    for (const br_kept_range& range : ranges) {
        const size_t startFrame = static_cast<size_t>(
            (std::max)(std::int64_t{0}, range.take_start_hns) * 48000 / 10'000'000
        );
        size_t endFrame = static_cast<size_t>(
            (std::max)(std::int64_t{0}, range.take_end_hns) * 48000 / 10'000'000
        );
        if (startFrame >= frames) {
            continue;
        }
        endFrame = (std::min)(endFrame, frames);
        if (endFrame <= startFrame) {
            continue;
        }
        kept.insert(
            kept.end(),
            mixed.begin() + static_cast<std::ptrdiff_t>(startFrame * 2),
            mixed.begin() + static_cast<std::ptrdiff_t>(endFrame * 2)
        );
    }
    mixed.swap(kept);
}

GpuComposer gSharedComposer;
std::mutex gSharedComposerMu;

void cpuComposeNormalized(
    const std::uint8_t* screen,
    UINT screenW,
    UINT screenH,
    const std::uint8_t* camera,
    UINT camW,
    UINT camH,
    std::uint8_t* dest,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
) {
    const UINT pipW = (std::max)(2u, static_cast<UINT>(cameraWidth * screenW) & ~1u);
    const UINT pipH = (std::max)(2u, static_cast<UINT>(cameraHeight * screenH) & ~1u);
    const UINT pipX = static_cast<UINT>((std::min)(1.0, (std::max)(0.0, cameraX)) * screenW);
    const UINT pipY = static_cast<UINT>((std::min)(1.0, (std::max)(0.0, cameraY)) * screenH);
    cpuCompose(screen, screenW, screenH, camera, camW, camH, dest, pipX, pipY, pipW, pipH);
}

HRESULT writeSine(const std::wstring& path, UINT seconds, UINT rate) {
    AudioSink sink;
    HRESULT hr = sink.open(path, rate, 2);
    if (FAILED(hr)) {
        return hr;
    }
    const UINT frames = rate;
    std::vector<std::int16_t> pcm(static_cast<size_t>(frames) * 2);
    std::int64_t time = 0;
    for (UINT s = 0; s < seconds; ++s) {
        for (UINT i = 0; i < frames; ++i) {
            const float sample = std::sin(2.0f * 3.14159265f * 440.0f * static_cast<float>(s * frames + i) / static_cast<float>(rate));
            const auto q = static_cast<std::int16_t>(sample * 0.2f * 32767.0f);
            pcm[i * 2] = q;
            pcm[i * 2 + 1] = q;
        }
        sink.writePCM16(pcm.data(), frames, time);
        time += 10'000'000;
    }
    return sink.finalize();
}

HRESULT writeVideo(
    const std::wstring& path,
    const std::vector<std::vector<std::uint8_t>>& frames,
    UINT width,
    UINT height,
    int fps
) {
    VideoSink sink;
    HRESULT hr = sink.open(path, width, height, static_cast<UINT>(fps));
    if (FAILED(hr)) {
        return hr;
    }
    const std::int64_t duration = 10'000'000 / (std::max)(1, fps);
    for (size_t i = 0; i < frames.size(); ++i) {
        sink.writeBGRA(frames[i].data(), width * 4, static_cast<std::int64_t>(i) * duration, duration);
    }
    return sink.finalize();
}

}  // namespace

bool validateDesktopCompositor() {
    GpuComposer gpu;
    if (FAILED(gpu.init(320, 180, 160, 90))) return false;
    auto style = makeLegacyStyle(320, 180, true, .68, .68, .28, .28);
    style.pointer_scale = 1.5;
    style.pointer_ink = 2;
    style.pointer_x = .5;
    style.pointer_y = .5;
    std::vector<std::uint8_t> screen(320 * 180 * 4, 192);
    std::vector<std::uint8_t> camera(160 * 90 * 4, 64);
    std::vector<std::uint8_t> result;
    return SUCCEEDED(gpu.composeStyled(screen.data(), camera.data(), style, false, result))
        && result.size() == screen.size() && result[(20 * 320 + 20) * 4] == 192
        && result[(146 * 320 + 256) * 4] == 64;
}

int exportComposedFixture(
    const char* outputDir,
    int canvasWidth,
    int canvasHeight,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight,
    int frameCount,
    int fps
) {
    if (!outputDir || !outputDir[0]) {
        br::setLastError("export output_dir is empty");
        return 1;
    }
    const UINT width = static_cast<UINT>((std::max)(2, canvasWidth)) & ~1u;
    const UINT height = static_cast<UINT>((std::max)(2, canvasHeight)) & ~1u;
    const UINT camW = (std::max)(2u, (width / 4) & ~1u);
    const UINT camH = (std::max)(2u, (height / 4) & ~1u);
    const int frames = (std::max)(1, frameCount);
    const int frameRate = (std::max)(1, fps);
    const std::wstring directory = br::utf8ToWide(outputDir);

    br::ensureCom();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed for fixture export", hr);
        return 1;
    }

    std::vector<std::vector<std::uint8_t>> screenFrames(static_cast<size_t>(frames));
    std::vector<std::vector<std::uint8_t>> cameraFrames(static_cast<size_t>(frames));
    std::vector<std::vector<std::uint8_t>> composedFrames(static_cast<size_t>(frames));
    for (int i = 0; i < frames; ++i) {
        screenFrames[static_cast<size_t>(i)].assign(static_cast<size_t>(width) * height * 4, 0);
        cameraFrames[static_cast<size_t>(i)].assign(static_cast<size_t>(camW) * camH * 4, 0);
        fillBars(screenFrames[static_cast<size_t>(i)].data(), width, height, i);
        fillCamera(cameraFrames[static_cast<size_t>(i)].data(), camW, camH, i);
    }

    GpuComposer gpu;
    bool usedD3D = SUCCEEDED(gpu.init(width, height, camW, camH));
    if (usedD3D) {
        for (int i = 0; i < frames; ++i) {
            const HRESULT composeHr = gpu.compose(
                screenFrames[static_cast<size_t>(i)].data(),
                cameraFrames[static_cast<size_t>(i)].data(),
                static_cast<float>(cameraX),
                static_cast<float>(cameraY),
                static_cast<float>(cameraWidth),
                static_cast<float>(cameraHeight),
                composedFrames[static_cast<size_t>(i)]
            );
            if (FAILED(composeHr)) {
                usedD3D = false;
                break;
            }
        }
    }

    if (!usedD3D) {
        const UINT pipW = (std::max)(2u, static_cast<UINT>(cameraWidth * width) & ~1u);
        const UINT pipH = (std::max)(2u, static_cast<UINT>(cameraHeight * height) & ~1u);
        const UINT pipX = static_cast<UINT>(cameraX * width);
        const UINT pipY = static_cast<UINT>(cameraY * height);
        for (int i = 0; i < frames; ++i) {
            composedFrames[static_cast<size_t>(i)].assign(static_cast<size_t>(width) * height * 4, 0);
            cpuCompose(
                screenFrames[static_cast<size_t>(i)].data(),
                width,
                height,
                cameraFrames[static_cast<size_t>(i)].data(),
                camW,
                camH,
                composedFrames[static_cast<size_t>(i)].data(),
                pipX,
                pipY,
                pipW,
                pipH
            );
        }
    }

    hr = writeVideo(br::joinPath(directory, L"screen.mp4"), screenFrames, width, height, frameRate);
    if (FAILED(hr)) {
        return 1;
    }
    hr = writeVideo(br::joinPath(directory, L"camera.mp4"), cameraFrames, camW, camH, frameRate);
    if (FAILED(hr)) {
        return 1;
    }
    hr = writeVideo(br::joinPath(directory, L"export.mp4"), composedFrames, width, height, frameRate);
    if (FAILED(hr)) {
        return 1;
    }
    hr = writeSine(br::joinPath(directory, L"audio.m4a"), (std::max)(1, frames / frameRate), 48000);
    if (FAILED(hr)) {
        return 1;
    }
    const std::string manifest = br::joinUtf8Path(outputDir, "take.json");
    if (!br::fileExistsUtf8(manifest.c_str())
        && !br::writeTakeSidecars(outputDir, true, false, true)) {
        return 1;
    }
    return 0;
}

HRESULT openRGBReader(const std::wstring& path, IMFSourceReader** reader, UINT& width, UINT& height) {
    Microsoft::WRL::ComPtr<IMFAttributes> attrs;
    HRESULT hr = MFCreateAttributes(&attrs, 1);
    if (FAILED(hr)) {
        return hr;
    }
    attrs->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    Microsoft::WRL::ComPtr<IMFSourceReader> local;
    IMFSourceReader* raw = nullptr;
    hr = static_cast<HRESULT>(br::openMfSourceReader(path.c_str(), attrs.Get(), reinterpret_cast<void**>(&raw)));
    if (FAILED(hr) || !raw) {
        return FAILED(hr) ? hr : E_FAIL;
    }
    local.Attach(raw);
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    hr = MFCreateMediaType(&type);
    if (FAILED(hr)) {
        return hr;
    }
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
    hr = local->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), nullptr, type.Get());
    if (FAILED(hr)) {
        br::setLastError("compose RGB32 type rejected", hr);
        return hr;
    }
    Microsoft::WRL::ComPtr<IMFMediaType> current;
    hr = local->GetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), &current);
    if (FAILED(hr)) {
        return hr;
    }
    UINT32 w = 0;
    UINT32 h = 0;
    MFGetAttributeSize(current.Get(), MF_MT_FRAME_SIZE, &w, &h);
    width = w & ~1u;
    height = h & ~1u;
    *reader = local.Detach();
    return S_OK;
}

HRESULT readBGRA(IMFSourceReader* reader, UINT width, UINT height, std::vector<std::uint8_t>& bgra, LONGLONG& timestamp, bool& ended) {
    ended = false;
    Microsoft::WRL::ComPtr<IMFSample> sample;
    DWORD flags = 0;
    HRESULT hr = reader->ReadSample(
        static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
        0,
        nullptr,
        &flags,
        &timestamp,
        &sample
    );
    if (FAILED(hr)) return hr;
    if ((flags & MF_SOURCE_READERF_ENDOFSTREAM) || !sample) {
        ended = true;
        return S_FALSE;
    }
    Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
    hr = sample->ConvertToContiguousBuffer(&buffer);
    if (FAILED(hr)) {
        return hr;
    }
    return copyMediaBufferToTopDownBGRA(buffer.Get(), width, height, 0, bgra);
}

std::string parentUtf8(const char* path) {
    std::string s = path ? path : "";
    while (!s.empty() && (s.back() == '\\' || s.back() == '/')) {
        s.pop_back();
    }
    const auto slash = s.find_last_of("\\/");
    if (slash == std::string::npos) {
        return ".";
    }
    return s.substr(0, slash);
}

HRESULT openPcmReader(const char* path, IMFSourceReader** reader) {
    if (!path || !path[0] || !br::fileExistsUtf8(path) || !reader) {
        return S_FALSE;
    }
    *reader = nullptr;
    Microsoft::WRL::ComPtr<IMFSourceReader> local;
    IMFSourceReader* raw = nullptr;
    HRESULT hr = static_cast<HRESULT>(
        br::openMfSourceReader(br::utf8ToWide(path).c_str(), nullptr, reinterpret_cast<void**>(&raw))
    );
    if (FAILED(hr) || !raw) {
        return S_FALSE;
    }
    local.Attach(raw);
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    hr = MFCreateMediaType(&type);
    if (FAILED(hr)) {
        return hr;
    }
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    type->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
    type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 2);
    type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, 48000);
    type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
    type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 48000 * 4);
    hr = local->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), nullptr, type.Get());
    if (FAILED(hr)) {
        return S_FALSE;
    }
    local->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), FALSE);
    local->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), TRUE);
    *reader = local.Detach();
    return S_OK;
}

void decodePcm16(IMFSourceReader* reader, std::vector<std::int16_t>& pcm) {
    if (!reader) {
        return;
    }
    for (;;) {
        Microsoft::WRL::ComPtr<IMFSample> sample;
        DWORD flags = 0;
        if (FAILED(reader->ReadSample(
                static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),
                0,
                nullptr,
                &flags,
                nullptr,
                &sample
            ))
            || (flags & MF_SOURCE_READERF_ENDOFSTREAM)
            || !sample) {
            break;
        }
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) {
            continue;
        }
        BYTE* data = nullptr;
        DWORD current = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &current)) || !data || current < 2) {
            continue;
        }
        const size_t samples = current / sizeof(std::int16_t);
        const size_t offset = pcm.size();
        pcm.resize(offset + samples);
        std::memcpy(pcm.data() + offset, data, samples * sizeof(std::int16_t));
        buffer->Unlock();
    }
}

void mixPcm16(std::vector<std::int16_t>& dest, const std::vector<std::int16_t>& src) {
    if (src.size() > dest.size()) {
        dest.resize(src.size(), 0);
    }
    for (size_t i = 0; i < src.size(); ++i) {
        const int mixed = static_cast<int>(dest[i]) + static_cast<int>(src[i]);
        dest[i] = static_cast<std::int16_t>((std::max)(-32768, (std::min)(32767, mixed)));
    }
}

void loadMixedTakePcm(
    const char* micPath,
    const char* systemPath,
    const std::vector<br_kept_range>& ranges,
    std::vector<std::int16_t>& mixed,
    const StudioExportRecipe& recipe = {}
) {
    const auto micGain = recipe.microphoneVolume;
    const auto systemGain = recipe.systemVolume;
    mixed.clear();
    Microsoft::WRL::ComPtr<IMFSourceReader> mic;
    Microsoft::WRL::ComPtr<IMFSourceReader> systemAudio;
    openPcmReader(micPath, &mic);
    openPcmReader(systemPath, &systemAudio);
    std::vector<std::int16_t> extra;
    if (micGain > 0) decodePcm16(mic.Get(), mixed);
    if (systemGain > 0) decodePcm16(systemAudio.Get(), extra);
    applyVolumeRegions(mixed.data(), 0, static_cast<int64_t>(mixed.size() / 2), recipe.microphoneRegions);
    applyVolumeRegions(extra.data(), 0, static_cast<int64_t>(extra.size() / 2), recipe.systemRegions);
    const auto divisor = !mixed.empty() && !extra.empty() ? 2.0 : 1.0;
    for (auto& sample : mixed) sample = scaledAudio(sample, micGain / divisor);
    for (auto& sample : extra) sample = scaledAudio(sample, systemGain / divisor);
    mixPcm16(mixed, extra);
    keepPcmRanges(mixed, ranges);
}

HRESULT writePcmAt(
    VideoSink& sink,
    const std::vector<std::int16_t>& mixed,
    size_t& offset,
    UINT32 frames,
    std::int64_t timeHns
) {
    if (!sink.hasAudio() || frames == 0 || offset >= mixed.size()) {
        return S_OK;
    }
    const UINT32 available = static_cast<UINT32>((mixed.size() - offset) / 2);
    const UINT32 take = (std::min)(frames, available);
    if (take == 0) {
        return S_OK;
    }
    const HRESULT result = sink.writePCM16(mixed.data() + offset, take, timeHns);
    offset += static_cast<size_t>(take) * 2;
    return result;
}

bool importDesktopMusic(const char* sourcePath, const char* outputPath) {
    br::ComInit com;
    if (FAILED(com.init(COINIT_MULTITHREADED)) || FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
    struct MusicSession {
        ~MusicSession() { MFShutdown(); }
    } session;
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    if (openPcmReader(sourcePath, &reader) != S_OK || !reader) return false;
    std::ofstream output(std::filesystem::path(br::utf8ToWide(outputPath)), std::ios::binary);
    if (!output) return false;
    output.seekp(44);
    std::uint32_t bytes = 0;
    for (;;) {
        DWORD flags = 0;
        Microsoft::WRL::ComPtr<IMFSample> sample;
        HRESULT hr = reader->ReadSample(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags, nullptr, &sample);
        if (FAILED(hr)) return false;
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        if (!sample) continue;
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return false;
        BYTE* data = nullptr;
        DWORD size = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &size))) return false;
        const bool valid = size % 4 == 0 && size <= 4294967251u - bytes;
        if (valid) output.write(reinterpret_cast<const char*>(data), size);
        buffer->Unlock();
        if (!valid || !output) return false;
        bytes += size;
    }
    const auto header = musicHeader(bytes);
    output.seekp(0);
    output.write(reinterpret_cast<const char*>(header.data()), header.size());
    output.close();
    return bytes > 0 && output.good();
}

bool importAudioTrack(const char* sourcePath, const char* outputPath) {
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    if (openPcmReader(sourcePath, &reader) != S_OK || !reader) return false;
    AudioSink sink;
    if (FAILED(sink.open(br::utf8ToWide(outputPath), 48000, 2))) return false;
    LONGLONG origin = -1;
    for (;;) {
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        Microsoft::WRL::ComPtr<IMFSample> sample;
        HRESULT hr = reader->ReadSample(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags, &timestamp, &sample);
        if (FAILED(hr)) return false;
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        if (!sample) continue;
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return false;
        BYTE* data = nullptr;
        DWORD bytes = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &bytes))) return false;
        if (origin < 0) origin = timestamp;
        hr = sink.writePCM16(reinterpret_cast<const std::int16_t*>(data), bytes / 4, timestamp - origin);
        buffer->Unlock();
        if (FAILED(hr)) return false;
    }
    return sink.frameCount() > 0 && SUCCEEDED(sink.finalize());
}

bool importDesktopVideo(const char* sourcePath, const char* outputDir) {
    br::ComInit com;
    if (FAILED(com.init(COINIT_MULTITHREADED)) || FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
    struct MediaSession {
        ~MediaSession() { MFShutdown(); }
    } session;
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    UINT width = 0, height = 0;
    if (FAILED(openRGBReader(br::utf8ToWide(sourcePath), &reader, width, height)) || !reader ||
        width < 2 || height < 2) return false;
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    const bool audio = SUCCEEDED(reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &type));
    reader->SetStreamSelection(MF_SOURCE_READER_FIRST_AUDIO_STREAM, FALSE);
    UINT fps = 30;
    type.Reset();
    if (SUCCEEDED(reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, &type))) {
        UINT32 num = 0, den = 0;
        if (SUCCEEDED(MFGetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, &num, &den)) && num && den) {
            fps = std::clamp(static_cast<UINT>(std::lround(double(num) / den)), 1u, 120u);
        }
    }
    VideoSink sink;
    if (FAILED(sink.open(br::joinPath(br::utf8ToWide(outputDir), L"screen.mp4"), width, height, fps))) return false;
    std::vector<std::uint8_t> pixels;
    LONGLONG origin = -1;
    for (;;) {
        LONGLONG timestamp = 0;
        bool ended = false;
        HRESULT hr = readBGRA(reader.Get(), width, height, pixels, timestamp, ended);
        if (FAILED(hr)) return false;
        if (ended) break;
        if (origin < 0) origin = timestamp;
        if (FAILED(sink.writeBGRA(pixels.data(), width * 4, timestamp - origin, 10000000 / fps))) return false;
    }
    if (!sink.frameCount() || FAILED(sink.finalize())) return false;
    reader.Reset();
    if (audio && !importAudioTrack(sourcePath, br::joinUtf8Path(outputDir, "audio.m4a").c_str())) return false;
    return br::syncTakeSidecarsFromDisk(outputDir);
}

int composeTakeFiles(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
) {
    if (!screenPath || !screenPath[0] || !exportPath || !exportPath[0]) {
        br::setLastError("compose take paths are empty");
        return 1;
    }
    br::setLastError("");
    br::ensureCom();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed for compose take", hr);
        return 1;
    }

    Microsoft::WRL::ComPtr<IMFSourceReader> screen;
    UINT screenW = 0;
    UINT screenH = 0;
    hr = openRGBReader(br::utf8ToWide(screenPath), &screen, screenW, screenH);
    if (FAILED(hr)) {
        return 1;
    }

    Microsoft::WRL::ComPtr<IMFSourceReader> camera;
    UINT camW = 0;
    UINT camH = 0;
    bool hasCamera = cameraPath && cameraPath[0];
    if (hasCamera) {
        hr = openRGBReader(br::utf8ToWide(cameraPath), &camera, camW, camH);
        if (FAILED(hr) || !camera) {
            hasCamera = false;
            camera.Reset();
            hr = S_OK;
        }
    }

    VideoSink sink;
    const std::string takeDir = parentUtf8(screenPath);
    const std::string mic = br::joinUtf8Path(takeDir, "audio.m4a");
    const std::string systemAudio = br::joinUtf8Path(takeDir, "system-audio.m4a");
    const bool wantAudio = br::fileExistsUtf8(mic.c_str()) || br::fileExistsUtf8(systemAudio.c_str());
    std::vector<br_kept_range> ranges;
    br::readKeptRangesHNS(takeDir.c_str(), ranges);
    hr = sink.open(br::utf8ToWide(exportPath), screenW, screenH, 30, wantAudio);
    if (FAILED(hr) && wantAudio) {
        br::setLastError("AAC mux failed; export is video-only", hr);
        hr = sink.open(br::utf8ToWide(exportPath), screenW, screenH, 30, false);
    }
    if (FAILED(hr)) {
        return 1;
    }

    std::vector<std::int16_t> mixed;
    if (sink.hasAudio()) {
        loadMixedTakePcm(mic.c_str(), systemAudio.c_str(), ranges, mixed);
        if (mixed.empty()) {
            br::setLastError("audio.m4a did not decode; export is video-only");
        }
    }
    size_t pcmOffset = 0;
    const UINT32 pcmPerFrame = 48000 / 30;

    const UINT pipW = (std::max)(2u, static_cast<UINT>(cameraWidth * screenW) & ~1u);
    const UINT pipH = (std::max)(2u, static_cast<UINT>(cameraHeight * screenH) & ~1u);
    const UINT pipX = static_cast<UINT>((std::min)(1.0, (std::max)(0.0, cameraX)) * screenW);
    const UINT pipY = static_cast<UINT>((std::min)(1.0, (std::max)(0.0, cameraY)) * screenH);
    GpuComposer gpu;
    bool useGpu = SUCCEEDED(gpu.init(
        screenW,
        screenH,
        hasCamera ? camW : 2u,
        hasCamera ? camH : 2u
    ));
    const std::int64_t duration = 10'000'000 / 30;
    std::vector<std::uint8_t> screenBGRA;
    std::vector<std::uint8_t> cameraBGRA;
    std::vector<std::uint8_t> composed;
    std::int64_t outTime = 0;
    auto consumeCamera = [&] {
        if (!hasCamera) {
            return;
        }
        LONGLONG camTime = 0;
        bool camEnded = false;
        const HRESULT camHr = readBGRA(camera.Get(), camW, camH, cameraBGRA, camTime, camEnded);
        if (FAILED(camHr) && !camEnded && cameraBGRA.empty()) {
            cameraBGRA.assign(static_cast<size_t>(camW) * camH * 4, 0);
        }
    };
    auto composeFrame = [&] {
        const std::uint8_t* camPixels = hasCamera && !cameraBGRA.empty() ? cameraBGRA.data() : nullptr;
        if (useGpu) {
            const HRESULT gpuHr = gpu.compose(
                screenBGRA.data(),
                camPixels,
                static_cast<float>(cameraX),
                static_cast<float>(cameraY),
                static_cast<float>(cameraWidth),
                static_cast<float>(cameraHeight),
                composed
            );
            if (SUCCEEDED(gpuHr)) {
                return;
            }
            useGpu = false;
        }
        composed.assign(static_cast<size_t>(screenW) * screenH * 4, 0);
        cpuCompose(
            screenBGRA.data(),
            screenW,
            screenH,
            camPixels,
            camW,
            camH,
            composed.data(),
            pipX,
            pipY,
            pipW,
            pipH
        );
    };
    for (;;) {
        LONGLONG timestamp = 0;
        bool ended = false;
        hr = readBGRA(screen.Get(), screenW, screenH, screenBGRA, timestamp, ended);
        if (ended || FAILED(hr)) {
            break;
        }
        consumeCamera();
        if (!timestampKept(timestamp, ranges)) {
            continue;
        }
        composeFrame();
        const HRESULT writeHr = sink.writeBGRA(composed.data(), screenW * 4, outTime, duration);
        if (FAILED(writeHr)) {
            br::setLastError("H.264 compose write failed", writeHr);
            return 1;
        }
        writePcmAt(sink, mixed, pcmOffset, pcmPerFrame, outTime);
        outTime += duration;
    }
    if (sink.hasAudio() && pcmOffset < mixed.size()) {
        const UINT32 left = static_cast<UINT32>((mixed.size() - pcmOffset) / 2);
        writePcmAt(sink, mixed, pcmOffset, left, outTime);
    }
    return FAILED(sink.finalize()) ? 1 : 0;
}

int composeTakeFilesStyled(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    const br_scene_style* style
) {
    return composeTakeFilesStyledCaptioned(screenPath, cameraPath, exportPath, style, nullptr);
}

int composeTakeFilesStyledCaptioned(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    const br_scene_style* style,
    const br_caption_burn_options* captions,
    const StudioExportRecipe& recipe,
    std::int64_t* framesWritten
) {
    if (!style) {
        return composeTakeFiles(screenPath, cameraPath, exportPath, 0.68, 0.64, 0.28, 0.31);
    }
    if (!exportPath || !exportPath[0] || ((!screenPath || !screenPath[0]) && (!cameraPath || !cameraPath[0]))) {
        br::setLastError("compose styled take paths are empty");
        return 1;
    }
    br::setLastError("");
    br::ensureCom();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed for styled compose", hr);
        return 1;
    }

    Microsoft::WRL::ComPtr<IMFSourceReader> screen;
    UINT screenW = 0;
    UINT screenH = 0;
    bool hasScreen = screenPath && screenPath[0] && br::fileExistsUtf8(screenPath);
    if (hasScreen) {
        hr = openRGBReader(br::utf8ToWide(screenPath), &screen, screenW, screenH);
        if (FAILED(hr) || !screen) {
            hasScreen = false;
            screen.Reset();
        }
    }

    Microsoft::WRL::ComPtr<IMFSourceReader> camera;
    UINT camW = 0;
    UINT camH = 0;
    bool hasCamera = cameraPath && cameraPath[0] && br::fileExistsUtf8(cameraPath);
    if (hasCamera) {
        hr = openRGBReader(br::utf8ToWide(cameraPath), &camera, camW, camH);
        if (FAILED(hr) || !camera) {
            hasCamera = false;
            camera.Reset();
        }
    }
    if (!hasScreen && !hasCamera) {
        br::setLastError("no readable screen.mp4 or camera.mp4 for styled compose");
        return 1;
    }

    const UINT outW = style->canvas_width >= 2
        ? (static_cast<UINT>(style->canvas_width) & ~1u)
        : (hasScreen ? screenW : camW);
    const UINT outH = style->canvas_height >= 2
        ? (static_cast<UINT>(style->canvas_height) & ~1u)
        : (hasScreen ? screenH : camH);

    VideoSink sink;
    const std::string takeDir = parentUtf8(hasScreen ? screenPath : cameraPath);
    const std::string mic = recipe.processedMicrophone.empty()
        ? br::joinUtf8Path(takeDir, "audio.m4a") : recipe.processedMicrophone;
    if (!recipe.processedMicrophone.empty() && !br::fileExistsUtf8(mic.c_str())) {
        br::setLastError("The processed voice file is unavailable.");
        return 1;
    }
    const std::string systemAudio = br::joinUtf8Path(takeDir, "system-audio.m4a");
    MusicTrack music;
    const bool wantMusic = recipe.musicVolume > 0 && !recipe.musicPath.empty();
    if (wantMusic) {
        if (!music.open(std::filesystem::path(br::utf8ToWide(recipe.musicPath.c_str())))) {
            br::setLastError("Could not read the music track");
            return 1;
        }
        const int64_t length = std::llround(recipe.editedDuration * 48000.);
        music.setDucking(recipe.musicDucking);
        music.seek(0, length, length);
    }
    const bool wantAudio = wantMusic || (recipe.microphoneVolume > 0 && br::fileExistsUtf8(mic.c_str())) ||
                           (recipe.systemVolume > 0 && br::fileExistsUtf8(systemAudio.c_str()));
    std::vector<br_kept_range> ranges;
    br::readKeptRangesHNS(takeDir.c_str(), ranges);
    if (recipe.titles.empty() && !(hasScreen && style->screen_enabled) && !(hasCamera && style->camera_enabled)) {
        br::setLastError("No visible video track can be decoded");
        return 1;
    }
    const int fps = recipe.fps == 24 || recipe.fps == 60 ? recipe.fps : 30;
    const bool direct = recipe.portableEncoder();
    const bool remux = direct || recipe.outputFormat != "mp4" ||
        (wantAudio && (recipe.audioBitrate != 192000 || recipe.speedTenths != 10));
    if (!direct) {
        hr = sink.open(br::utf8ToWide(exportPath), outW, outH, fps, wantAudio && !remux, recipe.videoBitrate);
        if (FAILED(hr)) return 1;
    }

    std::vector<std::int16_t> mixed;
    if (wantAudio) {
        loadMixedTakePcm(mic.c_str(), systemAudio.c_str(), ranges, mixed, recipe);
    }
    size_t pcmOffset = 0;
    if (wantAudio && mixed.empty() && !wantMusic) {
        br::setLastError("Could not decode audio for this edit");
        return 1;
    }
    const UINT32 pcmPerFrame = 48000 / fps;
    std::vector<std::int16_t> frameSamples(pcmPerFrame * 2);
    auto nextAudio = [&]() {
        const size_t count = (std::min)(frameSamples.size(), mixed.size() - pcmOffset);
        std::copy_n(mixed.begin() + pcmOffset, count, frameSamples.begin());
        std::fill(frameSamples.begin() + count, frameSamples.end(), 0);
        pcmOffset += count;
        return !wantMusic || music.read(frameSamples.data(), pcmPerFrame, recipe.musicVolume) >= 0;
    };
    auto writeAudio = [&](std::int64_t time) -> HRESULT {
        if (remux || !wantAudio) return S_OK;
        if (!nextAudio()) return E_FAIL;
        return sink.writePCM16(frameSamples.data(), pcmPerFrame, time);
    };

    GpuComposer gpu;
    bool useGpu = SUCCEEDED(gpu.init(
        outW,
        outH,
        hasScreen ? screenW : 2u,
        hasScreen ? screenH : 2u,
        hasCamera ? camW : 2u,
        hasCamera ? camH : 2u
    ));

    br_scene_style activeStyle = *style;
    activeStyle.canvas_width = static_cast<int>(outW);
    activeStyle.canvas_height = static_cast<int>(outH);

    if (!useGpu) {
        br::setLastError("Could not initialize the video renderer");
        return 1;
    }
    CaptionOverlay captionOverlay;
    std::vector<BurnCaptionCue> captionCues;
    const bool burnCaptions = captions && captions->enabled != 0 && captions->srt_path && captions->srt_path[0];
    if (burnCaptions) {
        captionCues = parseSrtFile(captions->srt_path);
    }
    const int capStyle = burnCaptions ? captions->style : 0;
    const int capSize = burnCaptions ? captions->size : 1;
    const int capPos = burnCaptions ? captions->position : 0;

    std::vector<std::uint8_t> screenBGRA;
    std::vector<std::uint8_t> cameraBGRA;
    std::vector<std::uint8_t> composed;
    std::int64_t frame = 0;
    ProtectedFrame protectedScreen, protectedCamera;
    CameraAngles angles;
    angles.locate(cameraPath);
    int lastProgress = -1;
    size_t rangeIndex = 0;
    std::int64_t keptBefore = 0;
    LONGLONG primaryTime = -1;
    LONGLONG cameraTime = -1;
    bool cameraEnded = false;
    bool primaryEnded = false;
    auto readUntil = [](IMFSourceReader* reader, UINT w, UINT h, std::vector<std::uint8_t>& pixels,
                        LONGLONG& time, LONGLONG target, bool& ended) {
        while (!ended && (time < 0 || time < target)) {
            const HRESULT result = readBGRA(reader, w, h, pixels, time, ended);
            if (FAILED(result)) return false;
        }
        return true;
    };
    auto writeFrames = [&](HANDLE pipe) -> int {
        for (;;) {
            const auto outTime = frame * 10'000'000 / fps;
            const auto duration = (frame + 1) * 10'000'000 / fps - outTime;
            const auto editedTime = frame * 1'000'000 * recipe.speedTenths / fps;
            if (recipe.editedDuration > 0 && editedTime >= std::llround(recipe.editedDuration * 10000000)) break;
            LONGLONG target = editedTime;
            if (!ranges.empty()) {
                while (rangeIndex < ranges.size()) {
                    const auto& range = ranges[rangeIndex];
                    const auto length = range.take_end_hns - range.take_start_hns;
                    if (editedTime < keptBefore + length) {
                        target = range.take_start_hns + editedTime - keptBefore;
                        break;
                    }
                    keptBefore += length;
                    ++rangeIndex;
                }
                if (rangeIndex == ranges.size()) break;
            }
            const LONGLONG sampleTime = (std::max)(0LL, target - 10'000LL);
            if (!readUntil(hasScreen ? screen.Get() : camera.Get(), hasScreen ? screenW : camW,
                           hasScreen ? screenH : camH, hasScreen ? screenBGRA : cameraBGRA,
                           primaryTime, sampleTime, primaryEnded)) {
                br::setLastError("Video decode failed during export");
                return 1;
            }
            if (primaryEnded) break;
            if (hasScreen && hasCamera && !readUntil(camera.Get(), camW, camH, cameraBGRA,
                                                    cameraTime, sampleTime, cameraEnded)) {
                br::setLastError("Camera decode failed during export");
                return 1;
            }
            activeStyle = desktopStyleAt(*style, recipe, target / 10000000.0);
            activeStyle.background_frame = desktop_background::frame(editedTime / 10000000.0);
            if (recipe.progress && recipe.editedDuration > 0) {
                const int percent = (std::min)(99, static_cast<int>(editedTime / (100000.0 * recipe.editedDuration)));
                if (percent > lastProgress) {
                    recipe.progress(percent);
                    lastProgress = percent;
                }
            }
            const auto* cue = activeCaptionAt(captionCues, editedTime);
            const double seconds = target / 10000000.0;
            const auto* screen = protectedScreen.render(screenBGRA, screenW, screenH, recipe, seconds, MaskTarget::screen);
            const CameraFrameView main{protectedCamera.render(cameraBGRA, camW, camH, recipe, seconds, MaskTarget::camera), camW, camH};
            const auto primary = activeStyle.camera_enabled ?
                angles.image(activeStyle.camera_angle, main, recipe, seconds) : main;
            const auto second = activeStyle.second_camera_enabled ?
                angles.image(activeStyle.second_camera_angle, main, recipe, seconds) : CameraFrameView{};
            if ((activeStyle.camera_enabled && activeStyle.camera_angle > 1 && !primary.pixels)
                || (activeStyle.second_camera_enabled && !second.pixels)) {
                br::setLastError("Could not read the selected camera angle. Restore the recording or choose another angle.");
                return 1;
            }
            if (primary.pixels && !gpu.matches(outW, outH, hasScreen ? screenW : 2u,
                                               hasScreen ? screenH : 2u, primary.width, primary.height)) {
                hr = gpu.init(outW, outH, hasScreen ? screenW : 2u, hasScreen ? screenH : 2u, primary.width, primary.height);
                if (FAILED(hr)) {
                    br::setLastError("Could not load the next camera angle", hr);
                    return 1;
                }
            }
            hr = gpu.composeStyled(screen, primary.pixels, activeStyle, true, composed, cue, capStyle, capSize, capPos, second);
            if (FAILED(hr)) {
                br::setLastError("Video composition failed", hr);
                return 1;
            }
            blendTitles(composed.data(), outW, outH, seconds, recipe.titles);
            if (!captionOverlay.render(composed.data(), outW, outH, seconds, recipe.captions)) {
                br::setLastError("Could not read the rendered captions");
                return 1;
            }
            applyPrivacyMasks(composed.data(), outW, outH, recipe, seconds);
            if (pipe) {
                if (!desktop_muxer::send(pipe, composed.data(), static_cast<DWORD>(outW * outH * 4))) return 1;
            } else if (FAILED(sink.writeBGRA(composed.data(), outW * 4, outTime, duration))
                       || FAILED(writeAudio(outTime))) {
                br::setLastError("Could not write H.264/AAC output");
                return 1;
            }
            ++frame;
        }
        return 0;
    };
    if (direct) {
        if (!desktop_muxer::encode(br::utf8ToWide(exportPath), recipe, outW, outH,
                                   [&](HANDLE pipe) { return writeFrames(pipe) == 0; })) {
            br::setLastError("Could not encode the video. Check free space and the BlitzRecorder installation.");
            return 1;
        }
    } else if (writeFrames(nullptr) != 0) {
        return 1;
    }
    if (!frame || (!direct && FAILED(sink.finalize()))) {
        br::setLastError("No exportable frames or MP4 finalization failed");
        return 1;
    }
    if (remux) {
        const auto stream = [&](HANDLE pipe) {
            const auto audioFrames = (frame * recipe.speedTenths + 9) / 10;
            for (std::int64_t index = 0; index < audioFrames; ++index) {
                if (!nextAudio() || !desktop_muxer::send(pipe, frameSamples.data(),
                    static_cast<DWORD>(frameSamples.size() * sizeof(std::int16_t)))) return false;
            }
            return true;
        };
        if (!desktop_muxer::finish(br::utf8ToWide(exportPath), recipe, wantAudio, static_cast<double>(frame) / fps, stream)) {
            br::setLastError("Could not write the chosen video format. Check free space and the BlitzRecorder installation.");
            return 1;
        }
    }
    if (framesWritten) *framesWritten = frame;
    return 0;
}

int composeStyledBGRA(
    const unsigned char* screen,
    unsigned screenW,
    unsigned screenH,
    const unsigned char* camera,
    unsigned camW,
    unsigned camH,
    const br_scene_style* style,
    unsigned char* dest,
    unsigned destBytes,
    unsigned* outW,
    unsigned* outH,
    CameraFrameView second
) {
    if (!style || !dest || (!screen && !camera)) {
        return 1;
    }
    const UINT canvasW = style->canvas_width >= 2
        ? (static_cast<UINT>(style->canvas_width) & ~1u)
        : (screen ? screenW : camW);
    const UINT canvasH = style->canvas_height >= 2
        ? (static_cast<UINT>(style->canvas_height) & ~1u)
        : (screen ? screenH : camH);
    if (outW) *outW = canvasW;
    if (outH) *outH = canvasH;
    const size_t needed = static_cast<size_t>(canvasW) * canvasH * 4;
    if (destBytes < needed) {
        return 1;
    }
    const UINT safeScrW = screen && screenW >= 2 ? screenW : 2u;
    const UINT safeScrH = screen && screenH >= 2 ? screenH : 2u;
    const UINT safeCamW = camera && camW >= 2 ? camW : 2u;
    const UINT safeCamH = camera && camH >= 2 ? camH : 2u;

    std::lock_guard<std::mutex> lock(gSharedComposerMu);
    if (!gSharedComposer.matches(canvasW, canvasH, safeScrW, safeScrH, safeCamW, safeCamH)) {
        if (FAILED(gSharedComposer.init(canvasW, canvasH, safeScrW, safeScrH, safeCamW, safeCamH))) {
            if (screen && style->camera_headroom == 0 && canvasW == screenW && canvasH == screenH) {
                cpuComposeNormalized(
                    screen,
                    screenW,
                    screenH,
                    camera,
                    camW,
                    camH,
                    dest,
                    style->camera_x,
                    style->camera_y,
                    style->camera_w,
                    style->camera_h
                );
                return 0;
            }
            return 1;
        }
    }
    std::vector<std::uint8_t> composed;
    if (SUCCEEDED(gSharedComposer.composeStyled(screen, camera, *style, true, composed, nullptr, 0, 1, 0, second))
        && composed.size() >= needed) {
        std::memcpy(dest, composed.data(), needed);
        return 0;
    }
    return 1;
}

int composePipBGRA(
    const unsigned char* screen,
    unsigned screenW,
    unsigned screenH,
    const unsigned char* camera,
    unsigned camW,
    unsigned camH,
    unsigned char* dest,
    unsigned destBytes,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
) {
    if (!screen || !dest || screenW < 2 || screenH < 2) {
        return 1;
    }
    const size_t needed = static_cast<size_t>(screenW) * screenH * 4;
    if (destBytes < needed) {
        return 1;
    }
    if (!camera || camW < 2 || camH < 2) {
        std::memcpy(dest, screen, needed);
        return 0;
    }
    std::lock_guard<std::mutex> lock(gSharedComposerMu);
    if (!gSharedComposer.matches(screenW, screenH, camW, camH)) {
        if (FAILED(gSharedComposer.init(screenW, screenH, camW, camH))) {
            cpuComposeNormalized(
                screen,
                screenW,
                screenH,
                camera,
                camW,
                camH,
                dest,
                cameraX,
                cameraY,
                cameraWidth,
                cameraHeight
            );
            return 0;
        }
    }
    std::vector<std::uint8_t> composed;
    if (SUCCEEDED(gSharedComposer.compose(
            screen,
            camera,
            static_cast<float>(cameraX),
            static_cast<float>(cameraY),
            static_cast<float>(cameraWidth),
            static_cast<float>(cameraHeight),
            composed
        ))
        && composed.size() >= needed) {
        std::memcpy(dest, composed.data(), needed);
        return 0;
    }
    cpuComposeNormalized(
        screen,
        screenW,
        screenH,
        camera,
        camW,
        camH,
        dest,
        cameraX,
        cameraY,
        cameraWidth,
        cameraHeight
    );
    return 0;
}

#else
[[maybe_unused]] static int br_windows_capture_tu_compose = 0;
#endif
