#include "ProjectLock.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>
#include <stdlib.h>

uint32_t br_library_drives(void) {
    DWORD available = GetLogicalDrives(), selected = 0;
    for (unsigned index = 2; index < 26; index++) {
        if (!(available & (1u << index))) continue;
        wchar_t drive[] = L"C:\\";
        drive[0] = (wchar_t)(L'A' + index);
        UINT kind = GetDriveTypeW(drive);
        if (kind == DRIVE_FIXED || kind == DRIVE_REMOVABLE) selected |= 1u << index;
    }
    return selected;
}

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

static int move_project_file(const wchar_t* scratch, const wchar_t* target, int allow_new) {
    for (int attempt = 0; attempt < 8; ++attempt) {
        DWORD flags = GetFileAttributesW(target);
        if (flags == INVALID_FILE_ATTRIBUTES) {
            DWORD error = GetLastError();
            if (!allow_new || error != ERROR_FILE_NOT_FOUND) return -(int)error;
        } else if (flags & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) {
            return -(int)ERROR_ACCESS_DENIED;
        }
        if (MoveFileExW(scratch, target, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return 1;
        DWORD error = GetLastError();
        if (attempt == 7 || (error != ERROR_SHARING_VIOLATION && error != ERROR_ACCESS_DENIED &&
                             error != ERROR_LOCK_VIOLATION)) return -(int)error;
        Sleep(25U << attempt);
    }
    return -(int)ERROR_TIMEOUT;
}

static int project_filename(const char* input, wchar_t* output) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input, -1, output, 32768);
    for (int i = 0; i < length; ++i) if (output[i] == L'/') output[i] = L'\\';
    return length > 3;
}

int br_live_session_marker(const char* path) {
    wchar_t* file = malloc(32768 * sizeof(wchar_t));
    DWORD attributes = file && project_filename(path, file) ? GetFileAttributesW(file) : INVALID_FILE_ATTRIBUTES;
    free(file);
    return attributes != INVALID_FILE_ATTRIBUTES &&
        !(attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT));
}

int br_save_project_file(const char* scratch, const char* path, const void* data, uint32_t length) {
    wchar_t* temp = malloc(32768 * sizeof(wchar_t));
    wchar_t* target = malloc(32768 * sizeof(wchar_t));
    int result = -(int)ERROR_INVALID_NAME;
    if (temp && target && project_filename(scratch, temp) && project_filename(path, target)) {
        HANDLE file = CreateFileW(temp, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
        if (file != INVALID_HANDLE_VALUE) {
            DWORD written = 0;
            int saved = WriteFile(file, data, length, &written, NULL) && written == length && FlushFileBuffers(file);
            result = saved ? 1 : -(int)GetLastError();
            if (!CloseHandle(file)) result = -(int)GetLastError();
            if (result == 1) result = move_project_file(temp, target, 1);
            if (result != 1) DeleteFileW(temp);
        } else {
            result = -(int)GetLastError();
        }
    }
    free(target);
    free(temp);
    return result;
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
    if (ready && !(GetFileAttributesW(next) & reject)) result = move_project_file(next, original, 0);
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
