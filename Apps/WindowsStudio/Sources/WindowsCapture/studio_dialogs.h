#pragma once

#include <string>

#if defined(_WIN32)

/* IFileOpenDialog folder picker. ownerHwnd is HWND; startDir may be null. */
bool pickMusicFile(void* ownerHwnd, std::string& path);
bool pickVideoFile(void* ownerHwnd, std::string& path);
bool pickExportDirectory(void* ownerHwnd, std::string& outUtf8, const char* startDir);
bool pickTakeDirectory(void* ownerHwnd, std::string& outUtf8, const char* startDir);
/* Drag-rect overlay on monitor_index. Returns monitor-local even crop. Esc cancels. */
bool pickCaptureArea(void* ownerHwnd, int monitorIndex, int& x, int& y, int& width, int& height);

#endif
