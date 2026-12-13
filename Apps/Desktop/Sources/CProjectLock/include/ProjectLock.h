#pragma once
#include <stdint.h>

#if defined(_WIN32)
uint32_t br_library_drives(void);
int br_live_session_marker(const char* path);
int br_save_project_file(const char* scratch, const char* path, const void* data, uint32_t length);
int br_link_project_source(const char* original, const char* snapshot);
int br_project_output_directory(const char* root, const char* path);
#endif

int br_phone_replace_proxy(const char* processed, const char* proxy);
intptr_t br_project_lock(const char* path);
void br_project_unlock(intptr_t lock);
