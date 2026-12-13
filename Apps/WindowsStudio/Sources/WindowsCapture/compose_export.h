#pragma once

#if defined(_WIN32)

#include "windows_capture.h"
#include <vector>

#include "desktop_render.h"

bool validateDesktopCompositor();
bool importDesktopMusic(const char* sourcePath, const char* outputPath);
bool importDesktopVideo(const char* sourcePath, const char* outputDir);
bool importAudioTrack(const char* sourcePath, const char* outputPath);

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
);

int composeTakeFiles(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    double cameraX,
    double cameraY,
    double cameraWidth,
    double cameraHeight
);

int composeTakeFilesStyled(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    const br_scene_style* style
);

int composeTakeFilesStyledCaptioned(
    const char* screenPath,
    const char* cameraPath,
    const char* exportPath,
    const br_scene_style* style,
    const br_caption_burn_options* captions,
    const StudioExportRecipe& recipe = {},
    std::int64_t* framesWritten = nullptr
);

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
);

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
    CameraFrameView second = {}
);

#endif
