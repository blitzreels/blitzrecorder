#include "ProjectLock.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>
#include <stdlib.h>

static int full_path(const char* input, wchar_t* output) {
    wchar_t* path = malloc(32768 * sizeof(wchar_t));
    if (!path) return 0;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input, -1, path, 32768);
    for (int i = 0; i < count; ++i) if (path[i] == L'/') path[i] = L'\\';
    int absolute = count > 3 && ((path[1] == L':' && path[2] == L'\\') ||
        (path[0] == L'\\' && path[1] == L'\\' && path[2] != L'.' && path[2] != L'?'));
    DWORD length = absolute ? GetFullPathNameW(path, 32768, output, NULL) : 0;
    free(path);
    if (!length || length >= 32768) return 0;
    length = GetLongPathNameW(output, output, 32768);
    if (!length || length >= 32768) return 0;
    while (length > 3 && output[length - 1] == L'\\') output[--length] = L'\0';
    return 1;
}

int br_link_project_source(const char* original, const char* snapshot) {
    wchar_t* parent = malloc(32768 * sizeof(wchar_t));
    wchar_t* file = malloc(32768 * sizeof(wchar_t));
    int ready = parent && file && full_path(original, parent);
    int count = ready ? MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, snapshot, -1, file, 32768) : 0;
    for (int i = 0; i < count; ++i) if (file[i] == L'/') file[i] = L'\\';
    WIN32_FILE_ATTRIBUTE_DATA info;
    int linked = count && GetFileAttributesExW(parent, GetFileExInfoStandard, &info) &&
                 !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) &&
                 CreateHardLinkW(file, parent, NULL);
    free(file);
    free(parent);
    return linked;
}

int br_project_output_directory(const char* root, const char* path) {
    wchar_t* library = malloc(32768 * sizeof(wchar_t));
    wchar_t* directory = malloc(32768 * sizeof(wchar_t));
    int allowed = library && directory && full_path(root, library) && full_path(path, directory);
    while (allowed) {
        DWORD flags = GetFileAttributesW(directory);
        allowed = flags != INVALID_FILE_ATTRIBUTES && (flags & FILE_ATTRIBUTE_DIRECTORY) &&
                  !(flags & FILE_ATTRIBUTE_REPARSE_POINT);
        if (!allowed || wcscmp(library, directory) == 0) break;
        wchar_t* split = wcsrchr(directory, L'\\');
        if (!split || !split[1] || split[1] == L'.' || wcschr(split + 1, L':')) {
            allowed = 0;
            break;
        }
        if (split == directory + 2 && directory[1] == L':') split++;
        *split = L'\0';
    }
    free(library);
    free(directory);
    return allowed;
}

intptr_t br_project_lock(const char* path) {
    wchar_t file[32768];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, file, 32768)) return 0;
    HANDLE handle = CreateFileW(file, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_ALWAYS,
                                FILE_ATTRIBUTE_HIDDEN | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (handle == INVALID_HANDLE_VALUE) return 0;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(handle, &info) ||
        (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
        info.nNumberOfLinks != 1) {
        CloseHandle(handle);
        return 0;
    }
    return (intptr_t)handle;
}

void br_project_unlock(intptr_t lock) {
    CloseHandle((HANDLE)lock);
}
#else
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

intptr_t br_project_lock(const char* path) {
    int descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
    if (descriptor == -1) return 0;
    struct stat info;
    if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
        flock(descriptor, LOCK_EX | LOCK_NB) != 0) {
        close(descriptor);
        return 0;
    }
    return (intptr_t)descriptor + 1;
}

void br_project_unlock(intptr_t lock) {
    close((int)(lock - 1));
}
#endif

#if defined(_WIN32)
int br_phone_replace_proxy(const char* processed, const char* proxy) {
    wchar_t* original = malloc(32768 * sizeof(wchar_t));
    wchar_t* next = malloc(32768 * sizeof(wchar_t));
    int ready = original && next && full_path(processed, next) && full_path(proxy, original);
    DWORD reject = FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT;
    int result = -(int)ERROR_INVALID_NAME;
    for (int attempt = 0; ready && attempt < 8; ++attempt) {
        if ((GetFileAttributesW(next) & reject) || (GetFileAttributesW(original) & reject)) break;
        if (MoveFileExW(next, original, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            result = 1;
            break;
        }
        DWORD reason = GetLastError();
        result = -(int)reason;
        if (reason != ERROR_SHARING_VIOLATION && reason != ERROR_ACCESS_DENIED && reason != ERROR_LOCK_VIOLATION) break;
        Sleep(25U << attempt);
    }
    free(original);
    free(next);
    return result;
}
#else
#include <stdio.h>
#include <sys/stat.h>
int br_phone_replace_proxy(const char* processed, const char* proxy) {
    struct stat input, output;
    return lstat(processed, &input) == 0 && S_ISREG(input.st_mode)
        && lstat(proxy, &output) == 0 && S_ISREG(output.st_mode) && rename(processed, proxy) == 0;
}
#endif
