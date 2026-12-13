#include "SpeechFeatures.h"
#include <onnxruntime_cxx_api.h>

#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#include <stdexcept>

namespace {
namespace fs = std::filesystem;

class SpeechTrack {
    std::ifstream stream;
    std::streamoff offset = 0;
    int64_t length = 0;

    template<typename T>
    T value() {
        T result{};
        stream.read(reinterpret_cast<char*>(&result), sizeof(T));
        if (!stream) throw std::runtime_error("Incomplete audio file");
        return result;
    }

public:
    explicit SpeechTrack(const fs::path& path): stream(path, std::ios::binary) {
        const auto size = static_cast<std::streamoff>(fs::file_size(path));
        if (value<uint32_t>() != 0x46464952) throw std::runtime_error("Expected RIFF");
        stream.ignore(4);
        if (value<uint32_t>() != 0x45564157) throw std::runtime_error("Expected WAV");
        bool valid = false;
        while (stream.tellg() >= 0 && stream.tellg() <= size - 8) {
            const auto code = value<uint32_t>();
            const auto bytes = static_cast<int64_t>(value<uint32_t>());
            const auto start = static_cast<std::streamoff>(stream.tellg());
            if (start + bytes > size) throw std::runtime_error("Invalid WAV size");
            if (code == 0x20746d66 && bytes >= 16) {
                valid = value<uint16_t>() == 1 && value<uint16_t>() == 1 && value<uint32_t>() == 16000;
                stream.seekg(start + 14);
                valid = valid && value<uint16_t>() == 16;
            } else if (code == 0x61746164 && valid) {
                offset = start;
                length = bytes / 2;
                return;
            }
            stream.seekg(start + bytes + (bytes & 1));
        }
        throw std::runtime_error("Expected 16 kHz mono PCM");
    }

    int64_t duration() const { return length / 160; }

    std::vector<int16_t> read(int64_t start, int64_t end) {
        if (start < 0 || end > duration() || end <= start || end - start > 400) {
            throw std::runtime_error("Speech interval out of bounds");
        }
        std::vector<int16_t> samples(static_cast<size_t>(end - start) * 160);
        stream.seekg(offset + start * 320);
        stream.read(reinterpret_cast<char*>(samples.data()), static_cast<std::streamsize>(samples.size() * 2));
        if (!stream) throw std::runtime_error("Incomplete samples");
        return samples;
    }
};

class Speaker {
    SpeechFeatures filter;
    Ort::Env environment{ORT_LOGGING_LEVEL_ERROR, "BlitzRecorder"};
    Ort::Session session{nullptr};
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::string source;
    std::string result;
public:
    explicit Speaker(const fs::path& path) {
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetInterOpNumThreads(1);
        options.SetGraphOptimizationLevel(ORT_ENABLE_ALL);
        session = Ort::Session(environment, path.c_str(), options);
        Ort::AllocatorWithDefaultOptions allocator;
        source = session.GetInputNameAllocated(0, allocator).get();
        result = session.GetOutputNameAllocated(0, allocator).get();
    }

    void encode(const std::vector<int16_t>& samples, std::ostream& out) {
        auto features = filter.extract(samples);
        const int64_t dimensions[] = {1, static_cast<int64_t>(features.size() / 80), 80};
        auto tensor = Ort::Value::CreateTensor<float>(memory, features.data(), features.size(), dimensions, 3);
        const char* input = source.c_str();
        const char* output = result.c_str();
        auto response = session.Run(Ort::RunOptions{nullptr}, &input, &tensor, 1, &output, 1);
        if (response[0].GetTensorTypeAndShapeInfo().GetElementCount() != 256) {
            throw std::runtime_error("Unexpected voice shape");
        }
        const float* vector = response[0].GetTensorData<float>();
        const auto norm = std::sqrt(std::inner_product(vector, vector + 256, vector, 0.0));
        if (!std::isfinite(norm) || norm <= 0.00001) throw std::runtime_error("Empty voice");
        for (int i = 0; i < 256; ++i) {
            if (i) out << ',';
            out << vector[i] / norm;
        }
    }
};

struct Input {
    fs::path recording;
    fs::path activity;
    fs::path destination;
    fs::path model;
};

void analyze(const Input& input) {
    SpeechTrack audio(input.recording);
    std::ifstream activity(input.activity);
    std::ofstream out(input.destination, std::ios::binary);
    if (!activity || !out) throw std::runtime_error("Unable to read or write speech analysis");
    out << '[';
    std::unique_ptr<Speaker> speaker;
    int64_t first, last;
    while (activity >> first >> last) {
        last = std::min(last, audio.duration());
        if (first < 0 || last - first < 60) continue;
        const int64_t windows = std::max<int64_t>(1, (last - first + 90) / 180);
        for (int64_t index = 0; index < windows; ++index) {
            const auto start = first + index * (last - first) / windows;
            const auto end = first + (index + 1) * (last - first) / windows;
            if (speaker) out << ',';
            else speaker = std::make_unique<Speaker>(input.model);
            out << "{\"start\":" << start / 100.0 << ",\"end\":" << end / 100.0 << ",\"embedding\":[";
            speaker->encode(audio.read(std::max(first, start - 24), std::min(last, end + 24)), out);
            out << "]}";
        }
    }
    out << ']';
    out.close();
    if (!out || !activity.eof()) throw std::runtime_error("Incomplete speech analysis");
}
}

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) {
#else
int main(int argc, char** argv) {
#endif
    if (argc != 5) return 2;
    try {
        analyze({argv[1], argv[2], argv[3], argv[4]});
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "Could not analyze speakers: " << error.what() << '\n';
        return 1;
    }
}
