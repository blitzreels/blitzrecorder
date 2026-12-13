#include "Portrait.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace {
constexpr unsigned side = 256;
constexpr unsigned area = side * side;
constexpr std::array<int64_t, 4> shape{1, 3, side, side};
constexpr std::array<int64_t, 4> outputShape{1, 1, side, side};

std::filesystem::path model() {
#ifdef _WIN32
    HMODULE library = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(&shape), &library)) return {};
    wchar_t file[32768];
    const auto length = GetModuleFileNameW(library, file, 32768);
    if (!length || length >= 32768) return {};
#else
    Dl_info info{};
    if (!dladdr(&shape, &info) || !info.dli_fname) return {};
    const char* file = info.dli_fname;
#endif
    return std::filesystem::path(file).parent_path() / "selfie.onnx";
}

struct Axis {
    size_t index;
    size_t next;
    float blend;
};

std::array<Axis, side> sampling(unsigned extent, size_t stride) {
    std::array<Axis, side> result{};
    for (unsigned i = 0; i < side; ++i) {
        const float center = std::clamp((i + 0.5f) * extent / side - 0.5f, 0.0f, float(extent - 1));
        const auto first = static_cast<unsigned>(center);
        result[i] = {first * stride, std::min(first + 1, extent - 1) * stride, center - first};
    }
    return result;
}

struct Portrait {
    Ort::Env environment{ORT_LOGGING_LEVEL_ERROR, "BlitzRecorder"};
    Ort::Session session{nullptr};
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::array<float, 3 * area> input;
    std::array<float, area> output;
    Ort::Value pixels = Ort::Value::CreateTensor<float>(memory, input.data(), input.size(), shape.data(), 4);
    Ort::Value mask = Ort::Value::CreateTensor<float>(memory, output.data(), output.size(), outputShape.data(), 4);

    Portrait() {
        environment.DisableTelemetryEvents();
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(1);
        options.SetInterOpNumThreads(1);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        session = Ort::Session(environment, model().c_str(), options);
    }

    void normalize(const uint8_t* bgra, unsigned width, unsigned height) {
        const auto cols = sampling(width, 4);
        const auto rows = sampling(height, width * 4);
        for (unsigned y = 0; y < side; ++y) {
            const auto row = rows[y];
            for (unsigned x = 0; x < side; ++x) {
                const auto col = cols[x];
                for (unsigned c = 0; c < 3; ++c) {
                    const auto* base = bgra + 2 - c;
                    const float top = base[row.index + col.index] * (1 - col.blend) + base[row.index + col.next] * col.blend;
                    const float bottom = base[row.next + col.index] * (1 - col.blend) + base[row.next + col.next] * col.blend;
                    input[c * area + y * side + x] = (top * (1 - row.blend) + bottom * row.blend) / 255.0f;
                }
            }
        }
    }

    void apply(uint8_t* alpha) {
        const char* source = "pixel_values";
        const char* result = "alphas";
        session.Run(Ort::RunOptions{nullptr}, &source, &pixels, 1, &result, &mask, 1);
        for (unsigned i = 0; i < area; ++i) {
            const float p = std::clamp((output[i] - 0.05f) / 0.90f, 0.0f, 1.0f);
            alpha[i] = std::isfinite(p) ? static_cast<uint8_t>(p * 255 + 0.5f) : 0;
        }
    }
};
}

void* br_create_portrait() {
    try {
        return new Portrait();
    } catch (const std::exception& e) {
        std::fprintf(stderr, "Cannot load camera segmentation. %s\n", e.what());
        return nullptr;
    }
}

void br_close_portrait(void* instance) {
    delete static_cast<Portrait*>(instance);
}

int br_portrait(void* instance, const uint8_t* bgra, unsigned width, unsigned height, uint8_t* mask) {
    if (!instance || !bgra || !mask || width < 1 || height < 1 || width > 32768 || height > 32768) return 0;
    try {
        auto& pipeline = *static_cast<Portrait*>(instance);
        pipeline.normalize(bgra, width, height);
        pipeline.apply(mask);
        return 1;
    } catch (const std::exception& e) {
        std::fprintf(stderr, "Cannot segment camera frame. %s\n", e.what());
        return 0;
    }
}
