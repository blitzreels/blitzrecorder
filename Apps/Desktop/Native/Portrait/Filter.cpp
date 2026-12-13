#include "Portrait.h"
extern "C" {
#include <frei0r.h>
}
#include <array>
#include <algorithm>
#include <new>

namespace {
struct Matte {
    void* session = br_create_portrait();
    std::array<uint8_t, 256 * 256> alpha;
    ~Matte() { br_close_portrait(session); }
};
}

BR_PORTRAIT int f0r_init() { return 1; }
BR_PORTRAIT void f0r_deinit() {}
BR_PORTRAIT void f0r_get_plugin_info(f0r_plugin_info_t* info) {
    *info = {"BlitzRecorder portrait", "BlitzRecorder", F0R_PLUGIN_TYPE_FILTER, F0R_COLOR_MODEL_BGRA8888,
             FREI0R_MAJOR_VERSION, 1, 0, 0, "Extract the person matte from a 256 by 256 camera image."};
}
BR_PORTRAIT void f0r_get_param_info(f0r_param_info_t*, int) {}
BR_PORTRAIT void f0r_set_param_value(f0r_instance_t, f0r_param_t, int) {}
BR_PORTRAIT void f0r_get_param_value(f0r_instance_t, f0r_param_t, int) {}
BR_PORTRAIT f0r_instance_t f0r_construct(unsigned width, unsigned height) {
    if (width != 256 || height != 256) return nullptr;
    auto* effect = new (std::nothrow) Matte;
    if (effect && !effect->session) {
        delete effect;
        return nullptr;
    }
    return effect;
}
BR_PORTRAIT void f0r_destruct(f0r_instance_t instance) { delete static_cast<Matte*>(instance); }
BR_PORTRAIT void f0r_update(f0r_instance_t instance, double, const uint32_t* input, uint32_t* output) {
    auto& effect = *static_cast<Matte*>(instance);
    if (!br_portrait(effect.session, reinterpret_cast<const uint8_t*>(input), 256, 256, effect.alpha.data())) {
        effect.alpha.fill(0);
    }
    std::transform(effect.alpha.begin(), effect.alpha.end(), output, [](uint32_t p) {
        return 0xff000000U | (p * 0x010101U);
    });
}
