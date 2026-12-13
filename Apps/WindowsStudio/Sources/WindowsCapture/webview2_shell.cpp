#if defined(_WIN32)

#include "webview2_shell.h"
#include "desktop_background.h"
#include "desktop_color.h"
#include "desktop_speech.h"
#include "recording_recovery.h"

#include "capture_common.h"
#include "../../../Desktop/Native/live_capture.h"
#include "compose_export.h"
#include "monitor_list.h"
#include "mf_player.h"
#include "desktop_muxer.h"
#include "mf_camera.h"
#include "voice_files.h"
#include "capture_session.h"
#include "wasapi_capture.h"
#include "studio_dialogs.h"
#include "wgc_capturer.h"
#include "windows_capture.h"

#include <windows.h>
#if defined(_M_X64)
#include <intrin.h>
#endif
#include <dwmapi.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wincodec.h>
#include <wincrypt.h>
#pragma comment(lib, "crypt32.lib")
#include <wrl.h>

#if defined(BR_HAS_WEBVIEW2) && BR_HAS_WEBVIEW2
#include <WebView2.h>
#include "winrt_compat.h"
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Data.Json.h>
#endif

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <cmath>
#include <thread>
#include <vector>

namespace {

#if defined(BR_HAS_WEBVIEW2) && BR_HAS_WEBVIEW2

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

constexpr UINT_PTR kFrameTimerId = 101;
constexpr UINT kFrameIntervalMs = 33;
constexpr int kHotkeyRecordId = 9001;
constexpr int kHotkeyControlsId = 9002;
constexpr UINT kWmExportProgress = WM_APP + 41;
constexpr UINT kWmExportDone = WM_APP + 42;
constexpr UINT kWmTranscribeDone = WM_APP + 43;
constexpr UINT kWmImportDone = WM_APP + 44;
constexpr UINT kWmHostingDone = WM_APP + 45;
constexpr UINT kWmMediaDone = WM_APP + 46;
constexpr UINT kWmRestoreEditor = WM_APP + 47;
constexpr size_t kMaxFrameBytes = 7680ull * 4320ull * 4ull;

using CreateCoreWebView2EnvironmentWithOptionsFn = HRESULT(STDAPICALLTYPE*)(
    PCWSTR browserExecutableFolder,
    PCWSTR userDataFolder,
    ICoreWebView2EnvironmentOptions* environmentOptions,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler* environmentCreatedHandler
);

struct ExportResult {
    std::string requestId;
    bool ok = false;
    std::string outputPath;
    std::string encoder;
    unsigned width = 0;
    unsigned height = 0;
    unsigned fps = 0;
    int videoBitrate = 0;
    double duration = 0;
    std::string error;
};

struct TranscribeResult {
    std::string requestId;
    std::string replyJson;
};

struct WebViewStudioState {
    std::string outputRoot;
    std::string exportFolder;
    std::wstring uiSource;
    int monitor = 0;
    br_prepare_take_fn prepare = nullptr;
    void* ctx = nullptr;
    HWND hwnd = nullptr;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2> webview;
    ComPtr<IWICImagingFactory> wicFactory;
    std::vector<br::CaptureTarget> targets;
    bool smoke = false;
    bool agentRender = false;
    DWORD captureTestPid = 0;
    bool importing = false;
    bool hosting = false;
    bool globalShortcut = false;
    bool floatingControls = false;
    bool compact = false;
    LONG_PTR windowStyle = 0;
    WINDOWPLACEMENT savedPlacement{};
    RECT editorBounds{};
    bool recording = false;
    bool previewActive = false;
    bool monitorRecording = false;
    ULONGLONG nextMonitorFrame = 0;
    ULONGLONG previewDeadline = 0;
    ULONGLONG previewSince = 0;
    bool playbackOpen = false;
    bool playing = false;
    bool playbackEnded = false;
    double lastFrameTime = 0;
    std::string lastTake;
    std::string activeTakeDir;
    std::string activeScreenPath;
    std::string activeCameraPath;
    std::string activeMicPath;
    std::shared_ptr<VoiceFiles> voice;
    std::string currentVoice;
    std::string activeSysPath;
    br_scene_style style{};
    StudioExportRecipe recipe;
    std::shared_ptr<const PointerTrack> pointer;
    std::vector<unsigned char> frameBuf;
    std::atomic<bool> exporting{false};
    std::mutex exportMu;
    ExportResult lastExport;
    std::atomic<bool> transcribing{false};
    std::mutex transcribeMu;
    TranscribeResult lastTranscribe;
};

WebViewStudioState gWv;

void resizeWebView();
void traceStudioCheck(const std::string& stage);

void restoreRecordingWindow() {
    auto hwnd = gWv.hwnd;
    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    if (!gWv.compact) return;
    gWv.compact = false;
    SetWindowLongPtrW(hwnd, GWL_STYLE, gWv.windowStyle);
    const auto& bounds = gWv.editorBounds;
    SetWindowPos(hwnd, HWND_NOTOPMOST, bounds.left, bounds.top, bounds.right - bounds.left, bounds.bottom - bounds.top,
                 SWP_FRAMECHANGED | SWP_SHOWWINDOW | SWP_NOACTIVATE);
    if (gWv.savedPlacement.showCmd == SW_SHOWMAXIMIZED) SetWindowPlacement(hwnd, &gWv.savedPlacement);
    resizeWebView();
    PostMessageW(hwnd, kWmRestoreEditor, 0, 0);
}

bool floatRecordingWindow(const std::string& mode) {
    const bool large = mode != "discreet" && mode != "smallPrompt";
    auto hwnd = gWv.hwnd;
    MONITORINFO area{};
    area.cbSize = sizeof(area);
    if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &area)) return false;
    const auto& work = area.rcWork;
    const auto dpi = GetDpiForWindow(hwnd);
    const int width = MulDiv(large ? 386 : 352, dpi, 96);
    const int height = MulDiv(mode == "notes" ? 472 : mode == "windows" ? 330 :
        mode == "largePrompt" ? 175 : mode == "smallPrompt" ? 97 : large ? 128 : 50, dpi, 96);
    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    LONG x = (work.left + work.right - width) / 2;
    LONG y = work.bottom - height - MulDiv(40, dpi, 96);
    if (gWv.compact) {
        RECT current{};
        GetWindowRect(hwnd, &current);
        x = (current.left + current.right - width) / 2;
        y = current.bottom - height;
    } else {
        gWv.savedPlacement.length = sizeof(WINDOWPLACEMENT);
        if (!GetWindowPlacement(hwnd, &gWv.savedPlacement)) return false;
        if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
        if (!GetWindowRect(hwnd, &gWv.editorBounds)) return false;
        gWv.windowStyle = GetWindowLongPtrW(hwnd, GWL_STYLE);
        gWv.compact = true;
        SetWindowLongPtrW(hwnd, GWL_STYLE, (gWv.windowStyle & ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW)) | WS_POPUP);
    }
    x = (std::max)(work.left, (std::min)(work.right - width, x));
    y = (std::max)(work.top, (std::min)(work.bottom - height, y));
    if (!SetWindowPos(hwnd, HWND_TOPMOST, x, y, width, height, SWP_FRAMECHANGED | SWP_NOACTIVATE | SWP_SHOWWINDOW)) {
        restoreRecordingWindow();
        return false;
    }
    resizeWebView();
    if (gWv.controller) gWv.controller->NotifyParentWindowPositionChanged();
    return true;
}

void traceStudioCheck(const std::string& stage) {
    if (!gWv.smoke) return;
    std::ofstream(std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / L"studio-check.txt", std::ios::app)
        << stage << " [" << GetTickCount64() << "]\n";
}

br_scene_style defaultStudioStyle() {
    br_scene_style s{};
    s.canvas_width = 1920;
    s.canvas_height = 1080;
    s.background_style = 1;  // obsidian
    s.screen_enabled = 1;
    s.camera_enabled = 1;
    s.camera_shape = 0;
    s.shadow_enabled = 1;
    s.screen_x = 0.04;
    s.screen_y = 0.04;
    s.screen_w = 0.92;
    s.screen_h = 0.92;
    s.camera_x = 0.69;
    s.camera_y = 0.63;
    s.camera_w = 0.25;
    s.camera_h = 0.29;
    s.screen_corner_radius = 18.0;
    s.camera_corner_radius = 18.0;
    s.zoom_scale = 1.0;
    s.zoom_center_x = 0.5;
    s.zoom_center_y = 0.5;
    s.cam_exposure = 0.0;
    s.cam_contrast = 0.0;
    s.cam_saturation = 0.0;
    s.cam_warmth = 0.0;
    return s;
}

std::string jsonEscape(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 8);
    for (unsigned char ch : input) {
        switch (ch) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (ch < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", ch);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(ch));
                }
        }
    }
    return out;
}

std::string extractJsonStringField(const std::string& json, const char* key) {
    std::string needle = std::string("\"") + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return {};
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    if (pos >= json.size() || json[pos] != '"') return {};
    ++pos;
    std::string value;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '\\' && pos < json.size()) {
            char next = json[pos++];
            if (next == 'n') value.push_back('\n');
            else if (next == 'r') value.push_back('\r');
            else if (next == 't') value.push_back('\t');
            else value.push_back(next);
            continue;
        }
        if (c == '"') break;
        value.push_back(c);
    }
    return value;
}

double extractJsonDoubleField(const std::string& json, const char* key, double fallback) {
    std::string needle = std::string("\"") + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return fallback;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    char* end = nullptr;
    const double val = std::strtod(json.c_str() + pos, &end);
    if (end == json.c_str() + pos) return fallback;
    return val;
}

bool extractJsonBoolField(const std::string& json, const char* key, bool fallback) {
    std::string needle = std::string("\"") + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return fallback;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    if (json.compare(pos, 4, "true") == 0) return true;
    if (json.compare(pos, 5, "false") == 0) return false;
    return fallback;
}

using winrt::Windows::Data::Json::JsonObject;

br_scene_style readStyle(const JsonObject& item, const br_scene_style& defaults) {
    auto s = defaults;
    s.canvas_width = static_cast<int>(item.GetNamedNumber(L"canvasWidth", s.canvas_width));
    s.canvas_height = static_cast<int>(item.GetNamedNumber(L"canvasHeight", s.canvas_height));
    s.background_style = static_cast<int>(item.GetNamedNumber(L"backgroundStyle", s.background_style));
    const auto image = item.GetNamedString(L"backgroundImage", L"");
    if (!image.empty()) {
        s.background_style = desktop_background::library.insert({br::utf8ToWide(winrt::to_string(image)),
            item.GetNamedNumber(L"backgroundBlur", 0)});
    }
    s.screen_enabled = item.GetNamedBoolean(L"screenEnabled", s.screen_enabled != 0);
    s.camera_enabled = item.GetNamedBoolean(L"cameraEnabled", s.camera_enabled != 0);
    s.camera_shape = static_cast<int>(item.GetNamedNumber(L"cameraShape", 0));
    s.camera_headroom = item.GetNamedNumber(L"cameraHeadroom", 0);
    s.screen_x = item.GetNamedNumber(L"screenX", s.screen_x);
    s.screen_y = item.GetNamedNumber(L"screenY", s.screen_y);
    s.screen_w = item.GetNamedNumber(L"screenW", s.screen_w);
    s.screen_h = item.GetNamedNumber(L"screenH", s.screen_h);
    s.camera_x = item.GetNamedNumber(L"cameraX", s.camera_x);
    s.camera_y = item.GetNamedNumber(L"cameraY", s.camera_y);
    s.camera_w = item.GetNamedNumber(L"cameraW", s.camera_w);
    s.camera_h = item.GetNamedNumber(L"cameraH", s.camera_h);
    s.screen_corner_radius = item.GetNamedNumber(L"screenCornerRadius", s.screen_corner_radius);
    s.camera_corner_radius = item.GetNamedNumber(L"cameraCornerRadius", s.camera_corner_radius);
    s.zoom_scale = item.GetNamedNumber(L"zoomScale", 1.0);
    s.zoom_center_x = item.GetNamedNumber(L"zoomCenterX", 0.5);
    s.zoom_center_y = item.GetNamedNumber(L"zoomCenterY", 0.5);
    s.cam_exposure = item.GetNamedNumber(L"camExposure", 0.0);
    s.cam_contrast = item.GetNamedNumber(L"camContrast", 0.0);
    s.cam_saturation = item.GetNamedNumber(L"camSaturation", 0.0);
    s.cam_warmth = item.GetNamedNumber(L"camWarmth", 0.0);
    s.resolved_layers = 1;
    if (item.HasKey(L"layerOrder")) {
        const auto layers = item.GetNamedArray(L"layerOrder");
        s.camera_behind = layers.Size() >= 2 && layers.GetStringAt(0) == L"camera";
    }
    s.screen_shadow = item.GetNamedBoolean(L"screenShadowEnabled", false);
    s.camera_shadow = item.GetNamedBoolean(L"cameraShadowEnabled", false);
    s.screen_opacity = item.GetNamedNumber(L"screenOpacity", 1.0);
    s.camera_opacity = item.GetNamedNumber(L"cameraOpacity", 1.0);
    auto uv = [&](const wchar_t* key, double* target) {
        if (!item.HasKey(key)) return;
        const auto rect = item.GetNamedObject(key);
        target[0] = rect.GetNamedNumber(L"x");
        target[1] = rect.GetNamedNumber(L"y");
        target[2] = rect.GetNamedNumber(L"width");
        target[3] = rect.GetNamedNumber(L"height");
    };
    uv(L"screenUV", s.screen_uv);
    uv(L"cameraUV", s.camera_uv);
    s.camera_look = desktop_color::registerLook(std::wstring(item.GetNamedString(L"cameraLook", L"").c_str()));
    s.second_camera_look = desktop_color::registerLook(std::wstring(item.GetNamedString(L"secondCameraLook", L"").c_str()));
    s.camera_angle = static_cast<int>(item.GetNamedNumber(L"cameraAngle", 1));
    s.second_camera_angle = static_cast<int>(item.GetNamedNumber(L"secondCameraAngle", 2));
    s.second_camera_enabled = item.GetNamedBoolean(L"secondCameraEnabled", false);
    s.second_camera_shadow = item.GetNamedBoolean(L"secondCameraShadowEnabled", false);
    s.second_camera_radius = item.GetNamedNumber(L"secondCameraCornerRadius", 0);
    s.second_camera_opacity = item.GetNamedNumber(L"secondCameraOpacity", 1);
    s.second_camera_rect[0] = item.GetNamedNumber(L"secondCameraX", 0);
    s.second_camera_rect[1] = item.GetNamedNumber(L"secondCameraY", 0);
    s.second_camera_rect[2] = item.GetNamedNumber(L"secondCameraW", 0);
    s.second_camera_rect[3] = item.GetNamedNumber(L"secondCameraH", 0);
    uv(L"secondCameraUV", s.second_camera_uv);
    return s;
}

std::shared_ptr<PointerTrack> loadPointer(const std::string& directory) {
    auto track = std::make_shared<PointerTrack>();
    const auto path = std::filesystem::path(br::utf8ToWide(directory)) / L"cursor-track.json";
    std::ifstream input(path, std::ios::binary);
    if (!input) return track;
    std::string contents((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
    try {
        const auto root = JsonObject::Parse(winrt::to_hstring(contents));
        const bool canDraw = root.GetNamedNumber(L"version", 1) == 2;
        for (auto value : root.GetNamedArray(L"samples")) {
            auto sample = value.GetObject();
            auto x = sample.GetNamedNumber(L"x"), y = sample.GetNamedNumber(L"y");
            auto t = sample.GetNamedNumber(L"time");
            const bool visible = x >= 0 && x <= 1 && y >= 0 && y <= 1 && sample.GetNamedBoolean(L"visible", true);
            const bool rendered = canDraw && sample.GetNamedBoolean(L"rendered", false);
            const bool clicked = sample.GetNamedBoolean(L"clicked", false);
            if (t < 0 || (!track->samples.empty() && t < track->samples.back().time)) continue;
            track->samples.push_back({t, x, y, visible, rendered, clicked,
                                      static_cast<int>(sample.GetNamedNumber(L"segment", 0))});
            if (visible && clicked) track->clicks.push_back(track->samples.back());
            if (rendered) track->hasPointer = true;
        }
    } catch (const winrt::hresult_error&) {
        return std::make_shared<PointerTrack>();
    }
    return track;
}

bool loadCaptionLayer(const JsonObject& request, const std::string& dir, CaptionLayer& layer) {
    if (!request.HasKey(L"captionLayer")) return true;
    const auto item = request.GetNamedObject(L"captionLayer");
    const auto folder = br::wideToUtf8(item.GetNamedString(L"folder").c_str());
    if (folder.size() != 46 || folder.compare(0, 10, ".captions-") != 0 ||
        folder.find_first_not_of("0123456789ABCDEF-", 10) != std::string::npos) return false;
    layer.folder = br::joinUtf8Path(dir, folder.c_str());
    const auto x = item.GetNamedNumber(L"x");
    const auto y = item.GetNamedNumber(L"y");
    if (x < 0 || x > 8192 || y < 0 || y > 8192) return false;
    layer.x = static_cast<int>(x);
    layer.y = static_cast<int>(y);
    double previous = 0;
    for (const auto& value : item.GetNamedArray(L"spans")) {
        const auto span = value.GetObject();
        const auto start = span.GetNamedNumber(L"start");
        const auto end = span.GetNamedNumber(L"end");
        if (!(previous <= start && start < end && end < 1e8)) return false;
        layer.spans.push_back({start, end});
        previous = end;
    }
    return !layer.spans.empty();
}

bool loadTitles(const JsonObject& request, std::vector<TitleImage>& titles) {
    if (!request.HasKey(L"graphics")) return true;
    const auto graphics = request.GetNamedArray(L"graphics");
    if (!graphics.Size()) return true;
    ComPtr<IWICImagingFactory> factory;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) return false;
    size_t pixelCount = 0;
    for (const auto& value : graphics) {
        const auto item = value.GetObject();
        auto& title = titles.emplace_back();
        title.start = item.GetNamedNumber(L"start");
        title.end = item.GetNamedNumber(L"end");
        title.fade = item.GetNamedNumber(L"fade");
        const auto x = item.GetNamedNumber(L"x");
        const auto y = item.GetNamedNumber(L"y");
        if (!(title.start >= 0 && title.start < title.end && title.fade >= 0 &&
              std::abs(x) <= 8192 && std::abs(y) <= 8192)) return false;
        title.x = static_cast<int>(x);
        title.y = static_cast<int>(y);
        auto data = item.GetNamedString(L"png");
        DWORD size = 0;
        if (!CryptStringToBinaryW(data.c_str(), data.size(), CRYPT_STRING_BASE64, nullptr, &size, nullptr, nullptr) ||
            !size || size > 32 * 1024 * 1024) return false;
        std::vector<BYTE> png(size);
        if (!CryptStringToBinaryW(data.c_str(), data.size(), CRYPT_STRING_BASE64, png.data(), &size, nullptr, nullptr)) return false;
        ComPtr<IWICStream> stream;
        ComPtr<IWICBitmapDecoder> decoder;
        ComPtr<IWICBitmapFrameDecode> frame;
        ComPtr<IWICFormatConverter> convert;
        GUID codec{};
        if (FAILED(factory->CreateStream(&stream)) || FAILED(stream->InitializeFromMemory(png.data(), size)) ||
            FAILED(factory->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) ||
            FAILED(decoder->GetContainerFormat(&codec)) || !IsEqualGUID(codec, GUID_ContainerFormatPng) ||
            FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&title.width, &title.height))) return false;
        if (!title.width || !title.height || title.width > 8192 || title.height > 8192) return false;
        pixelCount += static_cast<size_t>(title.width) * title.height;
        if (pixelCount > 64 * 1024 * 1024) return false;
        const UINT bytes = title.width * title.height * 4;
        title.pixels.resize(bytes);
        if (FAILED(factory->CreateFormatConverter(&convert)) ||
            FAILED(convert->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                                       nullptr, 0, WICBitmapPaletteTypeCustom)) ||
            FAILED(convert->CopyPixels(nullptr, title.width * 4, bytes, title.pixels.data()))) return false;
    }
    return true;
}

StudioExportRecipe readRecipe(const JsonObject& root) {
    StudioExportRecipe recipe;
    recipe.fps = static_cast<int>(root.GetNamedNumber(L"exportFps", 30));
    const auto codec = root.GetNamedString(L"videoCodec", L"h264");
    if (codec == L"prores" || codec == L"hevc") recipe.videoCodec = br::wideToUtf8(codec.c_str());
    recipe.speedTenths = static_cast<int>(std::lround(10 * std::clamp(root.GetNamedNumber(L"exportSpeed", 1), 1.0, 2.0)));
    recipe.videoBitrate = static_cast<int>(std::clamp(root.GetNamedNumber(L"videoBitrate", 8000000), 400000.0,
        recipe.videoCodec == "prores" ? 2100000000.0 : 80000000.0));
    const auto format = root.GetNamedString(L"outputFormat", L"mp4");
    if (format == L"m4v" || format == L"mov") recipe.outputFormat = br::wideToUtf8(format.c_str());
    const auto bitrate = root.GetNamedNumber(L"audioBitrate", 192000);
    if (bitrate == 96000 || bitrate == 256000 || bitrate == 320000) recipe.audioBitrate = static_cast<int>(bitrate);
    recipe.microphoneVolume = root.GetNamedNumber(L"microphoneVolume", 1.0);
    recipe.systemVolume = root.GetNamedNumber(L"systemAudioVolume", 1.0);
    if (root.HasKey(L"audioRegions")) {
        for (auto value : root.GetNamedArray(L"audioRegions")) {
            const auto part = value.GetObject();
            auto& target = part.GetNamedString(L"source") == L"Microphone"
                ? recipe.microphoneRegions : recipe.systemRegions;
            target.push_back({std::llround(part.GetNamedNumber(L"start") * 48000.0),
                              std::llround(part.GetNamedNumber(L"end") * 48000.0),
                              std::clamp(part.GetNamedNumber(L"volume"), 0.0, 1.0)});
        }
    }
    recipe.musicPath = br::wideToUtf8(root.GetNamedString(L"musicPath", L"").c_str());
    if (root.HasKey(L"musicDucking")) {
        for (auto value : root.GetNamedArray(L"musicDucking")) {
            const auto part = value.GetObject();
            const auto start = part.GetNamedNumber(L"start", 0);
            const auto end = part.GetNamedNumber(L"end", 0);
            if (start >= 0 && end > start && (recipe.musicDucking.empty() || start >= recipe.musicDucking.back().end))
                recipe.musicDucking.push_back({start, end});
        }
    }
    recipe.musicVolume = std::clamp(root.GetNamedNumber(L"musicVolume", 0.0), 0.0, 1.0);
    recipe.smartCamera = root.GetNamedBoolean(L"smartCamera", false);
    recipe.editedDuration = root.GetNamedNumber(L"editedDuration", 0);
    recipe.pointer = gWv.pointer;
    if (root.HasKey(L"cursor")) {
        const auto cursor = root.GetNamedObject(L"cursor");
        recipe.showCursor = cursor.GetNamedBoolean(L"visible", true);
        recipe.smoothed = cursor.GetNamedBoolean(L"smoothed", true);
        recipe.emphasize = cursor.GetNamedBoolean(L"emphasizesClicks", true);
        recipe.pointerScale = std::clamp(cursor.GetNamedNumber(L"cursorScale", 1.5), 0.5, 3.0);
        const auto ink = cursor.GetNamedString(L"ink", L"graphite");
        recipe.ink = ink == L"snow" ? 1 : ink == L"mint" ? 2 : 0;
        const auto effect = cursor.GetNamedString(L"effect", L"ring");
        recipe.effect = effect == L"ripple" ? 1 : effect == L"halo" ? 2 : 0;
    }
    if (root.HasKey(L"zoomKeyframes")) {
        for (auto value : root.GetNamedArray(L"zoomKeyframes")) {
            const auto key = value.GetObject();
            const auto position = key.GetNamedObject(L"position");
            recipe.zoomKeys.push_back({key.GetNamedNumber(L"time"), key.GetNamedNumber(L"amount"),
                                       position.GetNamedNumber(L"x"), position.GetNamedNumber(L"y"),
                                       key.GetNamedString(L"easing") == L"linear"});
        }
    }
    for (auto value : root.GetNamedArray(L"zoomEvents")) {
        const auto z = value.GetObject();
        recipe.zoom.push_back({z.GetNamedNumber(L"startTime"), z.GetNamedNumber(L"peakStart"),
                               z.GetNamedNumber(L"peakEnd"), z.GetNamedNumber(L"endTime"),
                               z.GetNamedNumber(L"centerX"), z.GetNamedNumber(L"centerY"),
                               z.GetNamedNumber(L"targetScale")});
    }
    for (auto value : root.GetNamedArray(L"masks")) {
        const auto mask = value.GetObject();
        const auto source = mask.GetNamedString(L"source", L"canvas");
        const auto target = source == L"camera" ? MaskTarget::camera :
                            source == L"screen" ? MaskTarget::screen : MaskTarget::canvas;
        recipe.masks.push_back({mask.GetNamedNumber(L"x"), mask.GetNamedNumber(L"y"),
                                mask.GetNamedNumber(L"width"), mask.GetNamedNumber(L"height"), target,
                                mask.GetNamedNumber(L"start", 0), mask.GetNamedNumber(L"end", 0),
                                mask.GetNamedString(L"style", L"cover") == L"blur"});
    }
    if (root.HasKey(L"segments")) {
        for (auto value : root.GetNamedArray(L"segments")) {
            const auto part = value.GetObject();
            SceneMarker marker{part.GetNamedNumber(L"time"), readStyle(part.GetNamedObject(L"style"), defaultStudioStyle())};
            if (part.HasKey(L"transition")) {
                const auto effect = part.GetNamedObject(L"transition");
                marker.transition.duration = effect.GetNamedNumber(L"duration");
                marker.transition.curve = br::wideToUtf8(effect.GetNamedString(L"curve").c_str());
                marker.transition.from = readStyle(effect.GetNamedObject(L"from"), marker.style);
                marker.transition.to = readStyle(effect.GetNamedObject(L"to"), marker.style);
            }
            recipe.scenes.push_back(std::move(marker));
        }
    }
    return recipe;
}

void postJsonToUi(const std::string& json) {
    if (!gWv.webview) return;
    std::wstring wide = br::utf8TextToWide(json.c_str());
    const HRESULT hr = gWv.webview->PostWebMessageAsJson(wide.c_str());
    if (FAILED(hr)) traceStudioCheck("Send failed " + std::to_string(hr));
}

std::string base64Encode(const unsigned char* data, size_t len) {
    static constexpr char kTable[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve(((len + 2) / 3) * 4);
    size_t i = 0;
    while (i + 3 <= len) {
        const unsigned int v = (static_cast<unsigned int>(data[i]) << 16)
            | (static_cast<unsigned int>(data[i + 1]) << 8)
            | static_cast<unsigned int>(data[i + 2]);
        out.push_back(kTable[(v >> 18) & 0x3F]);
        out.push_back(kTable[(v >> 12) & 0x3F]);
        out.push_back(kTable[(v >> 6) & 0x3F]);
        out.push_back(kTable[v & 0x3F]);
        i += 3;
    }
    if (i < len) {
        const unsigned int b0 = data[i];
        const unsigned int b1 = (i + 1 < len) ? data[i + 1] : 0u;
        const unsigned int v = (b0 << 16) | (b1 << 8);
        out.push_back(kTable[(v >> 18) & 0x3F]);
        out.push_back(kTable[(v >> 12) & 0x3F]);
        out.push_back((i + 1 < len) ? kTable[(v >> 6) & 0x3F] : '=');
        out.push_back('=');
    }
    return out;
}

bool encodeBgraToJpegDataUrl(
    const unsigned char* bgra,
    UINT srcW,
    UINT srcH,
    UINT maxDim,
    std::string& outDataUrl,
    ComPtr<IWICImagingFactory>& factory = gWv.wicFactory
) {
    if (!bgra || srcW < 2 || srcH < 2) return false;
    if (!factory) {
        HRESULT hr = CoCreateInstance(
            CLSID_WICImagingFactory,
            nullptr,
            CLSCTX_INPROC_SERVER,
            IID_PPV_ARGS(&factory)
        );
        if (FAILED(hr) || !factory) return false;
    }

    ComPtr<IWICBitmap> bitmap;
    HRESULT hr = factory->CreateBitmapFromMemory(
        srcW,
        srcH,
        GUID_WICPixelFormat32bppBGRA,
        srcW * 4,
        srcW * srcH * 4,
        const_cast<BYTE*>(bgra),
        &bitmap
    );
    if (FAILED(hr) || !bitmap) return false;

    ComPtr<IWICBitmapSource> source = bitmap;
    UINT dstW = srcW;
    UINT dstH = srcH;
    if (srcW > maxDim || srcH > maxDim) {
        const double scale = (std::min)(
            static_cast<double>(maxDim) / static_cast<double>(srcW),
            static_cast<double>(maxDim) / static_cast<double>(srcH)
        );
        dstW = (std::max)(2u, static_cast<UINT>(srcW * scale) & ~1u);
        dstH = (std::max)(2u, static_cast<UINT>(srcH * scale) & ~1u);
        ComPtr<IWICBitmapScaler> scaler;
        if (SUCCEEDED(factory->CreateBitmapScaler(&scaler)) && scaler) {
            if (SUCCEEDED(scaler->Initialize(
                    bitmap.Get(),
                    dstW,
                    dstH,
                    WICBitmapInterpolationModeLinear))) {
                source = scaler;
            }
        }
    }

    ComPtr<IStream> memStream;
    hr = CreateStreamOnHGlobal(nullptr, TRUE, &memStream);
    if (FAILED(hr) || !memStream) return false;

    ComPtr<IWICBitmapEncoder> encoder;
    hr = factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder);
    if (FAILED(hr) || !encoder) return false;

    hr = encoder->Initialize(memStream.Get(), WICBitmapEncoderNoCache);
    if (FAILED(hr)) return false;

    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IPropertyBag2> props;
    hr = encoder->CreateNewFrame(&frame, &props);
    if (FAILED(hr) || !frame) return false;

    if (props) {
        PROPBAG2 opt{};
        opt.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
        VARIANT val;
        VariantInit(&val);
        val.vt = VT_R4;
        val.fltVal = 0.78f;
        props->Write(1, &opt, &val);
    }

    hr = frame->Initialize(props.Get());
    if (FAILED(hr)) return false;
    hr = frame->SetSize(dstW, dstH);
    if (FAILED(hr)) return false;
    WICPixelFormatGUID fmt = GUID_WICPixelFormat24bppBGR;
    frame->SetPixelFormat(&fmt);
    hr = frame->WriteSource(source.Get(), nullptr);
    if (FAILED(hr)) return false;
    hr = frame->Commit();
    if (FAILED(hr)) return false;
    hr = encoder->Commit();
    if (FAILED(hr)) return false;

    STATSTG stat{};
    hr = memStream->Stat(&stat, STATFLAG_NONAME);
    if (FAILED(hr) || stat.cbSize.QuadPart == 0) return false;
    HGLOBAL hMem = nullptr;
    hr = GetHGlobalFromStream(memStream.Get(), &hMem);
    if (FAILED(hr) || !hMem) return false;
    const void* locked = GlobalLock(hMem);
    if (!locked) return false;
    const size_t byteLen = static_cast<size_t>(stat.cbSize.QuadPart);
    outDataUrl = "data:image/jpeg;base64," + base64Encode(static_cast<const unsigned char*>(locked), byteLen);
    GlobalUnlock(hMem);
    return true;
}

void pushFrameToUi(
    const unsigned char* bgra,
    UINT w,
    UINT h,
    const char* mode,
    double timeSec
) {
    std::string dataUrl;
    if (!encodeBgraToJpegDataUrl(bgra, w, h, 1440u, dataUrl)) return;
    if (std::strcmp(mode, "playback") == 0) gWv.lastFrameTime = timeSec;
    char head[192];
    std::snprintf(
        head,
        sizeof(head),
        "{\"event\":\"frame\",\"mode\":\"%s\",\"width\":%u,\"height\":%u,\"timeSec\":%.3f,\"dataUrl\":\"",
        mode,
        w,
        h,
        timeSec
    );
    std::string msg;
    msg.reserve(std::strlen(head) + dataUrl.size() + 4);
    msg += head;
    msg += dataUrl;
    msg += "\"}";
    postJsonToUi(msg);
}

void updateFrameTimer() {
    if (!gWv.hwnd) return;
    const bool needTimer = gWv.recording || gWv.previewActive || (gWv.playbackOpen && gWv.playing);
    if (needTimer) {
        SetTimer(gWv.hwnd, kFrameTimerId, gWv.playing ? 12 : kFrameIntervalMs, nullptr);
    } else {
        KillTimer(gWv.hwnd, kFrameTimerId);
    }
}

void pumpLiveOrPlaybackFrame() {
    if (gWv.recording) {
        if (!br_capture_alive()) {
            br::excludeWindowFromCapture(gWv.hwnd);
            gWv.recording = false;
            updateFrameTimer();
            postJsonToUi("{\"event\":\"captureStopped\"}");
            return;
        }
        postJsonToUi("{\"event\":\"recordingTime\",\"seconds\":" + std::to_string(captureSeconds())
                     + ",\"micPeak\":" + std::to_string(takeCaptureMicPeak()) + "}");
        const auto now = GetTickCount64();
        if (!gWv.monitorRecording || gWv.compact || IsIconic(gWv.hwnd) || gWv.nextMonitorFrame > now) return;
        gWv.nextMonitorFrame = now + 65;
    }

    if ((gWv.previewActive || gWv.recording) && !gWv.playbackOpen) {
        if (gWv.frameBuf.size() < 1920u * 1080u * 4u) {
            gWv.frameBuf.resize(1920u * 1080u * 4u);
        }
        unsigned int w = 0, h = 0;
        gWv.style.background_frame = desktop_background::frame(gWv.recording ? captureSeconds() : (GetTickCount64() - gWv.previewSince) / 1000.0);
        int rc = br_preview_copy_composed(
            &gWv.style,
            gWv.frameBuf.data(),
            static_cast<unsigned int>(gWv.frameBuf.size()),
            &w,
            &h
        );
        if (rc != 0 && w >= 2 && h >= 2) {
            const size_t needed = static_cast<size_t>(w) * h * 4;
            if (needed <= kMaxFrameBytes) {
                gWv.frameBuf.resize(needed);
                rc = br_preview_copy_composed(
                    &gWv.style,
                    gWv.frameBuf.data(),
                    static_cast<unsigned int>(gWv.frameBuf.size()),
                    &w,
                    &h
                );
            }
        }
        if (rc == 0 && w >= 2 && h >= 2) {
            gWv.previewDeadline = 0;
            pushFrameToUi(gWv.frameBuf.data(), w, h, gWv.recording ? "recording" : "preview", 0.0);
        } else if (gWv.previewDeadline && GetTickCount64() >= gWv.previewDeadline) {
            gWv.previewDeadline = 0;
            std::string message = br::lastErrorCStr();
            if (message.empty()) message = "No preview frames. Restore the selected window or choose another source.";
            if (gWv.smoke) traceStudioCheck("Preview: " + message);
            postJsonToUi("{\"event\":\"mediaError\",\"error\":\"" + jsonEscape(message) + "\"}");
        }
        return;
    }

    if (gWv.playbackOpen && gWv.playing) {
        if (gWv.frameBuf.size() < 1920u * 1080u * 4u) {
            gWv.frameBuf.resize(1920u * 1080u * 4u);
        }
        unsigned int w = 0, h = 0;
        int64_t takeHns = 0;
        int ended = 0;
        int rc = br_player_tick(
            gWv.frameBuf.data(),
            static_cast<unsigned int>(gWv.frameBuf.size()),
            &w,
            &h,
            &takeHns,
            &ended
        );
        if (rc != 0 && !ended && w >= 2 && h >= 2) {
            const size_t needed = static_cast<size_t>(w) * h * 4;
            if (needed <= kMaxFrameBytes) {
                gWv.frameBuf.resize(needed);
                rc = br_player_tick(
                    gWv.frameBuf.data(),
                    static_cast<unsigned int>(gWv.frameBuf.size()),
                    &w,
                    &h,
                    &takeHns,
                    &ended
                );
            }
        }
        if (ended) {
            gWv.playing = false;
            gWv.playbackEnded = true;
            br_player_set_paused(1);
            updateFrameTimer();
            postJsonToUi("{\"event\":\"playbackState\",\"playing\":false,\"ended\":true}");
            return;
        }
        if (rc == 0 && w >= 2 && h >= 2) {
            const double sec = static_cast<double>(takeHns) / 10000000.0;
            pushFrameToUi(gWv.frameBuf.data(), w, h, "playback", sec);
        }
    }
}

bool openTakeIntoPlayer(const std::string& dir, unsigned int& outW, unsigned int& outH) {
    outW = 0;
    outH = 0;
    gWv.playing = false;
    gWv.playbackEnded = false;
    updateFrameTimer();

    std::string screen = br::joinUtf8Path(dir, "screen.mp4");
    if (!br::fileExistsUtf8(screen.c_str())) {
        std::string mov = br::joinUtf8Path(dir, "screen.mov");
        screen = br::fileExistsUtf8(mov.c_str()) ? mov : "";
    }
    std::string cam = br::joinUtf8Path(dir, "camera.mp4");
    if (!br::fileExistsUtf8(cam.c_str())) {
        std::string mov = br::joinUtf8Path(dir, "camera.mov");
        cam = br::fileExistsUtf8(mov.c_str()) ? mov : "";
    }
    std::string mic = br::joinUtf8Path(dir, "audio.m4a");
    if (!br::fileExistsUtf8(mic.c_str())) mic.clear();
    std::string sys = br::joinUtf8Path(dir, "system-audio.m4a");
    if (!br::fileExistsUtf8(sys.c_str())) sys.clear();

    if (screen.empty() && cam.empty()) {
        br::setLastError("This recording has no playable video.");
        return false;
    }

    std::vector<br_kept_range> ranges;
    br::readKeptRangesHNS(dir.c_str(), ranges);

    if (gWv.activeTakeDir != dir || gWv.activeMicPath != mic) {
        if (gWv.voice) gWv.voice->cancel();
        gWv.voice.reset();
        gWv.currentVoice.clear();
    }
    if (!mic.empty() && !gWv.voice) gWv.voice = std::make_shared<VoiceFiles>(mic);
    const auto monitored = gWv.voice ? gWv.voice->path(gWv.currentVoice) : mic;
    if (!mic.empty() && monitored.empty()) {
        br::setLastError("Could not load the processed voice.");
        return false;
    }
    const int rc = br_player_open_take(
        screen.c_str(),
        cam.empty() ? nullptr : cam.c_str(),
        monitored.empty() ? nullptr : monitored.c_str(),
        sys.empty() ? nullptr : sys.c_str(),
        ranges.empty() ? nullptr : ranges.data(),
        static_cast<int>(ranges.size()),
        gWv.style.camera_x,
        gWv.style.camera_y,
        gWv.style.camera_w,
        gWv.style.camera_h
    );
    if (rc != 0) {
        gWv.playbackOpen = false;
        return false;
    }
    gWv.playbackOpen = true;
    gWv.activeTakeDir = dir;
    gWv.activeScreenPath = screen;
    gWv.activeCameraPath = cam;
    gWv.activeMicPath = mic;
    gWv.activeSysPath = sys;

    playerSetRecipe(gWv.recipe);
    br_player_set_style(&gWv.style);
    br_player_set_paused(1);

    // Tick one poster frame so the Studio canvas renders immediately at t=0.
    if (gWv.frameBuf.size() < 1920u * 1080u * 4u) {
        gWv.frameBuf.resize(1920u * 1080u * 4u);
    }
    int64_t takeHns = 0;
    int ended = 0;
    int tickRc = br_player_tick(
        gWv.frameBuf.data(),
        static_cast<unsigned int>(gWv.frameBuf.size()),
        &outW,
        &outH,
        &takeHns,
        &ended
    );
    if (tickRc != 0 && !ended && outW >= 2 && outH >= 2) {
        const size_t needed = static_cast<size_t>(outW) * outH * 4;
        if (needed <= kMaxFrameBytes) {
            gWv.frameBuf.resize(needed);
            tickRc = br_player_tick(
                gWv.frameBuf.data(),
                static_cast<unsigned int>(gWv.frameBuf.size()),
                &outW,
                &outH,
                &takeHns,
                &ended
            );
        }
    }
    if (tickRc == 0 && outW >= 2 && outH >= 2) {
        pushFrameToUi(gWv.frameBuf.data(), outW, outH, "playback", static_cast<double>(takeHns) / 10000000.0);
    }
    return true;
}

void recomposePausedFrameIfOpen() {
    if (!gWv.playbackOpen || gWv.playing) return;
    unsigned int w = 0, h = 0;
    if (gWv.frameBuf.size() < 1920u * 1080u * 4u) {
        gWv.frameBuf.resize(1920u * 1080u * 4u);
    }
    int rc = br_player_recompose_frame(
        gWv.frameBuf.data(),
        static_cast<unsigned int>(gWv.frameBuf.size()),
        &w,
        &h
    );
    if (rc != 0 && w >= 2 && h >= 2) {
        const size_t needed = static_cast<size_t>(w) * h * 4;
        if (needed <= kMaxFrameBytes) {
            gWv.frameBuf.resize(needed);
            rc = br_player_recompose_frame(
                gWv.frameBuf.data(),
                static_cast<unsigned int>(gWv.frameBuf.size()),
                &w,
                &h
            );
        }
    }
    if (rc == 0 && w >= 2 && h >= 2) {
        pushFrameToUi(gWv.frameBuf.data(), w, h, "playback", gWv.lastFrameTime);
    }
}

bool isTestWindow(void* window) {
    if (!window || !gWv.smoke || !gWv.captureTestPid) return false;
    DWORD pid = 0;
    GetWindowThreadProcessId(static_cast<HWND>(window), &pid);
    return pid == gWv.captureTestPid;
}

std::string buildTargetsJson() {
    gWv.targets = br::listCaptureTargets(gWv.hwnd);
    const auto displays = br::listAttachedOutputs();
    std::string out = "[";
    for (size_t i = 0; i < gWv.targets.size(); ++i) {
        if (i > 0) out += ",";
        const auto& t = gWv.targets[i];
        unsigned width = 0, height = 0;
        if (t.hwnd) {
            RECT rect{};
            if (GetWindowRect(reinterpret_cast<HWND>(t.hwnd), &rect)) {
                width = rect.right - rect.left;
                height = rect.bottom - rect.top;
            }
        } else if (t.monitorIndex >= 0 && static_cast<size_t>(t.monitorIndex) < displays.size()) {
            width = displays[t.monitorIndex].width;
            height = displays[t.monitorIndex].height;
        }
        const auto id = t.hwnd ? "window-" + std::to_string(reinterpret_cast<uintptr_t>(t.hwnd))
                               : std::string(t.area ? "area-" : "screen-") + std::to_string(t.monitorIndex);
        out += "{\"id\":\"" + id + "\",\"width\":" + std::to_string(width)
            + ",\"height\":" + std::to_string(height)
            + ",\"index\":" + std::to_string(i)
            + ",\"label\":\"" + jsonEscape(t.label)
            + "\",\"monitorIndex\":" + std::to_string(t.monitorIndex)
            + ",\"isTestSource\":" + (isTestWindow(t.hwnd) ? "true" : "false")
            + ",\"isWindow\":" + (t.hwnd ? "true" : "false")
            + ",\"isArea\":" + (t.area ? "true" : "false") + "}";
    }
    out += "]";
    return out;
}

template <typename Device>
std::string choices(const std::vector<Device>& devices) {
    std::string result = "[";
    for (const auto& device : devices) {
        if (result.size() > 1) result += ",";
        result += "{\"id\":\"" + jsonEscape(device.id) + "\",\"label\":\"" + jsonEscape(device.label) + "\"}";
    }
    return result + "]";
}

std::string devicesJson() {
    return "{\"screen\":" + buildTargetsJson() + ",\"camera\":" + choices(CameraReader::devices())
        + ",\"mic\":" + choices(WasapiCapture::devices(WasapiCapture::Kind::Microphone))
        + ",\"systemAudio\":" + choices(WasapiCapture::devices(WasapiCapture::Kind::Loopback)) + "}";
}

std::wstring findWhisperExe() {
    wchar_t exePath[MAX_PATH] = {};
    std::vector<std::filesystem::path> candidates;
    if (GetModuleFileNameW(nullptr, exePath, MAX_PATH) > 0) {
        auto dir = std::filesystem::path(exePath).parent_path();
#if defined(_M_X64) && defined(PF_AVX2_INSTRUCTIONS_AVAILABLE)
        int features[4]{};
        __cpuid(features, 1);
        constexpr int required = (1 << 29) | (1 << 12) | (1 << 20);
        if (IsProcessorFeaturePresent(PF_AVX2_INSTRUCTIONS_AVAILABLE) && (features[2] & required) == required) {
            candidates.push_back(dir / L"whisper" / L"avx2" / L"whisper-cli.exe");
        }
#endif
        candidates.push_back(dir / L"whisper-cli.exe");
        candidates.push_back(dir / L"whisper" / L"whisper-cli.exe");
    }
    wchar_t localApp[MAX_PATH] = {};
    if (GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH) > 0) {
        auto base = std::filesystem::path(localApp) / L"BlitzRecorder" / L"whisper";
        candidates.push_back(base / L"whisper-cli.exe");
    }
    for (const auto& c : candidates) {
        if (std::filesystem::exists(c)) return c.wstring();
    }
    return {};
}

std::wstring findWhisperModel() {
    static const wchar_t* kModels[] = {
        L"ggml-base.en.bin",
        L"ggml-base.bin",
        L"ggml-small.en.bin",
        L"ggml-small.bin",
        L"ggml-tiny.en.bin",
        L"ggml-tiny.bin"
    };
    std::vector<std::filesystem::path> roots;
    wchar_t exePath[MAX_PATH] = {};
    if (GetModuleFileNameW(nullptr, exePath, MAX_PATH) > 0) {
        auto dir = std::filesystem::path(exePath).parent_path();
        roots.push_back(dir / L"models");
        roots.push_back(dir);
    }
    wchar_t localApp[MAX_PATH] = {};
    if (GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH) > 0) {
        roots.push_back(std::filesystem::path(localApp) / L"BlitzRecorder" / L"models");
    }
    for (const auto& r : roots) {
        for (const wchar_t* name : kModels) {
            auto candidate = r / name;
            if (std::filesystem::exists(candidate)) return candidate.wstring();
        }
    }
    return {};
}

void answer(const std::string& id, const std::string& payload = "{}") {
    postJsonToUi("{\"requestId\":\"" + jsonEscape(id) + "\",\"ok\":true,\"payload\":" + payload + "}");
}

void reject(const std::string& id, const std::string& error) {
    postJsonToUi("{\"requestId\":\"" + jsonEscape(id) + "\",\"ok\":false,\"error\":\"" + jsonEscape(error) + "\"}");
}

void chooseRecordingWindow(const std::string& id, const JsonObject& request, bool switching) {
    if (!gWv.recording) return reject(id, "No recording in progress.");
    const bool focused = request.GetNamedBoolean(switching ? L"follow" : L"focused", false);
    const auto selected = winrt::to_string(request.GetNamedString(L"screen", L""));
    const auto owner = winrt::to_string(request.GetNamedString(L"owner", L""));
    std::string rows;
    for (const auto& source : br::listCaptureWindows(gWv.hwnd, focused)) {
        const HWND window = static_cast<HWND>(source.hwnd);
        if (!window || (gWv.smoke && !isTestWindow(window))) continue;
        RECT rect{};
        DWORD pid = 0;
        GetWindowThreadProcessId(window, &pid);
        if (!pid || pid == GetCurrentProcessId() || !GetWindowRect(window, &rect)) continue;
        const auto width = rect.right - rect.left, height = rect.bottom - rect.top;
        if (focused && (width < 160 || height < 90)) continue;
        const std::string key = "window-" + std::to_string(reinterpret_cast<uintptr_t>(window));
        if (switching && (key != selected || owner != std::to_string(pid))) continue;
        std::string item = "{\"id\":\"" + key + "\",\"owner\":\"" + std::to_string(pid)
            + "\",\"label\":\"" + jsonEscape(source.label)
            + "\",\"width\":" + std::to_string(width) + ",\"height\":" + std::to_string(height)
            + ",\"isWindow\":true}";
        if (switching) {
            auto done = [id, item, host = gWv.hwnd](bool accepted) {
                auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
                if (accepted) *reply += ",\"ok\":true,\"payload\":" + item + "}";
                else *reply += ",\"ok\":false,\"error\":\"This window stopped sending frames. Restore it and try again.\"}";
                if (PostMessageW(host, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
            };
            if (!switchCaptureWindow({window, pid, focused, done})) {
                reject(id, "Resume a full window recording before changing windows.");
            }
            return;
        }
        if (!rows.empty()) rows += ",";
        rows += item;
    }
    if (switching) return reject(id, "This window is no longer available.");
    answer(id, "{\"windows\":[" + rows + "]}");
}

std::string videoPath(const std::string& dir, const std::string& name) {
    for (const char* ext : {".mp4", ".mov"}) {
        const auto path = br::joinUtf8Path(dir, (name + ext).c_str());
        if (br::fileExistsUtf8(path.c_str())) return path;
    }
    return {};
}

void inspectTake(const std::string& id, const std::string& dir) {
    std::string inputs;
    std::vector<std::string> tracks = {"screen", "camera"};
    for (const auto& pair : recordedAngles(dir)) tracks.push_back("camera-" + std::to_string(pair.first));
    for (const auto& track : tracks) {
        auto path = videoPath(dir, track);
        if (path.empty()) continue;
        VideoInfo info;
        if (!readVideoInfo(path.c_str(), info, 0)) {
            reject(id, "Could not decode the " + track + " track.");
            return;
        }
        if (!inputs.empty()) inputs += ",";
        inputs += "\"" + track + "\":{\"width\":" + std::to_string(info.width)
            + ",\"height\":" + std::to_string(info.height)
            + ",\"fps\":" + std::to_string(info.fps)
            + ",\"duration\":" + std::to_string(info.duration) + "}";
    }
    if (inputs.empty()) {
        if (gWv.agentRender) {
            const auto expected = std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / L"take-agent";
            std::error_code error;
            const auto match = std::filesystem::equivalent(expected, std::filesystem::path(br::utf8ToWide(dir)), error);
            if (!match || error) return reject(id, "The video folder did not match the export workspace.");
            return reject(id, "The copy of the recording has no readable video tracks.");
        }
        return reject(id, "This recording has no video.");
    }
    gWv.pointer = loadPointer(dir);
    answer(id, "{\"inputs\":{" + inputs + "},\"hasPointer\":" + (gWv.pointer->hasPointer ? "true" : "false")
        + ",\"hasClicks\":" + (!gWv.pointer->clicks.empty() ? "true" : "false") + "}");
}

void cameraSettings(const std::string& id, const std::string& msg) {
    if (gWv.smoke || gWv.recording) return reject(id, "Camera settings are unavailable during recording or tests.");
    const auto request = JsonObject::Parse(winrt::to_hstring(msg));
    const auto device = winrt::to_string(request.GetNamedString(L"deviceId", L""));
    const auto key = winrt::to_string(request.GetNamedString(L"key", L""));
    const auto value = request.GetNamedNumber(L"value", 0);
    if (key.empty() != !request.HasKey(L"value") || std::trunc(value) != value ||
        value < INT32_MIN || value > INT32_MAX) return reject(id, "Invalid camera setting.");
    const auto hwnd = gWv.hwnd;
    std::thread([id, device, key, value, hwnd] {
        auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
        br::ComInit com;
        std::string result;
        if (SUCCEEDED(com.init(COINIT_MULTITHREADED))) {
            result = readCameraControls(device, key, static_cast<int>(value));
        }
        if (result.empty()) {
            *reply += ",\"ok\":false,\"error\":\"Cannot access the camera settings. Check the connection and try again.\"}";
        } else {
            *reply += ",\"ok\":true,\"payload\":{\"controls\":" + result + "}}";
        }
        if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
    }).detach();
}

bool numberedCamera(const std::string& track) {
    return track.size() > 7 && track.size() <= 12 && track.compare(0, 7, "camera-") == 0
        && track.find_first_not_of("0123456789", 7) == std::string::npos;
}

void sourceFrame(const std::string& id, const std::string& msg) {
    const auto seconds = extractJsonDoubleField(msg, "timeSec", -1.0);
    if (!gWv.playbackOpen || gWv.activeTakeDir != extractJsonStringField(msg, "directory") ||
        !std::isfinite(seconds) || seconds < 0 || seconds > 864000) {
        return reject(id, "Open a recording to view its sources.");
    }
    const auto track = extractJsonStringField(msg, "track");
    std::string path;
    if (track == "screen") path = gWv.activeScreenPath;
    else if (track == "camera") path = gWv.activeCameraPath;
    else if (numberedCamera(track)) path = videoPath(gWv.activeTakeDir, track);
    const auto attributes = GetFileAttributesW(br::utf8ToWide(path).c_str());
    if (path.empty() || attributes == INVALID_FILE_ATTRIBUTES ||
        (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
        return reject(id, "Video source unavailable.");
    }
    std::thread([id, seconds, path, smoke = gWv.smoke, hwnd = gWv.hwnd] {
        auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
        br::ComInit com;
        ComPtr<IWICImagingFactory> factory;
        VideoInfo info;
        std::string image;
        if (FAILED(com.init(COINIT_APARTMENTTHREADED)) || !readVideoInfo(path.c_str(), info, 0, seconds) ||
            !encodeBgraToJpegDataUrl(info.pixels.data(), info.width, info.height, 2560, image, factory)) {
            if (smoke) traceStudioCheck("Frame failure at " + std::to_string(seconds) +
                " of " + std::to_string(info.duration) + " decoded bytes " + std::to_string(info.pixels.size()));
            *reply += ",\"ok\":false,\"error\":\"This frame could not be read.\"}";
        } else {
            *reply += ",\"ok\":true,\"payload\":{\"image\":\"" + image + "\"}}";
        }
        if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
    }).detach();
}

void thumbnail(const std::string& id, const std::string& dir, const std::string& track) {
    const auto hwnd = gWv.hwnd;
    std::thread([id, dir, track, hwnd] {
        auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
        br::ComInit com;
        ComPtr<IWICImagingFactory> factory;
        auto path = videoPath(dir, numberedCamera(track) || track == "camera" ? track : "screen");
        if (track.empty() && path.empty()) path = videoPath(dir, "camera");
        VideoInfo info;
        std::string image;
        if (path.empty() || FAILED(com.init(COINIT_APARTMENTTHREADED))
            || !readVideoInfo(path.c_str(), info, track.empty() ? 1 : 14)
            || !encodeBgraToJpegDataUrl(info.pixels.data(), info.width, info.height, info.width, image, factory)) {
            *reply += ",\"ok\":false,\"error\":\"Could not read the thumbnail.\"}";
        } else {
            *reply += ",\"ok\":true,\"payload\":{\"image\":\"" + image + "\",\"filmstrip\":"
                + (track.empty() ? "false" : "true") + "}}";
        }
        if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
    }).detach();
}

void snapshot(const std::string& id, const std::string& name) {
    if (name != "Recordings" && name != "Editor" && name != "Motion" && name != "Capture" &&
        name != "Export" && name != "Settings" && name != "Shared" && name != "Cleanup" &&
        name != "Layout" && name != "Audio" && name != "Angles" && name != "Voice" && name != "Guides" &&
        name != "Files" && name != "Privacy" && name != "Timeline" && name != "Transcript" && name != "Text" && name != "Formats" && name != "Crop" && name != "Color" &&
        name != "iPhone" && name != "PhoneEditor" && name != "WindowRecording" && name != "Advanced" && name != "BlitzReels" && name != "Windows" &&
        name != "Popout" && name != "Cutout" && name != "Speakers" && name != "Transcription" &&
        name != "Selection" && name != "Background" && name != "Recording" && name != "Scenes" && name != "LiveNotes" && name != "CallNotes" && name != "Returned") {
        return reject(id, "Unexpected screenshot.");
    }
    const auto path = std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / br::utf8ToWide(name + ".png");
    const auto result = gWv.webview->CallDevToolsProtocolMethod(
        L"Page.captureScreenshot", LR"({"format":"png","fromSurface":true,"captureBeyondViewport":false})",
        Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
            [path, id](HRESULT hr, LPCWSTR response) -> HRESULT {
                traceStudioCheck("Screenshot result " + id + " " + std::to_string(hr));
                JsonObject json{nullptr};
                if (SUCCEEDED(hr) && response && JsonObject::TryParse(response, json)) {
                    const auto data = json.GetNamedString(L"data", L"");
                    DWORD bytes = 0;
                    if (CryptStringToBinaryW(data.c_str(), data.size(), CRYPT_STRING_BASE64, nullptr,
                                             &bytes, nullptr, nullptr) && bytes > 1000 && bytes < 32000000) {
                        std::vector<BYTE> png(bytes);
                        if (CryptStringToBinaryW(data.c_str(), data.size(), CRYPT_STRING_BASE64, png.data(),
                                                 &bytes, nullptr, nullptr) && png[0] == 137 && png[1] == 'P') {
                            std::ofstream file(path, std::ios::binary);
                            file.write(reinterpret_cast<const char*>(png.data()), bytes);
                            file.close();
                            if (file.good()) {
                                answer(id);
                                return S_OK;
                            }
                        }
                    }
                }
                reject(id, "Could not capture the test surface.");
                return S_OK;
            }).Get());
    traceStudioCheck("Screenshot requested " + name + " " + std::to_string(result));
    if (FAILED(result)) reject(id, "Could not start the test capture.");
}

CaptureOptions captureOptions(const JsonObject& request) {
    CaptureOptions options;
    options.separateCursor = true;
    options.monitorRecording = request.GetNamedBoolean(L"monitorRecording", false);
    options.screen = static_cast<int>(request.GetNamedNumber(L"targetIndex", -1)) >= 0;
    const auto fps = static_cast<int>(request.GetNamedNumber(L"fps", 30));
    options.fps = fps == 24 || fps == 60 ? fps : 30;
    options.screenBitrate = std::clamp(static_cast<int>(request.GetNamedNumber(L"screenBitrate", 0)), 0, 90'000'000);
    options.cameraFloor = std::clamp(static_cast<int>(request.GetNamedNumber(L"cameraFloor", 0)), 0, 45'000'000);
    options.cameraScale = std::clamp(request.GetNamedNumber(L"cameraScale", 1.0), 0.5, 2.5);
    if (request.GetNamedBoolean(L"useRegion", false)) {
        options.region = {
            static_cast<int>(request.GetNamedNumber(L"regionX", -1)), static_cast<int>(request.GetNamedNumber(L"regionY", -1)),
            static_cast<int>(request.GetNamedNumber(L"regionWidth", -1)), static_cast<int>(request.GetNamedNumber(L"regionHeight", -1)),
            static_cast<int>(request.GetNamedNumber(L"regionSourceWidth", -1)), static_cast<int>(request.GetNamedNumber(L"regionSourceHeight", -1))
        };
    }
    options.cameraId = winrt::to_string(request.GetNamedString(L"cameraId", L""));
    options.microphoneId = winrt::to_string(request.GetNamedString(L"microphoneId", L""));
    if (request.HasKey(L"extraCameraIds")) {
        for (auto value : request.GetNamedArray(L"extraCameraIds")) {
            auto id = winrt::to_string(value.GetString());
            const auto& ids = options.extraCameraIds;
            if (!id.empty() && id != options.cameraId && std::find(ids.begin(), ids.end(), id) == ids.end())
                options.extraCameraIds.push_back(id);
        }
    }
    if (request.HasKey(L"extraMicrophoneIds")) {
        for (auto value : request.GetNamedArray(L"extraMicrophoneIds")) {
            auto id = winrt::to_string(value.GetString());
            const auto& ids = options.extraMicrophoneIds;
            if (!id.empty() && id != options.microphoneId && std::find(ids.begin(), ids.end(), id) == ids.end())
                options.extraMicrophoneIds.push_back(id);
        }
    }
    options.outputId = winrt::to_string(request.GetNamedString(L"outputId", L""));
    return options;
}

bool isolatedPhoneTest(const CaptureOptions& options) {
    return gWv.smoke && !options.screen && options.cameraId.rfind("iphone:", 0) == 0 &&
        options.extraCameraIds.empty() && options.extraMicrophoneIds.empty() &&
        GetEnvironmentVariableW(L"BR_PHONE_TEST_PORT", nullptr, 0) > 0;
}

std::string bridgeReply(const std::string& msg, const std::string& id) {
    std::string value;
    int rc = br_studio_invoke_bridge(msg.c_str(), [](const char* result, void* receiver) noexcept {
        if (!result || !receiver) return;
        try {
            static_cast<std::string*>(receiver)->assign(result);
        } catch (...) {
            static_cast<std::string*>(receiver)->clear();
        }
    }, &value);
    if (rc != 0 || value.empty() || value.front() != '{' || value.back() != '}') {
        return "{\"requestId\":\"" + jsonEscape(id) + "\",\"ok\":false,\"error\":\"Couldn’t read this project response.\"}";
    }
    if (!id.empty()) value.insert(1, "\"requestId\":\"" + jsonEscape(id) + "\",");
    return value;
}

std::string importVideoBatch(const std::string& id, const std::string& root, const std::vector<std::string>& sources) {
    namespace fs = std::filesystem;
    const auto name = ".BlitzRecorder-Import-" + std::to_string(GetCurrentProcessId()) + "-" + std::to_string(GetTickCount64());
    const auto stage = fs::path(br::utf8ToWide(root)) / br::utf8ToWide(name);
    const auto error = "{\"requestId\":\"" + jsonEscape(id) + "\",\"ok\":false,\"error\":\"Could not import these videos.\"}";
    std::error_code status;
    if (!fs::create_directory(stage, status)) return error;
    struct Cleanup {
        fs::path folder;
        ~Cleanup() {
            std::error_code ignored;
            fs::remove_all(folder, ignored);
        }
    } cleanup{stage};
    std::string entries;
    size_t failed = 0;
    for (size_t i = 0; i < sources.size(); ++i) {
        const auto leaf = "take-" + std::to_string(i + 1);
        const auto directory = stage / br::utf8ToWide(leaf);
        if (!fs::create_directory(directory, status)
            || !importDesktopVideo(sources[i].c_str(), br::wideToUtf8(directory.c_str()).c_str())) {
            ++failed;
            continue;
        }
        const auto stem = fs::path(br::utf8ToWide(sources[i])).stem().wstring();
        if (!entries.empty()) entries += ",";
        entries += "{\"name\":\"" + leaf + "\",\"title\":\"" + jsonEscape(br::wideToUtf8(stem.c_str())) + "\"}";
    }
    if (entries.empty()) return error;
    return bridgeReply("{\"command\":\"desktopImportBatch\",\"root\":\"" + jsonEscape(root)
        + "\",\"stage\":\"" + name + "\",\"failed\":" + std::to_string(failed)
        + ",\"entries\":[" + entries + "]}", id);
}

void copyDesktopExport(const std::string& id, const std::string& layout) {
    ExportResult result;
    {
        std::lock_guard<std::mutex> lock(gWv.exportMu);
        result = gWv.lastExport;
    }
    const auto folder = gWv.exportFolder;
    std::thread([id, result, folder, layout, hwnd = gWv.hwnd] {
        auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
        try {
            namespace fs = std::filesystem;
            const fs::path source(br::utf8ToWide(result.outputPath));
            const fs::path target(br::utf8ToWide(folder));
            fs::path saved;
            if (result.ok && fs::is_regular_file(fs::symlink_status(source)) && fs::is_directory(target)) {
                const auto name = L"BlitzRecorder - " + br::utf8ToWide(layout);
                for (int i = 1; i <= 10000; ++i) {
                    const auto suffix = i == 1 ? L"" : L" (" + std::to_wstring(i) + L")";
                    const auto file = target / (name + suffix + source.extension().wstring());
                    if (CopyFileW(source.c_str(), file.c_str(), TRUE)) {
                        saved = file;
                        break;
                    }
                    const auto error = GetLastError();
                    if (error != ERROR_FILE_EXISTS && error != ERROR_ALREADY_EXISTS) break;
                }
            }
            if (saved.empty()) {
                *reply += ",\"ok\":false,\"error\":\"Couldn’t save a copy. Check the export folder and available space.\"}";
            } else {
                *reply += ",\"ok\":true,\"payload\":{\"path\":\"" + jsonEscape(br::wideToUtf8(saved.c_str())) + "\"}}";
            }
        } catch (...) {
            *reply += ",\"ok\":false,\"error\":\"Couldn’t save a copy. Choose an export folder again.\"}";
        }
        if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
    }).detach();
}

void recoverRecordings(const std::string& id) {
    std::thread([id, root = gWv.outputRoot, hwnd = gWv.hwnd] {
        br::ComInit com;
        com.init(COINIT_MULTITHREADED);
        auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(id) + "\"");
        try {
            const auto results = recording_recovery::scan(root, [](const std::string& directory) {
                const auto response = bridgeReply("{\"command\":\"renameRecording\",\"directory\":\""
                    + jsonEscape(directory) + "\",\"title\":\"Recovered recording\"}", "");
                return extractJsonBoolField(response, "ok", false);
            });
            std::string items;
            for (const auto& result : results) {
                if (!items.empty()) items += ',';
                items += "{\"directory\":\"" + jsonEscape(result.directory) + "\"";
                if (!result.error.empty()) items += ",\"error\":\"" + jsonEscape(result.error) + "\"";
                items += ",\"notes\":[";
                for (size_t i = 0; i < result.notes.size(); ++i) {
                    if (i) items += ',';
                    items += "\"" + jsonEscape(result.notes[i]) + "\"";
                }
                items += "]}";
            }
            *reply += ",\"ok\":true,\"payload\":{\"items\":[" + items + "]}}";
        } catch (...) {
            *reply += ",\"ok\":false,\"error\":\"Could not check the recordings folder for interrupted recordings.\"}";
        }
        if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
    }).detach();
}

bool copyText(HWND hwnd, const std::wstring& text) {
    if (text.empty() || !OpenClipboard(hwnd)) return false;
    bool success = false;
    const auto size = (text.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (memory) {
        if (auto* data = GlobalLock(memory)) {
            std::memcpy(data, text.c_str(), size);
            GlobalUnlock(memory);
            success = EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, memory);
        }
        if (!success) GlobalFree(memory);
    }
    CloseClipboard();
    return success;
}

void handleWebMessage(const std::string& msg) {
    const std::string reqId = extractJsonStringField(msg, "requestId");
    const std::string nativeCmd = extractJsonStringField(msg, "nativeCommand");
    if (gWv.smoke) traceStudioCheck(reqId + " " + (nativeCmd.empty() ? extractJsonStringField(msg, "command") : nativeCmd));

    if (!nativeCmd.empty()) {
        if (nativeCmd == "scanStep" && gWv.smoke) {
            traceStudioCheck("Privacy " + extractJsonStringField(msg, "stage"));
            return;
        }
        if (nativeCmd == "agentRenderFinished" && gWv.agentRender) {
            std::ofstream(std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / L"render-result")
                << extractJsonStringField(msg, "result").substr(0, 512);
            PostMessageW(gWv.hwnd, WM_CLOSE, 0, 0);
            return;
        }
        if (nativeCmd == "studioReady" && gWv.smoke) {
            traceStudioCheck(extractJsonStringField(msg, "result"));
            std::ofstream(std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / L"studio-ready.txt")
                << extractJsonStringField(msg, "result");
            PostMessageW(gWv.hwnd, WM_CLOSE, 0, 0);
            return;
        }
        if (nativeCmd == "inspectTake") return inspectTake(reqId, extractJsonStringField(msg, "directory"));
        if (nativeCmd == "sourceFrame") return sourceFrame(reqId, msg);
        if (nativeCmd == "thumbnail") {
            return thumbnail(reqId, extractJsonStringField(msg, "directory"), extractJsonStringField(msg, "track"));
        }
        if (nativeCmd == "snapshot" && gWv.smoke) return snapshot(reqId, extractJsonStringField(msg, "name"));
        if (nativeCmd == "importMusic") {
            if (!gWv.playbackOpen || gWv.activeTakeDir.empty()) return reject(reqId, "Open a recording first.");
            if (gWv.recording || gWv.exporting.load() || gWv.importing) return reject(reqId, "A media job is already running.");
            std::string source;
            if (gWv.smoke) {
                source = br::joinUtf8Path(gWv.activeTakeDir, "audio.m4a");
            } else if (!pickMusicFile(gWv.hwnd, source)) {
                return answer(reqId);
            }
            GUID guid{};
            wchar_t key[40] = {};
            if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, key, 40)) {
                return reject(reqId, "Could not create a music file.");
            }
            const auto file = "music-" + br::wideToUtf8(key).substr(1, 36) + ".wav";
            const auto path = br::joinUtf8Path(gWv.activeTakeDir, file.c_str());
            const auto hwnd = gWv.hwnd;
            gWv.importing = true;
            std::thread([source, path, file, hwnd, reqId]() {
                auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(reqId) + "\"");
                if (importDesktopMusic(source.c_str(), path.c_str())) {
                    const auto title = std::filesystem::path(br::utf8ToWide(source)).stem().wstring();
                    *reply += ",\"ok\":true,\"payload\":{\"file\":\"" + jsonEscape(file)
                        + "\",\"title\":\"" + jsonEscape(br::wideToUtf8(title.c_str())) + "\",\"volume\":0.18,\"muted\":false}}";
                } else {
                    DeleteFileW(br::utf8ToWide(path).c_str());
                    *reply += ",\"ok\":false,\"error\":\"Could not import music. Try WAV, MP3 or M4A.\"}";
                }
                if (PostMessageW(hwnd, kWmImportDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
            }).detach();
            return;
        }
        if (nativeCmd == "importVideo") {
            if (gWv.recording || gWv.exporting.load() || gWv.importing) return reject(reqId, "A media job is already running.");
            std::vector<std::string> paths;
            if (gWv.smoke && extractJsonBoolField(msg, "batch", false)) {
                const auto folder = br::joinUtf8Path(gWv.outputRoot, "checks\\portrait\\sync");
                for (auto file : {"Room A.mp4", "Room B.mp4", "Silent.mp4"}) paths.push_back(br::joinUtf8Path(folder, file));
            } else if (gWv.smoke) {
                paths.push_back(br::joinUtf8Path(gWv.activeTakeDir, "export.mp4"));
            } else if (!pickVideoFiles(gWv.hwnd, paths) || paths.empty()) {
                return answer(reqId);
            }
            if (paths.size() > 1) {
                gWv.importing = true;
                std::thread([paths = std::move(paths), root = gWv.outputRoot, hwnd = gWv.hwnd, reqId] {
                    auto reply = std::make_unique<std::string>();
                    try {
                        *reply = importVideoBatch(reqId, root, paths);
                    } catch (...) {
                        *reply = "{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Import failed.\"}";
                    }
                    if (PostMessageW(hwnd, kWmImportDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
                }).detach();
                return;
            }
            const auto& source = paths.front();
            char takeDir[32768] = {};
            if (!gWv.prepare || gWv.prepare(gWv.outputRoot.c_str(), 0, 0, 0, takeDir, sizeof(takeDir), gWv.ctx) != 0) {
                return reject(reqId, "Could not create an import folder.");
            }
            gWv.importing = true;
            const auto hwnd = gWv.hwnd;
            std::thread([source, dir = std::string(takeDir), hwnd, reqId]() {
                auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(reqId) + "\"");
                if (importDesktopVideo(source.c_str(), dir.c_str())) {
                    const auto title = std::filesystem::path(br::utf8ToWide(source)).stem().wstring();
                    *reply += ",\"ok\":true,\"payload\":{\"takeDir\":\"" + jsonEscape(dir)
                        + "\",\"title\":\"" + jsonEscape(br::wideToUtf8(title.c_str())) + "\"}}";
                } else {
                    br::removeTakeDirectory(dir.c_str());
                    *reply += ",\"ok\":false,\"error\":\"Could not import this file. Try a video with H.264 and AAC.\"}";
                }
                if (PostMessageW(hwnd, kWmImportDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
            }).detach();
            return;
        }
        if (nativeCmd == "copyText") {
            const auto request = JsonObject::Parse(winrt::to_hstring(msg));
            const auto text = request.GetNamedString(L"text", L"");
            if (gWv.smoke || copyText(gWv.hwnd, text.c_str())) return answer(reqId);
            return reject(reqId, "Couldn’t copy to the clipboard.");
        }
        if (nativeCmd == "openCompanion" || nativeCmd == "openBlitzReels" || nativeCmd == "openLuttie" || nativeCmd == "openDJILuts") {
            const auto url = nativeCmd == "openCompanion" ? L"https://blitzrecorder.com" :
                nativeCmd == "openLuttie" ? L"https://luttie.app/luts/webcam-luts?ref=blitzrecorder.com" :
                nativeCmd == "openDJILuts" ? L"https://www.dji.com/lut" : L"https://blitzreels.com";
            if (gWv.smoke || reinterpret_cast<INT_PTR>(ShellExecuteW(gWv.hwnd, L"open",
                url, nullptr, nullptr, SW_SHOWNORMAL)) > 32) return answer(reqId);
            return reject(reqId, "Couldn’t open the link in your browser.");
        }
        if (nativeCmd == "chooseExportFolder") {
            std::string selected;
            if (gWv.smoke) {
                selected = br::joinUtf8Path(gWv.outputRoot, "checks\\portrait\\exports\\Copies");
            } else if (!pickExportDirectory(gWv.hwnd, selected,
                gWv.exportFolder.empty() ? gWv.outputRoot.c_str() : gWv.exportFolder.c_str())) {
                return answer(reqId);
            }
            gWv.exportFolder = selected;
            return answer(reqId, "{\"folder\":\"" + jsonEscape(selected) + "\"}");
        }
        if (nativeCmd == "copyExport") {
            const auto layout = extractJsonStringField(msg, "layout");
            if (gWv.exportFolder.empty() || extractJsonStringField(msg, "folder") != gWv.exportFolder
                || (layout != "Vertical" && layout != "Landscape" && layout != "Square")) {
                return reject(reqId, "Choose an export folder again.");
            }
            return copyDesktopExport(reqId, layout);
        }
        if (nativeCmd == "addLibraryFolder") {
            if (gWv.agentRender || gWv.recording || gWv.importing || gWv.exporting.load()) {
                return reject(reqId, "Stop recording before changing folders.");
            }
            std::string selected;
            if (gWv.smoke) selected = br::joinUtf8Path(gWv.outputRoot, "checks\\portrait");
            else if (!pickTakeDirectory(gWv.hwnd, selected, gWv.outputRoot.c_str())) return answer(reqId);
            const auto body = "{\"command\":\"desktopLocations\",\"action\":\"add\",\"root\":\"" + jsonEscape(gWv.outputRoot) +
                "\",\"folder\":\"" + jsonEscape(selected) + "\"}";
            return postJsonToUi(bridgeReply(body, reqId));
        }
        if (nativeCmd == "chooseFolder") {
            if (gWv.recording) return reject(reqId, "Stop recording before changing folders.");
            std::string selected;
            if (!pickTakeDirectory(gWv.hwnd, selected, gWv.outputRoot.c_str())) return answer(reqId);
            if (gWv.outputRoot != selected) {
                const auto previous = jsonEscape(gWv.outputRoot);
                bridgeReply("{\"command\":\"desktopLocations\",\"action\":\"add\",\"brief\":true,\"root\":\"" +
                    previous + "\",\"folder\":\"" + previous + "\"}", {});
            }
            gWv.outputRoot = selected;
            const std::string request = "{\"command\":\"setRecordingsFolder\",\"folder\":\"" + jsonEscape(selected) + "\"}";
            bridgeReply(request, {});
            return answer(reqId, "{\"folder\":\"" + jsonEscape(selected) + "\"}");
        }
        if (nativeCmd == "recoverRecordings") return recoverRecordings(reqId);
        if (nativeCmd == "getInit") {
            if (gWv.agentRender) {
                std::ofstream(std::filesystem::path(br::utf8ToWide(gWv.outputRoot)) / L"render-started") << "ready";
            }
            wchar_t executable[32768] = {};
            GetModuleFileNameW(nullptr, executable, 32768);
            wchar_t phonePort[12]{};
            const DWORD portSize = gWv.smoke ? GetEnvironmentVariableW(L"BR_PHONE_TEST_PORT", phonePort, 12) : 0;
            const auto testPort = portSize && portSize < 12 ? _wtoi(phonePort) : 0;
            std::string reply = "{\"requestId\":\"" + jsonEscape(reqId)
                + "\",\"ok\":true,\"payload\":{\"phoneTestPort\":" + std::to_string(testPort) + ",\"outputRoot\":\"" + jsonEscape(gWv.outputRoot)
                + "\",\"agentExecutable\":\"" + jsonEscape(br::wideToUtf8(executable))
                + "\",\"agentRender\":" + (gWv.agentRender ? "true" : "false")
                + ",\"smoke\":" + (gWv.smoke ? "true" : "false")
                + ",\"portraitTest\":" + (gWv.smoke && br::fileExistsUtf8((gWv.outputRoot + "/checks/portrait/camera.mp4").c_str()) ? "true" : "false")
                + ",\"recoveryTest\":" + (gWv.smoke && GetEnvironmentVariableW(L"BR_RECOVERY_CHECK", nullptr, 0) ? "true" : "false")
                + ",\"privateDisplay\":" + (gWv.captureTestPid ? "true" : "false")
                + ",\"floatingControls\":" + (gWv.floatingControls ? "true" : "false")
                + ",\"canStopGlobally\":" + (gWv.globalShortcut ? "true" : "false")
                + ",\"recording\":" + (gWv.recording ? "true" : "false")
                + ",\"lastTake\":\"" + jsonEscape(gWv.lastTake)
                + "\",\"targets\":" + (gWv.agentRender ? "[]" : buildTargetsJson()) + "}}";
            postJsonToUi(reply);
            return;
        }
        if (nativeCmd == "devices") return answer(reqId, devicesJson());
        if (nativeCmd == "cameraControls") return cameraSettings(reqId, msg);
        if (nativeCmd == "listTargets") {
            std::string reply = "{\"requestId\":\"" + jsonEscape(reqId)
                + "\",\"ok\":true,\"payload\":{\"targets\":" + buildTargetsJson() + "}}";
            postJsonToUi(reply);
            return;
        }
        if (nativeCmd == "setSceneStyle") {
            const auto scene = JsonObject::Parse(winrt::to_hstring(msg));
            gWv.style = readStyle(scene, defaultStudioStyle());
            gWv.recipe = readRecipe(scene);
            playerSetRecipe(gWv.recipe);
            br_player_set_style(&gWv.style);
            recomposePausedFrameIfOpen();
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"updated\":true}}");
            return;
        }
        if (nativeCmd == "startPreview") {
            if (gWv.recording || gWv.playbackOpen) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Busy\"}");
                return;
            }
            const auto source = JsonObject::Parse(winrt::to_hstring(msg));
            const int targetIdx = static_cast<int>(source.GetNamedNumber(L"targetIndex", -1));
            if (targetIdx >= 0 && static_cast<size_t>(targetIdx) >= gWv.targets.size()) {
                return reject(reqId, "Choose an available screen or window.");
            }
            const bool cam = source.GetNamedBoolean(L"camera", false);
            gWv.style = readStyle(source, defaultStudioStyle());
            int monitorIdx = gWv.monitor;
            void* hwndTarget = nullptr;
            if (targetIdx >= 0 && static_cast<size_t>(targetIdx) < gWv.targets.size()) {
                const auto& t = gWv.targets[static_cast<size_t>(targetIdx)];
                monitorIdx = t.monitorIndex;
                hwndTarget = t.hwnd;
            }
            auto options = captureOptions(source);
            if (gWv.smoke) {
                traceStudioCheck("Preview source camera=" + std::to_string(cam) + " screen=" + std::to_string(options.screen)
                    + " phone=" + std::to_string(options.cameraId.rfind("iphone:", 0) == 0)
                    + " extra=" + std::to_string(options.extraCameraIds.size()) + "/" + std::to_string(options.extraMicrophoneIds.size()));
            }
            if (gWv.smoke && !(cam ? isolatedPhoneTest(options) : isTestWindow(hwndTarget))) {
                return reject(reqId, "Choose the isolated test source.");
            }
            if (options.region.selected() && !options.region.valid()) return reject(reqId, "Choose an area inside this screen or window.");
            options.previewRecipe = readRecipe(source);
            if (startDesktopPreview(monitorIdx, hwndTarget, cam, options) == 0) {
                gWv.previewActive = true;
                gWv.previewSince = GetTickCount64();
                gWv.previewDeadline = gWv.previewSince + 10000;
                updateFrameTimer();
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"previewing\":true}}");
            } else {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Preview unavailable\"}");
            }
            return;
        }
        if (nativeCmd == "stopPreview") {
            gWv.previewActive = false;
            br_preview_stop();
            updateFrameTimer();
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"previewing\":false}}");
            return;
        }
        if (nativeCmd == "openTakePlayback") {
            if (gWv.previewActive) {
                gWv.previewActive = false;
                br_preview_stop();
            }
            std::string dir = extractJsonStringField(msg, "directory");
            if (dir.empty()) dir = gWv.lastTake;
            const auto scene = JsonObject::Parse(winrt::to_hstring(msg));
            gWv.style = readStyle(scene, defaultStudioStyle());
            gWv.recipe = readRecipe(scene);
            unsigned int w = 0, h = 0;
            if (!openTakeIntoPlayer(dir, w, h)) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(br_capture_last_error()) + "\"}");
                return;
            }
            const double durSec = static_cast<double>(br_player_duration_hns()) / 10000000.0;
            const auto& audioSrc = !gWv.activeMicPath.empty() ? gWv.activeMicPath : gWv.activeSysPath;
            char durBuf[32];
            std::snprintf(durBuf, sizeof(durBuf), "%.3f", durSec);
            postJsonToUi(
                "{\"requestId\":\"" + jsonEscape(reqId)
                + "\",\"ok\":true,\"payload\":{\"opened\":true,\"width\":" + std::to_string(w)
                + ",\"height\":" + std::to_string(h)
                + ",\"durationSec\":" + durBuf
                + ",\"hasCamera\":" + (!gWv.activeCameraPath.empty() ? "true" : "false")
                + ",\"hasAudio\":" + (!audioSrc.empty() ? "true" : "false")
                + ",\"peaks\":[]}}"
            );
            return;
        }
        if (nativeCmd == "seekTake") {
            if (!gWv.playbackOpen) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"No take open\"}");
                return;
            }
            const double sec = extractJsonDoubleField(msg, "timeSec", 0.0);
            const int64_t targetHns = static_cast<int64_t>((std::max)(0.0, sec) * 10000000.0);
            if (br_player_seek(targetHns) != 0) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Seek failed\"}");
                return;
            }
            gWv.playbackEnded = false;
            if (!gWv.playing) {
                // Decode and push the exact target frame immediately while paused.
                if (gWv.frameBuf.size() < 1920u * 1080u * 4u) {
                    gWv.frameBuf.resize(1920u * 1080u * 4u);
                }
                unsigned int w = 0, h = 0;
                int64_t takeHns = targetHns;
                int ended = 0;
                int tickRc = br_player_tick(
                    gWv.frameBuf.data(),
                    static_cast<unsigned int>(gWv.frameBuf.size()),
                    &w,
                    &h,
                    &takeHns,
                    &ended
                );
                if (tickRc != 0 && !ended && w >= 2 && h >= 2) {
                    const size_t needed = static_cast<size_t>(w) * h * 4;
                    if (needed <= kMaxFrameBytes) {
                        gWv.frameBuf.resize(needed);
                        tickRc = br_player_tick(
                            gWv.frameBuf.data(),
                            static_cast<unsigned int>(gWv.frameBuf.size()),
                            &w,
                            &h,
                            &takeHns,
                            &ended
                        );
                    }
                }
                if (tickRc == 0 && w >= 2 && h >= 2) {
                    pushFrameToUi(gWv.frameBuf.data(), w, h, "playback", static_cast<double>(takeHns) / 10000000.0);
                }
            }
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"seeked\":true}}");
            return;
        }
        if (nativeCmd == "reloadKeptRanges") {
            std::string dir = extractJsonStringField(msg, "directory");
            if (dir.empty()) dir = gWv.activeTakeDir;
            std::vector<br_kept_range> ranges;
            if (!dir.empty()) {
                br::readKeptRangesHNS(dir.c_str(), ranges);
            }
            br_player_set_ranges(
                ranges.empty() ? nullptr : ranges.data(),
                static_cast<int>(ranges.size())
            );
            postJsonToUi(
                "{\"requestId\":\"" + jsonEscape(reqId)
                + "\",\"ok\":true,\"payload\":{\"rangeCount\":" + std::to_string(ranges.size()) + "}}"
            );
            return;
        }
        if (nativeCmd == "setMonitor") {
            if (!playerSetMonitor(extractJsonDoubleField(msg, "speed", 1.0), extractJsonDoubleField(msg, "monitor", 1.0))) {
                return reject(reqId, "Invalid playback settings.");
            }
            return answer(reqId);
        }
        if (nativeCmd == "prepareVoice" || nativeCmd == "monitorVoice") {
            const auto root = JsonObject::Parse(winrt::to_hstring(msg));
            const auto dir = winrt::to_string(root.GetNamedString(L"directory", L""));
            if (dir != gWv.activeTakeDir || !gWv.playbackOpen || !gWv.voice)
                return reject(reqId, "Open a recording with a microphone first.");
            const auto voice = gWv.voice;
            if (nativeCmd == "monitorVoice") {
                const auto token = winrt::to_string(root.GetNamedString(L"token", L""));
                if (token == gWv.currentVoice) return answer(reqId);
                const auto path = voice->path(token);
                if (path.empty() || !playerSwitchMicrophone(path))
                    return reject(reqId, "Could not load the processed voice. Reopen this recording and try again.");
                gWv.currentVoice = token;
                return answer(reqId);
            }
            const auto job = winrt::to_string(root.GetNamedString(L"job", L""));
            const auto method = root.GetNamedString(L"method", L"noiseFilter");
            if (method != L"noiseFilter" && method != L"voiceIsolation") return reject(reqId, "Choose a supported microphone cleanup method.");
            const desktop_voice::Options options{root.GetNamedNumber(L"strength", -1.0),
                root.GetNamedBoolean(L"normalizesSpeech", true), root.GetNamedBoolean(L"enhancesVoice", false), method == L"voiceIsolation"};
            const auto hwnd = gWv.hwnd;
            std::thread([voice, options, reqId, job, hwnd] {
                auto post = [hwnd](std::string value) {
                    auto data = std::make_unique<std::string>(std::move(value));
                    if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(data.get()))) data.release();
                };
                std::string token;
                try {
                    int last = -1;
                    token = voice->prepare(options, [&](double value) {
                        const int percent = static_cast<int>(value * 100);
                        if (percent == last) return;
                        last = percent;
                        post("{\"event\":\"voiceProgress\",\"job\":\"" + jsonEscape(job) +
                             "\",\"value\":" + std::to_string(value) + "}");
                    });
                } catch (const std::exception&) {
                    token.clear();
                }
                std::string reply = "{\"requestId\":\"" + jsonEscape(reqId) + "\"";
                if (token.empty()) post(reply + ",\"ok\":false,\"error\":\"Could not process the microphone. Check free disk space.\"}");
                else post(reply + ",\"ok\":true,\"payload\":{\"token\":\"" + jsonEscape(token) + "\"}}");
            }).detach();
            return;
        }
        if (nativeCmd == "playPause") {
            if (!gWv.playbackOpen && !gWv.activeTakeDir.empty()) {
                unsigned int w = 0, h = 0;
                openTakeIntoPlayer(gWv.activeTakeDir, w, h);
            }
            if (!gWv.playbackOpen) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"No take open for playback\"}");
                return;
            }
            if (gWv.playbackEnded && !gWv.activeTakeDir.empty()) {
                unsigned int w = 0, h = 0;
                openTakeIntoPlayer(gWv.activeTakeDir, w, h);
            }
            if (!gWv.playing &&
                !playerSetMonitor(extractJsonDoubleField(msg, "speed", 1.0), extractJsonDoubleField(msg, "monitor", 1.0))) {
                return reject(reqId, "Could not start playback.");
            }
            gWv.playing = !gWv.playing;
            br_player_set_paused(gWv.playing ? 0 : 1);
            updateFrameTimer();
            postJsonToUi(
                "{\"requestId\":\"" + jsonEscape(reqId)
                + "\",\"ok\":true,\"payload\":{\"playing\":" + (gWv.playing ? "true" : "false") + "}}"
            );
            return;
        }
        if (nativeCmd == "closePlayback") {
            gWv.playing = false;
            gWv.playbackOpen = false;
            gWv.playbackEnded = false;
            br_player_close();
            if (gWv.voice) gWv.voice->cancel();
            gWv.voice.reset();
            gWv.currentVoice.clear();
            updateFrameTimer();
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"closed\":true}}");
            return;
        }
        if (nativeCmd == "revealInExplorer") {
            std::string target = extractJsonStringField(msg, "path");
            if (target.empty()) target = gWv.activeTakeDir.empty() ? gWv.outputRoot : gWv.activeTakeDir;
            if (!target.empty()) {
                std::wstring wide = br::utf8ToWide(target);
                std::error_code error;
                const auto file = br::utf8ToWide(extractJsonStringField(msg, "file"));
                if (!file.empty()) {
                    std::filesystem::path folder(wide);
                    const auto asset = folder / file;
                    if (file.find_first_of(L"/\\:") != std::wstring::npos || file == L"." || file == L".."
                        || !std::filesystem::is_regular_file(std::filesystem::symlink_status(asset, error))) {
                        return reject(reqId, "This recording file is unavailable.");
                    }
                    PIDLIST_ABSOLUTE identifier = nullptr;
                    HRESULT result = SHParseDisplayName(asset.c_str(), nullptr, &identifier, 0, nullptr);
                    if (SUCCEEDED(result) && identifier) result = SHOpenFolderAndSelectItems(identifier, 0, nullptr, 0);
                    CoTaskMemFree(identifier);
                    if (FAILED(result)) return reject(reqId, "Could not locate this file in Explorer.");
                    return answer(reqId);
                }
                if (target == gWv.outputRoot) std::filesystem::create_directories(wide, error);
                if (error || !std::filesystem::is_directory(wide, error)
                    || reinterpret_cast<INT_PTR>(ShellExecuteW(gWv.hwnd, L"open", wide.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) <= 32) {
                    postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Cannot open the recording folder\"}");
                    return;
                }
            }
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"opened\":true}}");
            return;
        }
        if (nativeCmd == "startRecording") {
            if (gWv.recording) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Already recording\"}");
                return;
            }
            if (gWv.previewActive) {
                gWv.previewActive = false;
                br_preview_stop();
            }
            if (gWv.playbackOpen) {
                gWv.playing = false;
                gWv.playbackOpen = false;
                br_player_close();
            }
            const auto source = JsonObject::Parse(winrt::to_hstring(msg));
            const int targetIdx = static_cast<int>(source.GetNamedNumber(L"targetIndex", -1));
            if (targetIdx >= 0 && static_cast<size_t>(targetIdx) >= gWv.targets.size()) {
                return reject(reqId, "Choose an available screen or window.");
            }
            const bool sys = source.GetNamedBoolean(L"systemAudio", true);
            const bool mic = source.GetNamedBoolean(L"mic", true);
            const bool cam = source.GetNamedBoolean(L"camera", false);
            gWv.style = readStyle(source, defaultStudioStyle());

            int monitorIdx = gWv.monitor;
            void* hwndTarget = nullptr;
            int cropX = 0, cropY = 0, cropW = 0, cropH = 0;
            if (targetIdx >= 0 && static_cast<size_t>(targetIdx) < gWv.targets.size()) {
                const auto& t = gWv.targets[static_cast<size_t>(targetIdx)];
                monitorIdx = t.monitorIndex;
                hwndTarget = t.hwnd;
                if (t.area) {
                    if (!pickCaptureArea(gWv.hwnd, monitorIdx, cropX, cropY, cropW, cropH)) {
                        postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Area selection cancelled\"}");
                        return;
                    }
                }
            }

            const auto recordingOptions = captureOptions(source);
            if (gWv.smoke && (mic || sys || !(cam ? isolatedPhoneTest(recordingOptions) : isTestWindow(hwndTarget)))) {
                return reject(reqId, "The test can record only its own source.");
            }
            if (recordingOptions.region.selected() && (!recordingOptions.region.valid() || cropW > 0 || targetIdx < 0)) {
                return reject(reqId, "Choose an area inside this screen or window.");
            }
            if (mic) br::primeMicrophoneConsent();
            if (targetIdx >= 0) br::primeGraphicsCaptureConsent(monitorIdx, hwndTarget);

            char takeDir[32768] = {};
            if (!gWv.prepare || gWv.prepare(
                    gWv.outputRoot.c_str(),
                    mic ? 1 : 0,
                    sys ? 1 : 0,
                    cam ? 1 : 0,
                    takeDir,
                    static_cast<int>(sizeof(takeDir)),
                    gWv.ctx) != 0) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(br_capture_last_error()) + "\"}");
                return;
            }

            const bool showUI = source.GetNamedBoolean(L"includesRecorderUI", false);
            if (showUI && !SetWindowDisplayAffinity(gWv.hwnd, WDA_NONE))
                return reject(reqId, "Windows could not include the recorder controls in this recording.");
            br::liveCapture.begin((mic || sys) && source.GetNamedBoolean(L"liveNotes", false),
                                  recordingOptions.screen && source.GetNamedBoolean(L"readsScreen", false));
            int rc = startDesktopCapture(
                takeDir,
                monitorIdx,
                sys ? 1 : 0,
                mic ? 1 : 0,
                cam ? 1 : 0,
                hwndTarget,
                cropX,
                cropY,
                cropW,
                cropH,
                recordingOptions
            );
            if (rc != 0) {
                br::excludeWindowFromCapture(gWv.hwnd);
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(br_capture_last_error()) + "\"}");
                return;
            }
            if (gWv.smoke) {
                wchar_t backend[64]{};
                GetEnvironmentVariableW(L"BR_TEST_WINDOW_BACKEND", backend, 64);
                traceStudioCheck("Test window recording backend: " + br::wideToUtf8(backend));
            }
            gWv.monitorRecording = false;
            gWv.previewDeadline = 0;
            gWv.recording = true;
            gWv.lastTake = takeDir;
            updateFrameTimer();
            if (gWv.floatingControls)
                RegisterHotKey(gWv.hwnd, kHotkeyControlsId, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'H');
            if (source.GetNamedBoolean(L"minimize", true)) ShowWindow(gWv.hwnd, SW_MINIMIZE);
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"recording\":true,\"takeDir\":\"" + jsonEscape(gWv.lastTake) + "\"}}");
            return;
        }
        if (nativeCmd == "refreshRecordingControls") {
            if (gWv.recording && gWv.compact && gWv.controller) {
                RECT box{};
                GetClientRect(gWv.hwnd, &box);
                traceStudioCheck("Refreshing controls after viewport " + extractJsonStringField(msg, "viewport"));
                gWv.controller->put_IsVisible(FALSE);
                RECT adjusted = box;
                ++adjusted.bottom;
                gWv.controller->put_Bounds(adjusted);
                gWv.controller->NotifyParentWindowPositionChanged();
                resizeWebView();
                gWv.controller->put_IsVisible(TRUE);
                RedrawWindow(gWv.hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
            }
            return answer(reqId);
        }
        if (nativeCmd == "recordingControls" || nativeCmd == "dragRecordingControls") {
            if (!gWv.recording) return reject(reqId, "No recording in progress.");
            if (nativeCmd == "dragRecordingControls") {
                if (gWv.compact) {
                    ReleaseCapture();
                    PostMessageW(gWv.hwnd, WM_NCLBUTTONDOWN, HTCAPTION, GetMessagePos());
                }
            } else {
                const auto mode = extractJsonStringField(msg, "mode");
                if (mode == "hidden" || mode == "window") {
                    restoreRecordingWindow();
                    if (mode == "hidden") ShowWindow(gWv.hwnd, SW_MINIMIZE);
                } else if ((mode != "large" && mode != "discreet" && mode != "notes" &&
                            mode != "smallPrompt" && mode != "largePrompt" && mode != "windows") || !gWv.floatingControls ||
                           !floatRecordingWindow(mode)) {
                    return reject(reqId, "Floating controls are unavailable for this display.");
                }
                if (gWv.compact) {
                    RECT box{};
                    GetClientRect(gWv.hwnd, &box);
                    return answer(reqId, "{\"width\":" + std::to_string(box.right) +
                        ",\"height\":" + std::to_string(box.bottom) + "}");
                }
            }
            return answer(reqId, "{}");
        }
        if (nativeCmd == "recordingWindows" || nativeCmd == "switchWindow") {
            return chooseRecordingWindow(reqId, JsonObject::Parse(winrt::to_hstring(msg)), nativeCmd == "switchWindow");
        }
        if (nativeCmd == "pauseRecording" || nativeCmd == "recordingPosition") {
            if (!gWv.recording) return reject(reqId, "No recording in progress.");
            if (nativeCmd == "pauseRecording") {
                return answer(reqId, toggleCapturePause() ? "{\"paused\":true}" : "{\"paused\":false}");
            }
            return answer(reqId, "{\"time\":" + std::to_string(captureSeconds()) + "}");
        }
        if (nativeCmd == "monitorRecording") {
            if (!gWv.recording) return answer(reqId);
            const auto render = JsonObject::Parse(winrt::to_hstring(msg));
            gWv.monitorRecording = render.GetNamedBoolean(L"enabled", false);
            if (gWv.monitorRecording) {
                gWv.style = readStyle(render, defaultStudioStyle());
                gWv.nextMonitorFrame = 0;
            }
            return answer(reqId);
        }
        if (nativeCmd == "liveScreen") {
            if (!gWv.recording) return answer(reqId);
            const auto frame = br::liveCapture.snapshot();
            std::string url;
            if (frame.bgra.empty() || !encodeBgraToJpegDataUrl(frame.bgra.data(), frame.width, frame.height,
                                                              1600, url)) return answer(reqId);
            return answer(reqId, "{\"time\":" + std::to_string(frame.time) + ",\"jpeg\":\"" +
                           url.substr(url.find(',') + 1) + "\"}");
        }
        if (nativeCmd == "liveAudio") {
            const auto packets = br::liveCapture.drain();
            if (!gWv.recording) br::liveCapture.begin(false, false);
            if (packets.empty()) return answer(reqId);
            std::string json = "{\"command\":\"liveNotes\",\"action\":\"ingest\",\"audio\":[";
            for (const auto& packet : packets) {
                if (json.back() != '[') json.push_back(',');
                json += "{\"source\":\"";
                json += packet.system ? "systemAudio" : "microphone";
                json += "\",\"start\":" + std::to_string(packet.start) + ",\"pcm\":\"" +
                    base64Encode(reinterpret_cast<const unsigned char*>(packet.pcm.data()),
                                 packet.pcm.size() * sizeof(std::int16_t)) + "\"}";
            }
            return postJsonToUi(bridgeReply(json + "]}", reqId));
        }
        if (nativeCmd == "stopRecording") {
            UnregisterHotKey(gWv.hwnd, kHotkeyControlsId);
            int rc = br_capture_stop();
            br::excludeWindowFromCapture(gWv.hwnd);
            restoreRecordingWindow();
            gWv.recording = false;
            updateFrameTimer();
            if (rc != 0) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(br_capture_last_error()) + "\"}");
                return;
            }
            postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":true,\"payload\":{\"recording\":false,\"takeDir\":\"" + jsonEscape(gWv.lastTake) + "\"}}");
            return;
        }
        if (nativeCmd == "audioLevels") {
            if (!gWv.playbackOpen || gWv.activeTakeDir != extractJsonStringField(msg, "directory"))
                return reject(reqId, "Open the recording before analyzing it.");
            const auto voice = gWv.voice;
            const auto token = extractJsonStringField(msg, "voiceToken");
            const auto audioSrc = extractJsonStringField(msg, "source") == "systemAudio" ? gWv.activeSysPath :
                (!token.empty() ? (voice ? voice->path(token) : std::string{}) :
                 (!gWv.activeMicPath.empty() ? gWv.activeMicPath : gWv.activeSysPath));
            if (audioSrc.empty()) return reject(reqId, "This recording has no audio.");
            const auto hwnd = gWv.hwnd;
            std::thread([hwnd, audioSrc, reqId, voice] {
                auto reply = std::make_unique<std::string>("{\"requestId\":\"" + jsonEscape(reqId) + "\"");
                constexpr int maxFrames = 24 * 3600 * 20;
                std::vector<float> rmsDb(maxFrames + 1);
                int count = 0;
                if (br_take_audio_rms_db(audioSrc.c_str(), rmsDb.data(), maxFrames + 1, &count) != 0 || count < 1) {
                    *reply += ",\"ok\":false,\"error\":\"Could not read the recording’s audio levels.\"}";
                } else if (count > maxFrames) {
                    *reply += ",\"ok\":false,\"error\":\"Choose a recording shorter than 24 hours.\"}";
                } else {
                    reply->reserve(static_cast<size_t>(count) * 7 + 128);
                    *reply += ",\"ok\":true,\"payload\":{\"rmsDb\":[";
                    char num[24];
                    for (int i = 0; i < count; ++i) {
                        if (i) *reply += ',';
                        std::snprintf(num, sizeof(num), "%.1f", rmsDb[i]);
                        *reply += num;
                    }
                    *reply += "]}}";
                }
                if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
            }).detach();
            return;
        }
        if (nativeCmd == "previewCuts") {
            if (!gWv.playbackOpen || gWv.activeTakeDir != extractJsonStringField(msg, "directory"))
                return reject(reqId, "Open the recording before previewing it.");
            std::vector<br_kept_range> ranges;
            try {
                const auto root = JsonObject::Parse(winrt::to_hstring(msg));
                for (auto value : root.GetNamedArray(L"keptRanges")) {
                    const auto range = value.GetObject();
                    const auto start = range.GetNamedNumber(L"takeStart");
                    const auto end = range.GetNamedNumber(L"takeEnd");
                    if (!(start >= 0 && end > start && end <= 86400))
                        return reject(reqId, "Invalid preview range.");
                    const auto a = std::llround(start * 1e7), b = std::llround(end * 1e7);
                    if (a >= b || (!ranges.empty() && a < ranges.back().take_end_hns))
                        return reject(reqId, "Invalid preview range.");
                    ranges.push_back({a, b});
                }
            } catch (...) {
                return reject(reqId, "Could not read the preview ranges.");
            }
            if (ranges.empty() || br_player_set_ranges(ranges.data(), static_cast<int>(ranges.size())) != 0)
                return reject(reqId, "Could not preview these edits.");
            return answer(reqId, "{}");
        }
        if (nativeCmd == "transcribeTake") {
            if (gWv.transcribing.exchange(true)) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Transcription already in progress\"}");
                return;
            }
            auto reject = [&](const std::string& reason) {
                gWv.transcribing.store(false);
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(reason) + "\"}");
            };
            const auto dir = extractJsonStringField(msg, "directory");
            const bool active = gWv.playbackOpen && !dir.empty() && dir == gWv.activeTakeDir;
            std::string microphone = gWv.activeMicPath;
            std::string system = gWv.activeSysPath;
            if (!active) {
                std::error_code error;
                const auto folder = std::filesystem::path(br::utf8ToWide(dir));
                const auto attributes = GetFileAttributesW(folder.c_str());
                if (!extractJsonBoolField(msg, "automatic", false) || attributes == INVALID_FILE_ATTRIBUTES ||
                    (attributes & FILE_ATTRIBUTE_REPARSE_POINT) || folder.filename().wstring().rfind(L"take-", 0) != 0 ||
                    !std::filesystem::equivalent(folder.parent_path(), std::filesystem::path(br::utf8ToWide(gWv.outputRoot)), error)) {
                    reject("Select the recording to transcribe.");
                    return;
                }
                microphone = br::joinUtf8Path(dir, "audio.m4a");
                system = br::joinUtf8Path(dir, "system-audio.m4a");
            }
            const auto source = extractJsonStringField(msg, "audioSource");
            const auto prompt = JsonObject::Parse(winrt::to_hstring(msg)).GetNamedString(L"prompt", L"");
            if (prompt.size() > 8000) {
                reject("Shorten the vocabulary in Settings.");
                return;
            }
            std::vector<desktop_speech::Track> tracks;
            if ((source.empty() || source == "auto" || source == "microphone") && br::fileExistsUtf8(microphone.c_str())) {
                tracks.push_back({"microphone", microphone});
            }
            if ((source.empty() || source == "auto" || source == "systemAudio") && br::fileExistsUtf8(system.c_str())) {
                tracks.push_back({"systemAudio", system});
            }
            if (tracks.empty()) {
                reject("This recording has no audio for the selected source. Change the source in Settings.");
                return;
            }
            for (const auto& track : tracks) {
                const auto attrs = GetFileAttributesW(br::utf8ToWide(track.path).c_str());
                if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_REPARSE_POINT)) {
                    reject("Keep the audio inside the original recording.");
                    return;
                }
            }
            const auto whisperExe = findWhisperExe();
            auto modelPath = findWhisperModel();
            const auto detector = std::filesystem::path(modelPath).parent_path() / L"ggml-silero-v6.2.0.bin";
            const auto selected = JsonObject::Parse(winrt::to_hstring(msg)).GetNamedString(L"modelPath", L"");
            if (!selected.empty()) {
                std::vector<wchar_t> local(32768);
                const auto count = GetEnvironmentVariableW(L"LOCALAPPDATA", local.data(), static_cast<DWORD>(local.size()));
                const auto model = std::filesystem::path(selected.c_str());
                const auto file = model.filename().wstring();
                const auto attributes = GetFileAttributesW(model.c_str());
                std::error_code error;
                if (!count || count >= local.size() || attributes == INVALID_FILE_ATTRIBUTES ||
                    (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
                    (file != L"ggml-medium-q5_0.bin" && file != L"ggml-large-v3-turbo-q5_0.bin" && file != L"ggml-large-v3-q5_0.bin") ||
                    !std::filesystem::equivalent(model.parent_path(), std::filesystem::path(local.data()) / L"BlitzRecorder" / L"Speech", error)) {
                    reject("Choose a downloaded speech model in Settings.");
                    return;
                }
                modelPath = model.wstring();
            }
            std::error_code detectorError;
            if (whisperExe.empty() || modelPath.empty() || !std::filesystem::is_regular_file(detector, detectorError)) {
                reject("Local transcription files are missing. Reinstall BlitzRecorder to restore them.");
                return;
            }
            auto language = extractJsonStringField(msg, "language");
            if (language.empty()) language = "auto";
            if (language != "auto" && (language.size() < 2 || language.size() > 3 ||
                    language.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != std::string::npos)) {
                reject("Choose a supported transcription language.");
                return;
            }
            if (modelPath.find(L".en.bin") != std::wstring::npos) language = "en";
            const double durSec = active ? static_cast<double>(br_player_duration_hns()) / 10000000.0
                : extractJsonDoubleField(msg, "duration", 0);
            if (!std::isfinite(durSec) || durSec <= 0) {
                reject("Open the recording before generating a transcript.");
                return;
            }
            const HWND targetHwnd = gWv.hwnd;
            const desktop_speech::Options options{whisperExe, modelPath, detector.wstring(), br::utf8ToWide(language),
                                                  std::wstring(prompt.c_str(), prompt.size()), durSec};
            const bool twoSpeakers = extractJsonStringField(msg, "speakerCount") == "two";
            std::thread([dir, tracks, options, reqId, targetHwnd, twoSpeakers]() {
                auto finishWith = [&](const std::string& json) {
                    {
                        std::lock_guard<std::mutex> lock(gWv.transcribeMu);
                        gWv.lastTranscribe.requestId = reqId;
                        gWv.lastTranscribe.replyJson = json;
                    }
                    gWv.transcribing.store(false);
                    if (targetHwnd && IsWindow(targetHwnd)) {
                        PostMessageW(targetHwnd, kWmTranscribeDone, 0, 0);
                    }
                };

                desktop_speech::Session session;
                std::string results;
                for (const auto& track : tracks) {
                    const auto error = session.transcribe({options, track});
                    if (!error.empty()) {
                        finishWith("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"" + jsonEscape(error) + "\"}");
                        return;
                    }
                    if (!results.empty()) results += ",";
                    results += "{\"audioSource\":\"" + track.source + "\",\"audioPath\":\"" + jsonEscape(session.wavPath)
                        + "\",\"whisperJsonPath\":\"" + jsonEscape(session.outJson)
                        + "\",\"voicePath\":\"" + jsonEscape(session.voicePath) + "\"}";
                }
                std::string bridgeReq = "{\"command\":\"importWhisperJson\",\"directory\":\"" + jsonEscape(dir)
                    + "\",\"speakerCount\":\"" + (twoSpeakers ? "two" : "automatic")
                    + "\",\"whisperSources\":[" + results + "],\"duration\":" + std::to_string(options.duration) + "}";
                finishWith(bridgeReply(bridgeReq, reqId));
            }).detach();
            return;
        }
        if (nativeCmd == "exportTake") {
            if (gWv.exporting.exchange(true)) {
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Export already in progress\"}");
                return;
            }
            std::string dir = extractJsonStringField(msg, "directory");
            if (dir.empty()) dir = !gWv.activeTakeDir.empty() ? gWv.activeTakeDir : gWv.lastTake;
            if (dir.empty()) {
                gWv.exporting.store(false);
                postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"No take selected\"}");
                return;
            }
            const auto root = JsonObject::Parse(winrt::to_hstring(msg));
            const auto exportStyle = readStyle(root, defaultStudioStyle());
            auto recipe = readRecipe(root);
            const auto voiceToken = winrt::to_string(root.GetNamedString(L"voiceToken", L""));
            const auto voice = gWv.voice;
            if (!voiceToken.empty() || root.GetNamedBoolean(L"needsVoice", false)) {
                if (dir != gWv.activeTakeDir || !voice || voiceToken.empty() ||
                    (recipe.processedMicrophone = voice->path(voiceToken)).empty()) {
                    gWv.exporting.store(false);
                    return reject(reqId, "Reopen this recording to finish cleaning the microphone.");
                }
            }
            if (!loadTitles(root, recipe.titles) || !loadCaptionLayer(root, dir, recipe.captions)) {
                gWv.exporting.store(false);
                return reject(reqId, "Could not render the overlay text. Check the text or export resolution.");
            }
            recipe.progress = [](int percent) {
                PostMessageW(gWv.hwnd, kWmExportProgress, static_cast<WPARAM>(percent), 0);
            };
            const HWND targetHwnd = gWv.hwnd;
            std::thread([dir, exportStyle, recipe = std::move(recipe), reqId, targetHwnd, voice]() {
                std::string screen = br::joinUtf8Path(dir, "screen.mp4");
                if (!br::fileExistsUtf8(screen.c_str())) {
                    std::string mov = br::joinUtf8Path(dir, "screen.mov");
                    screen = br::fileExistsUtf8(mov.c_str()) ? mov : "";
                }
                std::string cam = br::joinUtf8Path(dir, "camera.mp4");
                if (!br::fileExistsUtf8(cam.c_str())) {
                    std::string mov = br::joinUtf8Path(dir, "camera.mov");
                    cam = br::fileExistsUtf8(mov.c_str()) ? mov : "";
                }
                const auto extension = "." + recipe.outputFormat;
                auto out = br::joinUtf8Path(dir, ("export" + extension).c_str());
                for (int index = 2; br::fileExistsUtf8(out.c_str()); ++index) {
                    out = br::joinUtf8Path(dir, ("export-" + std::to_string(index) + extension).c_str());
                }
                const auto pending = br::joinUtf8Path(dir, (".studio-" + std::to_string(GetCurrentProcessId()) +
                    "-" + std::to_string(GetTickCount64()) + ".mp4").c_str());
                std::int64_t framesWritten = 0;
                int rc = composeTakeFilesStyledCaptioned(
                    screen.empty() ? nullptr : screen.c_str(),
                    cam.empty() ? nullptr : cam.c_str(),
                    pending.c_str(),
                    &exportStyle,
                    nullptr,
                    recipe,
                    &framesWritten
                );
                VideoInfo output;
                bool verified = false;
                if (rc == 0 && recipe.portableEncoder()) {
                    output.width = exportStyle.canvas_width;
                    output.height = exportStyle.canvas_height;
                    output.fps = recipe.fps;
                    output.duration = static_cast<double>(framesWritten) / recipe.fps;
                    verified = desktop_muxer::verify(br::utf8ToWide(pending), output.duration);
                } else if (rc == 0) {
                    verified = readVideoInfo(pending.c_str(), output, 0);
                }
                if (rc == 0 && (!verified || output.width < 2 || output.height < 2 ||
                                output.fps <= 0 || output.duration <= 0 ||
                                (recipe.editedDuration > 0 && std::abs(output.duration - recipe.outputDuration()) > 0.25))) {
                    br::setLastError("Could not verify the exported video. Check the source files and retry.");
                    rc = 1;
                }
                if (rc == 0 && !MoveFileExW(br::utf8ToWide(pending).c_str(), br::utf8ToWide(out).c_str(),
                                             MOVEFILE_WRITE_THROUGH)) {
                    br::setLastError("Could not save the export. Check the recording folder and retry.", HRESULT_FROM_WIN32(GetLastError()));
                    rc = 1;
                }
                if (rc != 0) DeleteFileW(br::utf8ToWide(pending).c_str());
                {
                    std::lock_guard<std::mutex> lock(gWv.exportMu);
                    gWv.lastExport.requestId = reqId;
                    gWv.lastExport.ok = (rc == 0);
                    gWv.lastExport.outputPath = out;
                    gWv.lastExport.width = output.width;
                    gWv.lastExport.height = output.height;
                    gWv.lastExport.fps = static_cast<unsigned>(std::lround(output.fps));
                    gWv.lastExport.duration = output.duration;
                    gWv.lastExport.videoBitrate = recipe.videoBitrate;
                    gWv.lastExport.encoder = recipe.videoCodec == "prores" ? "ProRes 422" :
                        recipe.videoCodec == "hevc" ? "HEVC" : br_last_video_encoder();
                    gWv.lastExport.error = (rc == 0) ? "" : br_capture_last_error();
                }
                gWv.exporting.store(false);
                if (targetHwnd && IsWindow(targetHwnd)) {
                    PostMessageW(targetHwnd, kWmExportDone, 0, 0);
                }
            }).detach();
            return;
        }
        postJsonToUi("{\"requestId\":\"" + jsonEscape(reqId) + "\",\"ok\":false,\"error\":\"Unknown native command\"}");
        return;
    }

    const auto operation = extractJsonStringField(msg, "command");
    if (operation == "importWhisperJson") return reject(reqId, "Use local transcription.");
    if (operation == "voiceLibrary" || operation == "editTranscriptSpeaker") {
        const HWND hwnd = gWv.hwnd;
        std::thread([hwnd, msg, reqId] {
            auto reply = std::make_unique<std::string>(bridgeReply(msg, reqId));
            if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
        }).detach();
        return;
    }
    if (operation == "desktopLocations") {
        const auto action = extractJsonStringField(msg, "action");
        if (gWv.agentRender || gWv.recording || (action != "review" && action != "include" && action != "remove")) {
            return reject(reqId, "Choose a library folder from Settings.");
        }
        auto command = JsonObject::Parse(winrt::to_hstring(msg));
        command.SetNamedValue(L"root", winrt::Windows::Data::Json::JsonValue::CreateStringValue(winrt::to_hstring(gWv.outputRoot)));
        const auto input = winrt::to_string(command.Stringify());
        const HWND hwnd = gWv.hwnd;
        std::thread([hwnd, input, reqId] {
            auto reply = std::make_unique<std::string>(bridgeReply(input, reqId));
            if (PostMessageW(hwnd, kWmMediaDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
        }).detach();
        return;
    }
    if (operation == "libraryTrash") {
        if (gWv.recording || gWv.exporting.load() || gWv.importing) return reject(reqId, "A media job is already running.");
        auto command = JsonObject::Parse(winrt::to_hstring(msg));
        command.SetNamedValue(L"root", winrt::Windows::Data::Json::JsonValue::CreateStringValue(winrt::to_hstring(gWv.outputRoot)));
        return postJsonToUi(bridgeReply(winrt::to_string(command.Stringify()), reqId));
    }
    if (operation == "hosting") {
        if (gWv.hosting) return reject(reqId, "A sharing request is already in progress.");
        gWv.hosting = true;
        const HWND hwnd = gWv.hwnd;
        std::thread([hwnd, msg, reqId] {
            auto reply = std::make_unique<std::string>(bridgeReply(msg, reqId));
            if (PostMessageW(hwnd, kWmHostingDone, 0, reinterpret_cast<LPARAM>(reply.get()))) reply.release();
        }).detach();
        return;
    }
    postJsonToUi(bridgeReply(msg, reqId));
}

void resizeWebView() {
    if (!gWv.controller || !gWv.hwnd) return;
    RECT bounds{};
    GetClientRect(gWv.hwnd, &bounds);
    if (gWv.smoke && !gWv.compact) bounds = RECT{0, 0, 1380, 860};
    const auto hr = gWv.controller->put_Bounds(bounds);
    if (gWv.smoke) traceStudioCheck("WebView bounds " + std::to_string(bounds.right) + "x" + std::to_string(bounds.bottom)
                                   + " status " + std::to_string(hr));
}

LRESULT CALLBACK webViewWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_GETMINMAXINFO: {
            if (gWv.compact) return DefWindowProcW(hwnd, msg, wp, lp);
            auto* limits = reinterpret_cast<MINMAXINFO*>(lp);
            const auto dpi = GetDpiForWindow(hwnd);
            RECT minimum{0, 0, MulDiv(850, dpi, 96), MulDiv(540, dpi, 96)};
            AdjustWindowRectExForDpi(&minimum, WS_OVERLAPPEDWINDOW, FALSE, 0, dpi);
            limits->ptMinTrackSize = {minimum.right - minimum.left, minimum.bottom - minimum.top};
            return 0;
        }
        case kWmRestoreEditor:
            if (gWv.controller && !gWv.compact) {
                gWv.controller->NotifyParentWindowPositionChanged();
                resizeWebView();
                gWv.controller->put_IsVisible(TRUE);
            }
            return 0;
        case WM_SIZE:
            resizeWebView();
            return 0;
        case WM_HOTKEY:
            if (static_cast<int>(wp) == kHotkeyControlsId) {
                if (gWv.recording) postJsonToUi("{\"event\":\"toggleControls\"}");
                return 0;
            }
            if (static_cast<int>(wp) == kHotkeyRecordId) {
                if (gWv.recording) postJsonToUi("{\"event\":\"stopShortcut\"}");
                return 0;
            }
            return 0;
        case WM_TIMER:
            if (wp == kFrameTimerId) {
                pumpLiveOrPlaybackFrame();
                return 0;
            }
            return 0;
        case kWmMediaDone: {
            std::unique_ptr<std::string> reply(reinterpret_cast<std::string*>(lp));
            if (gWv.smoke) traceStudioCheck("Replied " + extractJsonStringField(*reply, "requestId"));
            postJsonToUi(*reply);
            return 0;
        }
        case kWmHostingDone: {
            std::unique_ptr<std::string> reply(reinterpret_cast<std::string*>(lp));
            gWv.hosting = false;
            postJsonToUi(*reply);
            return 0;
        }
        case kWmImportDone: {
            std::unique_ptr<std::string> reply(reinterpret_cast<std::string*>(lp));
            gWv.importing = false;
            postJsonToUi(*reply);
            return 0;
        }
        case kWmExportProgress:
            postJsonToUi("{\"event\":\"progress\",\"value\":" + std::to_string(wp / 100.0) + "}");
            return 0;
        case kWmExportDone: {
            traceStudioCheck("Export finished");
            ExportResult res;
            {
                std::lock_guard<std::mutex> lock(gWv.exportMu);
                res = gWv.lastExport;
            }
            if (res.ok) {
                postJsonToUi(
                    "{\"requestId\":\"" + jsonEscape(res.requestId)
                    + "\",\"ok\":true,\"payload\":{\"outputPath\":\"" + jsonEscape(res.outputPath)
                    + "\",\"encoder\":\"" + jsonEscape(res.encoder)
                    + "\",\"width\":" + std::to_string(res.width) + ",\"height\":" + std::to_string(res.height)
                    + ",\"framesPerSecond\":" + std::to_string(res.fps)
                    + ",\"videoBitrate\":" + std::to_string(res.videoBitrate)
                    + ",\"duration\":" + std::to_string(res.duration) + "}}"
                );
            } else {
                postJsonToUi(
                    "{\"requestId\":\"" + jsonEscape(res.requestId)
                    + "\",\"ok\":false,\"error\":\"" + jsonEscape(res.error) + "\"}"
                );
            }
            return 0;
        }
        case kWmTranscribeDone: {
            TranscribeResult res;
            {
                std::lock_guard<std::mutex> lock(gWv.transcribeMu);
                res = gWv.lastTranscribe;
            }
            if (!res.replyJson.empty()) {
                postJsonToUi(res.replyJson);
            }
            return 0;
        }
        case WM_CLOSE:
            if (gWv.exporting.load() || gWv.transcribing.load() || gWv.importing || gWv.hosting) {
                postJsonToUi("{\"event\":\"mediaError\",\"error\":\"Wait for the media job to finish before closing BlitzRecorder.\"}");
                return 0;
            }
            UnregisterHotKey(hwnd, kHotkeyRecordId);
            UnregisterHotKey(hwnd, kHotkeyControlsId);
            KillTimer(hwnd, kFrameTimerId);
            if (gWv.previewActive) {
                br_preview_stop();
                gWv.previewActive = false;
            }
            if (gWv.recording) {
                br_capture_stop();
                gWv.recording = false;
            }
            if (gWv.previewActive) {
                gWv.previewActive = false;
                br_preview_stop();
            }
            if (gWv.playbackOpen) {
                br_player_close();
                gWv.playbackOpen = false;
                gWv.playing = false;
            }
            DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            traceStudioCheck("Closing WebView2");
            gWv.wicFactory.Reset();
            if (gWv.controller) gWv.controller->Close();
            gWv.webview.Reset();
            gWv.controller.Reset();
            PostQuitMessage(0);
            return 0;
        default:
            return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

std::wstring locateUiHtmlUri() {
    wchar_t exePath[MAX_PATH] = {};
    if (GetModuleFileNameW(nullptr, exePath, MAX_PATH) == 0) return {};
    std::filesystem::path dir = std::filesystem::path(exePath).parent_path();
    std::filesystem::path candidate = dir / L"ui" / L"index.html";
    if (!std::filesystem::exists(candidate)) {
        return {};
    }
    std::wstring pathStr = candidate.wstring();
    std::wstring uri = L"file:///";
    for (wchar_t ch : pathStr) {
        if (ch == L'\\') uri += L'/';
        else if (ch == L' ') uri += L"%20";
        else if (ch == L'#') uri += L"%23";
        else if (ch == L'%') uri += L"%25";
        else uri += ch;
    }
    return uri;
}

#endif  // BR_HAS_WEBVIEW2

}  // namespace

extern "C" double br_agent_video_duration(const char* path) {
#if defined(BR_HAS_WEBVIEW2) && BR_HAS_WEBVIEW2
    VideoInfo info;
    if (readVideoInfo(path, info, 0)) return info.duration;
#endif
    return 0;
}

extern "C" int br_agent_frame_jpeg(const char* path, double seconds, char* output, int capacity) {
#if defined(BR_HAS_WEBVIEW2) && BR_HAS_WEBVIEW2
    br::ComInit com;
    ComPtr<IWICImagingFactory> factory;
    VideoInfo info;
    std::string url;
    if (!output || capacity <= 0 || !std::isfinite(seconds) || seconds < 0 || seconds > 864000 ||
        FAILED(com.init(COINIT_APARTMENTTHREADED)) || !readVideoInfo(path, info, 0, seconds) ||
        !encodeBgraToJpegDataUrl(info.pixels.data(), info.width, info.height, 1280, url, factory)) return 1;
    const auto offset = url.find(',');
    if (offset == std::string::npos || url.size() - offset > static_cast<size_t>(capacity)) return 1;
    std::memcpy(output, url.c_str() + offset + 1, url.size() - offset);
    return 0;
#else
    return 1;
#endif
}

int runWebView2Studio(
    const char* outputRoot,
    int initialMonitor,
    br_prepare_take_fn prepare,
    void* ctx
) {
#if defined(BR_HAS_WEBVIEW2) && BR_HAS_WEBVIEW2
    std::wstring uiUri = locateUiHtmlUri();
    if (uiUri.empty()) {
        br::setLastError("WebView2 UI asset ui/index.html not staged");
        return 1;
    }

    HMODULE loader = LoadLibraryW(L"WebView2Loader.dll");
    if (!loader) {
        br::setLastError("WebView2Loader.dll not found next to BlitzRecorderWindows.exe");
        return 1;
    }
    auto createEnv = reinterpret_cast<CreateCoreWebView2EnvironmentWithOptionsFn>(
        GetProcAddress(loader, "CreateCoreWebView2EnvironmentWithOptions")
    );
    if (!createEnv) {
        FreeLibrary(loader);
        br::setLastError("WebView2Loader.dll missing CreateCoreWebView2EnvironmentWithOptions");
        return 1;
    }

    HRESULT comHr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    const bool didCoInit = SUCCEEDED(comHr);

    gWv.outputRoot = outputRoot ? outputRoot : "";
    gWv.agentRender = GetEnvironmentVariableW(L"BR_AGENT_RENDER", nullptr, 0) > 0 &&
        std::filesystem::path(br::utf8ToWide(gWv.outputRoot)).filename().wstring().rfind(L".BlitzRecorder-Render-", 0) == 0;
    gWv.smoke = GetEnvironmentVariableW(L"BR_STUDIO_SMOKE", nullptr, 0) > 0;
    if (gWv.smoke) {
        wchar_t pid[24] = {};
        const DWORD length = GetEnvironmentVariableW(L"BR_CAPTURE_CHECK_PID", pid, 24);
        if (length && length < 24) gWv.captureTestPid = wcstoul(pid, nullptr, 10);
        SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
            L"--force-device-scale-factor=1 --disable-gpu --disable-backgrounding-occluded-windows --disable-lcd-text --disable-renderer-backgrounding "
            L"--disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion");
    }
    gWv.uiSource = uiUri;
    traceStudioCheck("Starting WebView2");
    gWv.monitor = initialMonitor;
    gWv.prepare = prepare;
    gWv.ctx = ctx;
    gWv.recording = false;
    gWv.playbackOpen = false;
    gWv.playing = false;
    gWv.playbackEnded = false;
    gWv.style = defaultStudioStyle();
    gWv.exporting.store(false);

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = webViewWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = CreateSolidBrush(RGB(14, 14, 16));
    wc.lpszClassName = L"BlitzRecorderWebView2Window";
    RegisterClassExW(&wc);

    HWND hwnd = CreateWindowExW(
        0,
        wc.lpszClassName,
        L"BlitzRecorder",
        WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        1380,
        860,
        nullptr,
        nullptr,
        wc.hInstance,
        nullptr
    );
    if (!hwnd) {
        if (didCoInit) CoUninitialize();
        FreeLibrary(loader);
        br::setLastError("CreateWindowExW failed for WebView2 studio");
        return 1;
    }
    gWv.hwnd = hwnd;

    // Enable Windows 11 dark titlebar to match BlitzRecorder's obsidian #0E0E10 chrome.
    BOOL darkMode = TRUE;
    DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &darkMode, sizeof(darkMode));
    br::excludeWindowFromCapture(hwnd);
    DWORD affinity = 0;
    gWv.floatingControls = gWv.captureTestPid != 0 || (GetWindowDisplayAffinity(hwnd, &affinity) && affinity == 0x11);
    gWv.globalShortcut = !gWv.agentRender && RegisterHotKey(hwnd, kHotkeyRecordId, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, 'R');

    bool envReady = false;
    bool envFailed = false;
    std::filesystem::path profile;
    wchar_t localApp[MAX_PATH]{};
    const DWORD size = GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
    if (!gWv.smoke && size > 0 && size < MAX_PATH) {
        profile = std::filesystem::path(localApp) / L"BlitzRecorder" / L"Browser";
    }
    HRESULT hr = createEnv(
        nullptr,
        profile.empty() ? nullptr : profile.c_str(),
        nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [&](HRESULT result, ICoreWebView2Environment* env) -> HRESULT {
                if (FAILED(result) || !env) {
                    br::setLastError("Could not start Microsoft Edge WebView2", result);
                    envFailed = true;
                    PostMessageW(hwnd, WM_CLOSE, 0, 0);
                    return S_OK;
                }
                return env->CreateCoreWebView2Controller(
                    hwnd,
                    Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                        [&](HRESULT ctrlHr, ICoreWebView2Controller* controller) -> HRESULT {
                            if (FAILED(ctrlHr) || !controller) {
                                br::setLastError("Could not open the editor window", ctrlHr);
                                envFailed = true;
                                PostMessageW(hwnd, WM_CLOSE, 0, 0);
                                return S_OK;
                            }
                            gWv.controller = controller;
                            gWv.controller->get_CoreWebView2(&gWv.webview);
                            resizeWebView();

                            if (gWv.webview) {
                                EventRegistrationToken token{};
                                gWv.webview->add_NavigationStarting(
                                    Callback<ICoreWebView2NavigationStartingEventHandler>(
                                        [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
                                            LPWSTR uri = nullptr;
                                            const bool allowed = SUCCEEDED(args->get_Uri(&uri)) && uri
                                                && _wcsicmp(uri, gWv.uiSource.c_str()) == 0;
                                            CoTaskMemFree(uri);
                                            if (!allowed) args->put_Cancel(TRUE);
                                            return S_OK;
                                        }
                                    ).Get(), &token);
                                gWv.webview->add_WebMessageReceived(
                                    Callback<ICoreWebView2WebMessageReceivedEventHandler>(
                                        [](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
                                            LPWSTR source = nullptr;
                                            const bool local = SUCCEEDED(args->get_Source(&source)) && source
                                                && _wcsicmp(source, gWv.uiSource.c_str()) == 0;
                                            CoTaskMemFree(source);
                                            if (!local) return S_OK;
                                            LPWSTR raw = nullptr;
                                            if (SUCCEEDED(args->get_WebMessageAsJson(&raw)) && raw) {
                                                std::string utf8 = br::wideToUtf8(raw);
                                                CoTaskMemFree(raw);
                                                try {
                                                    handleWebMessage(utf8);
                                                } catch (const winrt::hresult_error&) {
                                                    if (extractJsonStringField(utf8, "nativeCommand") == "exportTake") {
                                                        gWv.exporting.store(false);
                                                    }
                                                    reject(extractJsonStringField(utf8, "requestId"), "Could not read the desktop edit.");
                                                }
                                            }
                                            return S_OK;
                                        }
                                    ).Get(),
                                    &token
                                );
                                traceStudioCheck("Loading Studio");
                                if (FAILED(gWv.webview->Navigate(uiUri.c_str()))) {
                                    envFailed = true;
                                    PostMessageW(hwnd, WM_CLOSE, 0, 0);
                                    return S_OK;
                                }
                            }
                            envReady = true;
                            if (!gWv.agentRender) {
                                ShowWindow(hwnd, SW_SHOW);
                                UpdateWindow(hwnd);
                            }
                            return S_OK;
                        }
                    ).Get()
                );
            }
        ).Get()
    );

    if (FAILED(hr)) {
        DestroyWindow(hwnd);
        if (didCoInit) CoUninitialize();
        FreeLibrary(loader);
        br::setLastError("CreateCoreWebView2EnvironmentWithOptions failed", hr);
        return 1;
    }

    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }

    if (didCoInit) CoUninitialize();
    FreeLibrary(loader);
    return (envReady && !envFailed) ? 0 : 1;
#else
    (void)outputRoot;
    (void)initialMonitor;
    (void)prepare;
    (void)ctx;
    br::setLastError("WebView2 SDK not present at build time");
    return 1;
#endif
}

#else
[[maybe_unused]] static int br_windows_capture_tu_webview2 = 0;
#endif
