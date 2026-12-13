#pragma once

#include <stdint.h>

typedef struct {
    const float *reference;
    int32_t referenceCount;
    const float *other;
    int32_t otherCount;
    float *votes;
    int32_t minimum;
} BRAngleMatch;

int32_t br_angle_votes(BRAngleMatch match);
float br_angle_dot(const float *a, const float *b, int32_t length);
