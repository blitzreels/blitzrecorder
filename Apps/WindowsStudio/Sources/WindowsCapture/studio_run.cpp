#if defined(_WIN32)

#include "windows_capture.h"
#include "capture_common.h"
#include "webview2_shell.h"
#include <string>
#include <windows.h>

int br_studio_run(
    const char* output_root,
    int monitor_index,
    br_prepare_take_fn prepare,
    void* ctx
) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    br::setAppUserModelId();
    if (runWebView2Studio(output_root, monitor_index, prepare, ctx) == 0) {
        return 0;
    }
    if (!GetEnvironmentVariableW(L"BR_STUDIO_SMOKE", nullptr, 0)) {
        const auto failure = br::utf8ToWide(br::lastErrorCStr());
        const std::wstring message = L"BlitzRecorder couldn’t open its editor.\n\n" + failure +
            L"\n\nKeep the app files together and install or repair Microsoft Edge WebView2 Runtime.";
        MessageBoxW(nullptr, message.c_str(), L"BlitzRecorder", MB_OK | MB_ICONERROR);
    }
    return 1;
}

#else
[[maybe_unused]] static int br_windows_capture_tu_studio_run = 0;
#endif
