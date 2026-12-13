#ifndef BLITZRECORDER_WINDOWS_CAPTURE_H
#define BLITZRECORDER_WINDOWS_CAPTURE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct br_kept_range {
    int64_t take_start_hns;
    int64_t take_end_hns;
} br_kept_range;

typedef struct br_scene_style {
    int canvas_width;
    int canvas_height;
    int background_style;         /* 0=black, 1=obsidian, 2=darkSlate, 3=midnight, 4=emeraldMesh */
    int screen_enabled;
    int camera_enabled;
    int camera_shape;             /* 0=roundedRect, 1=circle */
    int shadow_enabled;
    double screen_x;              /* normalized [0..1], upper-left origin */
    double screen_y;
    double screen_w;
    double screen_h;
    double camera_x;              /* normalized [0..1], upper-left origin */
    double camera_y;
    double camera_w;
    double camera_h;
    double screen_corner_radius;  /* pixels */
    double camera_corner_radius;  /* pixels */
    double zoom_scale;            /* 1.0 = no zoom, up to 2.5 */
    double zoom_center_x;         /* normalized [0..1] */
    double zoom_center_y;         /* normalized [0..1] */
    double cam_exposure;          /* EV [-1.5..+1.5] */
    double cam_contrast;          /* [-0.5..+0.5] */
    double cam_saturation;        /* [-1.0..+1.0] */
    double cam_warmth;            /* [-1.0..+1.0] */
    int resolved_layers;
    int camera_behind;
    int screen_shadow;
    int camera_shadow;
    double screen_opacity;
    double camera_opacity;
    double screen_uv[4];
    double camera_uv[4];
    double pointer_x;
    double pointer_y;
    double pointer_scale;
    int pointer_ink;
    double click_x;
    double click_y;
    double click_age;
    int click_effect;
    int camera_angle;
    int second_camera_angle;
    int second_camera_enabled;
    int second_camera_shadow;
    double second_camera_rect[4];
    double second_camera_uv[4];
    double second_camera_radius;
    double second_camera_opacity;
    int previous_background;
    double background_blend;
    int background_frame;
    int camera_look;
    int second_camera_look;
    double camera_headroom;
} br_scene_style;

typedef struct br_caption_burn_options {
    int enabled;
    int style;                    /* 0=outline, 1=background */
    int size;                     /* 0=small, 1=medium, 2=large */
    int position;                 /* 0=bottom, 1=top */
    const char* srt_path;         /* UTF-8 path to output-timeline captions.srt */
} br_caption_burn_options;

/* Create take directory sidecars in Swift, then start capture into that folder.
 *
 * Writes:
 *   screen.mp4           H.264 WGC monitor or window (DXGI fallback for monitors only)
 *   camera.mp4           H.264 MF webcam, when include_camera is non-zero
 *   audio.m4a            AAC microphone, when include_mic is non-zero
 *   system-audio.m4a     AAC WASAPI loopback, when include_system_audio is non-zero
 *
 * monitor_index: 0 is the primary attached output (ignored when hwnd is set).
 * hwnd: optional top-level HWND for WGC CreateForWindow. Null = full display
 * (WGC, DXGI fallback). Window capture has no DXGI fallback.
 * crop_*: monitor-local area crop in pixels. crop_width < 2 means full frame.
 * Returns 0 on success.
 */
int br_capture_start(
    const char* output_dir,
    int monitor_index,
    int include_system_audio,
    int include_mic,
    int include_camera,
    void* hwnd,
    int crop_x,
    int crop_y,
    int crop_width,
    int crop_height
);

int br_capture_stop(void);

/* 1 while the screen capture thread is still writing frames. */
int br_capture_alive(void);

/* Tight top-down BGRA of the latest screen frame. Returns 0 if a frame was copied. */
int br_capture_copy_preview(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
);

/* Pre-record live Studio preview (WGC/DXGI screen + optional MF webcam composed via D3D11). */
int br_preview_start(int monitor_index, void* hwnd, int include_camera);
int br_preview_stop(void);
int br_preview_copy_composed(
    const br_scene_style* style,
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
);

const char* br_capture_last_error(void);
void br_set_last_error(const char* message);

/* Synthetic parallel take + D3D11 compose (WARP fallback) + MF H.264/AAC.
 * Writes screen.mp4, camera.mp4, audio.m4a, export.mp4 under output_dir.
 */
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
);

/* Decode screen.mp4 (+ optional camera.mp4) and write composed export.mp4. */
int br_compose_take(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    double camera_x,
    double camera_y,
    double camera_width,
    double camera_height
);

/* Decode screen.mp4 (+ optional camera.mp4) and write styled D3D11 composed export.mp4. */
int br_compose_take_styled(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    const br_scene_style* style
);

/* Styled D3D11 composed export with optional Direct2D/DirectWrite burned-in captions from SRT. */
int br_compose_take_styled_captioned(
    const char* screen_path,
    const char* camera_path,
    const char* export_path,
    const br_scene_style* style,
    const br_caption_burn_options* captions
);

int br_player_open(const char* video_path, const br_kept_range* ranges, int range_count);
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
);
int br_player_set_style(const br_scene_style* style);
int br_player_set_ranges(const br_kept_range* ranges, int range_count);
int br_player_seek(int64_t take_hns);
int64_t br_player_duration_hns(void);
int br_player_recompose_frame(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height
);
int br_take_audio_peaks(const char* audio_path, float* out_peaks, int bucket_count);
int br_take_audio_rms_db(const char* audio_path, float* out_db, int max_frames, int* out_count);
int br_export_wav_16k(const char* audio_path, const char* wav_path);
int br_voice_sample(const char* audio_path, const char* wav_path, double start, double duration);
int br_player_tick(
    unsigned char* bgra,
    unsigned int max_bytes,
    unsigned int* width,
    unsigned int* height,
    int64_t* take_hns,
    int* ended
);
int br_player_close(void);
int br_player_set_paused(int paused);

/* Last H.264 encoder used by VideoSink: NVENC / AMF / QSV / MF hardware / Microsoft software. */
const char* br_last_video_encoder(void);

typedef int (*br_prepare_take_fn)(
    const char* output_root,
    int mic,
    int system_audio,
    int camera,
    char* out_dir,
    int out_dir_cap,
    void* ctx
);

/* In-process JSON-RPC callback implemented in Swift (`StudioBridge.handleJSON`). */
typedef void (*br_json_reply_fn)(const char* json, void* receiver);
typedef int (*br_bridge_fn)(
    const char* request_json,
    br_json_reply_fn reply,
    void* receiver,
    void* ctx
);

void br_studio_set_bridge_handler(br_bridge_fn handler, void* ctx);
int br_studio_invoke_bridge(const char* request_json, br_json_reply_fn reply, void* receiver);

/* Blocking Win32 studio window. Returns 0 after WM_QUIT, non-zero if the window could not be created. */
int br_studio_run(
    const char* output_root,
    int monitor_index,
    br_prepare_take_fn prepare,
    void* ctx
);

/* Attach stdout/stderr to the parent console for CLI (--play / --export / --help). */
double br_agent_video_duration(const char* path);
int br_agent_frame_jpeg(const char* path, double seconds, char* output, int capacity);
void br_attach_parent_console(void);

#ifdef __cplusplus
}
#endif

#endif
