#pragma once

#if defined(_WIN32)

#include "windows_capture.h"

int runWebView2Studio(
    const char* outputRoot,
    int initialMonitor,
    br_prepare_take_fn prepare,
    void* ctx
);

#endif
