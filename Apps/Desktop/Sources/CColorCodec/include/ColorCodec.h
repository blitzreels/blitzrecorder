#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct {
    const char* library;
    int encode;
    const uint8_t* input;
    size_t inputSize;
    uint8_t* output;
    size_t outputSize;
} BRColorData;
size_t br_color_transfer(BRColorData);
