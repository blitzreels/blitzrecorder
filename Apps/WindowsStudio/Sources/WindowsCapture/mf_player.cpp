#if defined(_WIN32)

#include "mf_player.h"
#include "desktop_background.h"

#include "capture_common.h"
#include "mf_rgb32.h"
#include "playback_tempo.h"
#include "music_track.h"
#include <chrono>

#include "compose_export.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <objbase.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <wrl/client.h>

namespace {

constexpr UINT kRate = 48000;
constexpr UINT kChannels = 2;

struct VideoStream {
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    UINT width = 0;
    UINT height = 0;
    std::vector<std::uint8_t> lastFrame;
    LONGLONG lastTime = -1;
    LONGLONG seekTarget = -1;
    LONGLONG validUntil = 0;
};

struct AudioStream {
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    StereoTempo tempo;
    LONGLONG start = 0;
    bool ended = false;
};

struct Player {
    VideoStream screen;
    VideoStream camera;
    CameraAngles angles;
    AudioStream mic;
    AudioStream systemAudio;
    MusicTrack music;
    StereoTempo musicQueue;
    Microsoft::WRL::ComPtr<IAudioClient> render;
    Microsoft::WRL::ComPtr<IAudioRenderClient> renderClient;
    UINT32 renderBufferFrames = 0;
    std::vector<br_kept_range> ranges;
    size_t rangeIndex = 0;
    double camX = 0.68;
    double camY = 0.68;
    double camW = 0.28;
    double camH = 0.28;
    bool cameraPrimary = false;
    bool hasCamera = false;
    bool hasCustomStyle = false;
    br_scene_style style{};
    StudioExportRecipe recipe{};
    ProtectedFrame protectedScreen, protectedCamera;
    int64_t durationHns = 0;
    bool ended = false;
    PlaybackClock clock;
    bool paused = false;
    bool presentPending = false;
};

std::mutex gPlayerMu;
Player gPlayer;

HRESULT seekTo(IMFSourceReader* reader, int64_t hns) {
    if (!reader) {
        return S_OK;
    }
    PROPVARIANT var;
    PropVariantInit(&var);
    var.vt = VT_I8;
    var.hVal.QuadPart = (std::max)(int64_t{0}, hns);
    const HRESULT hr = reader->SetCurrentPosition(GUID_NULL, var);
    PropVariantClear(&var);
    return hr;
}

HRESULT openVideo(const char* path, VideoStream& stream) {
    stream = {};
    if (!path || !path[0]) {
        return S_FALSE;
    }
    Microsoft::WRL::ComPtr<IMFAttributes> attrs;
    HRESULT hr = MFCreateAttributes(&attrs, 1);
    if (FAILED(hr)) {
        return hr;
    }
    attrs->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    const std::wstring wide = br::utf8ToWide(path);
    IMFSourceReader* raw = nullptr;
    hr = static_cast<HRESULT>(br::openMfSourceReader(wide.c_str(), attrs.Get(), reinterpret_cast<void**>(&raw)));
    if (FAILED(hr) || !raw) {
        return FAILED(hr) ? hr : E_FAIL;
    }
    stream.reader.Attach(raw);
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    hr = MFCreateMediaType(&type);
    if (FAILED(hr)) {
        return hr;
    }
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
    hr = stream.reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), nullptr, type.Get());
    if (FAILED(hr)) {
        br::setLastError("Player RGB32 type rejected", hr);
        return hr;
    }
    Microsoft::WRL::ComPtr<IMFMediaType> current;
    hr = stream.reader->GetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), &current);
    if (FAILED(hr)) {
        return hr;
    }
    UINT32 w = 0;
    UINT32 h = 0;
    MFGetAttributeSize(current.Get(), MF_MT_FRAME_SIZE, &w, &h);
    stream.width = w & ~1u;
    stream.height = h & ~1u;
    return S_OK;
}

HRESULT openAudio(const char* path, AudioStream& stream) {
    stream = {};
    if (!path || !path[0]) {
        return S_FALSE;
    }
    const std::wstring wide = br::utf8ToWide(path);
    IMFSourceReader* raw = nullptr;
    HRESULT hr = static_cast<HRESULT>(br::openMfSourceReader(wide.c_str(), nullptr, reinterpret_cast<void**>(&raw)));
    if (FAILED(hr) || !raw) {
        stream.reader.Reset();
        return FAILED(hr) ? hr : E_FAIL;
    }
    stream.reader.Attach(raw);
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    hr = MFCreateMediaType(&type);
    if (FAILED(hr)) {
        return hr;
    }
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    type->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
    type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, kChannels);
    type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, kRate);
    type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, kChannels * 2);
    type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, kRate * kChannels * 2);
    hr = stream.reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), nullptr, type.Get());
    if (FAILED(hr)) {
        br::setLastError("take audio did not decode as 48 kHz stereo PCM", hr);
        stream.reader.Reset();
        return hr;
    }
    stream.reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), FALSE);
    stream.reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), TRUE);
    return S_OK;
}

HRESULT openRenderer(Player& player) {
    player.render.Reset();
    player.renderClient.Reset();
    player.renderBufferFrames = 0;
    Microsoft::WRL::ComPtr<IMMDeviceEnumerator> enumerator;
    HRESULT hr = CoCreateInstance(
        __uuidof(MMDeviceEnumerator),
        nullptr,
        CLSCTX_ALL,
        IID_PPV_ARGS(&enumerator)
    );
    if (FAILED(hr)) {
        br::setLastError("playback audio enumerator failed", hr);
        return hr;
    }
    Microsoft::WRL::ComPtr<IMMDevice> device;
    IMMDevice* raw = nullptr;
    hr = static_cast<HRESULT>(br::defaultAudioDevice(enumerator.Get(), 1, reinterpret_cast<void**>(&raw)));
    device.Attach(raw);
    if (FAILED(hr) || !device) {
        br::setLastError("no speakers for take playback", hr);
        return FAILED(hr) ? hr : E_FAIL;
    }
    WAVEFORMATEX pcm48{};
    pcm48.wFormatTag = WAVE_FORMAT_PCM;
    pcm48.nChannels = static_cast<WORD>(kChannels);
    pcm48.nSamplesPerSec = kRate;
    pcm48.wBitsPerSample = 16;
    pcm48.nBlockAlign = static_cast<WORD>(kChannels * 2);
    pcm48.nAvgBytesPerSec = kRate * pcm48.nBlockAlign;
    const DWORD convertFlags = AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    auto tryInit = [&](DWORD flags, WAVEFORMATEX* format) -> HRESULT {
        Microsoft::WRL::ComPtr<IAudioClient> client;
        HRESULT initHr = device->Activate(
            __uuidof(IAudioClient),
            CLSCTX_ALL,
            nullptr,
            reinterpret_cast<void**>(client.ReleaseAndGetAddressOf())
        );
        if (FAILED(initHr) || !client) {
            return initHr;
        }
        initHr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 800'000, 0, format, nullptr);
        if (FAILED(initHr)) {
            return initHr;
        }
        player.render = client;
        return S_OK;
    };
    hr = tryInit(convertFlags, &pcm48);
    if (FAILED(hr)) {
        hr = tryInit(0, &pcm48);
    }
    if (FAILED(hr) || !player.render) {
        br::setLastError("could not open speakers for take playback", hr);
        player.render.Reset();
        return hr;
    }
    hr = player.render->GetBufferSize(&player.renderBufferFrames);
    if (FAILED(hr)) {
        player.render.Reset();
        return hr;
    }
    hr = player.render->GetService(
        __uuidof(IAudioRenderClient),
        reinterpret_cast<void**>(player.renderClient.ReleaseAndGetAddressOf())
    );
    if (FAILED(hr)) {
        player.render.Reset();
        return hr;
    }
    return player.render->Start();
}

HRESULT readVideo(VideoStream& stream, LONGLONG& timestamp, bool& ended) {
    ended = false;
    if (!stream.reader) {
        ended = true;
        return S_FALSE;
    }
    Microsoft::WRL::ComPtr<IMFSample> sample;
    HRESULT hr = S_OK;
    for (;;) {
        DWORD flags = 0;
        hr = stream.reader->ReadSample(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, nullptr, &flags,
                                       &timestamp, sample.ReleaseAndGetAddressOf());
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM)) {
            ended = true;
            return FAILED(hr) ? hr : S_FALSE;
        }
        if (!sample) continue;
        LONGLONG duration = 0;
        sample->GetSampleDuration(&duration);
        stream.validUntil = timestamp + (std::max)(duration, 10000LL);
        if (stream.seekTarget < 0) break;
        if (timestamp + (std::max)(duration, 10000LL) <= stream.seekTarget + 5000 && timestamp + 5000 < stream.seekTarget) {
            continue;
        }
        timestamp = (std::max)(timestamp, stream.seekTarget);
        stream.seekTarget = -1;
        break;
    }
    Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
    hr = sample->ConvertToContiguousBuffer(&buffer);
    if (FAILED(hr)) {
        return hr;
    }
    stream.lastTime = timestamp;
    return copyMediaBufferToTopDownBGRA(
        buffer.Get(),
        stream.width,
        stream.height,
        0,
        stream.lastFrame
    );
}

int64_t wallTimeHns() {
    using namespace std::chrono;
    return duration_cast<duration<int64_t, std::ratio<1, 10000000>>>(steady_clock::now().time_since_epoch()).count();
}

void prepareAudio(AudioStream& stream, int frames, double rate, int64_t end,
                  const std::vector<VolumeRegion>& regions) {
    if (!stream.reader || stream.ended) return;
    while (stream.tempo.ready() < frames) {
        Microsoft::WRL::ComPtr<IMFSample> sample;
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        const HRESULT hr = stream.reader->ReadSample(
            MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags, &timestamp, &sample);
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM) || (end > 0 && timestamp >= end)) break;
        if (!sample) continue;
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) break;
        BYTE* data = nullptr;
        DWORD length = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &length)) || !data) break;
        const int64_t count = length / (kChannels * 2);
        auto boundary = [&](int64_t time) {
            return std::clamp(((time - timestamp) * kRate + 9999999) / 10000000, int64_t{0}, count);
        };
        const auto first = boundary(stream.start);
        const auto last = end > 0 ? boundary(end) : count;
        if (first < last) {
            auto* samples = reinterpret_cast<std::int16_t*>(data) + first * kChannels;
            applyVolumeRegions(samples, std::llround(timestamp * (48000.0 / 10000000.0)) + first,
                               last - first, regions);
            stream.tempo.append(samples, static_cast<int>(last - first), rate);
        }
        buffer->Unlock();
        if (last < count) break;
    }
    if (stream.tempo.ready() < frames) {
        stream.tempo.finish(rate);
        stream.ended = true;
    }
}

void pumpAudio(Player& player) {
    if (player.paused || !player.render || !player.renderClient || player.clock.monitor <= 0) return;
    UINT32 padding = 0;
    if (FAILED(player.render->GetCurrentPadding(&padding)) || padding >= player.renderBufferFrames) return;
    const auto available = static_cast<int>(player.renderBufferFrames - padding);
    if (available < 48) return;
    const int64_t end = player.rangeIndex < player.ranges.size()
        ? player.ranges[player.rangeIndex].take_end_hns : player.durationHns;
    prepareAudio(player.mic, available, player.clock.rate, end, player.recipe.microphoneRegions);
    prepareAudio(player.systemAudio, available, player.clock.rate, end, player.recipe.systemRegions);
    while (player.music.active() && player.musicQueue.ready() < available) {
        std::array<std::int16_t, 4096> block{};
        const int received = player.music.read(block.data(), 2048, 1);
        if (received < 1) break;
        player.musicQueue.append(block.data(), received, player.clock.rate);
        if (!player.music.active()) player.musicQueue.finish(player.clock.rate);
    }
    const int count = (std::min)(available, (std::max)({player.mic.tempo.ready(), player.systemAudio.tempo.ready(),
                                                       player.musicQueue.ready()}));
    if (count < 1) return;
    BYTE* dest = nullptr;
    if (FAILED(player.renderClient->GetBuffer(count, &dest)) || !dest) return;
    std::memset(dest, 0, static_cast<size_t>(count) * kChannels * 2);
    auto* samples = reinterpret_cast<std::int16_t*>(dest);
    const double divisor = player.mic.reader && player.recipe.microphoneVolume > 0 &&
                           player.systemAudio.reader && player.recipe.systemVolume > 0 ? 2.0 : 1.0;
    player.systemAudio.tempo.mix(samples, count, player.clock.monitor * player.recipe.systemVolume / divisor);
    player.mic.tempo.mix(samples, count, player.clock.monitor * player.recipe.microphoneVolume / divisor);
    player.musicQueue.mix(samples, count, player.clock.monitor * player.recipe.musicVolume);
    player.renderClient->ReleaseBuffer(count, 0);
}

void resetAudio(Player& player, int64_t hns) {
    if (player.render) {
        player.render->Stop();
        player.render->Reset();
    }
    player.musicQueue = {};
    const auto limit = player.rangeIndex < player.ranges.size()
        ? player.ranges[player.rangeIndex].take_end_hns : player.durationHns;
    player.music.seek(editedFrame(hns, player.ranges), editedFrame(limit, player.ranges),
                      editedFrame(player.durationHns, player.ranges));
    for (auto* stream : {&player.mic, &player.systemAudio}) {
        seekTo(stream->reader.Get(), hns);
        stream->tempo = {};
        stream->start = hns;
        stream->ended = false;
    }
    if (player.render && !player.paused) {
        pumpAudio(player);
        player.render->Start();
    }
}

void applySeeks(Player& player, int64_t hns) {
    seekTo(player.screen.reader.Get(), hns);
    seekTo(player.camera.reader.Get(), hns);
    resetAudio(player, hns);
    player.clock.reset(hns, wallTimeHns());
    player.screen.lastTime = -1;
    player.camera.lastTime = -1;
    player.screen.seekTarget = hns;
    player.camera.seekTarget = hns;
    player.presentPending = false;
}

}  // namespace

std::map<int, std::string> recordedAngles(const std::string& directory) {
    std::map<int, std::string> paths;
    if (directory.empty()) return paths;
    auto root = br::utf8ToWide(directory.c_str());
    WIN32_FIND_DATAW entry{};
    const auto search = FindFirstFileW(br::joinPath(root, L"camera-*.*").c_str(), &entry);
    if (search == INVALID_HANDLE_VALUE) return paths;
    do {
        if (entry.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) continue;
        const std::wstring name(entry.cFileName);
        if (name.size() < 12 || name.size() > 16) continue;
        const int angle = _wtoi(name.c_str() + 7);
        if (angle < 2 || angle > 99999) continue;
        const auto stem = L"camera-" + std::to_wstring(angle);
        const bool mp4 = name == stem + L".mp4";
        if (!mp4 && (name != stem + L".mov" || paths.count(angle))) continue;
        paths[angle] = br::joinUtf8Path(directory, br::wideToUtf8(name.c_str()).c_str());
    } while (FindNextFileW(search, &entry));
    FindClose(search);
    return paths;
}

struct CameraAngles::Decoder {
    VideoStream source;
    ProtectedFrame safe;
    bool ended = false;
};

void CameraAngles::locate(const char* primary) {
    const std::string path = primary ? primary : "";
    const auto slash = path.find_last_of("/\\");
    folder_ = slash == std::string::npos ? "" : path.substr(0, slash);
    angles_.clear();
}

CameraFrameView CameraAngles::image(int number, CameraFrameView main, const StudioExportRecipe& recipe, double seconds) {
    if (number <= 1) return main;
    auto& decoder = angles_[number];
    if (!decoder) {
        const auto files = recordedAngles(folder_);
        auto file = files.find(number);
        auto next = std::make_shared<Decoder>();
        if (file == files.end() || FAILED(openVideo(file->second.c_str(), next->source)) || !next->source.reader) {
            br::setLastError("Could not read Camera " + std::to_string(number) + ". Restore the recording or choose another angle.");
            return {};
        }
        decoder = std::move(next);
    }
    auto& stream = decoder->source;
    const auto hns = static_cast<LONGLONG>(seconds * 10'000'000 + 0.5);
    if (stream.lastTime > hns + 5000 || stream.validUntil + 5'000'000 < hns) {
        if (FAILED(seekTo(stream.reader.Get(), hns))) return {};
        stream.lastTime = -1;
        stream.seekTarget = hns;
        decoder->ended = false;
    }
    while (!decoder->ended && (stream.lastTime < 0 || stream.validUntil <= hns + 5000)) {
        LONGLONG timestamp = 0;
        if (FAILED(readVideo(stream, timestamp, decoder->ended))) return {};
        if (decoder->ended) break;
    }
    if (stream.lastTime < 0) return {};
    return {decoder->safe.render(stream.lastFrame, stream.width, stream.height, recipe, seconds, MaskTarget::camera),
            stream.width, stream.height};
}

bool readVideoInfo(const char* path, VideoInfo& info, int thumbnailCount, double frameTime) {
    if (!path || !path[0]) return false;
    br::ComInit com;
    if (FAILED(com.init(COINIT_APARTMENTTHREADED)) || FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
    struct MediaSession {
        ~MediaSession() { MFShutdown(); }
    } session;
    VideoStream stream;
    if (FAILED(openVideo(path, stream)) || !stream.reader || !stream.width || !stream.height) return false;
    info.width = stream.width;
    info.height = stream.height;
    Microsoft::WRL::ComPtr<IMFMediaType> type;
    if (SUCCEEDED(stream.reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, &type))) {
        UINT32 num = 0, den = 0;
        if (SUCCEEDED(MFGetAttributeRatio(type.Get(), MF_MT_FRAME_RATE, &num, &den)) && den > 0) {
            info.fps = static_cast<double>(num) / den;
        }
    }
    PROPVARIANT value{};
    if (SUCCEEDED(stream.reader->GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE, MF_PD_DURATION, &value))) {
        if (value.vt == VT_UI8) info.duration = static_cast<double>(value.uhVal.QuadPart) / 1e7;
        if (value.vt == VT_I8) info.duration = static_cast<double>(value.hVal.QuadPart) / 1e7;
        PropVariantClear(&value);
    }
    if (frameTime >= 0) {
        if (info.duration > 0 && frameTime >= info.duration) return false;
        const auto target = static_cast<LONGLONG>(frameTime * 1e7);
        auto decode = [&](LONGLONG start) {
            if (start > 0 && FAILED(seekTo(stream.reader.Get(), start))) return false;
            stream.seekTarget = target;
            LONGLONG stamp = 0;
            bool ended = false;
            return SUCCEEDED(readVideo(stream, stamp, ended)) && !ended && !stream.lastFrame.empty();
        };
        constexpr LONGLONG preroll = 3 * 10'000'000LL;
        if (!decode(target < preroll ? 0 : target)) {
            if (target < preroll || FAILED(openVideo(path, stream)) || !stream.reader ||
                stream.width != info.width || stream.height != info.height ||
                !decode(target - preroll)) return false;
        }
        info.pixels = std::move(stream.lastFrame);
        return true;
    }
    if (!thumbnailCount) return true;
    const unsigned cols = thumbnailCount > 1 ? 14 : 1;
    const unsigned w = cols == 1 ? 256 : 96, h = cols == 1 ? 144 : 54;
    const double ratio = (std::min)(double(stream.width) / w, double(stream.height) / h);
    const double left = (stream.width - w * ratio) * 0.5;
    const double top = (stream.height - h * ratio) * 0.5;
    info.width = cols * w;
    info.height = h;
    info.pixels.resize(info.width * info.height * 4);
    for (unsigned index = 0; index < cols; ++index) {
        const auto target = static_cast<LONGLONG>(info.duration * 1e7 * index / cols);
        if (index && info.duration > 20 && FAILED(seekTo(stream.reader.Get(), target))) return false;
        LONGLONG stamp = 0;
        bool ended = false;
        for (int attempt = 0; attempt < 180; ++attempt) {
            if (FAILED(readVideo(stream, stamp, ended)) || ended || stamp >= target) break;
        }
        if (stream.lastFrame.size() < static_cast<size_t>(stream.width) * stream.height * 4) return false;
        for (unsigned y = 0; y < h; ++y) {
            const unsigned sy = static_cast<unsigned>(top + y * ratio);
            for (unsigned x = 0; x < w; ++x) {
                const unsigned sx = static_cast<unsigned>(left + x * ratio);
                std::memcpy(&info.pixels[(y * info.width + index * w + x) * 4],
                            &stream.lastFrame[(sy * stream.width + sx) * 4], 4);
            }
        }
    }
    return true;
}

int playerOpen(const char* videoPath, const br_kept_range* ranges, int rangeCount) {
    return playerOpenTake(videoPath, nullptr, nullptr, nullptr, ranges, rangeCount, 0.68, 0.68, 0.28, 0.28);
}

int playerOpenTake(
    const char* screenPath,
    const char* cameraPath,
    const char* micPath,
    const char* systemAudioPath,
    const br_kept_range* ranges,
    int rangeCount,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
) {
    playerClose();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed for player", hr);
        return 1;
    }
    br::ensureCom();
    std::lock_guard<std::mutex> lock(gPlayerMu);
    br::setLastError("");
    gPlayer.angles.locate(cameraPath);
    gPlayer.cameraPrimary = (!screenPath || !screenPath[0]) && cameraPath && cameraPath[0];
    hr = openVideo(gPlayer.cameraPrimary ? cameraPath : screenPath, gPlayer.screen);
    if (FAILED(hr)) {
        return 1;
    }
    gPlayer.durationHns = 0;
    if (gPlayer.screen.reader) {
        PROPVARIANT durVar;
        PropVariantInit(&durVar);
        if (SUCCEEDED(gPlayer.screen.reader->GetPresentationAttribute(
                static_cast<DWORD>(MF_SOURCE_READER_MEDIASOURCE),
                MF_PD_DURATION,
                &durVar))) {
            if (durVar.vt == VT_UI8) {
                gPlayer.durationHns = static_cast<int64_t>(durVar.uhVal.QuadPart);
            } else if (durVar.vt == VT_I8) {
                gPlayer.durationHns = durVar.hVal.QuadPart;
            }
            PropVariantClear(&durVar);
        }
    }
    gPlayer.hasCamera = !gPlayer.cameraPrimary && SUCCEEDED(openVideo(cameraPath, gPlayer.camera)) && gPlayer.camera.reader;
    std::string warn;
    auto noteAudio = [&](const char* path, const char* label, AudioStream& stream) {
        if (!path || !path[0]) {
            return;
        }
        const HRESULT audioHr = openAudio(path, stream);
        if (FAILED(audioHr) || !stream.reader) {
            if (!warn.empty()) {
                warn += "; ";
            }
            warn += label;
            warn += " did not decode";
        }
    };
    noteAudio(micPath, "audio.m4a", gPlayer.mic);
    noteAudio(systemAudioPath, "system-audio.m4a", gPlayer.systemAudio);
    if (FAILED(openRenderer(gPlayer))) {
        if (!warn.empty()) {
            warn += "; ";
        }
        warn += "no speakers for playback";
    }
    if (!warn.empty()) {
        br::setLastError(warn);
    }
    gPlayer.camX = cameraX;
    gPlayer.camY = cameraY;
    gPlayer.camW = cameraWidth;
    gPlayer.camH = cameraHeight;
    gPlayer.ranges.clear();
    if (ranges && rangeCount > 0) {
        gPlayer.ranges.assign(ranges, ranges + rangeCount);
        gPlayer.rangeIndex = 0;
        applySeeks(gPlayer, gPlayer.ranges.front().take_start_hns);
    }
    gPlayer.ended = false;
    return 0;
}

int playerTick(
    unsigned char* bgra,
    unsigned int maxBytes,
    unsigned int* width,
    unsigned int* height,
    int64_t* takeHns,
    int* ended
) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (!gPlayer.screen.reader || gPlayer.ended) {
        if (ended) {
            *ended = 1;
        }
        return 1;
    }
    LONGLONG timestamp = gPlayer.screen.lastTime >= 0 ? gPlayer.screen.lastTime : 0;
    if (!gPlayer.presentPending) {
        if (gPlayer.clock.enabled && !gPlayer.paused) {
            int64_t target = gPlayer.clock.target(wallTimeHns());
            while (gPlayer.rangeIndex < gPlayer.ranges.size()
                   && target >= gPlayer.ranges[gPlayer.rangeIndex].take_end_hns) {
                const auto pastEnd = target - gPlayer.ranges[gPlayer.rangeIndex].take_end_hns;
                if (++gPlayer.rangeIndex >= gPlayer.ranges.size()) {
                    gPlayer.ended = true;
                    if (ended) *ended = 1;
                    return 1;
                }
                target = gPlayer.ranges[gPlayer.rangeIndex].take_start_hns + pastEnd;
                applySeeks(gPlayer, target);
            }
            if (gPlayer.screen.lastTime >= 0 && gPlayer.screen.validUntil > target) {
                pumpAudio(gPlayer);
                if (ended) *ended = 0;
                return 2;
            }
            gPlayer.screen.seekTarget = target;
        }
        bool videoEnded = false;
        HRESULT hr = readVideo(gPlayer.screen, timestamp, videoEnded);
        if (videoEnded || FAILED(hr) || gPlayer.screen.lastFrame.empty()) {
            gPlayer.ended = true;
            if (ended) {
                *ended = 1;
            }
            return 1;
        }
        if (!gPlayer.ranges.empty()) {
            while (gPlayer.rangeIndex < gPlayer.ranges.size()
                && timestamp >= gPlayer.ranges[gPlayer.rangeIndex].take_end_hns) {
                ++gPlayer.rangeIndex;
                if (gPlayer.rangeIndex >= gPlayer.ranges.size()) {
                    gPlayer.ended = true;
                    if (ended) {
                        *ended = 1;
                    }
                    return 1;
                }
                applySeeks(gPlayer, gPlayer.ranges[gPlayer.rangeIndex].take_start_hns);
                hr = readVideo(gPlayer.screen, timestamp, videoEnded);
                if (videoEnded || FAILED(hr)) {
                    gPlayer.ended = true;
                    if (ended) {
                        *ended = 1;
                    }
                    return 1;
                }
            }
        }
        if (gPlayer.hasCamera) {
            const LONGLONG slack = 10'000'000 / 30;
            if (gPlayer.camera.lastTime < 0) {
                LONGLONG camTime = 0;
                bool camEnded = false;
                readVideo(gPlayer.camera, camTime, camEnded);
            }
            while (gPlayer.camera.reader && gPlayer.camera.lastTime >= 0
                && gPlayer.camera.lastTime + slack < timestamp) {
                LONGLONG camTime = 0;
                bool camEnded = false;
                readVideo(gPlayer.camera, camTime, camEnded);
                if (camEnded) {
                    break;
                }
            }
        }
    }

    const UINT w = (gPlayer.hasCustomStyle && gPlayer.style.canvas_width >= 2)
        ? (static_cast<UINT>(gPlayer.style.canvas_width) & ~1u)
        : gPlayer.screen.width;
    const UINT h = (gPlayer.hasCustomStyle && gPlayer.style.canvas_height >= 2)
        ? (static_cast<UINT>(gPlayer.style.canvas_height) & ~1u)
        : gPlayer.screen.height;
    const size_t needed = static_cast<size_t>(w) * h * 4;
    if (width) {
        *width = w;
    }
    if (height) {
        *height = h;
    }
    if (!bgra || maxBytes < needed) {
        gPlayer.presentPending = true;
        if (ended) {
            *ended = 0;
        }
        return 1;
    }
    if (gPlayer.hasCustomStyle) {
        unsigned outW = w;
        unsigned outH = h;
        const double seconds = gPlayer.screen.lastTime / 10000000.0;
        auto activeStyle = desktopStyleAt(gPlayer.style, gPlayer.recipe, seconds);
        if (desktop_background::moves(activeStyle.background_style) || desktop_background::moves(activeStyle.previous_background)) {
            activeStyle.background_frame = desktop_background::frame(editedFrame(gPlayer.screen.lastTime, gPlayer.ranges) / 48000.);
        }
        const auto& camera = gPlayer.cameraPrimary ? gPlayer.screen : gPlayer.camera;
        const auto* scrPtr = gPlayer.cameraPrimary ? nullptr : gPlayer.protectedScreen.render(
            gPlayer.screen.lastFrame, gPlayer.screen.width, gPlayer.screen.height, gPlayer.recipe, seconds, MaskTarget::screen);
        const CameraFrameView main{gPlayer.protectedCamera.render(camera.lastFrame, camera.width, camera.height,
            gPlayer.recipe, seconds, MaskTarget::camera), camera.width, camera.height};
        const auto primary = activeStyle.camera_enabled ?
            gPlayer.angles.image(activeStyle.camera_angle, main, gPlayer.recipe, seconds) : main;
        const auto second = activeStyle.second_camera_enabled ?
            gPlayer.angles.image(activeStyle.second_camera_angle, main, gPlayer.recipe, seconds) : CameraFrameView{};
        if ((activeStyle.camera_enabled && activeStyle.camera_angle > 1 && !primary.pixels)
            || (activeStyle.second_camera_enabled && !second.pixels)) return 1;
        const int rc = composeStyledBGRA(scrPtr, gPlayer.screen.width, gPlayer.screen.height,
            primary.pixels, primary.width, primary.height, &activeStyle, bgra, maxBytes, &outW, &outH, second);
        if (rc) return rc;
        applyPrivacyMasks(bgra, outW, outH, gPlayer.recipe, seconds);
    } else if (gPlayer.hasCamera && !gPlayer.camera.lastFrame.empty()) {
        composePipBGRA(
            gPlayer.screen.lastFrame.data(),
            w,
            h,
            gPlayer.camera.lastFrame.data(),
            gPlayer.camera.width,
            gPlayer.camera.height,
            bgra,
            maxBytes,
            gPlayer.camX,
            gPlayer.camY,
            gPlayer.camW,
            gPlayer.camH
        );
    } else {
        std::memcpy(bgra, gPlayer.screen.lastFrame.data(), needed);
    }
    pumpAudio(gPlayer);
    gPlayer.presentPending = false;
    if (takeHns) {
        *takeHns = timestamp;
    }
    if (ended) {
        *ended = 0;
    }
    return 0;
}

bool playerSwitchMicrophone(const std::string& path) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    AudioStream next;
    if (path.empty() || FAILED(openAudio(path.c_str(), next)) || !next.reader) return false;
    gPlayer.mic = std::move(next);
    resetAudio(gPlayer, (std::max)(int64_t{0}, static_cast<int64_t>(gPlayer.screen.lastTime)));
    return true;
}

void playerSetRecipe(const StudioExportRecipe& recipe) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    const bool changed = recipe.musicPath != gPlayer.recipe.musicPath;
    const bool levelsChanged = recipe.microphoneRegions != gPlayer.recipe.microphoneRegions ||
                               recipe.systemRegions != gPlayer.recipe.systemRegions;
    gPlayer.recipe = recipe;
    if (changed) {
        gPlayer.music = {};
        if (!recipe.musicPath.empty() && !gPlayer.music.open(std::filesystem::path(br::utf8ToWide(recipe.musicPath.c_str())))) {
            br::setLastError("Could not load background music");
        }
    }
    if (changed || levelsChanged) {
        resetAudio(gPlayer, (std::max)(int64_t{0}, static_cast<int64_t>(gPlayer.screen.lastTime)));
    }
}

int playerSetStyle(const br_scene_style* style) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (!style) {
        gPlayer.hasCustomStyle = false;
        return 0;
    }
    gPlayer.style = *style;
    gPlayer.hasCustomStyle = true;
    gPlayer.camX = style->camera_x;
    gPlayer.camY = style->camera_y;
    gPlayer.camW = style->camera_w;
    gPlayer.camH = style->camera_h;
    return 0;
}

int playerRecomposeFrame(
    unsigned char* bgra,
    unsigned int maxBytes,
    unsigned int* width,
    unsigned int* height
) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (gPlayer.screen.lastFrame.empty() && gPlayer.camera.lastFrame.empty()) {
        return 1;
    }
    const UINT w = (gPlayer.hasCustomStyle && gPlayer.style.canvas_width >= 2)
        ? (static_cast<UINT>(gPlayer.style.canvas_width) & ~1u)
        : gPlayer.screen.width;
    const UINT h = (gPlayer.hasCustomStyle && gPlayer.style.canvas_height >= 2)
        ? (static_cast<UINT>(gPlayer.style.canvas_height) & ~1u)
        : gPlayer.screen.height;
    if (width) *width = w;
    if (height) *height = h;
    const size_t needed = static_cast<size_t>(w) * h * 4;
    if (!bgra || maxBytes < needed) {
        return 1;
    }
    if (gPlayer.hasCustomStyle) {
        unsigned outW = w;
        unsigned outH = h;
        const double seconds = gPlayer.screen.lastTime / 10000000.0;
        auto activeStyle = desktopStyleAt(gPlayer.style, gPlayer.recipe, seconds);
        if (desktop_background::moves(activeStyle.background_style) || desktop_background::moves(activeStyle.previous_background)) {
            activeStyle.background_frame = desktop_background::frame(editedFrame(gPlayer.screen.lastTime, gPlayer.ranges) / 48000.);
        }
        const auto& camera = gPlayer.cameraPrimary ? gPlayer.screen : gPlayer.camera;
        const auto* scrPtr = gPlayer.cameraPrimary ? nullptr : gPlayer.protectedScreen.render(
            gPlayer.screen.lastFrame, gPlayer.screen.width, gPlayer.screen.height, gPlayer.recipe, seconds, MaskTarget::screen);
        const CameraFrameView main{gPlayer.protectedCamera.render(camera.lastFrame, camera.width, camera.height,
            gPlayer.recipe, seconds, MaskTarget::camera), camera.width, camera.height};
        const auto primary = activeStyle.camera_enabled ?
            gPlayer.angles.image(activeStyle.camera_angle, main, gPlayer.recipe, seconds) : main;
        const auto second = activeStyle.second_camera_enabled ?
            gPlayer.angles.image(activeStyle.second_camera_angle, main, gPlayer.recipe, seconds) : CameraFrameView{};
        if ((activeStyle.camera_enabled && activeStyle.camera_angle > 1 && !primary.pixels)
            || (activeStyle.second_camera_enabled && !second.pixels)) return 1;
        const int rc = composeStyledBGRA(scrPtr, gPlayer.screen.width, gPlayer.screen.height,
            primary.pixels, primary.width, primary.height, &activeStyle, bgra, maxBytes, &outW, &outH, second);
        if (!rc) applyPrivacyMasks(bgra, outW, outH, gPlayer.recipe, seconds);
        return rc;
    }
    if (gPlayer.hasCamera && !gPlayer.camera.lastFrame.empty() && !gPlayer.screen.lastFrame.empty()) {
        return composePipBGRA(
            gPlayer.screen.lastFrame.data(),
            w,
            h,
            gPlayer.camera.lastFrame.data(),
            gPlayer.camera.width,
            gPlayer.camera.height,
            bgra,
            maxBytes,
            gPlayer.camX,
            gPlayer.camY,
            gPlayer.camW,
            gPlayer.camH
        );
    }
    if (!gPlayer.screen.lastFrame.empty()) {
        std::memcpy(bgra, gPlayer.screen.lastFrame.data(), needed);
        return 0;
    }
    return 1;
}

int playerSetRanges(const br_kept_range* ranges, int rangeCount) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    gPlayer.ranges.clear();
    gPlayer.rangeIndex = 0;
    if (ranges && rangeCount > 0) {
        gPlayer.ranges.assign(ranges, ranges + rangeCount);
        const int64_t cur = gPlayer.screen.lastTime >= 0 ? gPlayer.screen.lastTime : 0;
        while (gPlayer.rangeIndex < gPlayer.ranges.size()
            && gPlayer.ranges[gPlayer.rangeIndex].take_end_hns <= cur) {
            ++gPlayer.rangeIndex;
        }
        if (gPlayer.rangeIndex >= gPlayer.ranges.size()) {
            gPlayer.rangeIndex = 0;
        }
    }
    return 0;
}

int playerSeek(int64_t takeHns) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (!gPlayer.screen.reader) {
        return 1;
    }
    int64_t target = (std::max)(int64_t{0}, takeHns);
    if (gPlayer.durationHns > 0) {
        target = (std::min)(target, gPlayer.durationHns);
    }
    gPlayer.rangeIndex = 0;
    if (!gPlayer.ranges.empty()) {
        while (gPlayer.rangeIndex < gPlayer.ranges.size()
            && gPlayer.ranges[gPlayer.rangeIndex].take_end_hns <= target) {
            ++gPlayer.rangeIndex;
        }
        if (gPlayer.rangeIndex >= gPlayer.ranges.size()) {
            gPlayer.rangeIndex = gPlayer.ranges.size() - 1;
            target = (std::max)(gPlayer.ranges.back().take_start_hns,
                                gPlayer.ranges.back().take_end_hns - int64_t{10000});
        } else if (target < gPlayer.ranges[gPlayer.rangeIndex].take_start_hns) {
            target = gPlayer.ranges[gPlayer.rangeIndex].take_start_hns;
        }
    }
    applySeeks(gPlayer, target);
    gPlayer.ended = false;

    return 0;
}

int64_t playerDurationHns() {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    return gPlayer.durationHns;
}

int computeAudioPeaks(const char* audioPath, float* outPeaks, int bucketCount) {
    if (!audioPath || !audioPath[0] || !outPeaks || bucketCount <= 0) {
        return 1;
    }
    std::memset(outPeaks, 0, static_cast<size_t>(bucketCount) * sizeof(float));
    br::ensureCom();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        return 1;
    }
    AudioStream stream;
    if (FAILED(openAudio(audioPath, stream)) || !stream.reader) {
        return 1;
    }
    std::vector<float> blockMax;
    blockMax.reserve(2048);
    constexpr size_t kStepSamples = 4800;  // 50ms chunks at 48kHz stereo (2400 frames * 2)
    float curPeak = 0.0f;
    size_t curCount = 0;

    for (;;) {
        Microsoft::WRL::ComPtr<IMFSample> sample;
        DWORD flags = 0;
        hr = stream.reader->ReadSample(
            static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),
            0,
            nullptr,
            &flags,
            nullptr,
            &sample
        );
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM) || !sample) {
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
        const auto* pcm = reinterpret_cast<const std::int16_t*>(data);
        const size_t totalSamples = current / sizeof(std::int16_t);
        for (size_t i = 0; i < totalSamples; ++i) {
            const float mag = static_cast<float>(std::abs(static_cast<int>(pcm[i]))) / 32768.0f;
            if (mag > curPeak) curPeak = mag;
            if (++curCount >= kStepSamples) {
                blockMax.push_back(curPeak);
                curPeak = 0.0f;
                curCount = 0;
            }
        }
        buffer->Unlock();
    }
    if (curCount > 0) {
        blockMax.push_back(curPeak);
    }
    if (blockMax.empty()) {
        return 1;
    }
    float globalMax = 0.01f;
    for (int b = 0; b < bucketCount; ++b) {
        const size_t start = static_cast<size_t>(b) * blockMax.size() / static_cast<size_t>(bucketCount);
        size_t end = static_cast<size_t>(b + 1) * blockMax.size() / static_cast<size_t>(bucketCount);
        if (end <= start) end = (std::min)(blockMax.size(), start + 1);
        float peak = 0.0f;
        for (size_t i = start; i < end; ++i) {
            if (blockMax[i] > peak) peak = blockMax[i];
        }
        outPeaks[b] = peak;
        if (peak > globalMax) globalMax = peak;
    }
    for (int b = 0; b < bucketCount; ++b) {
        outPeaks[b] = (std::min)(1.0f, outPeaks[b] / globalMax);
    }
    return 0;
}

int computeAudioRmsDb(const char* audioPath, float* outDb, int maxFrames, int* outCount) {
    if (outCount) *outCount = 0;
    if (!audioPath || !audioPath[0] || !outDb || maxFrames <= 0) {
        return 1;
    }
    br::ComInit com;
    if (FAILED(com.init(COINIT_APARTMENTTHREADED))) return 1;
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) return 1;
    struct MediaSession {
        ~MediaSession() { MFShutdown(); }
    } session;
    AudioStream stream;
    if (FAILED(openAudio(audioPath, stream)) || !stream.reader) {
        return 1;
    }
    // 50ms windows at 48kHz stereo = 2400 frames = 4800 int16 samples.
    constexpr size_t kWindowSamples = 4800;
    double sumSq = 0.0;
    size_t count = 0;
    int written = 0;

    for (;;) {
        Microsoft::WRL::ComPtr<IMFSample> sample;
        DWORD flags = 0;
        hr = stream.reader->ReadSample(
            static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),
            0,
            nullptr,
            &flags,
            nullptr,
            &sample
        );
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM) || !sample) {
            break;
        }
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) continue;
        BYTE* data = nullptr;
        DWORD current = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &current)) || !data || current < 2) continue;
        const auto* pcm = reinterpret_cast<const std::int16_t*>(data);
        const size_t n = current / sizeof(std::int16_t);
        for (size_t i = 0; i < n && written < maxFrames; ++i) {
            const double norm = static_cast<double>(pcm[i]) / 32768.0;
            sumSq += norm * norm;
            if (++count >= kWindowSamples) {
                const double rms = std::sqrt(sumSq / static_cast<double>(count));
                const float db = (rms > 1e-6) ? static_cast<float>(20.0 * std::log10(rms)) : -90.0f;
                outDb[written++] = (std::max)(-90.0f, (std::min)(0.0f, db));
                sumSq = 0.0;
                count = 0;
            }
        }
        buffer->Unlock();
        if (written >= maxFrames) break;
    }
    if (count > 0 && written < maxFrames) {
        const double rms = std::sqrt(sumSq / static_cast<double>(count));
        const float db = (rms > 1e-6) ? static_cast<float>(20.0 * std::log10(rms)) : -90.0f;
        outDb[written++] = (std::max)(-90.0f, (std::min)(0.0f, db));
    }
    if (outCount) *outCount = written;
    return written > 0 ? 0 : 1;
}

int exportAudioWav16k(const char* audioPath, const char* wavPath, double start, double duration) {
    if (!audioPath || !audioPath[0] || !wavPath || !wavPath[0]) {
        br::setLastError("WAV export paths are empty");
        return 1;
    }
    br::ensureCom();
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr) && hr != MF_E_ALREADY_INITIALIZED) {
        br::setLastError("MFStartup failed for WAV export", hr);
        return 1;
    }
    struct MediaSession {
        bool owns;
        ~MediaSession() { if (owns) MFShutdown(); }
    } session{SUCCEEDED(hr)};
    IMFSourceReader* raw = nullptr;
    hr = static_cast<HRESULT>(br::openMfSourceReader(
        br::utf8ToWide(audioPath).c_str(),
        nullptr,
        reinterpret_cast<void**>(&raw)
    ));
    if (FAILED(hr) || !raw) {
        br::setLastError("could not open audio track for transcription", hr);
        return 1;
    }
    Microsoft::WRL::ComPtr<IMFSourceReader> reader;
    reader.Attach(raw);

    Microsoft::WRL::ComPtr<IMFMediaType> type;
    hr = MFCreateMediaType(&type);
    if (FAILED(hr)) return 1;
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    type->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
    type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 1);
    type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, 16000);
    type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 2);
    type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 32000);
    hr = reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), nullptr, type.Get());
    if (FAILED(hr)) {
        br::setLastError("could not configure 16kHz mono PCM decoder", hr);
        return 1;
    }
    reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), FALSE);
    reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), TRUE);

    const auto offset = static_cast<LONGLONG>(std::llround(start * 10000000));
    if (offset > 0 && FAILED(seekTo(reader.Get(), offset))) return 1;
    const auto limit = duration > 0 ? static_cast<std::uint32_t>(std::llround(duration * 16000)) * 2 : 0;
    const std::wstring outWide = br::utf8ToWide(wavPath);
    HANDLE file = CreateFileW(
        outWide.c_str(),
        GENERIC_WRITE,
        0,
        nullptr,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        nullptr
    );
    if (file == INVALID_HANDLE_VALUE) {
        br::setLastError("could not create temporary WAV file");
        return 1;
    }

    struct CloseFile {
        HANDLE handle;
        ~CloseFile() { CloseHandle(handle); }
    } output{file};
    std::uint8_t header[44] = {};
    DWORD written = 0;
    if (!WriteFile(file, header, sizeof(header), &written, nullptr) || written != sizeof(header)) return 1;
    std::uint32_t dataSize = 0;
    while (!limit || dataSize < limit) {
        Microsoft::WRL::ComPtr<IMFSample> sample;
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        hr = reader->ReadSample(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),
                                0, nullptr, &flags, &timestamp, &sample);
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ERROR)) return 1;
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        if (!sample) continue;
        Microsoft::WRL::ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return 1;
        BYTE* data = nullptr;
        DWORD current = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &current))) return 1;
        DWORD skip = 0;
        if (limit && timestamp < offset) {
            skip = static_cast<DWORD>((std::min)(static_cast<double>(current / 2),
                std::round((static_cast<double>(offset) - timestamp) * 0.0016))) * 2;
        }
        const DWORD count = limit ? (std::min<DWORD>)(current - skip, limit - dataSize) : current;
        const bool ok = count == 0 || (data && count <= UINT32_MAX - 36 - dataSize
            && WriteFile(file, data + skip, count, &written, nullptr) && written == count);
        buffer->Unlock();
        if (!ok) return 1;
        dataSize += count;
    }
    if (!dataSize) {
        br::setLastError("audio track contained no PCM samples");
        return 1;
    }
    LARGE_INTEGER zero{};
    if (!SetFilePointerEx(file, zero, nullptr, FILE_BEGIN)) return 1;
    const std::uint32_t riffSize = 36u + dataSize;
    std::memcpy(header + 0, "RIFF", 4);
    std::memcpy(header + 4, &riffSize, 4);
    std::memcpy(header + 8, "WAVEfmt ", 8);
    const std::uint32_t fmtSize = 16;
    const std::uint16_t audioFmt = 1;
    const std::uint16_t channels = 1;
    const std::uint32_t sampleRate = 16000;
    const std::uint32_t byteRate = 32000;
    const std::uint16_t blockAlign = 2;
    const std::uint16_t bitsPerSample = 16;
    std::memcpy(header + 16, &fmtSize, 4);
    std::memcpy(header + 20, &audioFmt, 2);
    std::memcpy(header + 22, &channels, 2);
    std::memcpy(header + 24, &sampleRate, 4);
    std::memcpy(header + 28, &byteRate, 4);
    std::memcpy(header + 32, &blockAlign, 2);
    std::memcpy(header + 34, &bitsPerSample, 2);
    std::memcpy(header + 36, "data", 4);
    std::memcpy(header + 40, &dataSize, 4);

    return WriteFile(file, header, sizeof(header), &written, nullptr) && written == sizeof(header) ? 0 : 1;
}

int playerClose() {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (gPlayer.render) {
        gPlayer.render->Stop();
    }
    gPlayer = {};
    return 0;
}

bool playerSetMonitor(double rate, double volume) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    if (!PlaybackClock::valid(rate, volume) || !gPlayer.screen.reader) return false;
    const auto current = (std::max)(int64_t{0}, gPlayer.screen.lastTime);
    const bool changed = rate != gPlayer.clock.rate || volume != gPlayer.clock.monitor;
    gPlayer.clock.enabled = true;
    gPlayer.clock.rate = rate;
    gPlayer.clock.monitor = volume;
    if (changed && !gPlayer.paused) {
        resetAudio(gPlayer, current);
        gPlayer.clock.reset(current, wallTimeHns());
    }
    return true;
}

int playerSetPaused(int paused) {
    std::lock_guard<std::mutex> lock(gPlayerMu);
    gPlayer.paused = paused != 0;
    if (paused) {
        if (gPlayer.render) gPlayer.render->Stop();
        return 0;
    }
    const auto current = (std::max)(int64_t{0}, gPlayer.screen.lastTime);
    if (gPlayer.clock.enabled) {
        resetAudio(gPlayer, current);
        gPlayer.clock.reset(current, wallTimeHns());
        return 0;
    }
    if (!gPlayer.render) return 0;
    const HRESULT hr = gPlayer.render->Start();
    if (FAILED(hr) && hr != AUDCLNT_E_NOT_STOPPED) {
        br::setLastError("could not resume take audio", hr);
        return 1;
    }
    return 0;
}

#else
[[maybe_unused]] static int br_windows_capture_tu_player = 0;
#endif
