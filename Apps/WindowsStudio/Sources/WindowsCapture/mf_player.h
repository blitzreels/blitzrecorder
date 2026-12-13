#pragma once

#if defined(_WIN32)

#include "windows_capture.h"
#include "desktop_render.h"
#include <map>
#include <memory>
#include <string>
#include <vector>

class CameraAngles {
    struct Decoder;
    std::map<int, std::shared_ptr<Decoder>> angles_;
    std::string folder_;
public:
    void locate(const char* primary);
    CameraFrameView image(int number, CameraFrameView main, const StudioExportRecipe& recipe, double seconds);
};

std::map<int, std::string> recordedAngles(const std::string& directory);

struct VideoInfo {
    unsigned width = 0;
    unsigned height = 0;
    double fps = 0.0;
    double duration = 0.0;
    std::vector<unsigned char> pixels;
};

bool readVideoInfo(const char* path, VideoInfo& info, int thumbnailCount, double frameTime = -1);

int playerOpen(const char* videoPath, const br_kept_range* ranges, int rangeCount);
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
);
bool playerSetMonitor(double rate, double volume);
int playerTick(
    unsigned char* bgra,
    unsigned int maxBytes,
    unsigned int* width,
    unsigned int* height,
    int64_t* takeHns,
    int* ended
);
struct StudioExportRecipe;
bool playerSwitchMicrophone(const std::string& path);
void playerSetRecipe(const StudioExportRecipe& recipe);
int playerSetStyle(const br_scene_style* style);
int playerSetRanges(const br_kept_range* ranges, int rangeCount);
int playerSeek(int64_t takeHns);
int64_t playerDurationHns();
int playerRecomposeFrame(
    unsigned char* bgra,
    unsigned int maxBytes,
    unsigned int* width,
    unsigned int* height
);
int computeAudioPeaks(const char* audioPath, float* outPeaks, int bucketCount);
int computeAudioRmsDb(const char* audioPath, float* outDb, int maxFrames, int* outCount);
int exportAudioWav16k(const char* audioPath, const char* wavPath, double start, double duration);
int playerClose();
int playerSetPaused(int paused);

#endif
