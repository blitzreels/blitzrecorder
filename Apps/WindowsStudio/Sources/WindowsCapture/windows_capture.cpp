#include "windows_capture.h"

#include "capture_common.h"

#include <cstring>
#include <mutex>

#if defined(_WIN32)

#include "compose_export.h"
#include "mf_player.h"

#include <cstdio>
#include <windows.h>

#if !defined(BR_HAS_CAPTURE) || !BR_HAS_CAPTURE
int br_capture_start(const char*, int, int, int, int, void*, int, int, int, int) {
    br::setLastError("Capture adapter was not built into this binary");
    return 1;
}

int br_capture_stop(void) {
    return 0;
}

int br_capture_copy_preview(unsigned char*, unsigned int, unsigned int*, unsigned int*) {
    return 1;
}

int br_capture_alive(void) {
    return 0;
}

int br_preview_start(int, void*, int) {
    return 1;
}

int br_preview_stop(void) {
    return 0;
}

int br_preview_copy_composed(const br_scene_style*, unsigned char*, unsigned int, unsigned int*, unsigned int*) {
    return 1;
}
#endif

int br_export_composed_fixture(
    const char* output_dir,
    int canvas_width,
    int canvas_height,
    double camera_x,
    double camera_y,
    double camera_width,
    double camera_height,
    int frame_count,
    int fps
) {
    return exportComposedFixture(
        output_dir,
        canvas_width,
        canvas_height,
        camera_x,
        camera_y,
        camera_width,
        camera_height,
        frame_count,
        fps
    );
}

int br_compose_take(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    double camera_x,
    double camera_y,
    double camera_width,
    double camera_height
) {
    return composeTakeFiles(
        screen_path,
        camera_path,
        export_path,
        camera_x,
        camera_y,
        camera_width,
        camera_height
    );
}

int br_compose_take_styled(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    const br_scene_style* style
) {
    return composeTakeFilesStyled(screen_path, camera_path, export_path, style);
}

int br_compose_take_styled_captioned(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    const br_scene_style* style,
    const br_caption_burn_options* captions
) {
    return composeTakeFilesStyledCaptioned(screen_path, camera_path, export_path, style, captions);
}

int br_player_open(const char* video_path, const br_kept_range* ranges, int range_count) {
    return playerOpen(video_path, ranges, range_count);
}

int br_player_open_take(
    const char* screen_path,
    const char* camera_path,
    const char* mic_path,
    const char* system_audio_path,
    const br_kept_range* ranges,
    int range_count,
    double camera_x,
    double camera_y,
    double camera_width,
    double camera_height
) {
    return playerOpenTake(
        screen_path,
        camera_path,
        mic_path,
        system_audio_path,
        ranges,
        range_count,
        camera_x,
        camera_y,
        camera_width,
        camera_height
    );
}

int br_player_set_style(const br_scene_style* style) {
    return playerSetStyle(style);
}

int br_player_set_ranges(const br_kept_range* ranges, int range_count) {
    return playerSetRanges(ranges, range_count);
}

int br_player_seek(int64_t take_hns) {
    return playerSeek(take_hns);
}

int64_t br_player_duration_hns(void) {
    return playerDurationHns();
}

int br_player_recompose_frame(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
) {
    return playerRecomposeFrame(bgra, max_bytes, width, height);
}

int br_take_audio_peaks(const char* audio_path, float* out_peaks, int bucket_count) {
    return computeAudioPeaks(audio_path, out_peaks, bucket_count);
}

int br_take_audio_rms_db(const char* audio_path, float* out_db, int max_frames, int* out_count) {
    return computeAudioRmsDb(audio_path, out_db, max_frames, out_count);
}

int br_export_wav_16k(const char* audio_path, const char* wav_path) {
    return exportAudioWav16k(audio_path, wav_path, 0, 0);
}

int br_voice_sample(const char* audio_path, const char* wav_path, double start, double duration) {
    if (!(start >= 0 && start <= 100000000 && duration > 0 && duration <= 12.001)) return 1;
    return exportAudioWav16k(audio_path, wav_path, start, duration);
}

int br_player_tick(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height,
    int64_t* take_hns,
    int* ended
) {
    return playerTick(bgra, max_bytes, width, height, take_hns, ended);
}

int br_player_close(void) {
    return playerClose();
}

int br_player_set_paused(int paused) {
    return playerSetPaused(paused);
}

void br_attach_parent_console(void) {
    if (!AttachConsole(ATTACH_PARENT_PROCESS)) {
        const DWORD err = GetLastError();
        if (err == ERROR_ACCESS_DENIED) {
            // already has a console
        } else if (!AllocConsole()) {
            return;
        }
    }
    FILE* stream = nullptr;
    freopen_s(&stream, "CONOUT$", "w", stdout);
    freopen_s(&stream, "CONOUT$", "w", stderr);
    freopen_s(&stream, "CONIN$", "r", stdin);
    SetConsoleOutputCP(CP_UTF8);
}

#else

int br_capture_start(const char*, int, int, int, int, void*, int, int, int, int) {
    br::setLastError("Windows capture is only available on Windows");
    return 1;
}

int br_capture_stop(void) {
    return 0;
}

int br_capture_copy_preview(unsigned char*, unsigned int, unsigned int*, unsigned int*) {
    br::setLastError("Windows capture is only available on Windows");
    return 1;
}

int br_capture_alive(void) {
    return 0;
}

int br_preview_start(int, void*, int) {
    return 1;
}

int br_preview_stop(void) {
    return 0;
}

int br_preview_copy_composed(const br_scene_style*, unsigned char*, unsigned int, unsigned int*, unsigned int*) {
    return 1;
}

int br_export_composed_fixture(const char*, int, int, double, double, double, double, int, int) {
    br::setLastError("Windows compose export is only available on Windows");
    return 1;
}

int br_compose_take(const char*, const char*, const char*, double, double, double, double) {
    br::setLastError("Windows compose export is only available on Windows");
    return 1;
}

int br_compose_take_styled(const char*, const char*, const char*, const br_scene_style*) {
    br::setLastError("Windows compose export is only available on Windows");
    return 1;
}

int br_compose_take_styled_captioned(
    const char*,
    const char*,
    const char*,
    const br_scene_style*,
    const br_caption_burn_options*
) {
    br::setLastError("Windows compose export is only available on Windows");
    return 1;
}

int br_player_open(const char*, const br_kept_range*, int) {
    br::setLastError("Windows playback is only available on Windows");
    return 1;
}

int br_player_open_take(
    const char*,
    const char*,
    const char*,
    const char*,
    const br_kept_range*,
    int,
    double,
    double,
    double,
    double
) {
    br::setLastError("Windows playback is only available on Windows");
    return 1;
}

int br_player_set_style(const br_scene_style*) {
    return 0;
}

int br_player_set_ranges(const br_kept_range*, int) {
    return 0;
}

int br_player_seek(int64_t) {
    return 1;
}

int64_t br_player_duration_hns(void) {
    return 0;
}

int br_player_recompose_frame(unsigned char*, unsigned int, unsigned int*, unsigned int*) {
    return 1;
}

int br_take_audio_peaks(const char*, float*, int) {
    return 1;
}

int br_take_audio_rms_db(const char*, float*, int, int* out_count) {
    if (out_count) *out_count = 0;
    return 1;
}

int br_voice_sample(const char*, const char*, double, double) { return 1; }

int br_export_wav_16k(const char*, const char*) {
    return 1;
}

int br_player_tick(unsigned char*, unsigned int, unsigned int*, unsigned int*, int64_t*, int*) {
    return 1;
}

int br_player_close(void) {
    return 0;
}

int br_player_set_paused(int) {
    return 0;
}

int br_studio_run(const char*, int, br_prepare_take_fn, void*) {
    br::setLastError("Windows studio window is only available on Windows");
    return 1;
}

void br_attach_parent_console(void) {}

#endif

const char* br_capture_last_error(void) {
    return br::lastErrorCStr();
}

void br_set_last_error(const char* message) {
    br::setLastError(message ? message : "");
}

const char* br_last_video_encoder(void) {
    return br::lastEncoderCStr();
}

namespace {
std::mutex gBridgeMutex;
br_bridge_fn gBridgeHandler = nullptr;
void* gBridgeCtx = nullptr;
}  // namespace

void br_studio_set_bridge_handler(br_bridge_fn handler, void* ctx) {
    std::lock_guard<std::mutex> lock(gBridgeMutex);
    gBridgeHandler = handler;
    gBridgeCtx = ctx;
}

int br_studio_invoke_bridge(const char* request_json, br_json_reply_fn reply, void* receiver) {
    br_bridge_fn handler = nullptr;
    void* ctx = nullptr;
    {
        std::lock_guard<std::mutex> lock(gBridgeMutex);
        handler = gBridgeHandler;
        ctx = gBridgeCtx;
    }
    if (!handler || !request_json || !reply) return 1;
    return handler(request_json, reply, receiver, ctx);
}
