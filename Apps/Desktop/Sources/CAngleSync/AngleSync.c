#include "AngleSync.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { double re, im; } Pair;

static Pair product(Pair a, Pair b) {
    return (Pair){a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re};
}

static void transform(Pair *values, int size, int direction) {
    for (int i = 1, bit = 0; i < size; ++i) {
        int mask = size >> 1;
        while (bit & mask) {
            bit ^= mask;
            mask >>= 1;
        }
        bit ^= mask;
        if (i < bit) {
            Pair tmp = values[i];
            values[i] = values[bit];
            values[bit] = tmp;
        }
    }
    for (int step = 1; step < size; step *= 2) {
        const double theta = 3.14159265358979323846 * direction / step;
        const Pair phase = {cos(theta), sin(theta)};
        for (int first = 0; first < size; first += 2 * step) {
            Pair w = {1, 0};
            for (int i = first; i < first + step; ++i) {
                Pair a = values[i], b = product(values[i + step], w);
                values[i] = (Pair){a.re + b.re, a.im + b.im};
                values[i + step] = (Pair){a.re - b.re, a.im - b.im};
                w = product(w, phase);
            }
        }
    }
}

float br_angle_dot(const float *a, const float *b, int32_t length) {
    double sum = 0;
    for (int i = 0; i < length; ++i) sum += a[i] * b[i];
    return (float)sum;
}

int32_t br_angle_votes(BRAngleMatch m) {
    const int limit = 24 * 60 * 60 * 100;
    const int a = m.referenceCount, b = m.otherCount;
    if (a <= 0 || b <= 0 || a > limit || b > limit || m.minimum <= 0 ||
        !m.reference || !m.other || !m.votes) return 0;
    int window = b / 3;
    if (window < m.minimum) window = m.minimum;
    if (window > 6000) window = 6000;
    if (a < window || b < window) return 0;
    const int pieces = b / window > 8 ? 8 : b / window;
    int length = 1;
    while (length < a + window - 1) length <<= 1;
    Pair *base = calloc(length, sizeof(Pair));
    Pair *work = calloc(length, sizeof(Pair));
    if (!base || !work) {
        free(base);
        free(work);
        return 0;
    }
    for (int i = 0; i < a; ++i) base[i].re = m.reference[i];
    transform(base, length, -1);
    const int samples = a - window + 1;
    for (int n = 0; n < pieces; ++n) {
        const int start = pieces == 1 ? 0 : (b - window) * n / (pieces - 1);
        memset(work, 0, length * sizeof(Pair));
        for (int i = 0; i < window; ++i) work[i].re = m.other[start + window - i - 1];
        transform(work, length, -1);
        for (int i = 0; i < length; ++i) work[i] = product(work[i], base[i]);
        transform(work, length, 1);
        double sum = 0, squares = 0;
        for (int p = 0; p < samples; ++p) {
            double value = work[p + window - 1].re;
            sum += value;
            squares += value * value;
        }
        double mean = sum / samples;
        double variance = squares / samples - mean * mean;
        if (variance <= 1e-16) continue;
        double deviation = sqrt(variance);
        for (int p = 0; p < samples; ++p) {
            m.votes[p - start + b] += (float)((work[p + window - 1].re - mean) / deviation);
        }
    }
    free(base);
    free(work);
    return 1;
}
