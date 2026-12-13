#include "../Desktop/Native/voice_cleanup.h"
#include <cstdio>
#include <cstdlib>

int main(int argc, char** argv) {
    if (argc != 6 && argc != 7) return 1;
    if (argc == 7 && std::string(argv[6]) != "noiseFilter" && std::string(argv[6]) != "voiceIsolation") return 1;
    char* end = nullptr;
    const double strength = std::strtod(argv[3], &end);
    if (end == argv[3] || *end) return 1;
    const desktop_voice::Options options{strength, std::string(argv[4]) == "1", std::string(argv[5]) == "1",
                                         argc == 7 && std::string(argv[6]) == "voiceIsolation"};
    try {
        return desktop_voice::process({argv[1], argv[2], options, [](double value) {
            std::printf("%.4f\n", value);
            std::fflush(stdout);
            return true;
        }}) ? 0 : 1;
    } catch (const std::exception&) {
        return 1;
    }
}
