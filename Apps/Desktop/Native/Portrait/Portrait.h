#pragma once
#include <cstdint>

#ifdef _WIN32
#define BR_PORTRAIT extern "C" __declspec(dllexport)
#else
#define BR_PORTRAIT extern "C" __attribute__((visibility("default")))
#endif

BR_PORTRAIT void* br_create_portrait();
BR_PORTRAIT void br_close_portrait(void* instance);
BR_PORTRAIT int br_portrait(void* instance, const uint8_t* bgra, unsigned width, unsigned height, uint8_t* mask);
