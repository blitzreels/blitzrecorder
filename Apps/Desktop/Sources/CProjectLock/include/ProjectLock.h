#pragma once
#include <stdint.h>

#if defined(_WIN32)
int br_project_output_directory(const char* root, const char* path);
#endif

intptr_t br_project_lock(const char* path);
void br_project_unlock(intptr_t lock);
