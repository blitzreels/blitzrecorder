#pragma once
#include <stdint.h>

intptr_t br_project_lock(const char* path);
void br_project_unlock(intptr_t lock);
